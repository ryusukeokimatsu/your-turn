#!/usr/bin/env python3
"""止まる 4 条件の決定論的ゲート（PreToolUse / PostToolUse / PostToolUseFailure）。"""
import hashlib, json, os, re, shlex, shutil, subprocess, sys, time
from typing import Callable, Dict, List, Optional, Tuple

from yt.approval import FULL_HEX_OID_RE, GH_RELEASE_RE, GH_WORKFLOW_RE, GRANT, NOT_RUN_ERROR_RE, SLUG_ONLY_RE, UNKNOWN_ERROR_RE, finish, gate

HDoc = Tuple[str, bool, bool]
BotThreadChecker = Optional[Callable[..., bool]]
from yt.config import config_paths, personal_repos, plugin_root
from yt.stop_check import record_commit_from_post

Hit = Dict[str, object]
Fetchers = Hit

_SLUG_P = r"([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)"
_PR_REF_NUM_RE = re.compile(r"^\d+$")
_PR_URL_RE = re.compile(rf"^https://github\.com/{_SLUG_P}/pull/(\d+)(?:/.*)?$", re.I)
_ISSUE_URL_RE = re.compile(rf"^https://github\.com/{_SLUG_P}/issues/(\d+)(?:/.*)?$", re.I)
_GH_API_REPO_NUM_RE = re.compile(rf"^(?:https://api\.github\.com/)?/?repos/{_SLUG_P}/(pulls|issues)/(\d+)(/.*)?$", re.I)
_GH_API_REPO_RE = re.compile(rf"^(?:https://api\.github\.com/)?/?repos/{_SLUG_P}(?:/.*)?$", re.I)
_ENV_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
_HEREDOC_RE = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]+)'|\"([^\"\n]+)\"|\\([A-Za-z0-9_.-]+)|([A-Za-z0-9_.-]+))([^\n]*)\n(.*?)\n[ \t]*(?:\2|\3|\4|\5)(?=\n|$)", re.S)
_CAT_HD_OPEN_RE = re.compile(r"\$\([ \t]*cat[ \t]+<<(-?)[ \t]*'([A-Za-z0-9_.-]+)'[ \t]*\n")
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
_AWS_SAFE_ENV_KEYS = {"AWS_PROFILE", "AWS_DEFAULT_PROFILE", "AWS_REGION", "AWS_DEFAULT_REGION", "AWS_PAGER"}
_AWS_GLOBAL_VAL_FLAGS = {
    "--profile", "--region", "--endpoint-url", "--output", "--query", "--cli-connect-timeout",
    "--cli-read-timeout", "--ca-bundle", "--color", "--cli-binary-format", "--max-items", "--page-size", "--starting-token",
}
_AWS_GLOBAL_BOOL_FLAGS = {
    "--debug", "--no-verify-ssl", "--no-paginate", "--no-cli-pager", "--no-cli-auto-prompt",
    "--cli-auto-prompt", "--no-sign-request", "--version", "-h", "--help",
}
_AWS_READ_PREFIXES = (
    "describe-", "list-", "get-", "wait", "help", "head-", "lookup-", "check-", "validate-",
    "test-", "simulate-", "estimate-", "preview-", "filter-", "search-", "query", "scan",
    "select-", "batch-get-", "verify-",
)
_AWS_DELETE_PREFIXES = (
    "delete-", "remove-", "terminate-", "deregister-", "disable-", "detach-", "purge-",
    "revoke-", "stop-", "batch-delete-", "disassociate-", "destroy-", "schedule-key-deletion",
)
_AWS_ARN_RE = re.compile(r"arn:aws[a-z-]*:[a-z0-9-]*:[a-z0-9-]*:(\d{12}):[^\s\"',]+")
_AWS_ACCT_IN_PROF_RE = re.compile(r"(?<!\d)(\d{12})(?!\d)")
_TASK_RUNNERS = {"make", "mise", "just", "task", "npm", "pnpm", "yarn", "bun"}
_MCP_READONLY_RE = re.compile(r"(?:^|__)(?:get|list|search|read|fetch|view|find|check|query|describe|show|inspect)_|(?:^|__)read_db$|(?:^|__)write_db$", re.I)
_MCP_DRAFT_SAFE_RE = re.compile(r"(?:(?:^|__)(?:create|save|update|make|new)_draft$|_send_message_draft$)", re.I)
_MCP_REMOTE_SESSION_RE = re.compile(r"^mcp__(?:claude-code-remote|claude_code_remote)__([a-z0-9_]+)$")
_MCP_EXT_WRITE_RE = re.compile(r"(?:send|post|reply|comment|create_issue|delete_issue|delete_session|create_pull_request_review|pull_request_review_write|forward_message|schedule_message|submit_diff_review)", re.I)
NO_ASK = "二重承認を避け確認画面は出しません。窓口がボードの TODO に載せてください。"
_LINEAR_TERMINAL_STATES = {"done", "canceled", "cancelled", "completed", "duplicate", "wontfix", "won't fix"}


def _has_non_origin_gh_default(repo_dir: str) -> bool:
    """gh repo set-default で origin 以外のリモートに gh-resolved が設定されていれば True。"""
    if not repo_dir or not os.path.isdir(repo_dir):
        return False
    try:
        r = subprocess.run(["git", "-C", repo_dir, "config", "--get-regexp", r"^remote\..*\.gh-resolved$"], capture_output=True, text=True, timeout=2)
    except (OSError, subprocess.TimeoutExpired):
        return True
    return any(not ln.strip().startswith("remote.origin.gh-resolved ") for ln in (r.stdout or "").splitlines() if ln.strip()) if r.returncode == 0 else False


def _resolve_origin_slug(repo_dir: str, multi: str = "") -> str:
    """origin の push 先が GitHub なら owner/repo（小文字）を返す。push 先が複数なら multi（宛先を 1 つに決められない）。"""
    if not repo_dir or not os.path.isdir(repo_dir):
        return ""
    try:
        r = subprocess.run(["git", "-C", repo_dir, "remote", "get-url", "--push", "--all", "--", "origin"], capture_output=True, text=True, timeout=2)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    urls = {ln.strip() for ln in (r.stdout or "").splitlines() if ln.strip()} if r.returncode == 0 else set()
    if len(urls) > 1:
        return multi
    m = re.fullmatch(r"(?:https://github\.com/|(?:ssh://)?(?:[^@/\s]+@)?github\.com[:/])([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?/?", next(iter(urls))) if len(urls) == 1 else None
    return m.group(1).lower() if m else ""


def _hit(action: str, label: str, targets: List[str], **kw: object) -> Hit:
    return dict({"action": action, "label": label, "targets": targets, "displayHint": targets[0], "strictAllow": False}, **kw)


def _merge_key(slug: str, num: str, sha: str) -> str:
    return "pr-merge-v1:" + json.dumps([f"{slug.lower()}#{num}", sha.lower()], separators=(",", ":"))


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


def _sub_op(s: str, i: int) -> str:
    if s[i] == "`":
        return "`"
    return "$(" if (s[i] == "$" and i + 1 < len(s) and s[i + 1] == "(" and not (i + 2 < len(s) and s[i + 2] == "(")) else ""


def _extract_cmd_subs(text: str) -> List[str]:
    subs, i, n, in_s, esc = [], 0, len(text), False, False
    while i < n:
        c = text[i]
        if esc or in_s:
            esc, in_s = False, (in_s and c != "'"); i += 1
        elif c in ("\\", "'"):
            esc, in_s = (c == "\\"), (c == "'"); i += 1
        elif _sub_op(text, i):
            op = _sub_op(text, i)
            end = _scan_sub_end(text, i, op)
            subs.append(text[i + len(op) : end]); i = end + 1
        else:
            i += 1
    return subs


