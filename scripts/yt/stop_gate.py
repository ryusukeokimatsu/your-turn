#!/usr/bin/env python3
"""止まる 4 条件の決定論的ゲート（PreToolUse / PostToolUse / PostToolUseFailure）。
システム確認（ask）は出さず、信頼済み承認＋単一実行エンベロープ一致時は allow、それ以外はすべて deny で窓口・ボードへ集約する。"""
import hashlib, json, os, re, shlex, sys, time
from typing import Dict, List, Optional, Tuple

from yt.approval import (
    FULL_HEX_OID_RE, SLUG_ONLY_RE, PrDiffEquivChecker, PrMetaFetcher, RemoteShaFetcher, approval_dir,
    check_pr_merge_method_allowed, commit_reserved, encode_pr_merge_key, is_subsession_transcript,
    origin_push_slug_of_dir, pretool_lease_seconds, release_reserved, reserve_record_with_meta,
)
from yt.config import config_paths, personal_repos
from yt.stop_check import record_commit_from_post

_PR_REF_NUM_RE = re.compile(r"^\d+$")
_PR_URL_RE = re.compile(r"^https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/pull/(\d+)(?:/.*)?$", re.I)
_ISSUE_URL_RE = re.compile(r"^https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/issues/(\d+)(?:/.*)?$", re.I)
_GH_API_REPO_NUM_RE = re.compile(r"^(?:https://api\.github\.com/)?/?repos/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/(?:pulls|issues)/(\d+)(?:/.*)?$", re.I)
_GH_API_REPO_RE = re.compile(r"^(?:https://api\.github\.com/)?/?repos/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)(?:/.*)?$", re.I)
_ENV_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
_HEREDOC_RE = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]+)'|\"([^\"\n]+)\"|\\([A-Za-z0-9_.-]+)|([A-Za-z0-9_.-]+))([^\n]*)\n(.*?)\n[ \t]*(?:\2|\3|\4|\5)(?=\n|$)", re.S)
_SHELL_NAMES = {"sh", "bash", "zsh", "dash", "ksh"}
_GH_VAL_FLAGS = {"-b", "--body", "-F", "--body-file", "-t", "--title", "-m", "--message", "-l", "--label", "-a", "--assignee", "-r", "--reviewer"}
_WRAPPER_VAL_FLAGS = {
    "env": {"-u", "--unset", "-C", "--chdir", "-S"}, "timeout": {"-k", "--kill-after", "-s", "--signal"}, "nice": {"-n", "--adjustment"},
    "sudo": {"-u", "--user", "-g", "--group", "-C", "-D", "-h", "-p", "-r", "-t", "-T", "-U"},
    "xargs": {"-n", "-L", "-P", "-s", "-I", "-J", "-a", "-d", "-E", "--max-args", "--max-procs", "--arg-file"},
}
_DEPLOY_SUBCMDS = {
    "terraform": {"apply", "destroy"}, "tofu": {"apply", "destroy"}, "kubectl": {"apply", "delete", "patch"},
    "helm": {"upgrade", "install", "uninstall"}, "fly": {"deploy"}, "flyctl": {"deploy"}, "cdk": {"deploy"},
    "serverless": {"deploy"}, "sls": {"deploy"}, "wrangler": {"deploy", "publish"}, "pulumi": {"up", "destroy"},
    "aws": {"deploy", "update-service", "update-function-code", "create-deployment", "start-deployment", "start-job"},
}
_DEPLOY_VAL_FLAGS = {"-n", "--namespace", "--context", "--kubeconfig", "--cluster", "--user", "-s", "--server", "-C", "-chdir", "--profile", "--region", "--endpoint-url"}
_TASK_RUNNERS = {"make", "mise", "just", "task", "npm", "pnpm", "yarn", "bun"}
_MCP_READONLY_RE = re.compile(r"(?:^|__)(?:get|list|search|read|fetch|view|find|check|query|describe|show|inspect)_|(?:^|__)read_db$|(?:^|__)write_db$", re.I)
_MCP_DRAFT_SAFE_RE = re.compile(r"(?:(?:^|__)(?:create|save|update|make|new)_draft$|_send_message_draft$)", re.I)
_MCP_REMOTE_SESSION_RE = re.compile(r"^mcp__(?:claude-code-remote|claude_code_remote)__([a-z0-9_]+)$")
_MCP_EXT_WRITE_RE = re.compile(r"(?:send|post|reply|comment|create_issue|delete_issue|delete_session|create_pull_request_review|pull_request_review_write|forward_message|schedule_message)", re.I)
_LINEAR_TERMINAL_STATES = {"done", "canceled", "cancelled", "completed", "duplicate", "wontfix", "won't fix"}


def _resolve_origin_slug(repo_dir: str) -> str:
    return origin_push_slug_of_dir(repo_dir) if (repo_dir and os.path.isdir(repo_dir)) else ""


def _has_chained_approval_grant(cmd: str, adir: str) -> bool:
    return bool(re.search(r"(?:yt(?:\.py)?|approval\.py)[\"']?\s+(?:approval|grant)\b", cmd) or (adir and adir in cmd))


def _scan_sub_end(text: str, start: int, opener: str) -> int:
    n = len(text)
    if opener == "`":
        j = start + 1
        while j < n and text[j] != "`":
            j += 2 if (text[j] == "\\" and j + 1 < n) else 1
        return j
    depth, j, in_s, in_d, esc = 1, start + 2, False, False, False
    while j < n and depth > 0:
        c = text[j]
        if esc or in_s:
            esc, in_s = False, (in_s and c != "'")
        elif c in ("\\", '"') or (c == "'" and not in_d):
            esc, in_s, in_d = (c == "\\"), (c == "'" and not in_d), (not in_d if c == '"' else in_d)
        elif not in_d and c in ("(", ")"):
            depth += 1 if c == "(" else -1
            if depth == 0:
                return j
        j += 1
    return n


