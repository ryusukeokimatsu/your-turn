#!/usr/bin/env python3
"""W4: PreToolUse 用の停止ルール検出・承認トークン消費エンジン（hooks/stop-gate.sh から呼ばれる）。

標準入力の Claude Code PreToolUse JSON を読み、不可逆・外部露出操作（merge / force_push / deploy /
external_post）に該当する場合、ローカルの一回限り承認レコード（approval.py）を照合・消費する。
承認レコードが無ければ PreToolUse permissionDecision: "deny" の JSON を標準出力に返す。
"""

import json
import os
import re
import shlex
import subprocess
import sys
from urllib.parse import urlparse

SHELL_BINS = {"sh", "bash", "zsh", "dash", "ksh"}
SHELL_KEYWORDS = {"{", "}", "then", "do", "else", "elif", "fi", "done", "esac", "if", "while", "until", "for", "case", "select", "!"}
OPEN_BRANCH_KW = {"if", "while", "until", "for", "case", "select"}
CONT_BRANCH_KW = {"then", "do", "else", "elif"}
CLOSE_BRANCH_KW = {"fi", "done", "esac"}
TAINT_ENV_KEYS = {"GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "CDPATH"}
GIT_BUILTINS = {
    "add", "am", "apply", "bisect", "blame", "branch", "bundle", "cat-file", "check-attr",
    "check-ignore", "check-ref-format", "checkout", "cherry", "cherry-pick", "clean", "clone",
    "commit", "config", "count-objects", "describe", "diff", "difftool", "fast-export",
    "fast-import", "fetch", "filter-branch", "for-each-ref", "format-patch", "fsck", "gc",
    "grep", "hash-object", "help", "init", "log", "ls-files", "ls-remote", "ls-tree",
    "maintenance", "merge", "merge-base", "mergetool", "mv", "name-rev", "notes", "pack-objects",
    "pull", "push", "range-diff", "read-tree", "rebase", "reflog", "remote", "repack", "replace",
    "request-pull", "reset", "restore", "rev-list", "rev-parse", "revert", "rm", "send-email",
    "shortlog", "show", "show-branch", "show-ref", "sparse-checkout", "stash", "status",
    "stripspace", "submodule", "switch", "symbolic-ref", "tag", "unpack-objects", "update-index",
    "update-ref", "verify-commit", "verify-tag", "version", "whatchanged", "worktree", "write-tree",
}
KNOWN_MERGE_BOOL_LONG_OPTS = {
    "--stat", "--no-stat", "--compact-summary", "--no-compact-summary",
    "--log", "--no-log", "--squash", "--no-squash", "--commit", "--no-commit",
    "--edit", "--no-edit", "--ff", "--no-ff", "--ff-only",
    "--rerere-autoupdate", "--no-rerere-autoupdate",
    "--verify-signatures", "--no-verify-signatures", "--verify", "--no-verify",
    "--summary", "--no-summary", "--quiet", "--verbose",
    "--progress", "--no-progress", "--autostash", "--no-autostash",
    "--overwrite-ignore", "--no-overwrite-ignore", "--signoff", "--no-signoff",
    "--allow-unrelated-histories", "--no-allow-unrelated-histories",
    "--gpg-sign", "--no-gpg-sign",
}
KNOWN_MERGE_SEP_VAL_LONG_OPTS = {
    "--message", "--file", "--strategy", "--strategy-option", "--into-name", "--cleanup",
}
KNOWN_MERGE_EQ_LONG_OPTS = KNOWN_MERGE_SEP_VAL_LONG_OPTS | {"--log", "--gpg-sign", "-S"}
SCP_GITHUB_RE = re.compile(r"^(?:[^/@:\s]+@)?github\.com:([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$", re.I)
URL_GITHUB_PATH_RE = re.compile(r"^/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$")
HEREDOC_RE = re.compile(
    r"([^\n]*?)<<-?[ \t]*(['\"]?)(\w+)\2([^\n]*)\n(.*?)\n[ \t]*\3[ \t]*(?=\n|$)",
    re.S,
)


def encode_git_merge_key(kind: str, repo_id: str, ref_id: str) -> str:
    return "git-merge-v1:" + json.dumps([kind, repo_id, ref_id], ensure_ascii=False, separators=(",", ":"))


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
        return f"{pm.group(1)}/{pm.group(2)}" if pm else ""
    sm = SCP_GITHUB_RE.match(u)
    return f"{sm.group(1)}/{sm.group(2)}" if sm else ""


def origin_slug(repo_dir: str, git_dir: str = "") -> str:
    try:
        cmd = ["git"]
        if repo_dir:
            cmd += ["-C", repo_dir]
        if git_dir:
            cmd += [f"--git-dir={git_dir}"]
        if not repo_dir and not git_dir:
            return ""
        cmd += ["config", "--get", "remote.origin.url"]
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=2)
        url = (r.stdout or "").strip()
    except Exception:
        return ""
    return parse_github_origin_slug(url)


def extract_substitutions(cmd: str):
    subs = []
    n = len(cmd)
    i = 0
    in_sq = False
    in_dq = False
    while i < n:
        ch = cmd[i]
        if ch == "\\" and not in_sq and i + 1 < n:
            i += 2
            continue
        if not in_sq and not in_dq and ch == "#" and (i == 0 or cmd[i - 1] in (" ", "\t", "\n", ";", "&", "|", "(", ")")):
            nl = cmd.find("\n", i)
            i = n if nl < 0 else nl + 1
            continue
        if ch == "'" and not in_dq:
            in_sq = not in_sq
            i += 1
            continue
        if ch == '"' and not in_sq:
            in_dq = not in_dq
            i += 1
            continue
        if not in_sq and cmd.startswith("$(", i) and not cmd.startswith("$((", i):
            depth = 1
            j = i + 2
            sub_sq = False
            while j < n and depth > 0:
                c2 = cmd[j]
                if c2 == "\\" and not sub_sq and j + 1 < n:
                    j += 2
                    continue
                if c2 == "'":
                    sub_sq = not sub_sq
                elif not sub_sq and c2 == "(":
                    depth += 1
                elif not sub_sq and c2 == ")":
                    depth -= 1
                j += 1
            if depth == 0:
                subs.append(cmd[i + 2 : j - 1])
                i = j
                continue
        if not in_sq and ch == "`":
            j = i + 1
            while j < n:
                if cmd[j] == "\\" and j + 1 < n:
                    j += 2
                    continue
                if cmd[j] == "`":
                    subs.append(cmd[i + 1 : j])
                    i = j + 1
                    break
                j += 1
            else:
                i = n
            continue
        i += 1
    return subs


def process_heredocs(cmd: str):
    extra_scripts = []

    def repl(m):
        prefix, quote_ch, _tag, rest_line, body = m.groups()
        head = f"{prefix} {rest_line}"
        if re.search(r"(?:^|[|;&\s])(?:ba|z|da|k)?sh\b|\beval\b", head):
            extra_scripts.append(body)
        elif not quote_ch:
            for sub in extract_substitutions(body):
                extra_scripts.append(sub)
        return f"{prefix} {rest_line}\n"

    cleaned = HEREDOC_RE.sub(repl, cmd)
    return cleaned, extra_scripts