def _quote_state(text: str, q: str, prev: str) -> Tuple[str, str]:
    """text を読んだあとの引用の状態（"" は外、"#" はコメント、"'"・'"'・"$'"）と、最後の文字を返す。"""
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if q == "#":
            q = "" if c == "\n" else q
        elif q:
            if c == "\\" and q != "'":
                i += 1
            elif c == q[-1]:
                q = ""
        elif c == "\\":
            i, c = i + 1, "x"  # エスケープした文字は語の一部（区切りにも引用にもならない）
        elif c == "'" and prev == "$":
            q = "$'"
        elif c in "'\"" or (c == "#" and prev in " \t\n;&|()"):
            q = c
        prev = c
        i += 1
    return q, prev


def _fold_double_quoted_cat_heredocs(cmd: str) -> Tuple[str, List[str], str]:
    """二重引用符内の純粋なクォート付きヒアドキュメント置換 "$(cat <<'EOF'...EOF)" をリテラルプレースホルダに畳む。"""
    pfx = "__YTLIT_"
    while pfx in cmd:
        pfx += "X_"
    lits: List[str] = []
    out: List[str] = []
    q, i, n = "", 0, len(cmd)
    while i < n:
        c = cmd[i]
        if q == "#":
            out.append(c); q = "" if c == "\n" else q; i += 1; continue
        if q in ("'", "$'"):
            if q == "$'" and c == "\\" and i + 1 < n:
                out.append(cmd[i : i + 2]); i += 2; continue
            out.append(c); q = "" if c == "'" else q; i += 1; continue
        if c == "\\" and i + 1 < n:
            out.append(cmd[i : i + 2]); i += 2; continue
        if q == '"':
            if c == '"':
                out.append(c); q = ""; i += 1; continue
            if cmd[i : i + 2] == "$(":
                m = _CAT_HD_OPEN_RE.match(cmd, i)
                if m:
                    dash, tag = (m.group(1) == "-"), m.group(2)
                    tab_p = r"\t*" if dash else ""
                    m_close = re.search(rf"(?:^|\n)({tab_p}){re.escape(tag)}(?=\n)", cmd[m.end() :])
                    if m_close:
                        after_tag = m.end() + m_close.end()
                        m_paren = re.match(r"\n[ \t]*\)", cmd[after_tag:])
                        if m_paren:
                            raw_body = cmd[m.end() : m.end() + m_close.start()]
                            if dash and raw_body:
                                raw_body = "\n".join(ln.lstrip("\t") for ln in raw_body.split("\n"))
                            out.append(f"{pfx}{len(lits)}__")
                            lits.append(raw_body)
                            i = after_tag + m_paren.end()
                            continue
            out.append(c); i += 1; continue
        if c == "'" and i > 0 and cmd[i - 1] == "$":
            q = "$'"; out.append(c); i += 1; continue
        if c in ("'", '"'):
            q = c; out.append(c); i += 1; continue
        if c == "#" and (i == 0 or cmd[i - 1] in " \t\n;&|()"):
            q = "#"; out.append(c); i += 1; continue
        out.append(c); i += 1
    return "".join(out), lits, pfx


def _split_shell(cmd: str, ext_hdocs: Optional[List[HDoc]] = None) -> Tuple[List[Tuple[List[str], str, bool, bool, List[HDoc]]], List[str], bool, List[HDoc]]:
    cmd, lits, lit_pfx = _fold_double_quoted_cat_heredocs(cmd)
    hdocs: List[HDoc] = ext_hdocs if ext_hdocs is not None else []
    cmd_subs: List[str] = []

    def _hd_repl(m: re.Match) -> str:
        is_q, is_sq, body = bool(m.group(2) or m.group(3) or m.group(4)), bool(m.group(2)), m.group(7)
        if not is_q and ("$(" in body or "`" in body):
            cmd_subs.extend(_extract_cmd_subs(body))
        hdocs.append((body, is_q, is_sq))
        return f" __YT_HD_{len(hdocs) - 1}__ " + (m.group(6) or "")

    # 引用・コメントの中の << と、<<< の末尾の << はヒアドキュメントではない。置き換えた本文は引用の判定に入れない
    out, pos, q, prev = [], 0, "", "\n"
    while True:
        m = _HEREDOC_RE.search(cmd, pos)
        if not m:
            break
        q, prev = _quote_state(cmd[pos:m.start()], q, prev)
        if q or prev == "<":
            q, prev = _quote_state(cmd[m.start():m.start() + 2], q, prev)
            out.append(cmd[pos:m.start() + 2]); pos = m.start() + 2; continue
        out += [cmd[pos:m.start()], _hd_repl(m)]
        q, prev, pos = _quote_state(m.group(6) or "", "", " ")[0], "\n", m.end()
    work = "".join(out) + cmd[pos:]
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
            ansi_s = ansi_s and in_s
            i += 1; continue
        if in_d:
            if ch == "\\":
                if i + 1 < n and work[i + 1] == "\n":
                    i += 2; continue
                esc = True; buf.append(ch); i += 1; continue
            if ch == '"':
                in_d = False; buf.append(ch); i += 1; continue
            op = _sub_op(work, i)
            if op:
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
        if ch == "#" and (not buf or (buf[-1] in " \t" and (len(buf) < 2 or buf[-2] != "\\"))):
            while i < n and work[i] != "\n":
                i += 1  # 語の頭の # から行末まではコメント（中の引用符で後ろの行を飲み込まない）
            continue
        op = _sub_op(work, i)
        if op:
            has_sub, end = True, _scan_sub_end(work, i, op)
            cmd_subs.append(work[i + len(op) : end]); buf.append(" __SUB__ "); i = end + 1; continue
        if ch in ("<", ">") or (ch == "&" and i + 1 < n and work[i + 1] == ">"):
            if (
                ch == ">"
                and buf
                and buf[-1] == "2"
                and i >= 1
                and work[i - 1] == "2"
                and (i == 1 or (work[i - 2] in " \t" and (i < 3 or work[i - 3] != "\\")))
                and work[i : i + 3] == ">&1"
                and (i + 3 == n or work[i + 3] in " \t\r\n;|&()")
            ):
                buf.pop(); buf.append(" "); i += 3; continue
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
                op_r = "" if rq == "'" else _sub_op(work, i)
                if op_r:
                    has_sub, end = True, _scan_sub_end(work, i, op_r)
                    cmd_subs.append(work[i + len(op_r) : end]); i = end + 1; continue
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
    parsed: List[Tuple[List[str], str, bool, bool, List[HDoc]]] = []
    lit_re = re.compile(rf"{re.escape(lit_pfx)}(\d+)__") if lits else None
    if lit_re is not None:
        _unfold = lambda s: lit_re.sub(lambda m_l: lits[int(m_l.group(1))], s)
        hdocs[:] = [(_unfold(hb), hq, hsq) for hb, hq, hsq in hdocs]
        cmd_subs[:] = [_unfold(cs) for cs in cmd_subs]
    for s_txt, sb, hr, hs in segs_raw:
        try:
            raw_toks = shlex.split(s_txt) if s_txt else []
        except ValueError:
            malformed, raw_toks = True, s_txt.split()
        if lit_re is not None:
            raw_toks = [_unfold(t) for t in raw_toks]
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


def _read_body_file(arg: str, cwd: str, hds: List[HDoc]) -> Optional[str]:
    if arg == "-":
        return hds[0][0] if (len(hds) == 1 and hds[0][2]) else None
    p = os.path.expanduser(arg)
    fp = p if os.path.isabs(p) else os.path.join(cwd, p)
    try:
        return open(fp, encoding="utf-8").read() if (os.path.isfile(fp) and os.path.getsize(fp) <= 262144) else None
    except OSError:
        return None


def _opt_val(seq: List[str], idx: int) -> Tuple[str, str, int, bool]:
    a = seq[idx]
    if a.startswith("--") and "=" in a:
        k, v = a.split("=", 1)
        return k, v, 1, True
    return (a, seq[idx + 1], 2, True) if idx + 1 < len(seq) else (a, "", 1, False)