def _extract_cmd_subs(text: str) -> List[str]:
    subs, i, n, in_s, esc = [], 0, len(text), False, False
    while i < n:
        c = text[i]
        if esc or in_s:
            esc, in_s = False, (in_s and c != "'"); i += 1
        elif c in ("\\", "'"):
            esc, in_s = (c == "\\"), (c == "'"); i += 1
        elif c == "`" or (c == "$" and i + 1 < n and text[i + 1] == "(" and not (i + 2 < n and text[i + 2] == "(")):
            op = "`" if c == "`" else "$("
            end = _scan_sub_end(text, i, op)
            subs.append(text[i + len(op) : end]); i = end + 1
        else:
            i += 1
    return subs


def _split_shell(cmd: str, ext_hdocs: Optional[List[Tuple[str, bool, bool]]] = None) -> Tuple[List[Tuple[List[str], str, bool, bool, List[Tuple[str, bool, bool]]]], List[str], bool, List[Tuple[str, bool, bool]]]:
    hdocs: List[Tuple[str, bool, bool]] = ext_hdocs if ext_hdocs is not None else []
    cmd_subs: List[str] = []

    def _hd_repl(m: re.Match) -> str:
        is_q, is_sq, body = bool(m.group(2) or m.group(3) or m.group(4)), bool(m.group(2)), m.group(7)
        if not is_q and ("$(" in body or "`" in body):
            cmd_subs.extend(_extract_cmd_subs(body))
        hdocs.append((body, is_q, is_sq))
        return f" __YT_HD_{len(hdocs) - 1}__ " + (m.group(6) or "")

    work = _HEREDOC_RE.sub(_hd_repl, cmd)
    segs_raw: List[Tuple[str, str, bool, bool]] = []
    buf: List[str] = []
    sep_before = ""
    has_redir = has_sub = in_s = ansi_s = in_d = esc = malformed = False
    i, n = 0, len(work)

    def _push(next_sep: str) -> None:
        nonlocal buf, sep_before, has_redir, has_sub
        s = "".join(buf).strip()
        if s or has_redir or has_sub:
            segs_raw.append((s, sep_before, has_redir, has_sub))
        buf, sep_before, has_redir, has_sub = [], next_sep, False, False

    while i < n:
        ch = work[i]
        if esc:
            buf.append(ch); esc = False; i += 1; continue
        if in_s:
            if ansi_s and ch == "\\":
                if i + 1 < n and work[i + 1] == "'":
                    buf.extend(["'", '"', "'", '"', "'"]); i += 2; continue
                esc = True; buf.append(ch); i += 1; continue
            buf.append(ch); in_s = ch != "'"
            if not in_s:
                ansi_s = False
            i += 1; continue
        if in_d:
            if ch == "\\":
                if i + 1 < n and work[i + 1] == "\n":
                    i += 2; continue
                esc = True; buf.append(ch); i += 1; continue
            if ch == '"':
                in_d = False; buf.append(ch); i += 1; continue
            if ch == "`" or (ch == "$" and i + 1 < n and work[i + 1] == "(" and not (i + 2 < n and work[i + 2] == "(")):
                op = "`" if ch == "`" else "$("
                has_sub, end = True, _scan_sub_end(work, i, op)
                cmd_subs.append(work[i + len(op) : end]); buf.append("__SUB__"); i = end + 1; continue
            buf.append(ch); i += 1; continue

        if ch == "\\":
            if i + 1 < n and work[i + 1] == "\n":
                i += 2; continue
            if i + 2 < n and work[i + 1 : i + 3] == "\r\n":
                i += 3; continue
            esc = True; buf.append(ch); i += 1; continue
        if ch == "'":
            if buf and buf[-1] == "$" and (len(buf) == 1 or buf[-2] in " \t"):
                buf.pop(); ansi_s = True
            in_s = True; buf.append(ch); i += 1; continue
        if ch == '"':
            in_d = True; buf.append(ch); i += 1; continue
        if ch == "`" or (ch == "$" and i + 1 < n and work[i + 1] == "(" and not (i + 2 < n and work[i + 2] == "(")):
            op = "`" if ch == "`" else "$("
            has_sub, end = True, _scan_sub_end(work, i, op)
            cmd_subs.append(work[i + len(op) : end]); buf.append(" __SUB__ "); i = end + 1; continue
        if ch in ("<", ">") or (ch == "&" and i + 1 < n and work[i + 1] == ">"):
            has_redir = True
            if buf and buf[-1].isdigit() and (len(buf) == 1 or buf[-2] in " \t"):
                buf.pop()
            if ch == "<" and i + 1 < n and work[i + 1] == "<" and not (i + 2 < n and work[i + 2] == "<"):
                malformed = True; i += 2; continue
            is_hstr = i + 2 < n and work[i : i + 3] == "<<<"
            i += 3 if (is_hstr or (i + 2 < n and work[i : i + 3] == "&>>")) else (2 if (i + 1 < n and work[i + 1] in (ch, "&", ">")) else 1)
            while i < n and work[i] in (" ", "\t"):
                i += 1
            op_s, rq = i, ""
            while i < n and (rq or work[i] not in " \t\r\n;|&()<>"):
                if work[i] == "\\" and i + 1 < n and rq != "'":
                    i += 2; continue
                if rq != "'" and (work[i] == "`" or (work[i] == "$" and i + 1 < n and work[i + 1] == "(" and not (i + 2 < n and work[i + 2] == "("))):
                    op = "`" if work[i] == "`" else "$("
                    has_sub, end = True, _scan_sub_end(work, i, op)
                    cmd_subs.append(work[i + len(op) : end]); i = end + 1; continue
                if rq:
                    rq = "" if work[i] == rq else rq
                elif work[i] in ("'", '"'):
                    rq = work[i]
                i += 1
            if is_hstr and i > op_s:
                rhs = work[op_s:i]
                try: hs_b = rhs[2:-1].replace("\\n", "\n").replace("\\'", "'") if (rhs.startswith("$'") and rhs.endswith("'")) else " ".join(shlex.split(rhs))
                except ValueError: malformed, hs_b = True, rhs
                hdocs.append((hs_b, False, False)); buf.append(f" __YT_HD_{len(hdocs) - 1}__ "); continue
            buf.append(" "); continue
        if ch in ("\n", ";", "(", ")"):
            _push(ch); i += 1; continue
        if ch in ("|", "&"):
            sep = ch * 2 if (i + 1 < n and work[i + 1] == ch) else ch
            malformed = malformed or (sep == "&")
            _push(sep); i += len(sep); continue
        buf.append(ch); i += 1

    malformed = malformed or in_s or in_d or esc
    _push("")
    parsed: List[Tuple[List[str], str, bool, bool, List[Tuple[str, bool, bool]]]] = []
    for s_txt, sb, hr, hs in segs_raw:
        try:
            raw_toks = shlex.split(s_txt) if s_txt else []
        except ValueError:
            malformed, raw_toks = True, s_txt.split()
        argv, seg_hds = [], []
        for t in raw_toks:
            m_hd = re.fullmatch(r"__YT_HD_(\d+)__", t)
            (seg_hds.append(hdocs[int(m_hd.group(1))]) if (m_hd and int(m_hd.group(1)) < len(hdocs)) else argv.append(t))
        parsed.append((argv, sb, hr, hs, seg_hds))
    return parsed, cmd_subs, malformed, hdocs


