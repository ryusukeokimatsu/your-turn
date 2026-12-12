"""GitHub 連携パック（gh CLI 呼び出し・PR 監視・ボード照会プロバイダ）。"""
import json
import os
import re
import subprocess
import sys
import time
from typing import Any, Dict, List, Optional, Set, Tuple

from yt.board_guard import iso_gt

FULL_HEX_OID_RE = re.compile(r"^[0-9a-fA-F]{40,64}$")


DEFAULT_GH_META_TIMEOUT = 3.0
GIT_PURE_PREFIX = [
    "git",
    "--no-replace-objects",
    "-c",
    "core.attributesFile=/dev/null",
    "-c",
    "attr.tree=4b825dc642cb6eb9a060e54bf8d69288fbee4904",
    "-c",
    "merge.renormalize=false",
    "-c",
    "merge.directoryRenames=false",
]
VALID_TREE_TYPES = {"blob", "commit", "tree"}
VALID_MODES_BY_TYPE = {
    "blob": {"100644", "100755", "120000"},
    "commit": {"160000"},
    "tree": {"040000"},
}


def _pure_git_env() -> Dict[str, str]:
    env = {
        k: v
        for k, v in os.environ.items()
        if k
        not in (
            "GIT_CONFIG",
            "GIT_CONFIG_PARAMETERS",
            "GIT_CONFIG_GLOBAL",
            "GIT_CONFIG_SYSTEM",
            "GIT_CONFIG_COUNT",
            "GIT_ATTR_NOSYSTEM",
            "GIT_ATTR_SOURCE",
        )
        and not k.startswith(("GIT_CONFIG_KEY_", "GIT_CONFIG_VALUE_"))
    }
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    env["GIT_CONFIG_COUNT"] = "0"
    env["GIT_ATTR_NOSYSTEM"] = "1"
    return env


def gh(args: List[str], timeout: float = 120.0) -> Optional[str]:
    """gh を実行して標準出力を返す。失敗時は None。"""
    try:
        r = subprocess.run(["gh"] + args, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


def _rem_timeout(deadline: Optional[float], default: float = DEFAULT_GH_META_TIMEOUT) -> float:
    if deadline is None:
        return default
    rem = deadline - time.monotonic()
    return max(0.0, min(default, rem))


def fetch_pr_head_sha(owner: str, repo: str, num: str, timeout: float = DEFAULT_GH_META_TIMEOUT) -> str:
    """GitHub 上の現在の PR head SHA（40〜64 桁 16 進）を返す。取得不可なら空文字。"""
    out = gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "--jq", ".head.sha"], timeout=timeout)
    sha = (out or "").strip().lower()
    return sha if FULL_HEX_OID_RE.fullmatch(sha) else ""


def _git_out(repo_dir: str, args: List[str], timeout: float = 3.0) -> Optional[str]:
    if timeout <= 0.05:
        return None
    try:
        r = subprocess.run(GIT_PURE_PREFIX + ["-C", repo_dir] + args, capture_output=True, text=True, env=_pure_git_env(), timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


def fetch_pr_meta(owner: str, repo: str, num: str, timeout: float = DEFAULT_GH_META_TIMEOUT) -> Dict[str, str]:
    """PR の現在 headSha / baseRef / baseSha / baseRepo を単一 API 呼び出しで返す。取得不可項目は空文字。"""
    if timeout <= 0.05:
        return {}
    jq_expr = '{headSha: (.head.sha // ""), baseRef: (.base.ref // ""), baseSha: (.base.sha // ""), baseRepo: (.base.repo.full_name // "")} | tojson'
    raw = gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "--jq", jq_expr], timeout=timeout)
    if not raw:
        return {}
    stripped = raw.strip()
    if FULL_HEX_OID_RE.fullmatch(stripped.lower()):
        return {"headSha": stripped.lower()}
    try:
        data = json.loads(stripped)
    except ValueError:
        return {}
    if not isinstance(data, dict):
        return {}
    head_sha = str(data.get("headSha") or "").strip().lower()
    if not FULL_HEX_OID_RE.fullmatch(head_sha):
        return {}
    out: Dict[str, str] = {"headSha": head_sha}
    for k in ("baseRef", "baseSha", "baseRepo"):
        val = str(data.get(k) or "").strip()
        if val:
            out[k] = val.lower() if k in ("baseSha", "baseRepo") else val
    return out


