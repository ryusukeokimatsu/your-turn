"""GitHub 連携パック（gh CLI 呼び出し・PR 監視・ボード照会プロバイダ）。"""
import json
import re
import subprocess
import sys
import time
from typing import Any, Dict, List, Optional

FULL_HEX_OID_RE = re.compile(r"^[0-9a-fA-F]{40,64}$")


def gh(args: List[str], timeout: int = 120) -> Optional[str]:
    """gh を実行して標準出力を返す。失敗時は None。"""
    try:
        r = subprocess.run(["gh"] + args, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


def fetch_pr_head_sha(owner: str, repo: str, num: str) -> str:
    """GitHub 上の現在の PR head SHA（40〜64 桁 16 進）を返す。取得不可なら空文字。"""
    out = gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "--jq", ".head.sha"], timeout=10)
    sha = (out or "").strip().lower()
    return sha if FULL_HEX_OID_RE.fullmatch(sha) else ""


def _git_out(repo_dir: str, args: List[str], timeout: int = 5) -> Optional[str]:
    try:
        r = subprocess.run(["git", "-C", repo_dir] + args, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


def _patch_id_from_diff(diff_text: str) -> str:
    if not diff_text:
        return ""
    try:
        r = subprocess.run(["git", "patch-id", "--stable"], input=diff_text, capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    if r.returncode != 0 or not r.stdout:
        return ""
    parts = r.stdout.strip().split()
    return parts[0].lower() if parts else ""


def fetch_pr_meta(owner: str, repo: str, num: str) -> Dict[str, str]:
    """PR の現在 headSha / baseRef / approvedPatchId を返す。取得不可項目は空文字。"""
    raw = gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "--jq", '{headSha: (.head.sha // ""), baseRef: (.base.ref // "")} | tojson'], timeout=10)
    if not raw:
        return {}
    try:
        data = json.loads(raw)
    except ValueError:
        return {}
    if not isinstance(data, dict):
        return {}
    head_sha = str(data.get("headSha") or "").strip().lower()
    if not FULL_HEX_OID_RE.fullmatch(head_sha):
        return {}
    base_ref = str(data.get("baseRef") or "").strip()
    diff_text = gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "-H", "Accept: application/vnd.github.v3.diff"], timeout=15)
    patch_id = _patch_id_from_diff(diff_text or "")
    out: Dict[str, str] = {"headSha": head_sha, "baseRef": base_ref}
    if patch_id:
        out["approvedPatchId"] = patch_id
    return out


def _resolve_base_commit(repo_dir: str, base_ref: str) -> str:
    if not base_ref:
        return ""
    for cand in (f"refs/remotes/origin/{base_ref}", f"origin/{base_ref}", f"refs/heads/{base_ref}", base_ref):
        out = _git_out(repo_dir, ["rev-parse", "--verify", f"{cand}^{{commit}}"])
        if out and FULL_HEX_OID_RE.fullmatch(out.strip()):
            return out.strip().lower()
    return ""


def _local_pure_base_merge(
    repo_dir: str,
    approved_sha: str,
    current_sha: str,
    base_ref: str,
    approved_patch_id: str,
) -> Optional[bool]:
    if not repo_dir:
        return None
    cur_type = (_git_out(repo_dir, ["cat-file", "-t", current_sha]) or "").strip()
    app_type = (_git_out(repo_dir, ["cat-file", "-t", approved_sha]) or "").strip()
    if cur_type != "commit" or app_type != "commit":
        return None

    base_commit = _resolve_base_commit(repo_dir, base_ref)
    if base_ref and not base_commit:
        return None

    cur = current_sha.lower()
    app = approved_sha.lower()
    seen = set()
    if base_commit:
        for _ in range(8):
            if cur in seen:
                return False
            seen.add(cur)
            parents_raw = (_git_out(repo_dir, ["rev-list", "--parents", "-n", "1", cur]) or "").strip().split()
            if len(parents_raw) != 3:
                break
            _, p1, p2 = [x.lower() for x in parents_raw]
            try:
                anc = subprocess.run(
                    ["git", "-C", repo_dir, "merge-base", "--is-ancestor", p2, base_commit],
                    capture_output=True,
                    timeout=5,
                )
            except (OSError, subprocess.TimeoutExpired):
                return False
            if anc.returncode != 0:
                return False
            merged_tree = (_git_out(repo_dir, ["merge-tree", "--write-tree", p1, p2]) or "").strip().splitlines()
            cur_tree = (_git_out(repo_dir, ["rev-parse", f"{cur}^{{tree}}"]) or "").strip()
            if not merged_tree or not cur_tree or merged_tree[0].strip().lower() != cur_tree.lower():
                return False
            if p1 == app:
                return True
            cur = p1

    if approved_patch_id and base_commit:
        diff_out = _git_out(repo_dir, ["diff", "--binary", f"{base_commit}...{current_sha}"], timeout=10)
        if diff_out is not None and _patch_id_from_diff(diff_out) == approved_patch_id.lower():
            return True
    return False


def verify_pure_base_merge(
    owner: str,
    repo: str,
    pr_num: str,
    approved_sha: str,
    current_sha: str,
    base_ref: str = "",
    approved_patch_id: str = "",
    repo_dir: str = "",
) -> bool:
    """PR head が承認後に更新された際、純粋なベースマージ（または同一パッチの rebase）のみか検証する。"""
    app = (approved_sha or "").strip().lower()
    cur = (current_sha or "").strip().lower()
    if not FULL_HEX_OID_RE.fullmatch(app) or not FULL_HEX_OID_RE.fullmatch(cur):
        return False
    if app == cur:
        return True

    local_res = _local_pure_base_merge(repo_dir, app, cur, (base_ref or "").strip(), (approved_patch_id or "").strip())
    if local_res is not None:
        return local_res

    recorded_base = (base_ref or "").strip()
    current_base = (gh(["api", f"repos/{owner}/{repo}/pulls/{pr_num}", "--jq", ".base.ref"], timeout=10) or "").strip()
    if recorded_base and current_base and current_base != recorded_base:
        return False
    eff_base_ref = (recorded_base or current_base).strip()
    if not eff_base_ref:
        return False

    commit_raw = gh(["api", f"repos/{owner}/{repo}/commits/{cur}"], timeout=10)
    if commit_raw:
        try:
            cobj = json.loads(commit_raw)
        except ValueError:
            cobj = None
        if isinstance(cobj, dict):
            parents = [str(p.get("sha") or "").strip().lower() for p in (cobj.get("parents") or []) if isinstance(p, dict)]
            if len(parents) == 2 and parents[0] == app:
                p2 = parents[1]
                cmp_st = (gh(["api", f"repos/{owner}/{repo}/compare/{p2}...{eff_base_ref}", "--jq", ".status"], timeout=10) or "").strip()
                base_ok = cmp_st in ("ahead", "identical")
                if base_ok and approved_patch_id:
                    diff_text = gh(["api", f"repos/{owner}/{repo}/compare/{p2}...{cur}", "-H", "Accept: application/vnd.github.v3.diff"], timeout=15)
                    if _patch_id_from_diff(diff_text or "") == approved_patch_id.lower():
                        return True

    if approved_patch_id and current_base and eff_base_ref == current_base:
        pr_diff = gh(["api", f"repos/{owner}/{repo}/pulls/{pr_num}", "-H", "Accept: application/vnd.github.v3.diff"], timeout=15)
        if _patch_id_from_diff(pr_diff or "") == approved_patch_id.lower():
            return True
    return False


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