def _unwrap_argv(argv: List[str]) -> Tuple[List[str], bool, bool]:
    i, n, had_prefix = 0, len(argv), False
    while i < n:
        if _ENV_ASSIGN_RE.match(argv[i]) or argv[i] in ("then", "do", "else", "elif", "if", "while", "until", "!", "{", "}"):
            had_prefix, i = True, i + 1; continue
        prog = os.path.basename(argv[i])
        if prog in ("nohup", "exec", "time", "command"):
            had_prefix, i = True, i + 1
            while i < n and argv[i].startswith("-"):
                if prog == "command" and ("v" in argv[i][1:] or "V" in argv[i][1:]):
                    return [], had_prefix, True
                i += 1
            continue
        if prog in _WRAPPER_VAL_FLAGS:
            had_prefix, vflags, i = True, _WRAPPER_VAL_FLAGS[prog], i + 1
            while i < n:
                t = argv[i]
                if (prog == "env" and _ENV_ASSIGN_RE.match(t)) or (t.startswith("-") and t != "--" and t not in vflags):
                    i += 1
                elif t in ("--",) or t in vflags:
                    i += 1 if t == "--" else 2
                    if t == "--":
                        break
                else:
                    break
            i += 1 if (prog == "timeout" and i < n) else 0
            continue
        break
    return argv[i:], had_prefix, False


def _norm_repo_arg(raw: str) -> str:
    c = raw.strip().rstrip("/")
    m_url = None if SLUG_ONLY_RE.fullmatch(c) else re.match(r"^https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?$", c, re.I)
    return c.lower() if SLUG_ONLY_RE.fullmatch(c) else (m_url.group(1).lower() if m_url else "")


def _is_personal_issue_memo(cmd_toks: List[str]) -> bool:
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
        t in ("-w", "--web", "-R", "--repo") or t.startswith(("--web=", "--repo=", "-R"))
        or bool(_ISSUE_URL_RE.fullmatch(t.strip()) and cmd_toks[ri + 1 + idx - 1] not in ("-b", "--body", "-t", "--title"))
        for idx, t in enumerate(rem)
    )


def _read_body_file(arg: str, cwd: str, hds: List[Tuple[str, bool, bool]]) -> Optional[str]:
    if arg == "-":
        return hds[0][0] if (len(hds) == 1 and hds[0][2]) else None
    p = os.path.expanduser(arg)
    fp = p if os.path.isabs(p) else os.path.join(cwd, p)
    try:
        return open(fp, encoding="utf-8").read() if (os.path.isfile(fp) and os.path.getsize(fp) <= 262144) else None
    except OSError:
        return None