def _local_pure_base_merge(
    repo_dir: str,
    approved_sha: str,
    current_sha: str,
    current_base_sha: str = "",
    deadline: Optional[float] = None,
) -> Optional[bool]:
    if not repo_dir or not FULL_HEX_OID_RE.fullmatch(current_base_sha):
        return None
    base_commit = current_base_sha.lower()
    pure_env = _pure_git_env()

    def gt() -> float:
        return _rem_timeout(deadline, 3.0)

    # git >= 2.43 でないと -c attr.tree=... が無視され .gitattributes の merge=union 等を抑止できない
    ver_out = (_git_out(repo_dir, ["--version"], timeout=gt()) or "").strip()
    m_ver = re.search(r"git version (\d+)\.(\d+)", ver_out)
    if not m_ver or (int(m_ver.group(1)), int(m_ver.group(2))) < (2, 43):
        return None

    # ローカル設定の merge.<name>.driver / merge.default / merge.directoryRenames や .git/info/attributes がある場合は API 検証へ逃がす
    t_drv = gt()
    if t_drv <= 0.05:
        return None
    try:
        drv_r = subprocess.run(
            ["git", "--no-replace-objects", "-C", repo_dir, "config", "--local", "--get-regexp", r"^merge\.(.*\.driver|default|directoryrenames)$"],
            capture_output=True,
            text=True,
            env=pure_env,
            timeout=t_drv,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if drv_r.returncode != 1:
        return None

    info_attr_raw = (_git_out(repo_dir, ["rev-parse", "--git-path", "info/attributes"], timeout=gt()) or "").strip()
    if not info_attr_raw:
        return None
    info_attr_path = info_attr_raw if os.path.isabs(info_attr_raw) else os.path.join(repo_dir, info_attr_raw)
    if os.path.exists(info_attr_path):
        return None

    cur_type = (_git_out(repo_dir, ["cat-file", "-t", current_sha], timeout=gt()) or "").strip()
    app_type = (_git_out(repo_dir, ["cat-file", "-t", approved_sha], timeout=gt()) or "").strip()
    base_type = (_git_out(repo_dir, ["cat-file", "-t", base_commit], timeout=gt()) or "").strip()
    if cur_type != "commit" or app_type != "commit" or base_type != "commit":
        return None

    cur = current_sha.lower()
    app = approved_sha.lower()
    seen = set()
    for _ in range(8):
        if deadline is not None and time.monotonic() >= deadline:
            return False
        if cur in seen:
            return False
        seen.add(cur)
        parents_raw = (_git_out(repo_dir, ["rev-list", "--parents", "-n", "1", cur], timeout=gt()) or "").strip().split()
        if len(parents_raw) != 3:
            return False
        _, p1, p2 = [x.lower() for x in parents_raw]
        t_anc = gt()
        if t_anc <= 0.05:
            return False
        try:
            anc = subprocess.run(
                GIT_PURE_PREFIX + ["-C", repo_dir, "merge-base", "--is-ancestor", p2, base_commit],
                capture_output=True,
                env=pure_env,
                timeout=t_anc,
            )
        except (OSError, subprocess.TimeoutExpired):
            return False
        if anc.returncode != 0:
            return False
        merged_tree = (_git_out(repo_dir, ["merge-tree", "--write-tree", p1, p2], timeout=gt()) or "").strip().splitlines()
        cur_tree = (_git_out(repo_dir, ["rev-parse", f"{cur}^{{tree}}"], timeout=gt()) or "").strip()
        if deadline is not None and time.monotonic() >= deadline:
            return False
        if not merged_tree or not cur_tree or merged_tree[0].strip().lower() != cur_tree.lower():
            return False
        if p1 == app:
            return True
        cur = p1
    return False


TreeLeaves = Dict[str, Tuple[str, str, str]]


def _fetch_tree_map(owner: str, repo: str, ref_sha: str, gh_step: Any) -> Optional[TreeLeaves]:
    raw_json = gh_step(["api", f"repos/{owner}/{repo}/git/trees/{ref_sha}?recursive=1"])
    if not raw_json:
        return None
    try:
        obj = json.loads(raw_json)
    except ValueError:
        return None
    if not isinstance(obj, dict) or obj.get("truncated") is not False:
        return None
    tree = obj.get("tree")
    if not isinstance(tree, list):
        return None
    leaves: TreeLeaves = {}
    seen_trees: Set[str] = set()
    for entry in tree:
        if not isinstance(entry, dict):
            return None
        path = entry.get("path")
        typ = entry.get("type")
        mode = entry.get("mode")
        oid = entry.get("sha")
        if not isinstance(path, str) or not path or path.startswith("/") or "\x00" in path or ".." in path.split("/"):
            return None
        if not isinstance(typ, str) or typ not in VALID_TREE_TYPES:
            return None
        if not isinstance(mode, str) or mode not in VALID_MODES_BY_TYPE[typ]:
            return None
        if not isinstance(oid, str) or not FULL_HEX_OID_RE.fullmatch(oid):
            return None
        if typ == "tree":
            if path in seen_trees or path in leaves:
                return None
            seen_trees.add(path)
            continue
        if path in leaves or path in seen_trees:
            return None
        leaves[path] = (mode, typ, oid.lower())
    leaf_paths = set(leaves)
    leaf_parents = _parent_dirs(leaf_paths)
    if not leaf_parents.isdisjoint(leaf_paths):
        return None
    if not seen_trees.issubset(leaf_parents):
        return None
    return leaves


def _tree_delta(before: TreeLeaves, after: TreeLeaves) -> Dict[str, Optional[Tuple[str, str, str]]]:
    delta: Dict[str, Optional[Tuple[str, str, str]]] = {}
    for p in set(before) | set(after):
        b_v = before.get(p)
        a_v = after.get(p)
        if b_v != a_v:
            delta[p] = a_v
    return delta


def _parent_dirs(paths: Set[str]) -> Set[str]:
    parents: Set[str] = set()
    for p in paths:
        idx = p.find("/")
        while idx != -1:
            parents.add(p[:idx])
            idx = p.find("/", idx + 1)
    return parents


def _paths_overlap_or_df(paths_a: Set[str], paths_b: Set[str]) -> bool:
    if not paths_a.isdisjoint(paths_b):
        return True
    if not _parent_dirs(paths_a).isdisjoint(paths_b):
        return True
    if not _parent_dirs(paths_b).isdisjoint(paths_a):
        return True
    return False


def verify_pure_base_merge(
    owner: str,
    repo: str,
    pr_num: str,
    approved_sha: str,
    current_sha: str,
    base_ref: str = "",
    repo_dir: str = "",
    current_base_ref: str = "",
    current_base_sha: str = "",
    base_repo: str = "",
    deadline: Optional[float] = None,
) -> bool:
    """PR head が承認後に更新された際、承認済み PR への純粋なベースマージのみか厳格検証する。"""
    app = (approved_sha or "").strip().lower()
    cur = (current_sha or "").strip().lower()
    recorded_base = (base_ref or "").strip()
    if not FULL_HEX_OID_RE.fullmatch(app) or not FULL_HEX_OID_RE.fullmatch(cur) or not recorded_base:
        return False
    if deadline is not None and time.monotonic() >= deadline:
        return False

    cur_base_ref = (current_base_ref or "").strip()
    cur_base_sha = (current_base_sha or "").strip().lower()
    cur_base_repo = (base_repo or "").strip().lower()
    if not cur_base_ref:
        t = _rem_timeout(deadline)
        if t <= 0.05:
            return False
        meta = fetch_pr_meta(owner, repo, pr_num, timeout=t)
        cur_base_ref = str(meta.get("baseRef") or "").strip()
        cur_base_sha = str(meta.get("baseSha") or cur_base_sha).strip().lower()
        cur_base_repo = str(meta.get("baseRepo") or cur_base_repo).strip().lower()
    if not cur_base_ref or cur_base_ref != recorded_base or not FULL_HEX_OID_RE.fullmatch(cur_base_sha):
        return False
    if cur_base_repo != f"{owner}/{repo}".lower():
        return False
    if app == cur:
        return True

    local_res = _local_pure_base_merge(repo_dir, app, cur, current_base_sha=cur_base_sha, deadline=deadline)
    if local_res is not None:
        return local_res

    def gh_step(args: List[str]) -> Optional[str]:
        t = _rem_timeout(deadline)
        if t <= 0.05:
            return None
        res = gh(args, timeout=t)
        if deadline is not None and time.monotonic() >= deadline:
            return None
        return res

    commit_raw = gh_step(["api", f"repos/{owner}/{repo}/commits/{cur}"])
    if not commit_raw:
        return False
    try:
        cobj = json.loads(commit_raw)
    except ValueError:
        return False
    if not isinstance(cobj, dict):
        return False
    parents = [str(p.get("sha") or "").strip().lower() for p in (cobj.get("parents") or []) if isinstance(p, dict)]
    if len(parents) != 2 or parents[0] != app or not FULL_HEX_OID_RE.fullmatch(parents[1]):
        return False
    p2 = parents[1]

    cmp_st = (gh_step(["api", f"repos/{owner}/{repo}/compare/{p2}...{cur_base_sha}", "--jq", ".status"]) or "").strip()
    if cmp_st not in ("ahead", "identical"):
        return False

    mb = (gh_step(["api", f"repos/{owner}/{repo}/compare/{app}...{p2}", "--jq", ".merge_base_commit.sha"]) or "").strip().lower()
    if not FULL_HEX_OID_RE.fullmatch(mb):
        return False

    mb_map = _fetch_tree_map(owner, repo, mb, gh_step)
    app_map = _fetch_tree_map(owner, repo, app, gh_step)
    p2_map = _fetch_tree_map(owner, repo, p2, gh_step)
    cur_map = _fetch_tree_map(owner, repo, cur, gh_step)
    if mb_map is None or app_map is None or p2_map is None or cur_map is None:
        return False

    pr_delta = _tree_delta(mb_map, app_map)
    base_delta = _tree_delta(mb_map, p2_map)
    if _paths_overlap_or_df(set(pr_delta), set(base_delta)):
        return False
    return _tree_delta(app_map, cur_map) == base_delta


class GitHubBoardProvider:
    """board_check 向けの GitHub 照会プロバイダ。"""

    def open_prs(self, flag: str) -> Optional[List[Dict[str, Any]]]:
        out = gh(["search", "prs", flag, "--state=open", "-L", "100", "--json", "url,title"])
        if out is None:
            return None
        try:
            data = json.loads(out)
        except ValueError:
            return None
        return data if isinstance(data, list) else None

    def current_login(self) -> str:
        return (gh(["api", "user", "--jq", ".login"]) or "").strip()

    def human_activity(self, owner: str, repo: str, num: str, me: str) -> Optional[List[Dict[str, Any]]]:
        jq = '.[] | {login: (.user.login // ""), type: (.user.type // ""), at: (.submitted_at // .created_at), state: (.state // ""), url: .html_url} | tojson'
        events: List[Dict[str, Any]] = []
        for kind, path in (
            ("review", f"repos/{owner}/{repo}/pulls/{num}/reviews"),
            ("comment", f"repos/{owner}/{repo}/pulls/{num}/comments"),
            ("pr-comment", f"repos/{owner}/{repo}/issues/{num}/comments"),
        ):
            out = gh(["api", f"{path}?per_page=100", "--paginate", "--jq", jq])
            if out is None:
                return None
            for line in out.splitlines():
                if not line.strip():
                    continue
                e = json.loads(line)
                login = e.get("login") or ""
                if e.get("type") == "Bot" or login == me or login.endswith("[bot]") or not e.get("at"):
                    continue
                e["login"] = login or "ghost"
                e["kind"] = kind
                events.append(e)
        return events

    def pull_status(self, owner: str, repo: str, num: str) -> Optional[Dict[str, Any]]:
        jq = '{state, merged_at, body: (.body // ""), reviewers: ((.requested_reviewers // []) + (.requested_teams // []) | length)} | tojson'
        out = gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "--jq", jq])
        if not out:
            return None
        try:
            data = json.loads(out)
        except ValueError:
            return None
        return data if isinstance(data, dict) else None

    def pull_checks_passed(self, owner: str, repo: str, num: str) -> Optional[bool]:
        """PR の CI チェックが 1 件以上あり、すべて成功（pass/skipping）なら True。取得不可なら None。"""
        out = gh(["pr", "checks", str(num), "-R", f"{owner}/{repo}", "--json", "bucket,state"])
        if not out:
            return None
        try:
            rows = json.loads(out)
        except ValueError:
            return None
        if not isinstance(rows, list) or not rows:
            return False
        ok_buckets = {"pass", "skipping"}
        ok_states = {"SUCCESS", "SKIPPED", "NEUTRAL"}
        for r in rows:
            if not isinstance(r, dict):
                return False
            b = str(r.get("bucket") or "").lower()
            s = str(r.get("state") or "").upper()
            if b:
                if b not in ok_buckets:
                    return False
            elif s not in ok_states:
                return False
        return True


