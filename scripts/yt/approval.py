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
    return isinstance(val, dict) and "__delete__" in val


def is_delete_tombstone(val: object) -> bool:
    return val is None or (isinstance(val, dict) and len(val) == 1 and val.get("__delete__") is True)


def _one_line(val: object) -> str:
    return " ".join(str(val or "").splitlines()).strip()


def strip_tombstones_dict(raw: object) -> Dict[str, object]:
    if not isinstance(raw, dict) or is_delete_tombstone(raw):
        return {}
    return {str(k): (strip_tombstones_dict(v) if isinstance(v, dict) else v) for k, v in raw.items() if not is_delete_tombstone(v)}


def expand_choice_binding_ops(raw_b: object) -> Optional[List[Tuple[str, str]]]:
    seq = [raw_b] if isinstance(raw_b, dict) else (raw_b if isinstance(raw_b, list) and raw_b else None)
    if not seq:
        return None
    ops: List[Tuple[str, str]] = []
    for el in seq:
        if not isinstance(el, dict) or is_delete_tombstone(el):
            return None
        clean_el = strip_tombstones_dict(el)
        act, tgt, cnt = clean_el.get("action"), clean_el.get("target"), clean_el.get("count", 1)
        if not isinstance(act, str) or act not in VALID_ACTIONS or not isinstance(tgt, str) or not tgt.strip():
            return None
        if isinstance(cnt, bool) or not isinstance(cnt, int) or cnt < 1 or cnt > 50 or len(ops) + cnt > 50:
            return None
        ops.extend([(act, tgt.strip())] * cnt)
    return ops


def choice_bindings_has_action(cb_val: object, act: str) -> bool:
    return any(a == act for v in strip_tombstones_dict(cb_val).values() for a, _ in (expand_choice_binding_ops(v) or []))


def validate_choice_bindings(
    cb_val: object, choices: object = None, require_choices: bool = False, allow_all_deleted: bool = False
) -> Optional[str]:
    if allow_all_deleted and is_delete_tombstone(cb_val):
        return None
    live_cb = strip_tombstones_dict(cb_val) if isinstance(cb_val, dict) else {}
    if not live_cb:
        return None if (isinstance(cb_val, dict) and cb_val and allow_all_deleted) else "choiceBindings は 1 件以上の {選択肢: {action, target[, count]} または配列} を持つオブジェクトで指定してください"
    valid_choices = {str(c).strip() for c in choices if str(c).strip()} if (isinstance(choices, list) and choices) else set()
    if require_choices and not valid_choices:
        return "choiceBindings を指定するときは choices に非空の選択肢配列を一緒に指定してください"
    for k_lbl, b_obj in live_cb.items():
        if not isinstance(k_lbl, str) or not k_lbl.strip():
            return "choiceBindings のキーには空でない選択肢文字列を指定してください"
        if valid_choices and k_lbl not in valid_choices:
            return f"choiceBindings のキー {k_lbl!r} が choices に含まれていません（choices の文字列と一致させてください）"
        if not expand_choice_binding_ops(b_obj):
            return f"choiceBindings[{k_lbl!r}] には有効な action・非空 target（任意で 1〜50 の整数 count）のオブジェクトまたは非空配列を指定してください"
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


def _git_out(path_str: str, *git_args: str) -> Tuple[str, Optional[str]]:
    try:
        p = os.path.realpath(os.path.expanduser(path_str))
        if not os.path.isdir(p):
            return "", None
        r = subprocess.run(["git", "-C", p, *git_args], capture_output=True, text=True, timeout=2)
        return p, ((r.stdout or "").strip() if r.returncode == 0 else None)
    except Exception:
        return "", None


def git_repo_root(path_str: str) -> str:
    p, top = _git_out(path_str, "rev-parse", "--show-toplevel")
    if top:
        return os.path.realpath(top)
    _, inside = _git_out(path_str, "rev-parse", "--is-inside-git-dir")
    return (os.path.dirname(p) if os.path.basename(p) == ".git" else p) if (p and inside == "true") else ""


def origin_slug_of_dir(path_str: str) -> str:
    _, u = _git_out(path_str, "config", "--get", "remote.origin.url")
    return parse_github_origin_slug(u or "")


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
    p, out = _git_out(path_str, "remote", "get-url", "--push", "--all", "--", "origin")
    if not out:
        return ""
    urls = list(dict.fromkeys(_normalize_push_url(ln, p) for ln in out.splitlines() if ln.strip()))
    return urls[0] if len(urls) == 1 else ""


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
    s = (raw_state or "").strip()
    if not s:
        return ""
    if HEX_OID_RE.fullmatch(s):
        return s.lower()
    head_part = s.split(":", 1)[0].strip()
    if ":" in s and HEX_OID_RE.fullmatch(head_part):
        return head_part.lower()
    m_at = re.match(r"^[A-Za-z0-9_./-]+#\d+@([0-9a-fA-F]{7,40})(?:\s|$)", s)
    return m_at.group(1).lower() if m_at else ""


def _extract_pr_state_base(raw_state: str) -> str:
    s = (raw_state or "").strip()
    if ":" not in s:
        return ""
    parts = s.split(":")
    return parts[1].strip() if (len(parts) >= 2 and HEX_OID_RE.fullmatch(parts[0].strip())) else ""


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
    arg_clean = (arg_head_sha or "").strip().lower()
    if arg_head_sha and not FULL_HEX_OID_RE.fullmatch(arg_clean):
        sys.exit(f"--head-sha の形式が不正です（{_one_line(arg_head_sha)}）。40〜64 桁の 16 進コミット SHA を指定すると通ります。")
    if not board_sha and not arg_clean:
        sys.exit(f"PR の merge 承認には期待 head SHA が必要です。会話で「{owner}/{repo}#{pr_num} をマージして」と答えて --head-sha <40桁SHA> を付けるか、state 付きのボード項目で承認すると通ります。")
    remote_sha = remote_sha_fetcher(owner, repo, pr_num) if remote_sha_fetcher else ""
    if not remote_sha:
        sys.exit(f"GitHub API から {owner}/{repo}#{pr_num} の現在 head SHA を取得できません。通信・権限を確認して再実行すると通ります。")
    if arg_clean and arg_clean != remote_sha:
        sys.exit(f"--head-sha ({arg_clean}) と現在の PR head SHA ({remote_sha}) が一致しません。最新差分を確認し会話で「{owner}/{repo}#{pr_num} をマージして」と承認し直して最新 SHA を指定すると通ります。")
    if board_sha and not _sha_compatible(board_sha, remote_sha):
        diff_unchanged = bool(
            pr_diff_equiv_checker is not None and base_ref
            and _call_diff_equiv_checker(pr_diff_equiv_checker, owner, repo, pr_num, base_ref, board_sha, remote_sha, expected_diff_sha256, deadline, base_sha=base_sha)
        )
        if not diff_unchanged:
            if board_sha and arg_clean and not _sha_compatible(board_sha, arg_clean):
                sys.exit(f"ボード承認時点の state ({board_sha}) と --head-sha ({arg_clean}) が一致しません。ボードで最新の PR 状態に承認選択肢を選び直すと通ります。")
            sys.exit(f"ボード承認時点の head SHA ({board_sha}) から現在の PR ({remote_sha}) で差分が変わっています。ボードで最新の差分に承認選択肢を選び直すと通ります。")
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
                    sys.exit(f"{action_label} のパスとブランチの '@' 区切りが曖昧です（{_one_line(raw)}）。owner/repo@ブランチ 形式で指定すると通ります。")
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