def _classify_gh(
    toks: List[str], eff_cwd: str, single_clean: bool, hds: Optional[List[HDoc]] = None,
    bot_check: BotThreadChecker = None, deadline: Optional[float] = None, wrap: bool = False,
) -> Optional[Hit]:
    repos, rest, has_web, has_host, i = [], [], False, False, 1
    while i < len(toks):
        t = toks[i]
        opt, val, step, has_v = _opt_val(toks, i)
        if opt in ("-R", "--repo") and has_v:
            repos.append(val.strip()); i += step
        elif len(t) > 2 and t.startswith("-R") and not t.startswith("--"):
            repos.append(t[2:].strip()); i += 1
        elif opt == "--hostname" and has_v:
            has_host = True; i += step
        elif t in _GH_VAL_FLAGS and rest[:1] in (["pr"], ["issue"]) and i + 1 < len(toks):
            rest.extend([t, toks[i + 1]]); i += 2
        else:
            has_web = has_web or opt in ("-w", "--web")
            rest.append(t); i += 1
    if not rest:
        return None
    norm_repos = {_norm_repo_arg(r) for r in repos}
    repo_conflict = len(norm_repos) > 1 or ("" in norm_repos)
    explicit_slug = next(iter(norm_repos)) if (len(norm_repos) == 1 and not repo_conflict) else ""
    eff_slug = explicit_slug or _resolve_origin_slug(eff_cwd)
    cat, sub = rest[0], (rest[1] if len(rest) >= 2 else "")

    if cat == "pr" and sub == "merge":
        mflag = sha = num = url_slug = ""
        has_auto = unk = False
        j = 2
        while j < len(rest):
            t = rest[j]
            opt, val, step, has_v = _opt_val(rest, j)
            if t in ("--squash", "--merge", "--rebase"):
                unk, mflag, j = (unk or bool(mflag and mflag != t)), t, j + 1
            elif t in ("--delete-branch", "-d", "--auto"):
                has_auto, j = (has_auto or t == "--auto"), j + 1
            elif opt == "--match-head-commit" and has_v:
                sha, j = val.strip().lower(), j + step
            elif t.startswith("-"):
                unk, j = True, j + 1
            else:
                unk, m_u = (unk or bool(num)), _PR_URL_RE.fullmatch(t)
                if m_u:
                    url_slug, num = m_u.group(1).lower(), m_u.group(2)
                elif _PR_REF_NUM_RE.fullmatch(t):
                    num = t
                else:
                    unk = True
                j += 1
        repo_conflict = repo_conflict or bool(url_slug and explicit_slug and url_slug != explicit_slug)
        f_slug = url_slug or eff_slug
        if has_auto or not num or not FULL_HEX_OID_RE.fullmatch(sha):
            return _hit("merge", "gh pr merge", ["gh-pr-merge:invalid"])
        if not f_slug or repo_conflict or unk or has_web:
            return _hit("merge", "gh pr merge", ["gh-pr-merge:non-standard"])
        return _hit("merge", f"gh pr merge {f_slug}#{num}", [_merge_key(f_slug, num, sha)], displayHint=f"{f_slug}#{num}", prSlug=f_slug, prNum=num, mergeFlag=mflag, strictAllow=single_clean)

    if cat == "pr" and sub == "ready":
        num, url_slug, has_undo, unk = "", "", False, False
        for a in rest[2:]:
            m_p = _PR_URL_RE.fullmatch(a)
            if m_p and not (url_slug or num):
                url_slug, num = m_p.group(1).lower(), m_p.group(2)
            elif a == "--undo":
                has_undo = True
            elif _PR_REF_NUM_RE.fullmatch(a) and not num:
                num = a
            else:
                unk = True
        if has_undo:
            return None
        f_slug = url_slug or eff_slug
        strict_ok = bool(single_clean and f_slug and num and not (url_slug and explicit_slug and url_slug != explicit_slug) and not has_web and not unk)
        return _hit("external_post", "gh pr ready", [f"{f_slug}#{num}"], postKind="ready_for_review", postParts=[], strictAllow=strict_ok, free=True) if strict_ok else None

    if (cat == "pr" and sub in ("comment", "review", "close", "edit")) or (cat == "issue" and sub in ("create", "comment", "edit", "close", "delete")):
        if cat == "pr" and sub == "edit" and not any(a in ("--add-reviewer", "--add-label") or a.startswith(("--add-reviewer=", "--add-label=")) for a in rest[2:]):
            return None
        num, url_slug, k, parts, revs, lbls = "", "", 2, [], [], []
        had_prose = is_apr = is_rc = is_del_comment = unk = edit_o = False
        edit_v = {"--remove-label", "--add-assignee", "--remove-assignee", "--remove-reviewer", "--add-project", "--remove-project", "--milestone"}
        while k < len(rest):
            a = rest[k]
            opt, val, step, has_v = _opt_val(rest, k)
            if sub == "comment" and (a == "--delete-last" or opt == "--delete-last"):
                is_del_comment = True; k += step if "=" in a else 1; continue
            if (opt in ("-b", "--body", "-t", "--title", "-m", "--message", "-F", "--body-file") or (sub == "close" and opt in ("-c", "--comment"))) and has_v:
                edit_o = edit_o or (sub == "edit" and opt in ("-m", "--message"))
                had_prose = had_prose or not (sub == "edit" and opt in ("-m", "--message"))
                k += step; continue
            if cat == "issue" and sub == "close" and opt in ("-r", "--reason") and has_v:
                parts.append("S:" + val); k += step; continue
            if sub == "edit" and opt == "--add-label" and has_v:
                lbls.extend(x.strip() for x in val.split(",") if x.strip()); k += step; continue
            if cat == "pr" and sub == "edit" and opt == "--add-reviewer" and has_v:
                revs.append(val); k += step; continue
            if cat == "pr" and sub == "review" and a in ("--approve", "-a", "--request-changes", "-r", "--comment", "-c"):
                is_apr, is_rc = is_apr or (a in ("--approve", "-a")), is_rc or (a in ("--request-changes", "-r")); k += 1; continue
            if (opt in _GH_VAL_FLAGS or (sub == "edit" and opt in edit_v)) and has_v:
                edit_o = edit_o or (sub == "edit"); k += step; continue
            m_p = (_PR_URL_RE if cat == "pr" else _ISSUE_URL_RE).fullmatch(a)
            if m_p:
                unk, url_slug, num, k = (unk or bool(url_slug or num)), m_p.group(1).lower(), m_p.group(2), k + 1; continue
            if a.startswith("-"):
                edit_o, unk = (edit_o or sub == "edit"), (unk or (len(a) > 2 and a[1] in "btmcFar") or sub == "close")
            elif _PR_REF_NUM_RE.fullmatch(a) and not num:
                num = a
            else:
                unk = True
            k += 1
        repo_conflict = repo_conflict or bool(url_slug and explicit_slug and url_slug != explicit_slug)
        f_slug = url_slug or eff_slug
        tgt = (f_slug or f"gh:{eff_cwd}") if sub == "create" else (f"{f_slug}#{num}" if (f_slug and num) else (f_slug or f"gh:{eff_cwd}"))
        strict_ok = bool(f_slug and (sub == "create" or num) and not repo_conflict and not has_web and not unk)
        if cat == "issue" and sub in ("create", "comment", "edit") and strict_ok and (explicit_slug or url_slug) in personal_repos() and not lbls and not wrap:
            return None  # 読むだけの処理と並べても通す
        strict_ok = strict_ok and single_clean
        if cat == "issue" and sub == "delete":
            return _hit("deploy", "gh issue delete", [tgt], strictAllow=strict_ok)
        if sub == "comment" and is_del_comment:
            return _hit("deploy", f"gh {cat} comment --delete-last", [f"gh-comment-delete:{tgt}"], strictAllow=False)
        if sub == "edit" and lbls:
            p_kind, p_parts = "label", (None if (had_prose or parts or revs or edit_o) else lbls)
        elif cat == "pr" and sub == "edit":
            p_kind, p_parts = "reviewer", (None if (had_prose or parts or lbls or edit_o) else revs)
        else:
            p_kind = "close" if sub == "close" else ("approve" if is_apr else ("request_changes" if is_rc else "post"))
            p_parts = parts
        return _hit("external_post", f"gh {cat} {sub}", [tgt], postKind=p_kind, postParts=p_parts, strictAllow=strict_ok)

    if cat == "release" and sub in ("create", "new", "delete", "edit", "upload", "delete-asset"):
        # 対象はサブコマンド（new は create の別名）とタグ（サブコマンドの直後の語）まで。タグがその位置に無ければ確認で止める
        tgt = f"gh-release:{eff_slug or eff_cwd}:{'create' if sub == 'new' else sub}:{rest[2] if len(rest) > 2 else ''}"
        return _hit("deploy", f"gh release {sub}", [tgt], strictAllow=bool(single_clean and eff_slug and GH_RELEASE_RE.fullmatch(tgt) and not repo_conflict and not has_web))

    if cat == "workflow" and sub in ("run", "enable", "disable"):
        if sub != "run":
            return _hit("deploy", f"gh workflow {sub}", [f"gh-workflow-state:{eff_slug or eff_cwd}"], strictAllow=False)
        wf, unk, j = "", False, 2
        while j < len(rest):
            t = rest[j]
            opt, val, step, has_v = _opt_val(rest, j)
            if opt in ("-r", "--ref", "-f", "--raw-field", "-F", "--field") and has_v:
                j += step
            elif len(t) > 2 and t[:2] in ("-r", "-f", "-F") and not t.startswith("--"):
                j += 1
            elif t.startswith("-") or wf:
                unk, j = True, j + 1
            else:
                wf, j = t, j + 1
        wf_clean = wf.strip()
        wf_base = wf_clean[len(".github/workflows/"):] if wf_clean.startswith(".github/workflows/") else wf_clean
        repo_unambig = bool(eff_slug and (explicit_slug or not _has_non_origin_gh_default(eff_cwd)))
        wf_tgt = f"gh-workflow:{eff_slug}:{wf_base}" if (repo_unambig and wf_base) else ""
        wf_valid = bool(wf_tgt and GH_WORKFLOW_RE.fullmatch(wf_tgt))
        tgts = ([wf_tgt] + ([f"gh-workflow:{eff_slug}:{wf_clean}"] if wf_clean != wf_base and GH_WORKFLOW_RE.fullmatch(f"gh-workflow:{eff_slug}:{wf_clean}") else []) + [eff_slug]) if wf_valid else ([eff_slug] if (repo_unambig and wf_clean) else [f"gh-workflow:{eff_slug or eff_cwd}:{wf_base or '?'}"])
        return _hit("deploy", "gh workflow run", tgts, displayHint=tgts[0], strictAllow=bool(single_clean and repo_unambig and wf_clean and not repo_conflict and not has_web and not unk))

    if cat == "api":
        method = ep = input_arg = ""
        has_field = has_input = bad_api = False
        api_fields: List[Tuple[str, str]] = []
        joined, j = " ".join(rest[1:]), 1
        while j < len(rest):
            t = rest[j]
            opt, val, step, has_v = _opt_val(rest, j)
            if opt in ("-X", "--method") and has_v:
                method, j = val.strip().upper(), j + step
            elif len(t) > 2 and t.startswith("-X") and not t.startswith("--"):
                method, j = t[2:].strip().upper(), j + 1
            elif (opt in ("-f", "-F", "--field", "--raw-field") and has_v) or (len(t) > 2 and t[:2] in ("-f", "-F")):
                raw_kv = val if (opt in ("-f", "-F", "--field", "--raw-field") and (step == 2 or "=" in t)) else t[2:]
                fk, eq, fv = raw_kv.partition("=")
                has_field, bad_api, j = True, (bad_api or not eq), j + (step if (opt in ("-f", "-F", "--field", "--raw-field") and (step == 2 or "=" in t)) else 1)
                if eq:
                    api_fields.append((fk.strip(), fv.strip()))
            elif opt == "--input" and has_v:
                bad_api, has_input, input_arg, j = (bad_api or has_input), True, val, j + step
            elif opt in ("-H", "--header", "-q", "--jq", "-t", "--template", "--cache") and has_v:
                j += step
            elif t in ("--silent", "-i", "--include"):
                j += 1
            else:
                bad_api, ep, j = (bad_api or t.startswith("-") or bool(ep)), (ep or ("" if t.startswith("-") else t)), j + 1
        ep = ep.replace("{owner}/{repo}", eff_slug) if eff_slug else ep
        if re.search(r"/pulls/\d+/merge\b", ep) or re.search(r"\b(?:mergePullRequest|enablePullRequestAutoMerge|enqueuePullRequest)\b", joined):
            return _hit("merge", "gh api merge", ["gh-pr-merge:missing-match-head-commit"])
        if not (method in ("POST", "PUT", "PATCH", "DELETE") or (method != "GET" and (has_field or has_input))):
            return None
        if (ep == "graphql" and "mutation" not in joined and not has_input and "@" not in joined) or (
            method == "PATCH" and re.search(r"(?:^|/)issues/\d+$", ep) and "state" not in joined and "closed" not in joined
        ):
            return None
        in_obj = None
        if has_input and not bad_api:
            try:
                in_s = _read_body_file(input_arg, eff_cwd, hds or [])
                in_obj = json.loads(in_s) if in_s is not None else None
            except ValueError:
                in_obj = None
        m_rn = _GH_API_REPO_NUM_RE.match(ep)
        m_ro = _GH_API_REPO_RE.match(ep) if not m_rn else None
        rn_slug, rn_kind, rn_num, rn_tail = (m_rn.group(1).lower(), m_rn.group(2).lower(), m_rn.group(3), (m_rn.group(4) or "")) if m_rn else ("", "", "", "")
        m_cid = re.fullmatch(r"/comments/(\d+)/replies/?", rn_tail, re.I) if rn_kind == "pulls" else None
        tgt = f"{rn_slug}#{rn_num}" if m_rn else (m_ro.group(1).lower() if m_ro else (eff_slug or f"gh:{eff_cwd}"))
        strict_ok = bool(single_clean and not repo_conflict and (m_rn or m_ro or (eff_slug and ep == "graphql")))
        f_keys = {k for k, _ in api_fields} if (api_fields and not bad_api and not has_input) else {"?"}
        # gh pr create・edit・update-branch と同じ書き込み（ラッパーは引数を足せるので除く）
        upd_br_ok = (
            rn_kind == "pulls"
            and rn_tail.rstrip("/") == "/update-branch"
            and not bad_api
            and method == "PUT"
            and (
                (not api_fields and not has_input)
                or (not has_input and f_keys <= {"expected_head_sha"})
                or (has_input and not api_fields and isinstance(in_obj, dict) and set(in_obj) <= {"expected_head_sha"})
            )
        )
        rfr_ok = (
            rn_kind == "pulls"
            and bool(re.fullmatch(r"/(?:ccr/)?ready_for_review/?", rn_tail, re.I))
            and not bad_api
            and method in ("", "POST")
            and not api_fields
            and not has_input
        )
        if not (wrap or has_host) and rfr_ok:
            return _hit("external_post", "gh api ready_for_review", [tgt], postKind="ready_for_review", postParts=[], strictAllow=strict_ok, free=True) if strict_ok else None
        if not (wrap or has_host) and (
            (m_ro and not bad_api and method in ("", "POST") and ep[m_ro.end(1) :].rstrip("/") == "/pulls")
            or (rn_kind == "pulls" and rn_tail in ("", "/") and method == "PATCH" and f_keys <= {"title", "body"})
            or upd_br_ok
        ):
            return None
        if rn_kind == "issues" and rn_tail.rstrip("/") == "/assignees" and method in ("", "POST") and f_keys <= {"assignees[]"}:
            return _hit("external_post", "gh api assignees", [tgt], selfOnly=not (wrap or has_host) and {v.lower() for _, v in api_fields})  # 自分だけなら _run で通す
        if m_cid and not bad_api and method in ("", "POST"):
            rep_b = api_fields[0][1] if (len(api_fields) == 1 and not has_input and api_fields[0][0] == "body") else (
                in_obj.get("body") if (has_input and not api_fields and isinstance(in_obj, dict) and set(in_obj) == {"body"} and isinstance(in_obj.get("body"), str)) else None
            )
            if rep_b is not None and (not explicit_slug or explicit_slug == rn_slug):
                bot_free = False
                if strict_ok and not has_host and bot_check is not None and "@" not in rep_b:
                    o_r, r_r = m_rn.group(1).split("/", 1)  # type: ignore[union-attr]
                    bot_free = bool(bot_check(o_r, r_r, rn_num, m_cid.group(1), timeout=min(4.0, max(0.2, (deadline or time.monotonic() + 4.0) - time.monotonic()))))
                return _hit("external_post", "gh api reply", [tgt], postKind="reply", postParts=[m_cid.group(1)], strictAllow=strict_ok, free=bot_free)
        if m_rn and re.fullmatch(r"/labels/?", rn_tail, re.I) and method in ("", "POST"):
            lbls = [v for k, v in api_fields if k in ("labels[]", "labels") and v and not v.startswith(("[", "@"))]
            ok_l = not bad_api and len(lbls) == len(api_fields)
            if has_input and ok_l:
                al = in_obj.get("labels") if (isinstance(in_obj, dict) and set(in_obj) == {"labels"}) else (in_obj if isinstance(in_obj, list) else None)
                ok_l = isinstance(al, list) and bool(al) and all(isinstance(x, str) and x.strip() for x in al)
                lbls.extend(x.strip() for x in (al or []) if ok_l)
            return _hit("external_post", "gh api labels", [tgt], postKind="label", postParts=lbls if (ok_l and lbls) else None, strictAllow=strict_ok)
        if m_ro and method in ("", "POST"):
            ro_tail = ep[m_ro.end(1) :]
            strict_ro = bool(strict_ok and not bad_api and not has_host and not (explicit_slug and explicit_slug != tgt))
            if re.fullmatch(r"/actions/runs/\d+/pending_deployments/?", ro_tail, re.I):
                return _hit("deploy", "gh api pending_deployments", [tgt], displayHint=tgt, strictAllow=strict_ro)
            m_wfd = re.fullmatch(r"/actions/workflows/([A-Za-z0-9._-]+(?:\.ya?ml)?)/dispatches/?", ro_tail, re.I)
            if m_wfd:
                wf_id = m_wfd.group(1)
                return _hit("deploy", "gh api workflow dispatches", [f"gh-workflow:{tgt}:{wf_id}", tgt], displayHint=f"gh-workflow:{tgt}:{wf_id}", strictAllow=strict_ro)
        return _hit("external_post", "gh api", [tgt], postKind="close" if ("state" in joined and "closed" in joined) else "opaque", postParts=None, strictAllow=strict_ok)
    return None


