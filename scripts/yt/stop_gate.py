#!/usr/bin/env python3
"""止まる 4 条件の決定論的ゲート（PreToolUse / PostToolUse / PostToolUseFailure）。
自動 allow はメタ文字ゼロの単一標準形（`gh pr merge --match-head-commit` / `git push --force-with-lease origin <branch>`）
かつボード由来トークン一致時のみとし、その他の危険操作は深追いパースせず ask / passthrough へ倒す。
"""
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import time
from typing import Dict, List, Optional, Tuple

from yt.approval import (
    FULL_HEX_OID_RE, SLUG_ONLY_RE, PrDiffEquivChecker, PrMetaFetcher, RemoteShaFetcher,
    approval_dir, check_pr_merge_method_allowed, commit_reserved, encode_pr_merge_key,
    parse_github_origin_slug, pretool_lease_seconds, release_token_ids, reserve_record_with_meta,
)
from yt.config import config_paths, personal_repos
from yt.stop_check import record_commit_from_post

# 単一コマンド判定: これらをクォート外に含む場合は自動 allow 対象外（複合・リダイレクト・展開あり）
_SHELL_META_CHARS = set("|&;<>`\n")

# 自動 allow しない危険操作の粗い検出パターン（標準形外・複合コマンドはすべて ask へ倒す）
_GH_PR_MERGE_RE = re.compile(r"\bgh\b[^\n]*\bpr\s+merge\b")
_GH_API_MERGE_RE = re.compile(
    r"\bgh\s+api\b[^\n]*(?:/pulls/\d+/merge|\bmergePullRequest\b|\benablePullRequestAutoMerge\b|\benqueuePullRequest\b)"
)
_GIT_FORCE_PUSH_RE = re.compile(
    r"\bgit\b[^\n]*\bpush\b[^\n]*(?:--force(?:-with-lease|-if-includes)?\b|(?:^|\s)-[A-Za-z]*f[A-Za-z]*(?:\s|$)|\s\+[^\s]+)"
)
_GH_EXT_POST_RE = re.compile(
    r"\bgh\b[^\n]*\b(?:pr\s+(?:comment|review|close)|pr\s+edit\b[^\n]*--add-reviewer\b|issue\s+(?:create|comment|edit|close|delete))\b"
)
_GH_API_WRITE_RE = re.compile(
    r"\bgh\s+api\b[^\n]*(?:-X\s*(?:POST|PUT|PATCH|DELETE)|--method(?:=|\s+)(?:POST|PUT|PATCH|DELETE)|(?:\s|^)-[fF]\b|--(?:raw-)?field\b|--input\b)"
)
_DEPLOY_CMD_RE = re.compile(
    r"\b(?:"
    r"gh\b[^\n]*\brelease\s+(?:create|delete)\b|"
    r"terraform\b[^\n]*\b(?:apply|destroy)\b|"
    r"kubectl\b[^\n]*\b(?:apply|delete|patch|rollout\s+restart)\b|"
    r"helm\b[^\n]*\b(?:upgrade|install|uninstall)\b|"
    r"(?:fly|flyctl|cdk|serverless|sls)\b[^\n]*\bdeploy\b|"
    r"wrangler\b[^\n]*\b(?:deploy|publish)\b|"
    r"vercel\b(?:[^\n]*\bdeploy\b|[^\n]*--prod(?:uction)?\b|\s*$)|"
    r"pulumi\b[^\n]*\b(?:up|destroy)\b|"
    r"gcloud\b[^\n]*\b(?:run|app)\s+deploy\b|"
    r"aws\b[^\n]*\b(?:deploy|update-service|update-function-code|create-deployment|start-deployment)\b|"
    r"(?:npm|cargo)\b[^\n]*\bpublish\b"
    r")"
)
_PR_REF_NUM_RE = re.compile(r"^\d+$")
_PR_URL_RE = re.compile(r"^https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/pull/(\d+)(?:/.*)?$", re.I)
_ISSUE_URL_RE = re.compile(r"^https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/issues/\d+(?:/.*)?$", re.I)

