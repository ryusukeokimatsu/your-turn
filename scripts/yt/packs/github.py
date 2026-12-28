"""GitHub 連携パック（gh CLI 呼び出し・PR の一括照会・ボード照会プロバイダ）。"""
import hashlib
import json
import os
import re
import subprocess
from typing import Any, Dict, List, Optional, Tuple

from yt.util import iso_gt

FULL_HEX_OID_RE = re.compile(r"^[0-9a-fA-F]{40,64}$")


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
        jq = '{state, merged_at, reviewers: ((.requested_reviewers // []) + (.requested_teams // []) | length)} | tojson'
        out = gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "--jq", jq])
        if not out:
            return None
        try:
            data = json.loads(out)
        except ValueError:
            return None
        return data if isinstance(data, dict) else None

    def issue_status(self, owner: str, repo: str, num: str) -> Optional[Dict[str, Any]]:
        jq = '{state, closed_at} | tojson'
        out = gh(["api", f"repos/{owner}/{repo}/issues/{num}", "--jq", jq])
        if not out:
            return None
        try:
            data = json.loads(out)
        except ValueError:
            return None
        return data if isinstance(data, dict) else None

    def issue_human_activity(self, owner: str, repo: str, num: str, me: str) -> Optional[List[Dict[str, Any]]]:
        jq = '.[] | {login: (.user.login // ""), type: (.user.type // ""), at: .created_at, url: .html_url} | tojson'
        out = gh(["api", f"repos/{owner}/{repo}/issues/{num}/comments?per_page=100", "--paginate", "--jq", jq])
        if out is None:
            return None
        events: List[Dict[str, Any]] = []
        for line in out.splitlines():
            if not line.strip():
                continue
            try:
                e = json.loads(line)
            except ValueError:
                continue
            login = e.get("login") or ""
            if e.get("type") == "Bot" or login == me or login.endswith("[bot]") or not e.get("at"):
                continue
            e["login"] = login or "ghost"
            e["kind"] = "issue-comment"
            events.append(e)
        return events

    def pull_checks_passed(self, owner: str, repo: str, num: str) -> Optional[bool]:
        return pr_checks_green(owner, repo, num)


def pr_checks_green(owner: str, repo: str, num: str, timeout: float = 120.0) -> Optional[bool]:
    """PR の CI チェックが 1 件以上あり、すべて成功（pass/skipping）なら True。取得不可なら None。"""
    out = gh(["pr", "checks", str(num), "-R", f"{owner}/{repo}", "--json", "bucket,state"], timeout=timeout)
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


def _compute_pr_diff_hashes(owner: str, repo: str, num: str, timeout: float = 60.0) -> Tuple[str, str, str]:
    """gh pr diff の生 SHA-256（diffSha256）と git patch-id --stable の結果を (patch_id, diff_sha256, error) で返す。"""
    diff = gh(["pr", "diff", str(num), "-R", f"{owner}/{repo}"], timeout=timeout)
    if diff is None:
        return "", "", "gh pr diff failed"
    diff_sha256 = hashlib.sha256(diff.encode("utf-8")).hexdigest() if diff.strip() else ""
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
        return "", diff_sha256, f"git patch-id failed: {e}"
    if r.returncode != 0:
        return "", diff_sha256, f"git patch-id exited {r.returncode}"
    first = (r.stdout or "").strip().splitlines()
    if not first:
        return "", diff_sha256, "empty patch-id"
    pid = first[0].split()[0].strip().lower()
    if not FULL_HEX_OID_RE.fullmatch(pid):
        return "", diff_sha256, "invalid patch-id"
    return pid, diff_sha256, ""


def inspect_pr(ref: str) -> Dict[str, Any]:
    """PR の版・CI・レビュー・diffSha256・patch-id を 1 回の照会でまとめて返す。"""
    parsed = parse_pr_ref(ref)
    if parsed is None:
        return {"ref": ref, "error": f"PR 参照の形式が不正です: {ref}"}
    owner, repo, num = parsed
    url = f"https://github.com/{owner}/{repo}/pull/{num}"
    fields = "number,url,title,state,isDraft,headRefOid,baseRefName,mergeStateStatus,reviewDecision,mergedAt,statusCheckRollup"
    raw = gh(["pr", "view", num, "-R", f"{owner}/{repo}", "--json", fields], timeout=30.0)
    if not raw:
        return {"ref": ref, "owner": owner, "repo": repo, "number": int(num), "url": url, "error": "gh pr view failed"}
    try:
        data = json.loads(raw)
    except ValueError:
        return {"ref": ref, "owner": owner, "repo": repo, "number": int(num), "url": url, "error": "invalid json from gh pr view"}
    if not isinstance(data, dict):
        return {"ref": ref, "owner": owner, "repo": repo, "number": int(num), "url": url, "error": "unexpected response"}

    patch_id, diff_sha256, patch_err = _compute_pr_diff_hashes(owner, repo, num)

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
    }
    res["diffSha256"] = diff_sha256
    res["patchId"] = patch_id
    if patch_err:
        res["patchIdError"] = patch_err
    return res


def main_github(argv: Optional[List[str]] = None) -> int:
    import argparse

    p = argparse.ArgumentParser(prog="yt github")
    sub = p.add_subparsers(dest="cmd", required=True)
    ip = sub.add_parser("inspect-pr", help="PR の版・CI・レビュー・patch-id を一括取得")
    ip.add_argument("prs", nargs="+", help="PR URL または owner/repo#番号（複数可）")
    args = p.parse_args(argv)
    if args.cmd == "inspect-pr":
        rows = [inspect_pr(ref) for ref in args.prs]
        print(json.dumps(rows, ensure_ascii=False, indent=2))
        return 1 if any(r.get("error") for r in rows) else 0
    return 2
