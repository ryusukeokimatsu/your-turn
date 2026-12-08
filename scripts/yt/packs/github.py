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