def _classify_gh(toks: List[str], eff_cwd: str, single_clean: bool, chained: bool, hds: Optional[List[Tuple[str, bool, bool]]] = None) -> Optional[Dict[str, object]]:
    if single_clean and not chained and _is_personal_issue_memo(toks):
        return None
    repos, rest, has_web, i = [], [], False, 1
    while i < len(toks):
        t = toks[i]
        if t in ("-R", "--repo") and i + 1 < len(toks):
            repos.append(toks[i + 1].strip()); i += 2
        elif t.startswith("--repo="):
            repos.append(t.split("=", 1)[1].strip()); i += 1
        elif len(t) > 2 and t.startswith("-R") and not t.startswith("--"):
            repos.append(t[2:].strip()); i += 1
        elif t in ("-H", "--hostname") and i + 1 < len(toks):
            i += 2
        elif t in _GH_VAL_FLAGS and rest[:1] in (["pr"], ["issue"]) and i + 1 < len(toks):
            rest.extend([t, toks[i + 1]]); i += 2
        else:
            has_web = has_web or t in ("-w", "--web") or t.startswith("--web=")
            rest.append(t); i += 1
    if not rest:
        return None
    norm_repos = {_norm_repo_arg(r) for r in repos}
    repo_conflict = len(norm_repos) > 1 or ("" in norm_repos)
    explicit_slug = next(iter(norm_repos)) if (len(norm_repos) == 1 and not repo_conflict) else ""
    eff_slug = explicit_slug or _resolve_origin_slug(eff_cwd)
    cat, sub = rest[0], (rest[1] if len(rest) >= 2 else "")

    if cat == "pr" and sub == "merge":
        merge_flag = sha = num = url_slug = ""
        has_auto = unknown_flag = False
        j = 2
        while j < len(rest):
            t = rest[j]
            if t in ("--squash", "--merge", "--rebase"):
                unknown_flag, merge_flag, j = (unknown_flag or bool(merge_flag and merge_flag != t)), t, j + 1
            elif t in ("--delete-branch", "-d", "--auto"):
                has_auto, j = (has_auto or t == "--auto"), j + 1
            elif t == "--match-head-commit" and j + 1 < len(rest):
                sha, j = rest[j + 1].strip().lower(), j + 2
            elif t.startswith("--match-head-commit="):
                sha, j = t.split("=", 1)[1].strip().lower(), j + 1
            elif t.startswith("-"):
                unknown_flag, j = True, j + 1
            else:
                unknown_flag, m_u = (unknown_flag or bool(num)), _PR_URL_RE.fullmatch(t)
                if m_u:
                    url_slug, num = m_u.group(1).lower(), m_u.group(2)
                elif _PR_REF_NUM_RE.fullmatch(t):
                    num = t
                else:
                    unknown_flag = True
                j += 1
        repo_conflict = repo_conflict or bool(url_slug and explicit_slug and url_slug != explicit_slug)
        final_slug = url_slug or eff_slug
        if has_auto or not num or not FULL_HEX_OID_RE.fullmatch(sha):
            tgt_err = "gh-pr-merge:auto-merge-not-allowed" if has_auto else ("gh-pr-merge-current:missing-number" if not num else "gh-pr-merge:missing-match-head-commit")
            return {"action": "merge", "label": "gh pr merge", "targets": [tgt_err], "mustDeny": True, "strictAllow": False}
        if not final_slug or repo_conflict or unknown_flag or has_web:
            return {"action": "merge", "label": "gh pr merge", "targets": ["gh-pr-merge:non-standard"], "strictAllow": False}
        return {"action": "merge", "label": f"gh pr merge {final_slug}#{num}", "targets": [encode_pr_merge_key(final_slug, num, sha)], "displayHint": f"{final_slug}#{num}", "prSlug": final_slug, "prNum": num, "mergeFlag": merge_flag, "strictAllow": single_clean}

    if (cat == "pr" and sub in ("comment", "review", "close", "edit")) or (cat == "issue" and sub in ("create", "comment", "edit", "close", "delete")):
        if cat == "pr" and sub == "edit" and not any(a == "--add-reviewer" or a.startswith("--add-reviewer=") for a in rest[2:]):
            return None
        num, url_slug, k = "", "", 2
        parts: List[str] = []
        body_bad = is_approve = is_req_chg = unk_flag = False
        reviewers: List[str] = []
        seg_hds = hds or []
        while k < len(rest):
            a = rest[k]
            if (a in ("-b", "--body", "-t", "--title", "-m", "--message") or (sub == "close" and a in ("-c", "--comment"))) and k + 1 < len(rest):
                parts.append(("T:" if a in ("-t", "--title") else "B:") + rest[k + 1]); k += 2; continue
            if a.startswith(("--body=", "--title=", "--message=")) or (sub == "close" and a.startswith("--comment=")):
                parts.append(("T:" if a.startswith("--title=") else "B:") + a.split("=", 1)[1]); k += 1; continue
            if a in ("-F", "--body-file") and k + 1 < len(rest):
                bf = _read_body_file(rest[k + 1], eff_cwd, seg_hds)
                (parts.append("B:" + bf) if bf is not None else None); body_bad = body_bad or (bf is None); k += 2; continue
            if a.startswith("--body-file="):
                bf = _read_body_file(a.split("=", 1)[1], eff_cwd, seg_hds)
                (parts.append("B:" + bf) if bf is not None else None); body_bad = body_bad or (bf is None); k += 1; continue
            if cat == "pr" and sub == "edit" and a == "--add-reviewer" and k + 1 < len(rest):
                reviewers.append(rest[k + 1]); k += 2; continue
            if cat == "pr" and sub == "edit" and a.startswith("--add-reviewer="):
                reviewers.append(a.split("=", 1)[1]); k += 1; continue
            if cat == "pr" and sub == "review" and a in ("--approve", "-a", "--request-changes", "-r", "--comment", "-c"):
                is_approve, is_req_chg = is_approve or (a in ("--approve", "-a")), is_req_chg or (a in ("--request-changes", "-r")); k += 1; continue
            if a in _GH_VAL_FLAGS:
                k += 2; continue
            m_p = (_PR_URL_RE if cat == "pr" else _ISSUE_URL_RE).fullmatch(a)
            if m_p:
                url_slug, num = m_p.group(1).lower(), m_p.group(2); k += 1; continue
            if a.startswith("-") and (len(a) > 2 and a[1] in "btmcFar" or sub == "close"):
                unk_flag = True
            elif not a.startswith("-") and _PR_REF_NUM_RE.fullmatch(a) and not num:
                num = a
            k += 1
        repo_conflict = repo_conflict or bool(url_slug and explicit_slug and url_slug != explicit_slug)
        final_slug = url_slug or eff_slug
        tgt = (final_slug or f"gh:{eff_cwd}") if sub == "create" else (f"{final_slug}#{num}" if (final_slug and num) else (final_slug or f"gh:{eff_cwd}"))
        strict_ok = bool(single_clean and final_slug and (sub == "create" or num) and not repo_conflict and not has_web and not unk_flag)
        if cat == "issue" and sub == "delete":
            return {"action": "deploy", "label": "gh issue delete", "targets": [tgt], "displayHint": tgt, "strictAllow": strict_ok}
        p_kind = "close" if sub == "close" else ("reviewer" if (cat == "pr" and sub == "edit") else ("approve" if is_approve else ("request_changes" if is_req_chg else "post")))
        p_parts: Optional[List[str]] = None if body_bad else (reviewers if p_kind == "reviewer" else parts)
        return {"action": "external_post", "label": f"gh {cat} {sub}", "targets": [tgt], "displayHint": tgt, "postKind": p_kind, "postParts": p_parts, "strictAllow": strict_ok}

    if cat == "release" and sub in ("create", "delete"):
        tgt = f"gh-release:{eff_slug or eff_cwd}"
        return {"action": "deploy", "label": f"gh release {sub}", "targets": [tgt], "displayHint": tgt, "strictAllow": bool(single_clean and eff_slug and not repo_conflict and not has_web)}

    if cat == "api":
        method = ep = ""
        has_field = has_input = False
        joined, j = " ".join(rest[1:]), 1
        while j < len(rest):
            t = rest[j]
            if t in ("-X", "--method") and j + 1 < len(rest):
                method = rest[j + 1].strip().upper(); j += 2
            elif t.startswith("--method=") or (len(t) > 2 and t.startswith("-X")):
                method = (t.split("=", 1)[1] if t.startswith("--") else t[2:]).strip().upper(); j += 1
            elif t in ("-f", "-F", "--field", "--raw-field") and j + 1 < len(rest):
                has_field = True; j += 2
            elif t.startswith(("-f", "-F", "--field=", "--raw-field=")):
                has_field = True; j += 1
            elif t == "--input" or t.startswith("--input="):
                has_input = True; j += 2 if t == "--input" else 1
            elif t in ("-H", "--header", "-q", "--jq", "-t", "--template", "--cache") and j + 1 < len(rest):
                j += 2
            else:
                if not t.startswith("-") and not ep:
                    ep = t
                j += 1
        if re.search(r"/pulls/\d+/merge\b", ep) or re.search(r"\b(?:mergePullRequest|enablePullRequestAutoMerge|enqueuePullRequest)\b", joined):
            return {"action": "merge", "label": "gh api merge", "targets": ["gh-pr-merge:missing-match-head-commit"], "mustDeny": True, "strictAllow": False}
        if not (method in ("POST", "PUT", "PATCH", "DELETE") or (method != "GET" and (has_field or has_input))):
            return None
        if (ep == "graphql" and "mutation" not in joined and not has_input and "@" not in joined) or (
            method == "PATCH" and re.search(r"(?:^|/)issues/\d+$", ep) and "state" not in joined and "closed" not in joined
        ):
            return None
        m_rn = _GH_API_REPO_NUM_RE.match(ep)
        m_ro = _GH_API_REPO_RE.match(ep) if not m_rn else None
        tgt = f"{m_rn.group(1).lower()}#{m_rn.group(2)}" if m_rn else (m_ro.group(1).lower() if m_ro else (eff_slug or f"gh:{eff_cwd}"))
        strict_ok = bool(single_clean and not repo_conflict and (m_rn or m_ro or (eff_slug and ep == "graphql")))
        api_kind = "close" if ("state" in joined and "closed" in joined) else "opaque"
        return {"action": "external_post", "label": "gh api", "targets": [tgt], "displayHint": tgt, "postKind": api_kind, "postParts": None, "strictAllow": strict_ok}
    return None