def _decode_json_stream(text: str) -> List[Dict[str, Any]]:
    """単一配列・--paginate の連結配列 ([...][...])・改行区切りオブジェクトをまとめてフラット化する。"""
    items: List[Dict[str, Any]] = []
    dec = json.JSONDecoder()
    idx = 0
    n = len(text)
    while idx < n:
        while idx < n and text[idx].isspace():
            idx += 1
        if idx >= n:
            break
        obj, end = dec.raw_decode(text, idx)
        idx = end
        if isinstance(obj, list):
            for el in obj:
                if isinstance(el, dict):
                    items.append(el)
        elif isinstance(obj, dict):
            items.append(obj)
    return items


def _who(user: Any) -> tuple:
    u = user if isinstance(user, dict) else {}
    login = str(u.get("login") or "") or "ghost"
    utype = str(u.get("type") or "")
    kind = "bot" if (utype == "Bot" or login.endswith("[bot]")) else "人"
    return login, kind


def watch_pr(repo: str, pr: str, window: int = 1200, interval: int = 60) -> int:
    """PR に新しい動き（自分以外のレビュー・コメント、CI 失敗、マージ/クローズ）が出るまで監視する。"""
    me = (gh(["api", "user", "--jq", ".login"]) or "").strip()

    def fetch_items(endpoint: str) -> Optional[List[Dict[str, Any]]]:
        raw = gh(["api", f"{endpoint}?per_page=100", "--paginate"])
        if raw is None:
            return None
        try:
            return _decode_json_stream(raw)
        except ValueError:
            return None

    def collect_activity(since: Optional[str] = None) -> Tuple[Optional[str], List[str]]:
        max_ts = ""
        lines: List[str] = []
        endpoints = (
            ("review", f"repos/{repo}/pulls/{pr}/reviews", "submitted_at"),
            ("comment", f"repos/{repo}/pulls/{pr}/comments", "created_at"),
            ("pr-comment", f"repos/{repo}/issues/{pr}/comments", "created_at"),
        )
        for kind, ep, ts_key in endpoints:
            rows = fetch_items(ep)
            if rows is None:
                return None, []
            for row in rows:
                login, who = _who(row.get("user"))
                if me and login == me:
                    continue
                at = str(row.get(ts_key) or "")
                if not at:
                    continue
                if not max_ts or iso_gt(at, max_ts):
                    max_ts = at
                if since is not None and (not since or iso_gt(at, since)):
                    url = str(row.get("html_url") or "")
                    if kind == "review":
                        lines.append(f"review {who} {login} {row.get('state', '')} {url}")
                    elif kind == "comment":
                        lines.append(f"comment {who} {login} {row.get('path', '')}:{row.get('line', '')} {url}")
                    else:
                        lines.append(f"pr-comment {who} {login} {url}")
        return max_ts, lines

    def failed_checks() -> Optional[Set[str]]:
        raw = gh(["pr", "checks", str(pr), "-R", repo, "--json", "name,state,bucket"])
        if raw is None or not raw.strip():
            return None
        try:
            rows = json.loads(raw)
        except ValueError:
            return None
        if not isinstance(rows, list):
            return None
        failed_names: Set[str] = set()
        for r in rows:
            if not isinstance(r, dict):
                continue
            bucket = str(r.get("bucket") or "").lower()
            state = str(r.get("state") or "").upper()
            if bucket in ("fail", "cancel") or state in _CHECK_FAIL_STATES:
                failed_names.add(str(r.get("name") or "") or "(unnamed)")
        return failed_names

    def pr_state() -> str:
        raw = gh(["api", f"repos/{repo}/pulls/{pr}"])
        if not raw:
            return ""
        txt = raw.strip()
        if txt in ("open", "closed", "closed:merged"):
            return txt
        try:
            data = json.loads(txt)
        except ValueError:
            return ""
        if not isinstance(data, dict):
            return ""
        st = str(data.get("state") or "")
        if not st:
            return ""
        return f"{st}:merged" if data.get("merged") else st

    base_t, _ = collect_activity()
    base_f = failed_checks()
    end = time.time() + window
    miss = 0
    while True:
        s = pr_state()
        if not s:
            miss += 1
            if miss >= 3:
                print(f"PR を読めない: {repo}#{pr}", file=sys.stderr)
                return 1
        else:
            miss = 0
        if s and s != "open":
            print(f"PR の状態が変わった: {s}")
            return 0
        latest_t, lines = collect_activity(since=base_t)
        if latest_t is not None:
            if base_t is None:
                base_t = latest_t
            elif lines:
                print(f"新しいレビュー・コメント（{base_t} より後）:")
                for ln in lines:
                    print(ln)
                return 0
        f = failed_checks()
        if f is not None:
            if base_f is None:
                base_f = f
            else:
                new_fails = f - base_f
                if new_fails:
                    print(f"CI の失敗: {','.join(sorted(new_fails))}")
                    return 0
                base_f = f
        if time.time() >= end:
            print(f"動きなし（{window} 秒）")
            return 0
        time.sleep(interval)