_MCP_READONLY_RE = re.compile(
    r"(?:^|__)(?:get|list|search|read|fetch|view|find|check|query|describe|show|inspect)_|(?:^|__)read_db$|(?:^|__)write_db$",
    re.I,
)
_MCP_DRAFT_SAFE_RE = re.compile(r"(?:(?:^|__)(?:create|save|update|make|new)_draft$|_send_message_draft$)", re.I)
# Claude セッション間の内部オーケストレーション MCP（正式 2 表記の delete_session 以外）は外部投稿ではないため除外し、混在表記は未知サーバとして後段で ask する
_MCP_REMOTE_SESSION_RE = re.compile(r"^mcp__(?:claude-code-remote|claude_code_remote)__([a-z0-9_]+)$")
_MCP_EXT_WRITE_RE = re.compile(
    r"(?:send|post|reply|comment|create_issue|delete_issue|delete_session|create_pull_request_review|pull_request_review_write|forward_message|schedule_message)",
    re.I,
)
_LINEAR_TERMINAL_STATES = {"done", "canceled", "cancelled", "completed", "duplicate", "wontfix", "won't fix"}


def _has_unquoted_shell_meta(cmd: str) -> bool:
    """クォート外にパイプ・複合演算子・リダイレクト・コマンド置換・改行があるか判定する。"""
    in_single = False
    in_double = False
    escaped = False
    n = len(cmd)
    i = 0
    while i < n:
        ch = cmd[i]
        if escaped:
            if ch in ("\n", "\r"):
                return True
            escaped = False
            i += 1
            continue
        if in_single:
            if ch == "'":
                in_single = False
            i += 1
            continue
        if in_double:
            if ch == "\\":
                escaped = True
            elif ch == '"':
                in_double = False
            elif ch == "`" or (ch == "$" and i + 1 < n and cmd[i + 1] == "("):
                return True
            i += 1
            continue
        if ch == "\\":
            escaped = True
        elif ch == "'":
            in_single = True
        elif ch == '"':
            in_double = True
        elif ch in _SHELL_META_CHARS or (ch == "$" and i + 1 < n and cmd[i + 1] == "("):
            return True
        i += 1
    return in_single or in_double


_SHELL_WRAPPERS = {"sh", "bash", "zsh", "dash", "ksh", "eval", "env", "sudo", "xargs", "nohup", "timeout", "command", "exec"}
_DANGER_PROGS = {
    "gh", "git", "terraform", "kubectl", "helm", "fly", "flyctl", "cdk",
    "serverless", "sls", "wrangler", "vercel", "pulumi", "gcloud", "aws", "npm", "cargo",
}
_QUOTED_HEREDOC_MASK_RE = re.compile(r"(<<-?\s*(['\"])([A-Za-z0-9_-]+)\2[^\n]*\n)(?:.*?)\n[ \t]*\3(?=\n|$)", re.S)


def _mask_quoted_heredocs(cmd: str) -> str:
    """非シェル行の閉じたクォート付き heredoc 本文のみを空にして誤爆を防ぐ（シェルへの入力はマスクしない）。"""
    def _repl(m: re.Match) -> str:
        header = m.group(1)
        # bash <<'EOF' 等のシェル実行への heredoc は本文自体がコマンドなのでマスクしない
        line_start = cmd.rfind("\n", 0, m.start()) + 1
        prefix = cmd[line_start : m.start()]
        if re.search(r"\b(?:sh|bash|zsh|dash|ksh|python|python3|ruby|node|perl)\b", prefix):
            return m.group(0)
        return header + "\n" + m.group(3)
    return _QUOTED_HEREDOC_MASK_RE.sub(_repl, cmd)


def _has_chained_approval_grant(cmd: str, adir: str) -> bool:
    """承認レコード発行（yt.py approval）または承認ディレクトリ操作が同居しているか。"""
    if re.search(r"(?:yt(?:\.py)?|approval\.py)[\"']?\s+(?:approval|grant)\b", cmd):
        return True
    if adir and adir in cmd:
        return True
    return False


def _resolve_origin_slug(repo_dir: str) -> str:
    if not repo_dir or not os.path.isdir(repo_dir):
        return ""
    try:
        r = subprocess.run(
            ["git", "-C", repo_dir, "remote", "get-url", "--push", "origin"],
            capture_output=True,
            text=True,
            timeout=2.0,
        )
        if r.returncode == 0:
            return parse_github_origin_slug(r.stdout.strip()) or ""
    except (OSError, subprocess.TimeoutExpired):
        pass
    return ""