def _classify_git(toks: List[str], eff_cwd: str, single_clean: bool) -> Optional[Hit]:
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
            slug = _resolve_origin_slug(repo_dir, multi="?")
            # origin が GitHub なら宛先リポジトリで照合する（作業フォルダのパスでの承認は、origin を読めないときだけ使う）
            tgts = [] if slug == "?" else [f"{slug}@{br}"] if slug else ([f"{os.path.realpath(repo_dir)}@{br}"] if repo_dir else [])
            if tgts:
                return _hit("force_push", f"git push --force-with-lease origin {br}", tgts, strictAllow=True)
    return _hit("force_push", "git push --force", [f"git-force-push:{repo_dir}"])


def _is_deploy_argv(argv0: str, prog: str, args: List[str]) -> bool:
    pos, i = [], 0
    while i < len(args):
        if args[i] in _DEPLOY_VAL_FLAGS:
            i += 2; continue
        (pos.append(args[i]) if not args[i].startswith("-") else None); i += 1
    if prog in _DEPLOY_SUBCMDS:
        if prog == "aws":
            return _classify_aws([argv0] + args, [argv0] + args, "", False) is not None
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


def _extract_aws_resources(svc: str, sub: str, opt_map: Dict[str, List[str]], pos_args: List[str]) -> List[str]:
    if svc == "s3":
        if sub in ("rm", "rb"):
            return pos_args if (pos_args and all(p.startswith("s3://") and len(p) > 5 for p in pos_args)) else []
        if sub == "mv":
            s3_args = [p for p in pos_args if p.startswith("s3://") and len(p) > 5]
            return s3_args if (len(pos_args) == 2 and pos_args[0].startswith("s3://") and s3_args) else []
        if sub == "sync":
            return [pos_args[1]] if (len(pos_args) == 2 and pos_args[1].startswith("s3://") and len(pos_args[1]) > 5) else []
        return []
    if pos_args:
        return []
    if svc in ("events", "scheduler"):
        ks = ("--name",) if sub == "delete-event-bus" else ("--rule", "--name", "--schedule-name", "--archive-name", "--connection-name", "--api-destination-name")
        for k in ks:
            if opt_map.get(k):
                return opt_map[k]
        return []
    if svc == "iam":
        res: List[str] = []
        for k in ("--role-name", "--user-name", "--group-name", "--instance-profile-name", "--open-id-connect-provider-arn", "--saml-provider-arn"):
            res.extend(opt_map.get(k) or [])
        if sub.startswith(("attach-", "put-")):
            res.extend(opt_map.get("--policy-arn") or opt_map.get("--policy-name") or [])
        if res:
            return res
        return opt_map.get("--policy-arn") or opt_map.get("--policy-name") or []
    if svc == "cloudformation":
        return opt_map.get("--stack-name") or opt_map.get("--stack-set-name") or opt_map.get("--change-set-name") or []
    if svc == "ecs":
        if "task-definition" in sub:
            return opt_map.get("--task-definition") or []
        clusters = opt_map.get("--cluster") or []
        if "task" in sub and "service" not in sub:
            tasks = opt_map.get("--task") or opt_map.get("--tasks") or []
            return [f"{c}/{t}" for c in clusters for t in tasks] if (clusters and tasks) else tasks
        svcs = opt_map.get("--service") or opt_map.get("--services") or []
        if clusters and svcs:
            return [f"{c}/{s}" for c in clusters for s in svcs]
        return svcs or clusters
    if svc == "lambda":
        return opt_map.get("--function-name") or []
    for k in (
        "--bucket", "--repository-name", "--secret-id", "--log-group-name", "--table-name",
        "--queue-url", "--topic-arn", "--db-instance-identifier", "--db-cluster-identifier",
        "--cluster-identifier", "--domain-name", "--distribution-id", "--hosted-zone-id",
        "--key-id", "--alias-name",
    ):
        if opt_map.get(k):
            return opt_map[k]
    out: List[str] = []
    for k, vals in opt_map.items():
        if k in ("--version-id", "--revision", "--client-request-token"):
            continue
        if k in ("--name", "--names", "--arn", "--arns", "--id", "--ids") or k.endswith(("-name", "-names", "-id", "-ids", "-arn", "-arns", "-identifier", "-identifiers")):
            out.extend(vals)
    return out