_PR_URL_RE = re.compile(r"^https://github\.com/([^/\s]+)/([^/\s]+)/pull/(\d+)(?:/.*)?$")
_PR_SLUG_RE = re.compile(r"^([A-Za-z0-9][A-Za-z0-9-]*)/([A-Za-z0-9_.-]+)#(\d+)$")
_CHECK_PASS_STATES = {"SUCCESS", "NEUTRAL", "SKIPPED"}
_CHECK_FAIL_STATES = {"FAILURE", "ERROR", "TIMED_OUT", "ACTION_REQUIRED", "CANCELLED", "STARTUP_FAILURE", "STALE"}


def parse_pr_ref(ref: str) -> Optional[Tuple[str, str, str]]:
    """PR URL または owner/repo#番号 を (owner, repo, number) へ分解する。"""
    s = str(ref or "").strip()
    m = _PR_URL_RE.match(s) or _PR_SLUG_RE.match(s)
    return (m.group(1), m.group(2), m.group(3)) if m else None


def _rollup_ts(row: Dict[str, Any]) -> str:
    # 実行中（startedAt のみ）と旧完了（completedAt あり）の比較逆転を防ぐため開始基準を優先する
    return str(row.get("startedAt") or row.get("createdAt") or row.get("completedAt") or "")