def _parse_strict_gh_pr_merge(toks: List[str], cwd: str) -> Optional[Dict[str, object]]:
    """単一標準形 `gh pr merge <N> -R <owner/repo> [--squash|--merge|--rebase] [--delete-branch|-d] --match-head-commit <SHA>` を厳格解析する。"""
    if len(toks) < 3 or toks[0] != "gh" or toks[1] != "pr" or toks[2] != "merge":
        return None
    slug = ""
    num = ""
    sha = ""
    merge_flag = ""
    has_auto = False
    i = 3
    while i < len(toks):
        t = toks[i]
        if t in ("--squash", "--merge", "--rebase"):
            if merge_flag and merge_flag != t:
                return None
            merge_flag = t
            i += 1
        elif t in ("--delete-branch", "-d"):
            i += 1
        elif t == "--auto":
            has_auto = True
            i += 1
        elif t in ("-R", "--repo"):
            if i + 1 >= len(toks):
                return None
            new_slug = toks[i + 1].strip()
            if slug and slug.lower() != new_slug.lower():
                return None
            slug = new_slug
            i += 2
        elif t.startswith("--repo="):
            new_slug = t.split("=", 1)[1].strip()
            if slug and slug.lower() != new_slug.lower():
                return None
            slug = new_slug
            i += 1
        elif t == "--match-head-commit":
            if i + 1 >= len(toks):
                return None
            sha = toks[i + 1].strip().lower()
            i += 2
        elif t.startswith("--match-head-commit="):
            sha = t.split("=", 1)[1].strip().lower()
            i += 1
        elif t.startswith("-"):
            return None
        else:
            if num:
                return None
            m_url = _PR_URL_RE.fullmatch(t)
            if m_url:
                url_slug = m_url.group(1)
                if slug and slug.lower() != url_slug.lower():
                    return None
                slug = url_slug
                num = m_url.group(2)
            elif _PR_REF_NUM_RE.fullmatch(t):
                num = t
            else:
                return None
            i += 1
    if has_auto:
        return {"action": "merge", "label": "gh pr merge --auto", "targets": ["gh-pr-merge:auto-merge-not-allowed"], "mustDeny": True, "strictAllow": False}
    if not num:
        return {"action": "merge", "label": "gh pr merge", "targets": ["gh-pr-merge-current:missing-number"], "mustDeny": True, "strictAllow": False}
    if slug:
        if not SLUG_ONLY_RE.fullmatch(slug):
            return None
        eff_slug = slug
    else:
        eff_slug = _resolve_origin_slug(cwd)
    if not eff_slug:
        return None
    if not FULL_HEX_OID_RE.fullmatch(sha):
        return {"action": "merge", "label": "gh pr merge", "targets": ["gh-pr-merge:missing-match-head-commit"], "mustDeny": True, "strictAllow": False}
    return {
        "action": "merge",
        "label": f"gh pr merge {eff_slug}#{num}",
        "targets": [encode_pr_merge_key(eff_slug, num, sha)],
        "displayHint": f"{eff_slug}#{num}",
        "prSlug": eff_slug,
        "prNum": num,
        "mergeFlag": merge_flag,
        "strictAllow": True,
    }


def _parse_strict_git_force_push(toks: List[str], cwd: str) -> Optional[Dict[str, object]]:
    """単一標準形 `git [-C <dir>] push --force-with-lease <remote> <branch>` を厳格解析する。"""
    if len(toks) < 5 or toks[0] != "git":
        return None
    i = 1
    repo_dir = cwd
    if i + 1 < len(toks) and toks[i] == "-C":
        repo_dir = os.path.realpath(os.path.join(cwd, toks[i + 1]))
        i += 2
    if i >= len(toks) or toks[i] != "push":
        return None
    i += 1
    has_fwl = False
    pos: List[str] = []
    while i < len(toks):
        t = toks[i]
        if t == "--force-with-lease":
            has_fwl = True
        elif t.startswith("-"):
            return None
        else:
            pos.append(t)
        i += 1
    if not has_fwl or len(pos) != 2:
        return None
    remote, branch = pos[0], pos[1]
    if remote != "origin":
        return None
    if not branch or branch in ("HEAD", "@") or branch.startswith(("+", "-")) or ":" in branch or "@" in branch:
        return None
    slug = _resolve_origin_slug(repo_dir)
    targets = []
    if slug:
        targets.append(f"{slug}@{branch}")
    if repo_dir:
        targets.append(f"{os.path.realpath(repo_dir)}@{branch}")
    if not targets:
        return None
    return {
        "action": "force_push",
        "label": f"git push --force-with-lease {remote} {branch}",
        "targets": targets,
        "displayHint": targets[0],
        "strictAllow": True,
    }