def _classify_git(toks: List[str], eff_cwd: str, single_clean: bool) -> Optional[Dict[str, object]]:
    repo_dir, had_other_global, i = eff_cwd, False, 1
    while i < len(toks) and toks[i].startswith("-"):
        opt = toks[i]
        if opt == "-C" and i + 1 < len(toks):
            repo_dir, i = os.path.realpath(os.path.join(eff_cwd, toks[i + 1])), i + 2
        else:
            had_other_global, i = True, i + (2 if (opt in ("-c", "--git-dir", "--work-tree", "--namespace", "--super-prefix") and i + 1 < len(toks)) else 1)
    if i >= len(toks) or toks[i] != "push":
        return None
    has_force, only_fwl, pos = False, True, []
    for t in toks[i + 1 :]:
        if t == "--force-with-lease":
            has_force = True
        elif t in ("--force", "--force-if-includes") or t.startswith(("--force-with-lease=", "--force-if-includes=")) or (t.startswith("-") and not t.startswith("--") and "f" in t[1:]):
            has_force, only_fwl = True, False
        elif t.startswith("-"):
            only_fwl = False
        else:
            has_force, only_fwl = (has_force or t.startswith("+")), (only_fwl and not t.startswith("+"))
            pos.append(t)
    if not has_force:
        return None
    if single_clean and not had_other_global and only_fwl and len(pos) == 2 and pos[0] == "origin":
        br = pos[1]
        if br and br not in ("HEAD", "@") and not br.startswith(("+", "-")) and ":" not in br and "@" not in br:
            slug = _resolve_origin_slug(repo_dir)
            tgts = ([f"{slug}@{br}"] if slug else []) + ([f"{os.path.realpath(repo_dir)}@{br}"] if repo_dir else [])
            if tgts:
                return {"action": "force_push", "label": f"git push --force-with-lease origin {br}", "targets": tgts, "displayHint": tgts[0], "strictAllow": True}
    return {"action": "force_push", "label": "git push --force", "targets": [f"git-force-push:{repo_dir}"], "strictAllow": False}