def _rollup_is_pending(row: Dict[str, Any]) -> bool:
    concl = str(row.get("conclusion") or "").upper()
    st = str(row.get("status") or row.get("state") or "").upper()
    val = concl or st
    return val not in _CHECK_PASS_STATES and val not in _CHECK_FAIL_STATES


def _dedupe_rollup(rows: List[Any]) -> List[Dict[str, Any]]:
    """同一チェック（re-run 重複）を最新エントリ 1 件へ畳み込む。"""
    latest: Dict[Tuple[str, str], Tuple[str, int, Dict[str, Any]]] = {}
    for idx, r in enumerate(rows):
        if not isinstance(r, dict):
            continue
        name = (
            str(r.get("name") or "").strip()
            or str(r.get("context") or "").strip()
            or str(r.get("workflowName") or "").strip()
            or f"(unnamed:{idx})"
        )
        wf = str(r.get("workflowName") or "").strip()
        key = (name, wf)
        ts = _rollup_ts(r)
        prev = latest.get(key)
        if prev is None:
            latest[key] = (ts, idx, r)
        else:
            prev_ts, prev_idx, prev_r = prev
            if ts and prev_ts:
                if iso_gt(ts, prev_ts) or (not iso_gt(prev_ts, ts) and idx > prev_idx):
                    latest[key] = (ts, idx, r)
            elif not ts and _rollup_is_pending(r) and not _rollup_is_pending(prev_r):
                # re-run 直後の QUEUED/PENDING CheckRun は時刻未設定のため完了済み旧 run より優先する
                latest[key] = (ts, idx, r)
            elif ts and not prev_ts and not _rollup_is_pending(prev_r):
                latest[key] = (ts, idx, r)
            elif not ts and not prev_ts and idx > prev_idx:
                latest[key] = (ts, idx, r)
    return [entry[2] for entry in sorted(latest.values(), key=lambda x: x[1])]