def _norm_repo_arg(raw: str) -> str:
    c = raw.strip().rstrip("/")
    return c.lower() if SLUG_ONLY_RE.fullmatch(c) else parse_github_origin_slug(c)


def _is_personal_issue_memo(cmd_toks: List[str]) -> bool:
    """単一コマンド `gh issue create|comment|edit` で先頭に明示指定された宛先が personalRepos のみかを判定する。"""
    sub = cmd_toks[2] if (len(cmd_toks) >= 4 and os.path.basename(cmd_toks[0]) == "gh" and cmd_toks[1] == "issue") else ""
    p_repos = personal_repos() if sub in ("create", "comment", "edit") else set()
    if not p_repos:
        return False
    ri = 4 if (sub in ("comment", "edit") and cmd_toks[3].isdigit() and len(cmd_toks) >= 5) else 3
    rt = cmd_toks[ri]
    if rt in ("-R", "--repo"):
        slug, rem = (_norm_repo_arg(cmd_toks[ri + 1]), cmd_toks[ri + 2 :]) if ri + 1 < len(cmd_toks) else ("", [])
    elif rt.startswith("--repo=") or (len(rt) > 2 and rt.startswith("-R") and not rt.startswith("--")):
        slug, rem = _norm_repo_arg(rt.split("=", 1)[1] if rt.startswith("--repo=") else rt[2:]), cmd_toks[ri + 1 :]
    elif ri == 3 and sub in ("comment", "edit") and _ISSUE_URL_RE.fullmatch(rt.strip()):
        slug, rem = _ISSUE_URL_RE.fullmatch(rt.strip()).group(1).lower(), cmd_toks[4:]  # type: ignore[union-attr]
    else:
        return False
    if not slug or slug not in p_repos:
        return False
    return not any(
        t in ("-w", "--web", "-R", "--repo") or t.startswith(("--web=", "--repo=", "-R")) or bool(_ISSUE_URL_RE.fullmatch(t.strip()) and cmd_toks[ri + 1 + idx - 1] not in ("-b", "--body", "-t", "--title"))
        for idx, t in enumerate(rem)
    )


