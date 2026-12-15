#!/usr/bin/env python3
"""停止ルールの決定的ゲート用の一回限り承認レコードを発行・照合・予約・消費・失効する（grant / consume / reserve / commit / release / revoke）。"""
import argparse, datetime, fcntl, hashlib, json, math, os, re, subprocess, sys, tempfile, time
from contextlib import contextmanager
from typing import Callable, Dict, Iterator, List, Optional, Set, Tuple
from urllib.parse import urlparse

from yt.config import approval_dir, board_items_cache_path, is_pure_evidence_note, resolve_board_id

DEFAULT_TTL_SECONDS = 300
DEFAULT_LEASE_SECONDS = 900
MIN_LEASE_SECONDS = 600
DEFAULT_PRETOOL_LEASE_SECONDS = 900
STATE_AVAILABLE = "AVAILABLE"
STATE_RESERVED = "RESERVED"
SHA256_HEX_RE = re.compile(r"^[0-9a-fA-F]{64}$")

VALID_ACTIONS = ("merge", "force_push", "deploy", "external_post", "config_edit")
PR_URL_RE = re.compile(r"https://github\.com/([^/\s\"']+)/([^/\s\"']+)/pull/(\d+)(?!\d)")
ISSUE_URL_RE = re.compile(r"https://github\.com/([^/\s\"']+)/([^/\s\"']+)/issues/(\d+)(?!\d)")
GH_REPO_URL_RE = re.compile(r"https://github\.com/([^/\s\"']+)/([^/\s\"'#?]+)")
SLUG_NUM_RE = re.compile(r"^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#(\d+)$")
SLUG_ONLY_RE = re.compile(r"^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$")
UNAMBIGUOUS_BOARD_PR_ID_RE = re.compile(r"^(?:pr|issue)-([A-Za-z0-9_.]+)-([A-Za-z0-9_.]+)-(\d+)$")
AMBIGUOUS_BOARD_PR_ID_RE = re.compile(r"^(?:pr|issue)-.+-\d+$")
SCP_GITHUB_RE = re.compile(r"^(?:[^/@:\s]+@)?github\.com:([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$", re.I)
URL_GITHUB_PATH_RE = re.compile(r"^/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$")
HEX_OID_RE = re.compile(r"^[0-9a-fA-F]{7,64}$")
FULL_HEX_OID_RE = re.compile(r"^[0-9a-fA-F]{40,64}$")
SPECIAL_MERGE_REFS = {"HEAD", "ORIG_HEAD", "MERGE_HEAD"}
LINEAR_ID_RE = re.compile(r"(?<![A-Za-z0-9])[A-Z][A-Z0-9]*-\d+(?!\d)")
SLACK_DOC_RE = re.compile(r"^slack-([A-Za-z0-9]+)-", re.I)
SLACK_URL_RE = re.compile(r"/(?:archives|slack)/([A-Za-z0-9]+)(?:/|$)", re.I)
CHATWORK_DOC_RE = re.compile(r"^chatwork-([0-9]+)-", re.I)
CHATWORK_URL_RE = re.compile(r"rid([0-9]+)", re.I)
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
SCHEME_RE = re.compile(r"^[A-Za-z][A-Za-z0-9+.-]*://")
TOOL_PREFIX_RE = re.compile(r"^([a-z0-9_-]+):(.+)$", re.I)
REJECT_OR_HOLD_RE = re.compile(
    r"(?:^(?:やらない|済んだ|いいえ|中止|Won't do|Already done|No\b|Don't\b|Do not\b|保留|見送|今回は見送|あとで|後で|差し戻|却下|[Hh]old\b|[Dd]efer\b|[Ss]kip\b|[Ll]ater\b|[Rr]eject\b|[Dd]ecline\b)|(?:マージ|投稿|送信|実行|反映|公開)しない)"
)


def is_literal_delete_marker(val: object) -> bool:
    """Artifact write_db のフィールド削除マーカー辞書（{"__delete__": ...}）か判定する（JSON null は含まない）。"""
    return isinstance(val, dict) and "__delete__" in val


def is_delete_tombstone(val: object) -> bool:
    """Artifact write_db(update) のフィールド削除マーカー {"__delete__": True} または None か判定する。"""
    if val is None:
        return True
    return isinstance(val, dict) and len(val) == 1 and val.get("__delete__") is True


def strip_tombstones_dict(raw: object) -> Dict[str, object]:
    """辞書から None および {"__delete__": True} の削除対象キーを取り除いた浅いコピーを返す。"""
    if not isinstance(raw, dict) or is_delete_tombstone(raw):
        return {}
    return {str(k): v for k, v in raw.items() if not is_delete_tombstone(v)}


def validate_choice_bindings(
    cb_val: object,
    choices: object = None,
    require_choices: bool = False,
    allow_all_deleted: bool = False,
) -> Optional[str]:
    """choiceBindings のスキーマ・choices 整合を検証する（各選択肢は {action, target} の 1 操作）。"""
    if allow_all_deleted and is_delete_tombstone(cb_val):
        return None
    live_cb = strip_tombstones_dict(cb_val) if isinstance(cb_val, dict) else {}
    if not live_cb:
        if isinstance(cb_val, dict) and cb_val and allow_all_deleted:
            return None
        return "choiceBindings は 1 件以上の {選択肢: {action, target}} を持つオブジェクトで書く"
    valid_choices: Set[str] = set()
    if isinstance(choices, list) and choices:
        valid_choices = {str(c).strip() for c in choices if str(c).strip()}
    if require_choices and not valid_choices:
        return "choiceBindings を指定するときは非空の choices が必要"
    for k_lbl, b_obj in live_cb.items():
        if not isinstance(k_lbl, str) or not k_lbl.strip() or not isinstance(b_obj, dict):
            return "choiceBindings の各項目は {action, target} のオブジェクトで書く"
        if valid_choices and k_lbl not in valid_choices:
            return f"choiceBindings のキー {k_lbl!r} が choices に含まれていません"
        act_v = b_obj.get("action")
        tgt_v = b_obj.get("target")
        if not isinstance(act_v, str) or act_v not in VALID_ACTIONS or not isinstance(tgt_v, str) or not tgt_v.strip():
            return f"choiceBindings[{k_lbl!r}] には有効な action と非空文字列 target が必要"
    return None


@contextmanager
def _approval_lock(adir: str, deadline: Optional[float] = None) -> Iterator[None]:
    os.makedirs(adir, mode=0o700, exist_ok=True)
    lock_path = os.path.join(adir, ".approval.lock")
    with open(lock_path, "a+", encoding="utf-8") as lock_f:
        if deadline is None:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
        else:
            while True:
                try:
                    fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise TimeoutError("approval lock deadline exceeded")
                    time.sleep(0.01)
        try:
            yield
        finally:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)


def _call_pr_fetcher(fn: Callable[..., object], owner: str, repo: str, num: str, deadline: Optional[float]) -> object:
    rem = 3.0 if deadline is None else min(3.0, deadline - time.monotonic())
    if deadline is not None and rem <= 0.05:
        return None
    try:
        return fn(owner, repo, num, timeout=rem)
    except TypeError as exc:
        msg = str(exc)
        if "unexpected keyword argument" in msg and "'timeout'" in msg:
            return fn(owner, repo, num)
        raise


def _write_json_atomic(path: str, data: Dict[str, object]) -> None:
    d = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(prefix=".appr.", suffix=".tmp", dir=d)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
            f.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def parse_iso_dt(s: str) -> Optional[datetime.datetime]:
    if not s:
        return None
    txt = str(s).strip()
    try:
        dt = datetime.datetime.fromisoformat(txt.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.timezone.utc)
        return dt.astimezone(datetime.timezone.utc)
    except ValueError:
        return None


def parse_github_origin_slug(url_str: str) -> str:
    u = (url_str or "").strip()
    if not u:
        return ""
    if "://" in u:
        try:
            parsed = urlparse(u)
        except ValueError:
            return ""
        if (parsed.hostname or "").lower() != "github.com":
            return ""
        pm = URL_GITHUB_PATH_RE.match(parsed.path or "")
        return f"{pm.group(1)}/{pm.group(2)}".lower() if pm else ""
    sm = SCP_GITHUB_RE.match(u)
    return f"{sm.group(1)}/{sm.group(2)}".lower() if sm else ""