def _classify_aws(argv: List[str], raw_argv: List[str], cur_cwd: str, idx_is_main: bool) -> Optional[Hit]:
    env_map: Dict[str, str] = {}
    env_clean = True
    k_idx = 0
    while k_idx < len(raw_argv) and _ENV_ASSIGN_RE.match(raw_argv[k_idx]):
        ek, _, ev = raw_argv[k_idx].partition("=")
        if ek not in _AWS_SAFE_ENV_KEYS:
            env_clean = False
        env_map[ek] = ev
        k_idx += 1
    if raw_argv[k_idx:] != argv:
        env_clean = False

    profiles: List[str] = []
    inline_prof = (env_map.get("AWS_PROFILE") or env_map.get("AWS_DEFAULT_PROFILE") or "").strip()
    if inline_prof:
        profiles.append(inline_prof)
    svc = sub = ""
    has_endpoint = has_opaque = has_dry_run = has_no_dry_run = has_skeleton = has_help = has_delete_flag = bad_parse = False
    opt_map: Dict[str, List[str]] = {}
    pos_args: List[str] = []
    all_vals: List[str] = []
    i, n = 1, len(argv)
    while i < n:
        t = argv[i]
        opt, val, step, has_v = _opt_val(argv, i)
        if opt in _AWS_GLOBAL_VAL_FLAGS:
            if not has_v or (step == 2 and val.startswith("-") and opt != "--query"):
                bad_parse = True; i += 1; continue
            if opt == "--profile":
                profiles.append(val.strip())
            elif opt == "--endpoint-url":
                has_endpoint = True
            all_vals.append(val)
            i += step; continue
        if opt in _AWS_GLOBAL_BOOL_FLAGS:
            if opt in ("--version", "-h", "--help"):
                has_help = True
            i += 1; continue
        if not svc:
            if t.startswith("-"):
                bad_parse = True
            else:
                svc = t.lower()
            i += 1; continue
        if not sub:
            if t.startswith("-"):
                bad_parse = True
            else:
                sub = t.lower()
            i += 1; continue
        if opt in ("--dry-run", "--dryrun", "--no-dry-run", "--no-dryrun", "--generate-cli-skeleton", "--delete", "-h", "--help"):
            has_dry_run = has_dry_run or (opt in ("--dry-run", "--dryrun"))
            has_no_dry_run = has_no_dry_run or (opt in ("--no-dry-run", "--no-dryrun"))
            has_skeleton = has_skeleton or (opt == "--generate-cli-skeleton")
            has_delete_flag = has_delete_flag or (opt == "--delete")
            has_help = has_help or (opt in ("-h", "--help"))
            i += 1; continue
        if opt in ("--cli-input-json", "--cli-input-yaml"):
            has_opaque = True
            i += step if has_v else 1; continue
        if t.startswith("--"):
            if "=" in t:
                fk, fv = t.split("=", 1)
                opt_map.setdefault(fk, []).append(fv)
                all_vals.append(fv)
                i += 1; continue
            vals: List[str] = []
            j = i + 1
            while j < n and not argv[j].startswith("-"):
                vals.append(argv[j])
                all_vals.append(argv[j])
                j += 1
            opt_map.setdefault(t, []).extend(vals)
            i = j; continue
        if t.startswith("-"):
            bad_parse = True; i += 1; continue
        pos_args.append(t)
        all_vals.append(t)
        i += 1

    if has_help or has_skeleton or (has_dry_run and not has_no_dry_run) or not svc or not sub:
        return None
    if (
        svc in ("sts", "configure", "help", "history", "pricing")
        or (svc == "sso" and sub in ("login", "logout", "list-accounts", "list-account-roles", "get-role-credentials"))
        or (svc == "ecr" and sub in ("get-login-password", "get-authorization-token"))
        or (svc == "s3" and sub == "ls")
        or sub == "tail"
        or sub.startswith(_AWS_READ_PREFIXES)
    ):
        return None

    kind = ""
    if sub.startswith(_AWS_DELETE_PREFIXES) or (svc in ("s3", "s3api") and sub in ("rm", "rb")) or (svc == "s3" and sub == "mv" and pos_args[:1] and pos_args[0].startswith("s3://")):
        kind = "aws-delete"
    elif (
        svc == "deploy"
        or sub in _DEPLOY_SUBCMDS["aws"]
        or sub in ("update-function-configuration", "publish-version", "create-invalidation")
        or (svc == "cloudformation" and sub in ("deploy", "execute-change-set", "create-stack", "update-stack", "update-stack-set", "import-stacks-to-stack-set"))
        or (svc == "s3" and sub == "sync" and has_delete_flag)
        or (svc in ("iam", "organizations", "kms", "sso-admin") and (sub.startswith(("put-", "attach-", "create-policy", "set-default-policy-version", "add-role-to-", "add-user-to-")) or sub == "update-assume-role-policy"))
        or (sub.startswith("put-") and sub.endswith("-policy"))
        or sub == "put-permission"
    ):
        kind = "aws-deploy"
    else:
        return None

    uniq_profs = {p for p in profiles if p}
    prof_conflict = len(uniq_profs) > 1 or any(not p for p in profiles)
    inherited_prof = (os.environ.get("AWS_PROFILE") or os.environ.get("AWS_DEFAULT_PROFILE") or "").strip()
    eff_prof = next(iter(uniq_profs)) if len(uniq_profs) == 1 else (inherited_prof or "default")
    m_pa = _AWS_ACCT_IN_PROF_RE.search(eff_prof)
    prof_acct = m_pa.group(1) if m_pa else ""
    arn_accts = sorted({m.group(1) for v in all_vals for m in _AWS_ARN_RE.finditer(v)})
    resources = [r.strip() for r in _extract_aws_resources(svc, sub, opt_map, pos_args) if r.strip() and not r.strip().startswith("-")]
    aws_tgt = f"aws:{eff_prof}"
    tgts = [aws_tgt] + ([f"aws:{prof_acct}"] if prof_acct and f"aws:{prof_acct}" != aws_tgt else [])
    strict_ok = bool(
        idx_is_main and env_clean and not bad_parse and not prof_conflict and not has_endpoint and not has_opaque and bool(resources)
    )
    return _hit(
        "deploy",
        f"aws {svc} {sub}",
        tgts,
        displayHint=aws_tgt,
        postKind=kind,
        awsProfile=eff_prof,
        awsProfileAccount=prof_acct,
        awsArnAccounts=arn_accts,
        awsResources=resources,
        strictAllow=strict_ok,
    )