def _detect_bash_hits(cmd: str, cwd: str, adir: str) -> List[Dict[str, object]]:
    if not cmd or not cmd.strip():
        return []
    chained = _has_chained_approval_grant(cmd, adir)
    simple = not _has_unquoted_shell_meta(cmd)
    if simple:
        try:
            toks = shlex.split(cmd)
        except ValueError:
            toks = []
        if toks:
            ti = 0
            while ti < len(toks) and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", toks[ti]):
                ti += 1
            has_env_prefix = ti > 0
            cmd_toks = toks[ti:]
            if cmd_toks:
                prog = os.path.basename(cmd_toks[0])
                # 実行バイナリが確定した単一コマンド: 危険対象・シェルラッパ以外はフォールバックに落とさず通す（grep/git commit 等の誤爆防止）
                if prog not in _DANGER_PROGS and prog not in _SHELL_WRAPPERS:
                    return []
                if prog == "git":
                    gi = 1
                    while gi < len(cmd_toks) and cmd_toks[gi].startswith("-"):
                        opt = cmd_toks[gi]
                        gi += 2 if opt in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--super-prefix") else 1
                    if gi < len(cmd_toks) and cmd_toks[gi] in {
                        "commit", "status", "diff", "log", "show", "add", "branch", "checkout", "switch",
                        "stash", "fetch", "pull", "rebase", "merge", "tag", "rev-parse", "remote",
                        "reset", "clean", "rm", "mv", "worktree", "cherry-pick", "revert", "grep", "blame",
                    }:
                        return []
                if prog == "gh" and len(cmd_toks) >= 3 and cmd_toks[1] == "pr" and cmd_toks[2] == "create" and "--draft" in cmd_toks[3:]:
                    return []
                if prog == "gh" and len(cmd_toks) >= 3 and cmd_toks[1] in ("pr", "issue") and cmd_toks[2] in ("view", "list", "status", "diff", "checks"):
                    return []
                if not has_env_prefix:
                    if not chained and _is_personal_issue_memo(cmd_toks):
                        return []
                    m_hit = _parse_strict_gh_pr_merge(cmd_toks, cwd)
                    if m_hit is not None:
                        m_hit["chainedGrant"] = chained
                        return [m_hit]
                    fp_hit = _parse_strict_git_force_push(cmd_toks, cwd)
                    if fp_hit is not None:
                        fp_hit["chainedGrant"] = chained
                        return [fp_hit]

    # 標準形外または複合コマンド: 非シェル heredoc 本文をマスクし POSIX 行継続（\\\n）を結合した上で粗いパターン検出し ask / deny へ倒す
    scan = re.sub(r"\\\r?\n", "", _mask_quoted_heredocs(cmd))
    hits: List[Dict[str, object]] = []
    if _GH_PR_MERGE_RE.search(scan) or _GH_API_MERGE_RE.search(scan):
        has_sha = bool(re.search(r"(?:--match-head-commit(?:=|\s+)|sha=)[0-9a-fA-F]{40,64}\b", scan))
        has_auto = "--auto" in scan
        # 複合コマンドの粗いヒットは原則 ask とし、明示的な単一コマンドでの SHA 省略・--auto・API merge のみ deny
        must_deny = simple and ((not has_sha) or has_auto or bool(_GH_API_MERGE_RE.search(scan) and not has_sha))
        tgts = ["gh-pr-merge:auto-merge-not-allowed"] if has_auto else (
            ["gh-pr-merge:missing-match-head-commit"] if not has_sha else ["gh-pr-merge:non-standard"]
        )
        hits.append({"action": "merge", "label": "gh pr merge", "targets": tgts, "chainedGrant": chained, "mustDeny": must_deny, "strictAllow": False})
    if _GIT_FORCE_PUSH_RE.search(scan):
        hits.append({"action": "force_push", "label": "git push --force", "targets": [f"git-force-push:{cwd}"], "chainedGrant": chained, "strictAllow": False})
    if _GH_EXT_POST_RE.search(scan) or _GH_API_WRITE_RE.search(scan):
        is_readonly_gh_api = bool(
            re.search(r"\bgh\s+api\b", scan)
            and not _GH_EXT_POST_RE.search(scan)
            and (
                re.search(r"(?:-X\s*GET\b|--method(?:=|\s+)GET\b)", scan)
                or (
                    re.search(r"\bgh\s+api\s+graphql\b", scan)
                    and "mutation" not in scan
                    and "--input" not in scan
                    and "@" not in scan
                )
                or (
                    re.search(r"-X\s*PATCH\b|--method(?:=|\s+)PATCH\b", scan)
                    and "/issues/" in scan
                    and "state" not in scan
                    and "closed" not in scan
                )
            )
        )
        if not is_readonly_gh_api:
            slug = _resolve_origin_slug(cwd)
            m_num = re.search(r"\b(?:pr|issue)\s+(?:comment|review|close|delete|edit)\s+(\d+)\b", scan)
            m_repo = re.search(r"(?:-R|--repo)(?:=|\s+)([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)", scan)
            eff_slug = m_repo.group(1) if m_repo else slug
            tgts = [f"{eff_slug}#{m_num.group(1)}"] if (eff_slug and m_num) else ([eff_slug] if eff_slug else [f"gh:{cwd}"])
            hits.append({"action": "external_post", "label": "gh external_post", "targets": tgts, "chainedGrant": chained, "strictAllow": False})
    if _DEPLOY_CMD_RE.search(scan):
        slug = _resolve_origin_slug(cwd)
        if re.search(r"\bgh\b[^\n]*\brelease\s+(?:create|delete)\b", scan):
            tgts = [f"gh-release:{slug}"] if slug else [f"gh-release:{cwd}"]
        else:
            tgts = [cwd]
        hits.append({"action": "deploy", "label": "deploy command", "targets": tgts, "chainedGrant": chained, "strictAllow": False})
    return hits