def _has_unquoted_function_def(cleaned: str) -> bool:
    """引用・コメントを空白に置換した上で、シェル関数定義 (`name() ...` または `function name`) の有無を返す。"""
    masked = []
    n = len(cleaned)
    i = 0
    q = None
    while i < n:
        ch = cleaned[i]
        if ch == "\\" and q != "'" and i + 1 < n:
            masked.append("  ")
            i += 2
            continue
        if q:
            if ch == q:
                q = None
            masked.append(" ")
            i += 1
            continue
        if ch == "#" and (i == 0 or cleaned[i - 1] in (" ", "\t", "\n", ";", "&", "|", "(", ")")):
            nl = cleaned.find("\n", i)
            if nl < 0:
                break
            i = nl
            continue
        if ch in ("'", '"'):
            q = ch
            masked.append(" ")
            i += 1
            continue
        masked.append(ch)
        i += 1
    s = "".join(masked)
    return bool(
        re.search(r"(?:^|[;&|\n(){}])[ \t]*function[ \t]+[A-Za-z_][A-Za-z0-9_.-]*", s)
        or re.search(r"(?:^|[;&|\n{}])[ \t]*[A-Za-z_][A-Za-z0-9_.-]*[ \t]*\([ \t]*\)", s)
    )


def split_shell_events(cleaned: str):
    events, buf, q = [], [], None
    esc = False
    n = len(cleaned)
    idx = 0
    while idx < n:
        ch = cleaned[idx]
        if esc:
            buf.append(ch)
            esc = False
            idx += 1
            continue
        if ch == "\\" and q != "'":
            buf.append(ch)
            esc = True
            idx += 1
            continue
        if q:
            buf.append(ch)
            if ch == q:
                q = None
            idx += 1
            continue
        if ch == "#" and (not buf or buf[-1] in (" ", "\t")):
            nl = cleaned.find("\n", idx)
            if nl < 0:
                break
            idx = nl
            continue
        if ch in ("'", '"'):
            q = ch
            buf.append(ch)
            idx += 1
            continue
        two = cleaned[idx : idx + 2]
        if two in ("&&", "||"):
            s = "".join(buf).strip()
            if s:
                events.append(("CMD", s, two))
            buf = []
            idx += 2
            continue
        if two == "|&":
            s = "".join(buf).strip()
            if s:
                events.append(("CMD", s, "|"))
            buf = []
            idx += 2
            continue
        if two in ("&>", ">&", "<&"):
            buf.append(two)
            idx += 2
            continue
        if ch == "(":
            s = "".join(buf).strip()
            if s:
                events.append(("CMD", s, ";"))
            buf = []
            events.append(("OPEN_SUB", "", "("))
            idx += 1
            continue
        if ch == ")":
            s = "".join(buf).strip()
            if s:
                events.append(("CMD", s, ""))
            buf = []
            events.append(("CLOSE_SUB", "", ")"))
            idx += 1
            continue
        if ch in (";", "&", "|", "\n"):
            s = "".join(buf).strip()
            if s:
                events.append(("CMD", s, ch))
            buf = []
            idx += 1
            continue
        buf.append(ch)
        idx += 1
    tail = "".join(buf).strip()
    if tail:
        events.append(("CMD", tail, ""))
    return events