def _deploy_hit(label: str, cur_cwd: str, strict_ok: bool) -> Hit:
    slug = _resolve_origin_slug(cur_cwd)
    return _hit("deploy", label, [slug, cur_cwd] if slug else [cur_cwd], strictAllow=strict_ok)


def _detect_bash_hits(
    cmd: str, cwd: str, depth: int = 0, ext_hdocs: Optional[List[HDoc]] = None,
    bot_check: BotThreadChecker = None, deadline: Optional[float] = None,
) -> List[Hit]:
    if not cmd or not cmd.strip():
        return []
    if depth > 4:
        return [_hit("deploy", "nested-shell", ["shell:max-depth"])]
    segs, cmd_subs, malformed, hdocs = _split_shell(cmd, ext_hdocs)
    non_empty = [s for s in segs if s[0] or s[2] or s[3] or s[4]]
    main_idx = -1
    if depth == 0 and not malformed and not cmd_subs:
        if len(non_empty) == 1:
            main_idx = 0
        elif len(non_empty) == 2 and non_empty[0][0][:1] == ["cd"] and len(non_empty[0][0]) == 2 and not any(non_empty[0][2:5]) and non_empty[1][1] == "&&":
            main_idx = 1
        if main_idx >= 0 and (non_empty[main_idx][2] or non_empty[main_idx][3] or len(non_empty[main_idx][4]) > 1 or (non_empty[main_idx][4] and not non_empty[main_idx][4][0][2])):
            main_idx = -1

    hits: List[Hit] = []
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
            nested = [" ".join(args)] if prog == "eval" else [hb for hb, _, _ in hds]
            if prog in _SHELL_NAMES:
                c_idx = next((ai for ai, a in enumerate(args) if (a == "-c" or (a.startswith("-") and not a.startswith("--") and "c" in a[1:])) and ai + 1 < len(args)), -1)
                if c_idx >= 0:
                    nested.insert(0, args[c_idx + 1])
                else:
                    s_pos = [a for a in args if not a.startswith("-")]
                    if s_pos and _is_deploy_argv(s_pos[0], os.path.basename(s_pos[0]), s_pos[1:]):
                        hits.append(_deploy_hit(f"{prog} {s_pos[0]}", cur_cwd, bool(single_clean and not hds)))
            hits.extend(dict(sh_hit, strictAllow=False) for nc in nested for sh_hit in _detect_bash_hits(nc, cur_cwd, depth + 1))
            continue
        h = (
            _classify_gh(argv, cur_cwd, single_clean, hds, (bot_check if depth == 0 else None), deadline, had_prefix or depth > 0)
            if prog == "gh"
            else (_classify_git(argv, cur_cwd, single_clean) if prog == "git" else (_classify_aws(argv, raw_argv, cur_cwd, bool(idx == main_idx and depth == 0)) if prog == "aws" else None))
        )
        if h is not None:
            hits.append(h)
        elif prog != "aws" and _is_deploy_argv(argv0, prog, args):
            hits.append(_deploy_hit(f"{prog} deploy", cur_cwd, single_clean))

    hits.extend(dict(sh_hit, strictAllow=False) for sub_cmd in cmd_subs for sh_hit in _detect_bash_hits(sub_cmd, cur_cwd, depth + 1, hdocs))
    return hits