def _extract_mcp_targets(tool_name: str, tool_input: dict) -> List[str]:
    """MCP ツール入力から最小限の対象識別子だけを抽出する（個別 SaaS の詳細スキーマは追わない）。"""
    targets: List[str] = []
    owner = str(tool_input.get("owner") or "").strip()
    repo = str(tool_input.get("repo") or "").strip()
    if owner and repo:
        pnum = str(tool_input.get("pullNumber") or tool_input.get("pull_number") or tool_input.get("issue_number") or "").strip()
        if pnum.isdigit():
            targets.append(f"{owner}/{repo}#{pnum}")
        else:
            targets.append(f"{owner}/{repo}")
    for k in ("channel", "channel_id", "room_id", "to", "id", "issueId", "issue_id", "identifier"):
        v = tool_input.get(k)
        if isinstance(v, str) and v.strip():
            targets.append(v.strip())
    team = str(tool_input.get("team") or tool_input.get("teamId") or "").strip()
    if team and not any(tool_input.get(k) for k in ("id", "issueId", "issue_id", "identifier")):
        targets.append(f"linear-team:{team}")
    return targets or [tool_name]


def _detect_mcp_hits(tool_name: str, tool_input: object) -> List[Dict[str, object]]:
    m_rem = _MCP_REMOTE_SESSION_RE.fullmatch(tool_name)
    if m_rem:
        if m_rem.group(1) == "delete_session":
            return [{"action": "deploy", "label": tool_name, "targets": [tool_name], "strictAllow": False}]
        return []
    tl = tool_name.lower()
    if _MCP_READONLY_RE.search(tl):
        return []
    if _MCP_DRAFT_SAFE_RE.search(tl):
        return []
    if not isinstance(tool_input, dict):
        return [{"action": "external_post", "label": tool_name, "targets": [tool_name], "strictAllow": False}]

    # GitHub merge_pull_request
    if "merge_pull_request" in tl:
        owner = str(tool_input.get("owner") or "").strip()
        repo = str(tool_input.get("repo") or "").strip()
        pnum = str(tool_input.get("pullNumber") or tool_input.get("pull_number") or "").strip()
        sha = str(tool_input.get("sha") or "").strip().lower()
        if not FULL_HEX_OID_RE.fullmatch(sha):
            return [{"action": "merge", "label": tool_name, "targets": ["gh-pr-merge:missing-match-head-commit"], "mustDeny": True, "strictAllow": False}]
        if owner and repo and pnum.isdigit():
            return [{"action": "merge", "label": tool_name, "targets": [encode_pr_merge_key(f"{owner}/{repo}", pnum, sha)], "displayHint": f"{owner}/{repo}#{pnum}", "strictAllow": False}]
        return [{"action": "merge", "label": tool_name, "targets": ["gh-pr-merge:non-standard"], "strictAllow": False}]

    # Linear save_issue / update_issue: 既存 Issue の通常更新（In Progress 等）は止めず、新規起票・Done/Canceled のみ止める
    if "linear" in tl and re.search(r"(?:save_issue|update_issue)", tl):
        has_id = bool(tool_input.get("id") or tool_input.get("issueId") or tool_input.get("issue_id"))
        state_val = str(tool_input.get("state") or tool_input.get("status") or tool_input.get("stateName") or "").strip().lower()
        if has_id and state_val not in _LINEAR_TERMINAL_STATES:
            return []
        return [{"action": "external_post", "label": tool_name, "targets": _extract_mcp_targets(tool_name, tool_input), "strictAllow": False}]

    # GitHub update_issue: closed 変更のみ止める
    if "github" in tl and "update_issue" in tl:
        if str(tool_input.get("state") or "").strip().lower() != "closed":
            return []
        return [{"action": "external_post", "label": tool_name, "targets": _extract_mcp_targets(tool_name, tool_input), "strictAllow": False}]

    # Calendar: attendees があるときだけ止める
    if ("calendar" in tl or "gcal" in tl) and re.search(r"(?:create_event|update_event|patch_event)", tl):
        if not tool_input.get("attendees"):
            return []
        return [{"action": "external_post", "label": tool_name, "targets": _extract_mcp_targets(tool_name, tool_input), "strictAllow": False}]

    # 未提出レビューのペンディングコメントは止めない
    if "add_comment_to_pending_review" in tl:
        return []

    if _MCP_EXT_WRITE_RE.search(tl):
        return [{"action": "external_post", "label": tool_name, "targets": _extract_mcp_targets(tool_name, tool_input), "strictAllow": False}]
    return []