def _summarize_rollup(rollup: Any) -> Dict[str, Any]:
    passed = failed = pending = 0
    failed_names: List[str] = []
    pending_names: List[str] = []
    rows = _dedupe_rollup(rollup) if isinstance(rollup, list) else []
    for r in rows:
        name = (
            str(r.get("name") or "").strip()
            or str(r.get("context") or "").strip()
            or str(r.get("workflowName") or "").strip()
            or "(unnamed)"
        )
        concl = str(r.get("conclusion") or "").upper()
        st = str(r.get("status") or r.get("state") or "").upper()
        val = concl or st
        if val in _CHECK_PASS_STATES:
            passed += 1
        elif val in _CHECK_FAIL_STATES:
            failed += 1
            failed_names.append(name)
        else:
            pending += 1
            pending_names.append(name)
    return {
        "total": passed + failed + pending,
        "passed": passed,
        "failed": failed,
        "pending": pending,
        "failedNames": sorted(set(failed_names)),
        "pendingNames": sorted(set(pending_names)),
    }


def _compute_pr_patch_id(owner: str, repo: str, num: str, timeout: float = 60.0) -> Tuple[str, str]:
    """gh pr diff | git patch-id --stable の結果を (patch_id, error) で返す。"""
    diff = gh(["pr", "diff", str(num), "-R", f"{owner}/{repo}"], timeout=timeout)
    if diff is None:
        return "", "gh pr diff failed"
    try:
        r = subprocess.run(
            GIT_PURE_PREFIX + ["patch-id", "--stable"],
            input=diff,
            capture_output=True,
            text=True,
            timeout=30.0,
            env=_pure_git_env(),
        )
    except (OSError, subprocess.TimeoutExpired) as e:
        return "", f"git patch-id failed: {e}"
    if r.returncode != 0:
        return "", f"git patch-id exited {r.returncode}"
    first = (r.stdout or "").strip().splitlines()
    if not first:
        return "", "empty patch-id"
    pid = first[0].split()[0].strip().lower()
    if not FULL_HEX_OID_RE.fullmatch(pid):
        return "", "invalid patch-id"
    return pid, ""