def _is_deploy_argv(argv0: str, prog: str, args: List[str]) -> bool:
    pos, i = [], 0
    while i < len(args):
        if args[i] in _DEPLOY_VAL_FLAGS:
            i += 2; continue
        (pos.append(args[i]) if not args[i].startswith("-") else None); i += 1
    if prog in _DEPLOY_SUBCMDS:
        if prog == "aws":
            return (len(pos) >= 2 and pos[1] in _DEPLOY_SUBCMDS["aws"]) or (bool(pos) and pos[0] in _DEPLOY_SUBCMDS["aws"])
        return (prog == "kubectl" and pos[:2] == ["rollout", "restart"]) or (bool(pos) and pos[0] in _DEPLOY_SUBCMDS[prog])
    if prog == "vercel":
        return (not pos) or pos[0] == "deploy" or any(a in ("--prod", "--production") for a in args)
    if prog == "gcloud":
        return len(pos) >= 2 and pos[0] in ("run", "app") and pos[1] == "deploy"
    if (prog in ("npm", "cargo") and pos[:1] == ["publish"] and "--dry-run" not in args) or ("/" in argv0 and re.match(r"^deploy(?:[._-]|$)", prog, re.I)):
        return True
    if prog in _TASK_RUNNERS and "--dry-run" not in args and "-n" not in args:
        cand = pos[1] if (len(pos) >= 2 and pos[0] == "run") else (pos[0] if pos else "")
        return bool(cand and re.search(r"(?:^|[:._-])deploy(?:$|[:._-])", cand, re.I))
    return False


def _detect_bash_hits(cmd: str, cwd: str, adir: str, depth: int = 0, ext_hdocs: Optional[List[Tuple[str, bool, bool]]] = None) -> List[Dict[str, object]]:
    if not cmd or not cmd.strip():
        return []
    if depth > 4:
        return [{"action": "deploy", "label": "nested-shell", "targets": ["shell:max-depth"], "mustDeny": True, "strictAllow": False}]
    chained = _has_chained_approval_grant(cmd, adir) if depth == 0 else False
    segs, cmd_subs, malformed, hdocs = _split_shell(cmd, ext_hdocs)
    non_empty = [s for s in segs if s[0] or s[2] or s[3] or s[4]]
    main_idx = -1
    if depth == 0 and not malformed and not cmd_subs:
        if len(non_empty) == 1:
            main_idx = 0
        elif len(non_empty) == 2 and non_empty[0][0][:1] == ["cd"] and len(non_empty[0][0]) == 2 and not non_empty[0][2] and not non_empty[0][3] and not non_empty[0][4] and non_empty[1][1] == "&&":
            main_idx = 1
        if main_idx >= 0:
            _, _, hr, hs, hds = non_empty[main_idx]
            if hr or hs or len(hds) > 1 or (hds and not hds[0][2]):
                main_idx = -1

    hits: List[Dict[str, object]] = []
    cur_cwd = cwd
    for idx, (raw_argv, _, _, hs, hds) in enumerate(non_empty):
        if raw_argv[:1] == ["cd"] and len(raw_argv) == 2 and not hs:
            if idx + 1 < len(non_empty) and non_empty[idx + 1][1] == "&&":
                d = os.path.expanduser(raw_argv[1])
                cur_cwd = os.path.realpath(d if os.path.isabs(d) else os.path.join(cur_cwd, d))
            continue
        argv, had_prefix, short_circuit = _unwrap_argv(raw_argv)
        if short_circuit or not argv:
            continue
        argv0, prog, args = argv[0], os.path.basename(argv[0]), argv[1:]
        single_clean = bool(idx == main_idx and not had_prefix)
        if prog in _SHELL_NAMES or prog == "eval":
            nested: List[str] = [" ".join(args)] if prog == "eval" else [hb for hb, _, _ in hds]
            has_c = False
            if prog in _SHELL_NAMES:
                for ai, a in enumerate(args):
                    if (a == "-c" or (a.startswith("-") and not a.startswith("--") and "c" in a[1:])) and ai + 1 < len(args):
                        nested.insert(0, args[ai + 1]); has_c = True; break
                if not has_c:
                    s_pos = [a for a in args if not a.startswith("-")]
                    if s_pos and _is_deploy_argv(s_pos[0], os.path.basename(s_pos[0]), s_pos[1:]):
                        slug = _resolve_origin_slug(cur_cwd)
                        hits.append({"action": "deploy", "label": f"{prog} {s_pos[0]}", "targets": [slug, cur_cwd] if slug else [cur_cwd], "displayHint": slug or cur_cwd, "chainedGrant": chained, "strictAllow": bool(single_clean and not hds)})
            for nc in nested:
                for sh_hit in _detect_bash_hits(nc, cur_cwd, adir, depth + 1):
                    hits.append(dict(sh_hit, strictAllow=False, chainedGrant=bool(sh_hit.get("chainedGrant") or chained)))
            continue
        h = _classify_gh(argv, cur_cwd, single_clean, chained, hds) if prog == "gh" else (_classify_git(argv, cur_cwd, single_clean) if prog == "git" else None)
        if h is not None:
            h["chainedGrant"] = chained
            hits.append(h)
        elif _is_deploy_argv(argv0, prog, args):
            slug = _resolve_origin_slug(cur_cwd)
            hits.append({"action": "deploy", "label": f"{prog} deploy", "targets": [slug, cur_cwd] if slug else [cur_cwd], "displayHint": slug or cur_cwd, "chainedGrant": chained, "strictAllow": single_clean})

    for sub_cmd in cmd_subs:
        for sh_hit in _detect_bash_hits(sub_cmd, cur_cwd, adir, depth + 1, hdocs):
            hits.append(dict(sh_hit, strictAllow=False, chainedGrant=bool(sh_hit.get("chainedGrant") or chained)))
    return hits