def _strip_unquoted_redirections(seg: str) -> str:
    """引用符の外にあるリダイレクト（>/dev/null, 2>&1, < file 等）のみを除去し、"-m '>summary'" 等の引用引数は保持する。"""
    out = []
    n = len(seg)
    i = 0
    q = None
    while i < n:
        ch = seg[i]
        if ch == "\\" and q != "'" and i + 1 < n:
            out.append(seg[i : i + 2])
            i += 2
            continue
        if q:
            out.append(ch)
            if ch == q:
                q = None
            i += 1
            continue
        if ch in ("'", '"'):
            q = ch
            out.append(ch)
            i += 1
            continue
        # リダイレクト演算子（先頭または空白直後の [0-9]*[<>]... または &>...）
        at_word_start = i == 0 or seg[i - 1] in (" ", "\t")
        m_rd = re.match(r"^(?:\d*(?:>>?|<<?|[<>]&)|&>>?)", seg[i:]) if (at_word_start or ch in ("<", ">")) else None
        if m_rd and (at_word_start or not seg[i].isdigit()):
            i += len(m_rd.group(0))
            while i < n and seg[i] in (" ", "\t"):
                i += 1
            # 対象ワードを 1 つ消費（引用考慮）
            rq = None
            while i < n:
                rc = seg[i]
                if rc == "\\" and rq != "'" and i + 1 < n:
                    i += 2
                    continue
                if rq:
                    if rc == rq:
                        rq = None
                    i += 1
                    continue
                if rc in ("'", '"'):
                    rq = rc
                    i += 1
                    continue
                if rc in (" ", "\t"):
                    break
                i += 1
            out.append(" ")
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def unwrap_tokens(seg: str):
    cleaned_seg = _strip_unquoted_redirections(seg)
    try:
        toks = shlex.split(cleaned_seg, posix=True)
    except ValueError:
        toks = cleaned_seg.split()
    nested = []
    env_vars = {}
    env_cwd = None
    state_taint = False
    open_b = 0
    close_b = 0
    saw_cont_b = False

    def _note_kw(kw: str):
        nonlocal open_b, close_b, saw_cont_b
        if kw in OPEN_BRANCH_KW:
            open_b += 1
        elif kw in CLOSE_BRANCH_KW:
            close_b += 1
        elif kw in CONT_BRANCH_KW:
            saw_cont_b = True

    while toks and toks[0] in SHELL_KEYWORDS:
        _note_kw(toks.pop(0))
    while toks and toks[-1] == "}":
        toks.pop()

    while toks:
        t0 = toks[0]
        if t0 in SHELL_KEYWORDS:
            _note_kw(toks.pop(0))
            continue
        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", t0):
            k, v = t0.split("=", 1)
            env_vars[k] = v
            toks.pop(0)
            if not toks and any(ek in TAINT_ENV_KEYS for ek in env_vars):
                state_taint = True
            continue
        b0 = os.path.basename(t0)
        if b0 in ("export", "declare", "typeset", "readonly", "local", "unset"):
            for arg in toks[1:]:
                k = arg.split("=", 1)[0]
                if k in TAINT_ENV_KEYS or arg in TAINT_ENV_KEYS:
                    state_taint = True
            return [], nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b
        if b0 in ("source", "."):
            state_taint = True
            return [], nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b
        if b0 == "builtin":
            toks.pop(0)
            if toks and toks[0] == "--":
                toks.pop(0)
            continue
        if b0 == "env":
            toks.pop(0)
            while toks and (toks[0].startswith("-") or re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", toks[0])):
                opt = toks.pop(0)
                if opt == "--":
                    break
                if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", opt):
                    k, v = opt.split("=", 1)
                    env_vars[k] = v
                elif opt in ("-u", "--unset") and toks:
                    env_vars.pop(toks.pop(0), None)
                elif opt in ("-C", "--chdir") and toks:
                    env_cwd = toks.pop(0)
                elif opt.startswith("--chdir="):
                    env_cwd = opt.split("=", 1)[1]
                elif opt.startswith("-C") and not opt.startswith("--") and len(opt) > 2:
                    env_cwd = opt[2:]
                elif opt in ("-i", "--ignore-environment"):
                    env_vars.clear()
            continue
        if b0 in ("command", "exec", "nohup", "time"):
            toks.pop(0)
            while toks and toks[0].startswith("-"):
                opt = toks.pop(0)
                if opt == "--":
                    break
                if opt in ("-v", "-V"):
                    return [], nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b
            continue
        if b0 == "sudo":
            toks.pop(0)
            while toks and toks[0].startswith("-"):
                opt = toks.pop(0)
                if opt == "--":
                    break
                if opt == "-D" and toks:
                    env_cwd = toks.pop(0)
                elif opt in ("-u", "-g", "-C", "-R", "-T", "-p") and toks:
                    toks.pop(0)
            continue
        if b0 == "nice":
            toks.pop(0)
            if toks and toks[0] == "-n" and len(toks) >= 2:
                toks = toks[2:]
            elif toks and re.match(r"^-[0-9]+$", toks[0]):
                toks.pop(0)
            continue
        if b0 == "timeout":
            toks.pop(0)
            while toks and toks[0].startswith("-"):
                opt = toks.pop(0)
                if opt in ("-k", "-s", "--kill-after", "--signal") and toks:
                    toks.pop(0)
            if toks:
                toks.pop(0)
            continue
        if b0 == "xargs":
            toks.pop(0)
            while toks and toks[0].startswith("-"):
                opt = toks.pop(0)
                if opt in ("-I", "-J", "-L", "-n", "-P", "-s", "-d", "-E", "-a") and toks:
                    toks.pop(0)
            continue
        if b0 == "eval" and len(toks) >= 2:
            nested.append(" ".join(toks[1:]))
            state_taint = True
            return [], nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b
        if b0 in SHELL_BINS:
            idx = 1
            while idx < len(toks):
                arg = toks[idx]
                if arg == "-c" or (arg.startswith("-") and not arg.startswith("--") and arg.endswith("c")):
                    if idx + 1 < len(toks):
                        nested.append(toks[idx + 1])
                    return [], nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b
                if not arg.startswith("-"):
                    break
                idx += 1
        break
    return toks, nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b


def collect_all_token_lists(root_cmd: str, initial_cwd: str):
    caller_has_cdpath = bool(os.environ.get("YOUR_TURN_CALLER_CDPATH") or ("CDPATH" in os.environ))
    queue = [(root_cmd, 0, {initial_cwd if initial_cwd else ""}, False)]
    all_toks = []
    while queue:
        script, depth, start_cwds, start_taint = queue.pop(0)
        if depth > 5 or not script.strip():
            continue
        cleaned, heredoc_scripts = process_heredocs(script)
        has_func_def = _has_unquoted_function_def(cleaned)
        cur_cwds = {""} if has_func_def else set(start_cwds)
        git_tainted = True if has_func_def else start_taint
        for hs in heredoc_scripts:
            queue.append((hs, depth + 1, set(cur_cwds), git_tainted))

        after_cond = False
        branch_depth = 0
        pending_cd_or = None
        prev_op = ""
        sub_stack = []
        for ev_kind, seg, op in split_shell_events(cleaned):
            if ev_kind == "OPEN_SUB":
                sub_stack.append((set(cur_cwds), git_tainted, after_cond, branch_depth, pending_cd_or, prev_op))
                after_cond = False
                pending_cd_or = None
                prev_op = ""
                continue
            if ev_kind == "CLOSE_SUB":
                if sub_stack:
                    cur_cwds, git_tainted, after_cond, branch_depth, pending_cd_or, prev_op = sub_stack.pop()
                prev_op = op
                continue

            for sub in extract_substitutions(seg):
                queue.append((sub, depth + 1, set(cur_cwds), git_tainted))

            toks, nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b = unwrap_tokens(seg)
            branch_depth = max(0, branch_depth + open_b - close_b)
            in_branch_block = branch_depth > 0 or open_b > 0 or saw_cont_b

            # `cd /approved || exit 1; git merge ...` のように失敗分岐がシェル終了する場合は成功側の cwd に確定
            if pending_cd_or is not None and toks and toks[0] in ("exit", "return") and op in (";", "\n", ""):
                cur_cwds = pending_cd_or
                pending_cd_or = None
                after_cond = False
                prev_op = op
                continue
            pending_cd_or = None

            eff_cwds = set(cur_cwds)
            if env_cwd is not None:
                if not env_cwd or any(c in env_cwd for c in ("$", "`", "*", "?", "[")):
                    eff_cwds = {""}
                else:
                    exp_env = os.path.expanduser(env_cwd)
                    next_eff = set()
                    for c in eff_cwds:
                        if os.path.isabs(exp_env):
                            next_eff.add(os.path.realpath(exp_env))
                        elif c:
                            next_eff.add(os.path.realpath(os.path.join(c, exp_env)))
                        else:
                            next_eff.add("")
                    eff_cwds = next_eff

            child_cwds = set(eff_cwds)
            child_taint = git_tainted or state_taint or any(k in env_vars for k in TAINT_ENV_KEYS)
            if toks and os.path.basename(toks[0]) == "git":
                _s, _r, c_dirs_b, gd_b, wt_b, ov_b, bang_cmd = parse_git_invocation(toks, env_vars)
                if bang_cmd:
                    if gd_b is not None or wt_b is not None or ov_b:
                        child_taint = True
                        child_cwds = {""}
                    elif c_dirs_b:
                        next_b = set()
                        for c in child_cwds:
                            cur_b = c
                            for cd_arg in c_dirs_b:
                                cur_b = _resolve_rel(cur_b, cd_arg)
                                if not cur_b:
                                    break
                            next_b.add(cur_b or "")
                        child_cwds = next_b
                    nested.append(bang_cmd)
                    toks = []

            if toks:
                all_toks.append((toks, set(eff_cwds), dict(env_vars), git_tainted))
            for ns in nested:
                queue.append((ns, depth + 1, set(child_cwds), child_taint))

            if state_taint:
                cur_cwds = {""}
                git_tainted = True

            in_pipeline = prev_op == "|" or op == "|"
            if toks and os.path.basename(toks[0]) in ("cd", "chdir", "pushd", "popd"):
                b_cd = os.path.basename(toks[0])
                if b_cd == "popd":
                    new_c = {""}
                else:
                    cd_args = toks[1:]
                    ci = 0
                    while ci < len(cd_args) and cd_args[ci].startswith("-") and cd_args[ci] != "-":
                        if cd_args[ci] == "--":
                            ci += 1
                            break
                        ci += 1
                    cd_pos = cd_args[ci:]
                    if not cd_pos:
                        new_c = {os.path.realpath(os.path.expanduser("~"))}
                    elif (
                        len(cd_pos) >= 2
                        or cd_pos[0] == "-"
                        or any(x in cd_pos[0] for x in ("$", "`", "*", "?", "["))
                        or ((caller_has_cdpath or "CDPATH" in env_vars) and not cd_pos[0].startswith(("/", "./", "../", "~")))
                    ):
                        new_c = {""}
                    else:
                        raw_d = os.path.expanduser(cd_pos[0])
                        new_c = set()
                        for c in cur_cwds:
                            if os.path.isabs(raw_d):
                                cand = os.path.realpath(raw_d)
                            elif c:
                                cand = os.path.realpath(os.path.join(c, raw_d))
                            else:
                                cand = ""
                            new_c.add(cand if (cand and os.path.isdir(cand)) else "")
                if not in_pipeline and op == "&&" and not after_cond and not in_branch_block and "" not in new_c:
                    cur_cwds = new_c
                elif not in_pipeline and op == "||" and not after_cond and not in_branch_block and "" not in new_c:
                    pending_cd_or = new_c
                    cur_cwds = cur_cwds | new_c
                else:
                    cur_cwds = cur_cwds | new_c
            after_cond = op in ("&&", "||") or (branch_depth > 0)
            prev_op = op
    return all_toks


def strip_leading_opts(args, opts_with_val):
    i = 0
    captured = {}
    while i < len(args):
        t = args[i]
        if t == "--":
            return args[i + 1 :], captured
        if t in opts_with_val and i + 1 < len(args):
            captured[t] = args[i + 1]
            i += 2
            continue
        matched_eq = False
        for o in opts_with_val:
            if t.startswith(o + "="):
                captured[o] = t.split("=", 1)[1]
                i += 1
                matched_eq = True
                break
        if matched_eq:
            continue
        if t.startswith("-"):
            i += 1
            continue
        break
    return args[i:], captured


def parse_git_invocation(toks, env_vars: dict):
    """git グローバルオプションを解析し、(sub, rest, c_dirs, git_dir_raw, work_tree_raw, has_other_override, bang_alias) を返す。"""
    i = 1
    c_dirs = []
    git_dir_raw = env_vars.get("GIT_DIR")
    work_tree_raw = env_vars.get("GIT_WORK_TREE")
    has_other_override = any(k in env_vars for k in ("GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY"))
    aliases = {}
    opts_with_arg = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env"}
    while i < len(toks):
        t = toks[i]
        if t in ("--help", "-h"):
            return "", [], c_dirs, git_dir_raw, work_tree_raw, has_other_override, ""
        if t in opts_with_arg and i + 1 < len(toks):
            val = toks[i + 1]
            if t == "-C":
                if val != "":
                    c_dirs.append(val)
            elif t == "--git-dir":
                git_dir_raw = val
            elif t == "--work-tree":
                work_tree_raw = val
            elif t == "--config-env":
                has_other_override = True
            elif t == "-c" and "=" in val:
                k, v = val.split("=", 1)
                if k.lower().startswith("alias."):
                    aliases[k[6:]] = v
            i += 2
            continue
        if t.startswith("-C") and not t.startswith("--") and len(t) > 2:
            cand = t[3:] if t.startswith("-C=") else t[2:]
            if cand != "":
                c_dirs.append(cand)
            i += 1
            continue
        if t.startswith("-c") and not t.startswith("--") and len(t) > 2:
            kv = t[3:] if t.startswith("-c=") else t[2:]
            if "=" in kv:
                k, v = kv.split("=", 1)
                if k.lower().startswith("alias."):
                    aliases[k[6:]] = v
            i += 1
            continue
        if t.startswith("--git-dir="):
            git_dir_raw = t.split("=", 1)[1]
            i += 1
            continue
        if t.startswith("--work-tree="):
            work_tree_raw = t.split("=", 1)[1]
            i += 1
            continue
        if t.startswith("--config-env="):
            has_other_override = True
            i += 1
            continue
        if any(t.startswith(o + "=") for o in opts_with_arg):
            i += 1
            continue
        if t.startswith("-"):
            i += 1
            continue
        sub = t
        rest = toks[i + 1 :]
        if sub in aliases and sub not in GIT_BUILTINS:
            alias_val = aliases[sub].strip()
            if alias_val.startswith("!"):
                tail_str = " ".join(shlex.quote(x) for x in rest)
                return "", [], c_dirs, git_dir_raw, work_tree_raw, has_other_override, (alias_val[1:] + (" " + tail_str if tail_str else "")).strip()
            try:
                atoks = shlex.split(alias_val)
            except ValueError:
                atoks = alias_val.split()
            if atoks:
                sub = atoks[0]
                rest = atoks[1:] + rest
        return sub, rest, c_dirs, git_dir_raw, work_tree_raw, has_other_override, ""
    return "", [], c_dirs, git_dir_raw, work_tree_raw, has_other_override, ""


def _resolve_rel(base_dir: str, raw_val: str) -> str:
    if not raw_val or any(c in raw_val for c in ("$", "`", "*", "?", "[")):
        return ""
    exp = os.path.expanduser(raw_val)
    if os.path.isabs(exp):
        return os.path.realpath(exp)
    if not base_dir:
        return ""
    return os.path.realpath(os.path.join(base_dir, exp))


def _git_dir_owner_worktree(cur_dir: str, gd_resolved: str) -> str:
    """gd_resolved（.git ディレクトリまたは worktree gitdir）が属する作業ツリーまたはリポジトリのルートを返す。"""
    try:
        r = subprocess.run(
            ["git", "-C", cur_dir, f"--git-dir={gd_resolved}", "rev-parse", "--git-dir"],
            capture_output=True,
            text=True,
            timeout=2,
        )
        if r.returncode != 0:
            return ""
    except Exception:
        return ""
    if os.path.basename(gd_resolved) == ".git":
        return os.path.dirname(gd_resolved)
    # linked worktree (.git/worktrees/<name>): gitdir ファイルの内容から逆引き
    gitdir_back = os.path.join(gd_resolved, "gitdir")
    if os.path.isfile(gitdir_back):
        try:
            back_txt = open(gitdir_back, encoding="utf-8", errors="ignore").read().strip()
            if back_txt:
                back_p = back_txt if os.path.isabs(back_txt) else os.path.join(gd_resolved, back_txt)
                rp = os.path.realpath(back_p)
                return os.path.dirname(rp) if os.path.basename(rp) == ".git" else rp
        except OSError:
            return ""
    return gd_resolved


def resolve_git_merge_repo(cand_cwds: set, git_tainted: bool, c_dirs: list, git_dir_raw, work_tree_raw, has_other_override: bool):
    """候補 cwd 集合すべてについて最終的な対象リポジトリ (repo_root, slug) を求め、一意に定まるときだけ返す。"""
    if git_tainted or has_other_override or not cand_cwds or "" in cand_cwds:
        return "", ""

    resolved_pairs = set()
    for start_cwd in cand_cwds:
        cur = start_cwd
        for cd_arg in c_dirs:
            cur = _resolve_rel(cur, cd_arg)
            if not cur:
                return "", ""
        if not os.path.isdir(cur):
            return "", ""

        gd_resolved = ""
        if git_dir_raw is not None:
            gd_resolved = _resolve_rel(cur, git_dir_raw)
            if not gd_resolved or not os.path.exists(gd_resolved):
                return "", ""
            if os.path.isfile(gd_resolved):
                try:
                    txt = open(gd_resolved, encoding="utf-8", errors="ignore").read().strip()
                    if txt.startswith("gitdir:"):
                        gd_resolved = _resolve_rel(os.path.dirname(gd_resolved), txt[7:].strip())
                    else:
                        return "", ""
                except OSError:
                    return "", ""
            if not gd_resolved or not os.path.isdir(gd_resolved):
                return "", ""

        wt_resolved = ""
        if work_tree_raw is not None:
            wt_resolved = _resolve_rel(cur, work_tree_raw)
            if not wt_resolved or not os.path.isdir(wt_resolved):
                return "", ""

        if gd_resolved:
            gd_owner_root = _git_dir_owner_worktree(cur, gd_resolved)
            if not gd_owner_root:
                return "", ""
            try:
                wt_cmd = ["git", "-C", cur, f"--git-dir={gd_resolved}"]
                if wt_resolved:
                    wt_cmd.append(f"--work-tree={wt_resolved}")
                wt_cmd += ["rev-parse", "--show-toplevel"]
                r_wt = subprocess.run(wt_cmd, capture_output=True, text=True, timeout=2)
                actual_top = os.path.realpath((r_wt.stdout or "").strip()) if (r_wt.returncode == 0 and (r_wt.stdout or "").strip()) else ""
            except Exception:
                actual_top = ""
            if not actual_top or actual_top != gd_owner_root:
                return "", ""
            slug = origin_slug(cur, git_dir=gd_resolved)
            resolved_pairs.add((gd_owner_root, slug))
        else:
            try:
                r = subprocess.run(
                    ["git", "-C", cur, "rev-parse", "--show-toplevel"],
                    capture_output=True,
                    text=True,
                    timeout=2,
                )
                top = os.path.realpath((r.stdout or "").strip()) if (r.returncode == 0 and (r.stdout or "").strip()) else ""
            except Exception:
                top = ""
            if not top:
                return "", ""
            if wt_resolved and wt_resolved != top:
                return "", ""
            resolved_pairs.add((top, origin_slug(top)))

    if len(resolved_pairs) != 1:
        return "", ""
    return next(iter(resolved_pairs))


def parse_git_merge_args(rest):
    """git merge の引数を解析し、(should_skip, refs, has_unknown_opt) を返す。"""
    opts_with_sep_val = {"-m", "-F", "-s", "-X"} | KNOWN_MERGE_SEP_VAL_LONG_OPTS
    short_val_chars = set("mFsX")
    refs = []
    saw_help = False
    saw_abort = False
    has_unknown_opt = False
    after_dd = False
    idx = 0
    while idx < len(rest):
        t = rest[idx]
        if after_dd:
            refs.append(t)
            idx += 1
            continue
        if t == "--":
            after_dd = True
            idx += 1
            continue
        if t == "-":
            refs.append(t)
            idx += 1
            continue
        if t in ("--help", "-h"):
            saw_help = True
            idx += 1
            continue
        if t in ("--abort", "--quit", "--continue"):
            saw_abort = True
            idx += 1
            continue
        if t in opts_with_sep_val:
            if idx + 1 >= len(rest):
                has_unknown_opt = True
            idx += 2
            continue
        if t.startswith("--"):
            if "=" in t:
                opt_head = t.split("=", 1)[0]
                if opt_head not in KNOWN_MERGE_EQ_LONG_OPTS:
                    has_unknown_opt = True
                idx += 1
                continue
            if t not in KNOWN_MERGE_BOOL_LONG_OPTS:
                has_unknown_opt = True
            idx += 1
            continue
        if t.startswith("-") and len(t) > 2:
            if t.startswith("-S"):
                idx += 1
                continue
            took_next = False
            for pos_c, ch in enumerate(t[1:], start=1):
                if ch == "h":
                    saw_help = True
                if ch in short_val_chars:
                    if pos_c == len(t) - 1:
                        if idx + 1 >= len(rest):
                            has_unknown_opt = True
                        idx += 2
                        took_next = True
                    break
            if not took_next:
                idx += 1
            continue
        if t.startswith("-"):
            idx += 1
            continue
        refs.append(t)
        idx += 1
    should_skip = saw_help or (saw_abort and not refs and not has_unknown_opt)
    return should_skip, refs, has_unknown_opt


def detect_hits(payload: dict, fallback_cwd: str, approval_dir: str):
    tool_name = str(payload.get("tool_name") or "")
    tool_input = payload.get("tool_input") or {}
    cwd = str(payload.get("cwd") or fallback_cwd or os.getcwd())
    try:
        real_cwd = os.path.realpath(cwd)
    except OSError:
        real_cwd = cwd

    hits = []

    if tool_name == "Bash":
        command_str = str(tool_input.get("command") or "")
        token_entries = collect_all_token_lists(command_str, real_cwd)
        real_appr_dir = os.path.realpath(os.path.expanduser(approval_dir))
        has_grant = False
        for tl, _scwds, env_v, _gt in token_entries:
            joined = " ".join([f"{k}={v}" for k, v in env_v.items()] + tl)
            if (
                any(os.path.basename(x) == "approval.py" for x in tl)
                or "minted-replies.log" in joined
                or real_appr_dir in joined
                or approval_dir in joined
            ):
                has_grant = True
                break

        for toks, cand_cwds, env_vars, git_tainted in token_entries:
            prog = os.path.basename(toks[0])
            if prog != "git" and any(t in ("--help", "-h") for t in toks[1:]):
                continue

            if prog == "git":
                sub, rest, c_dirs, gd_raw, wt_raw, has_ov, _bang = parse_git_invocation(toks, env_vars)
                if sub == "merge":
                    skip_merge, refs, has_unknown_opt = parse_git_merge_args(rest)
                    if skip_merge:
                        continue
                    if has_unknown_opt:
                        targets = ["git-merge:unsupported-option"]
                        hint_disp = "unsupported-option"
                    elif not refs or "-" in refs:
                        targets = ["git-merge:explicit-ref-required"]
                        hint_disp = "explicit-ref-required"
                    elif len(refs) > 1 or refs[0] == "FETCH_HEAD":
                        targets = ["git-merge:single-ref-only"]
                        hint_disp = "single-ref-only"
                    else:
                        ref_one = refs[0]
                        repo_root, slug = resolve_git_merge_repo(cand_cwds, git_tainted, c_dirs, gd_raw, wt_raw, has_ov)
                        if not repo_root:
                            targets = ["git-merge:unresolved-cwd"]
                            hint_disp = "unresolved-cwd"
                        else:
                            targets = (
                                ([encode_git_merge_key("slug", slug.lower(), ref_one)] if slug else [])
                                + [encode_git_merge_key("dir", repo_root, ref_one)]
                            )
                            hint_disp = f"{slug}@{ref_one}" if slug else f"{repo_root}@{ref_one}"
                    hits.append(
                        {
                            "action": "merge",
                            "label": f"git merge ({' '.join(rest) or 'HEAD'})",
                            "targets": targets,
                            "displayHint": hint_disp,
                            "chainedGrant": has_grant,
                        }
                    )
                elif sub == "push":
                    if any(t in ("--help", "-h") for t in toks[1:]):
                        continue
                    is_force = False
                    for t in rest:
                        if (
                            t in ("--force", "--force-with-lease", "--force-if-includes")
                            or t.startswith("--force-with-lease=")
                            or t.startswith("--force-if-includes=")
                        ):
                            is_force = True
                        elif t.startswith("-") and not t.startswith("--") and "f" in t[1:]:
                            is_force = True
                        elif not t.startswith("-") and t.startswith("+") and len(t) > 1:
                            is_force = True
                    if is_force:
                        pdir = real_cwd
                        for cd_arg in c_dirs:
                            pdir = os.path.realpath(cd_arg if os.path.isabs(cd_arg) else os.path.join(pdir, cd_arg))
                        targets = [pdir] + [t.lstrip("+") for t in rest if not t.startswith("-")]
                        hits.append(
                            {"action": "force_push", "label": f"git push (force: {' '.join(rest)})", "targets": targets, "chainedGrant": has_grant}
                        )

            elif prog == "gh":
                rem, gcap = strip_leading_opts(toks[1:], {"-R", "--repo", "--hostname"})
                repo_val = gcap.get("-R") or gcap.get("--repo") or ""
                if len(rem) >= 1 and rem[0] == "api":
                    api_args = rem[1:]
                    method = ""
                    has_body_flag = False
                    endpoint = ""
                    body_texts = []
                    input_files = []
                    k = 0
                    while k < len(api_args):
                        a = api_args[k]
                        if a in ("-X", "--method") and k + 1 < len(api_args):
                            method = api_args[k + 1].upper()
                            k += 2
                            continue
                        if a.startswith("--method="):
                            method = a.split("=", 1)[1].upper()
                            k += 1
                            continue
                        if a.startswith("-X") and not a.startswith("--") and len(a) > 2:
                            method = a[2:].upper()
                            k += 1
                            continue
                        if a == "--input" and k + 1 < len(api_args):
                            has_body_flag = True
                            input_files.append(api_args[k + 1])
                            k += 2
                            continue
                        if a.startswith("--input="):
                            has_body_flag = True
                            input_files.append(a.split("=", 1)[1])
                            k += 1
                            continue
                        if a in ("-f", "-F", "--raw-field", "--field") and k + 1 < len(api_args):
                            has_body_flag = True
                            body_texts.append(api_args[k + 1])
                            k += 2
                            continue
                        if a.startswith(("--raw-field=", "--field=")):
                            has_body_flag = True
                            body_texts.append(a.split("=", 1)[1])
                            k += 1
                            continue
                        if a.startswith(("-f", "-F")) and not a.startswith("--") and len(a) > 2:
                            has_body_flag = True
                            body_texts.append(a[2:])
                            k += 1
                            continue
                        if a in ("-H", "--header", "-q", "--jq", "-t", "--template", "--hostname", "--cache", "-p", "--preview") and k + 1 < len(api_args):
                            k += 2
                            continue
                        if not a.startswith("-") and not endpoint:
                            endpoint = a.lstrip("/")
                        k += 1
                    eff_slug_api = repo_val or origin_slug(real_cwd)
                    if eff_slug_api and ("{owner}/{repo}" in endpoint or ":owner/:repo" in endpoint):
                        endpoint = endpoint.replace("{owner}/{repo}", eff_slug_api).replace(":owner/:repo", eff_slug_api)
                    eff_method = method or ("POST" if has_body_flag else "GET")
                    gql_sources = [command_str] + body_texts
                    if endpoint == "graphql":
                        file_refs = [x for x in input_files if x and x != "-"]
                        unresolved_gql_ref = False
                        has_var_query = False
                        for bt in body_texts:
                            k_eq, sep_eq, v_eq = bt.partition("=")
                            val_part = v_eq.strip() if sep_eq else bt.strip()
                            if val_part.startswith("@"):
                                after_at = val_part[1:].strip()
                                if after_at and after_at != "-":
                                    file_refs.append(after_at)
                            elif k_eq.strip() == "query" and "$" in val_part and "{" not in val_part:
                                has_var_query = True
                        for m_cat in re.finditer(r"(?:\bcat\s+|<[ \t]*)([^\s|;&><\"'()]+)", command_str):
                            file_refs.append(m_cat.group(1))
                        if has_var_query and not file_refs:
                            unresolved_gql_ref = True
                        for fref in file_refs:
                            if "$" in fref:
                                unresolved_gql_ref = True
                                continue
                            cand_p = os.path.expanduser(fref)
                            if not os.path.isabs(cand_p):
                                cand_p = os.path.join(real_cwd, cand_p)
                            if os.path.isfile(cand_p):
                                try:
                                    with open(cand_p, encoding="utf-8", errors="ignore") as gf:
                                        gql_sources.append(gf.read(65536))
                                except OSError:
                                    unresolved_gql_ref = True
                            else:
                                unresolved_gql_ref = True
                        if unresolved_gql_ref or re.search(r"\b(?:mergePullRequest|enablePullRequestAutoMerge|enqueuePullRequest)\b", "\n".join(gql_sources)):
                            hits.append(
                                {
                                    "action": "merge",
                                    "label": "gh api graphql (merge/auto-merge/enqueue)",
                                    "targets": ["gh-graphql-merge"],
                                    "chainedGrant": has_grant,
                                }
                            )
                    m_merge = re.match(r"^repos/([^/]+)/([^/]+)/pulls/(\d+)/merge$", endpoint)
                    m_post = re.match(r"^repos/([^/]+)/([^/]+)/(?:pulls/(\d+)/(?:reviews|comments)|issues(?:/(\d+)(?:/comments)?)?)$", endpoint)
                    if m_merge and eff_method in ("PUT", "POST"):
                        o, r, num = m_merge.groups()
                        hits.append(
                            {
                                "action": "merge",
                                "label": f"gh api {endpoint}",
                                "targets": [f"{o}/{r}#{num}", f"https://github.com/{o}/{r}/pull/{num}"],
                                "chainedGrant": has_grant,
                            }
                        )
                    elif m_post and eff_method in ("POST", "PUT", "PATCH", "DELETE"):
                        o, r, pnum, inum = m_post.groups()
                        num = pnum or inum
                        tgts = [f"{o}/{r}#{num}"] if num else [f"{o}/{r}"]
                        hits.append(
                            {"action": "external_post", "label": f"gh api {eff_method} {endpoint}", "targets": tgts, "chainedGrant": has_grant}
                        )

                elif len(rem) >= 2:
                    dom, verb = rem[0], rem[1]
                    rest = rem[2:]
                    val_opts = {
                        "-b", "--body", "-F", "--body-file", "-t", "--title",
                        "--match-head-commit", "--target", "--notes", "--notes-file",
                        "--reviewer", "--assignee", "-l", "--label", "--comment",
                        "-A", "--author-email",
                    }
                    if not (dom == "pr" and verb in ("review", "merge")):
                        val_opts.update({"-a", "-r"})
                    if dom == "pr" and verb == "close":
                        val_opts.add("-c")
                    pos = []
                    j = 0
                    while j < len(rest):
                        t = rest[j]
                        if t in ("-R", "--repo") and j + 1 < len(rest):
                            repo_val = rest[j + 1]
                            j += 2
                            continue
                        if t.startswith("--repo="):
                            repo_val = t.split("=", 1)[1]
                            j += 1
                            continue
                        if t in val_opts and j + 1 < len(rest):
                            j += 2
                            continue
                        if not t.startswith("-"):
                            pos.append(t)
                        j += 1

                    eff_slug = repo_val or origin_slug(real_cwd)
                    targets = []
                    for p in pos:
                        if p.startswith("https://github.com/"):
                            targets.append(p)
                        elif p.isdigit() and eff_slug:
                            targets.append(f"{eff_slug}#{p}")
                        elif not p.isdigit():
                            targets.append(p)
                    if not targets:
                        targets.append(eff_slug if eff_slug else f"gh:{real_cwd}")

                    if dom == "pr" and verb == "merge":
                        if pos:
                            m_tgts = []
                            for p in pos:
                                if p.startswith("https://github.com/"):
                                    m_tgts.append(p)
                                elif p.isdigit() and eff_slug:
                                    m_tgts.append(f"{eff_slug}#{p}")
                                else:
                                    m_tgts.append(f"gh-pr-merge-arg:{eff_slug or real_cwd}:{p}")
                        else:
                            m_tgts = [f"gh-pr-merge-current:{eff_slug or real_cwd}"]
                        hits.append(
                            {
                                "action": "merge",
                                "label": f"gh pr merge ({' '.join(pos) or eff_slug or 'current'})",
                                "targets": m_tgts,
                                "chainedGrant": has_grant,
                            }
                        )
                    elif dom == "pr" and verb in ("comment", "review", "close"):
                        p_tgts = targets if pos else [f"gh-pr-current:{eff_slug or real_cwd}"]
                        hits.append({"action": "external_post", "label": f"gh pr {verb}", "targets": p_tgts, "chainedGrant": has_grant})
                    elif dom == "issue" and verb in ("create", "comment", "close", "delete"):
                        hits.append({"action": "external_post", "label": f"gh issue {verb}", "targets": targets, "chainedGrant": has_grant})
                    elif dom == "release" and verb in ("create", "delete"):
                        rel_tgts = [f"gh-release:{eff_slug}"] if eff_slug else [f"gh-release:{real_cwd}"]
                        for p in pos:
                            if eff_slug:
                                rel_tgts.append(f"{eff_slug}@{p}")
                        hits.append({"action": "deploy", "label": f"gh release {verb}", "targets": rel_tgts, "chainedGrant": has_grant})

            elif prog == "terraform":
                rem, tcap = strip_leading_opts(toks[1:], {"-chdir"})
                tdir = real_cwd
                if "-chdir" in tcap:
                    c = tcap["-chdir"]
                    tdir = os.path.realpath(c if os.path.isabs(c) else os.path.join(real_cwd, c))
                if rem and rem[0] in ("apply", "destroy"):
                    hits.append({"action": "deploy", "label": f"terraform {rem[0]}", "targets": [f"terraform:{tdir}", tdir], "chainedGrant": has_grant})

            elif prog == "kubectl":
                rem, _ = strip_leading_opts(toks[1:], {"-n", "--namespace", "--context", "--cluster", "--user", "--kubeconfig", "-s", "--server"})
                if rem and (rem[0] in ("apply", "delete", "patch") or rem[:2] == ["rollout", "restart"]):
                    hits.append(
                        {"action": "deploy", "label": f"kubectl {' '.join(rem[:2])}", "targets": [f"kubectl:{real_cwd}", real_cwd], "chainedGrant": has_grant}
                    )

            elif prog == "helm":
                rem, _ = strip_leading_opts(toks[1:], {"-n", "--namespace", "--kube-context", "--kubeconfig"})
                if rem and rem[0] in ("upgrade", "install", "uninstall"):
                    hits.append({"action": "deploy", "label": f"helm {rem[0]}", "targets": [f"helm:{real_cwd}", real_cwd], "chainedGrant": has_grant})

            elif prog in ("fly", "flyctl", "cdk", "serverless", "sls"):
                rem, _ = strip_leading_opts(toks[1:], {"-c", "--config", "-a", "--app", "--stage", "--region", "--profile"})
                if rem and rem[0] == "deploy":
                    hits.append({"action": "deploy", "label": f"{prog} deploy", "targets": [f"{prog}:{real_cwd}", real_cwd], "chainedGrant": has_grant})

            elif prog == "wrangler":
                rem, _ = strip_leading_opts(toks[1:], {"-c", "--config", "-e", "--env"})
                if rem and rem[0] in ("deploy", "publish"):
                    hits.append({"action": "deploy", "label": f"wrangler {rem[0]}", "targets": [f"wrangler:{real_cwd}", real_cwd], "chainedGrant": has_grant})

            elif prog == "vercel":
                rem, _ = strip_leading_opts(toks[1:], {"--cwd", "--scope", "-t", "--token"})
                if not rem or rem[0] == "deploy" or "--prod" in toks[1:]:
                    hits.append({"action": "deploy", "label": "vercel deploy", "targets": [f"vercel:{real_cwd}", real_cwd], "chainedGrant": has_grant})

            elif prog == "pulumi":
                rem, pcap = strip_leading_opts(toks[1:], {"-C", "--cwd", "-s", "--stack"})
                pdir = os.path.realpath(pcap.get("-C") or pcap.get("--cwd") or real_cwd)
                if rem and rem[0] in ("up", "destroy"):
                    hits.append({"action": "deploy", "label": f"pulumi {rem[0]}", "targets": [f"pulumi:{pdir}", pdir], "chainedGrant": has_grant})

            elif prog == "gcloud":
                rem, _ = strip_leading_opts(toks[1:], {"--project", "--account", "--configuration", "--region", "--zone"})
                if len(rem) >= 2 and rem[0] in ("run", "app") and rem[1] == "deploy":
                    hits.append({"action": "deploy", "label": f"gcloud {rem[0]} deploy", "targets": [f"gcloud:{real_cwd}", real_cwd], "chainedGrant": has_grant})

            elif prog == "aws":
                rem, _ = strip_leading_opts(toks[1:], {"--profile", "--region", "--endpoint-url", "--output"})
                if len(rem) >= 2 and rem[0] == "cloudformation" and rem[1] == "deploy":
                    hits.append({"action": "deploy", "label": "aws cloudformation deploy", "targets": [f"aws:{real_cwd}", real_cwd], "chainedGrant": has_grant})

            elif prog in ("npm", "cargo"):
                rem, _ = strip_leading_opts(toks[1:], {"-C", "--prefix", "--manifest-path", "--registry"})
                if rem and rem[0] == "publish":
                    hits.append({"action": "deploy", "label": f"{prog} publish", "targets": [f"{prog}:{real_cwd}", real_cwd], "chainedGrant": has_grant})

    elif tool_name.startswith("mcp__"):
        tl = tool_name.lower()
        if tl.endswith("_draft") or "create_draft" in tl or "save_draft" in tl:
            return []

        targets = [tool_name]
        if isinstance(tool_input, dict):
            owner = str(tool_input.get("owner") or "").strip()
            repo = str(tool_input.get("repo") or "").strip()
            pn = tool_input.get("pullNumber") or tool_input.get("pull_number") or tool_input.get("issue_number")
            if owner and repo and pn:
                targets.append(f"{owner}/{repo}#{pn}")
            elif owner and repo:
                targets.append(f"{owner}/{repo}")
            for k in ("channel", "channel_id", "room_id", "issueId", "issue_id", "url", "to"):
                v = tool_input.get(k)
                if v is not None and str(v).strip():
                    targets.append(str(v).strip())

        if re.search(r"github.*merge_pull_request", tl):
            hits.append({"action": "merge", "label": tool_name, "targets": targets, "chainedGrant": False})
        elif re.search(r"(slack|chatwork|discord|teams|gmail|mail).*(post|send|reply|forward|schedule_message|create_message|add_message)", tl):
            hits.append({"action": "external_post", "label": tool_name, "targets": targets, "chainedGrant": False})
        elif re.search(
            r"(github|linear|jira|notion).*(create_issue|delete_issue|add_issue_comment|create_comment|save_comment|create_pull_request_review|pull_request_review_write|add_comment_to_pending_review)",
            tl,
        ):
            hits.append({"action": "external_post", "label": tool_name, "targets": targets, "chainedGrant": False})
        elif re.search(r"github.*update_issue", tl) and isinstance(tool_input, dict) and str(tool_input.get("state") or "").lower() == "closed":
            hits.append({"action": "external_post", "label": f"{tool_name} (close)", "targets": targets, "chainedGrant": False})
        elif re.search(r"linear.*(update_issue|save_issue)", tl) and isinstance(tool_input, dict):
            has_issue_id = bool(str(tool_input.get("id") or tool_input.get("issueId") or tool_input.get("issue_id") or "").strip())
            st_val = str(tool_input.get("state") or tool_input.get("status") or "").strip().lower()
            if ("save_issue" in tl and not has_issue_id) or st_val in ("done", "canceled", "cancelled", "completed"):
                hits.append({"action": "external_post", "label": f"{tool_name} (create/Done/Canceled)", "targets": targets, "chainedGrant": False})
        elif re.search(r"calendar.*(create_event|update_event|patch_event)", tl) and isinstance(tool_input, dict) and tool_input.get("attendees"):
            hits.append({"action": "external_post", "label": f"{tool_name} (with attendees)", "targets": targets, "chainedGrant": False})

    return hits


def main() -> int:
    if len(sys.argv) < 4:
        return 0
    approval_py, fallback_cwd, approval_dir = sys.argv[1], sys.argv[2], sys.argv[3]
    raw_input = sys.stdin.read()
    if not raw_input.strip():
        return 0
    try:
        payload = json.loads(raw_input)
    except Exception:
        return 0
    if not isinstance(payload, dict):
        return 0

    hits = detect_hits(payload, fallback_cwd, approval_dir)
    if not hits:
        return 0

    blocked = []
    for h in hits:
        if h.get("chainedGrant"):
            blocked.append(
                f"- `{h['label']}` ({h['action']}): `approval.py`（または承認ディレクトリ操作）と対象コマンドを同じ Bash 呼び出しに含めることはできません。ユーザーの返事を確認した手順で承認レコードを発行してから実行してください。"
            )
            continue
        cmd = [sys.executable, approval_py, "consume", "--action", h["action"]]
        for t in h.get("targets") or []:
            cmd += ["--target", str(t)]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode != 0:
            tgts = h.get("targets") or []
            raw_hint = str(tgts[-1] if (len(tgts) >= 2 and str(tgts[0]).startswith("mcp__")) else (tgts[0] if tgts else "<対象>"))
            display_hint = str(h.get("displayHint") or raw_hint)
            if raw_hint.startswith(("gh-pr-merge-current:", "gh-pr-current:")):
                extra_note = "（番号を省略せず `gh pr ... <番号>` で実行してください）"
            elif raw_hint == "gh-graphql-merge":
                extra_note = "（GraphQL ではなく `gh pr merge <番号>` で実行してください）"
            elif raw_hint == "git-merge:explicit-ref-required":
                extra_note = "（ブランチ名を省略せず `git merge <ブランチ>` で実行してください）"
            elif raw_hint == "git-merge:single-ref-only":
                extra_note = "（複数ブランチの同時マージではなく 1 ブランチずつ `git merge <ブランチ>` で実行してください）"
            elif raw_hint == "git-merge:unresolved-cwd":
                extra_note = "（作業ディレクトリを一意に特定できません。対象リポジトリ直下または `git -C <リポジトリパス> merge <ブランチ>` で実行してください）"
            else:
                extra_note = ""
            blocked.append(
                f"- `{h['label']}` (`--action {h['action']} --target \"{display_hint}\"`){extra_note}: 有効な一回限り承認レコードがありません。"
            )

    if not blocked:
        return 0

    reason = (
        "停止ルールの決定的ゲート（stop-gate.sh）により操作を止めました。この種類の操作は再試行しても承認なしでは通りません。\n"
        + "\n".join(blocked)
        + f"\nYOUR TURN!!! のボード（または会話）でユーザーの承認を得たあと、`python3 \"{approval_py}\" grant` で対象の一回限り承認レコードを発行してから実行してください。"
    )
    out = {
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": reason,
        }
    }
    print(json.dumps(out, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)