def _s(d: dict, *ks: str) -> str:
    return str(next((d[k] for k in ks if d.get(k)), "")).strip()


def _extract_mcp_targets(tool_name: str, ti: dict) -> Tuple[List[str], bool]:
    o, r = _s(ti, "owner"), _s(ti, "repo")
    pn = _s(ti, "pullNumber", "pull_number", "issue_number")
    tgts = ([f"{o}/{r}#{pn}" if pn.isdigit() else f"{o}/{r}"] if (o and r) else []) + [
        ti[k].strip() for k in ("channel", "channel_id", "channelId", "room_id", "to", "id", "issueId", "issue_id", "identifier", "session_id") if isinstance(ti.get(k), str) and ti[k].strip()
    ]
    team = _s(ti, "team", "teamId", "teamName")
    if team and not any(ti.get(k) for k in ("id", "issueId", "issue_id", "identifier")):
        tgts.append(f"linear-team:{team}")
    elif not tgts and "linear" in tool_name.lower() and "create_issue_label" in tool_name.lower():
        tgts.append("linear-workspace")
    return (tgts, True) if tgts else ([tool_name], False)


def _detect_mcp_hits(tool_name: str, ti: object, bot_check: BotThreadChecker = None) -> List[Hit]:
    m_rem = _MCP_REMOTE_SESSION_RE.fullmatch(tool_name)
    if m_rem:
        tgts, concrete = _extract_mcp_targets(tool_name, ti if isinstance(ti, dict) else {})
        return [] if m_rem.group(1) != "delete_session" else [_hit("deploy", tool_name, tgts, strictAllow=concrete)]
    tl, st_l = tool_name.lower(), ""
    if _MCP_READONLY_RE.search(tl) or _MCP_DRAFT_SAFE_RE.search(tl) or "add_comment_to_pending_review" in tl:
        return []
    if not isinstance(ti, dict):
        return [_hit("external_post", tool_name, [tool_name])]
    bot_reply_free = bool(
        "reply_to_pull" in tl
        and bot_check
        and set(ti) <= {"owner", "repo", "pullNumber", "commentId", "body"}
        and "@" not in _s(ti, "body")
        and bot_check(*(_s(ti, k) for k in ("owner", "repo", "pullNumber", "commentId")))
    )
    if "auto_merge" in tl:
        return [_hit("merge", tool_name, ["gh-pr-merge:auto"])]
    if "merge_diff" in tl:
        return [_hit("merge", tool_name, ["linear-diff-merge:unbound"])]
    if "merge_pull_request" in tl:
        o, r = _s(ti, "owner"), _s(ti, "repo")
        pn, sha = _s(ti, "pullNumber", "pull_number"), _s(ti, "sha").lower()
        if not FULL_HEX_OID_RE.fullmatch(sha):
            return [_hit("merge", tool_name, ["gh-pr-merge:missing-match-head-commit"])]
        return [_hit("merge", tool_name, [_merge_key(f"{o}/{r}", pn, sha)], displayHint=f"{o}/{r}#{pn}", strictAllow=True)] if (o and r and pn.isdigit()) else [_hit("merge", tool_name, ["gh-pr-merge:non-standard"])]
    if "linear" in tl and re.search(r"(?:save_issue|update_issue)", tl):
        has_id = bool(ti.get("id") or ti.get("issueId") or ti.get("issue_id"))
        st_l = _s(ti, "state", "status", "stateName").lower()
        need_ext, m_kind = not (has_id and st_l not in _LINEAR_TERMINAL_STATES), ("close" if (has_id and st_l in _LINEAR_TERMINAL_STATES) else "post")
    elif "github" in tl and "issue_write" in tl:
        closing = _s(ti, "state").lower() == "closed"
        need_ext, m_kind = (closing or _s(ti, "method").lower() == "create"), ("close" if closing else "post")
    elif "github" in tl and "update_issue" in tl:
        need_ext, m_kind = (_s(ti, "state").lower() == "closed"), "close"
    elif ("calendar" in tl or "gcal" in tl) and re.search(r"(?:create_event|update_event|patch_event)", tl):
        need_ext, m_kind = bool(ti.get("attendees")), "post"
    elif "linear" in tl and "create_issue_label" in tl:
        need_ext, m_kind = True, "label"
    elif "reply_to_pull" in tl:
        need_ext, m_kind = True, "reply"
    else:
        ev = _s(ti, "event", "decision").upper()
        m_kind = {"": "post", "COMMENT": "post", "APPROVE": "approve", "REQUEST_CHANGES": "request_changes", "APPROVED": "approve", "CHANGESREQUESTED": "request_changes", "COMMENTED": "post"}.get(ev, "unknown-event") if "review" in tl else "post"
        need_ext = bool(_MCP_EXT_WRITE_RE.search(tl))
    if not need_ext:
        return []
    tgts, concrete = ([str(ti["urlOrId"]).strip()], True) if ("submit_diff_review" in tl and _s(ti, "urlOrId")) else _extract_mcp_targets(tool_name, ti)
    lbl_name = _s(ti, "name")
    rep_cid = _s(ti, "commentId", "comment_id", "in_reply_to")
    if m_kind == "close":
        m_parts: Optional[List[str]] = [f"S:{st_l or _s(ti, 'state_reason').replace('_',' ')}"]
    elif m_kind == "label":
        m_parts = [lbl_name] if lbl_name else None
    elif m_kind == "reply":
        m_parts = [rep_cid] if rep_cid.isdigit() else None
    else:
        m_parts = []
    # Linear の既存 Issue への、人のメンションが無い新規コメント（進捗・確認記録）は承認不要（save_issue の非完了更新と同じ粒度）
    lc = re.fullmatch(r"mcp__(?:claude_ai_)?linear__(?:save|create)_comment", tl)
    free = bool(bot_reply_free or (lc and _s(ti, "issueId") and set(ti) <= {"issueId", "body"} and not re.search(r"@\w|<\s*user|/profiles/", _s(ti, "body"), re.I)))
    return [_hit("external_post", tool_name, tgts, postKind=m_kind, postParts=m_parts, strictAllow=concrete, noAsk=bool(lc), free=free)]