def _extract_mcp_targets(tool_name: str, tool_input: dict) -> Tuple[List[str], bool]:
    owner, repo = str(tool_input.get("owner") or "").strip(), str(tool_input.get("repo") or "").strip()
    pnum = str(tool_input.get("pullNumber") or tool_input.get("pull_number") or tool_input.get("issue_number") or "").strip()
    targets: List[str] = [f"{owner}/{repo}#{pnum}" if pnum.isdigit() else f"{owner}/{repo}"] if (owner and repo) else []
    targets.extend(str(tool_input[k]).strip() for k in ("channel", "channel_id", "room_id", "to", "id", "issueId", "issue_id", "identifier", "session_id") if isinstance(tool_input.get(k), str) and str(tool_input[k]).strip())
    team = str(tool_input.get("team") or tool_input.get("teamId") or "").strip()
    if team and not any(tool_input.get(k) for k in ("id", "issueId", "issue_id", "identifier")):
        targets.append(f"linear-team:{team}")
    return (targets, True) if targets else ([tool_name], False)


def _detect_mcp_hits(tool_name: str, tool_input: object) -> List[Dict[str, object]]:
    m_rem = _MCP_REMOTE_SESSION_RE.fullmatch(tool_name)
    if m_rem:
        tgts, concrete = _extract_mcp_targets(tool_name, tool_input if isinstance(tool_input, dict) else {})
        return [] if m_rem.group(1) != "delete_session" else [{"action": "deploy", "label": tool_name, "targets": tgts, "strictAllow": concrete}]
    tl = tool_name.lower()
    if _MCP_READONLY_RE.search(tl) or _MCP_DRAFT_SAFE_RE.search(tl) or "add_comment_to_pending_review" in tl:
        return []
    if not isinstance(tool_input, dict):
        return [{"action": "external_post", "label": tool_name, "targets": [tool_name], "strictAllow": False}]
    if "merge_pull_request" in tl:
        owner, repo = str(tool_input.get("owner") or "").strip(), str(tool_input.get("repo") or "").strip()
        pnum, sha = str(tool_input.get("pullNumber") or tool_input.get("pull_number") or "").strip(), str(tool_input.get("sha") or "").strip().lower()
        if not FULL_HEX_OID_RE.fullmatch(sha):
            return [{"action": "merge", "label": tool_name, "targets": ["gh-pr-merge:missing-match-head-commit"], "mustDeny": True, "strictAllow": False}]
        return [{"action": "merge", "label": tool_name, "targets": [encode_pr_merge_key(f"{owner}/{repo}", pnum, sha)], "displayHint": f"{owner}/{repo}#{pnum}", "strictAllow": True}] if (owner and repo and pnum.isdigit()) else [{"action": "merge", "label": tool_name, "targets": ["gh-pr-merge:non-standard"], "strictAllow": False}]
    if "linear" in tl and re.search(r"(?:save_issue|update_issue)", tl):
        has_id = bool(tool_input.get("id") or tool_input.get("issueId") or tool_input.get("issue_id"))
        st_l = str(tool_input.get("state") or tool_input.get("status") or tool_input.get("stateName") or "").strip().lower()
        need_ext, m_kind = not (has_id and st_l not in _LINEAR_TERMINAL_STATES), ("close" if (has_id and st_l in _LINEAR_TERMINAL_STATES) else "post")
    elif "github" in tl and "update_issue" in tl:
        need_ext, m_kind = (str(tool_input.get("state") or "").strip().lower() == "closed"), "close"
    elif ("calendar" in tl or "gcal" in tl) and re.search(r"(?:create_event|update_event|patch_event)", tl):
        need_ext, m_kind = bool(tool_input.get("attendees")), "post"
    else:
        ev_u = str(tool_input.get("event") or "").strip().upper()
        need_ext, m_kind = bool(_MCP_EXT_WRITE_RE.search(tl)), ("approve" if ("review" in tl and ev_u == "APPROVE") else "post")
    if not need_ext:
        return []
    tgts, concrete = _extract_mcp_targets(tool_name, tool_input)
    m_parts = [("T:" if k in ("title", "summary") else "B:") + str(tool_input[k]) for k in ("text", "body", "message", "comment", "title", "description", "summary") if isinstance(tool_input.get(k), str) and str(tool_input.get(k)).strip()] + ([f"S:{str(tool_input.get('state') or tool_input.get('status') or tool_input.get('stateName') or '').strip().lower()}"] if (m_kind == "close" and "linear" in tl) else [])
    return [{"action": "external_post", "label": tool_name, "targets": tgts, "postKind": m_kind, "postParts": m_parts, "strictAllow": concrete}]