def _is_plain_local_path(x: str) -> bool:
    return bool((os.path.sep in x or "/" in x or x.startswith((".", "~"))) and not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:#\d+|@.+)?", x))


def _canonical_target_key(raw_key: str) -> str:
    x = str(raw_key or "")
    if x.startswith(("pr-merge-v1:", "gh-pr-merge:", "git-force-push-v1:", "git-force-push:")):
        return x
    if not SCHEME_RE.match(x):
        tm = TOOL_PREFIX_RE.match(x)
        if tm:
            prefix, raw_p = tm.groups()
            return f"{prefix.lower()}:{os.path.normcase(raw_p) if raw_p.startswith(('/', '.', '~')) else raw_p.lower()}"
        if _is_plain_local_path(x):
            return os.path.normcase(x)
    return x.lower()


def normalize_targets(raw: str) -> Set[str]:
    s = (raw or "").strip()
    if not s:
        return set()
    if s.startswith(("pr-merge-v1:", "gh-pr-merge:", "git-force-push-v1:", "git-force-push:")):
        return {s}
    tm_local = TOOL_PREFIX_RE.match(s) if not SCHEME_RE.match(s) else None
    is_tool_local = bool(tm_local and tm_local.group(2).startswith(("/", ".", "~")))
    is_plain_local = bool(not SCHEME_RE.match(s) and not tm_local and _is_plain_local_path(s))
    out: Set[str] = set() if (is_tool_local or is_plain_local) else {s.lower()}
    s_no_slash = s.rstrip("/")
    for rx, kind_u in ((PR_URL_RE, "pull"), (ISSUE_URL_RE, "issues")):
        for m_u in rx.finditer(s_no_slash):
            o, r, n = m_u.groups()
            out.update((f"https://github.com/{o}/{r}/{kind_u}/{n}".lower(), f"{o}/{r}#{n}".lower()))
    sm = SLUG_NUM_RE.match(s)
    if sm:
        o, r, n = sm.groups()
        out.update((f"{o}/{r}#{n}".lower(), f"https://github.com/{o}/{r}/pull/{n}".lower(), f"https://github.com/{o}/{r}/issues/{n}".lower()))
    if not SCHEME_RE.match(s):
        if tm_local:
            prefix, raw_p = tm_local.groups()
            if raw_p.startswith(("/", ".", "~")):
                out.add(f"{prefix.lower()}:{os.path.normcase(raw_p)}")
                try:
                    out.add(f"{prefix.lower()}:{_norm_local_path(raw_p)}")
                except OSError:
                    pass
            else:
                out.add(f"{prefix.lower()}:{raw_p.lower()}")
        elif is_plain_local:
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
    return ts if (math.isfinite(ts) and ts > 0) else None


def _msg_text(cnt: object) -> str:
    if isinstance(cnt, str):
        return cnt.strip()
    if isinstance(cnt, list):
        return "\n".join(str(b.get("text") or "") for b in cnt if isinstance(b, dict) and b.get("type") == "text").strip()
    return ""


def _iter_records(adir: str) -> Iterator[Tuple[str, str, Dict[str, object]]]:
    if not os.path.isdir(adir):
        return
    for fn in sorted(os.listdir(adir)):
        if not fn.endswith(".json"):
            continue
        p = os.path.join(adir, fn)
        try:
            with open(p, encoding="utf-8") as f:
                rec = json.load(f)
            if isinstance(rec, dict):
                yield fn, p, rec
        except Exception:
            continue


def _transcript_pretool_outcome(transcript_path: str, tool_use_id: str) -> str:
    tu, tp = (tool_use_id or "").strip(), (transcript_path or "").strip()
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
                tur, msg = e.get("toolUseResult"), e.get("message")
                content = msg.get("content") if isinstance(msg, dict) else None
                for blk in (content if isinstance(content, list) else []):
                    if not isinstance(blk, dict) or blk.get("type") != "tool_result" or str(blk.get("tool_use_id") or "").strip() != tu:
                        continue
                    raw_c = blk.get("content")
                    txt = raw_c if isinstance(raw_c, str) else ("\n".join(str(x.get("text") or "") for x in raw_c if isinstance(x, dict)) if isinstance(raw_c, list) else str(raw_c or ""))
                    if bool(blk.get("is_error")) and isinstance(tur, str) and tur.lstrip().startswith("Error: PreToolUse:") and txt.lstrip().startswith("PreToolUse:"):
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
    for _fn, p, obj in _iter_records(adir):
        try:
            exp_ts = _parse_valid_ts(obj.get("expiresAt"))
            if exp_ts is None or exp_ts <= now_ts:
                os.unlink(p); continue
            if obj.get("state") == STATE_RESERVED:
                lease_ts = _parse_valid_ts(obj.get("leaseUntil"))
                if obj.get("pretoolReserved") is True:
                    outcome = _transcript_pretool_outcome(str(obj.get("reservedTranscriptPath") or ""), str(obj.get("reservedToolUseId") or ""))
                    if outcome == "pretool_blocked":
                        (_restore_pretool_reserved(p, obj) if (not obj.get("revokedAfterReserve") and _is_board_reply_still_active(obj)) else os.unlink(p))
                    elif outcome == "executed" or lease_ts is None or lease_ts <= now_ts:
                        os.unlink(p)
                elif lease_ts is None or lease_ts <= now_ts:
                    os.unlink(p)
        except Exception:
            pass


def extract_item_scopes(item: dict, doc_id: str) -> Tuple[Set[str], Set[str]]:
    scopes, primary_pr_refs = set(), set()
    primary_url = str(item.get("url") or "").strip().rstrip("/")
    for pm in PR_URL_RE.finditer(primary_url):
        o, r, n = pm.groups()
        primary_pr_refs.add(f"{o}/{r}#{n}".lower())
    had_url_pr = bool(primary_pr_refs)
    texts = [primary_url, str(item.get("work") or "")] + [
        u for lk in (item.get("links") or []) for u in (lk.get("url") if isinstance(lk, dict) else lk,) if isinstance(u, str)
    ]
    for raw in texts:
        t = raw.strip()
        if not t:
            continue
        scopes |= normalize_targets(t)
        for rx in (PR_URL_RE, ISSUE_URL_RE):
            for m_g in rx.finditer(t):
                slug = f"{m_g.group(1)}/{m_g.group(2)}".lower()
                scopes.update((slug, f"gh-release:{slug}"))
        for gm in GH_REPO_URL_RE.finditer(t):
            r_clean = re.sub(r"\.git$", "", gm.group(2))
            slug = f"{gm.group(1)}/{r_clean}".lower()
            scopes.update((slug, f"gh-release:{slug}"))
        scopes.update(sm.group(1).lower() for sm in SLACK_URL_RE.finditer(t))
        scopes.update(cm.group(1).lower() for cm in CHATWORK_URL_RE.finditer(t))

    explicit_repo = str(item.get("repo") or "").strip()
    if SLUG_ONLY_RE.fullmatch(explicit_repo):
        slug_exp = explicit_repo.lower()
        scopes.update((slug_exp, f"gh-release:{slug_exp}"))
        if doc_id.startswith("pr-") and not had_url_pr:
            tail_num = doc_id.rsplit("-", 1)[-1]
            if tail_num.isdigit():
                primary_pr_refs.add(f"{slug_exp}#{tail_num}")
                scopes |= normalize_targets(f"{slug_exp}#{tail_num}")
                had_url_pr = True
    m_pr = UNAMBIGUOUS_BOARD_PR_ID_RE.match(doc_id)
    if m_pr:
        slug, n = f"{m_pr.group(1)}/{m_pr.group(2)}".lower(), m_pr.group(3)
        if doc_id.startswith("pr-") and not had_url_pr:
            primary_pr_refs.add(f"{slug}#{n}")
        if not had_url_pr:
            scopes |= normalize_targets(f"{slug}#{n}") | {slug, f"gh-release:{slug}"}
    if doc_id.lower().startswith("issue-") and not m_pr and not AMBIGUOUS_BOARD_PR_ID_RE.match(doc_id):
        scopes.add(doc_id[6:].lower())
    for rx_d in (SLACK_DOC_RE, CHATWORK_DOC_RE):
        md = rx_d.match(doc_id)
        if md:
            scopes.add(md.group(1).lower())
    full_blob = " ".join(texts + [str(item.get("title") or ""), str(item.get("detail") or ""), doc_id])
    scopes.update(lid.lower() for lid in LINEAR_ID_RE.findall(full_blob))
    scopes.update(em.lower() for em in EMAIL_RE.findall(full_blob))
    return scopes, primary_pr_refs


def requested_scopes(raw_target: str, requested_norm: Set[str], action: str = "") -> Tuple[Set[str], Set[str], bool]:
    req_scopes, req_numbered, s = set(requested_norm), set(), raw_target.strip().rstrip("/")
    for rx in (PR_URL_RE, ISSUE_URL_RE):
        for m_u in rx.finditer(s):
            req_numbered.add(f"{m_u.group(1)}/{m_u.group(2)}#{m_u.group(3)}".lower())
    sm = SLUG_NUM_RE.match(s)
    if sm:
        req_numbered.add(f"{sm.group(1)}/{sm.group(2)}#{sm.group(3)}".lower())
    cand_dir = ""
    gm = parse_git_force_push_target(raw_target) if action == "force_push" else None
    if gm:
        if gm[0] == "dir":
            cand_dir = gm[3]
        else:
            req_scopes.add(gm[1])
    elif not SCHEME_RE.match(s):
        tm = TOOL_PREFIX_RE.match(s)
        cand_dir = tm.group(2) if (tm and tm.group(2).startswith(("/", ".", "~"))) else (s if _is_plain_local_path(s) else "")
    is_local_dir = bool(cand_dir and os.path.isdir(os.path.expanduser(cand_dir)))
    if cand_dir:
        slug = origin_push_slug_of_dir(cand_dir) if action == "force_push" else origin_slug_of_dir(cand_dir)
        if slug:
            req_scopes.add(slug)
    return req_scopes, req_numbered, is_local_dir


def validate_merge_target(raw_target: str) -> Set[str]:
    pr = parse_pr_merge_target(raw_target)
    if pr:
        return {f"{pr[0]}/{pr[1]}#{pr[2]}".lower(), f"https://github.com/{pr[0]}/{pr[1]}/pull/{pr[2]}".lower()}
    sys.exit(f"merge の --target が不正です（{_one_line(raw_target)}）。owner/repo#番号 または PR URL を指定すると通ります。")


def validate_force_push_target(raw_target: str) -> Set[str]:
    fp = parse_git_force_push_target((raw_target or "").strip(), allow_ambiguous_check=True)
    if fp:
        kind, repo_id, ref_id, raw_repo = fp
        push_url = ""
        if kind == "dir":
            if not os.path.isdir(os.path.expanduser(raw_repo)) or not repo_id:
                sys.exit(f"force_push の対象ディレクトリが有効な Git リポジトリではありません（{_one_line(raw_repo)}）。Git リポジトリのパス@ブランチ または owner/repo@ブランチ を指定すると通ります。")
            push_url = origin_push_url_of_dir(repo_id)
            if not push_url:
                sys.exit(f"force_push の対象リポジトリに単一の origin push URL がありません（{_one_line(raw_repo)}）。origin を設定するか owner/repo@ブランチ を指定すると通ります。")
        return {encode_git_force_push_key(kind, repo_id, ref_id, push_url)}
    sys.exit(f"force_push の --target が不正です（{_one_line(raw_target)}）。owner/repo@ブランチ または /path/to/repo@ブランチ を指定すると通ります。")


def _item_head_repo_slug(item: Dict[str, object]) -> str:
    raw_hr = item.get("headRepository") or item.get("headRepo") or ""
    if isinstance(raw_hr, dict):
        return str(raw_hr.get("nameWithOwner") or "").strip().lower()
    return raw_hr.strip().lower() if (isinstance(raw_hr, str) and SLUG_ONLY_RE.fullmatch(raw_hr.strip())) else ""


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


def _check_item_target_scope(
    clean_id: str, item: Dict[str, object], act: str, raw_target: str, scope_known: bool = True, strict_grant: bool = False, label: str = ""
) -> Optional[str]:
    item_scopes, item_numbered = extract_item_scopes(item, clean_id)
    primary_gh_numbered = _primary_github_numbered_refs(item, clean_id, item_numbered)
    is_local_origin_doc = clean_id.startswith(("chat-", "note-"))
    doc_pr_m = re.match(r"^pr-.+-(\d+)$", clean_id)
    doc_pr_num = doc_pr_m.group(1) if doc_pr_m else ""
    pfx = f"choiceBindings[{label!r}] の " if label else ""
    if AMBIGUOUS_BOARD_PR_ID_RE.match(clean_id) and scope_known and not primary_gh_numbered and not item_scopes:
        return f"主 URL のないボード項目 ID（{clean_id}）からは対象を特定できません（項目に url を追加してボードで承認し直すと通ります）"
    if act == "merge":
        pr_p = parse_pr_merge_target(raw_target)
        if not pr_p:
            return f"{pfx}merge target には owner/repo#番号 または PR URL を指定してください: {_one_line(raw_target)}"
        req_pr_ref, req_pr_num = f"{pr_p[0]}/{pr_p[1]}#{pr_p[2]}".lower(), pr_p[2]
        if (item_numbered and req_pr_ref not in item_numbered) or (doc_pr_num and req_pr_num != doc_pr_num):
            return f"{pfx}対象 PR（{req_pr_ref}）がボード項目（{clean_id}）と一致しません（{req_pr_ref} 用の項目または会話で承認を得ると通ります）"
        if scope_known and item_scopes and not is_local_origin_doc:
            norm_m = {req_pr_ref, f"https://github.com/{pr_p[0]}/{pr_p[1]}/pull/{pr_p[2]}".lower()}
            req_sc, _, _ = requested_scopes(raw_target, norm_m, action="merge")
            if not (item_scopes & req_sc):
                return f"{pfx}対象 PR（{_one_line(raw_target)}）が項目のスコープと一致しません（対象 PR の url を持つ項目で承認を得ると通ります）"
    elif act == "force_push":
        fp = parse_git_force_push_target(raw_target)
        if not fp:
            return f"{pfx}force_push target には owner/repo@ブランチ または /path/to/repo@ブランチ を指定してください: {_one_line(raw_target)}"
        item_branch = str(item.get("headRefName") or item.get("branch") or "").strip()
        if item_branch and (not _valid_force_push_ref(item_branch) or canonical_force_push_ref(fp[2]) != canonical_force_push_ref(item_branch)):
            return f"{pfx}ブランチ（{fp[2]}）とボード項目のブランチ（{item_branch}）が一致しません（{item_branch} を指定するか対象ブランチで承認を得ると通ります）"
        hr_slug, primary_slugs = _item_head_repo_slug(item), {r.split("#", 1)[0] for r in item_numbered}
        if not strict_grant:
            if scope_known and fp[0] == "slug" and not is_local_origin_doc:
                if (hr_slug and fp[1] != hr_slug) or (not hr_slug and item.get("isCrossRepository") is False and primary_slugs and fp[1] not in primary_slugs) or (item_scopes and fp[1] not in item_scopes):
                    return f"{pfx}リポジトリ（{fp[1]}）が項目のスコープと一致しません（対象リポジトリの url を持つ項目で承認を得ると通ります）"
            return None
        target_slug = fp[1] if fp[0] == "slug" else origin_push_slug_of_dir(fp[3])
        prompt_text = "\n".join(str(item.get(k) or "") for k in ("ask", "detail", "title"))
        short_ref = fp[2][11:] if fp[2].startswith("refs/heads/") else fp[2]
        toks = ([f"{target_slug}@{fp[2]}", f"{target_slug}@{short_ref}"] if target_slug else []) + (
            [raw_target.strip(), f"{fp[1]}@{fp[2]}", f"{fp[1]}@{short_ref}"] if (is_local_origin_doc and fp[0] == "dir") else []
        )
        has_prompt_ref = (f"@{fp[2]}" in prompt_text or f"@{short_ref}" in prompt_text) and any(_exact_target_in_text(t, prompt_text) for t in toks if "@" in t)
        if not item_branch and not has_prompt_ref:
            return "force_push のボード項目にブランチ記載がありません（headRefName または本文に <owner/repo>@<ブランチ> を入れてボードで承認し直すと通ります）"
        ho_raw = item.get("headRepositoryOwner")
        h_owner = (str(ho_raw.get("login") or "") if isinstance(ho_raw, dict) else str(ho_raw or "")).strip().lower()
        if hr_slug:
            if target_slug != hr_slug:
                return f"PR の head リポジトリ（{hr_slug}）と force_push 先（{target_slug or '不明'}）が一致しません（{hr_slug} 向けに発行すると通ります）"
        elif bool(item.get("isCrossRepository")):
            return "fork PR の force_push 承認には headRepository（nameWithOwner）を項目に記載してボードで承認し直すと通ります"
        elif (h_owner and (not target_slug or target_slug.split("/", 1)[0] != h_owner)) or (
            (item_numbered or clean_id.startswith("pr-")) and (
                (item.get("isCrossRepository") is False and (not target_slug or (primary_slugs and target_slug not in primary_slugs)))
                or (item.get("isCrossRepository") is not False and not has_prompt_ref)
            )
        ) or (item_scopes and not is_local_origin_doc and (not target_slug or target_slug not in item_scopes)):
            return f"ボード項目のリポジトリスコープと force_push 先（{target_slug or '不明'}）が一致しません（対象リポジトリの項目で承認を得ると通ります）"
    else:
        norm_t = normalize_targets(raw_target)
        if not norm_t:
            return f"{pfx}target を正規化できません（{_one_line(raw_target)}）。owner/repo#番号・URL・linear-team:<KEY> 等で指定してください"
        linear_grounded = False
        if act == "external_post" and raw_target.strip().lower().startswith("linear-team:"):
            lt_val = raw_target.split(":", 1)[1].strip()
            if not lt_val or not re.fullmatch(r"[A-Za-z0-9_](?:[A-Za-z0-9_.-]*[A-Za-z0-9_-])?", lt_val):
                return f"{pfx}linear-team: キーが不正です（{_one_line(raw_target)}）。linear-team:<TEAM_KEY> 形式で指定してください"
            if scope_known and not _is_linear_team_grounded(item, lt_val):
                return f"{pfx}Linear チーム（{lt_val}）の根拠（Team URL または linear-team:{lt_val}）を項目に記載して承認を得ると通ります"
            linear_grounded = True
        req_sc, req_num_sc, _ = requested_scopes(raw_target, norm_t, action=act)
        if req_num_sc and not is_local_origin_doc:
            if (doc_pr_num and not any(r.endswith(f"#{doc_pr_num}") for r in req_num_sc)) or (
                primary_gh_numbered and not (primary_gh_numbered & req_num_sc)
            ):
                return f"{pfx}対象番号（{sorted(req_num_sc)}）がボード項目（{clean_id}）の主対象と一致しません（対象ごとの項目で承認を得ると通ります）"
        if scope_known and item_scopes and not is_local_origin_doc and not linear_grounded and not (item_scopes & req_sc):
            return f"{pfx}target（{_one_line(raw_target)}）が項目のスコープと一致しません（対象の url や ID を持つ項目で承認を得ると通ります）"
    return None


def validate_item_choice_bindings_scope(
    doc_id: str, item: Dict[str, object], cb_val: object, choices: object = None,
    require_choices: bool = False, allow_all_deleted: bool = False, scope_known: bool = True,
) -> Optional[str]:
    err = validate_choice_bindings(cb_val, choices=choices, require_choices=require_choices, allow_all_deleted=allow_all_deleted)
    if err:
        return err
    for k_lbl, b_obj in strip_tombstones_dict(cb_val).items():
        for b_act, b_tgt in dict.fromkeys(expand_choice_binding_ops(b_obj) or []):
            s_err = _check_item_target_scope((doc_id or "").strip(), item, b_act, b_tgt, scope_known=scope_known, strict_grant=False, label=k_lbl)
            if s_err:
                return s_err
    return None


def _is_linear_team_grounded(item: Dict[str, object], lt_val: str) -> bool:
    url_s, body_s = str(item.get("url") or ""), "\n".join(str(item.get(k) or "") for k in ("ask", "detail"))
    teams = {m.group(1).rstrip(".").lower() for m in re.finditer(r"https?://linear\.app/[^/\s]+/team/([A-Za-z0-9_.-]+)(?:/|[\s)>\]\"']|$)", url_s, re.I)} | {
        m.group(1).rstrip(".").lower() for m in re.finditer(r"(?<![A-Za-z0-9_./-])linear-team:([A-Za-z0-9_.-]+)(?![A-Za-z0-9_.-])", body_s, re.I)
    }
    return lt_val.lower() in (teams - {""})


def _iter_transcript_objs(tp: str) -> Iterator[Tuple[dict, str, dict]]:
    with open(tp, encoding="utf-8", errors="replace") as f:
        for line in f:
            if '"type"' not in line:
                continue
            try:
                obj = json.loads(line)
            except ValueError:
                continue
            if isinstance(obj, dict) and not obj.get("isSidechain") and not obj.get("isMeta") and not obj.get("sourceToolUseID"):
                yield obj, str(obj.get("type") or ""), (obj.get("origin") if isinstance(obj.get("origin"), dict) else {})


def is_subsession_transcript(transcript_path: str) -> bool:
    tp = (transcript_path or "").strip()
    if not tp:
        return False
    if "/subagents/" in tp.replace("\\", "/"):
        return True
    if not os.path.isfile(tp):
        return False
    first_checked, human_count, saw_user_prompt = False, 0, False
    try:
        for obj, tp_val, origin in _iter_transcript_objs(tp):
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
                if str(obj.get("clientPlatform") or "") in ("claude_code_mcp_seed", "claude_code_mcp") or origin.get("kind") == "task-notification":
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


def _extract_draft_sections(detail: str) -> Tuple[List[str], bool, List[str]]:
    kept = [ln for ln in str(detail or "").replace("\r\n", "\n").split("\n") if not _BOARD_META_LINE_RE.match(ln)]
    d_idx = [i for i, ln in enumerate(kept) if _DRAFT_DELIM_RE.match(ln)]
    lbl_idx = [i for i in d_idx if re.match(r"^\s*-{3,}\s+\S", kept[i])]
    lbl_secs: List[str] = []
    if len(lbl_idx) >= 2:
        for pos, st_i in enumerate(lbl_idx):
            nx_i = lbl_idx[pos + 1] if pos + 1 < len(lbl_idx) else len(kept)
            in_d = [d for d in d_idx if st_i < d < nx_i]
            lbl_secs.append("\n".join(kept[st_i + 1 : (in_d[-1] if in_d else nx_i)]).strip())
        return lbl_secs, True, lbl_secs
    if len(lbl_idx) == 1:
        end_i = d_idx[-1] if d_idx[-1] > lbl_idx[0] else len(kept)
        return ["\n".join(kept[lbl_idx[0] + 1 : end_i]).strip()], True, []
    if len(d_idx) >= 2:
        return ["\n".join(kept[d_idx[0] + 1 : d_idx[-1]]).strip()], True, []
    return ["\n".join(kept).strip()], False, []


def _extract_draft_blocks(detail: str) -> List[str]:
    secs, is_delim, _ = _extract_draft_sections(detail)
    blocks: List[str] = []
    for sec in secs:
        ns = _norm_draft_ws(sec)
        if ns and ns not in blocks:
            blocks.append(ns)
        if not is_delim:
            for para in re.split(r"\n\s*\n", sec):
                np = _norm_draft_ws(para)
                if np and np not in blocks:
                    blocks.append(np)
    return blocks


def _extract_title_body_pairs(detail: str) -> List[Tuple[str, str]]:
    secs, _, _ = _extract_draft_sections(detail)
    pairs: List[Tuple[str, str]] = []
    for sec in secs:
        sp = re.split(r"\n\s*\n", sec.strip(), maxsplit=1)
        if len(sp) < 2 and "\n" in sec.strip():
            sp = sec.strip().split("\n", 1)
        if len(sp) == 2 and _norm_draft_ws(sp[0]) and _norm_draft_ws(sp[1]):
            pairs.append((_norm_draft_ws(sp[0]), _norm_draft_ws(sp[1])))
    return pairs


_CHAT_CLOSE_RE = re.compile(
    r"(?<![A-Za-z])(?:close|closed|done|cancel(?:ed|led)?|completed|duplicate|wontfix)(?![A-Za-z])|won't\s+fix|クローズ|閉じ|キャンセル|取消|取り消",
    re.I,
)
_CHAT_CANCEL_RE = re.compile(r"(?<![A-Za-z])(?:cancel(?:ed|led)?|duplicate|wontfix)(?![A-Za-z])|won't\s+fix|キャンセル|取消|取り消", re.I)
_CHAT_DONE_RE = re.compile(r"(?<![A-Za-z])(?:done|completed)(?![A-Za-z])|完了", re.I)
_APPROVE_REVIEW_RE = re.compile(r"(?<![A-Za-z])(?:approve|lgtm)(?![A-Za-z])|(?:pr|プルリク|pull\s*request|レビュー)\s*を?\s*承認", re.I)
_REQ_CHANGES_RE = re.compile(r"request[-_\s]*changes|変更を?要求|修正を?要求|差し戻", re.I)
_REVIEWER_VERB_RE = re.compile(r"(?<![A-Za-z])reviewer(?![A-Za-z])|レビュ[アァ]ー?", re.I)
_LABEL_VERB_RE = re.compile(r"(?<![A-Za-z])labels?(?![A-Za-z])|ラベル", re.I)
_NONLABEL_POST_RE = re.compile(r"(?<![A-Za-z])(?:comment|create|edit|post|reply|send)(?![A-Za-z])|コメント|投稿|起票|作成|編集|更新|送信|返信", re.I)
_OTHER_POST_VERB_RE = re.compile(
    r"(?<![A-Za-z])(?:comment|create|edit|post|reply|send|reviewer|labels?)(?![A-Za-z])|コメント|投稿|起票|作成|編集|更新|送信|返信|レビュ[アァ]ー?|ラベル",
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


def _strip_list_head_and_targets(item_text: str, raw_target: str, norm_targets: List[str]) -> str:
    s = re.sub(r"^\s*(?:[-*+]\s+)?(?:\[\d+\]|\d+[.)．])\s*", "", str(item_text or "").strip())
    cands = sorted({raw_target.strip()} | {t.strip() for t in norm_targets if t and not t.startswith(("pr-merge-v1:", "git-force-push-v1:"))}, key=len, reverse=True)
    m_v = re.match(r"^([^:：「『(\"'\n]{1,32}?)[:：]\s*", s)
    had_pre = bool(m_v and not s.lstrip().startswith(("http://", "https://")) and not s.lstrip().lower().startswith("linear-team:") and not any(_exact_target_in_text(c, m_v.group(1)) for c in cands if c))
    s = s[m_v.end() :] if (had_pre and m_v) else s
    for cand in cands:
        if cand:
            s = re.sub(re.escape(cand), " ", s, count=1, flags=re.I)
    if not had_pre and not s.lstrip().startswith((":", "：")):
        s = re.sub(r"^\s*[にへをで]\s*[^:：「『(\"'\n]{1,24}?[:：]\s*", "", s)
    return s.strip().lstrip(":：—–- \t").strip()


def _labels_exact_match(body_vals: List[str], text: str, raw_target: str, norm_targets: List[str], mode: str) -> bool:
    req = {_norm_draft_ws(x).lower() for p in body_vals for x in p.split(",") if _norm_draft_ws(x)}
    if not req:
        return False
    cands: List[str] = []
    if mode == "board":
        secs, _, _ = _extract_draft_sections(text)
        for ln in "\n".join(secs).splitlines():
            m_kl = re.match(r"^\s*(?:[-*+・]\s*)?(?:付与)?(?:ラベル|labels?)\s*[:：]\s*(.+)$", ln, re.I)
            cands.append(m_kl.group(1) if m_kl else ln)
    elif mode == "list":
        cands.append(_strip_list_head_and_targets(text, raw_target, norm_targets))
    else:
        st = _strip_list_head_and_targets(text, raw_target, norm_targets)
        qs = [qm.group(1) or qm.group(2) or qm.group(3) or qm.group(4) or "" for qm in re.finditer(r"「([^」]+)」|『([^』]+)』|\"([^\"]+)\"|`([^`]+)`", st)]
        if qs:
            cands.extend(qs)
        else:
            m_cl = re.search(r"^([^\n「」『』\"'`()（）]+?)\s*(?:の)?(?:labels?|ラベル)", st, re.I)
            if m_cl:
                pre = re.sub(r"^(?:.*?(?:^|\s)[にへをで]\s+|.*[:：]\s*|\s*(?:add|apply|put|set|with)\s+)", "", m_cl.group(1), flags=re.I).strip()
                if pre:
                    cands.append(pre)
    appr: Set[str] = set()
    for c in cands:
        qs_c = [qm.group(1) or qm.group(2) or qm.group(3) or qm.group(4) or "" for qm in re.finditer(r"「([^」]+)」|『([^』]+)』|\"([^\"]+)\"|`([^`]+)`", c)]
        parts = [x for q in qs_c for x in re.split(r"[,、]", q)] if qs_c else re.split(r"[,、]", c)
        appr.update(_norm_draft_ws(x).lower() for x in parts if _norm_draft_ws(x))
    return bool(appr) and req == appr


def _match_list_item_draft(
    item_text: str, raw_target: str, norm_targets: List[str], title_vals: List[str], body_vals: List[str], post_kind: str = ""
) -> bool:
    s = _strip_list_head_and_targets(item_text, raw_target, norm_targets)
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
    allow_close_pol = is_close_pol or bool(pol.get("allowClose"))
    raw_parts = [p for p in (post_parts or []) if isinstance(p, str) and p.strip()]
    title_vals: List[str] = []
    body_vals: List[str] = []
    state_vals: List[str] = []
    cid_vals: List[str] = []
    for p in raw_parts:
        if p.startswith("S:"):
            (state_vals.append(p[2:].strip().lower()) if p[2:].strip() else None)
        elif p.startswith("C:"):
            (cid_vals.append(p[2:].strip()) if p[2:].strip() else None)
        elif p.startswith("T:"):
            (title_vals.append(p[2:].strip()) if p[2:].strip() else None)
        elif p.startswith("B:"):
            (body_vals.append(p[2:].strip()) if p[2:].strip() else None)
        else:
            body_vals.append(p.strip())
    if cid_vals:
        c_src = approved_list_text or (str(rec.get("humanQuote") or "") if not is_board_rec else f"{pol.get('approvedDetail') or ''} {rec.get('rawTarget') or ''}")
        appr_cids = set(re.findall(r"(?:comments/|discussion_r|#r)(\d+)", c_src, re.I))
        if appr_cids and not (set(cid_vals) <= appr_cids):
            return False
    if post_kind == "close":
        if not allow_close_pol:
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
    raw_t_rec = str(rec.get("rawTarget") or "")
    norm_t_rec = [str(x) for x in (rec.get("normalizedTargets") or []) if isinstance(x, str)]
    if post_kind == "label":
        if post_parts is None or title_vals or not body_vals:
            return False
        if approved_list_text:
            return req_kind == "label" and _labels_exact_match(body_vals, approved_list_text, raw_t_rec, norm_t_rec, "list")
        if not is_board_rec:
            hq = str(rec.get("humanQuote") or "").strip()
            return bool(_LABEL_VERB_RE.search(hq)) and _labels_exact_match(body_vals, hq, raw_t_rec, norm_t_rec, "chat")
        return bool(pol.get("allowLabel")) and _labels_exact_match(body_vals, str(pol.get("approvedDetail") or ""), raw_t_rec, norm_t_rec, "board")
    if approved_list_text:
        if post_kind == "opaque" or post_parts is None:
            return False
        if post_kind == "reviewer":
            return _handles_in_text(body_vals, approved_list_text)
        return _match_list_item_draft(approved_list_text, raw_t_rec, norm_t_rec, title_vals, body_vals, post_kind)
    if post_kind in ("close", "approve") and not title_vals and not body_vals and post_parts is not None:
        return True
    if not is_board_rec:
        if post_kind == "reviewer":
            hq = str(rec.get("humanQuote") or "").strip()
            return bool(_REVIEWER_VERB_RE.search(hq)) and _handles_in_text(body_vals, hq)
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
    if len(title_vals) == 1 and len(body_vals) == 1:
        tn, bn = _norm_draft_ws(title_vals[0]), _norm_draft_ws(body_vals[0])
        return (tn, bn) in _extract_title_body_pairs(approved_detail) or (tn == approved_title and bn in draft_blocks)
    for b_part in body_vals:
        if _norm_draft_ws(b_part) not in draft_blocks:
            return False
    for t_part in title_vals:
        if _norm_draft_ws(t_part) not in draft_blocks:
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
        req_k = "close" if eff_close else ("approve" if is_ap else ("request_changes" if is_rc else ("reviewer" if _REVIEWER_VERB_RE.search(probe) else ("label" if _LABEL_VERB_RE.search(probe) else ""))))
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
        sys.exit(f"直前の操作一覧に未発行の承認項目がありません（{action} {_one_line(target_desc)}）。番号付き一覧を出して「全部OK」または「<番号> OK」と答えてもらうと通ります。")
    r_hash = str(chat_info.get("replayHash") or "")
    if r_hash and r_hash in used_hashes:
        sys.exit(f"この発言からは同じ対象の承認レコードを発行済みです（{action} {_one_line(target_desc)}）。会話で改めて「{_one_line(target_desc)} を進めて」と答えてもらうと通ります。")
    t_hash = str(chat_info.get("turnReplayHash") or "")
    if t_hash and t_hash in used_hashes and not chat_info.get("turnTargetsExplicit"):
        sys.exit("1 回の発言から複数操作を承認するには、番号付き一覧を出して「全部OK」「1, 2 OK」と答えてもらうか、発言内に各対象名を明記してもらうと通ります。")
    return chat_info


def verify_chat_transcript(
    transcript_path: str, adir: str, action: str, requested_norm: Set[str], source_note: str = "", max_age_seconds: int = 1800, raw_target: str = ""
) -> Dict[str, object]:
    tp = os.path.expanduser((transcript_path or "").strip())
    if not tp:
        return {"trustedOrigin": False, "replayKey": "", "replayHash": "", "logPath": ""}
    if is_subsession_transcript(tp):
        sys.exit("作業セッションからは --chat-approved を発行できません。窓口へ send_message で依頼し、ボードで承認選択肢を選んで --from-board <項目> を使うと通ります。")
    if not os.path.isfile(tp):
        sys.exit(f"--chat-approved 検証用のトランスクリプトが見つかりません（{_one_line(tp)}）。メイン会話の CLAUDE_TRANSCRIPT_PATH を設定するか --from-board <項目> を使うと通ります。")

    human_uuid = human_ts_str = human_text = prior_assistant_text = ""
    cur_assistant_texts: List[str] = []
    try:
        for obj, tp_val, origin in _iter_transcript_objs(tp):
            if tp_val == "assistant":
                msg_a = obj.get("message")
                a_txt = _msg_text(msg_a.get("content") if isinstance(msg_a, dict) else None)
                if a_txt:
                    cur_assistant_texts.append(a_txt)
                continue
            if tp_val == "attachment":
                att = obj.get("attachment")
                att_orig = att.get("origin") if (isinstance(att, dict) and isinstance(att.get("origin"), dict)) else origin
                if isinstance(att, dict) and att.get("type") == "queued_command" and att_orig.get("kind") == "human":
                    prior_assistant_text, cur_assistant_texts = "\n".join(cur_assistant_texts), []
                    human_uuid, human_ts_str = str(obj.get("uuid") or "").strip(), str(obj.get("timestamp") or "").strip()
                    human_text = str(att.get("prompt") or att.get("content") or "").strip()
                continue
            if tp_val != "user" or "toolUseResult" in obj:
                continue
            msg = obj.get("message")
            content = msg.get("content") if isinstance(msg, dict) else None
            if isinstance(content, list) and content and isinstance(content[0], dict) and content[0].get("type") == "tool_result":
                continue
            txt = _msg_text(content)
            if origin.get("kind") == "human" and not txt.startswith("<cross-session-message"):
                prior_assistant_text, cur_assistant_texts = "\n".join(cur_assistant_texts), []
                human_uuid, human_ts_str, human_text = str(obj.get("uuid") or "").strip(), str(obj.get("timestamp") or "").strip(), txt
    except OSError as e:
        sys.exit(f"トランスクリプトを読めません（{_one_line(e)}）。読み取り可能な CLAUDE_TRANSCRIPT_PATH を指定するか --from-board <項目> を使うと通ります。")

    if not human_uuid:
        sys.exit("直近の人間発言が確認できません。会話で「全部OK」または「<対象> を進めて」と答えてもらうか、作業セッションでは --from-board <項目> を使うと通ります。")
    if human_text and REJECT_OR_HOLD_RE.search(human_text):
        sys.exit(f"直近の発言が拒否・保留表現です（{_one_line(human_text[:60])}）。実行する場合は「全部OK」「<番号> OK」または「<対象> を進めて」と答えてもらうと通ります。")
    if human_ts_str:
        dt = parse_iso_dt(human_ts_str)
        if dt is not None and (time.time() - dt.timestamp()) > max_age_seconds:
            sys.exit(f"直近の発言から {max_age_seconds} 秒以上経過しています。会話で改めて「全部OK」または「<対象> を進めて」と答えてもらうと通ります。")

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
    has_lbl_s, has_rev_s, has_nonlbl_s = bool(_LABEL_VERB_RE.search(human_text)), bool(_REVIEWER_VERB_RE.search(human_text)), bool(_NONLABEL_POST_RE.search(human_text))
    has_apr_s, has_rc_s = bool(re.search(r"(?<![A-Za-z])approve(?![A-Za-z])|承認", human_text, re.I)), bool(_REQ_CHANGES_RE.search(human_text))
    is_single_close = bool(_CHAT_CLOSE_RE.search(human_text)) and not has_other_post
    allow_single_approve = not is_single_close and (not has_other_post or has_apr_s)
    req_single = "label" if (has_lbl_s and not (has_nonlbl_s or has_rev_s or is_single_close or has_apr_s or has_rc_s)) else ("reviewer" if (has_rev_s and not (has_nonlbl_s or has_lbl_s or is_single_close or has_apr_s or has_rc_s)) else "")
    post_pol = {"isClose": is_single_close, "closeFlavor": _close_flavor_of(human_text) if is_single_close else "", "allowApprove": allow_single_approve, "requireKind": req_single, "approvedDetail": "", "approvedTitle": ""}
    single_info: Dict[str, object] = {
        "trustedOrigin": True, "replayKey": f"chat:{human_uuid}:{action}#{digest}", "replayHash": digest,
        "turnReplayHash": turn_digest if action != "config_edit" else "", "turnTargetsExplicit": explicit_targets,
        "extraReplayKeys": extra_keys, "logPath": log_path, "postPolicy": post_pol,
        "humanUuid": human_uuid, "humanQuote": human_text[:200], "transcriptPath": real_tp,
    }
    _resolve_chat_replay_or_exit(single_info, used_hashes, action, norm_key)
    return single_info


def has_valid_config_edit_lease(resolved_paths: List[str]) -> bool:
    if not resolved_paths:
        return False
    adir = approval_dir()
    if not os.path.isdir(adir):
        return False
    now_ts, norm_reqs, covered = time.time(), [os.path.normcase(os.path.realpath(p)) for p in resolved_paths], set()
    try:
        with _approval_lock(adir, deadline=time.monotonic() + 3.0):
            _purge_locked(adir, now_ts)
            for _fn, p, rec in _iter_records(adir):
                exp_ts = _parse_valid_ts(rec.get("expiresAt"))
                if rec.get("action") != "config_edit" or (rec.get("state") or STATE_AVAILABLE) != STATE_AVAILABLE or exp_ts is None or exp_ts <= now_ts or not rec.get("trustedOrigin"):
                    continue
                if not _is_board_reply_still_active(rec):
                    try: os.unlink(p)
                    except OSError: pass
                    continue
                nt = rec.get("normalizedTargets")
                roots = [os.path.normcase(str(x)).rstrip(os.sep) for x in (nt if isinstance(nt, list) else []) if str(x)]
                covered.update(req for req in norm_reqs for rt in roots if rt and (req == rt or req.startswith(rt + os.sep)))
    except TimeoutError:
        return False
    return len(covered) == len(set(norm_reqs))


def _binding_target_matches(action: str, b_target: str, raw_target: str, requested_norm: Set[str]) -> bool:
    if action == "merge":
        b_pr, r_pr = parse_pr_merge_target(b_target), parse_pr_merge_target(raw_target)
        return bool(b_pr and r_pr and (b_pr[0].lower(), b_pr[1].lower(), b_pr[2]) == (r_pr[0].lower(), r_pr[1].lower(), r_pr[2]))
    if action == "force_push":
        b_fp, r_fp = parse_git_force_push_target(b_target), parse_git_force_push_target(raw_target)
        return bool(b_fp and r_fp and b_fp[0] == r_fp[0] and b_fp[1] == r_fp[1] and canonical_force_push_ref(b_fp[2]) == canonical_force_push_ref(r_fp[2]))
    b_norm = normalize_targets(b_target)
    sm_req = SLUG_NUM_RE.fullmatch(raw_target.strip())
    if sm_req:
        return f"{sm_req.group(1)}/{sm_req.group(2)}#{sm_req.group(3)}".lower() in b_norm
    return bool(b_norm and requested_norm and (requested_norm <= b_norm))


def _item_has_unhandled_reply(item: Dict[str, object]) -> bool:
    ra, ha = str(item.get("repliedAt") or "").strip(), str(item.get("handledAt") or "").strip()
    if not ra:
        return False
    if not ha:
        return True
    r_dt, h_dt = parse_iso_dt(ra), parse_iso_dt(ha)
    return (r_dt > h_dt) if (r_dt is not None and h_dt is not None) else (ra > ha)


def _read_board_json(path: str) -> Dict[str, object]:
    try:
        with open(path, encoding="utf-8") as f:
            raw = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit(f"ボード項目ファイルを読めません（{_one_line(e)}）。有効な項目 JSON パスまたは項目 ID を --from-board に指定すると通ります。")
    if not isinstance(raw, dict):
        sys.exit("ボード項目ファイルの形式が不正です。read_db で書き出した項目 JSON または項目 ID を --from-board に指定すると通ります。")
    return raw


def _doc_id_of_raw(raw: Dict[str, object], path: str = "", fallback_id: str = "") -> str:
    item = raw.get("data") if isinstance(raw.get("data"), dict) else raw
    exp = str((item.get("id") or item.get("doc_id") or "") if isinstance(item, dict) else "").strip()
    return exp or fallback_id or str(raw.get("doc_id") or "").strip() or (os.path.splitext(os.path.basename(path))[0] if path else "")


def _iter_board_dir_files(folder: str) -> List[str]:
    seen: Set[str] = set()
    out: List[str] = []
    for sub_d in (os.path.join(folder, "items"), folder):
        if not os.path.isdir(sub_d):
            continue
        for fn in sorted(os.listdir(sub_d)):
            if not fn.endswith(".json") or fn.startswith("_"):
                continue
            p = os.path.realpath(os.path.join(sub_d, fn))
            if os.path.isfile(p) and p not in seen:
                seen.add(p)
                out.append(p)
    return out


def _resolve_board_item_source(
    from_board_arg: str, board_item_arg: str, action: str, raw_target: str, requested_norm: Set[str]
) -> Tuple[Dict[str, object], str, str, bool]:
    fb = os.path.expanduser((from_board_arg or "").strip())
    bi = os.path.expanduser((board_item_arg or "").strip())
    if not fb and bi:
        fb, bi = bi, ""
    if bi and os.path.isfile(bi):
        raw_b = _read_board_json(bi)
        did_b = _doc_id_of_raw(raw_b, bi)
        if fb and os.path.isdir(fb) and not os.path.realpath(bi).startswith(os.path.realpath(fb) + os.sep):
            sys.exit(f"--board-item（{_one_line(bi)}）が --from-board フォルダ外です。フォルダ内の項目ファイルまたは項目 ID を指定すると通ります。")
        if fb and not os.path.isdir(fb) and os.path.splitext(os.path.basename(fb))[0] != did_b:
            sys.exit(f"--from-board（{_one_line(fb)}）と --board-item（{did_b}）が一致しません。同じ項目を指定すると通ります。")
        return raw_b, bi, "", False
    cand_file = fb if os.path.isfile(fb) else (fb + ".json" if (fb and not os.path.isdir(fb) and not fb.endswith(".json") and os.path.isfile(fb + ".json")) else "")
    if cand_file:
        raw_f = _read_board_json(cand_file)
        did_f = _doc_id_of_raw(raw_f, cand_file)
        if bi and (bi[:-5] if bi.endswith(".json") else bi) != did_f:
            sys.exit(f"項目ファイルの ID（{did_f}）と --board-item（{_one_line(bi)}）が一致しません。同じ項目を指定すると通ります。")
        return raw_f, cand_file, "", False
    if fb and os.path.isdir(fb):
        if bi:
            want_id = bi[:-5] if bi.endswith(".json") else bi
            for p_cand in _iter_board_dir_files(fb):
                try:
                    with open(p_cand, encoding="utf-8") as cf:
                        r_c = json.load(cf)
                except Exception:
                    continue
                if isinstance(r_c, dict) and (_doc_id_of_raw(r_c, p_cand) == want_id or os.path.splitext(os.path.basename(p_cand))[0] == want_id):
                    return r_c, p_cand, "", False
            sys.exit(f"書き出しフォルダ内に項目 { _one_line(want_id) } が見つかりません。read_db で最新項目を書き出すか正しい項目 ID を指定すると通ります。")
        matches: List[Tuple[Dict[str, object], str]] = []
        for p_cand in _iter_board_dir_files(fb):
            try:
                with open(p_cand, encoding="utf-8") as cf:
                    r_c = json.load(cf)
            except Exception:
                continue
            if not isinstance(r_c, dict):
                continue
            it_c = r_c.get("data") if isinstance(r_c.get("data"), dict) else r_c
            if not isinstance(it_c, dict) or not _item_has_unhandled_reply(it_c):
                continue
            rep_c = str(it_c.get("reply") or "").strip()
            if not rep_c or REJECT_OR_HOLD_RE.search(rep_c):
                continue
            did_c = _doc_id_of_raw(r_c, p_cand)
            if _check_item_target_scope(did_c, it_c, action, raw_target, scope_known=True, strict_grant=True) is not None:
                continue
            cb_c = strip_tombstones_dict(it_c.get("choiceBindings"))
            if cb_c:
                if not any(a == action and _binding_target_matches(action, t, raw_target, requested_norm) for a, t in (expand_choice_binding_ops(cb_c.get(rep_c)) or [])):
                    continue
            else:
                sc_c, _ = extract_item_scopes(it_c, did_c)
                rq_c, _, _ = requested_scopes(raw_target, requested_norm, action=action)
                lt_c = raw_target.strip().split(":", 1)[1].strip() if (action == "external_post" and raw_target.strip().lower().startswith("linear-team:")) else ""
                if not ((lt_c and _is_linear_team_grounded(it_c, lt_c)) or (sc_c and (sc_c & rq_c))):
                    continue
            matches.append((r_c, p_cand))
        if len(matches) == 1:
            return matches[0][0], matches[0][1], "", False
        if len(matches) > 1:
            sys.exit(f"書き出しフォルダ内に {action} {_one_line(raw_target)} に一致する未処理項目が複数あります。--board-item <項目ID> または項目ファイルパスを指定すると通ります。")
        sys.exit(f"書き出しフォルダ内に {action} {_one_line(raw_target)} の未処理承認項目がありません。ボードで承認選択肢を選んで read_db し直すか対象を確認すると通ります。")

    cand_id = os.path.basename(bi or fb)
    if cand_id.endswith(".json"):
        cand_id = cand_id[:-5]
    env_bdir = os.path.expanduser((os.environ.get("YOUR_TURN_BOARD_DIR") or "").strip())
    if cand_id and not os.path.sep in (bi or fb) and env_bdir and os.path.isdir(env_bdir):
        for p_cand in _iter_board_dir_files(env_bdir):
            if os.path.splitext(os.path.basename(p_cand))[0] == cand_id:
                return _read_board_json(p_cand), p_cand, "", False
    bid_fb = resolve_board_id()
    snap_fb = board_items_cache_path(bid_fb) if bid_fb else ""
    if cand_id and snap_fb and os.path.isfile(snap_fb):
        try:
            with open(snap_fb, encoding="utf-8") as sf_fb:
                snap_map = json.load(sf_fb)
            if isinstance(snap_map, dict) and isinstance(snap_map.get(cand_id), dict):
                return snap_map[cand_id], "", cand_id, True
        except Exception:
            pass
    sys.exit(f"ボード項目が見つかりません（{_one_line(bi or fb)}）。ボードで承認選択肢を選んだ項目ファイル・書き出しフォルダ・項目 ID を --from-board に指定すると通ります。")


def _resolve_board_replay_or_exit(board_info: Dict[str, object], used_hashes: Set[str]) -> Dict[str, object]:
    slots = board_info.get("slotCandidates")
    if isinstance(slots, list):
        for sc in slots:
            if isinstance(sc, dict) and not (set(sc.get("replayHashes") or []) & used_hashes):
                return sc
        sys.exit(f"このボード返事からは束縛された回数分の承認レコードを発行済みです（{board_info['source']}）。再実行する場合はボードで改めて承認選択肢を選び直してもらうと通ります。")
    if set(board_info.get("replayHashes") or [board_info["replayHash"]]) & used_hashes:
        sys.exit(f"このボード返事からはすでに承認レコードを発行済みです（{board_info['source']}）。再実行する場合はボードで改めて承認選択肢を選び直してもらうと通ります。")
    return {}


def verify_board_item(
    item_path: str, adir: str, action: str, raw_target: str, requested_norm: Set[str], board_item: str = ""
) -> Dict[str, object]:
    raw, resolved_path, snap_doc_id, loaded_from_snapshot = _resolve_board_item_source(item_path, board_item, action, raw_target, requested_norm)
    item = raw.get("data") if isinstance(raw, dict) and isinstance(raw.get("data"), dict) else raw
    if not isinstance(item, dict):
        sys.exit("ボード項目ファイルの形式が不正です。read_db で書き出した項目 JSON または項目 ID を --from-board に指定すると通ります。")

    replied_at = str(item.get("repliedAt") or "").strip()
    reply = str(item.get("reply") or "").strip()
    if not _item_has_unhandled_reply(item):
        sys.exit("未処理のボード返事（repliedAt > handledAt）がありません。ボードで承認選択肢を選んで保存してもらうと通ります。")

    if not reply or REJECT_OR_HOLD_RE.search(reply):
        sys.exit(f"承認として扱えない返事です（{_one_line(reply) or '未選択'}）。ボードで承認用の選択肢を選び直して保存してもらうと通ります。")

    choices = item.get("choices")
    if isinstance(choices, list) and choices:
        valid_choices = [str(c).strip() for c in choices if str(c).strip()]
        if valid_choices and reply not in valid_choices:
            sys.exit(f"返事「{_one_line(reply)}」が choices に含まれていません。ボードで choices 内の承認選択肢を選び直してもらうと通ります。")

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
    bound_ops: List[Tuple[str, str]] = []
    matched_slot_indices: List[int] = []
    if has_choice_bindings:
        raw_binding = live_cb.get(reply)
        expanded = expand_choice_binding_ops(raw_binding)
        if not expanded:
            sys.exit(f"選択された返事「{_one_line(reply)}」は choiceBindings 未登録の非承認選択肢です。ボードで承認対象の選択肢を選び直してもらうと通ります。")
        if reply_note and not evidence_only_note:
            sys.exit(f"補足メモ付きの返事は自動発行できません（{_one_line(reply_note[:60])}）。メモの内容を項目に反映しボードで補足なしに承認選択肢を選び直してもらうと通ります。")
        bound_ops = expanded
        matched_slot_indices = [idx for idx, (b_act, b_tgt) in enumerate(bound_ops) if b_act == action and _binding_target_matches(action, b_tgt, raw_target, requested_norm)]
        if not matched_slot_indices:
            if any(b_act == action for b_act, _ in bound_ops):
                bound_tgts = ", ".join(dict.fromkeys(b_tgt for b_act, b_tgt in bound_ops if b_act == action))
                sys.exit(f"choiceBindings の対象（{bound_tgts}）と --target（{_one_line(raw_target)}）が一致しません。束縛された対象を指定するか対象用の項目で承認を得ると通ります。")
            bound_acts = ", ".join(dict.fromkeys(b_act for b_act, _ in bound_ops))
            sys.exit(f"choiceBindings の action（{bound_acts}）と --action（{action}）が一致しません。{action} を束縛した項目または会話で承認を得ると通ります。")

    doc_id = _doc_id_of_raw(raw, resolved_path, snap_doc_id)
    explicit_id = str(item.get("id") or item.get("doc_id") or "").strip()
    scope_err = _check_item_target_scope(doc_id, item, action, raw_target, scope_known=True, strict_grant=True)
    if scope_err:
        sys.exit(scope_err)
    item_scopes, item_numbered = extract_item_scopes(item, doc_id)
    req_scopes, req_numbered, _is_local_dir = requested_scopes(raw_target, requested_norm, action=action)
    is_local_origin_doc = doc_id.startswith(("chat-", "note-"))
    linear_team_req = raw_target.strip().split(":", 1)[1].strip() if (action == "external_post" and raw_target.strip().lower().startswith("linear-team:")) else ""
    linear_team_grounded = bool(linear_team_req and _is_linear_team_grounded(item, linear_team_req))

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
        detail_mutated = (
            action == "external_post"
            and "detail" in matched_reply_entry
            and str(item.get("detail") or "").strip() != str(matched_reply_entry.get("detail") or "").strip()
        )
        ver_mutated = False
        if reply_ask_ver:
            from yt.retro_collect import compute_ask_version

            snap_detail = str(matched_reply_entry.get("detail") or "")
            snap_choices = matched_reply_entry.get("choices") if isinstance(matched_reply_entry.get("choices"), list) else (
                item.get("choices") if isinstance(item.get("choices"), list) else []
            )
            cb_arg = live_cb if has_choice_bindings else None
            rec_ver = compute_ask_version(snap_detail, snap_choices, cb_arg)
            cur_ver = compute_ask_version(str(item.get("detail") or ""), item.get("choices") if isinstance(item.get("choices"), list) else [], cb_arg)
            cur_item_ver = str(item.get("askVersion") or "").strip()
            ver_mutated = bool(rec_ver and rec_ver != reply_ask_ver) or (
                action == "external_post" and ((cur_item_ver and cur_item_ver != reply_ask_ver) or (cur_ver and cur_ver != reply_ask_ver))
            )
        if detail_mutated or ver_mutated:
            sys.exit("返事時点から質問・choiceBindings・投稿本文が変更されています。ボードで最新の内容に承認選択肢を選び直してもらうと通ります。")

    bid_grant = resolve_board_id()
    if bid_grant and not loaded_from_snapshot and resolved_path:
        snap_p_grant = board_items_cache_path(bid_grant)
        if os.path.isfile(snap_p_grant):
            try:
                item_mtime = os.path.getmtime(resolved_path)
                if os.path.getmtime(snap_p_grant) > item_mtime:
                    with open(snap_p_grant, encoding="utf-8") as sf_g:
                        snap_g = json.load(sf_g)
                    if isinstance(snap_g, dict):
                        s_item = snap_g.get(doc_id)
                        if not isinstance(s_item, dict) or not _item_matches_reply_token(
                            s_item, replied_at, cur_reply_id, reply
                        ):
                            sys.exit("最新のボード状態で返事が取り消しまたは更新されています。最新状態で承認選択肢を選び直してから発行すると通ります。")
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
    board_slots: Optional[List[Dict[str, object]]] = None
    log_path = os.path.join(adir, "minted-replies.log")
    if action == "merge":
        board_scoped = bool(has_choice_bindings or ((not is_local_origin_doc) and item_numbered and req_numbered and (item_numbered & req_numbered)))
    elif action == "force_push":
        fp_chk = parse_git_force_push_target(raw_target)
        fp_slug = (fp_chk[1] if fp_chk[0] == "slug" else origin_push_slug_of_dir(fp_chk[3])) if fp_chk else ""
        fp_head_slug = _item_head_repo_slug(item)
        board_scoped = bool(
            has_choice_bindings or ((not is_local_origin_doc) and fp_slug and ((fp_head_slug and fp_slug == fp_head_slug) or (item_scopes and fp_slug in item_scopes)))
        )
    else:
        is_linear_doc = bool(doc_id.lower().startswith("issue-") and LINEAR_ID_RE.fullmatch(doc_id[6:])) or bool(re.match(r"https?://linear\.app/", str(item.get("url") or ""), re.I))
        item_has_numbered_gh = bool(
            item_numbered
            or ISSUE_URL_RE.search(str(item.get("url") or ""))
            or (not is_linear_doc and (UNAMBIGUOUS_BOARD_PR_ID_RE.match(doc_id) or AMBIGUOUS_BOARD_PR_ID_RE.match(doc_id)))
        )
        repo_escalation = bool(
            action == "external_post"
            and item_has_numbered_gh
            and not req_numbered
            and not linear_team_grounded
            and not LINEAR_ID_RE.fullmatch(raw_target.strip())
            and not (has_choice_bindings and len(bound_ops) > 1 and doc_id.lower().startswith("issue-"))
        )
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
    reply_has_label = bool(_LABEL_VERB_RE.search(reply))
    reply_has_rev = bool(_REVIEWER_VERB_RE.search(reply))
    reply_has_other = bool(_OTHER_POST_VERB_RE.search(reply))
    reply_has_nonlbl = bool(_NONLABEL_POST_RE.search(reply))
    reply_has_close = bool(_CHAT_CLOSE_RE.search(reply))
    reply_has_approve = bool(_APPROVE_REVIEW_RE.search(reply))
    reply_has_req_chg = bool(_REQ_CHANGES_RE.search(reply))
    allow_close_pol = reply_has_close or (
        not reply_has_other and not reply_has_approve and not reply_has_req_chg and bool(_CHAT_CLOSE_RE.search(board_ask)) and not bool(_OTHER_POST_VERB_RE.search(board_ask))
    )
    is_close_pol = allow_close_pol and not (reply_has_other or reply_has_approve or reply_has_req_chg)
    allow_approve_pol = reply_has_approve or (
        not reply_has_other and not reply_has_close and not reply_has_req_chg and bool(_APPROVE_REVIEW_RE.search(board_ask))
    )
    allow_req_chg_pol = reply_has_req_chg or (
        not reply_has_other and not reply_has_close and not reply_has_approve and bool(_REQ_CHANGES_RE.search(board_ask))
    )
    allow_label_pol = reply_has_label or (
        not reply_has_nonlbl and not reply_has_rev and not reply_has_close and not reply_has_approve and not reply_has_req_chg and bool(_LABEL_VERB_RE.search(board_ask))
    )
    req_kind_b = "label" if (allow_label_pol and not (reply_has_nonlbl or reply_has_rev or allow_close_pol or allow_approve_pol or allow_req_chg_pol)) else ""
    post_pol: Dict[str, object] = {
        "isClose": is_close_pol,
        "allowClose": allow_close_pol,
        "closeFlavor": _close_flavor_of(reply if reply_has_close else board_ask) if allow_close_pol else "",
        "allowApprove": allow_approve_pol,
        "allowRequestChanges": allow_req_chg_pol,
        "allowLabel": allow_label_pol,
        "requireKind": req_kind_b,
        "approvedDetail": board_detail,
        "approvedTitle": board_title,
    }
    if len(bound_ops) > 1:
        _, _, lbl_secs = _extract_draft_sections(board_detail)
        ep_idx = [i for i, (ba, _) in enumerate(bound_ops) if ba == "external_post"]
        cr_idx = [i for i in ep_idx if bound_ops[i][1].lower().startswith("linear-team:") or SLUG_ONLY_RE.fullmatch(bound_ops[i][1])]
        board_slots = []
        for j, s_idx in enumerate(matched_slot_indices):
            s_id = hashlib.sha256(f"{canonical_identity}\0{replied_at}\0{s_idx}".encode("utf-8")).hexdigest()[:24]
            s_doc = hashlib.sha256(f"{doc_id}\0{replied_at}\0{s_idx}".encode("utf-8")).hexdigest()[:24]
            s_pol = dict(post_pol, approvedTitle="") if action == "external_post" else post_pol
            if action == "external_post" and len(lbl_secs) >= 2:
                if len(ep_idx) == len(lbl_secs) and s_idx in ep_idx:
                    k_s = ep_idx.index(s_idx)
                    s_pol = dict(s_pol, approvedDetail=f"--- {k_s} ---\n{lbl_secs[k_s]}\n---")
                elif len(matched_slot_indices) == len(lbl_secs):
                    s_pol = dict(s_pol, approvedDetail=f"--- {j} ---\n{lbl_secs[j]}\n---")
                elif len(cr_idx) == len(lbl_secs):
                    k_c = cr_idx.index(s_idx) if s_idx in cr_idx else -1
                    s_pol = dict(s_pol, approvedDetail=(f"--- {k_c} ---\n{lbl_secs[k_c]}\n---" if k_c >= 0 else ""))
            board_slots.append(
                {
                    "replayKey": f"{doc_id}@{replied_at}:{s_idx}#{s_id}",
                    "replayHash": s_id,
                    "replayHashes": sorted({s_id, s_doc, id_digest, doc_digest}),
                    "extraReplayKeys": [f"{doc_id}@{replied_at}:{s_idx}#{s_doc}"] if s_doc != s_id else [],
                    "postPolicy": s_pol,
                }
            )
    res_info: Dict[str, object] = {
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
        "replyId": cur_reply_id,
        "boardReply": reply,
        "boardItemPath": "" if (loaded_from_snapshot or not resolved_path) else os.path.realpath(resolved_path),
        "postPolicy": post_pol,
    }
    if board_slots is not None:
        res_info["slotCandidates"] = board_slots
    return res_info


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
    pr_slug: str, pr_num: str, merge_flag: str, pr_meta_fetcher: PrMetaFetcher, deadline: Optional[float] = None
) -> Optional[str]:
    meta_key = {"--merge": "allowMerge", "--squash": "allowSquash", "--rebase": "allowRebase"}.get(merge_flag)
    if not meta_key or pr_meta_fetcher is None or "/" not in pr_slug:
        return None
    owner, repo = pr_slug.split("/", 1)
    raw_meta = _call_pr_fetcher(pr_meta_fetcher, owner, repo, pr_num, deadline)
    meta = {str(k): str(v) for k, v in raw_meta.items() if v is not None} if isinstance(raw_meta, dict) else {}
    flag_state = str(meta.get(meta_key) or "").strip().lower()
    if flag_state == "true":
        return None
    if flag_state == "false":
        hint = " / ".join(_allowed_merge_flags_from_meta(meta)) or "リポジトリで許可されたマージ方式"
        return f"リポジトリ {pr_slug} では `{merge_flag}` が許可されていません。許可方式（{hint}）に変えて再実行すると通ります（承認レコードは保持中）。"
    return f"リポジトリ {pr_slug} の許可マージ方式（`{merge_flag}`）を確認できませんでした。通信回復後に同じコマンドを再実行すると通ります（承認レコードは保持中）。"


def cmd_grant(
    args: argparse.Namespace, remote_sha_fetcher: RemoteShaFetcher = None,
    pr_meta_fetcher: PrMetaFetcher = None, pr_diff_equiv_checker: PrDiffEquivChecker = None,
) -> int:
    if args.action not in VALID_ACTIONS:
        sys.exit(f"不正な --action です（{_one_line(args.action)}）。{', '.join(VALID_ACTIONS)} のいずれかを指定すると通ります。")
    if not args.target.strip():
        sys.exit("--target が空です。操作対象（owner/repo#番号・URL・linear-team:<KEY> 等）を指定すると通ります。")
    if args.ttl <= 0 or args.ttl > 86400:
        sys.exit("--ttl が範囲外です。1〜86400 秒の整数を指定すると通ります。")

    adir = approval_dir()
    os.makedirs(adir, mode=0o700, exist_ok=True)

    if args.action == "merge":
        requested_norm = validate_merge_target(args.target)
    elif args.action == "force_push":
        requested_norm = validate_force_push_target(args.target)
    else:
        requested_norm = normalize_targets(args.target)
    if not requested_norm:
        sys.exit(f"--target を正規化できません（{_one_line(args.target)}）。有効な対象名または URL を指定すると通ります。")

    board_arg = (args.from_board or "").strip()
    b_item_arg = (getattr(args, "board_item", "") or "").strip()
    if args.chat_approved and (board_arg or b_item_arg):
        sys.exit("--from-board（/--board-item）と --chat-approved は同時に指定できません。承認元に合わせて片方だけ指定すると通ります。")

    board_info: Optional[Dict[str, object]] = None
    chat_info: Optional[Dict[str, object]] = None
    board_sha = ""
    board_base = ""
    board_diff_sha = ""
    if board_arg or b_item_arg:
        board_info = verify_board_item(board_arg, adir, args.action, args.target, requested_norm, board_item=b_item_arg)
        source_str = str(board_info["source"])
        board_sha = str(board_info.get("boardSha") or "")
        board_base = str(board_info.get("boardBase") or "")
        board_diff_sha = str(board_info.get("boardDiffSha256") or "")
    elif args.chat_approved:
        if not args.source.strip():
            sys.exit("--chat-approved には --source が必須です。会話で「全部OK」等と承認された根拠を --source に添えると通ります。")
        tp_env = (os.environ.get("CLAUDE_TRANSCRIPT_PATH") or "").strip()
        chat_info = verify_chat_transcript(tp_env, adir, args.action, requested_norm, source_note=args.source.strip(), raw_target=args.target)
        source_str = f"chat:{args.source.strip()}"
    else:
        sys.exit("承認元が未指定です。会話で承認を得て --chat-approved --source <根拠> を付けるか、ボード承認の --from-board <項目> を指定すると通ります。")

    arg_base_ref = (getattr(args, "base_ref", "") or "").strip()
    if arg_base_ref and args.action != "merge":
        sys.exit("--base-ref は --action merge 以外では指定できません。--base-ref を外して実行すると通ります。")

    pr_ref = head_sha = base_repo = diff_sha256 = recommended_cmd = ""
    base_ref = arg_base_ref
    allowed_merge_flags: List[str] = []
    if args.action == "merge":
        o_pr, r_pr, n_pr = parse_pr_merge_target(args.target)  # type: ignore[misc]
        pr_slug = f"{o_pr}/{r_pr}".lower()
        pr_ref = f"{pr_slug}#{n_pr}"
        if board_base and arg_base_ref and board_base != arg_base_ref:
            sys.exit(f"ボード項目の base ブランチ ({board_base}) と --base-ref ({arg_base_ref}) が一致しません。{board_base} を指定するかボードで承認し直すと通ります。")
        grant_deadline, meta = time.monotonic() + 10.0, {}
        if pr_meta_fetcher is not None:
            raw_meta = _call_pr_fetcher(pr_meta_fetcher, o_pr, r_pr, n_pr, grant_deadline)
            if isinstance(raw_meta, dict):
                meta = {str(k): str(v) for k, v in raw_meta.items() if v is not None}
            meta_head, meta_base_ref, meta_base_repo = str(meta.get("headSha") or "").strip().lower(), str(meta.get("baseRef") or "").strip(), str(meta.get("baseRepo") or "").strip().lower()
            if not FULL_HEX_OID_RE.fullmatch(meta_head) or not meta_base_ref or not meta_base_repo:
                sys.exit(f"PR {pr_ref} の必須メタデータ（headSha / baseRef / baseRepo）を取得できません。通信・権限を確認して再実行すると通ります。")
            if meta_base_repo != pr_slug:
                sys.exit(f"PR の base リポジトリ ({meta_base_repo}) が対象 ({pr_slug}) と一致しません。{meta_base_repo}#{n_pr} を指定すると通ります。")
            if board_base and meta_base_ref and board_base != meta_base_ref:
                sys.exit(f"ボード承認時点の base ({board_base}) と現在の PR base ({meta_base_ref}) が異なります。ボードで最新状態に承認選択肢を選び直すと通ります。")
            if arg_base_ref and meta_base_ref and meta_base_ref != arg_base_ref:
                sys.exit(f"--base-ref ({arg_base_ref}) と現在の PR base ({meta_base_ref}) が一致しません。--base-ref {meta_base_ref} で承認し直すと通ります。")
            head_sha = resolve_pr_merge_head_sha(
                o_pr, r_pr, n_pr, board_sha, args.head_sha, remote_sha_fetcher=lambda _o, _r, _n, s=meta_head: s,
                pr_diff_equiv_checker=pr_diff_equiv_checker, base_ref=(board_base if board_info is not None else arg_base_ref),
                expected_diff_sha256=board_diff_sha, deadline=grant_deadline, base_sha=str(meta.get("baseSha") or ""),
            )
        else:
            head_sha = resolve_pr_merge_head_sha(
                o_pr, r_pr, n_pr, board_sha, args.head_sha, remote_sha_fetcher=remote_sha_fetcher,
                pr_diff_equiv_checker=pr_diff_equiv_checker, base_ref=(arg_base_ref or board_base), expected_diff_sha256=board_diff_sha, deadline=grant_deadline,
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
        sys.exit("--head-sha は --action merge 以外では指定できません。--head-sha を外して実行すると通ります。")

    eff_ttl = max(args.ttl, 900) if (args.action == "config_edit" and args.ttl == DEFAULT_TTL_SECONDS) else args.ttl

    def _write_token_and_replay() -> Tuple[str, Dict[str, object]]:
        now_ts = time.time()
        _purge_locked(adir, now_ts)
        eff_board = dict(board_info, **_resolve_board_replay_or_exit(board_info, _used_replay_hashes(str(board_info["logPath"])))) if board_info is not None else None
        eff_chat = dict(chat_info, **_resolve_chat_replay_or_exit(chat_info, _used_replay_hashes(str(chat_info["logPath"])), args.action, args.target.strip())) if (chat_info is not None and chat_info.get("logPath")) else chat_info
        token_id = hashlib.sha256(f"{args.action}\0{args.target}\0{head_sha}\0{now_ts}\0{os.getpid()}".encode("utf-8")).hexdigest()[:20]
        is_b_scoped = bool(eff_board.get("boardScoped")) if eff_board is not None else False
        rec: Dict[str, object] = {
            "id": token_id, "action": args.action, "state": STATE_AVAILABLE, "rawTarget": args.target.strip(),
            "normalizedTargets": sorted(requested_norm), "source": source_str, "sourceKind": "board" if eff_board is not None else "chat",
            "boardScoped": is_b_scoped, "trustedOrigin": (is_b_scoped if eff_board is not None else bool(eff_chat and eff_chat.get("trustedOrigin"))),
            "createdAt": now_ts, "expiresAt": now_ts + eff_ttl,
        }
        if eff_chat is not None and eff_chat.get("humanUuid"):
            rec["humanUuid"], rec["humanQuote"] = eff_chat["humanUuid"], str(eff_chat.get("humanQuote") or "")
            if eff_chat.get("transcriptPath"):
                rec["chatTranscriptPath"] = str(eff_chat["transcriptPath"])
        if pr_ref and head_sha:
            rec["prRef"], rec["headSha"] = pr_ref, head_sha
        for k_opt, v_opt in (("baseRef", base_ref), ("baseRepo", base_repo if base_ref else ""), ("diffSha256", diff_sha256), ("allowedMergeFlags", allowed_merge_flags)):
            if v_opt:
                rec[k_opt] = v_opt
        if args.action == "external_post":
            pol_obj = (eff_board or {}).get("postPolicy") if eff_board is not None else ((eff_chat or {}).get("postPolicy") if eff_chat is not None else None)
            if isinstance(pol_obj, dict):
                rec["postPolicy"] = pol_obj
        if eff_board is not None:
            for bk in ("replyId", "boardReply", "boardItemPath"):
                if str(eff_board.get(bk) or "").strip():
                    rec[bk] = str(eff_board[bk]).strip()
        info_src = eff_board if eff_board is not None else (eff_chat if (eff_chat and eff_chat.get("replayKey")) else None)
        replay_log = str(info_src["logPath"]) if info_src is not None else ""
        replay_entries = ([str(info_src["replayKey"])] + [str(k) for k in (info_src.get("extraReplayKeys") or []) if k]) if info_src is not None else []
        if replay_log and replay_entries:
            with open(replay_log, "a", encoding="utf-8") as lf:
                lf.write("".join(f"{e}\n" for e in replay_entries))
                lf.flush(); os.fsync(lf.fileno())
            os.chmod(replay_log, 0o600)
        _write_json_atomic(os.path.join(adir, f"{token_id}.json"), rec)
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
                        seen = True; continue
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
                    t = _msg_text((att.get("prompt") or att.get("content")) if isinstance(att, dict) and att.get("type") == "queued_command" else (msg.get("content") if isinstance(msg, dict) else None))
                    if t and (REJECT_OR_HOLD_RE.search(t) or (_LIST_NEG_RE.search(t) and not _LIST_APPROVE_RE.search(t))):
                        return False
        except Exception:
            pass
        return True
    src_doc, src_ts = src[6:].rsplit("@", 1)
    tok_rid, tok_reply = str(rec.get("replyId") or "").strip(), str(rec.get("boardReply") or "").strip()
    checked_any, item_path, ref_mtime = False, str(rec.get("boardItemPath") or "").strip(), (_parse_valid_ts(rec.get("createdAt")) or 0.0)
    if item_path and os.path.isfile(item_path):
        try: ref_mtime = min(ref_mtime, os.path.getmtime(item_path)) if ref_mtime > 0 else os.path.getmtime(item_path)
        except OSError: pass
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
    adir: str, action: str, wanted: Set[str], wanted_pr_merges: List[Tuple[str, str]], now_ts: float
) -> List[Tuple[float, str, Dict[str, object], List[Tuple[str, str, str, str, str]]]]:
    candidates: List[Tuple[float, str, Dict[str, object], List[Tuple[str, str, str, str, str]]]] = []
    for _fn, p, rec in _iter_records(adir):
        exp_ts = _parse_valid_ts(rec.get("expiresAt"))
        if (rec.get("state") or STATE_AVAILABLE) != STATE_AVAILABLE or rec.get("action") != action or exp_ts is None or exp_ts <= now_ts:
            continue
        if not _is_board_reply_still_active(rec):
            try: os.unlink(p)
            except OSError: pass
            continue
        if action == "merge" and wanted_pr_merges:
            rec_pr, rec_sha = str(rec.get("prRef") or "").strip().lower(), str(rec.get("headSha") or "").strip().lower()
            if not rec_pr or not rec_sha:
                for nt in rec.get("normalizedTargets") or []:
                    dp = decode_pr_merge_key(str(nt))
                    if dp is not None:
                        rec_pr, rec_sha = dp; break
            if rec_pr and rec_sha and FULL_HEX_OID_RE.fullmatch(rec_sha) and "#" in rec_pr:
                slug_p, num_p = rec_pr.split("#", 1)
                if "/" not in slug_p or not num_p.isdigit():
                    continue
                owner_p, repo_p = slug_p.split("/", 1)
                pr_reqs = [(owner_p, repo_p, num_p, rec_sha, cmd_sha) for req_pr, cmd_sha in wanted_pr_merges if req_pr == rec_pr and FULL_HEX_OID_RE.fullmatch(cmd_sha)]
                if pr_reqs:
                    candidates.append((_parse_valid_ts(rec.get("createdAt")) or 0.0, p, rec, pr_reqs))
                continue
        nt_raw = rec.get("normalizedTargets") if isinstance(rec.get("normalizedTargets"), list) else []
        matched_keys = {_canonical_target_key(str(x)) for x in nt_raw} & wanted
        if matched_keys:
            is_struct = any(k.startswith(("pr-merge-v1:", "gh-pr-merge:", "git-force-push-v1:", "git-force-push:")) for k in matched_keys)
            raw_t = str(rec.get("rawTarget") or "").strip()
            if not is_struct and raw_t and not SCHEME_RE.match(raw_t):
                tm_r = TOOL_PREFIX_RE.match(raw_t)
                if (bool(tm_r and tm_r.group(2).startswith(("/", ".", "~"))) or (not tm_r and _is_plain_local_path(raw_t))) and not (normalize_targets(raw_t) & wanted):
                    continue
            candidates.append((_parse_valid_ts(rec.get("createdAt")) or 0.0, p, rec, []))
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
                chosen_rec.update({"state": STATE_RESERVED, "reservedAt": now_ts, "leaseUntil": now_ts + eff_lease, "invocationId": inv_id, "releasable": bool(releasable)})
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
                tid, nt = str(chosen_rec.get("id") or os.path.splitext(os.path.basename(chosen_path))[0]), chosen_rec.get("normalizedTargets")
                return {"id": tid, "source": source_val, "isBoardOrigin": is_board, "boardScoped": board_scoped, "trustedOrigin": trusted_origin, "normalizedTargets": list(nt) if isinstance(nt, list) else []}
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
    invocation_id: str = "", token_ids: Optional[List[str]] = None, release: bool = False, force_rollback: bool = False, deadline: Optional[float] = None
) -> int:
    adir, inv, tids = approval_dir(), (invocation_id or "").strip(), {str(x).strip() for x in (token_ids or []) if str(x).strip()}
    if not os.path.isdir(adir) or (not inv and not tids):
        return 0
    changed = 0
    try:
        with _approval_lock(adir, deadline=deadline):
            if deadline is not None and time.monotonic() >= deadline:
                return 0
            now_ts = time.time()
            for fn, p, rec in _iter_records(adir):
                if rec.get("state") != STATE_RESERVED:
                    continue
                rid, rinv, rtu = str(rec.get("id") or os.path.splitext(fn)[0]), str(rec.get("invocationId") or ""), str(rec.get("reservedToolUseId") or "")
                if not (((not tids) or (rid in tids)) and ((not inv) or (rinv == inv) or (inv.startswith("tu:") and rtu and inv[3:] == rtu))):
                    continue
                if not release:
                    try: os.unlink(p); changed += 1
                    except OSError: pass
                    continue
                exp_ts, lease_ts = _parse_valid_ts(rec.get("expiresAt")), _parse_valid_ts(rec.get("leaseUntil"))
                if exp_ts is None or exp_ts <= now_ts or lease_ts is None or lease_ts <= now_ts or (not force_rollback and rec.get("releasable") is False) or rec.get("revokedAfterReserve") or not _is_board_reply_still_active(rec):
                    try: os.unlink(p)
                    except OSError: pass
                    continue
                rp = rec.pop("reservedPost", None)
                if force_rollback and isinstance(rp, list) and len(rp) == 2 and rp[0]:
                    rec["retryPost"] = rp
                rec["state"] = STATE_AVAILABLE
                for k_rel in ("reservedAt", "leaseUntil", "invocationId", "releasable", "pretoolReserved", "reservedToolUseId", "reservedTranscriptPath"):
                    rec.pop(k_rel, None)
                try: _write_json_atomic(p, rec); changed += 1
                except OSError: pass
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


