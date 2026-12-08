"""GitHub 連携パック（gh CLI 呼び出し・PR 監視・ボード照会プロバイダ）。"""
import json
import re
import subprocess
import sys
import time
from typing import Any, Dict, List, Optional

FULL_HEX_OID_RE = re.compile(r"^[0-9a-fA-F]{40,64}$")


DEFAULT_GH_META_TIMEOUT = 3.0
MAX_COMPARE_FILES = 100
GIT_PURE_PREFIX = ["git", "--no-replace-objects", "-c", "core.attributesFile=/dev/null", "-c", "merge.renormalize=false"]
VALID_COMPARE_STATUSES = {"added", "modified", "removed", "renamed", "copied", "changed"}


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
        r = subprocess.run(GIT_PURE_PREFIX + ["-C", repo_dir] + args, capture_output=True, text=True, timeout=timeout)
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

    def gt() -> float:
        return _rem_timeout(deadline, 3.0)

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


def _extract_compare_files(raw_json: Optional[str]) -> Optional[tuple]:
    if not raw_json:
        return None
    try:
        obj = json.loads(raw_json)
    except ValueError:
        return None
    if not isinstance(obj, dict):
        return None
    cmp_status = obj.get("status")
    if cmp_status is not None and cmp_status not in ("ahead", "identical"):
        return None
    files = obj.get("files")
    if not isinstance(files, list) or len(files) >= MAX_COMPARE_FILES:
        return None
    sigs = set()
    touched_paths = set()
    seen_filenames = set()
    for f in files:
        if not isinstance(f, dict):
            return None
        fn = f.get("filename")
        st = f.get("status")
        sha = f.get("sha") or ""
        prev = f.get("previous_filename") or ""
        if not isinstance(fn, str) or not fn or not isinstance(st, str) or st not in VALID_COMPARE_STATUSES:
            return None
        if not isinstance(sha, str) or not isinstance(prev, str):
            return None
        if fn in seen_filenames:
            return None
        seen_filenames.add(fn)
        if st != "removed" and not sha:
            return None
        if st == "renamed" and not prev:
            return None
        touched_paths.add(fn)
        if prev:
            touched_paths.add(prev)
        sigs.add((fn, st, sha, prev))
    return sigs, touched_paths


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

    pr_cmp = _extract_compare_files(gh_step(["api", f"repos/{owner}/{repo}/compare/{mb}...{app}?per_page=100"]))
    base_cmp = _extract_compare_files(gh_step(["api", f"repos/{owner}/{repo}/compare/{mb}...{p2}?per_page=100"]))
    cur_cmp = _extract_compare_files(gh_step(["api", f"repos/{owner}/{repo}/compare/{app}...{cur}?per_page=100"]))
    if pr_cmp is None or base_cmp is None or cur_cmp is None:
        return False
    pr_sigs, pr_paths = pr_cmp
    base_sigs, base_paths = base_cmp
    cur_sigs, _cur_paths = cur_cmp
    if not pr_paths.isdisjoint(base_paths):
        return False
    return cur_sigs == base_sigs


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
        jq = "{state, merged_at, reviewers: ((.requested_reviewers // []) + (.requested_teams // []) | length)} | tojson"
        out = gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "--jq", jq])
        if not out:
            return None
        try:
            data = json.loads(out)
        except ValueError:
            return None
        return data if isinstance(data, dict) else None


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

    def collect_activity(since: Optional[str] = None) -> tuple:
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
                continue
            for row in rows:
                login, who = _who(row.get("user"))
                if me and login == me:
                    continue
                at = str(row.get(ts_key) or "")
                if not at:
                    continue
                if at > max_ts:
                    max_ts = at
                if since is not None and at > since:
                    url = str(row.get("html_url") or "")
                    if kind == "review":
                        lines.append(f"review {who} {login} {row.get('state', '')} {url}")
                    elif kind == "comment":
                        lines.append(f"comment {who} {login} {row.get('path', '')}:{row.get('line', '')} {url}")
                    else:
                        lines.append(f"pr-comment {who} {login} {url}")
        return max_ts, lines

    def failed_checks() -> str:
        raw = gh(["pr", "checks", str(pr), "-R", repo, "--json", "name,state"])
        if not raw:
            return ""
        try:
            rows = json.loads(raw)
        except ValueError:
            return ""
        if not isinstance(rows, list):
            return ""
        names = sorted(str(r.get("name") or "") for r in rows if isinstance(r, dict) and r.get("state") == "FAILURE")
        return ",".join(names)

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
        latest_t, _ = collect_activity()
        if latest_t and latest_t > base_t:
            _, lines = collect_activity(since=base_t)
            print(f"新しいレビュー・コメント（{base_t} より後）:")
            for ln in lines:
                print(ln)
            return 0
        f = failed_checks()
        if f != base_f and f:
            print(f"CI の失敗: {f}")
            return 0
        if time.time() >= end:
            print(f"動きなし（{window} 秒）")
            return 0
        time.sleep(interval)