def _invocation_key(payload: dict, fallback_cwd: str = "") -> str:
    tu = _s(payload, "tool_use_id")
    if tu:
        return f"tu:{tu}"
    raw_cwd = str(payload.get("cwd") or fallback_cwd or os.getcwd())
    canon_in = json.dumps(payload.get("tool_input"), ensure_ascii=False, sort_keys=True, separators=(",", ":"), default=str)
    seed = "\0".join((_s(payload, "session_id"), os.path.realpath(raw_cwd) if raw_cwd else "", _s(payload, "tool_name"), canon_in))
    return "fb:" + hashlib.sha256(seed.encode("utf-8")).hexdigest()[:24]


def _emit_decision(decision: str, reason: str) -> None:
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": decision, "permissionDecisionReason": " ".join(reason.split())}}, ensure_ascii=False))


def _expand_home(p: str) -> str:
    home = os.path.expanduser("~")
    if p in ("$HOME", "${HOME}"):
        return home
    if p.startswith("$HOME/"):
        return home + p[5:]
    if p.startswith("${HOME}/"):
        return home + p[7:]
    return os.path.expanduser(p)


def _is_trusted_yt_script(candidate: str) -> bool:
    if not candidate:
        return False
    cand_real = os.path.realpath(candidate)
    own_yt = os.path.realpath(os.path.join(plugin_root(), "scripts", "yt.py"))
    if cand_real == own_yt:
        return True
    own_pkg = os.path.dirname(os.path.dirname(os.path.dirname(own_yt)))
    cand_pkg = os.path.dirname(os.path.dirname(os.path.dirname(cand_real)))
    return (
        os.path.basename(own_pkg) == "your-turn"
        and cand_pkg == own_pkg
        and cand_real.endswith(os.sep + os.path.join("scripts", "yt.py"))
        and os.path.isfile(cand_real)
    )


def _is_yt_exec_cmd(cmd: str, cwd: str = "") -> bool:
    """プラグイン自身の単一 `yt exec <ref>` / `python3 [-B] <plugin>/scripts/yt.py exec <ref>`（先頭 `cd <dir> &&`・末尾 `2>&1` 許容）か判定する。"""
    s = re.sub(r"\s+2>&1\s*$", "", (cmd or "").strip())
    if not s or any(ch in s for ch in ("\n", ";", "|", "`", "$(", ">", "<")):
        return False
    base_dir = cwd or os.getcwd()
    if "&&" in s:
        if s.count("&&") != 1:
            return False
        cd_part, s = s.split("&&", 1)
        try:
            cd_toks = shlex.split(cd_part.strip())
        except ValueError:
            return False
        if len(cd_toks) != 2 or cd_toks[0] != "cd" or cd_toks[1].startswith("-") or "$" in _expand_home(cd_toks[1]):
            return False
        cd_target = _expand_home(cd_toks[1])
        base_dir = cd_target if os.path.isabs(cd_target) else os.path.join(base_dir, cd_target)
        s = s.strip()
    if "&" in s:
        return False
    try:
        toks = shlex.split(s)
    except ValueError:
        return False
    if len(toks) < 3:
        return False
    head = os.path.basename(toks[0])
    if head in ("yt", "yt.py"):
        script_tok, rest = _expand_home(toks[0]), toks[1:]
        if "$" in script_tok:
            return False
        if "/" in script_tok:
            candidate = script_tok if os.path.isabs(script_tok) else os.path.join(base_dir, script_tok)
        else:
            candidate = shutil.which(script_tok) or ""
            if not candidate and script_tok == "yt":
                fb = os.path.expanduser("~/.local/bin/yt")
                if os.path.exists(fb):
                    candidate = fb
    elif head in ("python", "python3"):
        idx = 1
        while idx < len(toks) and toks[idx] in ("-B", "-u", "-E"):
            idx += 1
        if idx >= len(toks) or os.path.basename(toks[idx]) != "yt.py":
            return False
        script_tok, rest = _expand_home(toks[idx]), toks[idx + 1 :]
        if "$" in script_tok:
            return False
        candidate = script_tok if os.path.isabs(script_tok) else os.path.join(base_dir, script_tok)
    else:
        return False
    return _is_trusted_yt_script(candidate) and len(rest) >= 2 and rest[0] == "exec" and not rest[1].startswith("-")


def _run(fetchers: Optional[Fetchers] = None, bot_check: BotThreadChecker = None) -> int:
    if not os.path.isfile(config_paths()[0]):
        return 0
    raw = sys.stdin.read()
    if not raw.strip():
        sys.stderr.write("stop-gate: empty hook input\n"); return 1
    try: payload = json.loads(raw)
    except ValueError as e: sys.stderr.write(f"stop-gate: invalid json: {e}\n"); return 1
    if not isinstance(payload, dict):
        sys.stderr.write("stop-gate: hook input must be a JSON object\n"); return 1
    tname, ti = _s(payload, "tool_name"), payload.get("tool_input")
    cwd, dl = os.path.realpath(str(payload.get("cwd") or os.getcwd())), time.monotonic() + 7.0
    if tname == "Bash" and isinstance(ti, dict) and _is_yt_exec_cmd(str(ti.get("command") or ""), cwd):
        _emit_decision("allow", "yt.py exec は承認記録を構造化データで直接検証して実行します。")
        return 0
    hits = _detect_bash_hits(str(ti.get("command") or ""), cwd, bot_check=bot_check, deadline=dl) if (tname == "Bash" and isinstance(ti, dict)) else (_detect_mcp_hits(tname, ti, bot_check) if tname.startswith("mcp__") else [])
    me = (fetchers or {}).get("me")
    hits = [h for h in hits if not (h.get("selfOnly") and me and h["selfOnly"] == {str(me()).lower()} - {""})]
    if not hits:
        return 0
    na = any(h.get("noAsk") for h in hits)
    if len(hits) != 1 or not hits[0].get("strictAllow"):
        labels = ", ".join(dict.fromkeys(str(h.get("label") or h["action"]) for h in hits))
        _emit_decision("deny" if na else "ask", NO_ASK * na + f"{labels}: ボードの承認は、対象を明示した単一の操作（先頭の cd <dir> &&・\"$(cat <<'EOF'...)\"・末尾 2>&1 は可。PR マージは --match-head-commit <40桁SHA> 付き）にだけ使えます。"
                       f"1 操作ずつに分け、ボードの TODO に choiceBindings の選択肢を載せて選ばれたら `{GRANT}` で通ります（人がその場で許可するならこの確認で Yes）。")
        return 0
    decision, reason = gate(hits[0], _invocation_key(payload, cwd), _s(payload, "tool_use_id"), _s(payload, "transcript_path"), fetchers=fetchers, deadline=dl)
    if hits[0].get("free") and decision != "allow":
        return 0
    na = na and decision == "ask"
    _emit_decision("deny" if na else decision, NO_ASK * na + reason)
    return 0


def _run_post(failure: bool = False) -> int:
    try:
        if os.path.isfile(config_paths()[0]):
            raw = sys.stdin.read()
            payload = json.loads(raw) if raw.strip() else {}
            if isinstance(payload, dict) and payload:
                err = _s(payload, "error")
                # 失敗のうち、送信先が受け付けなかったと分かるものだけ未実行に戻す。それ以外は結果不明（送信先を読み直すまで止める）
                not_run = not payload.get("is_interrupt") and not UNKNOWN_ERROR_RE.search(err) and bool(NOT_RUN_ERROR_RE.search(err))
                outcome = "done" if not failure else ("pending" if not_run else "unknown")
                finish(_invocation_key(payload, os.getcwd()), outcome)
                record_commit_from_post(payload, require_recent_ref=failure)
    except Exception as e:
        sys.stderr.write(f"stop-gate-post warning: {e}\n")
    return 0

def main_post() -> int: return _run_post(False)
def main_failure() -> int: return _run_post(True)

def main(**kw) -> int:
    try:
        return _run(**kw)
    except Exception as e:
        sys.stderr.write(f"stop-gate internal error: {e}\n"); return 1