def inspect_pr(ref: str, include_diff: bool = True) -> Dict[str, Any]:
    """PR の版・CI・レビュー・未チェック項目・patch-id を 1 回の照会でまとめて返す。"""
    parsed = parse_pr_ref(ref)
    if parsed is None:
        return {"ref": ref, "error": f"PR 参照の形式が不正です: {ref}"}
    owner, repo, num = parsed
    url = f"https://github.com/{owner}/{repo}/pull/{num}"
    fields = "number,url,title,state,isDraft,headRefOid,baseRefName,mergeStateStatus,reviewDecision,mergedAt,body,statusCheckRollup"
    raw = gh(["pr", "view", num, "-R", f"{owner}/{repo}", "--json", fields], timeout=30.0)
    if not raw:
        return {"ref": ref, "owner": owner, "repo": repo, "number": int(num), "url": url, "error": "gh pr view failed"}
    try:
        data = json.loads(raw)
    except ValueError:
        return {"ref": ref, "owner": owner, "repo": repo, "number": int(num), "url": url, "error": "invalid json from gh pr view"}
    if not isinstance(data, dict):
        return {"ref": ref, "owner": owner, "repo": repo, "number": int(num), "url": url, "error": "unexpected response"}

    from yt.pr_checklist import extract_unchecked_items

    unchecked = extract_unchecked_items(str(data.get("body") or ""))
    patch_id = ""
    patch_err = ""
    if include_diff:
        patch_id, patch_err = _compute_pr_patch_id(owner, repo, num)

    res: Dict[str, Any] = {
        "ref": ref,
        "owner": owner,
        "repo": repo,
        "number": int(data.get("number") or num),
        "url": str(data.get("url") or url),
        "title": str(data.get("title") or ""),
        "state": str(data.get("state") or ""),
        "isDraft": bool(data.get("isDraft")),
        "headRefOid": str(data.get("headRefOid") or ""),
        "baseRefName": str(data.get("baseRefName") or ""),
        "mergeStateStatus": str(data.get("mergeStateStatus") or ""),
        "reviewDecision": str(data.get("reviewDecision") or ""),
        "mergedAt": data.get("mergedAt"),
        "checks": _summarize_rollup(data.get("statusCheckRollup")),
        "uncheckedChecklist": unchecked,
    }
    if include_diff:
        res["patchId"] = patch_id
        if patch_err:
            res["patchIdError"] = patch_err
    return res


def main_github(argv: Optional[List[str]] = None) -> int:
    import argparse

    p = argparse.ArgumentParser(prog="yt github")
    sub = p.add_subparsers(dest="cmd", required=True)
    ip = sub.add_parser("inspect-pr", help="PR の版・CI・レビュー・未チェック項目・patch-id を一括取得")
    ip.add_argument("prs", nargs="+", help="PR URL または owner/repo#番号（複数可）")
    ip.add_argument("--no-diff", action="store_true", help="gh pr diff / patch-id 計算を省略する")
    args = p.parse_args(argv)
    if args.cmd == "inspect-pr":
        rows = [inspect_pr(ref, include_diff=not args.no_diff) for ref in args.prs]
        print(json.dumps(rows, ensure_ascii=False, indent=2))
        return 1 if any(r.get("error") for r in rows) else 0
    return 2