def revoke_records(
    doc_ids: Optional[List[str]] = None, token_ids: Optional[List[str]] = None, before_or_at_by_doc: Optional[Dict[str, str]] = None,
    active_reply_state_by_doc: Optional[Dict[str, Tuple[str, str]]] = None, board_item_dir: Optional[str] = None, deadline: Optional[float] = None,
) -> int:
    adir = approval_dir()
    if not os.path.isdir(adir):
        return 0
    dids, tids = {str(x).strip() for x in (doc_ids or []) if str(x).strip()}, {str(x).strip() for x in (token_ids or []) if str(x).strip()}
    cut_map = {str(k).strip(): str(v).strip() for k, v in (before_or_at_by_doc or {}).items() if str(k).strip() and str(v).strip()}
    has_state_map = active_reply_state_by_doc is not None
    reply_state_map = {str(k).strip(): (str(v[0] or "").strip(), str(v[1] or "").strip()) for k, v in (active_reply_state_by_doc or {}).items() if str(k).strip() and isinstance(v, (tuple, list)) and len(v) >= 2}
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
            for fn, p, rec in _iter_records(adir):
                cur_st = rec.get("state") or STATE_AVAILABLE
                if cur_st not in (STATE_AVAILABLE, STATE_RESERVED) or (cur_st == STATE_RESERVED and rec.get("pretoolReserved") is not True):
                    continue
                rid = str(rec.get("id") or os.path.splitext(fn)[0])
                matched = rid in tids
                src = str(rec.get("source") or "")
                if not matched and src.startswith("board:") and "@" in src[6:]:
                    src_doc, src_ts = src[6:].rsplit("@", 1)
                    if src_doc in dids:
                        matched = True
                    elif has_state_map:
                        tok_rid = str(rec.get("replyId") or "").strip()
                        if src_doc in reply_state_map:
                            cur_replied_at, cur_rid = reply_state_map[src_doc]
                            matched = not cur_replied_at or bool(src_ts and cur_replied_at != src_ts) or tok_rid != cur_rid
                        elif norm_board_dir:
                            rec_item_path = str(rec.get("boardItemPath") or "").strip()
                            matched = bool(rec_item_path and os.path.dirname(os.path.realpath(rec_item_path)) == norm_board_dir)
                    if not matched and src_doc in cut_map:
                        cut_ts = cut_map[src_doc]
                        d_src, d_cut = parse_iso_dt(src_ts), parse_iso_dt(cut_ts)
                        matched = (d_src <= d_cut) if (d_src is not None and d_cut is not None) else (src_ts <= cut_ts)
                if matched:
                    if cur_st == STATE_RESERVED:
                        rec["revokedAfterReserve"] = True
                        try: _write_json_atomic(p, rec)
                        except OSError: pass
                    else:
                        try: os.unlink(p); revoked += 1
                        except OSError: pass
    except TimeoutError:
        return 0
    return revoked


def consume_record(
    action: str, targets: List[str], head_sha: str = "", remote_sha_fetcher: RemoteShaFetcher = None,
    pr_meta_fetcher: PrMetaFetcher = None, pr_diff_equiv_checker: PrDiffEquivChecker = None,
    repo_dir: str = "", deadline: Optional[float] = None, emit_stdout: bool = False,
) -> int:
    eff_dl = deadline if deadline is not None else (time.monotonic() + 7.0)
    meta = reserve_record_with_meta(
        action, targets, head_sha=head_sha, releasable=False, remote_sha_fetcher=remote_sha_fetcher,
        pr_meta_fetcher=pr_meta_fetcher, pr_diff_equiv_checker=pr_diff_equiv_checker, repo_dir=repo_dir, deadline=eff_dl,
    )
    if not meta or not meta.get("id") or commit_reserved(token_ids=[str(meta["id"])], deadline=eff_dl) <= 0:
        return 1
    if emit_stdout:
        print(json.dumps({"consumed": meta.get("id"), "source": meta.get("source")}, ensure_ascii=False))
    return 0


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
    gr.add_argument("--board-item", default="")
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