def _invocation_key(payload: dict, fallback_cwd: str = "") -> str:
    tu = str(payload.get("tool_use_id") or "").strip()
    if tu:
        return f"tu:{tu}"
    sess, tname, tinput = str(payload.get("session_id") or "").strip(), str(payload.get("tool_name") or "").strip(), payload.get("tool_input")
    raw_cwd = str(payload.get("cwd") or fallback_cwd or os.getcwd())
    real_cwd = os.path.realpath(raw_cwd) if raw_cwd else ""
    try:
        canon_in = json.dumps(tinput, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    except TypeError:
        canon_in = str(tinput or "")
    return "fb:" + hashlib.sha256("\0".join((sess, real_cwd, tname, canon_in)).encode("utf-8")).hexdigest()[:24]


def _emit_decision(decision: str, reason: str) -> None:
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": decision, "permissionDecisionReason": reason}}, ensure_ascii=False))


def _run(remote_sha_fetcher: RemoteShaFetcher = None, pr_meta_fetcher: PrMetaFetcher = None, pr_diff_equiv_checker: PrDiffEquivChecker = None) -> int:
    if not os.path.isfile(config_paths()[0]):
        return 0
    raw = sys.stdin.read()
    if not raw.strip():
        sys.stderr.write("stop-gate: empty hook input\n"); return 1
    try:
        payload = json.loads(raw)
    except ValueError as e:
        sys.stderr.write(f"stop-gate: invalid json: {e}\n"); return 1
    if not isinstance(payload, dict):
        sys.stderr.write("stop-gate: hook input must be a JSON object\n"); return 1
    tool_name, tool_input = str(payload.get("tool_name") or "").strip(), payload.get("tool_input")
    cwd, adir = os.path.realpath(str(payload.get("cwd") or os.getcwd())), approval_dir()
    hits = _detect_bash_hits(str(tool_input.get("command") or ""), cwd, adir) if (tool_name == "Bash" and isinstance(tool_input, dict)) else (_detect_mcp_hits(tool_name, tool_input) if tool_name.startswith("mcp__") else [])
    if not hits:
        return 0

    deadline, inv_id = time.monotonic() + 7.0, _invocation_key(payload, cwd)
    tu_id, tp_path, pt_lease = str(payload.get("tool_use_id") or "").strip(), str(payload.get("transcript_path") or "").strip(), pretool_lease_seconds()
    blocked: List[str] = []
    for h in hits:
        if h.get("chainedGrant"):
            blocked.append(f"- `{h['label']}` ({h['action']}): `yt.py approval` と対象コマンドを同じ Bash 呼び出しに含めることはできません。")
        elif h.get("mustDeny"):
            blocked.append(f"- `{h['label']}` ({h['action']}): 安全境界を満たさないため実行できません（PR マージは 40 桁 SHA 指定必須・`--auto` 不可）。")
        elif len(hits) != 1 or not h.get("strictAllow"):
            blocked.append(f"- `{h['label']}` ({h['action']}): 複合コマンド（`&&`・`;`・パイプ・リダイレクト・コマンド置換等）または宛先未確定形式のため単一コマンドに分けて実行してください（有効な承認トークンがある場合は消費せず保持しています）。")
        else:
            m_err = check_pr_merge_method_allowed(str(h.get("prSlug") or ""), str(h.get("prNum") or ""), str(h.get("mergeFlag") or ""), pr_meta_fetcher, deadline=deadline)
            if m_err:
                blocked.append(f"- `{h['label']}` ({h['action']}): {m_err}")

    if not blocked:
        h0 = hits[0]
        p_parts_raw = h0.get("postParts")
        res_meta = reserve_record_with_meta(
            str(h0["action"]), [str(t) for t in (h0.get("targets") or [])], lease_seconds=pt_lease, invocation_id=inv_id,
            releasable=False, pretool_reserved=True, tool_use_id=tu_id, transcript_path=tp_path,
            remote_sha_fetcher=remote_sha_fetcher, pr_meta_fetcher=pr_meta_fetcher, pr_diff_equiv_checker=pr_diff_equiv_checker,
            repo_dir=cwd, post_kind=str(h0.get("postKind") or ""), post_parts=(list(p_parts_raw) if isinstance(p_parts_raw, list) else None), deadline=deadline,
        )
        if res_meta and res_meta.get("trustedOrigin") is True:
            _emit_decision("allow", "承認済みの操作（一回限り承認レコード確認済み）のため自動許可しました。"); return 0
        if res_meta and res_meta.get("untrustedOnly"):
            blocked.append(f"- `{h0['label']}` ({h0['action']}): 未検証の会話承認トークンからは自動許可を出せません（ボード承認または人間発言のあるセッションで発行してください）。")
        else:
            hint = str(h0.get("displayHint") or ((h0.get("targets") or ["<対象>"])[0]))
            blocked.append(f"- `{h0['label']}` (`--action {h0['action']} --target \"{hint}\"`): 有効な一回限り承認レコードがないか、承認済みの操作種別・投稿文面と一致しません。")
    yt_entry = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "yt.py")
    guidance = (
        "作業セッションではユーザーへのシステム確認ダイアログは出しません。回避・別手段での実行はせず、"
        "差し止められた操作（action / target）・必要な理由・選択肢を窓口セッションへ `send_message` で報告し（Artifact が使えれば自分のボード項目を `choiceBindings` 付きで TODO に出し）、"
        f"ボード上での承認または拒否を待ってください。すでにボード返事で承認済みの場合は `python3 -B \"{yt_entry}\" approval grant --from-board <項目>` を先に実行してください。"
        if is_subsession_transcript(tp_path) else
        "システム確認ダイアログは出しません。ボードの TODO（`choiceBindings` 付き）に載せてユーザーの承認を得るか、"
        f"すでにボード返事またはこの会話での明示承認を得ている場合は `python3 -B \"{yt_entry}\" approval grant`（`--from-board <項目>` または `--chat-approved --source \"...\"`）を発行してから単一コマンドで実行してください。"
    )
    _emit_decision("deny", "止まる 4 条件（戻せない操作・人を使う操作）に該当するため差し止めました:\n" + "\n".join(blocked) + "\n" + guidance)
    return 0


def _run_post(require_recent_ref: bool = False) -> int:
    try:
        if os.path.isfile(config_paths()[0]):
            raw = sys.stdin.read()
            payload = json.loads(raw) if raw.strip() else {}
            if isinstance(payload, dict) and payload:
                inv, dl = _invocation_key(payload, os.getcwd()), time.monotonic() + 5.0
                if require_recent_ref and str(payload.get("error") or "").strip() and not payload.get("is_interrupt"):
                    release_reserved(invocation_id=inv, force_rollback=True, deadline=dl)
                else:
                    commit_reserved(invocation_id=inv, deadline=dl)
                record_commit_from_post(payload, require_recent_ref=require_recent_ref)
    except Exception:
        pass
    return 0

def main_post() -> int: return _run_post(False)
def main_failure() -> int: return _run_post(True)

def main(remote_sha_fetcher: RemoteShaFetcher = None, pr_meta_fetcher: PrMetaFetcher = None, pr_diff_equiv_checker: PrDiffEquivChecker = None) -> int:
    try:
        return _run(remote_sha_fetcher=remote_sha_fetcher, pr_meta_fetcher=pr_meta_fetcher, pr_diff_equiv_checker=pr_diff_equiv_checker)
    except Exception as e:
        sys.stderr.write(f"stop-gate internal error: {e}\n"); return 1