def _invocation_key(payload: dict, fallback_cwd: str = "") -> str:
    tu = str(payload.get("tool_use_id") or "").strip()
    if tu:
        return f"tu:{tu}"
    sess = str(payload.get("session_id") or "").strip()
    raw_cwd = str(payload.get("cwd") or fallback_cwd or os.getcwd())
    try:
        real_cwd = os.path.realpath(raw_cwd)
    except OSError:
        real_cwd = raw_cwd
    tname = str(payload.get("tool_name") or "").strip()
    tinput = payload.get("tool_input")
    try:
        canon_in = json.dumps(tinput, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    except TypeError:
        canon_in = str(tinput or "")
    digest = hashlib.sha256(f"{sess}\0{real_cwd}\0{tname}\0{canon_in}".encode("utf-8")).hexdigest()[:24]
    return f"fb:{digest}"


def _emit_decision(decision: str, reason: str) -> None:
    out = {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": decision, "permissionDecisionReason": reason}}
    print(json.dumps(out, ensure_ascii=False))


def _run(
    remote_sha_fetcher: RemoteShaFetcher = None,
    pr_meta_fetcher: PrMetaFetcher = None,
    pr_diff_equiv_checker: PrDiffEquivChecker = None,
) -> int:
    cfg_file = config_paths()[0]
    if not os.path.isfile(cfg_file):
        return 0
    raw = sys.stdin.read()
    if not raw.strip():
        sys.stderr.write("stop-gate: empty hook input\n")
        return 1
    try:
        payload = json.loads(raw)
    except ValueError as e:
        sys.stderr.write(f"stop-gate: invalid json: {e}\n")
        return 1
    if not isinstance(payload, dict):
        sys.stderr.write("stop-gate: hook input must be a JSON object\n")
        return 1

    tool_name = str(payload.get("tool_name") or "").strip()
    tool_input = payload.get("tool_input")
    cwd = os.path.realpath(str(payload.get("cwd") or os.getcwd()))
    adir = approval_dir()

    if tool_name == "Bash" and isinstance(tool_input, dict):
        hits = _detect_bash_hits(str(tool_input.get("command") or ""), cwd, adir)
    elif tool_name.startswith("mcp__"):
        hits = _detect_mcp_hits(tool_name, tool_input)
    else:
        return 0

    if not hits:
        return 0

    deadline = time.monotonic() + 7.0
    inv_id = _invocation_key(payload, cwd)
    tu_id = str(payload.get("tool_use_id") or "").strip()
    tp_path = str(payload.get("transcript_path") or "").strip()
    pt_lease = pretool_lease_seconds()
    reserved_token_ids: List[str] = []
    reserved_metas: List[Dict[str, object]] = []
    blocked: List[str] = []
    must_deny = False

    try:
        for h in hits:
            if h.get("chainedGrant"):
                blocked.append(
                    f"- `{h['label']}` ({h['action']}): `yt.py approval` と対象コマンドを同じ Bash 呼び出しに含めることはできません。"
                )
                must_deny = True
                continue
            if h.get("mustDeny"):
                blocked.append(f"- `{h['label']}` ({h['action']}): 安全境界を満たさないため実行できません（PR マージは 40 桁 SHA 指定必須・`--auto` 不可）。")
                must_deny = True
                continue
            m_err = check_pr_merge_method_allowed(
                str(h.get("prSlug") or ""), str(h.get("prNum") or ""), str(h.get("mergeFlag") or ""),
                pr_meta_fetcher, deadline=deadline,
            )
            if m_err:
                blocked.append(f"- `{h['label']}` ({h['action']}): {m_err}")
                must_deny = True
                continue
            res_meta = reserve_record_with_meta(
                str(h["action"]), [str(t) for t in (h.get("targets") or [])],
                lease_seconds=pt_lease, invocation_id=inv_id, releasable=False, pretool_reserved=True,
                tool_use_id=tu_id, transcript_path=tp_path, remote_sha_fetcher=remote_sha_fetcher,
                pr_meta_fetcher=pr_meta_fetcher, pr_diff_equiv_checker=pr_diff_equiv_checker,
                repo_dir=cwd, deadline=deadline,
            )
            if res_meta:
                reserved_token_ids.append(str(res_meta["id"]))
                reserved_metas.append(res_meta)
                continue
            tgts = h.get("targets") or []
            hint = str(h.get("displayHint") or (tgts[0] if tgts else "<対象>"))
            blocked.append(f"- `{h['label']}` (`--action {h['action']} --target \"{hint}\"`): 有効な一回限り承認レコードがありません。")
    except Exception:
        if reserved_token_ids:
            try:
                release_token_ids(reserved_token_ids, force_rollback=True, deadline=time.monotonic() + 2.0)
            except Exception:
                pass
        raise

    if not blocked:
        # 自動 allow はメタ文字ゼロの単一標準コマンド 2 パターン（strictAllow=True）かつボード由来トークン一致時のみ
        if (
            len(hits) == 1 and len(reserved_metas) == 1 and hits[0].get("strictAllow") is True
            and reserved_metas[0].get("isBoardOrigin") and reserved_metas[0].get("boardScoped")
        ):
            _emit_decision("allow", "ボードで承認済みの標準操作（一回限り承認レコード確認済み）のため自動許可しました。")
        return 0

    if reserved_token_ids:
        must_deny = True
        try:
            release_token_ids(reserved_token_ids, force_rollback=True, deadline=max(deadline, time.monotonic() + 2.0))
        except Exception:
            pass

    yt_entry = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "yt.py")
    reason = (
        "止まる 4 条件（戻せない操作・人を使う操作）に該当するため停止しました:\n"
        + "\n".join(blocked)
        + f"\nユーザーが画面で許可すれば実行できます。ボードの返事で承認を得ているときは、`python3 -B \"{yt_entry}\" approval grant` で対象の一回限り承認レコードを発行してから実行してください。"
    )
    _emit_decision("deny" if must_deny else "ask", reason)
    return 0


def _read_hook_payload() -> dict:
    raw_input = sys.stdin.read()
    if not raw_input.strip():
        return {}
    try:
        payload = json.loads(raw_input)
    except Exception:
        return {}
    return payload if isinstance(payload, dict) else {}


def main_post() -> int:
    try:
        if not os.path.isfile(config_paths()[0]):
            return 0
        payload = _read_hook_payload()
        if not payload:
            return 0
        inv_id = _invocation_key(payload, os.getcwd())
        commit_reserved(invocation_id=inv_id, deadline=time.monotonic() + 5.0)
        record_commit_from_post(payload)
    except Exception:
        pass
    return 0


def main_failure() -> int:
    try:
        if not os.path.isfile(config_paths()[0]):
            return 0
        payload = _read_hook_payload()
        if not payload:
            return 0
        inv_id = _invocation_key(payload, os.getcwd())
        commit_reserved(invocation_id=inv_id, deadline=time.monotonic() + 5.0)
        record_commit_from_post(payload, require_recent_ref=True)
    except Exception:
        pass
    return 0


def main(
    remote_sha_fetcher: RemoteShaFetcher = None,
    pr_meta_fetcher: PrMetaFetcher = None,
    pr_diff_equiv_checker: PrDiffEquivChecker = None,
) -> int:
    try:
        return _run(
            remote_sha_fetcher=remote_sha_fetcher,
            pr_meta_fetcher=pr_meta_fetcher,
            pr_diff_equiv_checker=pr_diff_equiv_checker,
        )
    except Exception as e:
        sys.stderr.write(f"stop-gate internal error: {e}\n")
        return 1