def git_repo_root(path_str: str) -> str:
    """path_str が有効な Git 作業ツリーまたは .git ディレクトリ内の場合のみ正規化ルートを返し、Git 外なら空文字を返す。"""
    try:
        p = os.path.realpath(os.path.expanduser(path_str))
        if not os.path.isdir(p):
            return ""
        r = subprocess.run(["git", "-C", p, "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=2)
        top = (r.stdout or "").strip()
        if r.returncode == 0 and top:
            return os.path.realpath(top)
        rb = subprocess.run(["git", "-C", p, "rev-parse", "--is-inside-git-dir"], capture_output=True, text=True, timeout=2)
        if rb.returncode == 0 and (rb.stdout or "").strip() == "true":
            return os.path.dirname(p) if os.path.basename(p) == ".git" else p
        return ""
    except Exception:
        return ""


def origin_slug_of_dir(path_str: str) -> str:
    try:
        p = os.path.realpath(os.path.expanduser(path_str))
        if not os.path.isdir(p):
            return ""
        r = subprocess.run(["git", "-C", p, "config", "--get", "remote.origin.url"], capture_output=True, text=True, timeout=2)
        u = (r.stdout or "").strip()
    except Exception:
        return ""
    return parse_github_origin_slug(u)


def _normalize_push_url(raw_url: str, base_dir: str) -> str:
    u = (raw_url or "").strip()
    if not u:
        return ""
    if u.startswith("file://"):
        try:
            p = urlparse(u).path or ""
            return "file://" + os.path.realpath(p) if p else u
        except ValueError:
            return u
    if u.startswith(("/", "./", "../", "~")) or ("://" not in u and ":" not in u):
        exp = os.path.expanduser(u)
        return os.path.realpath(exp if os.path.isabs(exp) else os.path.join(base_dir, exp))
    return u


def origin_push_url_of_dir(path_str: str) -> str:
    try:
        p = os.path.realpath(os.path.expanduser(path_str))
        if not os.path.isdir(p):
            return ""
        r = subprocess.run(["git", "-C", p, "remote", "get-url", "--push", "--all", "--", "origin"], capture_output=True, text=True, timeout=2)
        if r.returncode != 0:
            return ""
        urls = list(dict.fromkeys(_normalize_push_url(ln, p) for ln in (r.stdout or "").splitlines() if ln.strip()))
        return urls[0] if len(urls) == 1 else ""
    except Exception:
        return ""


def origin_push_slug_of_dir(path_str: str) -> str:
    pu = origin_push_url_of_dir(path_str)
    return parse_github_origin_slug(pu) if pu else ""


def _valid_force_push_ref(ref_str: str) -> bool:
    if (
        not ref_str or ref_str in ("-", "HEAD", "FETCH_HEAD", "ORIG_HEAD", "MERGE_HEAD", "AUTO_MERGE")
        or ref_str.startswith(("-", "@")) or ref_str.endswith("_HEAD") or HEX_OID_RE.fullmatch(ref_str)
        or re.search(r"[\s\x00-\x1f\x7f*?:\[]", ref_str)
    ):
        return False
    try:
        if ref_str.startswith("refs/"):
            if not ((ref_str.startswith("refs/heads/") and len(ref_str) > 11) or (ref_str.startswith("refs/tags/") and len(ref_str) > 10)):
                return False
            return subprocess.run(["git", "check-ref-format", ref_str], capture_output=True, text=True, timeout=2).returncode == 0
        return subprocess.run(["git", "check-ref-format", "--branch", ref_str], capture_output=True, text=True, timeout=2).returncode == 0
    except Exception:
        return False


def canonical_force_push_ref(ref_str: str) -> str:
    if ref_str.startswith(("refs/heads/", "refs/tags/")):
        return ref_str
    return f"refs/heads/{ref_str}"


def encode_pr_merge_key(pr_slug: str, pr_num: str, head_sha: str) -> str:
    return "pr-merge-v1:" + json.dumps([f"{pr_slug.lower()}#{pr_num}", head_sha.lower()], ensure_ascii=False, separators=(",", ":"))


def decode_pr_merge_key(raw_key: str) -> Optional[Tuple[str, str]]:
    if not raw_key.startswith("pr-merge-v1:"):
        return None
    try:
        arr = json.loads(raw_key[len("pr-merge-v1:") :])
        if isinstance(arr, list) and len(arr) == 2 and isinstance(arr[0], str) and isinstance(arr[1], str):
            return (arr[0].lower(), arr[1].lower())
    except ValueError:
        pass
    return None


def parse_pr_merge_target(raw_target: str) -> Optional[Tuple[str, str, str]]:
    s = (raw_target or "").strip().rstrip("/")
    pm = PR_URL_RE.fullmatch(s)
    if pm:
        return pm.groups()
    sm = SLUG_NUM_RE.fullmatch(s)
    if sm:
        return sm.groups()
    return None


RemoteShaFetcher = Optional[Callable[[str, str, str], str]]
PrMetaFetcher = Optional[Callable[[str, str, str], Dict[str, str]]]
PrDiffEquivChecker = Optional[Callable[..., bool]]


def _call_diff_equiv_checker(
    fn: Callable[..., bool], owner: str, repo: str, num: str, base_ref: str,
    approved_sha: str, current_sha: str, expected_diff_sha256: str, deadline: Optional[float], base_sha: str = "",
) -> bool:
    rem = 5.0 if deadline is None else min(5.0, deadline - time.monotonic())
    if deadline is not None and rem <= 0.05:
        return False
    args = (owner, repo, num, base_ref, approved_sha, current_sha, expected_diff_sha256)
    try:
        return bool(fn(*args, timeout=rem, base_sha=base_sha))
    except TypeError:
        try:
            return bool(fn(*args, timeout=rem))
        except TypeError:
            return bool(fn(*args))
    except Exception:
        return False


def _extract_pr_state_sha(raw_state: str) -> str:
    """ボード項目の state（生 SHA、'<7+桁SHA>:<base>:<draft|ready>'、または '<repo>#<num>@<7+桁SHA>'）から SHA 部分を抽出する。"""
    s = (raw_state or "").strip()
    if not s:
        return ""
    if HEX_OID_RE.fullmatch(s):
        return s.lower()
    head_part = s.split(":", 1)[0].strip()
    if ":" in s and HEX_OID_RE.fullmatch(head_part):
        return head_part.lower()
    m_at = re.match(r"^[A-Za-z0-9_./-]+#\d+@([0-9a-fA-F]{7,40})(?:\s|$)", s)
    if m_at:
        return m_at.group(1).lower()
    return ""


def _extract_pr_state_base(raw_state: str) -> str:
    """ボード項目の state（'<SHA>:<base>:<draft|ready>'）から base ブランチ名を抽出する。"""
    s = (raw_state or "").strip()
    if ":" not in s:
        return ""
    parts = s.split(":")
    if len(parts) >= 2 and HEX_OID_RE.fullmatch(parts[0].strip()):
        return parts[1].strip()
    return ""


def _sha_compatible(a: str, b: str) -> bool:
    al, bl = a.lower(), b.lower()
    if len(al) == len(bl):
        return al == bl
    short, full = (al, bl) if len(al) < len(bl) else (bl, al)
    return len(short) >= 7 and full.startswith(short)


def resolve_pr_merge_head_sha(
    owner: str, repo: str, pr_num: str, board_sha: str, arg_head_sha: str,
    remote_sha_fetcher: RemoteShaFetcher = None, pr_diff_equiv_checker: PrDiffEquivChecker = None,
    base_ref: str = "", expected_diff_sha256: str = "", deadline: Optional[float] = None, base_sha: str = "",
) -> str:
    """PR merge トークン発行時に束縛する完全長 head SHA を検証・確定する。"""
    arg_clean = (arg_head_sha or "").strip().lower()
    if arg_head_sha and not FULL_HEX_OID_RE.fullmatch(arg_clean):
        sys.exit(f"--head-sha の形式が不正です（40〜64 桁の 16 進コミット SHA を指定してください）: {arg_head_sha}")
    if not board_sha and not arg_clean:
        sys.exit("PR の merge 承認トークン発行には承認時点の期待 head SHA（ボード項目の state / headRefOid、または --head-sha <40桁SHA>）が必要です")
    remote_sha = remote_sha_fetcher(owner, repo, pr_num) if remote_sha_fetcher else ""
    if not remote_sha:
        sys.exit(f"GitHub API から {owner}/{repo}#{pr_num} の現在 head SHA を取得できないため merge 承認レコードを発行できません")
    if arg_clean and arg_clean != remote_sha:
        sys.exit(f"指定された --head-sha ({arg_clean}) と現在の PR head SHA ({remote_sha}) が一致しません")
    if board_sha and not _sha_compatible(board_sha, remote_sha):
        diff_unchanged = bool(
            pr_diff_equiv_checker is not None and base_ref
            and _call_diff_equiv_checker(pr_diff_equiv_checker, owner, repo, pr_num, base_ref, board_sha, remote_sha, expected_diff_sha256, deadline, base_sha=base_sha)
        )
        if not diff_unchanged:
            if board_sha and arg_clean and not _sha_compatible(board_sha, arg_clean):
                sys.exit(f"ボード項目の承認時点 state ({board_sha}) と --head-sha ({arg_clean}) が一致しません")
            sys.exit(f"ボード承認時点の head SHA ({board_sha}) と現在の PR head SHA ({remote_sha}) が一致しません（承認後に実質差分が変わるコミットが追加されたか、差分不変を確認できませんでした）")
    return remote_sha


def encode_git_force_push_key(kind: str, repo_id: str, ref_id: str, push_url: str = "") -> str:
    canon_ref = canonical_force_push_ref(ref_id)
    arr = [kind, repo_id, canon_ref, push_url] if kind == "dir" else [kind, repo_id, canon_ref]
    return "git-force-push-v1:" + json.dumps(arr, ensure_ascii=False, separators=(",", ":"))


def _parse_repo_ref_target(
    raw: str,
    ref_validator,
    action_label: str,
    allow_ambiguous_check: bool = False,
) -> Optional[Tuple[str, str, str, str]]:
    s = (raw or "").strip()
    if not s or SCHEME_RE.match(s) or s.startswith(("pr-merge-v1:", "gh-pr-merge:", "git-force-push-v1:", "git-force-push:")):
        return None
    if "@" not in s:
        return None

    if s.startswith(("/", ".", "~")):
        matches: List[Tuple[str, str, str]] = []
        for idx, ch in enumerate(s):
            if ch != "@":
                continue
            cand_dir = s[:idx]
            cand_ref = s[idx + 1 :]
            if cand_dir and ref_validator(cand_ref) and os.path.isdir(os.path.expanduser(cand_dir)):
                canon = git_repo_root(cand_dir)
                if canon:
                    matches.append((cand_dir, canon, cand_ref))
        if len(matches) > 1:
            unique_pairs = {(m[1], m[2]) for m in matches}
            if len(unique_pairs) > 1:
                if allow_ambiguous_check:
                    sys.exit(f"{action_label} のパスとブランチの '@' 区切りが曖昧です: {raw}")
                return None
        if len(matches) >= 1:
            best_dir, best_canon, best_ref = matches[0]
            return ("dir", best_canon, best_ref, best_dir)
        cand_dir, _, cand_ref = s.rpartition("@")
        if not cand_dir or not ref_validator(cand_ref):
            return None
        return ("dir", "", cand_ref, cand_dir)

    cand_slug, _, cand_ref = s.partition("@")
    if re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", cand_slug) and ref_validator(cand_ref):
        return ("slug", cand_slug.lower(), cand_ref, cand_slug)
    return None


def parse_git_force_push_target(raw: str, allow_ambiguous_check: bool = False) -> Optional[Tuple[str, str, str, str]]:
    """git push --force 用の公開指定 <owner/repo>@<ref> または <repo_dir>@<ref> を解析する。"""
    return _parse_repo_ref_target(raw, _valid_force_push_ref, "git push --force", allow_ambiguous_check)


def _norm_local_path(raw_p: str) -> str:
    return os.path.normcase(os.path.realpath(os.path.expanduser(raw_p)))


def _canonical_target_key(raw_key: str) -> str:
    x = str(raw_key or "")
    if x.startswith(("pr-merge-v1:", "gh-pr-merge:", "git-force-push-v1:", "git-force-push:")):
        return x
    if not SCHEME_RE.match(x):
        tm = TOOL_PREFIX_RE.match(x)
        if tm:
            prefix, raw_p = tm.groups()
            if raw_p.startswith(("/", ".", "~")):
                return f"{prefix.lower()}:{os.path.normcase(raw_p)}"
            return f"{prefix.lower()}:{raw_p.lower()}"
        if (os.path.sep in x or "/" in x or x.startswith((".", "~"))) and not re.fullmatch(
            r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:#\d+|@.+)?", x
        ):
            return os.path.normcase(x)
    return x.lower()


def normalize_targets(raw: str) -> Set[str]:
    s = (raw or "").strip()
    if not s:
        return set()

    # pr-merge-v1: / git-force-push-v1: 構造化キーは JSON タプルで一意表現し、
    # パスや ref 内の '@' 衝突および他コマンド引数との交差を排除する
    if s.startswith(("pr-merge-v1:", "gh-pr-merge:", "git-force-push-v1:", "git-force-push:")):
        return {s}

    tm_local = TOOL_PREFIX_RE.match(s) if not SCHEME_RE.match(s) else None
    is_tool_local = bool(tm_local and tm_local.group(2).startswith(("/", ".", "~")))
    is_plain_local = bool(
        not SCHEME_RE.match(s)
        and not tm_local
        and (os.path.sep in s or "/" in s or s.startswith((".", "~")))
        and not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:#\d+|@.+)?", s)
    )
    out: Set[str] = set() if (is_tool_local or is_plain_local) else {s.lower()}
    s_no_slash = s.rstrip("/")

    for pm in PR_URL_RE.finditer(s_no_slash):
        o, r, n = pm.groups()
        out.add(f"https://github.com/{o}/{r}/pull/{n}".lower())
        out.add(f"{o}/{r}#{n}".lower())
    for im in ISSUE_URL_RE.finditer(s_no_slash):
        o, r, n = im.groups()
        out.add(f"https://github.com/{o}/{r}/issues/{n}".lower())
        out.add(f"{o}/{r}#{n}".lower())

    sm = SLUG_NUM_RE.match(s)
    if sm:
        o, r, n = sm.groups()
        out.add(f"{o}/{r}#{n}".lower())
        out.add(f"https://github.com/{o}/{r}/pull/{n}".lower())
        out.add(f"https://github.com/{o}/{r}/issues/{n}".lower())

    if not SCHEME_RE.match(s):
        tm = tm_local
        if tm:
            prefix, raw_p = tm.groups()
            if raw_p.startswith(("/", ".", "~")):
                out.add(f"{prefix.lower()}:{os.path.normcase(raw_p)}")
                try:
                    out.add(f"{prefix.lower()}:{_norm_local_path(raw_p)}")
                except OSError:
                    pass
            else:
                out.add(f"{prefix.lower()}:{raw_p.lower()}")
        elif os.path.sep in s or "/" in s or s.startswith(".") or s.startswith("~"):
            if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:#\d+|@.+)?", s):
                out.add(os.path.normcase(s))
                try:
                    out.add(_norm_local_path(s))
                except OSError:
                    pass
    return out


def _parse_valid_ts(val: object) -> Optional[float]:
    if isinstance(val, bool):
        return None
    try:
        ts = float(val)  # type: ignore[arg-type]
    except (TypeError, ValueError, OverflowError):
        return None
    if not math.isfinite(ts) or ts <= 0:
        return None
    return ts


def _transcript_pretool_outcome(transcript_path: str, tool_use_id: str) -> str:
    """transcript_path 全体を走査し、tool_use_id に実実行結果が 1 件でもあれば 'executed'、
    Claude Code の PreToolUse フック拒否のみであれば 'pretool_blocked'、まだ記録が無ければ 'pending' を返す。"""
    tu = (tool_use_id or "").strip()
    tp = (transcript_path or "").strip()
    if not tu or not tp or not os.path.isfile(tp):
        return "pending"
    saw_pretool_block = False
    try:
        with open(tp, encoding="utf-8", errors="replace") as f:
            for line in f:
                if tu not in line or '"tool_result"' not in line:
                    continue
                try:
                    e = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(e, dict) or e.get("type") != "user" or e.get("isSidechain"):
                    continue
                tur = e.get("toolUseResult")
                msg = e.get("message")
                content = msg.get("content") if isinstance(msg, dict) else None
                if not isinstance(content, list):
                    continue
                for blk in content:
                    if not isinstance(blk, dict) or blk.get("type") != "tool_result":
                        continue
                    if str(blk.get("tool_use_id") or "").strip() != tu:
                        continue
                    raw_c = blk.get("content")
                    if isinstance(raw_c, str):
                        txt = raw_c
                    elif isinstance(raw_c, list):
                        txt = "\n".join(
                            str(x.get("text") or "") for x in raw_c if isinstance(x, dict)
                        )
                    else:
                        txt = str(raw_c or "")
                    is_pretool_tur = isinstance(tur, str) and tur.lstrip().startswith("Error: PreToolUse:")
                    if bool(blk.get("is_error")) and is_pretool_tur and txt.lstrip().startswith("PreToolUse:"):
                        saw_pretool_block = True
                    elif not bool(blk.get("is_error")):
                        return "executed"
    except OSError:
        return "pending"
    return "pretool_blocked" if saw_pretool_block else "pending"


def _restore_pretool_reserved(path: str, obj: Dict[str, object]) -> None:
    obj["state"] = STATE_AVAILABLE
    for k in ("reservedAt", "leaseUntil", "invocationId", "releasable", "pretoolReserved", "reservedToolUseId", "reservedTranscriptPath", "reservedPost"):
        obj.pop(k, None)
    _write_json_atomic(path, obj)


def _purge_locked(adir: str, now_ts: float) -> None:
    if not os.path.isdir(adir):
        return
    for fn in os.listdir(adir):
        if not fn.endswith(".json"):
            continue
        p = os.path.join(adir, fn)
        try:
            with open(p, encoding="utf-8") as f:
                obj = json.load(f)
            if not isinstance(obj, dict):
                continue
            exp_ts = _parse_valid_ts(obj.get("expiresAt"))
            if exp_ts is None or exp_ts <= now_ts:
                os.unlink(p)
                continue
            if obj.get("state") == STATE_RESERVED:
                lease_ts = _parse_valid_ts(obj.get("leaseUntil"))
                if obj.get("pretoolReserved") is True:
                    outcome = _transcript_pretool_outcome(
                        str(obj.get("reservedTranscriptPath") or ""),
                        str(obj.get("reservedToolUseId") or ""),
                    )
                    if outcome == "pretool_blocked":
                        if not obj.get("revokedAfterReserve") and _is_board_reply_still_active(obj):
                            _restore_pretool_reserved(p, obj)
                        else:
                            os.unlink(p)
                        continue
                    # Fail-closed: 実実行済み、または PreToolUse 拒否の証明がないままリース満了した予約は削除する（時間だけで復活させない）
                    if outcome == "executed" or lease_ts is None or lease_ts <= now_ts:
                        os.unlink(p)
                        continue
                else:
                    # Fail-closed: non-pretool expired or malformed RESERVED leases are deleted.
                    if lease_ts is None or lease_ts <= now_ts:
                        os.unlink(p)
        except Exception:
            pass


def purge_expired(adir: str, now_ts: float) -> None:
    _purge_locked(adir, now_ts)


def extract_item_scopes(item: dict, doc_id: str) -> Tuple[Set[str], Set[str]]:
    """(関連スコープ集合, merge 照合用の主対象 PR slug#N 集合) を返す。"""
    scopes: Set[str] = set()
    primary_pr_refs: Set[str] = set()

    primary_url = str(item.get("url") or "").strip().rstrip("/")
    for pm in PR_URL_RE.finditer(primary_url):
        o, r, n = pm.groups()
        primary_pr_refs.add(f"{o}/{r}#{n}".lower())
    had_url_pr = bool(primary_pr_refs)

    texts = [primary_url, str(item.get("work") or "")]
    for lk in item.get("links") or []:
        u = lk.get("url") if isinstance(lk, dict) else lk
        if isinstance(u, str):
            texts.append(u)

    for raw in texts:
        t = raw.strip()
        if not t:
            continue
        scopes |= normalize_targets(t)
        for pm in PR_URL_RE.finditer(t):
            o, r, _n = pm.groups()
            slug = f"{o}/{r}".lower()
            scopes.add(slug)
            scopes.add(f"gh-release:{slug}")
        for im in ISSUE_URL_RE.finditer(t):
            o, r, _n = im.groups()
            slug = f"{o}/{r}".lower()
            scopes.add(slug)
            scopes.add(f"gh-release:{slug}")
        for gm in GH_REPO_URL_RE.finditer(t):
            o, r = gm.groups()
            r_clean = re.sub(r"\.git$", "", r)
            slug = f"{o}/{r_clean}".lower()
            scopes.add(slug)
            scopes.add(f"gh-release:{slug}")
        for sm in SLACK_URL_RE.finditer(t):
            scopes.add(sm.group(1).lower())
        for cm in CHATWORK_URL_RE.finditer(t):
            scopes.add(cm.group(1).lower())

    explicit_repo = str(item.get("repo") or "").strip()
    if SLUG_ONLY_RE.fullmatch(explicit_repo):
        slug_exp = explicit_repo.lower()
        scopes.add(slug_exp)
        scopes.add(f"gh-release:{slug_exp}")
        if doc_id.startswith("pr-") and not had_url_pr:
            tail_num = doc_id.rsplit("-", 1)[-1]
            if tail_num.isdigit():
                primary_pr_refs.add(f"{slug_exp}#{tail_num}")
                scopes |= normalize_targets(f"{slug_exp}#{tail_num}")
                had_url_pr = True

    m_pr = UNAMBIGUOUS_BOARD_PR_ID_RE.match(doc_id)
    if m_pr:
        o, r, n = m_pr.groups()
        slug = f"{o}/{r}".lower()
        if doc_id.startswith("pr-") and not had_url_pr:
            primary_pr_refs.add(f"{slug}#{n}")
        if not had_url_pr:
            scopes |= normalize_targets(f"{slug}#{n}")
            scopes.add(slug)
            scopes.add(f"gh-release:{slug}")

    if doc_id.lower().startswith("issue-") and not m_pr and not AMBIGUOUS_BOARD_PR_ID_RE.match(doc_id):
        scopes.add(doc_id[6:].lower())

    sm_doc = SLACK_DOC_RE.match(doc_id)
    if sm_doc:
        scopes.add(sm_doc.group(1).lower())

    cm_doc = CHATWORK_DOC_RE.match(doc_id)
    if cm_doc:
        scopes.add(cm_doc.group(1).lower())

    full_blob = " ".join(texts + [str(item.get("title") or ""), str(item.get("detail") or ""), doc_id])
    for lid in LINEAR_ID_RE.findall(full_blob):
        scopes.add(lid.lower())
    for em in EMAIL_RE.findall(full_blob):
        scopes.add(em.lower())

    return scopes, primary_pr_refs


def requested_scopes(raw_target: str, requested_norm: Set[str], action: str = "") -> Tuple[Set[str], Set[str], bool]:
    """要求された --target から (照合用スコープ, slug#N 集合, ローカルディレクトリ指定か) を返す。"""
    req_scopes = set(requested_norm)
    req_numbered: Set[str] = set()
    s = raw_target.strip().rstrip("/")
    for pm in PR_URL_RE.finditer(s):
        o, r, n = pm.groups()
        req_numbered.add(f"{o}/{r}#{n}".lower())
    for im in ISSUE_URL_RE.finditer(s):
        o, r, n = im.groups()
        req_numbered.add(f"{o}/{r}#{n}".lower())
    sm = SLUG_NUM_RE.match(s)
    if sm:
        o, r, n = sm.groups()
        req_numbered.add(f"{o}/{r}#{n}".lower())

    cand_dir = ""
    gm = parse_git_force_push_target(raw_target) if action == "force_push" else None
    if gm:
        if gm[0] == "dir":
            cand_dir = gm[3]
        else:
            req_scopes.add(gm[1])
    elif not SCHEME_RE.match(s):
        tm = TOOL_PREFIX_RE.match(s)
        if tm and tm.group(2).startswith(("/", ".", "~")):
            cand_dir = tm.group(2)
        elif os.path.sep in s or s.startswith(".") or s.startswith("~"):
            if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:#\d+|@.+)?", s):
                cand_dir = s
    is_local_dir = False
    if cand_dir:
        is_local_dir = os.path.isdir(os.path.expanduser(cand_dir))
        if action == "force_push":
            pslug = origin_push_slug_of_dir(cand_dir)
            if pslug:
                req_scopes.add(pslug)
        else:
            slug = origin_slug_of_dir(cand_dir)
            if slug:
                req_scopes.add(slug)
    return req_scopes, req_numbered, is_local_dir


def validate_merge_target(raw_target: str) -> Set[str]:
    """action == 'merge' の --target を検証し、発行トークンに格納する厳密な正規化集合を返す。"""
    s = (raw_target or "").strip()
    pm = PR_URL_RE.fullmatch(s.rstrip("/"))
    if pm:
        o, r, n = pm.groups()
        return {f"{o}/{r}#{n}".lower(), f"https://github.com/{o}/{r}/pull/{n}".lower()}
    sm = SLUG_NUM_RE.fullmatch(s)
    if sm:
        o, r, n = sm.groups()
        return {f"{o}/{r}#{n}".lower(), f"https://github.com/{o}/{r}/pull/{n}".lower()}
    sys.exit(f"merge の --target には PR（owner/repo#番号 または PR URL）を指定してください: {raw_target}")


def validate_force_push_target(raw_target: str) -> Set[str]:
    """action == 'force_push' の --target を検証し、発行トークンに格納する厳密な正規化集合を返す。"""
    s = (raw_target or "").strip()
    fp = parse_git_force_push_target(s, allow_ambiguous_check=True)
    if fp:
        kind, repo_id, ref_id, raw_repo = fp
        push_url = ""
        if kind == "dir":
            if not os.path.isdir(os.path.expanduser(raw_repo)):
                sys.exit(f"force_push の対象ディレクトリが存在しません: {raw_repo}")
            if not repo_id:
                sys.exit(f"force_push の対象ディレクトリは Git リポジトリではありません: {raw_repo}")
            push_url = origin_push_url_of_dir(repo_id)
            if not push_url:
                sys.exit(f"force_push の対象リポジトリに単一の origin push URL が設定されていません: {raw_repo}")
        return {encode_git_force_push_key(kind, repo_id, ref_id, push_url)}
    sys.exit(
        "force_push の --target にはリポジトリ束縛付きの有効な宛先ブランチ/ref"
        f"（owner/repo@ブランチ または /path/to/repo@ブランチ）を指定してください: {raw_target}"
    )


def _primary_github_numbered_refs(item: Dict[str, object], clean_id: str, item_pr_numbered: Set[str]) -> Set[str]:
    """項目の主 URL（および一意な pr-/issue- ID）が指す主対象 GitHub PR/Issue (owner/repo#N) 集合を返す（参考 links は含めない）。"""
    refs: Set[str] = set(item_pr_numbered)
    primary_url = str(item.get("url") or "").strip().rstrip("/")
    for im in ISSUE_URL_RE.finditer(primary_url):
        o, r, n = im.groups()
        refs.add(f"{o}/{r}#{n}".lower())
    if not refs:
        m_unamb = UNAMBIGUOUS_BOARD_PR_ID_RE.match(clean_id)
        if m_unamb:
            o, r, n = m_unamb.groups()
            refs.add(f"{o}/{r}#{n}".lower())
    return refs


def validate_item_choice_bindings_scope(
    doc_id: str,
    item: Dict[str, object],
    cb_val: object,
    choices: object = None,
    require_choices: bool = False,
    allow_all_deleted: bool = False,
    scope_known: bool = True,
) -> Optional[str]:
    """ボード項目の choiceBindings について、choices キー整合・target 構文・項目の PR 番号およびスコープ整合を一括検証する（SSOT）。"""
    err = validate_choice_bindings(
        cb_val,
        choices=choices,
        require_choices=require_choices,
        allow_all_deleted=allow_all_deleted,
    )
    if err:
        return err
    live_cb = strip_tombstones_dict(cb_val)
    if not live_cb:
        return None

    clean_id = (doc_id or "").strip()
    item_scopes, item_numbered = extract_item_scopes(item, clean_id)
    primary_gh_numbered = _primary_github_numbered_refs(item, clean_id, item_numbered)
    is_local_origin_doc = clean_id.startswith(("chat-", "note-"))
    doc_pr_m = re.match(r"^pr-.+-(\d+)$", clean_id)
    doc_pr_num = doc_pr_m.group(1) if doc_pr_m else ""
    if AMBIGUOUS_BOARD_PR_ID_RE.match(clean_id) and scope_known and not primary_gh_numbered and not item_scopes:
        return f"主 URL のないハイフン入りボード項目 ID からは owner/repo を一意に特定できません（url を指定してください）: {clean_id}"

    for k_lbl, b_obj in live_cb.items():
        if not isinstance(b_obj, dict):
            continue
        act = str(b_obj.get("action") or "").strip()
        raw_target = str(b_obj.get("target") or "").strip()
        if act == "merge":
            pr_p = parse_pr_merge_target(raw_target)
            if not pr_p:
                return f"choiceBindings[{k_lbl!r}] の merge target には PR（owner/repo#番号 または PR URL）を指定してください: {raw_target}"
            req_pr_ref = f"{pr_p[0]}/{pr_p[1]}#{pr_p[2]}".lower()
            req_pr_num = pr_p[2]
            if item_numbered and req_pr_ref not in item_numbered:
                return (
                    f"choiceBindings[{k_lbl!r}] の対象 PR（{req_pr_ref}）が項目の対象 PR（{sorted(item_numbered)}）と一致しません"
                    "（別 PR の判断は相乗りさせず新しい項目にしてください）"
                )
            if doc_pr_num and req_pr_num != doc_pr_num:
                return (
                    f"choiceBindings[{k_lbl!r}] の PR 番号（#{req_pr_num}）が項目 ID（{clean_id}）の PR 番号（#{doc_pr_num}）と一致しません"
                    "（別 PR の判断は相乗りさせず新しい項目にしてください）"
                )
            if scope_known and item_scopes and not is_local_origin_doc:
                norm_m = {req_pr_ref, f"https://github.com/{pr_p[0]}/{pr_p[1]}/pull/{pr_p[2]}".lower()}
                req_sc, _, _ = requested_scopes(raw_target, norm_m, action="merge")
                if not (item_scopes & req_sc):
                    return f"choiceBindings[{k_lbl!r}] の対象 PR（{raw_target}）が項目のスコープ（{sorted(item_scopes)}）と一致しません"
        elif act == "force_push":
            fp = parse_git_force_push_target(raw_target)
            if not fp:
                return (
                    f"choiceBindings[{k_lbl!r}] の force_push target にはリポジトリ束縛付きの宛先ブランチ/ref"
                    f"（owner/repo@ブランチ または /path/to/repo@ブランチ）を指定してください: {raw_target}"
                )
            item_branch = str(item.get("headRefName") or item.get("branch") or "").strip()
            if item_branch and (not _valid_force_push_ref(item_branch) or canonical_force_push_ref(fp[2]) != canonical_force_push_ref(item_branch)):
                return f"choiceBindings[{k_lbl!r}] のブランチ（{fp[2]}）とボード項目のブランチ（{item_branch}）が一致しません"
            if scope_known and fp[0] == "slug" and item_scopes and not is_local_origin_doc:
                if fp[1] not in item_scopes:
                    return f"choiceBindings[{k_lbl!r}] のリポジトリ（{fp[1]}）が項目のスコープ（{sorted(item_scopes)}）と一致しません"
        else:
            norm_t = normalize_targets(raw_target)
            if not norm_t:
                return f"choiceBindings[{k_lbl!r}] の target を正規化できません: {raw_target}"
            linear_grounded = False
            if act == "external_post" and raw_target.lower().startswith("linear-team:"):
                lt_val = raw_target.split(":", 1)[1].strip()
                if not lt_val or not re.fullmatch(r"[A-Za-z0-9_](?:[A-Za-z0-9_.-]*[A-Za-z0-9_-])?", lt_val):
                    return f"choiceBindings[{k_lbl!r}] の linear-team: キーが不正です: {raw_target}"
                if scope_known and not _is_linear_team_grounded(item, lt_val):
                    return f"choiceBindings[{k_lbl!r}] の Linear チーム（{lt_val}）の根拠（Linear Team URL または linear-team:{lt_val}）が項目にありません"
                linear_grounded = True
            req_sc, req_num_sc, _ = requested_scopes(raw_target, norm_t, action=act)
            if req_num_sc and not is_local_origin_doc:
                if doc_pr_num and not any(r.endswith(f"#{doc_pr_num}") for r in req_num_sc):
                    return (
                        f"choiceBindings[{k_lbl!r}] の対象番号（{sorted(req_num_sc)}）が項目 ID（{clean_id}）の PR 番号（#{doc_pr_num}）と一致しません"
                        "（別 PR の判断は相乗りさせず新しい項目にしてください）"
                    )
                if primary_gh_numbered and not (primary_gh_numbered & req_num_sc):
                    return (
                        f"choiceBindings[{k_lbl!r}] の対象番号（{sorted(req_num_sc)}）が項目の主対象（{sorted(primary_gh_numbered)}）と一致しません"
                        "（参考 links の別 PR/Issue は対象にできません）"
                    )
            if scope_known and item_scopes and not is_local_origin_doc and not linear_grounded:
                if not (item_scopes & req_sc):
                    return f"choiceBindings[{k_lbl!r}] の target（{raw_target}）が項目のスコープ（{sorted(item_scopes)}）と一致しません"
    return None


def _is_linear_team_grounded(item: Dict[str, object], lt_val: str) -> bool:
    lt_low = lt_val.lower()
    url_str = str(item.get("url") or "")
    body_str = "\n".join(str(item.get(k) or "") for k in ("ask", "detail"))
    url_teams = {
        m.group(1).rstrip(".").lower()
        for m in re.finditer(r"https?://linear\.app/[^/\s]+/team/([A-Za-z0-9_.-]+)(?:/|[\s)>\]\"']|$)", url_str, re.I)
        if m.group(1).rstrip(".")
    }
    tag_teams = {
        m.group(1).rstrip(".").lower()
        for m in re.finditer(r"(?<![A-Za-z0-9_./-])linear-team:([A-Za-z0-9_.-]+)(?![A-Za-z0-9_.-])", body_str, re.I)
        if m.group(1).rstrip(".")
    }
    return lt_low in (url_teams | tag_teams)


def is_subsession_transcript(transcript_path: str) -> bool:
    """トランスクリプトから作業セッション（create_session 子セッション・サブエージェント・セッション間起動）か判定する。"""
    tp = (transcript_path or "").strip()
    if not tp:
        return False
    if "/subagents/" in tp.replace("\\", "/"):
        return True
    if not os.path.isfile(tp):
        return False
    first_checked = False
    human_count = 0
    saw_user_prompt = False
    try:
        with open(tp, encoding="utf-8", errors="replace") as f:
            for line in f:
                if '"type"' not in line:
                    continue
                try:
                    obj = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(obj, dict) or obj.get("isSidechain") or obj.get("isMeta") or obj.get("sourceToolUseID"):
                    continue
                tp_val = obj.get("type")
                origin = obj.get("origin") if isinstance(obj.get("origin"), dict) else {}
                if tp_val == "attachment":
                    att = obj.get("attachment")
                    att_orig = att.get("origin") if (isinstance(att, dict) and isinstance(att.get("origin"), dict)) else origin
                    if isinstance(att, dict) and att.get("type") == "queued_command" and att_orig.get("kind") == "human":
                        human_count += 1
                    continue
                if tp_val != "user" or "toolUseResult" in obj:
                    continue
                msg = obj.get("message")
                content = msg.get("content") if isinstance(msg, dict) else None
                if isinstance(content, list) and content and isinstance(content[0], dict) and content[0].get("type") == "tool_result":
                    continue
                saw_user_prompt = True
                if not first_checked:
                    first_checked = True
                    cp = str(obj.get("clientPlatform") or "")
                    if cp in ("claude_code_mcp_seed", "claude_code_mcp") or origin.get("kind") == "task-notification":
                        return True
                    if isinstance(content, str) and content.lstrip().startswith("<cross-session-message"):
                        return True
                if origin.get("kind") == "human":
                    human_count += 1
    except OSError:
        return False
    return saw_user_prompt and human_count == 0


def _exact_target_in_text(cand: str, text: str) -> bool:
    c = (cand or "").strip().lower().rstrip("/")
    if not c or c.startswith(("pr-merge-v1:", "gh-pr-merge:", "git-force-push-v1:", "git-force-push:")):
        return False
    return bool(re.search(rf"(?<![a-z0-9_./:@#-]){re.escape(c)}(?!\.[a-z0-9_]|[a-z0-9_/@#-])", text.lower()))


def _target_mentioned_in_text(raw_target: str, requested_norm: Set[str], text: str) -> bool:
    tl = text.lower()
    rt = (raw_target or "").strip()
    if any(_exact_target_in_text(c, tl) for c in ({rt.lower()} | set(requested_norm))):
        return True
    for cand in ({rt.lower()} | set(requested_norm)):
        if "#" in cand and not cand.startswith("http"):
            slug, num = cand.split("#", 1)
            repo_only = slug.split("/")[-1]
            standalone_hash = bool(re.search(rf"(?<![a-z0-9_./:-])#{re.escape(num)}(?![0-9])", tl))
            if num.isdigit() and (
                standalone_hash or (_exact_target_in_text(repo_only, tl) and bool(re.search(rf"(?<![a-z0-9]){re.escape(num)}(?![0-9])", tl)))
            ):
                return True
    if rt.startswith(("/", ".", "~")):
        base = os.path.basename(rt.rstrip("/"))
        return bool(base and len(base) >= 3 and _exact_target_in_text(base, tl))
    return False


_BOARD_META_LINE_RE = re.compile(
    r"^\s*(?:[-*+・]\s*)?[*_`]{0,3}(?:おすすめ|推奨|根拠|事実|理由|読んだもの|原典|出典|リスク|証明の階段|確認済み|残す先|ペア|つながり"
    r"|(?i:recommended|recommendation|evidence|facts?|reasons?|basis|sources?|risk|proof|cleared|record(?:ed)? (?:to|in)|write[- ]?back to|pair))\b[^:\n：]*[:：]"
)
_DRAFT_DELIM_RE = re.compile(r"^\s*-{3,}(?:\s+[^|\n]*)?\s*$")


def _norm_draft_ws(s: str) -> str:
    return re.sub(r"\s+", " ", str(s or "")).strip()


def _extract_draft_blocks(detail: str) -> List[str]:
    kept = [ln for ln in str(detail or "").replace("\r\n", "\n").split("\n") if not _BOARD_META_LINE_RE.match(ln)]
    d_idx = [i for i, ln in enumerate(kept) if _DRAFT_DELIM_RE.match(ln)]
    labeled_one = len(d_idx) == 1 and bool(re.match(r"^\s*-{3,}\s+\S", kept[d_idx[0]]))
    if len(d_idx) >= 2:
        secs = ["\n".join(kept[d_idx[0] + 1 : d_idx[-1]]).strip()]
    elif labeled_one:
        secs = ["\n".join(kept[d_idx[0] + 1 :]).strip()]
    else:
        secs = ["\n".join(kept).strip()]
    blocks: List[str] = []
    for sec in secs:
        ns = _norm_draft_ws(sec)
        if ns and ns not in blocks:
            blocks.append(ns)
        if len(d_idx) < 2 and not labeled_one:
            for para in re.split(r"\n\s*\n", sec):
                np = _norm_draft_ws(para)
                if np and np not in blocks:
                    blocks.append(np)
    return blocks


_CLOSE_VERB_RE = re.compile(r"\bclose\b|クローズ|閉じ", re.I)
_CHAT_CLOSE_RE = re.compile(
    r"(?<![A-Za-z])(?:close|closed|done|cancel(?:ed|led)?|completed|duplicate|wontfix)(?![A-Za-z])|won't\s+fix|クローズ|閉じ|キャンセル|取消|取り消",
    re.I,
)
_CHAT_CANCEL_RE = re.compile(r"(?<![A-Za-z])(?:cancel(?:ed|led)?|duplicate|wontfix)(?![A-Za-z])|won't\s+fix|キャンセル|取消|取り消", re.I)
_CHAT_DONE_RE = re.compile(r"(?<![A-Za-z])(?:done|completed)(?![A-Za-z])|完了", re.I)
_APPROVE_REVIEW_RE = re.compile(r"(?<![A-Za-z])(?:approve|lgtm)(?![A-Za-z])|(?:pr|プルリク|pull\s*request|レビュー)\s*を?\s*承認", re.I)
_REQ_CHANGES_RE = re.compile(r"request[-_\s]*changes|変更を?要求|修正を?要求|差し戻", re.I)
_REVIEWER_VERB_RE = re.compile(r"(?<![A-Za-z])reviewer(?![A-Za-z])|レビュ[アァ]ー?", re.I)
_OTHER_POST_VERB_RE = re.compile(
    r"(?<![A-Za-z])(?:comment|create|edit|post|reply|send|reviewer)(?![A-Za-z])|コメント|投稿|起票|作成|編集|更新|送信|返信|レビュ[アァ]ー?",
    re.I,
)
_CHAT_MERGE_RE = re.compile(r"(?<![A-Za-z])merge(?![A-Za-z])|マージ", re.I)
_CHAT_FP_RE = re.compile(r"force[-_\s]*push|--force(?:-with-lease)?|強制\s*push", re.I)
_CHAT_DEPLOY_RE = re.compile(
    r"(?<![A-Za-z])(?:deploy|apply|destroy|release|publish|upgrade|install|uninstall)(?![A-Za-z])|デプロイ|リリース|公開",
    re.I,
)
_CHAT_CFG_RE = re.compile(r"config_edit|設定(?:の)?(?:編集|変更|更新|書き換え)", re.I)
_LIST_ITEM_RE = re.compile(r"^\s*(?:[-*+]\s+)?(?:\[(\d+)\]|(\d+)[.)．])\s+(.+)$")
_LIST_APPROVE_RE = re.compile(
    r"(?<![A-Za-z])(?:ok|yes|lgtm|go)(?![A-Za-z])|全部|すべて|全て|承認|進めて|お願い|実行|よろしく|いいよ|良いよ|いいです|了解|承知",
    re.I,
)
_LIST_NEG_RE = re.compile(
    r"見送|保留|やめて|やめる|ダメ|だめ|駄目|不要|いらない|なし|(?:じゃ|では)ない|しない|しません|ません|なくて|ないで|できない|言ってない"
    r"|待って|あとで|後で|また見る|除[いく]|以外|中止|却下|差し戻|(?<![A-Za-z])(?:except|skip|hold|wait|later|stop|no|nope|ng|not)(?![A-Za-z])|don't",
    re.I,
)
_LIST_TARGET_OR_REF_RE = re.compile(
    r"https?://\S+|[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#\d+|[A-Z][A-Z0-9]*-\d+|#\d+|[vV]\d+(?:\.\d+)*|(?<![A-Za-z])(?:pr|issue)\s*\d+",
    re.I,
)
_LIST_UNIT_NUM_RE = re.compile(r"\d+\s*(?:時間|時|分|秒|日|週|ヶ月|か月|月|年|回|個|つ|人|%|％|件)")
_LIST_ALL_WORD_RE = re.compile(r"全部|すべて|全て|全件|(?<![A-Za-z])all(?![A-Za-z])", re.I)
_LIST_SUBSET_RE = re.compile(r"\d+\s*(?:件|個|つ)|だけ|のみ|(?<![A-Za-z])only(?![A-Za-z])|最初|先頭|最後|前半|後半|一部|いくつか", re.I)


def _handles_in_text(body_vals: List[str], text: str) -> bool:
    hs = [h.strip().lstrip("@") for p in body_vals for h in p.split(",") if h.strip().lstrip("@")]
    return bool(hs) and all(re.search(rf"(?<![A-Za-z0-9_./:-])@?{re.escape(h)}(?![A-Za-z0-9_./#:-])", text, re.I) for h in hs)


def _match_list_item_draft(
    item_text: str, raw_target: str, norm_targets: List[str], title_vals: List[str], body_vals: List[str], post_kind: str = ""
) -> bool:
    s = re.sub(r"^\s*(?:[-*+]\s+)?(?:\[\d+\]|\d+[.)．])\s*", "", str(item_text or "").strip())
    m_v = re.match(r"^([^「『(\"'\n]{1,32}?)[:：]\s*", s)
    if m_v and not s.lstrip().startswith(("http://", "https://")) and not s.lstrip().lower().startswith("linear-team:"):
        s = s[m_v.end() :]
    for cand in sorted({raw_target.strip()} | {t.strip() for t in norm_targets if t and not t.startswith(("pr-merge-v1:", "git-force-push-v1:"))}, key=len, reverse=True):
        if cand:
            s = re.sub(re.escape(cand), " ", s, count=1, flags=re.I)
    s = re.sub(r"^\s*(?:[にへをで]\s*)?[^「『(\"'\n]{1,24}?[:：]\s*", "", s).strip().lstrip(":：—–- \t").strip()
    nt, nb = [_norm_draft_ws(x) for x in title_vals], [_norm_draft_ws(x) for x in body_vals]
    if not s:
        return post_kind in ("close", "approve") and not nt and not nb
    quotes = [_norm_draft_ws(qm.group(1) or qm.group(2) or qm.group(3) or "") for qm in re.finditer(r"「([^」]+)」|『([^』]+)』|\"([^\"]+)\"", s)]
    quotes = [q for q in quotes if q]
    rem = _norm_draft_ws(re.sub(r"^[\s—–\-:：/・,、]+|[\s—–\-:：/・,、]+$", "", re.sub(r"「[^」]*」|『[^』]*』|\"[^\"]*\"", " ", s).strip()))
    if len(quotes) == 1 and rem:
        return nt == [quotes[0]] and nb == [rem]
    allowed_one = set(quotes) if (quotes and not rem) else ({_norm_draft_ws(s[1:-1])} if ((s.startswith("(") and s.endswith(")")) or (s.startswith("（") and s.endswith("）"))) else {_norm_draft_ws(s)})
    allowed_one = {x for x in allowed_one if x}
    return bool(allowed_one) and ((not nt and len(nb) == 1 and nb[0] in allowed_one) or (len(nt) == 1 and not nb and nt[0] in allowed_one))


def _matches_external_post_policy(rec: Dict[str, object], post_kind: str, post_parts: Optional[List[str]]) -> bool:
    if rec.get("action") != "external_post" or not post_kind:
        return True
    pol = rec.get("postPolicy")
    if not isinstance(pol, dict):
        return False
    retry_p = rec.get("retryPost")
    if isinstance(retry_p, list) and len(retry_p) == 2:
        norm_cur = None if post_parts is None else [_norm_draft_ws(p) for p in post_parts if isinstance(p, str) and p.strip()]
        if retry_p[0] != post_kind or norm_cur != retry_p[1]:
            return False
    is_board_rec = rec.get("sourceKind") == "board" or str(rec.get("source") or "").startswith("board:")
    approved_list_text = str(pol.get("approvedListText") or "").strip()
    is_close_pol = bool(pol.get("isClose"))
    raw_parts = [p for p in (post_parts or []) if isinstance(p, str) and p.strip()]
    title_vals: List[str] = []
    body_vals: List[str] = []
    state_vals: List[str] = []
    for p in raw_parts:
        if p.startswith("S:"):
            if p[2:].strip():
                state_vals.append(p[2:].strip().lower())
        elif p.startswith("T:"):
            if p[2:].strip():
                title_vals.append(p[2:].strip())
        elif p.startswith("B:"):
            if p[2:].strip():
                body_vals.append(p[2:].strip())
        else:
            body_vals.append(p.strip())
    if post_kind == "close":
        if not is_close_pol:
            return False
        cf = str(pol.get("closeFlavor") or "")
        if cf == "done" and any(sv not in ("done", "completed", "closed") for sv in state_vals):
            return False
        if cf == "cancel" and any(sv not in ("canceled", "cancelled", "duplicate", "wontfix", "won't fix") for sv in state_vals):
            return False
        if not is_board_rec and not approved_list_text:
            return True
        if post_parts is None:
            return False
    elif is_close_pol:
        return False
    req_kind = str(pol.get("requireKind") or "")
    if req_kind and post_kind != req_kind:
        return False
    if post_kind == "approve" and not bool(pol.get("allowApprove", False)):
        return False
    if post_kind == "request_changes" and not bool(pol.get("allowRequestChanges", not is_board_rec and not approved_list_text)):
        return False
    if approved_list_text:
        if post_kind == "opaque" or post_parts is None:
            return False
        if post_kind == "reviewer":
            return _handles_in_text(body_vals, approved_list_text)
        return _match_list_item_draft(
            approved_list_text, str(rec.get("rawTarget") or ""),
            [str(x) for x in (rec.get("normalizedTargets") or []) if isinstance(x, str)], title_vals, body_vals, post_kind,
        )
    if post_kind in ("close", "approve") and not title_vals and not body_vals and post_parts is not None:
        return True
    if not is_board_rec:
        return True
    approved_detail = str(pol.get("approvedDetail") or "").strip()
    if not approved_detail or post_kind == "opaque" or post_parts is None:
        return False
    if post_kind == "reviewer":
        return _handles_in_text(body_vals, approved_detail)
    if not title_vals and not body_vals:
        return False
    draft_blocks = _extract_draft_blocks(approved_detail)
    if not draft_blocks:
        return False
    approved_title = _norm_draft_ws(str(pol.get("approvedTitle") or ""))
    for b_part in body_vals:
        if _norm_draft_ws(b_part) not in draft_blocks:
            return False
    for t_part in title_vals:
        tn = _norm_draft_ws(t_part)
        if tn != approved_title and tn not in draft_blocks:
            return False
    return True


def _list_item_head(item_text: str) -> str:
    head = re.sub(r"「[^」]*」|『[^』]*』|\"[^\"]*\"", " ", item_text.split("\n", 1)[0])
    return re.split(r"\s+[—–]\s+", head, maxsplit=1)[0]


def _close_flavor_of(text: str) -> str:
    return "cancel" if _CHAT_CANCEL_RE.search(text) else ("done" if _CHAT_DONE_RE.search(text) else "")


def _classify_list_item(num: int, item_text: str) -> Optional[Dict[str, object]]:
    head = _list_item_head(item_text)
    m_lbl = re.match(r"^\s*([^:：\n]{1,32})[:：]", head)
    probes = [m_lbl.group(1), head] if (m_lbl and not head.lstrip().startswith(("http://", "https://"))) else [head]
    for probe in probes:
        has_fp, has_mg = bool(_CHAT_FP_RE.search(probe)), bool(_CHAT_MERGE_RE.search(probe))
        has_cf, has_dp = bool(_CHAT_CFG_RE.search(probe)), bool(_CHAT_DEPLOY_RE.search(probe))
        is_cl, is_ap = bool(_CHAT_CLOSE_RE.search(probe)), bool(_APPROVE_REVIEW_RE.search(probe))
        is_rc, is_po = bool(_REQ_CHANGES_RE.search(probe)), bool(_OTHER_POST_VERB_RE.search(probe))
        has_ep = is_cl or is_ap or is_rc or is_po
        fam_cnt = sum((has_fp, has_mg, has_cf, has_dp, has_ep))
        if fam_cnt > 1:
            return {"num": num, "action": "ambiguous", "text": item_text, "postPolicy": None}
        if fam_cnt == 0:
            continue
        if has_fp:
            return {"num": num, "action": "force_push", "text": item_text, "postPolicy": None}
        if has_mg:
            return {"num": num, "action": "merge", "text": item_text, "postPolicy": None}
        if has_cf:
            return {"num": num, "action": "config_edit", "text": item_text, "postPolicy": None}
        if has_dp:
            return {"num": num, "action": "deploy", "text": item_text, "postPolicy": None}
        if sum((is_cl, is_ap, is_rc)) > 1:
            return {"num": num, "action": "ambiguous", "text": item_text, "postPolicy": None}
        eff_close = is_cl and not is_po
        req_k = "close" if eff_close else ("approve" if is_ap else ("request_changes" if is_rc else ("reviewer" if _REVIEWER_VERB_RE.search(probe) else "")))
        return {
            "num": num, "action": "external_post", "text": item_text,
            "postPolicy": {
                "isClose": eff_close, "closeFlavor": _close_flavor_of(probe) if eff_close else "",
                "allowApprove": is_ap and not is_cl, "allowRequestChanges": is_rc and not is_cl,
                "requireKind": req_k, "approvedDetail": "", "approvedTitle": "", "approvedListText": item_text,
            },
        }
    return None


def _parse_chat_op_list(assistant_text: str) -> List[Dict[str, object]]:
    if not assistant_text:
        return []
    raw_blocks: List[List[Tuple[int, List[str]]]] = []
    cur_block: List[Tuple[int, List[str]]] = []
    for ln in assistant_text.replace("\r\n", "\n").split("\n"):
        m = _LIST_ITEM_RE.match(ln)
        if m:
            num = int(m.group(1) or m.group(2))
            if cur_block and num <= cur_block[-1][0]:
                raw_blocks.append(cur_block)
                cur_block = []
            cur_block.append((num, [m.group(3)]))
        elif cur_block and (not ln.strip() or ln.startswith((" ", "\t"))):
            if ln.strip():
                cur_block[-1][1].append(ln.strip())
        elif cur_block:
            raw_blocks.append(cur_block)
            cur_block = []
    if cur_block:
        raw_blocks.append(cur_block)
    for blk in reversed(raw_blocks):
        parsed = [c for num, lines in blk for c in (_classify_list_item(num, "\n".join(lines)),) if c is not None]
        if parsed:
            return parsed
    return []


def _extract_clause_nums(clause: str, op_list: List[Dict[str, object]], valid_nums: Set[int]) -> Tuple[Set[int], bool]:
    refs = [m.group(0) for m in _LIST_TARGET_OR_REF_RE.finditer(clause)]
    masked = _LIST_UNIT_NUM_RE.sub(" ", _LIST_TARGET_OR_REF_RE.sub(" ", clause))
    picked: Set[int] = set()
    saw_num = False
    for m_rng in re.finditer(r"(\d+)\s*(?:[〜~～\-－]|から|\.\.)\s*(\d+)", masked):
        saw_num = True
        lo, hi = int(m_rng.group(1)), int(m_rng.group(2))
        if lo <= hi and (hi - lo) <= 200:
            picked.update(n for n in range(lo, hi + 1) if n in valid_nums)
    for m_n in re.finditer(r"\d+", re.sub(r"\d+\s*(?:[〜~～\-－]|から|\.\.)\s*\d+", " ", masked)):
        saw_num = True
        if int(m_n.group(0)) in valid_nums:
            picked.add(int(m_n.group(0)))
    if refs and not saw_num:
        picked.update(int(it["num"]) for it in op_list if any(_exact_target_in_text(r, _list_item_head(str(it["text"]))) for r in refs))  # type: ignore[arg-type]
    return picked, (saw_num or bool(refs))


def _select_approved_list_nums(human_text: str, op_list: List[Dict[str, object]]) -> Set[int]:
    txt = (human_text or "").strip()
    if not txt or "?" in txt or "？" in txt or not _LIST_APPROVE_RE.search(txt):
        return set()
    valid_nums = {int(x["num"]) for x in op_list}  # type: ignore[arg-type]
    pos_nums: Set[int] = set()
    neg_nums: Set[int] = set()
    pending: List[str] = []
    saw_any_sel = saw_neg = False
    split_re = re.compile(r"[、,。.\n]+|(?:だけど|だけれど|けれど|けど|ただし|でも)|(?<![A-Za-z])but(?![A-Za-z])|(?<=\bok)\s+(?=\d)", re.I)
    for seg in (s.strip() for s in split_re.split(txt) if s.strip()):
        is_neg, is_pos = bool(_LIST_NEG_RE.search(seg)), bool(_LIST_APPROVE_RE.search(seg))
        if not is_neg and not is_pos and re.fullmatch(r"[\d\s〜~～\-－.と&/]+", seg):
            pending.append(seg)
            continue
        joined = " ".join(pending + [seg])
        pending = []
        nums, has_sel = _extract_clause_nums(joined, op_list, valid_nums)
        saw_any_sel = saw_any_sel or has_sel
        if is_neg or not is_pos:
            saw_neg = True
            neg_nums.update(nums)
        else:
            pos_nums.update(nums)
    if pending:
        nums, has_sel = _extract_clause_nums(" ".join(pending), op_list, valid_nums)
        saw_any_sel, saw_neg = saw_any_sel or has_sel, True
        neg_nums.update(nums)
    if saw_any_sel:
        return pos_nums - neg_nums
    if saw_neg or (_LIST_SUBSET_RE.search(txt) and not _LIST_ALL_WORD_RE.search(txt)):
        return set()
    return valid_nums


def _list_item_matches_target(item_text: str, action: str, raw_target: str, requested_norm: Set[str]) -> bool:
    head = _list_item_head(item_text)
    cands = {raw_target.strip().lower()} | set(requested_norm)
    if action == "force_push":
        fp = parse_git_force_push_target(raw_target)
        if fp:
            short_ref = fp[2][11:] if fp[2].startswith("refs/heads/") else fp[2]
            cands.update({f"{fp[3].lower()}@{fp[2].lower()}", f"{fp[3].lower()}@{short_ref.lower()}"})
            if fp[1]:
                cands.update({f"{fp[1].lower()}@{fp[2].lower()}", f"{fp[1].lower()}@{short_ref.lower()}"})
    return any(_exact_target_in_text(c, head) for c in cands)


def _resolve_chat_replay_or_exit(chat_info: Dict[str, object], used_hashes: Set[str], action: str, target_desc: str) -> Dict[str, object]:
    slots = chat_info.get("slotCandidates")
    if isinstance(slots, list):
        for sc in slots:
            if isinstance(sc, dict) and str(sc.get("replayHash") or "") not in used_hashes:
                return sc
        sys.exit(f"直前の操作一覧に該当する未発行の承認項目がありません（一覧外・未選択・発行上限超過）: {action} {target_desc}")
    r_hash = str(chat_info.get("replayHash") or "")
    if r_hash and r_hash in used_hashes:
        sys.exit(f"この人間発言からは同じ対象の承認レコードをすでに発行済みです（再利用不可）: {action} {target_desc}")
    t_hash = str(chat_info.get("turnReplayHash") or "")
    if t_hash and t_hash in used_hashes and not chat_info.get("turnTargetsExplicit"):
        sys.exit("1 回の人間発言から複数の停止対象操作へ承認レコードを発行するには、発言内に対象が明記されている必要があります")
    return chat_info


def verify_chat_transcript(
    transcript_path: str,
    adir: str,
    action: str,
    requested_norm: Set[str],
    source_note: str = "",
    max_age_seconds: int = 1800,
    raw_target: str = "",
) -> Dict[str, object]:
    """セッション自身のトランスクリプトから、直近の実人間発言（origin.kind == 'human'）と操作一覧への対応を検証する。"""
    tp = os.path.expanduser((transcript_path or "").strip())
    if not tp:
        return {"trustedOrigin": False, "replayKey": "", "replayHash": "", "logPath": ""}
    if is_subsession_transcript(tp):
        sys.exit("作業セッション（子セッション・サブエージェント）からは --chat-approved を発行できません（ボード承認 --from-board を使ってください）")
    if not os.path.isfile(tp):
        sys.exit(f"--chat-approved 検証用のトランスクリプトが見つかりません: {tp}")

    human_uuid = human_ts_str = human_text = prior_assistant_text = ""
    cur_assistant_texts: List[str] = []
    try:
        with open(tp, encoding="utf-8", errors="replace") as f:
            for line in f:
                if '"type"' not in line:
                    continue
                try:
                    obj = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(obj, dict) or obj.get("isSidechain") or obj.get("isMeta") or obj.get("sourceToolUseID"):
                    continue
                origin = obj.get("origin") if isinstance(obj.get("origin"), dict) else {}
                tp_val = obj.get("type")
                if tp_val == "assistant":
                    msg_a = obj.get("message")
                    cnt_a = msg_a.get("content") if isinstance(msg_a, dict) else None
                    a_txt = (
                        cnt_a.strip()
                        if isinstance(cnt_a, str)
                        else "\n".join(str(b.get("text") or "") for b in (cnt_a or []) if isinstance(b, dict) and b.get("type") == "text").strip()
                    )
                    if a_txt:
                        cur_assistant_texts.append(a_txt)
                    continue
                if tp_val == "attachment":
                    att = obj.get("attachment")
                    att_orig = att.get("origin") if (isinstance(att, dict) and isinstance(att.get("origin"), dict)) else origin
                    if isinstance(att, dict) and att.get("type") == "queued_command" and att_orig.get("kind") == "human":
                        prior_assistant_text = "\n".join(cur_assistant_texts)
                        cur_assistant_texts = []
                        human_uuid = str(obj.get("uuid") or "").strip()
                        human_ts_str = str(obj.get("timestamp") or "").strip()
                        human_text = str(att.get("prompt") or att.get("content") or "").strip()
                    continue
                if tp_val != "user" or "toolUseResult" in obj:
                    continue
                msg = obj.get("message")
                content = msg.get("content") if isinstance(msg, dict) else None
                if isinstance(content, list) and content and isinstance(content[0], dict) and content[0].get("type") == "tool_result":
                    continue
                txt = (
                    content.strip()
                    if isinstance(content, str)
                    else "\n".join(str(b.get("text") or "") for b in (content or []) if isinstance(b, dict) and b.get("type") == "text").strip()
                )
                if origin.get("kind") == "human" and not txt.startswith("<cross-session-message"):
                    prior_assistant_text = "\n".join(cur_assistant_texts)
                    cur_assistant_texts = []
                    human_uuid = str(obj.get("uuid") or "").strip()
                    human_ts_str = str(obj.get("timestamp") or "").strip()
                    human_text = txt
    except OSError as e:
        sys.exit(f"トランスクリプトを読めません: {e}")

    if not human_uuid:
        sys.exit("直近の人間ユーザーの発言（origin.kind=human）が確認できないため --chat-approved を発行できません（作業セッションではボード承認を使ってください）")
    if human_text and REJECT_OR_HOLD_RE.search(human_text):
        sys.exit(f"直近のユーザー発言が拒否・保留表現のため --chat-approved を発行できません: {human_text[:60]}")
    if human_ts_str:
        dt = parse_iso_dt(human_ts_str)
        if dt is not None and (time.time() - dt.timestamp()) > max_age_seconds:
            sys.exit(f"直近の人間発言から {max_age_seconds} 秒以上経過しているため --chat-approved を発行できません")

    real_tp = os.path.realpath(tp)
    eff_raw = (raw_target or next(iter(requested_norm), "")).strip()
    norm_key = ",".join(sorted(requested_norm))
    turn_digest = hashlib.sha256(f"chat-turn\0{real_tp}\0{human_uuid}".encode("utf-8")).hexdigest()[:24]
    log_path = os.path.join(adir, "minted-replies.log")
    used_hashes = _used_replay_hashes(log_path)
    extra_keys = [f"chat-turn:{human_uuid}#{turn_digest}"] if action != "config_edit" else []
    explicit_targets = bool(human_text and _target_mentioned_in_text(eff_raw, requested_norm, human_text))

    op_list = _parse_chat_op_list(prior_assistant_text)
    if op_list:
        selected_nums = _select_approved_list_nums(human_text, op_list)
        m_hint = re.search(r"(?<![A-Za-z0-9_./-])#(\d+)(?!\d)", source_note or "")
        hint_num = int(m_hint.group(1)) if m_hint else -1
        matched_items = [
            it
            for it in op_list
            if int(it["num"]) in selected_nums  # type: ignore[arg-type]
            and it["action"] == action
            and _list_item_matches_target(str(it["text"]), action, eff_raw, requested_norm)
        ]
        matched_items.sort(key=lambda it: (0 if int(it["num"]) == hint_num else 1, int(it["num"])))  # type: ignore[arg-type]
        any_target_in_list = any(_list_item_matches_target(str(it["text"]), str(it["action"]), eff_raw, requested_norm) for it in op_list)
        exact_target_named = bool(human_text and any(_exact_target_in_text(c, human_text.lower()) for c in ({eff_raw.lower()} | set(requested_norm))))
        if matched_items or any_target_in_list or not exact_target_named:
            slots: List[Dict[str, object]] = []
            for it in matched_items:
                inum = int(it["num"])  # type: ignore[arg-type]
                s_hash = hashlib.sha256(f"chat-list\0{real_tp}\0{human_uuid}\0{inum}".encode("utf-8")).hexdigest()[:24]
                slots.append(
                    {
                        "replayKey": f"chat-list:{human_uuid}:{inum}#{s_hash}",
                        "replayHash": s_hash,
                        "extraReplayKeys": extra_keys,
                        "postPolicy": it.get("postPolicy"),
                    }
                )
            base_info: Dict[str, object] = {
                "trustedOrigin": True, "logPath": log_path, "slotCandidates": slots,
                "humanUuid": human_uuid, "humanQuote": human_text[:200], "transcriptPath": real_tp,
            }
            chosen = _resolve_chat_replay_or_exit(base_info, used_hashes, action, eff_raw or norm_key)
            base_info.update(chosen)
            return base_info

    digest = hashlib.sha256(f"chat\0{real_tp}\0{human_uuid}\0{action}\0{norm_key}".encode("utf-8")).hexdigest()[:24]
    has_other_post = bool(_OTHER_POST_VERB_RE.search(human_text))
    is_single_close = bool(_CHAT_CLOSE_RE.search(human_text)) and not has_other_post
    allow_single_approve = not is_single_close and (not has_other_post or bool(re.search(r"(?<![A-Za-z])approve(?![A-Za-z])|承認", human_text, re.I)))
    post_pol = {"isClose": is_single_close, "closeFlavor": _close_flavor_of(human_text) if is_single_close else "", "allowApprove": allow_single_approve, "approvedDetail": "", "approvedTitle": ""}
    single_info: Dict[str, object] = {
        "trustedOrigin": True, "replayKey": f"chat:{human_uuid}:{action}#{digest}", "replayHash": digest,
        "turnReplayHash": turn_digest if action != "config_edit" else "", "turnTargetsExplicit": explicit_targets,
        "extraReplayKeys": extra_keys, "logPath": log_path, "postPolicy": post_pol,
        "humanUuid": human_uuid, "humanQuote": human_text[:200], "transcriptPath": real_tp,
    }
    _resolve_chat_replay_or_exit(single_info, used_hashes, action, norm_key)
    return single_info


def has_valid_config_edit_lease(resolved_paths: List[str]) -> bool:
    """有効期限内かつ trustedOrigin=True の config_edit リーストークンが全対象パスを包含しているか判定する。"""
    if not resolved_paths:
        return False
    adir = approval_dir()
    if not os.path.isdir(adir):
        return False
    now_ts = time.time()
    norm_reqs = [os.path.normcase(os.path.realpath(p)) for p in resolved_paths]
    covered: Set[str] = set()
    try:
        with _approval_lock(adir, deadline=time.monotonic() + 3.0):
            _purge_locked(adir, now_ts)
            for fn in sorted(os.listdir(adir)):
                if not fn.endswith(".json"):
                    continue
                p = os.path.join(adir, fn)
                try:
                    with open(p, encoding="utf-8") as f:
                        rec = json.load(f)
                except Exception:
                    continue
                if not isinstance(rec, dict) or rec.get("action") != "config_edit":
                    continue
                if (rec.get("state") or STATE_AVAILABLE) != STATE_AVAILABLE:
                    continue
                exp_ts = _parse_valid_ts(rec.get("expiresAt"))
                if exp_ts is None or exp_ts <= now_ts:
                    continue
                if not rec.get("trustedOrigin"):
                    continue
                if not _is_board_reply_still_active(rec):
                    try:
                        os.unlink(p)
                    except OSError:
                        pass
                    continue
                nt = rec.get("normalizedTargets")
                roots = [os.path.normcase(str(x)).rstrip(os.sep) for x in (nt if isinstance(nt, list) else []) if str(x)]
                for req in norm_reqs:
                    for rt in roots:
                        if rt and (req == rt or req.startswith(rt + os.sep)):
                            covered.add(req)
    except TimeoutError:
        return False
    return len(covered) == len(set(norm_reqs))


def verify_board_item(item_path: str, adir: str, action: str, raw_target: str, requested_norm: Set[str]) -> Dict[str, object]:
    loaded_from_snapshot = False
    snap_doc_id = ""
    if os.path.isfile(item_path):
        try:
            with open(item_path, encoding="utf-8") as f:
                raw = json.load(f)
        except (OSError, ValueError) as e:
            sys.exit(f"ボード項目ファイルを読めません: {e}")
    else:
        cand_id = os.path.basename(item_path)
        if cand_id.endswith(".json"):
            cand_id = cand_id[:-5]
        bid_fb = resolve_board_id()
        snap_fb = board_items_cache_path(bid_fb) if bid_fb else ""
        raw = None
        if cand_id and snap_fb and os.path.isfile(snap_fb):
            try:
                with open(snap_fb, encoding="utf-8") as sf_fb:
                    snap_map = json.load(sf_fb)
                if isinstance(snap_map, dict) and isinstance(snap_map.get(cand_id), dict):
                    raw = snap_map[cand_id]
                    loaded_from_snapshot = True
                    snap_doc_id = cand_id
            except Exception:
                raw = None
        if raw is None:
            sys.exit(f"ボード項目ファイルが見つかりません: {item_path}")
    item = raw.get("data") if isinstance(raw, dict) and isinstance(raw.get("data"), dict) else raw
    if not isinstance(item, dict):
        sys.exit("ボード項目ファイルの形式が不正です")

    replied_at = str(item.get("repliedAt") or "").strip()
    handled_at = str(item.get("handledAt") or "").strip()
    reply = str(item.get("reply") or "").strip()
    r_dt, h_dt = parse_iso_dt(replied_at), parse_iso_dt(handled_at) if handled_at else None
    unpaid_ok = bool(replied_at) and (
        not handled_at or (r_dt < h_dt if (r_dt is not None and h_dt is not None) else False) is False and (
            r_dt > h_dt if (r_dt is not None and h_dt is not None) else replied_at > handled_at
        )
    )
    if not unpaid_ok:
        sys.exit("未処理のボード返事（repliedAt > handledAt）がありません")

    if not reply or REJECT_OR_HOLD_RE.search(reply):
        sys.exit(f"承認として扱えない返事です（選択肢未選択・拒否・保留）: {reply or '(選択肢なし)'}")

    choices = item.get("choices")
    if isinstance(choices, list) and choices:
        valid_choices = [str(c).strip() for c in choices if str(c).strip()]
        if valid_choices and reply not in valid_choices:
            sys.exit(f"返事が choices に含まれていません: {reply}")

    # 選択肢に束縛された 1 操作（choiceBindings）がある場合は厳格一致＋replyNote 空（または設定済み証跡 URL のみ）を強制する
    reply_note = str(item.get("replyNote") or "").strip()
    evidence_only_note = bool(reply_note) and is_pure_evidence_note(reply_note)
    raw_cb = item.get("choiceBindings")
    live_cb: Dict[str, object] = {}
    if raw_cb is not None and not is_delete_tombstone(raw_cb):
        cb_err = validate_choice_bindings(raw_cb, choices=choices, require_choices=True, allow_all_deleted=True)
        if cb_err:
            sys.exit(cb_err)
        live_cb = strip_tombstones_dict(raw_cb)
    has_choice_bindings = bool(live_cb)
    if has_choice_bindings:
        binding = live_cb.get(reply)
        if not isinstance(binding, dict):
            sys.exit(f"選択された返事「{reply}」は choiceBindings に登録されていない非承認選択肢のため発行できません")
        if reply_note and not evidence_only_note:
            sys.exit(f"条件・補足メモ（replyNote）付きの返事は白紙委任防止のため choiceBindings からの自動発行を拒否します: {reply_note[:60]}")
        b_action = str(binding.get("action") or "").strip()
        if b_action != action:
            sys.exit(f"choiceBindings の action（{b_action}）と --action（{action}）が一致しません")
        b_target = str(binding.get("target") or "").strip()
        if not b_target:
            sys.exit(f"choiceBindings[{reply!r}] に target がありません")
        if action == "merge":
            b_pr = parse_pr_merge_target(b_target)
            r_pr = parse_pr_merge_target(raw_target)
            if not b_pr or not r_pr or (b_pr[0].lower(), b_pr[1].lower(), b_pr[2]) != (r_pr[0].lower(), r_pr[1].lower(), r_pr[2]):
                sys.exit(f"choiceBindings の merge target（{b_target}）と --target（{raw_target}）が一致しません")
        elif action == "force_push":
            b_fp = parse_git_force_push_target(b_target)
            r_fp = parse_git_force_push_target(raw_target)
            if not b_fp or not r_fp or b_fp[0] != r_fp[0] or b_fp[1] != r_fp[1] or canonical_force_push_ref(b_fp[2]) != canonical_force_push_ref(r_fp[2]):
                sys.exit(f"choiceBindings の force_push target（{b_target}）と --target（{raw_target}）が一致しません")
        else:
            b_norm = normalize_targets(b_target)
            sm_req = SLUG_NUM_RE.fullmatch(raw_target.strip())
            if sm_req:
                canonical_req = f"{sm_req.group(1)}/{sm_req.group(2)}#{sm_req.group(3)}".lower()
                tgt_ok = canonical_req in b_norm
            else:
                tgt_ok = bool(b_norm and requested_norm and (requested_norm <= b_norm))
            if not tgt_ok:
                sys.exit(f"choiceBindings の target（{b_target}）と --target（{raw_target}）が一致しません")

    explicit_id = str(item.get("id") or item.get("doc_id") or "").strip()
    doc_id = explicit_id or snap_doc_id or str(raw.get("doc_id") or "").strip() or os.path.splitext(os.path.basename(item_path))[0]
    item_scopes, item_numbered = extract_item_scopes(item, doc_id)
    if AMBIGUOUS_BOARD_PR_ID_RE.match(doc_id) and not item_numbered and not item_scopes:
        sys.exit(f"主 URL のないハイフン入りボード項目 ID からは owner/repo を一意に特定できません: {doc_id}")
    req_scopes, req_numbered, _is_local_dir = requested_scopes(raw_target, requested_norm, action=action)
    is_local_origin_doc = doc_id.startswith(("chat-", "note-"))

    if action == "merge":
        if req_numbered:
            if item_numbered and not (item_numbered & req_numbered):
                sys.exit(f"ボード項目の PR 番号と --target の PR 番号が一致しません: {sorted(item_numbered)} vs {sorted(req_numbered)}")
            doc_pr_m = re.match(r"^pr-.+-(\d+)$", doc_id)
            if doc_pr_m and not any(r.endswith(f"#{doc_pr_m.group(1)}") for r in req_numbered):
                sys.exit(f"ボード項目 ID（{doc_id}）の PR 番号と --target の PR 番号が一致しません: #{doc_pr_m.group(1)} vs {sorted(req_numbered)}")
        else:
            sys.exit(f"PR の merge 承認では PR 番号を指定してください: {raw_target}")
    elif action == "force_push":
        fp = parse_git_force_push_target(raw_target)
        if not fp:
            sys.exit(f"force_push の承認ではリポジトリ束縛付きブランチを指定してください: {raw_target}")
        target_slug = fp[1] if fp[0] == "slug" else origin_push_slug_of_dir(fp[3])
        prompt_text = "\n".join([str(item.get("ask") or ""), str(item.get("detail") or ""), str(item.get("title") or "")])
        short_fp_ref = fp[2][11:] if fp[2].startswith("refs/heads/") else fp[2]
        explicit_tokens = []
        if target_slug:
            explicit_tokens.extend([f"{target_slug}@{fp[2]}", f"{target_slug}@{short_fp_ref}"])
        if is_local_origin_doc and fp[0] == "dir":
            explicit_tokens.extend([raw_target.strip(), f"{fp[1]}@{fp[2]}", f"{fp[1]}@{short_fp_ref}"])
        has_prompt_repo_ref = any(
            re.search(
                r"(?<![A-Za-z0-9_./@-])" + re.escape(tok.split("@", 1)[0]) + r"@" + re.escape(tok.split("@", 1)[1]) + r"(?![A-Za-z0-9_./-])",
                prompt_text,
            )
            or (
                target_slug
                and tok.split("@", 1)[0] == target_slug
                and any(
                    m.group(1).lower() == target_slug and m.group(2) == tok.split("@", 1)[1]
                    for m in re.finditer(r"(?<![A-Za-z0-9_./@-])([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)@([^\s\"'`<>()]+)", prompt_text)
                )
            )
            for tok in explicit_tokens
            if "@" in tok
        )

        item_branch = str(item.get("headRefName") or item.get("branch") or "").strip()
        if item_branch:
            if not _valid_force_push_ref(item_branch) or canonical_force_push_ref(fp[2]) != canonical_force_push_ref(item_branch):
                sys.exit(f"ボード項目のブランチ（{item_branch}）と --target のブランチ（{fp[2]}）が一致しません")
        elif not has_prompt_repo_ref:
            sys.exit("force_push のボード項目からの発行には項目に headRefName / branch または本文内の <repo>@<branch> 明記が必要です")

        raw_head_repo = item.get("headRepository") or item.get("headRepo") or ""
        head_repo_slug = ""
        if isinstance(raw_head_repo, dict):
            head_repo_slug = str(raw_head_repo.get("nameWithOwner") or "").strip().lower()
        elif isinstance(raw_head_repo, str) and SLUG_ONLY_RE.fullmatch(raw_head_repo.strip()):
            head_repo_slug = raw_head_repo.strip().lower()
        head_owner_raw = item.get("headRepositoryOwner")
        head_owner = (
            str(head_owner_raw.get("login") or "").strip().lower()
            if isinstance(head_owner_raw, dict)
            else str(head_owner_raw or "").strip().lower()
        )
        if head_repo_slug:
            if not target_slug or target_slug != head_repo_slug:
                sys.exit(f"PR の head リポジトリ（{head_repo_slug}）と force_push のリポジトリが一致しません: {target_slug or '(push origin なし)'}")
            req_scopes.update(item_scopes)
        elif bool(item.get("isCrossRepository")):
            sys.exit("fork PR に対する force_push 承認には headRepository（nameWithOwner）の記載が必要です")
        elif head_owner and (not target_slug or target_slug.split("/", 1)[0] != head_owner):
            sys.exit(f"PR の head 所有者（{head_owner}）と force_push のリポジトリが一致しません: {target_slug or '(push origin なし)'}")
        elif item_numbered or doc_id.startswith("pr-"):
            primary_slugs = {r.split("#", 1)[0] for r in item_numbered}
            if item.get("isCrossRepository") is False:
                if not target_slug or (primary_slugs and target_slug not in primary_slugs):
                    sys.exit(
                        f"PR 項目の主対象リポジトリと force_push のリポジトリが一致しません: {sorted(primary_slugs)} vs {target_slug or '(push origin なし)'}"
                    )
            elif has_prompt_repo_ref:
                if not target_slug or (item_scopes and target_slug not in item_scopes):
                    sys.exit(f"ボード項目のスコープと force_push のリポジトリが一致しません: {sorted(item_scopes)} vs {target_slug or '(push origin なし)'}")
            else:
                sys.exit("PR 項目からの force_push 承認発行には headRepository・isCrossRepository=false・または本文内の <owner/repo>@<branch> 明記が必要です")
        elif item_scopes and not is_local_origin_doc and (not target_slug or target_slug not in item_scopes):
            sys.exit(f"ボード項目のスコープと force_push のリポジトリが一致しません: {sorted(item_scopes)} vs {target_slug or '(push origin なし)'}")

    linear_team_req = ""
    if action == "external_post":
        raw_t = raw_target.strip()
        if raw_t.lower().startswith("linear-team:"):
            lt_val = raw_t.split(":", 1)[1].strip()
            if not lt_val or not re.fullmatch(r"[A-Za-z0-9_](?:[A-Za-z0-9_.-]*[A-Za-z0-9_-])?", lt_val):
                sys.exit(f"linear-team: のチームキー/ID が不正です（英数字・_・.・- のみ、末尾ドット不可）: {raw_target}")
            linear_team_req = lt_val
    linear_team_grounded = False
    if linear_team_req:
        if _is_linear_team_grounded(item, linear_team_req):
            linear_team_grounded = True
        else:
            sys.exit(f"ボード項目に Linear チーム（{linear_team_req}）の明示的根拠（Linear Team URL または linear-team:{linear_team_req}）がありません")

    if item_scopes and not is_local_origin_doc and not (item_scopes & req_scopes) and not linear_team_grounded:
        sys.exit(f"ボード項目のスコープと --target が一致しません: {sorted(item_scopes)} vs {sorted(req_scopes)}")
    if action not in ("merge", "force_push") and req_numbered and not is_local_origin_doc:
        primary_gh_numbered = _primary_github_numbered_refs(item, doc_id, item_numbered)
        if primary_gh_numbered and not (primary_gh_numbered & req_numbered):
            sys.exit(f"ボード項目の主対象番号と --target の番号が一致しません: {sorted(primary_gh_numbered)} vs {sorted(req_numbered)}")
        doc_pr_m_ext = re.match(r"^pr-.+-(\d+)$", doc_id)
        if doc_pr_m_ext and not any(r.endswith(f"#{doc_pr_m_ext.group(1)}") for r in req_numbered):
            sys.exit(f"ボード項目 ID（{doc_id}）の PR 番号と --target の番号が一致しません: #{doc_pr_m_ext.group(1)} vs {sorted(req_numbered)}")

    board_sha = ""
    board_base = ""
    board_diff_sha = ""
    reply_ask_ver = ""
    matched_reply_entry: Optional[Dict[str, object]] = None
    saw_matching_reply = False
    cur_reply_id = str(item.get("replyId") or "").strip()
    replies_arr = item.get("replies")
    if isinstance(replies_arr, list):
        for h in reversed(replies_arr):
            if not isinstance(h, dict):
                continue
            h_rid = str(h.get("replyId") or "").strip()
            h_rat = str(h.get("repliedAt") or "").strip()
            if (cur_reply_id and h_rid == cur_reply_id) or (not cur_reply_id and h_rat == replied_at):
                saw_matching_reply = True
                matched_reply_entry = h
                raw_st = str(h.get("state") or "")
                board_sha = _extract_pr_state_sha(raw_st)
                board_base = _extract_pr_state_base(raw_st)
                reply_ask_ver = str(h.get("askVersion") or "").strip()
                raw_ds = str(h.get("diffSha256") or "").strip().lower()
                if SHA256_HEX_RE.fullmatch(raw_ds):
                    board_diff_sha = raw_ds
                break
    if matched_reply_entry is not None:
        if action == "external_post" and "detail" in matched_reply_entry:
            if str(item.get("detail") or "").strip() != str(matched_reply_entry.get("detail") or "").strip():
                sys.exit("返事保存時点の投稿本文（detail）から項目が変更されているため、古い返事から承認レコードを発行できません")
    if reply_ask_ver and matched_reply_entry is not None:
        from yt.retro_collect import compute_ask_version

        snap_detail = str(matched_reply_entry.get("detail") or "")
        snap_choices = matched_reply_entry.get("choices") if isinstance(matched_reply_entry.get("choices"), list) else (
            item.get("choices") if isinstance(item.get("choices"), list) else []
        )
        reconstructed_ver = compute_ask_version(
            snap_detail,
            snap_choices,
            live_cb if has_choice_bindings else None,
        )
        cur_full_ver = compute_ask_version(
            str(item.get("detail") or ""),
            item.get("choices") if isinstance(item.get("choices"), list) else [],
            live_cb if has_choice_bindings else None,
        )
        cur_item_ver = str(item.get("askVersion") or "").strip()
        cb_mutated = bool(reconstructed_ver and reconstructed_ver != reply_ask_ver)
        ext_body_mutated = action == "external_post" and (
            (cur_item_ver and cur_item_ver != reply_ask_ver)
            or (cur_full_ver and cur_full_ver != reply_ask_ver)
        )
        if cb_mutated or ext_body_mutated:
            sys.exit(
                f"返事時点の質問・操作内容（askVersion={reply_ask_ver}）から choiceBindings または投稿本文が変更されているため、"
                "古い返事から承認レコードを発行できません（新しい内容で再回答を取得してください）"
            )

    # 渡された項目ファイルより新しいボードスナップショット（board pending 等）で既に Undo / 再回答されていれば発行を拒否する
    bid_grant = resolve_board_id()
    if bid_grant and not loaded_from_snapshot:
        snap_p_grant = board_items_cache_path(bid_grant)
        if os.path.isfile(snap_p_grant):
            try:
                item_mtime = os.path.getmtime(item_path)
                if os.path.getmtime(snap_p_grant) > item_mtime:
                    with open(snap_p_grant, encoding="utf-8") as sf_g:
                        snap_g = json.load(sf_g)
                    if isinstance(snap_g, dict):
                        s_item = snap_g.get(doc_id)
                        if not isinstance(s_item, dict) or not _item_matches_reply_token(
                            s_item, replied_at, cur_reply_id, reply
                        ):
                            sys.exit("最新のボード状態で返事が取り消し（Undo）または更新されているため、古い書き出しから承認レコードを発行できません")
            except SystemExit:
                raise
            except Exception:
                pass
    if not saw_matching_reply:
        for k_sha in ("state", "headRefOid"):
            raw_st = str(item.get(k_sha) or "")
            if not board_sha:
                board_sha = _extract_pr_state_sha(raw_st)
            if not board_base:
                board_base = _extract_pr_state_base(raw_st)
            if board_sha and board_base:
                break
    if not board_diff_sha:
        raw_ds_item = str(item.get("diffSha256") or "").strip().lower()
        if SHA256_HEX_RE.fullmatch(raw_ds_item):
            board_diff_sha = raw_ds_item
    if not board_base:
        for k_base in ("baseRefName", "baseRef"):
            bval = str(item.get(k_base) or "").strip()
            if bval:
                board_base = bval
                break

    canonical_identity = explicit_id or str(item.get("url") or "").strip() or str(item.get("ask") or "").strip() or doc_id
    id_digest = hashlib.sha256(f"{canonical_identity}\0{replied_at}".encode("utf-8")).hexdigest()[:24]
    doc_digest = hashlib.sha256(f"{doc_id}\0{replied_at}".encode("utf-8")).hexdigest()[:24]
    replay_hashes = {id_digest, doc_digest}
    replay_key = f"{doc_id}@{replied_at}#{id_digest}"
    extra_board_keys = [f"{doc_id}@{replied_at}#{doc_digest}"] if doc_digest != id_digest else []
    log_path = os.path.join(adir, "minted-replies.log")
    if os.path.isfile(log_path):
        with open(log_path, encoding="utf-8") as lf:
            used_hashes = {ln.strip().split("#")[-1] for ln in lf if ln.strip()}
        if replay_hashes & used_hashes:
            sys.exit(f"この返事からはすでに承認レコードを発行済みです: {canonical_identity}@{replied_at}")
    if action == "merge":
        board_scoped = bool(has_choice_bindings or ((not is_local_origin_doc) and item_numbered and req_numbered and (item_numbered & req_numbered)))
    elif action == "force_push":
        fp_chk = parse_git_force_push_target(raw_target)
        fp_slug = (fp_chk[1] if fp_chk[0] == "slug" else origin_push_slug_of_dir(fp_chk[3])) if fp_chk else ""
        fp_head_raw = item.get("headRepository") or item.get("headRepo") or ""
        fp_head_slug = (
            str(fp_head_raw.get("nameWithOwner") or "").strip().lower()
            if isinstance(fp_head_raw, dict)
            else (fp_head_raw.strip().lower() if isinstance(fp_head_raw, str) and SLUG_ONLY_RE.fullmatch(fp_head_raw.strip()) else "")
        )
        board_scoped = bool(
            has_choice_bindings
            or (
                (not is_local_origin_doc)
                and fp_slug
                and ((fp_head_slug and fp_slug == fp_head_slug) or (item_scopes and fp_slug in item_scopes))
            )
        )
    else:
        # PR/Issue 番号付き項目からリポジトリ全体への external_post 昇格は boardScoped=False とする
        item_has_numbered_gh = bool(
            item_numbered
            or ISSUE_URL_RE.search(str(item.get("url") or ""))
            or UNAMBIGUOUS_BOARD_PR_ID_RE.match(doc_id)
            or AMBIGUOUS_BOARD_PR_ID_RE.match(doc_id)
        )
        repo_escalation = bool(action == "external_post" and item_has_numbered_gh and not req_numbered)
        if has_choice_bindings:
            board_scoped = not repo_escalation
        elif linear_team_req:
            board_scoped = bool((not is_local_origin_doc) and linear_team_grounded)
        else:
            board_scoped = bool((not is_local_origin_doc) and (not repo_escalation) and item_scopes and bool(item_scopes & req_scopes))
        if action in ("external_post", "deploy", "config_edit") and not has_choice_bindings:
            board_scoped = False
    if reply_note and not evidence_only_note:
        board_scoped = False
    board_detail = str(item.get("detail") or "").strip()
    board_ask = str(item.get("ask") or "").strip()
    board_title = str(item.get("title") or "").strip()
    reply_has_other = bool(_OTHER_POST_VERB_RE.search(reply))
    reply_has_close = bool(_CLOSE_VERB_RE.search(reply))
    reply_has_approve = bool(_APPROVE_REVIEW_RE.search(reply))
    reply_has_req_chg = bool(_REQ_CHANGES_RE.search(reply))
    is_close_pol = reply_has_close or (
        not reply_has_other and not reply_has_approve and not reply_has_req_chg and bool(_CLOSE_VERB_RE.search(board_ask)) and not bool(_OTHER_POST_VERB_RE.search(board_ask))
    )
    allow_approve_pol = reply_has_approve or (
        not reply_has_other and not reply_has_close and not reply_has_req_chg and bool(_APPROVE_REVIEW_RE.search(board_ask))
    )
    allow_req_chg_pol = reply_has_req_chg or (
        not reply_has_other and not reply_has_close and not reply_has_approve and bool(_REQ_CHANGES_RE.search(board_ask))
    )
    post_pol = {
        "isClose": is_close_pol,
        "allowApprove": allow_approve_pol,
        "allowRequestChanges": allow_req_chg_pol,
        "approvedDetail": board_detail,
        "approvedTitle": board_title,
    }
    return {
        "source": f"board:{doc_id}@{replied_at}",
        "replayKey": replay_key,
        "replayHash": id_digest,
        "replayHashes": sorted(replay_hashes),
        "extraReplayKeys": extra_board_keys,
        "logPath": log_path,
        "boardSha": board_sha,
        "boardBase": board_base,
        "boardDiffSha256": board_diff_sha,
        "boardScoped": board_scoped,
        "replyId": str(item.get("replyId") or "").strip(),
        "boardReply": reply,
        "boardItemPath": "" if loaded_from_snapshot else os.path.realpath(item_path),
        "postPolicy": post_pol,
    }


def _used_replay_hashes(log_path: str) -> Set[str]:
    if not os.path.isfile(log_path):
        return set()
    with open(log_path, encoding="utf-8") as lf:
        return {ln.strip().split("#")[-1] for ln in lf if ln.strip()}


def _allowed_merge_flags_from_meta(meta: Dict[str, str]) -> List[str]:
    flags: List[str] = []
    for k, flag in (("allowMerge", "--merge"), ("allowSquash", "--squash"), ("allowRebase", "--rebase")):
        v = str(meta.get(k) or "").strip().lower()
        if v == "true":
            flags.append(flag)
    return flags


def pretool_lease_seconds() -> int:
    raw = (os.environ.get("YOUR_TURN_PRETOOL_LEASE_SECONDS") or "").strip()
    if raw:
        try:
            v = int(raw)
            if v >= 1:
                return v
        except ValueError:
            pass
    return DEFAULT_PRETOOL_LEASE_SECONDS


def check_pr_merge_method_allowed(
    pr_slug: str,
    pr_num: str,
    merge_flag: str,
    pr_meta_fetcher: PrMetaFetcher,
    deadline: Optional[float] = None,
) -> Optional[str]:
    """明示されたマージ方式フラグ（--merge / --squash / --rebase）がリポジトリ設定で許可（true）と確認できない場合はエラー理由を返す（fail-closed）。"""
    if not merge_flag or pr_meta_fetcher is None or "/" not in pr_slug:
        return None
    key_map = {"--merge": "allowMerge", "--squash": "allowSquash", "--rebase": "allowRebase"}
    meta_key = key_map.get(merge_flag)
    if not meta_key:
        return None
    owner, repo = pr_slug.split("/", 1)
    raw_meta = _call_pr_fetcher(pr_meta_fetcher, owner, repo, pr_num, deadline)
    meta = {str(k): str(v) for k, v in raw_meta.items() if v is not None} if isinstance(raw_meta, dict) else {}
    flag_state = str(meta.get(meta_key) or "").strip().lower()
    if flag_state == "true":
        return None
    if flag_state == "false":
        allowed = _allowed_merge_flags_from_meta(meta)
        hint = " / ".join(allowed) if allowed else "リポジトリで許可されたマージ方式"
        return f"リポジトリ {pr_slug} では `{merge_flag}` が許可されていません（許可: {hint}）。承認レコードは消費されていないため、許可された方式で再実行してください。"
    return f"リポジトリ {pr_slug} の許可マージ方式（`{merge_flag}`）を確認できなかったため、承認レコードを消費せずに停止しました（再試行してください）。"


def cmd_grant(
    args: argparse.Namespace,
    remote_sha_fetcher: RemoteShaFetcher = None,
    pr_meta_fetcher: PrMetaFetcher = None,
    pr_diff_equiv_checker: PrDiffEquivChecker = None,
) -> int:
    if args.action not in VALID_ACTIONS:
        sys.exit(f"不正な action: {args.action}")
    if not args.target.strip():
        sys.exit("--target が空です")
    if args.ttl <= 0 or args.ttl > 86400:
        sys.exit("--ttl は 1〜86400 秒で指定してください")

    adir = approval_dir()
    os.makedirs(adir, mode=0o700, exist_ok=True)

    if args.action == "merge":
        requested_norm = validate_merge_target(args.target)
    elif args.action == "force_push":
        requested_norm = validate_force_push_target(args.target)
    else:
        requested_norm = normalize_targets(args.target)
    if not requested_norm:
        sys.exit("--target を正規化できません")

    board_info: Optional[Dict[str, object]] = None
    chat_info: Optional[Dict[str, object]] = None
    board_sha = ""
    board_base = ""
    board_diff_sha = ""
    if args.from_board:
        board_info = verify_board_item(os.path.expanduser(args.from_board), adir, args.action, args.target, requested_norm)
        source_str = str(board_info["source"])
        board_sha = str(board_info.get("boardSha") or "")
        board_base = str(board_info.get("boardBase") or "")
        board_diff_sha = str(board_info.get("boardDiffSha256") or "")
    elif args.chat_approved:
        if not args.source.strip():
            sys.exit("--chat-approved には --source（会話での承認根拠）が必須です")
        tp_env = (os.environ.get("CLAUDE_TRANSCRIPT_PATH") or "").strip()
        chat_info = verify_chat_transcript(tp_env, adir, args.action, requested_norm, source_note=args.source.strip(), raw_target=args.target)
        source_str = f"chat:{args.source.strip()}"
    else:
        sys.exit("--from-board または --chat-approved のいずれかを指定してください")

    arg_base_ref = (getattr(args, "base_ref", "") or "").strip()
    if arg_base_ref and args.action != "merge":
        sys.exit("--base-ref は --action merge でのみ指定できます")

    pr_ref = ""
    head_sha = ""
    base_ref = arg_base_ref
    base_repo = ""
    diff_sha256 = ""
    allowed_merge_flags: List[str] = []
    recommended_cmd = ""
    if args.action == "merge":
        pr_parsed = parse_pr_merge_target(args.target)
        if pr_parsed:
            o_pr, r_pr, n_pr = pr_parsed
            pr_slug = f"{o_pr}/{r_pr}".lower()
            pr_ref = f"{pr_slug}#{n_pr}"
            if board_base and arg_base_ref and board_base != arg_base_ref:
                sys.exit(f"ボード項目の base ブランチ ({board_base}) と --base-ref ({arg_base_ref}) が一致しません")
            grant_deadline = time.monotonic() + 10.0
            meta: Dict[str, str] = {}
            if pr_meta_fetcher is not None:
                raw_meta = _call_pr_fetcher(pr_meta_fetcher, o_pr, r_pr, n_pr, grant_deadline)
                if isinstance(raw_meta, dict):
                    meta = {str(k): str(v) for k, v in raw_meta.items() if v is not None}
                meta_head = str(meta.get("headSha") or "").strip().lower()
                meta_base_ref = str(meta.get("baseRef") or "").strip()
                meta_base_repo = str(meta.get("baseRepo") or "").strip().lower()
                if not FULL_HEX_OID_RE.fullmatch(meta_head) or not meta_base_ref or not meta_base_repo:
                    sys.exit(f"PR {pr_ref} の必須メタデータ（headSha / baseRef / baseRepo）を取得できないため発行を中止しました（fail closed）。")
                if meta_base_repo != pr_slug:
                    sys.exit(f"PR の base リポジトリ ({meta_base_repo}) が対象 ({pr_slug}) と一致しません")
                if board_base and meta_base_ref and board_base != meta_base_ref:
                    sys.exit(f"ボード承認時点の base ブランチ ({board_base}) と現在の PR base ブランチ ({meta_base_ref}) が一致しません")
                if arg_base_ref and meta_base_ref and meta_base_ref != arg_base_ref:
                    sys.exit(f"指定された --base-ref ({arg_base_ref}) と現在の PR base ブランチ ({meta_base_ref}) が一致しません")
                proven_base_ref = board_base if args.from_board else arg_base_ref
                head_sha = resolve_pr_merge_head_sha(
                    o_pr, r_pr, n_pr, board_sha, args.head_sha,
                    remote_sha_fetcher=lambda _o, _r, _n, s=meta_head: s,
                    pr_diff_equiv_checker=pr_diff_equiv_checker, base_ref=proven_base_ref,
                    expected_diff_sha256=board_diff_sha, deadline=grant_deadline, base_sha=str(meta.get("baseSha") or ""),
                )
            else:
                head_sha = resolve_pr_merge_head_sha(
                    o_pr, r_pr, n_pr, board_sha, args.head_sha,
                    remote_sha_fetcher=remote_sha_fetcher, pr_diff_equiv_checker=pr_diff_equiv_checker,
                    base_ref=(arg_base_ref or board_base), expected_diff_sha256=board_diff_sha, deadline=grant_deadline,
                )
                meta_base_ref = meta_base_repo = ""
            requested_norm = {encode_pr_merge_key(pr_slug, n_pr, head_sha)}
            base_ref = meta_base_ref or arg_base_ref or board_base
            base_repo = meta_base_repo or (pr_slug if base_ref else "")
            raw_meta_diff = str(meta.get("diffSha256") or "").strip().lower()
            diff_sha256 = raw_meta_diff if SHA256_HEX_RE.fullmatch(raw_meta_diff) else board_diff_sha
            allowed_merge_flags = _allowed_merge_flags_from_meta(meta)
            flag_part = f" {allowed_merge_flags[0]}" if allowed_merge_flags else ""
            recommended_cmd = f"gh pr merge {n_pr} -R {o_pr}/{r_pr}{flag_part} --match-head-commit {head_sha}"
        elif args.head_sha:
            sys.exit("--head-sha は PR の merge 承認（owner/repo#番号 または PR URL）でのみ指定できます")
    elif args.head_sha:
        sys.exit("--head-sha は --action merge でのみ指定できます")

    eff_ttl = max(args.ttl, 900) if (args.action == "config_edit" and args.ttl == DEFAULT_TTL_SECONDS) else args.ttl

    def _write_token_and_replay() -> Tuple[str, Dict[str, object]]:
        now_ts = time.time()
        _purge_locked(adir, now_ts)
        if board_info is not None:
            b_hashes = set(board_info.get("replayHashes") or [board_info["replayHash"]])
            if b_hashes & _used_replay_hashes(str(board_info["logPath"])):
                sys.exit(f"この返事からはすでに承認レコードを発行済みです: {board_info['source']}")
        eff_chat = chat_info
        if eff_chat is not None and eff_chat.get("logPath"):
            used_c = _used_replay_hashes(str(eff_chat["logPath"]))
            chosen_c = _resolve_chat_replay_or_exit(eff_chat, used_c, args.action, args.target.strip())
            eff_chat = dict(eff_chat, **chosen_c)
        norm = sorted(requested_norm)
        token_seed = f"{args.action}\0{args.target}\0{head_sha}\0{now_ts}\0{os.getpid()}"
        token_id = hashlib.sha256(token_seed.encode("utf-8")).hexdigest()[:20]
        is_b_scoped = bool(board_info.get("boardScoped")) if board_info is not None else False
        is_trusted = is_b_scoped if board_info is not None else bool(eff_chat and eff_chat.get("trustedOrigin"))
        rec: Dict[str, object] = {
            "id": token_id, "action": args.action, "state": STATE_AVAILABLE, "rawTarget": args.target.strip(),
            "normalizedTargets": norm, "source": source_str, "sourceKind": "board" if board_info is not None else "chat",
            "boardScoped": is_b_scoped, "trustedOrigin": is_trusted, "createdAt": now_ts, "expiresAt": now_ts + eff_ttl,
        }
        if eff_chat is not None and eff_chat.get("humanUuid"):
            rec["humanUuid"], rec["humanQuote"] = eff_chat["humanUuid"], str(eff_chat.get("humanQuote") or "")
            if eff_chat.get("transcriptPath"):
                rec["chatTranscriptPath"] = str(eff_chat["transcriptPath"])
        if pr_ref and head_sha:
            rec["prRef"], rec["headSha"] = pr_ref, head_sha
        if base_ref:
            rec["baseRef"] = base_ref
        if base_repo and base_ref:
            rec["baseRepo"] = base_repo
        if diff_sha256:
            rec["diffSha256"] = diff_sha256
        if allowed_merge_flags:
            rec["allowedMergeFlags"] = allowed_merge_flags
        if args.action == "external_post":
            pol_obj = (board_info or {}).get("postPolicy") if board_info is not None else ((eff_chat or {}).get("postPolicy") if eff_chat is not None else None)
            if isinstance(pol_obj, dict):
                rec["postPolicy"] = pol_obj
        if board_info is not None:
            for rk, bk in (("replyId", "replyId"), ("boardReply", "boardReply"), ("boardItemPath", "boardItemPath")):
                if str(board_info.get(bk) or "").strip():
                    rec[rk] = str(board_info[bk]).strip()

        dst = os.path.join(adir, f"{token_id}.json")
        fd, tmp = tempfile.mkstemp(prefix=".appr.", suffix=".tmp", dir=adir)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(rec, f, ensure_ascii=False, indent=2)
                f.write("\n")
            os.chmod(tmp, 0o600)
            info_src = board_info if board_info is not None else (eff_chat if (eff_chat and eff_chat.get("replayKey")) else None)
            replay_log = str(info_src["logPath"]) if info_src is not None else ""
            replay_entries = ([str(info_src["replayKey"])] + [str(k) for k in (info_src.get("extraReplayKeys") or []) if k]) if info_src is not None else []
            if replay_log and replay_entries:
                with open(replay_log, "a", encoding="utf-8") as lf:
                    for re_ln in replay_entries:
                        lf.write(re_ln + "\n")
                    lf.flush()
                    os.fsync(lf.fileno())
                os.chmod(replay_log, 0o600)
            os.replace(tmp, dst)
        except Exception:
            if os.path.exists(tmp):
                os.unlink(tmp)
            raise
        return token_id, rec

    with _approval_lock(adir):
        token_id, _rec = _write_token_and_replay()

    out_obj: Dict[str, object] = {"granted": token_id, "action": args.action, "target": args.target.strip()}
    if head_sha:
        out_obj["headSha"] = head_sha
    if base_ref:
        out_obj["baseRef"] = base_ref
    if allowed_merge_flags:
        out_obj["allowedMergeFlags"] = allowed_merge_flags
    if recommended_cmd:
        out_obj["recommendedCommand"] = recommended_cmd
    print(json.dumps(out_obj, ensure_ascii=False))
    return 0


def _build_wanted(action: str, targets: List[str], head_sha: str = "") -> Tuple[Set[str], List[Tuple[str, str]]]:
    wanted: Set[str] = set()
    wanted_pr_merges: List[Tuple[str, str]] = []
    cli_head_sha = (head_sha or "").strip().lower()
    for t in targets or []:
        ts = (t or "").strip()
        if not ts:
            continue
        if action == "merge":
            dec_pr = decode_pr_merge_key(ts)
            if dec_pr is not None:
                wanted_pr_merges.append(dec_pr)
                continue
            if ts.startswith(("pr-merge-v1:", "gh-pr-merge:", "gh-pr-merge-")):
                wanted.add(ts)
                continue
            pr_t = parse_pr_merge_target(ts)
            if pr_t is not None:
                if cli_head_sha:
                    wanted_pr_merges.append((f"{pr_t[0]}/{pr_t[1]}#{pr_t[2]}".lower(), cli_head_sha))
                continue
        elif action == "force_push":
            if ts.startswith(("git-force-push-v1:", "git-force-push:")):
                wanted.add(ts)
                continue
            fp = parse_git_force_push_target(ts)
            if fp and (fp[0] == "slug" or fp[1]):
                pu = origin_push_url_of_dir(fp[1]) if fp[0] == "dir" else ""
                if fp[0] == "slug" or pu:
                    wanted.add(encode_git_force_push_key(fp[0], fp[1], fp[2], pu))
                continue
        wanted |= normalize_targets(ts)
    return wanted, wanted_pr_merges


def _item_matches_reply_token(item: Dict[str, object], src_ts: str, tok_rid: str, tok_reply: str) -> bool:
    cur_replied_at = str(item.get("repliedAt") or "").strip()
    if not cur_replied_at:
        return False
    if src_ts and cur_replied_at != src_ts:
        return False
    cur_rid = str(item.get("replyId") or "").strip()
    if tok_rid != cur_rid:
        return False
    cur_reply = str(item.get("reply") or "").strip()
    if tok_reply and cur_reply != tok_reply:
        return False
    return True


def _is_board_reply_still_active(rec: Dict[str, object]) -> bool:
    """承認元（ボード返事またはチャット人間発言）が Undo・撤回・削除されていないか検証する。"""
    src = str(rec.get("source") or "")
    if not (src.startswith("board:") and "@" in src[6:]):
        hu, ctp = str(rec.get("humanUuid") or "").strip(), str(rec.get("chatTranscriptPath") or rec.get("reservedTranscriptPath") or "").strip()
        if not hu or not ctp or not os.path.isfile(ctp):
            return True
        seen = False
        try:
            with open(ctp, encoding="utf-8", errors="replace") as cf:
                for ln in cf:
                    if hu in ln and f'"uuid":"{hu}"' in ln.replace(" ", ""):
                        seen = True
                        continue
                    if not seen or '"human"' not in ln:
                        continue
                    obj = json.loads(ln)
                    if not isinstance(obj, dict) or obj.get("isSidechain") or obj.get("isMeta") or obj.get("sourceToolUseID"):
                        continue
                    att = obj.get("attachment") if obj.get("type") == "attachment" else None
                    orig = (att.get("origin") if isinstance(att, dict) and isinstance(att.get("origin"), dict) else obj.get("origin")) or {}
                    if not isinstance(orig, dict) or orig.get("kind") != "human":
                        continue
                    msg = obj.get("message") if obj.get("type") == "user" and "toolUseResult" not in obj else None
                    cnt = (att.get("prompt") or att.get("content")) if isinstance(att, dict) and att.get("type") == "queued_command" else (msg.get("content") if isinstance(msg, dict) else None)
                    t = cnt.strip() if isinstance(cnt, str) else "\n".join(str(b.get("text") or "") for b in (cnt or []) if isinstance(b, dict) and b.get("type") == "text").strip()
                    if t and (REJECT_OR_HOLD_RE.search(t) or (_LIST_NEG_RE.search(t) and not _LIST_APPROVE_RE.search(t))):
                        return False
        except Exception:
            pass
        return True
    src_doc, src_ts = src[6:].rsplit("@", 1)
    tok_rid = str(rec.get("replyId") or "").strip()
    tok_reply = str(rec.get("boardReply") or "").strip()

    checked_any = False
    item_path = str(rec.get("boardItemPath") or "").strip()
    ref_mtime = _parse_valid_ts(rec.get("createdAt")) or 0.0
    if item_path and os.path.isfile(item_path):
        try:
            ref_mtime = min(ref_mtime, os.path.getmtime(item_path)) if ref_mtime > 0 else os.path.getmtime(item_path)
        except OSError:
            pass
    bid = resolve_board_id()
    if bid:
        snap_path = board_items_cache_path(bid)
        if os.path.isfile(snap_path):
            try:
                if os.path.getmtime(snap_path) >= ref_mtime:
                    with open(snap_path, encoding="utf-8") as sf:
                        snap_obj = json.load(sf)
                    if isinstance(snap_obj, dict):
                        snap_item = snap_obj.get(src_doc)
                        if not isinstance(snap_item, dict) or not _item_matches_reply_token(snap_item, src_ts, tok_rid, tok_reply):
                            return False
                        checked_any = True
            except Exception:
                return False

    if item_path:
        if not os.path.isfile(item_path):
            return False
        try:
            with open(item_path, encoding="utf-8") as f:
                raw = json.load(f)
        except Exception:
            return False
        item = raw.get("data") if isinstance(raw, dict) and isinstance(raw.get("data"), dict) else raw
        if not isinstance(item, dict) or not _item_matches_reply_token(item, src_ts, tok_rid, tok_reply):
            return False
        checked_any = True
    return checked_any or not item_path


def _snapshot_candidates_locked(
    adir: str,
    action: str,
    wanted: Set[str],
    wanted_pr_merges: List[Tuple[str, str]],
    now_ts: float,
) -> List[Tuple[float, str, Dict[str, object], List[Tuple[str, str, str, str, str]]]]:
    candidates: List[Tuple[float, str, Dict[str, object], List[Tuple[str, str, str, str, str]]]] = []
    for fn in sorted(os.listdir(adir)):
        if not fn.endswith(".json"):
            continue
        p = os.path.join(adir, fn)
        try:
            with open(p, encoding="utf-8") as f:
                rec = json.load(f)
        except Exception:
            continue
        if not isinstance(rec, dict):
            continue
        if (rec.get("state") or STATE_AVAILABLE) != STATE_AVAILABLE:
            continue
        if rec.get("action") != action:
            continue
        exp_ts = _parse_valid_ts(rec.get("expiresAt"))
        if exp_ts is None or exp_ts <= now_ts:
            continue
        if not _is_board_reply_still_active(rec):
            try:
                os.unlink(p)
            except OSError:
                pass
            continue

        if action == "merge" and wanted_pr_merges:
            rec_pr = str(rec.get("prRef") or "").strip().lower()
            rec_sha = str(rec.get("headSha") or "").strip().lower()
            if not rec_pr or not rec_sha:
                for nt in rec.get("normalizedTargets") or []:
                    dp = decode_pr_merge_key(str(nt))
                    if dp is not None:
                        rec_pr, rec_sha = dp
                        break
            if rec_pr and rec_sha and FULL_HEX_OID_RE.fullmatch(rec_sha) and "#" in rec_pr:
                pr_reqs: List[Tuple[str, str, str, str, str]] = []
                slug_p, num_p = rec_pr.split("#", 1)
                if "/" not in slug_p or not num_p.isdigit():
                    continue
                owner_p, repo_p = slug_p.split("/", 1)
                for req_pr, cmd_sha in wanted_pr_merges:
                    if req_pr == rec_pr and FULL_HEX_OID_RE.fullmatch(cmd_sha):
                        pr_reqs.append((owner_p, repo_p, num_p, rec_sha, cmd_sha))
                if pr_reqs:
                    created_ts = _parse_valid_ts(rec.get("createdAt")) or 0.0
                    candidates.append((created_ts, p, rec, pr_reqs))
                continue

        nt_raw = rec.get("normalizedTargets")
        if not isinstance(nt_raw, list):
            nt_raw = []
        rec_targets = {_canonical_target_key(str(x)) for x in nt_raw}
        matched_keys = rec_targets & wanted
        if matched_keys:
            is_structured_match = any(
                k.startswith(("pr-merge-v1:", "gh-pr-merge:", "git-force-push-v1:", "git-force-push:")) for k in matched_keys
            )
            raw_t = str(rec.get("rawTarget") or "").strip()
            if not is_structured_match and raw_t and not SCHEME_RE.match(raw_t):
                tm_r = TOOL_PREFIX_RE.match(raw_t)
                is_raw_local = bool(tm_r and tm_r.group(2).startswith(("/", ".", "~"))) or (
                    not tm_r
                    and (os.path.sep in raw_t or "/" in raw_t or raw_t.startswith((".", "~")))
                    and not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:#\d+|@.+)?", raw_t)
                )
                if is_raw_local and not (normalize_targets(raw_t) & wanted):
                    continue
            created_ts = _parse_valid_ts(rec.get("createdAt")) or 0.0
            candidates.append((created_ts, p, rec, []))

    candidates.sort(key=lambda x: (0 if x[2].get("trustedOrigin") else 1, x[0]))
    return candidates


def _verify_pr_merge_candidate(
    rec: Dict[str, object],
    pr_reqs: List[Tuple[str, str, str, str, str]],
    meta_cache: Dict[Tuple[str, str, str], Dict[str, str]],
    deadline: float,
    remote_sha_fetcher: RemoteShaFetcher,
    pr_meta_fetcher: PrMetaFetcher,
    repo_dir: str,
    pr_diff_equiv_checker: PrDiffEquivChecker = None,
) -> bool:
    if not pr_reqs:
        return True
    rec_base = str(rec.get("baseRef") or "").strip()
    rec_base_repo = str(rec.get("baseRepo") or "").strip().lower()
    if not rec_base or not rec_base_repo:
        return False
    for owner_p, repo_p, num_p, rec_sha, cmd_sha in pr_reqs:
        if time.monotonic() >= deadline:
            return False
        ck = (owner_p, repo_p, num_p)
        if ck not in meta_cache:
            meta: Dict[str, str] = {}
            if pr_meta_fetcher is not None:
                raw_meta = _call_pr_fetcher(pr_meta_fetcher, owner_p, repo_p, num_p, deadline)
                if isinstance(raw_meta, dict):
                    meta = {str(k): str(v) for k, v in raw_meta.items() if v is not None}
            if time.monotonic() >= deadline:
                return False
            if pr_meta_fetcher is None and not meta.get("headSha") and remote_sha_fetcher is not None:
                raw_sha = _call_pr_fetcher(remote_sha_fetcher, owner_p, repo_p, num_p, deadline)
                rsha = str(raw_sha or "").strip().lower()
                if rsha:
                    meta["headSha"] = rsha
            if time.monotonic() >= deadline:
                return False
            meta_cache[ck] = meta
        meta = meta_cache[ck]
        remote_sha = str(meta.get("headSha") or "").strip().lower()
        if not remote_sha or cmd_sha != remote_sha:
            continue
        cur_base = str(meta.get("baseRef") or "").strip()
        cur_base_repo = str(meta.get("baseRepo") or "").strip().lower()
        expected_slug = f"{owner_p}/{repo_p}".lower()
        if rec_base_repo != expected_slug:
            continue
        if not cur_base_repo or cur_base_repo != expected_slug or cur_base_repo != rec_base_repo:
            continue
        if not cur_base or cur_base != rec_base:
            continue
        if remote_sha == rec_sha:
            return True
        if pr_diff_equiv_checker is not None and _call_diff_equiv_checker(
            pr_diff_equiv_checker, owner_p, repo_p, num_p, cur_base, rec_sha, remote_sha,
            str(rec.get("diffSha256") or ""), deadline, base_sha=str(meta.get("baseSha") or ""),
        ):
            return True
    return False


def _select_verified_paths(
    adir: str, action: str, wanted: Set[str], wanted_pr_merges: List[Tuple[str, str]],
    remote_sha_fetcher: RemoteShaFetcher = None, pr_meta_fetcher: PrMetaFetcher = None,
    pr_diff_equiv_checker: PrDiffEquivChecker = None, repo_dir: str = "", deadline: Optional[float] = None,
) -> List[str]:
    eff_deadline = deadline if deadline is not None else (time.monotonic() + 7.0)
    if time.monotonic() >= eff_deadline:
        return []
    try:
        with _approval_lock(adir, deadline=eff_deadline):
            if time.monotonic() >= eff_deadline:
                return []
            now_ts = time.time()
            _purge_locked(adir, now_ts)
            snap = _snapshot_candidates_locked(adir, action, wanted, wanted_pr_merges, now_ts)
    except TimeoutError:
        return []
    if not snap or time.monotonic() >= eff_deadline:
        return []
    meta_cache: Dict[Tuple[str, str, str], Dict[str, str]] = {}
    verified: List[str] = []
    for _crt, path, rec, pr_reqs in snap:
        if time.monotonic() >= eff_deadline:
            break
        if _verify_pr_merge_candidate(rec, pr_reqs, meta_cache, eff_deadline, remote_sha_fetcher, pr_meta_fetcher, repo_dir, pr_diff_equiv_checker=pr_diff_equiv_checker):
            verified.append(path)
    return verified


def reserve_record_with_meta(
    action: str, targets: List[str], head_sha: str = "", lease_seconds: int = DEFAULT_LEASE_SECONDS,
    invocation_id: str = "", releasable: bool = True, pretool_reserved: bool = False, tool_use_id: str = "",
    transcript_path: str = "", remote_sha_fetcher: RemoteShaFetcher = None, pr_meta_fetcher: PrMetaFetcher = None,
    pr_diff_equiv_checker: PrDiffEquivChecker = None, repo_dir: str = "", post_kind: str = "",
    post_parts: Optional[List[str]] = None, deadline: Optional[float] = None,
) -> Optional[Dict[str, object]]:
    if action not in VALID_ACTIONS:
        return None
    adir = approval_dir()
    if not os.path.isdir(adir):
        return None
    wanted, wanted_pr_merges = _build_wanted(action, targets, head_sha=head_sha)
    if not wanted and not wanted_pr_merges:
        return None
    eff_deadline = deadline if deadline is not None else (time.monotonic() + 7.0)
    verified_paths = _select_verified_paths(
        adir, action, wanted, wanted_pr_merges, remote_sha_fetcher=remote_sha_fetcher,
        pr_meta_fetcher=pr_meta_fetcher, pr_diff_equiv_checker=pr_diff_equiv_checker, repo_dir=repo_dir, deadline=eff_deadline,
    )
    if not verified_paths or time.monotonic() >= eff_deadline:
        return None

    if pretool_reserved:
        eff_lease = max(1, int(lease_seconds or DEFAULT_PRETOOL_LEASE_SECONDS))
    else:
        eff_lease = max(MIN_LEASE_SECONDS, int(lease_seconds or DEFAULT_LEASE_SECONDS))
    try:
        with _approval_lock(adir, deadline=eff_deadline):
            if time.monotonic() >= eff_deadline:
                return None
            now_ts = time.time()
            _purge_locked(adir, now_ts)
            inv_id = invocation_id.strip() or f"inv-{os.getpid()}-{int(now_ts * 1000)}"
            saw_untrusted = False
            for chosen_path in verified_paths:
                if time.monotonic() >= eff_deadline:
                    return None
                if not os.path.isfile(chosen_path):
                    continue
                try:
                    with open(chosen_path, encoding="utf-8") as f:
                        chosen_rec = json.load(f)
                except Exception:
                    continue
                if not isinstance(chosen_rec, dict) or (chosen_rec.get("state") or STATE_AVAILABLE) != STATE_AVAILABLE:
                    continue
                exp_ts = _parse_valid_ts(chosen_rec.get("expiresAt"))
                if exp_ts is None or exp_ts <= now_ts:
                    continue
                if not _matches_external_post_policy(chosen_rec, post_kind, post_parts):
                    continue
                source_val = str(chosen_rec.get("source") or "")
                is_board = (chosen_rec.get("sourceKind") == "board") or source_val.startswith("board:")
                board_scoped = bool(chosen_rec.get("boardScoped")) if "boardScoped" in chosen_rec else False
                trusted_origin = (
                    bool(chosen_rec.get("trustedOrigin"))
                    if "trustedOrigin" in chosen_rec
                    else bool(is_board and board_scoped and chosen_rec.get("action") in ("merge", "force_push"))
                )
                if pretool_reserved and not trusted_origin:
                    saw_untrusted = True
                    continue
                chosen_rec["state"] = STATE_RESERVED
                chosen_rec["reservedAt"] = now_ts
                chosen_rec["leaseUntil"] = now_ts + eff_lease
                chosen_rec["invocationId"] = inv_id
                chosen_rec["releasable"] = bool(releasable)
                if pretool_reserved:
                    chosen_rec["pretoolReserved"] = True
                    if chosen_rec.get("action") == "external_post" and post_kind:
                        chosen_rec["reservedPost"] = [post_kind, None if post_parts is None else [_norm_draft_ws(p) for p in post_parts if isinstance(p, str) and p.strip()]]
                    if tool_use_id.strip():
                        chosen_rec["reservedToolUseId"] = tool_use_id.strip()
                    if transcript_path.strip():
                        chosen_rec["reservedTranscriptPath"] = transcript_path.strip()
                try:
                    _write_json_atomic(chosen_path, chosen_rec)
                except OSError:
                    return None
                tid = str(chosen_rec.get("id") or os.path.splitext(os.path.basename(chosen_path))[0])
                norm_targets = chosen_rec.get("normalizedTargets")
                return {
                    "id": tid,
                    "isBoardOrigin": is_board,
                    "boardScoped": board_scoped,
                    "trustedOrigin": trusted_origin,
                    "normalizedTargets": list(norm_targets) if isinstance(norm_targets, list) else [],
                }
            if saw_untrusted:
                return {"id": "", "isBoardOrigin": False, "boardScoped": False, "trustedOrigin": False, "untrustedOnly": True, "normalizedTargets": []}
    except TimeoutError:
        return None
    return None


def reserve_record(
    action: str, targets: List[str], head_sha: str = "", lease_seconds: int = DEFAULT_LEASE_SECONDS,
    invocation_id: str = "", releasable: bool = True, remote_sha_fetcher: RemoteShaFetcher = None,
    pr_meta_fetcher: PrMetaFetcher = None, pr_diff_equiv_checker: PrDiffEquivChecker = None,
    repo_dir: str = "", deadline: Optional[float] = None,
) -> Optional[str]:
    meta = reserve_record_with_meta(
        action, targets, head_sha=head_sha, lease_seconds=lease_seconds, invocation_id=invocation_id,
        releasable=releasable, remote_sha_fetcher=remote_sha_fetcher, pr_meta_fetcher=pr_meta_fetcher,
        pr_diff_equiv_checker=pr_diff_equiv_checker, repo_dir=repo_dir, deadline=deadline,
    )
    return str(meta["id"]) if meta else None


def _mutate_reserved(
    invocation_id: str = "",
    token_ids: Optional[List[str]] = None,
    release: bool = False,
    force_rollback: bool = False,
    deadline: Optional[float] = None,
) -> int:
    adir = approval_dir()
    inv = (invocation_id or "").strip()
    tids = {str(x).strip() for x in (token_ids or []) if str(x).strip()}
    if not os.path.isdir(adir) or (not inv and not tids):
        return 0
    changed = 0
    try:
        with _approval_lock(adir, deadline=deadline):
            if deadline is not None and time.monotonic() >= deadline:
                return 0
            now_ts = time.time()
            # _purge_locked より先に該当予約レコードを処理し、長時間実行後のリース満了やエラー tool_result との競合を防ぐ
            for fn in sorted(os.listdir(adir)):
                if not fn.endswith(".json"):
                    continue
                p = os.path.join(adir, fn)
                try:
                    with open(p, encoding="utf-8") as f:
                        rec = json.load(f)
                except Exception:
                    continue
                if not isinstance(rec, dict) or rec.get("state") != STATE_RESERVED:
                    continue
                rid = str(rec.get("id") or os.path.splitext(fn)[0])
                rinv, rtu = str(rec.get("invocationId") or ""), str(rec.get("reservedToolUseId") or "")
                if not (((not tids) or (rid in tids)) and ((not inv) or (rinv == inv) or (inv.startswith("tu:") and rtu and inv[3:] == rtu))):
                    continue
                if not release:
                    try:
                        os.unlink(p)
                        changed += 1
                    except OSError:
                        pass
                    continue
                exp_ts, lease_ts = _parse_valid_ts(rec.get("expiresAt")), _parse_valid_ts(rec.get("leaseUntil"))
                if (
                    exp_ts is None or exp_ts <= now_ts or lease_ts is None or lease_ts <= now_ts
                    or (not force_rollback and rec.get("releasable") is False)
                    or rec.get("revokedAfterReserve") or not _is_board_reply_still_active(rec)
                ):
                    try:
                        os.unlink(p)
                    except OSError:
                        pass
                    continue
                rp = rec.pop("reservedPost", None)
                if force_rollback and isinstance(rp, list) and len(rp) == 2 and rp[0]:
                    rec["retryPost"] = rp
                rec["state"] = STATE_AVAILABLE
                for k_rel in ("reservedAt", "leaseUntil", "invocationId", "releasable", "pretoolReserved", "reservedToolUseId", "reservedTranscriptPath"):
                    rec.pop(k_rel, None)
                try:
                    _write_json_atomic(p, rec)
                    changed += 1
                except OSError:
                    pass
            _purge_locked(adir, now_ts)
    except TimeoutError:
        return 0
    return changed


def commit_reserved(invocation_id: str = "", token_ids: Optional[List[str]] = None, deadline: Optional[float] = None) -> int:
    return _mutate_reserved(invocation_id=invocation_id, token_ids=token_ids, release=False, deadline=deadline)


def release_reserved(
    invocation_id: str = "", token_ids: Optional[List[str]] = None, force_rollback: bool = False, deadline: Optional[float] = None
) -> int:
    return _mutate_reserved(invocation_id=invocation_id, token_ids=token_ids, release=True, force_rollback=force_rollback, deadline=deadline)


def release_token_ids(
    token_ids: List[str],
    force_rollback: bool = False,
    deadline: Optional[float] = None,
) -> int:
    if not token_ids:
        return 0
    return release_reserved(token_ids=token_ids, force_rollback=force_rollback, deadline=deadline)


def revoke_records(
    doc_ids: Optional[List[str]] = None,
    token_ids: Optional[List[str]] = None,
    before_or_at_by_doc: Optional[Dict[str, str]] = None,
    active_reply_state_by_doc: Optional[Dict[str, Tuple[str, str]]] = None,
    board_item_dir: Optional[str] = None,
    deadline: Optional[float] = None,
) -> int:
    """未消費（AVAILABLE）の承認レコードを doc_id / token_id / 時刻上限 / 現在有効な返事状態不一致で失効（削除）する。"""
    adir = approval_dir()
    if not os.path.isdir(adir):
        return 0
    dids = {str(x).strip() for x in (doc_ids or []) if str(x).strip()}
    tids = {str(x).strip() for x in (token_ids or []) if str(x).strip()}
    cut_map = {
        str(k).strip(): str(v).strip()
        for k, v in (before_or_at_by_doc or {}).items()
        if str(k).strip() and str(v).strip()
    }
    has_state_map = active_reply_state_by_doc is not None
    reply_state_map = {
        str(k).strip(): (str(v[0] or "").strip(), str(v[1] or "").strip())
        for k, v in (active_reply_state_by_doc or {}).items()
        if str(k).strip() and isinstance(v, (tuple, list)) and len(v) >= 2
    }
    norm_board_dir = os.path.realpath(board_item_dir) if board_item_dir else ""
    if not dids and not tids and not cut_map and not has_state_map:
        return 0
    revoked = 0
    try:
        with _approval_lock(adir, deadline=deadline):
            if deadline is not None and time.monotonic() >= deadline:
                return 0
            now_ts = time.time()
            _purge_locked(adir, now_ts)
            for fn in sorted(os.listdir(adir)):
                if not fn.endswith(".json"):
                    continue
                p = os.path.join(adir, fn)
                try:
                    with open(p, encoding="utf-8") as f:
                        rec = json.load(f)
                except Exception:
                    continue
                cur_st = rec.get("state") or STATE_AVAILABLE
                if not isinstance(rec, dict) or cur_st not in (STATE_AVAILABLE, STATE_RESERVED):
                    continue
                if cur_st == STATE_RESERVED and rec.get("pretoolReserved") is not True:
                    continue
                rid = str(rec.get("id") or os.path.splitext(fn)[0])
                matched = rid in tids
                if not matched:
                    src = str(rec.get("source") or "")
                    if src.startswith("board:") and "@" in src[6:]:
                        src_doc, src_ts = src[6:].rsplit("@", 1)
                        if src_doc in dids:
                            matched = True
                        elif has_state_map:
                            tok_rid = str(rec.get("replyId") or "").strip()
                            if src_doc in reply_state_map:
                                cur_replied_at, cur_rid = reply_state_map[src_doc]
                                if not cur_replied_at or (src_ts and cur_replied_at != src_ts) or tok_rid != cur_rid:
                                    matched = True
                            elif norm_board_dir:
                                rec_item_path = str(rec.get("boardItemPath") or "").strip()
                                if rec_item_path and os.path.dirname(os.path.realpath(rec_item_path)) == norm_board_dir:
                                    matched = True
                        if not matched and src_doc in cut_map:
                            cut_ts = cut_map[src_doc]
                            d_src = parse_iso_dt(src_ts)
                            d_cut = parse_iso_dt(cut_ts)
                            if d_src is not None and d_cut is not None:
                                matched = d_src <= d_cut
                            else:
                                matched = src_ts <= cut_ts
                if matched:
                    if cur_st == STATE_RESERVED:
                        rec["revokedAfterReserve"] = True
                        try:
                            _write_json_atomic(p, rec)
                        except OSError:
                            pass
                    else:
                        try:
                            os.unlink(p)
                            revoked += 1
                        except OSError:
                            pass
    except TimeoutError:
        return 0
    return revoked


def consume_record(
    action: str, targets: List[str], head_sha: str = "", remote_sha_fetcher: RemoteShaFetcher = None,
    pr_meta_fetcher: PrMetaFetcher = None, pr_diff_equiv_checker: PrDiffEquivChecker = None,
    repo_dir: str = "", deadline: Optional[float] = None, emit_stdout: bool = False,
) -> int:
    if action not in VALID_ACTIONS:
        return 1
    adir = approval_dir()
    if not os.path.isdir(adir):
        return 1
    wanted, wanted_pr_merges = _build_wanted(action, targets, head_sha=head_sha)
    if not wanted and not wanted_pr_merges:
        return 1
    eff_deadline = deadline if deadline is not None else (time.monotonic() + 7.0)
    verified_paths = _select_verified_paths(
        adir, action, wanted, wanted_pr_merges, remote_sha_fetcher=remote_sha_fetcher,
        pr_meta_fetcher=pr_meta_fetcher, pr_diff_equiv_checker=pr_diff_equiv_checker, repo_dir=repo_dir, deadline=eff_deadline,
    )
    if not verified_paths or time.monotonic() >= eff_deadline:
        return 1
    try:
        with _approval_lock(adir, deadline=eff_deadline):
            if time.monotonic() >= eff_deadline:
                return 1
            now_ts = time.time()
            _purge_locked(adir, now_ts)
            for chosen_path in verified_paths:
                if time.monotonic() >= eff_deadline:
                    return 1
                if not os.path.isfile(chosen_path):
                    continue
                try:
                    with open(chosen_path, encoding="utf-8") as f:
                        chosen_rec = json.load(f)
                except Exception:
                    continue
                if not isinstance(chosen_rec, dict) or (chosen_rec.get("state") or STATE_AVAILABLE) != STATE_AVAILABLE:
                    continue
                exp_ts = _parse_valid_ts(chosen_rec.get("expiresAt"))
                if exp_ts is None or exp_ts <= now_ts:
                    continue
                try:
                    os.unlink(chosen_path)
                except OSError:
                    return 1
                if emit_stdout:
                    print(json.dumps({"consumed": chosen_rec.get("id"), "source": chosen_rec.get("source")}, ensure_ascii=False))
                return 0
    except TimeoutError:
        return 1
    return 1


def cmd_consume(
    args: argparse.Namespace, remote_sha_fetcher: RemoteShaFetcher = None,
    pr_meta_fetcher: PrMetaFetcher = None, pr_diff_equiv_checker: PrDiffEquivChecker = None,
) -> int:
    return consume_record(
        args.action, list(args.target or []), head_sha=args.head_sha or "", remote_sha_fetcher=remote_sha_fetcher,
        pr_meta_fetcher=pr_meta_fetcher, pr_diff_equiv_checker=pr_diff_equiv_checker,
        repo_dir=getattr(args, "repo_dir", "") or "", emit_stdout=True,
    )


def main(
    argv: Optional[List[str]] = None, remote_sha_fetcher: RemoteShaFetcher = None,
    pr_meta_fetcher: PrMetaFetcher = None, pr_diff_equiv_checker: PrDiffEquivChecker = None,
) -> int:
    p = argparse.ArgumentParser(description="Manage one-time stop-rule approval records")
    sub = p.add_subparsers(dest="cmd", required=True)
    gr = sub.add_parser("grant")
    gr.add_argument("--action", required=True, choices=VALID_ACTIONS)
    gr.add_argument("--target", required=True)
    gr.add_argument("--from-board", default="")
    gr.add_argument("--chat-approved", action="store_true")
    gr.add_argument("--source", default="")
    gr.add_argument("--head-sha", default="")
    gr.add_argument("--base-ref", default="")
    gr.add_argument("--ttl", type=int, default=DEFAULT_TTL_SECONDS)
    cs = sub.add_parser("consume")
    cs.add_argument("--action", required=True, choices=VALID_ACTIONS)
    cs.add_argument("--target", action="append", default=[])
    cs.add_argument("--head-sha", default="")
    cs.add_argument("--repo-dir", default="")
    rs = sub.add_parser("reserve")
    rs.add_argument("--action", required=True, choices=VALID_ACTIONS)
    rs.add_argument("--target", action="append", default=[])
    rs.add_argument("--head-sha", default="")
    rs.add_argument("--lease-seconds", type=int, default=DEFAULT_LEASE_SECONDS)
    rs.add_argument("--invocation-id", default="")
    rs.add_argument("--repo-dir", default="")
    for sub_n in ("commit", "release", "revoke"):
        sp = sub.add_parser(sub_n)
        sp.add_argument("--doc-id" if sub_n == "revoke" else "--invocation-id", action="append" if sub_n == "revoke" else "store", default=[] if sub_n == "revoke" else "")
        sp.add_argument("--token-id", action="append", default=[])
    args = p.parse_args(argv)
    if args.cmd == "grant":
        return cmd_grant(args, remote_sha_fetcher=remote_sha_fetcher, pr_meta_fetcher=pr_meta_fetcher, pr_diff_equiv_checker=pr_diff_equiv_checker)
    if args.cmd == "revoke":
        print(json.dumps({"revoked": revoke_records(doc_ids=list(args.doc_id or []), token_ids=list(args.token_id or []))}, ensure_ascii=False))
        return 0
    if args.cmd == "reserve":
        tid = reserve_record(
            args.action, list(args.target or []), head_sha=args.head_sha or "", lease_seconds=args.lease_seconds,
            invocation_id=args.invocation_id or "", remote_sha_fetcher=remote_sha_fetcher, pr_meta_fetcher=pr_meta_fetcher,
            pr_diff_equiv_checker=pr_diff_equiv_checker, repo_dir=args.repo_dir or "",
        )
        if not tid:
            return 1
        print(json.dumps({"reserved": tid}, ensure_ascii=False))
        return 0
    if args.cmd == "commit":
        n = commit_reserved(invocation_id=args.invocation_id or "", token_ids=list(args.token_id or []))
        print(json.dumps({"committed": n}, ensure_ascii=False))
        return 0 if n > 0 else 1
    if args.cmd == "release":
        n = release_reserved(invocation_id=args.invocation_id or "", token_ids=list(args.token_id or []))
        print(json.dumps({"released": n}, ensure_ascii=False))
        return 0 if n > 0 else 1
    return cmd_consume(args, remote_sha_fetcher=remote_sha_fetcher, pr_meta_fetcher=pr_meta_fetcher, pr_diff_equiv_checker=pr_diff_equiv_checker)


if __name__ == "__main__":
    sys.exit(main())
