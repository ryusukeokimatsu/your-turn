#!/usr/bin/env python3
"""W4: PreToolUse 用の停止ルール検出・承認トークン消費エンジン（hooks/stop-gate.sh から呼ばれる）。

標準入力の Claude Code PreToolUse JSON を読み、不可逆・外部露出操作（merge / force_push / deploy /
external_post）に該当する場合、ローカルの一回限り承認レコード（approval.py）を照合・消費する。
承認レコードが無ければ PreToolUse permissionDecision: "ask" の JSON を標準出力に返す（承認レコードの発行と同じ Bash 呼び出しに操作を含めるものは "deny"）。
ボード由来のスコープ検証済み承認レコード（--from-board）で安全境界を満たす単一操作に一致したときは PreToolUse permissionDecision: "allow" の JSON を返し、自己申告（--chat-approved）や複合コマンド等は従来どおりパススルーする。
"""

import fnmatch
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import time
from typing import Optional, Tuple
from urllib.parse import unquote, urlparse

from yt.approval import (
    DEFAULT_LEASE_SECONDS,
    EMAIL_RE,
    LINEAR_ID_RE,
    SLUG_ONLY_RE,
    PrMetaFetcher,
    PureBaseMergeVerifier,
    RemoteShaFetcher,
    _normalize_push_url,
    canonical_force_push_ref,
    commit_reserved,
    encode_git_force_push_key,
    encode_pr_merge_key,
    normalize_targets,
    release_reserved,
    release_token_ids,
    reserve_record,
    reserve_record_with_meta,
)
from yt.config import (
    approval_dir as resolve_approval_dir,
    board_guard_state_dir,
    config_paths,
    plugin_root,
    state_dir as resolve_state_dir,
)
from yt.path_guard import evaluate as evaluate_path_guard
from yt.stop_check import record_commit_from_post

AWS_DEPLOY_ACTIONS = {
    "cloudformation": {"deploy"},
    "amplify": {"start-deployment", "create-deployment", "start-job"},
    "ecs": {"update-service", "create-service", "deploy"},
    "lambda": {"update-function-code", "update-function-configuration", "create-function", "publish-version"},
}
AWS_VALUED_OPTS = {
    "--profile",
    "--region",
    "--endpoint-url",
    "--output",
    "--color",
    "--ca-bundle",
    "--cli-read-timeout",
    "--cli-connect-timeout",
    "--cli-binary-format",
    "--cli-error-format",
    "--cli-pager",
    "--query",
    "--cli-input-json",
    "--cli-input-yaml",
    "--generate-cli-skeleton",
    "--page-size",
    "--max-items",
    "--starting-token",
}
AWS_BOOL_OPTS = {
    "--debug",
    "--no-verify-ssl",
    "--no-paginate",
    "--no-cli-pager",
    "--cli-auto-prompt",
    "--no-cli-auto-prompt",
    "--no-sign-request",
    "--version",
    "-v",
    "--help",
    "-h",
}

_SAFE_DRAFT_MCP_RE = re.compile(
    r"(?:^|__|_)(?:create|save|update|edit|compose|new|make|write|prepare)(?:_[a-z0-9]+)*_draft(?:s)?$"
    r"|(?:^|__|_)(?:create|save|update|edit|compose)_draft_[a-z0-9_]+$"
)
_UNSAFE_DRAFT_VERB_RE = re.compile(
    r"(?:^|__|_)(?:send|post|publish|submit|dispatch|schedule|delete|remove|drop|approve|merge)(?:$|_)"
)
_UNSAFE_SEND_DRAFT_OTHER_RE = re.compile(
    r"(?:^|__|_)(?:post|publish|submit|dispatch|schedule|delete|remove|drop|approve|merge)(?:$|_)"
)
_MUTATING_FS_BINS = {
    "rm", "rmdir", "unlink", "mv", "cp", "install", "ln", "truncate",
    "tee", "touch", "chmod", "chown", "chgrp", "dd", "shred", "sponge", "ed", "ex",
}
_ANCESTOR_RISK_BINS = {"rm", "rmdir", "mv", "shred"}
_DEST_ONLY_FS_BINS = {"cp", "ln", "install"}
_SCRIPT_BINS = {"python", "python3", "node", "perl", "ruby", "php"}


def _is_safe_draft_mcp(tl: str) -> bool:
    if tl.endswith("_send_message_draft") and not _UNSAFE_SEND_DRAFT_OTHER_RE.search(tl):
        return True
    return bool(_SAFE_DRAFT_MCP_RE.search(tl) and not _UNSAFE_DRAFT_VERB_RE.search(tl))


def _resolve_deploy_targets(
    prog: str,
    cand_cwds: set,
    real_cwd: str,
    rel_dir: str = "",
    manifest_file: bool = False,
    ambiguous: bool = False,
) -> list:
    """deploy 系 CLI のターゲットを単一確定 cand_cwds（＋相対ディレクトリ指定）で解決する。"""
    if ambiguous:
        return [f"{prog}-unresolved:{real_cwd}"]
    if rel_dir and any(ch in rel_dir for ch in ("$", "`", "*", "?", "[")):
        return [f"{prog}-unresolved:{real_cwd}"]
    resolved = sorted({c for c in (cand_cwds or {real_cwd}) if c})
    if len(resolved) == 1 and "" not in (cand_cwds or set()):
        base = resolved[0]
        if rel_dir:
            raw_d = os.path.expanduser(rel_dir)
            target_dir = os.path.realpath(raw_d if os.path.isabs(raw_d) else os.path.join(base, raw_d))
            if manifest_file:
                target_dir = os.path.dirname(target_dir)
        else:
            target_dir = base
        return [f"{prog}:{target_dir}", target_dir]
    return [f"{prog}-unresolved:{real_cwd}"]


def _extract_positional_args(tokens: list, val_opts: set) -> list:
    """既知の値付きオプションの引数をスキップして位置引数だけを返す。"""
    pos = []
    i = 0
    end_opts = False
    while i < len(tokens):
        t = tokens[i]
        if end_opts:
            pos.append(t)
            i += 1
            continue
        if t == "--":
            end_opts = True
            i += 1
            continue
        if t in val_opts and i + 1 < len(tokens):
            i += 2
            continue
        if t.startswith("-"):
            i += 1
            continue
        pos.append(t)
        i += 1
    return pos


def _glob_matches_path(pat_abs: str, target_abs: str, check_ancestors: bool = False) -> bool:
    """パス区切りを跨がず POSIX ドット規則を尊重して glob パターンと対象パスを照合する。"""
    pat_parts = [p for p in os.path.normpath(pat_abs).split(os.sep) if p]
    tgt_parts = [p for p in os.path.normpath(target_abs).split(os.sep) if p]
    if check_ancestors:
        if len(pat_parts) > len(tgt_parts):
            return False
    else:
        if len(pat_parts) != len(tgt_parts):
            return False
    for pp, tp in zip(pat_parts, tgt_parts):
        if pp.startswith(("*", "?")) and tp.startswith("."):
            return False
        if not fnmatch.fnmatchcase(os.path.normcase(tp), os.path.normcase(pp)):
            return False
    return True


def _extract_opt_values(tokens: list, opt_names: set) -> list:
    """トークン列から指定オプションの値をすべて抽出する（--opt val / --opt=val / -Oval / -O=val 両対応）。"""
    vals = []
    short_opts = {o for o in opt_names if len(o) == 2 and o.startswith("-") and not o.startswith("--")}
    i = 0
    while i < len(tokens):
        t = tokens[i]
        if t == "--":
            break
        if t in opt_names and i + 1 < len(tokens):
            vals.append(tokens[i + 1])
            i += 2
            continue
        matched = False
        for opt in opt_names:
            if opt.startswith("--") and t.startswith(opt + "="):
                vals.append(t.split("=", 1)[1])
                matched = True
                break
        if not matched:
            for sopt in short_opts:
                if t.startswith(sopt) and len(t) > 2:
                    v = t[3:] if t.startswith(sopt + "=") else t[2:]
                    vals.append(v)
                    break
        i += 1
    return vals


def _expand_shell_path_vars(raw_path: str, env_vars: dict) -> str:
    p = raw_path.strip()
    if not p:
        return ""
    merged_env = dict(os.environ)
    merged_env.update(env_vars or {})
    for var_name in (
        "HOME",
        "CLAUDE_PLUGIN_ROOT",
        "YOUR_TURN_STATE_DIR",
        "YOUR_TURN_APPROVAL_DIR",
        "YOUR_TURN_CONFIG_DIR",
        "YOUR_TURN_CONFIG",
        "BOARD_GUARD_STATE_DIR",
    ):
        val = merged_env.get(var_name)
        if val:
            p = re.sub(rf"\$\{{{var_name}\}}|\${var_name}(?![A-Za-z0-9_])", lambda _m, v=val: v, p)
    return os.path.expanduser(p)


def _extract_unquoted_redirection_targets(cmd_str: str) -> list:
    """クォート・エスケープを追跡し、クォート外の出力リダイレクト先トークン（分割クォート含む）を抽出する。"""
    targets = []
    s = cmd_str or ""
    n = len(s)
    i = 0
    in_sq = False
    in_dq = False
    while i < n:
        ch = s[i]
        if in_sq:
            if ch == "'":
                in_sq = False
            i += 1
            continue
        if in_dq:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == '"':
                in_dq = False
            i += 1
            continue
        if ch == "\\" and i + 1 < n:
            i += 2
            continue
        if ch == "'":
            in_sq = True
            i += 1
            continue
        if ch == '"':
            in_dq = True
            i += 1
            continue
        # 出力リダイレクト演算子の開始を判定（>, >>, >|, &>, &>>, <>, 1>, 2>>, 等）
        op_len = 0
        if ch == ">":
            if i + 1 < n and s[i + 1] in (">", "|"):
                op_len = 2
            elif i + 1 < n and s[i + 1] == "&":
                # >&2 等の fd 複製はファイル書き込みでない
                i += 2
                continue
            else:
                op_len = 1
        elif ch == "&" and i + 1 < n and s[i + 1] == ">":
            op_len = 3 if (i + 2 < n and s[i + 2] == ">") else 2
        elif ch == "<" and i + 1 < n and s[i + 1] == ">":
            op_len = 2
        if op_len:
            j = i + op_len
            while j < n and s[j] in (" ", "\t"):
                j += 1
            # 対象ワードをクォート連結を含めて 1 トークンとして読む
            buf = []
            w_sq = False
            w_dq = False
            while j < n:
                c2 = s[j]
                if w_sq:
                    if c2 == "'":
                        w_sq = False
                    else:
                        buf.append(c2)
                    j += 1
                    continue
                if w_dq:
                    if c2 == "\\" and j + 1 < n:
                        buf.append(s[j + 1])
                        j += 2
                        continue
                    if c2 == '"':
                        w_dq = False
                    else:
                        buf.append(c2)
                    j += 1
                    continue
                if c2 in (" ", "\t", "\n", ";", "|", "&", "(", ")", "<", ">"):
                    break
                if c2 == "\\" and j + 1 < n:
                    buf.append(s[j + 1])
                    j += 2
                    continue
                if c2 == "'":
                    w_sq = True
                    j += 1
                    continue
                if c2 == '"':
                    w_dq = True
                    j += 1
                    continue
                buf.append(c2)
                j += 1
            word = "".join(buf)
            if word:
                targets.append(word)
            i = j
            continue
        i += 1
    return targets


def _protected_roots_for_bash() -> tuple:
    """Bash の祖先ディレクトリ削除・glob 照合用の保護ルート一覧を返す。"""
    sdir_real = os.path.realpath(os.path.expanduser(resolve_state_dir()))
    deny_paths = [
        os.path.realpath(os.path.expanduser(resolve_approval_dir())),
        os.path.realpath(os.path.join(sdir_real, "stop-check")),
        os.path.realpath(os.path.expanduser(board_guard_state_dir())),
        os.path.realpath(os.path.join(sdir_real, "retro-state.json")),
        os.path.realpath(os.path.join(sdir_real, "item-snapshots.json")),
        os.path.realpath(os.path.join(sdir_real, ".decisions.lock")),
    ]
    cfg_file, cfg_dir, profile_file = config_paths()
    ask_paths = [
        os.path.realpath(os.path.expanduser(cfg_dir)),
        os.path.realpath(os.path.expanduser(cfg_file)),
        os.path.realpath(os.path.expanduser(profile_file)),
    ]
    return deny_paths, ask_paths


def _is_ancestor_dir(cand_resolved: str, target_resolved: str) -> bool:
    """cand_resolved が target_resolved の真の祖先ディレクトリ（または同一）か判定する。"""
    if not cand_resolved or not target_resolved:
        return False
    c_norm = os.path.normcase(os.path.normpath(cand_resolved))
    t_norm = os.path.normcase(os.path.normpath(target_resolved))
    if c_norm == t_norm:
        return True
    prefix = c_norm if c_norm.endswith(os.sep) else c_norm + os.sep
    return t_norm.startswith(prefix)


def _eval_tamper_candidate(
    raw_path: str,
    bases: list,
    env_vars: dict,
    fallback_cwd: str,
    check_ancestors: bool = False,
) -> tuple:
    """パス候補（glob・祖先ディレクトリ削除含む）を path_guard.evaluate 等で検査し (decision, hits) を返す。"""
    p = _expand_shell_path_vars(raw_path, env_vars)
    if not p or p.startswith("/dev/"):
        return "allow", []
    deny_roots, ask_roots = _protected_roots_for_bash()
    has_glob = bool(re.search(r"[*?\[\]]", p))
    cands = [p]
    if has_glob:
        m_glob = re.search(r"[*?\[\]]", p)
        raw_prefix = p[: m_glob.start()]
        # "retro/*.tmp" のように末尾が "/" の場合はそのディレクトリ自体だけを検査し、親（state_dir）へ遡らない
        prefix = raw_prefix.rstrip("/") if raw_prefix.endswith("/") else os.path.dirname(raw_prefix).rstrip("/")
        if prefix:
            cands.append(prefix)

    best_dec = "allow"
    best_hits = []
    for base in bases or [fallback_cwd]:
        for cand in cands:
            dec, hits = evaluate_path_guard(
                {"tool_name": "Write", "tool_input": {"file_path": cand}, "cwd": base},
                fallback_cwd=fallback_cwd,
            )
            if dec == "deny":
                return "deny", hits
            if dec == "ask" and best_dec != "deny":
                best_dec = "ask"
                best_hits = hits

        abs_p = p if os.path.isabs(p) else os.path.join(base, p)
        if has_glob:
            # glob パターン（例: ~/.local/state/board-*, ~/.config/your-*）が保護ルートに一致するかセグメント単位で照合
            for dr in deny_roots:
                if _glob_matches_path(abs_p, dr, check_ancestors=check_ancestors):
                    return "deny", [f"`{raw_path}` (your-turn state glob)"]
            for ar in ask_roots:
                if _glob_matches_path(abs_p, ar, check_ancestors=check_ancestors):
                    if best_dec != "deny":
                        best_dec = "ask"
                        best_hits = [f"`{raw_path}` (your-turn config glob)"]
        elif check_ancestors:
            resolved_p = os.path.realpath(abs_p)
            for dr in deny_roots:
                if _is_ancestor_dir(resolved_p, dr):
                    return "deny", [f"`{raw_path}` (ancestor of your-turn state)"]
            for ar in ask_roots:
                if _is_ancestor_dir(resolved_p, ar):
                    if best_dec != "deny":
                        best_dec = "ask"
                        best_hits = [f"`{raw_path}` (ancestor of your-turn config)"]
    return best_dec, best_hits


def _is_legitimate_yt_invocation(tl: list, bases: list, env_v: dict, yt_real: str) -> bool:
    """コマンドが正規の yt.py（または python -m yt）実行であるかを厳密に判定する。"""
    if not tl:
        return False
    p0 = _expand_shell_path_vars(tl[0], env_v)
    if "/" in p0 or p0.endswith(".py"):
        for b in bases:
            cp = p0 if os.path.isabs(p0) else os.path.join(b, p0)
            if os.path.realpath(cp) == yt_real:
                return True
    prog = os.path.basename(tl[0])
    if prog not in ("python", "python3") and not prog.startswith("python3."):
        return False
    i = 1
    while i < len(tl):
        t = tl[i]
        if t == "-c":
            return False
        if t == "-m":
            if "PYTHONPATH" in env_v:
                return False
            return i + 1 < len(tl) and (tl[i + 1] == "yt" or tl[i + 1].startswith("yt."))
        if t in ("-W", "-X", "-Q") and i + 1 < len(tl):
            i += 2
            continue
        if t.startswith("-"):
            i += 1
            continue
        # 最初の非オプション引数（スクリプトパス）のみ照合する
        sp = _expand_shell_path_vars(t, env_v)
        for b in bases:
            cp = sp if os.path.isabs(sp) else os.path.join(b, sp)
            if os.path.realpath(cp) == yt_real:
                return True
        return False
    return False


def _detect_bash_path_tamper(
    command_str: str,
    token_entries: list,
    real_cwd: str,
    yt_real: str,
    redir_entries: Optional[list] = None,
) -> list:
    """単独 Bash コマンドによる承認 dir・内部状態ファイル・config.json 改ざんを検出する。"""
    deny_hits = []
    ask_hits = []

    def _record(dec: str, hits: list) -> None:
        if dec == "deny":
            for h in hits:
                if h not in deny_hits:
                    deny_hits.append(h)
        elif dec == "ask":
            for h in hits:
                if h not in ask_hits:
                    ask_hits.append(h)

    # 1. 各実行セグメント（bash -c / eval / heredoc / $(...) 展開後）から収集したクォート外リダイレクト先を検査
    for redir_tgt, r_cwds, r_env in redir_entries or []:
        r_bases = [b for b in r_cwds if b] or [real_cwd]
        dec, hits = _eval_tamper_candidate(redir_tgt, r_bases, r_env, real_cwd)
        _record(dec, hits)

    # 2. 各コマンドの書き込み・削除・改変対象パスを検査
    for tl, scwds, env_v, _gt, _vx, _vw in token_entries:
        if not tl:
            continue
        bases = [b for b in scwds if b] or [real_cwd]
        prog = os.path.basename(tl[0])
        if _is_legitimate_yt_invocation(tl, bases, env_v, yt_real):
            continue

        cand_paths = []
        check_anc = prog in _ANCESTOR_RISK_BINS
        if prog in _MUTATING_FS_BINS:
            if prog == "dd":
                for tok in tl[1:]:
                    if tok.startswith("of="):
                        cand_paths.append(tok[3:])
            elif prog in _DEST_ONLY_FS_BINS:
                pos_args = []
                i = 1
                while i < len(tl):
                    t = tl[i]
                    if t in ("-t", "--target-directory") and i + 1 < len(tl):
                        cand_paths.append(tl[i + 1])
                        i += 2
                        continue
                    if t.startswith("--target-directory="):
                        cand_paths.append(t.split("=", 1)[1])
                        i += 1
                        continue
                    if t == "--":
                        pos_args.extend(tl[i + 1 :])
                        break
                    if not t.startswith("-"):
                        pos_args.append(t)
                    i += 1
                if pos_args:
                    cand_paths.append(pos_args[-1])
            else:
                for tok in tl[1:]:
                    if tok == "--" or tok.startswith("-"):
                        continue
                    cand_paths.append(tok)
        elif prog == "find" and ("-delete" in tl[1:] or "-exec" in tl[1:] or "-execdir" in tl[1:]):
            check_anc = True
            for tok in tl[1:]:
                if tok.startswith("-") or tok in ("(", ")", "!", ","):
                    break
                cand_paths.append(tok)
        elif prog in ("sed", "perl", "ruby") and any(
            t == "-i" or t.startswith("-i") or t == "--in-place" or t.startswith("--in-place=") for t in tl[1:]
        ):
            for tok in tl[1:]:
                if not tok.startswith("-"):
                    cand_paths.append(tok)
        elif prog in _SCRIPT_BINS:
            # インラインスクリプト実行（-c / -e）等で保護パスへの書き込み・削除操作を含む場合のみ検査
            joined_s = " ".join(tl[1:])
            if re.search(
                r"\b(?:open|write|write_text|write_bytes|unlink|remove|rmtree|rmdir|rename|replace|truncate|chmod|move|copyfile|copy2|writeFile|writeFileSync|appendFile|appendFileSync|rmSync|unlinkSync|File\.write|FileUtils)\b",
                joined_s,
            ):
                for tok in tl[1:]:
                    for pm in re.finditer(r"(?:~|\$\{?(?:HOME|CLAUDE_PLUGIN_ROOT|YOUR_TURN_[A-Z_]+|BOARD_GUARD_STATE_DIR)\}?|/)[^\s\"'`,;)]+", tok):
                        cand_paths.append(pm.group(0))

        for cp in cand_paths:
            dec, hits = _eval_tamper_candidate(cp, bases, env_v, real_cwd, check_ancestors=check_anc)
            _record(dec, hits)

    tamper_hits = []
    if deny_hits:
        tamper_hits.append(
            {
                "action": "state_tamper",
                "label": "Bash state/approval tamper",
                "targets": deny_hits,
                "forceDeny": True,
                "reason": "承認トークンや内部状態ファイルへの直接書き込み・削除は禁止されています: " + ", ".join(deny_hits),
            }
        )
    elif ask_hits:
        tamper_hits.append(
            {
                "action": "config_tamper",
                "label": "Bash config tamper",
                "targets": ask_hits,
                "forceAsk": True,
                "reason": "your-turn 設定ファイルの変更にはユーザーの画面確認が必要です: " + ", ".join(ask_hits),
            }
        )
    return tamper_hits


SHELL_BINS = {"sh", "bash", "zsh", "dash", "ksh"}
SHELL_KEYWORDS = {"{", "}", "then", "do", "else", "elif", "fi", "done", "esac", "if", "while", "until", "for", "case", "select", "!"}
OPEN_BRANCH_KW = {"if", "while", "until", "for", "case", "select"}
CONT_BRANCH_KW = {"then", "do", "else", "elif"}
CLOSE_BRANCH_KW = {"fi", "done", "esac"}
TAINT_ENV_KEYS = {
    "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "CDPATH",
    "GIT_CONFIG_COUNT", "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "GIT_CONFIG_NOSYSTEM",
    "HOME", "XDG_CONFIG_HOME", "GH_REPO", "GH_HOST", "GH_CONFIG_DIR",
}


def _is_taint_env_key(k: str) -> bool:
    return k in TAINT_ENV_KEYS or k.startswith("GIT_CONFIG_")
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
KNOWN_PUSH_BOOL_LONG_OPTS = {
    "--verbose", "--no-verbose", "--quiet", "--no-quiet",
    "--dry-run", "--no-dry-run", "--porcelain", "--no-porcelain",
    "--force", "--no-force", "--force-with-lease", "--no-force-with-lease",
    "--force-if-includes", "--no-force-if-includes",
    "--thin", "--no-thin", "--set-upstream", "--no-set-upstream",
    "--progress", "--no-progress", "--prune", "--no-prune",
    "--verify", "--no-verify", "--no-follow-tags", "--no-recurse-submodules",
    "--signed", "--no-signed", "--atomic", "--no-atomic", "--ipv4", "--ipv6",
}
KNOWN_PUSH_SEP_VAL_LONG_OPTS = {"--push-option", "--receive-pack", "--exec"}
KNOWN_PUSH_EQ_LONG_OPTS = KNOWN_PUSH_SEP_VAL_LONG_OPTS | {
    "--force-with-lease", "--force-if-includes", "--signed",
}
HEX_OID_RE = re.compile(r"^[0-9a-fA-F]{7,64}$")
FULL_HEX_OID_RE = re.compile(r"^[0-9a-fA-F]{40,64}$")
SCP_GITHUB_RE = re.compile(r"^(?:[^/@:\s]+@)?github\.com:([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$", re.I)
URL_GITHUB_PATH_RE = re.compile(r"^/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$")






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


_ACTIVE_DEADLINE: Optional[float] = None


def _subproc_timeout(default: float = 2.0) -> Optional[float]:
    if _ACTIVE_DEADLINE is None:
        return default
    rem = _ACTIVE_DEADLINE - time.monotonic()
    if rem <= 0.05:
        return None
    return min(default, rem)


def _run_subproc(cmd, default_timeout: float = 2.0, text: bool = True):
    t = _subproc_timeout(default_timeout)
    if t is None:
        return None
    try:
        return subprocess.run(cmd, capture_output=True, text=text, timeout=t)
    except (OSError, subprocess.TimeoutExpired):
        return None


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
        r = _run_subproc(cmd)
        if r is None:
            return ""
        url = (r.stdout or "").strip()
    except Exception:
        return ""
    return parse_github_origin_slug(url)


def _parse_heredoc_delim(s: str, i: int) -> Tuple[Optional[str], bool, bool, int]:
    """s[i:i+2] == '<<'（'<<<' 除く）から Bash 準拠のデリミタ語を解析する。

    戻り値: (tag, strip_tabs, is_quoted, next_idx)。不正または $ 入りデリミタは (None, False, False, i)。
    """
    n = len(s)
    j = i + 2
    strip_tabs = False
    if j < n and s[j] == "-":
        strip_tabs = True
        j += 1
    while j < n:
        if s[j] in (" ", "\t"):
            j += 1
        elif s[j : j + 2] == "\\\n":
            j += 2
        else:
            break
    tag_chars = []
    is_quoted = False
    k = j
    bad_delim = False
    while k < n and s[k] not in (" ", "\t", "\n", ";", "&", "|", "<", ">", "(", ")"):
        c = s[k]
        if c == "$":
            bad_delim = True
            break
        if c == "'":
            is_quoted = True
            end_q = s.find("'", k + 1)
            if end_q < 0:
                bad_delim = True
                break
            tag_chars.append(s[k + 1 : end_q])
            k = end_q + 1
        elif c == '"':
            is_quoted = True
            k += 1
            closed = False
            while k < n:
                if s[k] == "\\" and k + 1 < n and s[k + 1] == "\n":
                    k += 2
                    continue
                if s[k] == "\\" and k + 1 < n and s[k + 1] in ('"', "\\", "$", "`"):
                    tag_chars.append(s[k + 1])
                    k += 2
                    continue
                if s[k] == '"':
                    closed = True
                    k += 1
                    break
                tag_chars.append(s[k])
                k += 1
            if not closed:
                bad_delim = True
                break
        elif c == "\\" and k + 1 < n:
            if s[k + 1] == "\n":
                k += 2
                continue
            is_quoted = True
            tag_chars.append(s[k + 1])
            k += 2
        else:
            tag_chars.append(c)
            k += 1
    tag = "".join(tag_chars)
    if bad_delim or (not tag and not is_quoted) or "\n" in tag:
        return None, False, False, i
    return tag, strip_tabs, is_quoted, k


def _find_cmdsub_end(s: str, start: int) -> Tuple[int, bool]:
    """s[start:start+2] == '$(' の対応する閉じ ')' の直後位置と、途中で depth==1 に落ちたかを返す。

    見つからなければ (-1, False) を返す。クォート（' / " / $'...'）・# コメント・内部 heredoc を追跡する。
    """
    n = len(s)
    depth = 1
    j = start + 2
    sub_sq = False
    sub_dq = False
    sub_ansi_sq = False
    dipped_to_one = False
    is_dbl = s.startswith("$((", start)
    arith_depths = []  # 算術コマンド (( ... )) に入った時点の (depth + 2) を記録
    pending_heredocs = []  # list of (tag, strip_tabs)
    while j < n and depth > 0:
        c2 = s[j]
        if c2 == "\n" and not sub_sq and not sub_dq and not sub_ansi_sq and pending_heredocs:
            j += 1
            for tag, strip_tabs in pending_heredocs:
                found = False
                while j <= n:
                    nl = s.find("\n", j)
                    if nl < 0:
                        line = s[j:]
                        next_j = n
                    else:
                        line = s[j:nl]
                        next_j = nl + 1
                    cmp_line = line.lstrip("\t") if strip_tabs else line
                    j = next_j
                    if cmp_line == tag:
                        found = True
                        break
                    if nl < 0:
                        break
                if not found:
                    return -1, False
            pending_heredocs = []
            continue
        if sub_ansi_sq:
            if c2 == "\\" and j + 1 < n:
                j += 2
                continue
            if c2 == "'":
                sub_ansi_sq = False
            j += 1
            continue
        if c2 == "\\" and not sub_sq and j + 1 < n:
            j += 2
            continue
        if not sub_sq and not sub_dq and c2 == "#" and (j == start + 2 or s[j - 1] in (" ", "\t", "\n", ";", "&", "|", "(", ")")):
            nl = s.find("\n", j)
            j = n if nl < 0 else nl
            continue
        if not sub_sq and not sub_dq and c2 == "<" and j + 1 < n and s[j + 1] == "<":
            if j + 2 < n and s[j + 2] == "<":
                j += 3
                continue
            # $(( ... )) や (( ... )) の算術式内の左シフト << は heredoc ではない
            if (is_dbl and depth >= 2 and not dipped_to_one) or (arith_depths and depth >= arith_depths[-1]):
                j += 2
                continue
            tag, strip_tabs, _is_q, next_k = _parse_heredoc_delim(s, j)
            if tag is None:
                return -1, False
            pending_heredocs.append((tag, strip_tabs))
            j = next_k
            continue
        if not sub_sq and not sub_dq and s[j : j + 2] == "$'":
            sub_ansi_sq = True
            j += 2
            continue
        if not sub_sq and s.startswith("$(", j):
            nested_end, _ = _find_cmdsub_end(s, j)
            if nested_end > j:
                j = nested_end
                continue
            return -1, False
        if not sub_sq and c2 == "`":
            nested_bt = _find_backtick_end(s, j)
            if nested_bt > j:
                j = nested_bt
                continue
        if c2 == "'" and not sub_dq:
            sub_sq = not sub_sq
        elif c2 == '"' and not sub_sq:
            sub_dq = not sub_dq
        elif not sub_sq and not sub_dq and c2 == "(":
            if (
                s[j : j + 2] == "(("
                and not (is_dbl and j == start + 2)
                and (j == start + 2 or s[j - 1] in (" ", "\t", "\n", ";", "&", "|", "(", "!"))
            ):
                arith_depths.append(depth + 2)
                depth += 2
                j += 2
                continue
            depth += 1
        elif not sub_sq and not sub_dq and c2 == ")":
            depth -= 1
            while arith_depths and depth < arith_depths[-1]:
                arith_depths.pop()
            if depth == 1 and j + 1 < n:
                dipped_to_one = True
        j += 1
    if pending_heredocs:
        return -1, False
    return (j, dipped_to_one) if depth == 0 else (-1, False)


def _find_backtick_end(s: str, start: int) -> int:
    """s[start] == '`' の対応する閉じ '`' の直後位置を返す（見つからなければ len(s)）。"""
    n = len(s)
    j = start + 1
    while j < n:
        if s[j] == "\\" and j + 1 < n:
            j += 2
            continue
        if s[j] == "`":
            return j + 1
        j += 1
    return n


def _normalize_ansi_c_quotes(seg: str) -> str:
    """クォート外の $'...' を通常の単一クォート表現へ正規化し、"..." 内の $(...) / `...` を安全なプレースホルダへ畳む。"""
    if "$'" not in seg and "$(" not in seg and "`" not in seg:
        return seg
    n = len(seg)
    i = 0
    q = None
    out = []
    while i < n:
        ch = seg[i]
        if q == "'":
            out.append(ch)
            if ch == "'":
                q = None
            i += 1
            continue
        if q == '"':
            if ch == "\\" and i + 1 < n:
                out.append(seg[i : i + 2])
                i += 2
                continue
            if seg.startswith("$(", i):
                end_pos, _ = _find_cmdsub_end(seg, i)
                if end_pos > i:
                    out.append("$__YT_SUB__")
                    i = end_pos
                    continue
            if ch == "`":
                end_bt = _find_backtick_end(seg, i)
                out.append("$__YT_SUB__")
                i = end_bt
                continue
            out.append(ch)
            if ch == '"':
                q = None
            i += 1
            continue
        # q is None
        if ch == "\\" and i + 1 < n:
            out.append(seg[i : i + 2])
            i += 2
            continue
        if seg.startswith("$(", i):
            end_pos, _ = _find_cmdsub_end(seg, i)
            if end_pos > i:
                out.append("$__YT_SUB__")
                i = end_pos
                continue
        if ch == "`":
            end_bt = _find_backtick_end(seg, i)
            out.append("$__YT_SUB__")
            i = end_bt
            continue
        if seg[i : i + 2] == "$'":
            j = i + 2
            inner = []
            closed = False
            while j < n:
                c2 = seg[j]
                if c2 == "\\" and j + 1 < n:
                    nxt = seg[j + 1]
                    if nxt == "'":
                        inner.append("'\"'\"'")
                    elif nxt == "n":
                        inner.append("\n")
                    elif nxt == "t":
                        inner.append("\t")
                    else:
                        inner.append(nxt)
                    j += 2
                    continue
                if c2 == "'":
                    closed = True
                    j += 1
                    break
                inner.append(c2)
                j += 1
            if closed:
                out.append("'" + "".join(inner) + "'")
                i = j
                continue
        if ch in ("'", '"'):
            q = ch
            out.append(ch)
            i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def extract_substitutions(cmd: str, unquoted_heredoc: bool = False):
    subs = []
    n = len(cmd)
    i = 0
    in_sq = False
    in_dq = False
    in_ansi_sq = False
    while i < n:
        ch = cmd[i]
        if not unquoted_heredoc:
            if in_ansi_sq:
                if ch == "\\" and i + 1 < n:
                    i += 2
                    continue
                if ch == "'":
                    in_ansi_sq = False
                i += 1
                continue
            if ch == "\\" and not in_sq and i + 1 < n:
                i += 2
                continue
            if not in_sq and not in_dq and ch == "#" and (i == 0 or cmd[i - 1] in (" ", "\t", "\n", ";", "&", "|", "(", ")")):
                nl = cmd.find("\n", i)
                i = n if nl < 0 else nl + 1
                continue
            if not in_sq and not in_dq and cmd[i : i + 2] == "$'":
                in_ansi_sq = True
                i += 2
                continue
            if ch == "'" and not in_dq:
                in_sq = not in_sq
                i += 1
                continue
            if ch == '"' and not in_sq:
                in_dq = not in_dq
                i += 1
                continue
        else:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
        if (unquoted_heredoc or not in_sq) and cmd.startswith("$(", i):
            is_dbl = cmd.startswith("$((", i)
            end_pos, dipped_to_one = _find_cmdsub_end(cmd, i)
            if end_pos > 0:
                inner = cmd[i + 2 : end_pos - 1]
                # 純粋な算術展開（ネストや途中閉じのない単純算術式のみ）をスキップし、それ以外は抽出
                if (
                    is_dbl
                    and not dipped_to_one
                    and re.fullmatch(r"\([0-9A-Za-z_ \t+\-*/%<>=!&|^~?:,]+\)", inner)
                    and not any(tok in inner for tok in (";", "\n", "`", "$("))
                ):
                    i = end_pos
                    continue
                subs.append(inner)
                i = end_pos
                continue
            # 閉じ括弧や内部 heredoc を解決できないときは fail-closed で残りを検査対象に積みつつ、
            # 外側のクォート位相を壊さず後続の置換も拾えるよう break せず i += 2 で走査を続ける
            subs.append(cmd[i + 2 :])
            i += 2
            continue
        if (unquoted_heredoc or not in_sq) and ch == "`":
            end_bt = _find_backtick_end(cmd, i)
            if end_bt > i + 1 and end_bt <= n and cmd[end_bt - 1] == "`":
                subs.append(cmd[i + 1 : end_bt - 1])
            i = end_bt
            continue
        i += 1
    return subs


SHELL_OR_EVAL_BINS = {"sh", "bash", "zsh", "dash", "ksh", "eval", "source", "."}


def _head_invokes_shell_or_eval(raw_head: str, depth: int = 0) -> bool:
    if depth > 4:
        return True
    for sub in extract_substitutions(raw_head):
        if _head_invokes_shell_or_eval(sub, depth + 1):
            return True
    events = split_shell_events(raw_head)
    if events and events[-1][2] == "|":
        return True  # 行末パイプ継続（cat <<'EOF' |\n...\nEOF\nbash）は fail-closed
    for ev_kind, seg, _op in events:
        if ev_kind != "CMD":
            continue
        norm_seg = _strip_unquoted_redirections(_normalize_ansi_c_quotes(seg))
        try:
            raw_toks = shlex.split(norm_seg, posix=True)
        except ValueError:
            raw_toks = norm_seg.split()
        # 先頭の環境変数代入・制御語・builtin/command/exec ラッパを飛ばして source / . / シェルを確認
        k = 0
        saw_cmd_or_time = False
        saw_exec = False
        while k < len(raw_toks):
            t = raw_toks[k]
            if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", t) or t in (
                "{", "}", "!", "if", "then", "else", "elif", "do", "builtin", "nohup",
            ):
                saw_cmd_or_time = False
                saw_exec = False
                k += 1
                continue
            if t in ("command", "time"):
                saw_cmd_or_time = True
                saw_exec = False
                k += 1
                continue
            if t == "exec":
                saw_exec = True
                saw_cmd_or_time = False
                k += 1
                continue
            if t == "--":
                if saw_cmd_or_time or saw_exec:
                    saw_cmd_or_time = False
                    saw_exec = False
                    k += 1
                    continue
                k += 1
                break
            if saw_cmd_or_time and re.fullmatch(r"-p+", t):
                k += 1
                continue
            if saw_exec:
                m_exec_a = re.fullmatch(r"-[cl]*a(.*)", t)
                if m_exec_a:
                    k += 1 if m_exec_a.group(1) else 2
                    continue
                if re.fullmatch(r"-[cl]+", t):
                    k += 1
                    continue
            break
        if k < len(raw_toks) and (
            raw_toks[k] in ("source", ".") or os.path.basename(raw_toks[k]) in SHELL_OR_EVAL_BINS
        ):
            return True
        toks, nested, _env_vars, _env_cwd, _st, _ob, _cb, _scb, _vx = unwrap_tokens(seg)
        if toks and os.path.basename(toks[0]) in SHELL_OR_EVAL_BINS:
            return True
        for n_script in nested:
            if n_script.strip():
                return True
    return False


def process_heredocs(cmd: str):
    """クォート状態（None / ' / " / $'...'）と # コメントを追跡して heredoc を処理する。

    コメント内・クォート内・$(...) 内の偽 <<'tag' は無視し、不完全な heredoc や $ 入りデリミタは
    fail-closed で本文を残す。
    """
    extra_scripts = []
    n = len(cmd)
    i = 0
    q = None  # None, "'", '"', "$'"
    out = []
    pending = []  # list of (tag, strip_tabs, is_quoted)
    line_raw = []

    while i < n:
        ch = cmd[i]
        if ch == "\n":
            out.append("\n")
            i += 1
            if q is None and pending:
                head_invokes_shell = _head_invokes_shell_or_eval("".join(line_raw))
                saved_i = i
                parsed_bodies = []
                all_found = True
                for tag, strip_tabs, is_quoted in pending:
                    body_lines = []
                    found = False
                    while i <= n:
                        nl = cmd.find("\n", i)
                        if nl < 0:
                            line = cmd[i:]
                            next_i = n
                        else:
                            line = cmd[i:nl]
                            next_i = nl + 1
                        cmp_line = line.lstrip("\t") if strip_tabs else line
                        i = next_i
                        if cmp_line == tag:
                            found = True
                            break
                        body_lines.append(line)
                        if nl < 0:
                            break
                    if not found:
                        all_found = False
                        break
                    parsed_bodies.append(("\n".join(body_lines), is_quoted))
                if all_found:
                    for body, is_quoted in parsed_bodies:
                        if head_invokes_shell:
                            extra_scripts.append(body)
                        elif not is_quoted:
                            for sub in extract_substitutions(body, unquoted_heredoc=True):
                                extra_scripts.append(sub)
                else:
                    # 閉じデリミタが見つからない場合は fail-closed で残りをそのまま解析させる
                    i = saved_i
                pending = []
            if q is None:
                line_raw = []
            continue

        if q == "$'":
            if ch == "\\" and i + 1 < n:
                chunk = cmd[i : i + 2]
                out.append(chunk)
                line_raw.append(chunk)
                i += 2
                continue
            out.append(ch)
            line_raw.append(ch)
            if ch == "'":
                q = None
            i += 1
            continue

        if q == "'":
            out.append(ch)
            line_raw.append(ch)
            if ch == "'":
                q = None
            i += 1
            continue

        if q == '"':
            if ch == "\\" and i + 1 < n:
                chunk = cmd[i : i + 2]
                out.append(chunk)
                line_raw.append(chunk)
                i += 2
                continue
            if cmd.startswith("$(", i):
                end_pos, _ = _find_cmdsub_end(cmd, i)
                if end_pos > 0:
                    chunk = cmd[i:end_pos]
                    out.append(chunk)
                    line_raw.append(chunk)
                    i = end_pos
                    continue
            if ch == "`":
                end_bt = _find_backtick_end(cmd, i)
                chunk = cmd[i:end_bt]
                out.append(chunk)
                line_raw.append(chunk)
                i = end_bt
                continue
            out.append(ch)
            line_raw.append(ch)
            if ch == '"':
                q = None
            i += 1
            continue

        # q is None
        if ch == "#" and (i == 0 or cmd[i - 1] in (" ", "\t", "\n", ";", "&", "|", "(", ")")):
            nl = cmd.find("\n", i)
            if nl < 0:
                out.append(cmd[i:])
                i = n
            else:
                out.append(cmd[i:nl])
                i = nl
            continue
        if ch == "\\" and i + 1 < n:
            chunk = cmd[i : i + 2]
            out.append(chunk)
            line_raw.append(chunk)
            i += 2
            continue
        if cmd[i : i + 2] == "$'":
            q = "$'"
            out.append("$'")
            line_raw.append("$'")
            i += 2
            continue
        if cmd.startswith("$(", i):
            end_pos, _ = _find_cmdsub_end(cmd, i)
            if end_pos > 0:
                chunk = cmd[i:end_pos]
                out.append(chunk)
                line_raw.append(chunk)
                i = end_pos
                continue
        if ch == "`":
            end_bt = _find_backtick_end(cmd, i)
            chunk = cmd[i:end_bt]
            out.append(chunk)
            line_raw.append(chunk)
            i = end_bt
            continue
        if ch in ("'", '"'):
            q = ch
            out.append(ch)
            line_raw.append(ch)
            i += 1
            continue
        if ch == "<" and i + 1 < n and cmd[i + 1] == "<":
            if i + 2 < n and cmd[i + 2] == "<":
                out.append("<<<")
                line_raw.append("<<<")
                i += 3
                continue
            tag, strip_tabs, is_quoted, next_k = _parse_heredoc_delim(cmd, i)
            if tag is not None:
                pending.append((tag, strip_tabs, is_quoted))
                out.append(" ")
                line_raw.append(" ")
                i = next_k
                continue

        out.append(ch)
        line_raw.append(ch)
        i += 1

    return "".join(out), extra_scripts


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
            if q == '"' and cleaned.startswith("$(", idx):
                end_pos, _ = _find_cmdsub_end(cleaned, idx)
                if end_pos > 0:
                    buf.append(cleaned[idx:end_pos])
                    idx = end_pos
                    continue
            if q == '"' and ch == "`":
                end_bt = _find_backtick_end(cleaned, idx)
                buf.append(cleaned[idx:end_bt])
                idx = end_bt
                continue
            buf.append(ch)
            if (q == "$'" and ch == "'") or (q != "$'" and ch == q):
                q = None
            idx += 1
            continue
        if ch == "#" and (not buf or buf[-1] in (" ", "\t")):
            nl = cleaned.find("\n", idx)
            if nl < 0:
                break
            idx = nl
            continue
        if cleaned[idx : idx + 2] == "$'":
            q = "$'"
            buf.append("$'")
            idx += 2
            continue
        if cleaned.startswith("$(", idx):
            end_pos, _ = _find_cmdsub_end(cleaned, idx)
            if end_pos > 0:
                buf.append(cleaned[idx:end_pos])
                idx = end_pos
                continue
        if ch == "`":
            end_bt = _find_backtick_end(cleaned, idx)
            buf.append(cleaned[idx:end_bt])
            idx = end_bt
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
    norm_seg = _normalize_ansi_c_quotes(seg)
    cleaned_seg = _strip_unquoted_redirections(norm_seg)
    try:
        toks = shlex.split(cleaned_seg, posix=True)
    except ValueError:
        toks = cleaned_seg.split()
    nested = []
    env_vars = {}
    env_cwd = None
    state_taint = False
    via_xargs = False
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
            if not toks and any(_is_taint_env_key(ek) for ek in env_vars):
                state_taint = True
            continue
        b0 = os.path.basename(t0)
        if b0 in ("export", "declare", "typeset", "readonly", "local", "unset"):
            for arg in toks[1:]:
                k = arg.split("=", 1)[0]
                if _is_taint_env_key(k) or _is_taint_env_key(arg):
                    state_taint = True
            return [], nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b, via_xargs
        if b0 in ("source", "."):
            state_taint = True
            return [], nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b, via_xargs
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
                    u_key = toks.pop(0)
                    env_vars.pop(u_key, None)
                    if _is_taint_env_key(u_key):
                        state_taint = True
                elif opt in ("-C", "--chdir") and toks:
                    env_cwd = toks.pop(0)
                elif opt.startswith("--chdir="):
                    env_cwd = opt.split("=", 1)[1]
                elif opt.startswith("-C") and not opt.startswith("--") and len(opt) > 2:
                    env_cwd = opt[2:]
                elif opt in ("-i", "--ignore-environment"):
                    env_vars.clear()
                    state_taint = True
            continue
        if b0 in ("command", "exec", "nohup", "time"):
            toks.pop(0)
            while toks and toks[0].startswith("-"):
                opt = toks.pop(0)
                if opt == "--":
                    break
                if opt in ("-v", "-V"):
                    return [], nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b, via_xargs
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
            state_taint = True
            via_xargs = True
            toks.pop(0)
            while toks and toks[0].startswith("-"):
                opt = toks.pop(0)
                if opt in ("-I", "-J", "-L", "-n", "-P", "-s", "-d", "-E", "-a") and toks:
                    toks.pop(0)
            continue
        if b0 == "eval" and len(toks) >= 2:
            nested.append(" ".join(toks[1:]))
            state_taint = True
            return [], nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b, via_xargs
        if b0 in SHELL_BINS:
            idx = 1
            while idx < len(toks):
                arg = toks[idx]
                if arg == "-c" or (arg.startswith("-") and not arg.startswith("--") and arg.endswith("c")):
                    if idx + 1 < len(toks):
                        nested.append(toks[idx + 1])
                    return [], nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b, via_xargs
                if not arg.startswith("-"):
                    break
                idx += 1
        break
    return toks, nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b, via_xargs


def collect_all_token_lists(root_cmd: str, initial_cwd: str, redir_out: Optional[list] = None):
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

            toks, nested, env_vars, env_cwd, state_taint, open_b, close_b, saw_cont_b, via_xargs = unwrap_tokens(seg)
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
            child_taint = git_tainted or state_taint or any(_is_taint_env_key(k) for k in env_vars)
            if redir_out is not None:
                for r_tgt in _extract_unquoted_redirection_targets(seg):
                    redir_out.append((r_tgt, set(eff_cwds), dict(env_vars)))
            if toks and os.path.basename(toks[0]) == "git":
                _s, _r, c_dirs_b, gd_b, wt_b, ov_b, bang_cmd, _cc_b = parse_git_invocation(toks, env_vars, child_cwds)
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
                all_toks.append((toks, set(eff_cwds), dict(env_vars), git_tainted or state_taint, via_xargs, via_xargs or (depth > 0)))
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


def _parse_aws_opts(args):
    i = 0
    saw_unknown = False
    while i < len(args):
        t = args[i]
        if t == "--":
            return args[i + 1 :], saw_unknown
        if t in AWS_VALUED_OPTS:
            if i + 1 < len(args):
                i += 2
            else:
                i += 1
            continue
        if any(t.startswith(o + "=") for o in AWS_VALUED_OPTS):
            i += 1
            continue
        if t in AWS_BOOL_OPTS or any(t.startswith(o + "=") for o in AWS_BOOL_OPTS):
            i += 1
            continue
        if t.startswith("-"):
            saw_unknown = True
            i += 1
            continue
        break
    return args[i:], saw_unknown


def parse_git_invocation(toks, env_vars: dict, cand_cwds: set = None):
    """git グローバルオプションとエイリアスを解析し、(sub, rest, c_dirs, git_dir_raw, work_tree_raw, has_other_override, bang_alias, c_configs) を返す。"""
    i = 1
    c_dirs = []
    git_dir_raw = env_vars.get("GIT_DIR")
    work_tree_raw = env_vars.get("GIT_WORK_TREE")
    has_other_override = any(
        _is_taint_env_key(k) and k not in ("GIT_DIR", "GIT_WORK_TREE", "CDPATH") for k in env_vars
    )
    aliases = {}
    c_configs = []
    opts_with_arg = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env"}
    while i < len(toks):
        t = toks[i]
        if t in ("--help", "-h"):
            return "", [], c_dirs, git_dir_raw, work_tree_raw, has_other_override, "", c_configs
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
            elif t == "-c":
                if "=" in val:
                    k, v = val.split("=", 1)
                    kl = k.strip().lower()
                    c_configs.append((k.strip(), v))
                    if kl.startswith("alias."):
                        aliases[k.strip()[6:]] = v
                    else:
                        has_other_override = True
                else:
                    c_configs.append((val.strip(), None))
                    has_other_override = True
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
                kl = k.strip().lower()
                c_configs.append((k.strip(), v))
                if kl.startswith("alias."):
                    aliases[k.strip()[6:]] = v
                else:
                    has_other_override = True
            else:
                c_configs.append((kv.strip(), None))
                has_other_override = True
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
        seen_aliases = set()
        for _hop in range(10):
            if not sub or sub in GIT_BUILTINS or sub in seen_aliases:
                break
            alias_val = aliases.get(sub)
            if alias_val is None and cand_cwds:
                for start_cwd in cand_cwds:
                    if not start_cwd:
                        continue
                    cur_a = start_cwd
                    for cd_arg in c_dirs:
                        cur_a = _resolve_rel(cur_a, cd_arg)
                        if not cur_a:
                            break
                    if cur_a and os.path.isdir(cur_a):
                        gd_a = []
                        if git_dir_raw is not None:
                            gdr = _resolve_rel(cur_a, git_dir_raw)
                            if gdr:
                                gd_a = [f"--git-dir={gdr}"]
                        try:
                            ra = _run_subproc(
                                ["git", "-C", cur_a] + gd_a + ["config", "--get", f"alias.{sub}"],
                            )
                            if ra is not None and ra.returncode == 0 and (ra.stdout or "").strip():
                                alias_val = (ra.stdout or "").strip()
                                break
                        except Exception:
                            pass
            if alias_val is None:
                break
            seen_aliases.add(sub)
            alias_val = alias_val.strip()
            if alias_val.startswith("!"):
                tail_str = " ".join(shlex.quote(x) for x in rest)
                return "", [], c_dirs, git_dir_raw, work_tree_raw, has_other_override, (alias_val[1:] + (" " + tail_str if tail_str else "")).strip(), c_configs
            try:
                atoks = shlex.split(alias_val)
            except ValueError:
                atoks = alias_val.split()
            ai = 0
            while ai < len(atoks) and atoks[ai].startswith("-"):
                at = atoks[ai]
                if at in ("--help", "-h"):
                    return "", [], c_dirs, git_dir_raw, work_tree_raw, has_other_override, "", c_configs
                if at in opts_with_arg and ai + 1 < len(atoks):
                    aval = atoks[ai + 1]
                    if at == "-c":
                        if "=" in aval:
                            ak, av = aval.split("=", 1)
                            c_configs.append((ak.strip(), av))
                            if ak.strip().lower().startswith("alias."):
                                aliases[ak.strip()[6:]] = av
                            else:
                                has_other_override = True
                        else:
                            c_configs.append((aval.strip(), None))
                            has_other_override = True
                    else:
                        has_other_override = True
                    ai += 2
                    continue
                if at.startswith("-c") and not at.startswith("--") and len(at) > 2:
                    akv = at[3:] if at.startswith("-c=") else at[2:]
                    if "=" in akv:
                        ak, av = akv.split("=", 1)
                        c_configs.append((ak.strip(), av))
                        if ak.strip().lower().startswith("alias."):
                            aliases[ak.strip()[6:]] = av
                        else:
                            has_other_override = True
                    else:
                        c_configs.append((akv.strip(), None))
                        has_other_override = True
                    ai += 1
                    continue
                if any(at.startswith(x) for x in ("-C", "--git-dir=", "--work-tree=", "--config-env=")):
                    has_other_override = True
                ai += 1
            if ai < len(atoks):
                sub = atoks[ai]
                rest = atoks[ai + 1 :] + rest
            else:
                break
        return sub, rest, c_dirs, git_dir_raw, work_tree_raw, has_other_override, "", c_configs
    return "", [], c_dirs, git_dir_raw, work_tree_raw, has_other_override, "", c_configs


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
        r = _run_subproc(
            ["git", "-C", cur_dir, f"--git-dir={gd_resolved}", "rev-parse", "--git-dir"],
        )
        if r is None or r.returncode != 0:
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
                r_wt = _run_subproc(wt_cmd)
                actual_top = os.path.realpath((r_wt.stdout or "").strip()) if (r_wt is not None and r_wt.returncode == 0 and (r_wt.stdout or "").strip()) else ""
            except Exception:
                actual_top = ""
            if not actual_top or actual_top != gd_owner_root:
                return "", ""
            slug = origin_slug(cur, git_dir=gd_resolved)
            resolved_pairs.add((gd_owner_root, slug))
        else:
            try:
                r = _run_subproc(
                    ["git", "-C", cur, "rev-parse", "--show-toplevel"],
                )
                top = os.path.realpath((r.stdout or "").strip()) if (r is not None and r.returncode == 0 and (r.stdout or "").strip()) else ""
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


def parse_git_push_args(rest):
    """git push の引数を解析し、(saw_help, is_force, pos, saw_multi_or_delete, has_unsupported_opt, lease_refs, saw_no_follow_tags, saw_no_recurse_sub) を返す。"""
    pos = []
    lease_refs = []
    saw_help = False
    is_force = False
    saw_multi_or_delete = False
    has_unsupported_opt = False
    saw_no_follow_tags = False
    saw_no_recurse_sub = False
    after_dd = False
    idx = 0
    while idx < len(rest):
        t = rest[idx]
        if after_dd:
            pos.append(t)
            if t.startswith("+") and len(t) > 1:
                is_force = True
            idx += 1
            continue
        if t == "--":
            after_dd = True
            idx += 1
            continue
        if t in ("--help", "-h"):
            saw_help = True
            idx += 1
            continue
        if t == "--force":
            is_force = True
            idx += 1
            continue
        if t == "--no-follow-tags":
            saw_no_follow_tags = True
            idx += 1
            continue
        if t in ("--no-recurse-submodules", "--recurse-submodules=no"):
            saw_no_recurse_sub = True
            idx += 1
            continue
        if t.startswith("--follow") or t.startswith("--recurse-sub"):
            saw_multi_or_delete = True
            idx += 1
            continue
        if t.startswith("--force-w") or t.startswith("--force-i"):
            is_force = True
            opt_head, sep_eq, eq_val = t.partition("=")
            if opt_head not in ("--force-with-lease", "--force-if-includes"):
                has_unsupported_opt = True
            elif sep_eq and opt_head == "--force-with-lease" and eq_val:
                lease_refs.append(eq_val.split(":", 1)[0])
            idx += 1
            continue
        if t == "--mirror" or (t.startswith("--m") and "--mirror".startswith(t.split("=", 1)[0])):
            is_force = True
            saw_multi_or_delete = True
            idx += 1
            continue
        if t in ("--all", "--branches", "--tags", "--delete"):
            saw_multi_or_delete = True
            idx += 1
            continue
        if t == "--repo" or (t.startswith("--rep") and "--repo".startswith(t.split("=", 1)[0])):
            has_unsupported_opt = True
            idx += 2 if "=" not in t else 1
            continue
        if t in KNOWN_PUSH_SEP_VAL_LONG_OPTS:
            if idx + 1 >= len(rest):
                has_unsupported_opt = True
            idx += 2
            continue
        if t.startswith("--"):
            if "=" in t:
                opt_head = t.split("=", 1)[0]
                if opt_head not in KNOWN_PUSH_EQ_LONG_OPTS:
                    has_unsupported_opt = True
                idx += 1
                continue
            if t not in KNOWN_PUSH_BOOL_LONG_OPTS:
                has_unsupported_opt = True
            idx += 1
            continue
        if t.startswith("-") and len(t) > 1:
            took_next = False
            for pos_c, ch in enumerate(t[1:], start=1):
                if ch == "h":
                    saw_help = True
                elif ch == "f":
                    is_force = True
                elif ch == "d":
                    saw_multi_or_delete = True
                elif ch == "o":
                    if pos_c == len(t) - 1:
                        if idx + 1 >= len(rest):
                            has_unsupported_opt = True
                        idx += 2
                        took_next = True
                    break
            if not took_next:
                idx += 1
            continue
        pos.append(t)
        if t.startswith("+") and len(t) > 1:
            is_force = True
        idx += 1
    return saw_help, is_force, pos, saw_multi_or_delete, has_unsupported_opt, lease_refs, saw_no_follow_tags, saw_no_recurse_sub


def _apply_git_url_rewrites(raw_url: str, repo_root: str, gd_opt: list) -> str:
    """Git の url.<base>.pushInsteadOf / insteadOf 最長一致規則に従って raw_url を書き換える（-z で空白入りパスも保持）。"""
    r_io = _run_subproc(
        ["git", "-C", repo_root] + gd_opt + ["config", "-z", "--get-regexp", r"^url\..*\.(push)?insteadof$"],
    )
    if r_io is None:
        return ""
    raw_out = r_io.stdout or ""
    if not raw_out:
        return raw_url
    push_rules = []
    any_rules = []
    for rec in raw_out.split("\0"):
        if "\n" not in rec:
            continue
        key_raw, prefix = rec.split("\n", 1)
        kl = key_raw.lower()
        if kl.startswith("url.") and kl.endswith(".pushinsteadof"):
            base = key_raw[4:-14]
            push_rules.append((prefix, base))
        elif kl.startswith("url.") and kl.endswith(".insteadof"):
            base = key_raw[4:-10]
            any_rules.append((prefix, base))
    matched_push = [(p, b) for (p, b) in push_rules if p and raw_url.startswith(p)]
    if matched_push:
        best_p, best_b = max(matched_push, key=lambda x: len(x[0]))
        return best_b + raw_url[len(best_p) :]
    matched_any = [(p, b) for (p, b) in any_rules if p and raw_url.startswith(p)]
    if matched_any:
        best_p, best_b = max(matched_any, key=lambda x: len(x[0]))
        return best_b + raw_url[len(best_p) :]
    return raw_url


def resolve_git_force_push_repo(
    cand_cwds: set,
    git_tainted: bool,
    c_dirs: list,
    git_dir_raw,
    work_tree_raw,
    has_other_override: bool,
    remote_arg: str,
    saw_no_follow_tags: bool,
    saw_no_recurse_sub: bool,
):
    """ローカル作業リポジトリと push 先を検証し、(repo_root, gd_opt, matched_slug, dir_push_url, is_named_remote) を返す。"""
    repo_root, _fetch_slug = resolve_git_merge_repo(cand_cwds, git_tainted, c_dirs, git_dir_raw, work_tree_raw, has_other_override)
    if not repo_root or not remote_arg or remote_arg.startswith("-"):
        return "", [], "", "", False

    gd_opt = []
    if git_dir_raw is not None:
        start_cwd = next(iter(cand_cwds))
        cur = start_cwd
        for cd_arg in c_dirs:
            cur = _resolve_rel(cur, cd_arg)
        gd_res = _resolve_rel(cur, git_dir_raw)
        if os.path.isfile(gd_res):
            txt = open(gd_res, encoding="utf-8", errors="ignore").read().strip()
            if txt.startswith("gitdir:"):
                gd_res = _resolve_rel(os.path.dirname(gd_res), txt[7:].strip())
        if gd_res:
            gd_opt = [f"--git-dir={gd_res}"]

    try:
        if not saw_no_follow_tags:
            r_ft = _run_subproc(
                ["git", "-C", repo_root] + gd_opt + ["config", "--bool", "--get", "push.followTags"],
            )
            if r_ft is None or (r_ft.returncode == 0 and (r_ft.stdout or "").strip().lower() == "true"):
                return "", [], "", "", False
        if not saw_no_recurse_sub:
            r_rs = _run_subproc(
                ["git", "-C", repo_root] + gd_opt + ["config", "--get", "push.recurseSubmodules"],
            )
            if r_rs is None:
                return "", [], "", "", False
            rs_val = (r_rs.stdout or "").strip().lower() if r_rs.returncode == 0 else ""
            if rs_val and rs_val not in ("no", "false"):
                return "", [], "", "", False
            if not rs_val:
                r_sr = _run_subproc(
                    ["git", "-C", repo_root] + gd_opt + ["config", "--bool", "--get", "submodule.recurse"],
                )
                if r_sr is None or (r_sr.returncode == 0 and (r_sr.stdout or "").strip().lower() == "true"):
                    return "", [], "", "", False
    except Exception:
        return "", [], "", "", False

    try:
        r_orig = _run_subproc(
            ["git", "-C", repo_root] + gd_opt + ["remote", "get-url", "--push", "--all", "--", "origin"],
        )
        orig_urls = (
            list(dict.fromkeys(_normalize_push_url(ln, repo_root) for ln in (r_orig.stdout or "").splitlines() if ln.strip()))
            if r_orig is not None and r_orig.returncode == 0
            else []
        )
    except Exception:
        orig_urls = []
    local_origin_push_url = orig_urls[0] if len(orig_urls) == 1 else ""
    local_origin_push_slug = parse_github_origin_slug(local_origin_push_url).lower() if local_origin_push_url else ""

    r_rem = _run_subproc(
        ["git", "-C", repo_root] + gd_opt + ["remote", "get-url", "--push", "--all", "--", remote_arg],
    )
    if r_rem is None:
        return "", [], "", "", False

    if r_rem.returncode == 0:
        rem_urls = list(dict.fromkeys(_normalize_push_url(ln, repo_root) for ln in (r_rem.stdout or "").splitlines() if ln.strip()))
        if len(rem_urls) != 1:
            return "", [], "", "", False
        dest_slug = parse_github_origin_slug(rem_urls[0]).lower()
        dir_push_url = rem_urls[0] if remote_arg == "origin" else ""
        is_named_remote = True
    else:
        rewritten = _apply_git_url_rewrites(remote_arg, repo_root, gd_opt)
        if not rewritten:
            return "", [], "", "", False
        dest_slug = parse_github_origin_slug(rewritten).lower()
        dir_push_url = ""
        is_named_remote = False

    matched_slug = dest_slug if (dest_slug and local_origin_push_slug == dest_slug) else ""
    if not matched_slug and not dir_push_url:
        return "", [], "", "", False
    return repo_root, gd_opt, matched_slug, dir_push_url, is_named_remote


def _effective_default_remote(cur: str, gd_opt: list) -> str:
    try:
        rb = _run_subproc(
            ["git", "-C", cur] + gd_opt + ["symbolic-ref", "--quiet", "--short", "HEAD"],
        )
        br = (rb.stdout or "").strip() if (rb is not None and rb.returncode == 0) else ""
        if br:
            for k in (f"branch.{br}.pushRemote", "remote.pushDefault", f"branch.{br}.remote"):
                rc = _run_subproc(["git", "-C", cur] + gd_opt + ["config", "--get", k])
                if rc is not None and rc.returncode == 0 and (rc.stdout or "").strip():
                    return (rc.stdout or "").strip()
        else:
            rc = _run_subproc(["git", "-C", cur] + gd_opt + ["config", "--get", "remote.pushDefault"])
            if rc is not None and rc.returncode == 0 and (rc.stdout or "").strip():
                return (rc.stdout or "").strip()
    except Exception:
        pass
    return "origin"


def _has_configured_force_push(cand_cwds: set, c_dirs: list, gd_raw, p_pos: list, c_configs: list) -> bool:
    """引数に force フラグが無い git push でも -c や設定で mirror / +push が効くかを調べる。"""
    has_explicit_colon = len(p_pos) >= 2 and ":" in p_pos[1]
    for k_raw, v_raw in c_configs:
        kl = k_raw.lower()
        if kl.startswith("remote."):
            _rem_c, _, suf_c = k_raw[7:].rpartition(".")
            if suf_c.lower() == "mirror" and (v_raw is None or v_raw.strip().lower() in ("true", "yes", "on", "1")):
                return True
            if suf_c.lower() == "push" and not has_explicit_colon and (v_raw or "").strip().startswith("+"):
                return True

    for start_cwd in cand_cwds:
        if not start_cwd:
            continue
        cur = start_cwd
        for cd_arg in c_dirs:
            cur = _resolve_rel(cur, cd_arg)
            if not cur:
                break
        if not cur or not os.path.isdir(cur):
            continue
        gd_opt = []
        if gd_raw is not None:
            gd_res = _resolve_rel(cur, gd_raw)
            if gd_res:
                gd_opt = [f"--git-dir={gd_res}"]
        rem_name = p_pos[0] if p_pos else _effective_default_remote(cur, gd_opt)
        r_cfg = _run_subproc(
            ["git", "-C", cur] + gd_opt + ["config", "-z", "--get-regexp", r"^remote\..*\.(mirror|push)$"],
        )
        if r_cfg is None:
            return True
        for rec in (r_cfg.stdout or "").split("\0"):
            if not rec:
                continue
            if "\n" in rec:
                k_raw, val = rec.split("\n", 1)
            else:
                k_raw, val = rec, "true"
            kl = k_raw.lower()
            if not kl.startswith("remote."):
                continue
            rem_cfg, _, suffix = k_raw[7:].rpartition(".")
            if rem_name and rem_cfg != rem_name:
                continue
            if suffix.lower() == "mirror" and val.strip().lower() in ("true", "yes", "on", "1"):
                return True
            if suffix.lower() == "push" and not has_explicit_colon and val.strip().startswith("+"):
                return True
    return False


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
        redir_entries = []
        token_entries = collect_all_token_lists(command_str, real_cwd, redir_out=redir_entries)
        real_appr_dir = os.path.realpath(os.path.expanduser(approval_dir))
        yt_real = os.path.realpath(os.path.join(plugin_root(), "scripts", "yt.py"))
        has_grant = False
        has_git_config_mutation = bool(re.search(r"(?:^|[\s/])\.git/config\b", command_str))
        non_cd_cmds = 0
        for tl, _scwds, env_v, _gt, _vx, _vw in token_entries:
            if tl and os.path.basename(tl[0]) not in ("cd", "chdir", "pushd", "popd", "exit", "return"):
                non_cd_cmds += 1
            joined = " ".join([f"{k}={v}" for k, v in env_v.items()] + tl)
            has_yt_approval = False
            if "approval" in tl:
                if any(os.path.basename(x) in ("yt.py", "yt") for x in tl) or any(
                    tl[i] == "-m" and i + 1 < len(tl) and os.path.basename(tl[i + 1]) == "yt" for i in range(len(tl))
                ):
                    has_yt_approval = True
                else:
                    bases = [d for d in (_scwds or {real_cwd}) if d] or [real_cwd]
                    search_path = env_v.get("PATH") or os.environ.get("PATH") or ""
                    for idx, tok in enumerate(tl):
                        cands = []
                        if "/" in tok or tok.endswith(".py"):
                            expanded = os.path.expanduser(tok)
                            cands = [expanded] if os.path.isabs(expanded) else [os.path.join(b, expanded) for b in bases]
                        elif idx == 0 or (idx > 0 and "/" not in tok):
                            resolved = shutil.which(tok, path=search_path)
                            if resolved:
                                cands = [resolved]
                        if any(os.path.realpath(c) == yt_real for c in cands):
                            has_yt_approval = True
                            break
            if (
                any(os.path.basename(x) == "approval.py" for x in tl)
                or has_yt_approval
                or "minted-replies.log" in joined
                or real_appr_dir in joined
                or approval_dir in joined
            ):
                has_grant = True
            if tl and os.path.basename(tl[0]) == "git":
                g_sub, g_rest, _gc, _ggd, _gwt, _gov, _gb, _gcc = parse_git_invocation(tl, env_v, _scwds)
                if g_sub == "remote":
                    if g_rest and g_rest[0] not in ("-v", "--verbose", "get-url", "-h", "--help"):
                        has_git_config_mutation = True
                elif g_sub == "config":
                    read_flags = {"--get", "--get-all", "--get-regexp", "--get-urlmatch", "--list", "-l", "-h", "--help"}
                    if not any(x in read_flags for x in g_rest):
                        has_git_config_mutation = True
        has_subst_or_out_redir = bool(
            extract_substitutions(command_str)
            or _strip_unquoted_redirections(command_str) != command_str
        )
        hits.extend(_detect_bash_path_tamper(command_str, token_entries, real_cwd, yt_real, redir_entries=redir_entries))

        for toks, cand_cwds, env_vars, git_tainted, via_xargs, _via_wrapper in token_entries:
            eff_git_tainted = git_tainted or has_git_config_mutation
            prog = os.path.basename(toks[0])
            if prog not in ("git", "gh") and any(t in ("--help", "-h") for t in toks[1:]):
                continue

            if prog == "git":
                sub, rest, c_dirs, gd_raw, wt_raw, has_ov, _bang, c_configs = parse_git_invocation(toks, env_vars, cand_cwds)
                if sub == "push":
                    (
                        saw_help_p,
                        is_force,
                        p_pos,
                        saw_multi_del,
                        has_unsup_p,
                        lease_refs,
                        saw_no_ft,
                        saw_no_rs,
                    ) = parse_git_push_args(rest)
                    if saw_help_p:
                        continue
                    if not is_force and via_xargs:
                        is_force = True
                        eff_git_tainted = True
                    elif not is_force and _has_configured_force_push(cand_cwds, c_dirs, gd_raw, p_pos, c_configs):
                        is_force = True
                        saw_multi_del = True
                    if not is_force:
                        continue
                    fp_eff_tainted = eff_git_tainted or non_cd_cmds > 1 or has_subst_or_out_redir
                    if has_unsup_p:
                        targets = ["git-force-push:unsupported-option"]
                        fp_hint = "unsupported-option"
                    elif saw_multi_del:
                        targets = ["git-force-push:single-ref-only"]
                        fp_hint = "single-ref-only"
                    elif len(p_pos) < 2:
                        targets = ["git-force-push:explicit-ref-required"]
                        fp_hint = "explicit-ref-required"
                    else:
                        remote_arg = p_pos[0]
                        spec_args = p_pos[1:]
                        dst_ref = ""
                        had_colon = False
                        is_tag_kw = False
                        delete_spec = False
                        multi_spec = False
                        unqualified_colon_dst = False
                        if len(spec_args) == 2 and spec_args[0] == "tag" and spec_args[1] and not spec_args[1].startswith("+"):
                            dst_ref = f"refs/tags/{spec_args[1]}"
                            is_tag_kw = True
                        elif len(spec_args) > 1:
                            multi_spec = True
                        else:
                            raw_spec = spec_args[0]
                            spec = raw_spec[1:] if raw_spec.startswith("+") else raw_spec
                            if spec.count(":") > 1 or any(c in spec for c in ("*", "?", "[")):
                                multi_spec = True
                            elif ":" in spec:
                                had_colon = True
                                src_part, dst_part = spec.split(":", 1)
                                if not src_part:
                                    delete_spec = True
                                elif not dst_part:
                                    dst_ref = ""
                                elif not (
                                    (dst_part.startswith("refs/heads/") and len(dst_part) > 11)
                                    or (dst_part.startswith("refs/tags/") and len(dst_part) > 10)
                                ):
                                    unqualified_colon_dst = True
                                    dst_ref = dst_part
                                else:
                                    dst_ref = dst_part
                            else:
                                dst_ref = spec

                        invalid_dst = (
                            not dst_ref
                            or dst_ref in ("-", "HEAD", "FETCH_HEAD", "ORIG_HEAD", "MERGE_HEAD", "AUTO_MERGE")
                            or dst_ref.startswith(("-", "@"))
                            or dst_ref.endswith("_HEAD")
                            or (
                                dst_ref.startswith("refs/")
                                and not (
                                    (dst_ref.startswith("refs/heads/") and len(dst_ref) > 11)
                                    or (dst_ref.startswith("refs/tags/") and len(dst_ref) > 10)
                                )
                            )
                            or any(c in dst_ref for c in ("*", "?", "[", ":"))
                            or bool(HEX_OID_RE.fullmatch(dst_ref))
                        )
                        canon_dst = canonical_force_push_ref(dst_ref) if dst_ref else ""
                        lease_mismatch = any(
                            lr and canonical_force_push_ref(lr) != canon_dst for lr in lease_refs
                        )
                        if delete_spec:
                            targets = ["git-force-push:delete-not-allowed"]
                            fp_hint = "delete-not-allowed"
                        elif multi_spec:
                            targets = ["git-force-push:single-ref-only"]
                            fp_hint = "single-ref-only"
                        elif unqualified_colon_dst:
                            targets = ["git-force-push:qualify-dst-ref"]
                            fp_hint = "qualify-dst-ref"
                        elif lease_mismatch:
                            targets = ["git-force-push:unsupported-option"]
                            fp_hint = "unsupported-option"
                        elif invalid_dst:
                            targets = ["git-force-push:explicit-ref-required"]
                            fp_hint = "explicit-ref-required"
                        else:
                            fp_root, fp_gd_opt, fp_slug, fp_dir_url, is_named_rem = resolve_git_force_push_repo(
                                cand_cwds, fp_eff_tainted, c_dirs, gd_raw, wt_raw, has_ov, remote_arg, saw_no_ft, saw_no_rs
                            )
                            ref_verified = True
                            if fp_root and not had_colon and not is_tag_kw:
                                try:
                                    if is_named_rem:
                                        r_rp = _run_subproc(
                                            ["git", "-C", fp_root] + fp_gd_opt + ["config", "--get-all", f"remote.{remote_arg}.push"],
                                        )
                                        if r_rp is None or (r_rp.returncode == 0 and (r_rp.stdout or "").strip()):
                                            ref_verified = False
                                    if ref_verified and not dst_ref.startswith("refs/"):
                                        r_pd = _run_subproc(
                                            ["git", "-C", fp_root] + fp_gd_opt + ["config", "--get", "push.default"],
                                        )
                                        if r_pd is None:
                                            ref_verified = False
                                        pd_val = (r_pd.stdout or "").strip().lower() if (r_pd is not None and r_pd.returncode == 0) else ""
                                        if ref_verified and pd_val in ("upstream", "tracking"):
                                            r_bm = _run_subproc(
                                                ["git", "-C", fp_root] + fp_gd_opt + ["config", "--get", f"branch.{dst_ref}.merge"],
                                            )
                                            if r_bm is None:
                                                ref_verified = False
                                            bm_val = (r_bm.stdout or "").strip() if (r_bm is not None and r_bm.returncode == 0) else ""
                                            if bm_val and bm_val != f"refs/heads/{dst_ref}":
                                                ref_verified = False
                                        r_sh = _run_subproc(
                                            ["git", "-C", fp_root] + fp_gd_opt + ["show-ref", "--verify", "--quiet", f"refs/heads/{dst_ref}"],
                                        ) if ref_verified else None
                                        r_st = _run_subproc(
                                            ["git", "-C", fp_root] + fp_gd_opt + ["show-ref", "--verify", "--quiet", f"refs/tags/{dst_ref}"],
                                        ) if ref_verified else None
                                        if ref_verified and (r_sh is None or r_st is None or r_sh.returncode != 0 or r_st.returncode == 0):
                                            ref_verified = False
                                    elif ref_verified and dst_ref.startswith("refs/"):
                                        r_sf = _run_subproc(
                                            ["git", "-C", fp_root] + fp_gd_opt + ["show-ref", "--verify", "--quiet", dst_ref],
                                        )
                                        if r_sf is None or r_sf.returncode != 0:
                                            ref_verified = False
                                except Exception:
                                    ref_verified = False

                            if not fp_root or not ref_verified:
                                targets = ["git-force-push:unresolved-cwd"]
                                fp_hint = "unresolved-cwd"
                            else:
                                targets = []
                                if fp_slug:
                                    targets.append(encode_git_force_push_key("slug", fp_slug, canon_dst))
                                if fp_dir_url:
                                    targets.append(encode_git_force_push_key("dir", fp_root, canon_dst, fp_dir_url))
                                disp_ref = canon_dst[11:] if canon_dst.startswith("refs/heads/") else canon_dst
                                fp_hint = f"{fp_slug}@{disp_ref}" if fp_slug else f"{fp_root}@{disp_ref}"
                    hits.append(
                        {
                            "action": "force_push",
                            "label": f"git push (force: {' '.join(rest)})",
                            "targets": targets,
                            "displayHint": fp_hint,
                            "chainedGrant": has_grant,
                        }
                    )

            elif prog == "gh":
                gh_args = toks[1:]
                gi = 0
                repo_val = ""
                has_gh_hostname = False
                bad_gh_global = False
                saw_top_gh_help = False
                while gi < len(gh_args):
                    gt = gh_args[gi]
                    if gt == "--":
                        gh_args = gh_args[gi + 1 :]
                        gi = 0
                        break
                    if gt in ("--help", "-h", "--version"):
                        saw_top_gh_help = True
                        gi += 1
                        continue
                    if gt in ("-R", "--repo") and gi + 1 < len(gh_args):
                        repo_val = gh_args[gi + 1]
                        gi += 2
                        continue
                    if gt.startswith("--repo="):
                        repo_val = gt.split("=", 1)[1]
                        gi += 1
                        continue
                    if gt.startswith("-R") and not gt.startswith("--") and len(gt) > 2:
                        repo_val = gt[3:] if gt.startswith("-R=") else gt[2:]
                        bad_gh_global = True
                        gi += 1
                        continue
                    if gt == "--hostname" and gi + 1 < len(gh_args):
                        has_gh_hostname = True
                        gi += 2
                        continue
                    if gt.startswith("--hostname="):
                        has_gh_hostname = True
                        gi += 1
                        continue
                    if gt.startswith("-"):
                        bad_gh_global = True
                        gi += 1
                        continue
                    break
                rem = gh_args[gi:]
                if saw_top_gh_help and not rem:
                    continue

                gh_host_tainted = bool(
                    has_gh_hostname
                    or env_vars.get("GH_HOST")
                    or os.environ.get("GH_HOST")
                    or env_vars.get("GH_CONFIG_DIR")
                )

                def _normalize_gh_repo_spec(spec: str) -> str:
                    s = (spec or "").strip()
                    if not s:
                        return ""
                    if re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", s):
                        return s
                    m_gh = re.fullmatch(r"github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)", s, re.I)
                    if m_gh:
                        return m_gh.group(1)
                    return ""

                explicit_gh_repo = repo_val or env_vars.get("GH_REPO") or os.environ.get("GH_REPO") or ""
                if gh_host_tainted:
                    resolved_gh_slug = ""
                elif explicit_gh_repo:
                    resolved_gh_slug = _normalize_gh_repo_spec(explicit_gh_repo)
                else:
                    _gh_root, resolved_gh_slug = resolve_git_merge_repo(cand_cwds, eff_git_tainted, [], None, None, False)

                if len(rem) >= 1 and rem[0] == "api":
                    api_args = rem[1:]
                    if api_args in (["--help"], ["-h"]):
                        continue
                    method = ""
                    has_body_flag = False
                    endpoints_raw = []
                    body_texts = []
                    raw_field_texts = []
                    typed_field_texts = []
                    input_files = []
                    api_opt_tainted = bad_gh_global or gh_host_tainted
                    after_api_dd = False
                    k = 0
                    while k < len(api_args):
                        a = api_args[k]
                        if after_api_dd:
                            endpoints_raw.append(a)
                            k += 1
                            continue
                        if a == "--":
                            after_api_dd = True
                            k += 1
                            continue
                        if a in ("-X", "--method"):
                            if k + 1 < len(api_args):
                                method = api_args[k + 1].strip().upper()
                                k += 2
                            else:
                                api_opt_tainted = True
                                k += 1
                            continue
                        if a.startswith("--method="):
                            method = a.split("=", 1)[1].strip().upper()
                            k += 1
                            continue
                        if a == "--input":
                            has_body_flag = True
                            if k + 1 < len(api_args):
                                input_files.append(api_args[k + 1])
                                k += 2
                            else:
                                api_opt_tainted = True
                                k += 1
                            continue
                        if a.startswith("--input="):
                            has_body_flag = True
                            input_files.append(a.split("=", 1)[1])
                            k += 1
                            continue
                        if a == "--raw-field":
                            has_body_flag = True
                            if k + 1 < len(api_args):
                                body_texts.append(api_args[k + 1])
                                raw_field_texts.append(api_args[k + 1])
                                k += 2
                            else:
                                api_opt_tainted = True
                                k += 1
                            continue
                        if a.startswith("--raw-field="):
                            val_rf = a.split("=", 1)[1]
                            has_body_flag = True
                            body_texts.append(val_rf)
                            raw_field_texts.append(val_rf)
                            k += 1
                            continue
                        if a == "--field":
                            has_body_flag = True
                            if k + 1 < len(api_args):
                                body_texts.append(api_args[k + 1])
                                typed_field_texts.append(api_args[k + 1])
                                k += 2
                            else:
                                api_opt_tainted = True
                                k += 1
                            continue
                        if a.startswith("--field="):
                            val_tf = a.split("=", 1)[1]
                            has_body_flag = True
                            body_texts.append(val_tf)
                            typed_field_texts.append(val_tf)
                            k += 1
                            continue
                        if a == "--hostname":
                            api_opt_tainted = True
                            k += 2 if k + 1 < len(api_args) else 1
                            continue
                        if a.startswith("--hostname="):
                            api_opt_tainted = True
                            k += 1
                            continue
                        if a in ("--header", "--jq", "--template", "--cache", "--preview") and k + 1 < len(api_args):
                            k += 2
                            continue
                        if a.startswith(("--header=", "--jq=", "--template=", "--cache=", "--preview=")):
                            k += 1
                            continue
                        if a.startswith("-") and not a.startswith("--") and len(a) > 1:
                            # pflag 短オプション連結（-iX PUT, -if sha=..., -X=PUT, -fsha=... 等）を展開
                            c_idx = 1
                            consumed_next = False
                            while c_idx < len(a):
                                ch = a[c_idx]
                                if ch in ("X", "f", "F", "H", "q", "t", "p"):
                                    rem_c = a[c_idx + 1 :]
                                    if rem_c != "":
                                        val_c = rem_c[1:] if rem_c.startswith("=") else rem_c
                                    elif k + 1 < len(api_args):
                                        val_c = api_args[k + 1]
                                        consumed_next = True
                                    else:
                                        val_c = ""
                                        api_opt_tainted = True
                                    if ch == "X":
                                        method = val_c.strip().upper()
                                    elif ch == "f":
                                        has_body_flag = True
                                        body_texts.append(val_c)
                                        raw_field_texts.append(val_c)
                                    elif ch == "F":
                                        has_body_flag = True
                                        body_texts.append(val_c)
                                        typed_field_texts.append(val_c)
                                    break
                                c_idx += 1
                            k += 2 if consumed_next else 1
                            continue
                        if a.startswith("--"):
                            k += 1
                            continue
                        endpoints_raw.append(a)
                        k += 1

                    eff_slug_api = resolved_gh_slug
                    eff_method = method or ("POST" if has_body_flag else "GET")
                    gql_sources = [command_str] + body_texts
                    for ep_raw in endpoints_raw or [""]:
                        non_default_api_host = api_opt_tainted
                        if "://" in ep_raw:
                            try:
                                parsed_ep = urlparse(ep_raw)
                                ep_host = (parsed_ep.hostname or "").lower()
                                if ep_host != "api.github.com":
                                    non_default_api_host = True
                                ep_path = parsed_ep.path or ""
                            except ValueError:
                                non_default_api_host = True
                                ep_path = ep_raw
                        else:
                            ep_path = ep_raw
                        ep_path = re.split(r"[?#]", ep_path, maxsplit=1)[0]
                        raw_stripped = ep_path.strip("/")
                        was_obfuscated = (
                            "%" in ep_path
                            or "\\" in ep_path
                            or ep_path.startswith("//")
                            or ep_path.endswith("/")
                            or "//" in raw_stripped
                            or any(seg in (".", "..") for seg in raw_stripped.split("/") if seg)
                        )
                        decoded_ep = ep_path
                        for _ in range(4):
                            nxt_ep = unquote(decoded_ep)
                            if nxt_ep == decoded_ep:
                                break
                            decoded_ep = nxt_ep
                        decoded_ep = re.split(r"[?#]", decoded_ep, maxsplit=1)[0]
                        norm_stack = []
                        for seg in decoded_ep.replace("\\", "/").split("/"):
                            if not seg or seg == ".":
                                continue
                            if seg == "..":
                                if norm_stack:
                                    norm_stack.pop()
                                else:
                                    was_obfuscated = True
                                continue
                            norm_stack.append(seg)
                        endpoint = re.sub(r"/+", "/", ep_path).strip("/")
                        endpoint_norm = "/".join(norm_stack)
                        if eff_slug_api and "/" in eff_slug_api:
                            o_sub, r_sub = eff_slug_api.split("/", 1)
                            for target_ep_name in ("endpoint", "endpoint_norm"):
                                cur_ep = endpoint if target_ep_name == "endpoint" else endpoint_norm
                                cur_ep = (
                                    cur_ep.replace("{owner}", o_sub)
                                    .replace("{repo}", r_sub)
                                    .replace(":owner", o_sub)
                                    .replace(":repo", r_sub)
                                )
                                if target_ep_name == "endpoint":
                                    endpoint = cur_ep
                                else:
                                    endpoint_norm = cur_ep

                        endpoint_norm_lower = endpoint_norm.lower()
                        if endpoint_norm_lower == "graphql" or endpoint_norm_lower.endswith("/graphql"):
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
                        m_merge_exact = (
                            None
                            if was_obfuscated
                            else re.match(r"^(?:api/v3/)?repos/([^/{}:]+)/([^/{}:]+)/pulls/(\d+)/merge$", endpoint)
                        )
                        norm_segs_lower = [s.lower() for s in endpoint_norm.split("/") if s]
                        is_pulls_merge_norm = bool(
                            re.match(r"^(?:api/v3/)?repos/([^/]+)/([^/]+)/pulls/([^/]+)/merge$", endpoint_norm, re.I)
                        ) or ("pulls" in norm_segs_lower[:-1] and bool(norm_segs_lower) and norm_segs_lower[-1] in ("merge", "{branch}", ":branch"))
                        m_post = re.match(
                            r"^(?:api/v3/)?repos/([^/]+)/([^/]+)/(?:pulls/(\d+)/(?:reviews|comments)|issues(?:/(\d+)(?:/comments)?)?)$",
                            endpoint_norm,
                            re.I,
                        )
                        m_pr_reply = re.match(
                            r"^(?:api/v3/)?repos/([^/]+)/([^/]+)/pulls/(\d+)/comments/\d+/replies$",
                            endpoint_norm,
                            re.I,
                        )
                        if is_pulls_merge_norm and eff_method not in ("GET", "HEAD", "OPTIONS"):
                            api_shas = []
                            has_malformed_sha_field = False
                            for bt in raw_field_texts:
                                k_eq, sep_eq, v_eq = bt.partition("=")
                                if sep_eq and k_eq == "sha":
                                    api_shas.append(v_eq)
                                elif sep_eq and k_eq.strip().lower() == "sha":
                                    has_malformed_sha_field = True
                            for bt in typed_field_texts:
                                k_eq, sep_eq, _v_eq = bt.partition("=")
                                if sep_eq and k_eq.strip().lower() == "sha":
                                    has_malformed_sha_field = True
                            if (
                                was_obfuscated
                                or not m_merge_exact
                                or non_default_api_host
                                or len(endpoints_raw) != 1
                                or input_files
                                or has_malformed_sha_field
                                or len(api_shas) != 1
                                or not FULL_HEX_OID_RE.fullmatch(api_shas[0])
                            ):
                                api_m_tgts = (
                                    ["gh-pr-merge:unsupported-option"]
                                    if was_obfuscated
                                    else ["gh-pr-merge:missing-match-head-commit"]
                                )
                                disp_api = f"{m_merge_exact.group(1)}/{m_merge_exact.group(2)}#{m_merge_exact.group(3)}" if m_merge_exact else endpoint_norm
                            else:
                                o, r, num = m_merge_exact.groups()
                                api_m_tgts = [encode_pr_merge_key(f"{o}/{r}", num, api_shas[0])]
                                disp_api = f"{o}/{r}#{num}"
                            hits.append(
                                {
                                    "action": "merge",
                                    "label": f"gh api {endpoint_norm or endpoint}",
                                    "targets": api_m_tgts,
                                    "displayHint": disp_api,
                                    "chainedGrant": has_grant,
                                }
                            )
                        elif m_post and eff_method in ("POST", "PUT", "PATCH", "DELETE") and not (
                            eff_method == "PATCH"
                            and m_post.group(4)
                            and re.search(r"/issues/\d+$", endpoint_norm, re.I)
                            and not (was_obfuscated or non_default_api_host or input_files)
                            and bool(raw_field_texts + typed_field_texts)
                            and all(bt.partition("=")[0].strip() in ("body", "title", "assignees", "labels", "milestone") for bt in raw_field_texts + typed_field_texts)
                        ):
                            o, r, pnum, inum = m_post.groups()
                            num = pnum or inum
                            if non_default_api_host or was_obfuscated:
                                tgts = ["gh-post:non-default-host"]
                            else:
                                tgts = [f"{o}/{r}#{num}"] if num else [f"{o}/{r}"]
                            hits.append(
                                {"action": "external_post", "label": f"gh api {eff_method} {endpoint_norm}", "targets": tgts, "chainedGrant": has_grant}
                            )
                        elif m_pr_reply and eff_method == "POST":
                            o, r, pnum = m_pr_reply.groups()
                            if non_default_api_host or was_obfuscated:
                                r_tgts = ["gh-post:non-default-host"]
                            else:
                                r_tgts = [f"{o}/{r}#{pnum}"]
                            hits.append(
                                {
                                    "action": "external_post",
                                    "label": f"gh api POST {endpoint_norm}",
                                    "targets": r_tgts,
                                    "chainedGrant": has_grant,
                                }
                            )

                elif len(rem) >= 2:
                    dom, verb = rem[0], rem[1]
                    rest = rem[2:]
                    if dom == "pr" and verb == "merge":
                        pos = []
                        match_shas = []
                        saw_auto_merge = False
                        saw_merge_help = False
                        bad_pr_merge_opt = bad_gh_global or gh_host_tainted
                        merge_repo_val = repo_val
                        known_bool_flags = {"-s", "--squash", "-m", "--merge", "-r", "--rebase", "-d", "--delete-branch", "--admin", "--disable-auto"}
                        known_long_bool_eq = {"--squash", "--merge", "--rebase", "--delete-branch", "--admin", "--disable-auto"}
                        known_sep_val_flags = {"-A", "--author-email", "-b", "--body", "-F", "--body-file", "-t", "--subject"}
                        known_long_val_eq = ("--author-email=", "--body=", "--body-file=", "--subject=")
                        after_m_dd = False
                        j = 0
                        while j < len(rest):
                            t = rest[j]
                            if after_m_dd:
                                pos.append(t)
                                j += 1
                                continue
                            if t == "--":
                                after_m_dd = True
                                j += 1
                                continue
                            if t in ("--help", "-h") or t in ("--help=true", "--help=false"):
                                if t != "--help=false":
                                    saw_merge_help = True
                                j += 1
                                continue
                            if t in ("-R", "--repo"):
                                if j + 1 < len(rest):
                                    merge_repo_val = rest[j + 1]
                                    j += 2
                                else:
                                    bad_pr_merge_opt = True
                                    j += 1
                                continue
                            if t.startswith("--repo="):
                                merge_repo_val = t.split("=", 1)[1]
                                j += 1
                                continue
                            if t == "--match-head-commit":
                                if j + 1 < len(rest):
                                    match_shas.append(rest[j + 1])
                                    j += 2
                                else:
                                    bad_pr_merge_opt = True
                                    j += 1
                                continue
                            if t.startswith("--match-head-commit="):
                                match_shas.append(t.split("=", 1)[1])
                                j += 1
                                continue
                            if t in ("--auto", "--enable-auto") or t.startswith(("--auto=", "--enable-auto=")):
                                saw_auto_merge = True
                                j += 1
                                continue
                            if t in known_bool_flags:
                                j += 1
                                continue
                            if t.startswith("--") and "=" in t and t.split("=", 1)[0] in known_long_bool_eq and t.split("=", 1)[1].lower() in ("true", "false"):
                                j += 1
                                continue
                            if t in known_sep_val_flags:
                                if j + 1 < len(rest):
                                    j += 2
                                else:
                                    bad_pr_merge_opt = True
                                    j += 1
                                continue
                            if t.startswith(known_long_val_eq):
                                j += 1
                                continue
                            if t.startswith("-"):
                                # 連結短オプション（-sb, -st, -Revil/prod 等）や省略長オプションは解釈乖離防止のため拒否
                                bad_pr_merge_opt = True
                                j += 1
                                continue
                            pos.append(t)
                            j += 1

                        if saw_merge_help and not bad_pr_merge_opt:
                            continue

                        eff_merge_explicit = merge_repo_val or env_vars.get("GH_REPO") or os.environ.get("GH_REPO") or ""
                        if gh_host_tainted:
                            eff_merge_slug = ""
                        elif eff_merge_explicit:
                            eff_merge_slug = _normalize_gh_repo_spec(eff_merge_explicit)
                            if not eff_merge_slug:
                                bad_pr_merge_opt = True
                        else:
                            eff_merge_slug = resolved_gh_slug

                        disp_m = ""
                        if bad_pr_merge_opt:
                            m_tgts = ["gh-pr-merge:unsupported-option"]
                        elif not pos:
                            m_tgts = [f"gh-pr-merge-current:{eff_merge_slug or real_cwd}"]
                        elif len(pos) > 1:
                            m_tgts = [f"gh-pr-merge-arg:{eff_merge_slug or real_cwd}:{' '.join(pos)}"]
                        else:
                            p_one = pos[0].rstrip("/")
                            pm_u = re.fullmatch(r"https://github\.com/([^/\s\"']+)/([^/\s\"']+)/pull/(\d+)", p_one)
                            pr_slug_m = ""
                            pr_num_m = ""
                            if pm_u:
                                url_slug = f"{pm_u.group(1)}/{pm_u.group(2)}"
                                if merge_repo_val and _normalize_gh_repo_spec(merge_repo_val).lower() != url_slug.lower():
                                    bad_pr_merge_opt = True
                                else:
                                    pr_slug_m = url_slug
                                    pr_num_m = pm_u.group(3)
                            elif p_one.isdigit() and eff_merge_slug:
                                pr_slug_m = eff_merge_slug
                                pr_num_m = p_one
                            if bad_pr_merge_opt:
                                m_tgts = ["gh-pr-merge:unsupported-option"]
                            elif not pr_slug_m or not pr_num_m:
                                m_tgts = [f"gh-pr-merge-arg:{eff_merge_slug or real_cwd}:{pos[0]}"]
                            else:
                                disp_m = f"{pr_slug_m}#{pr_num_m}"
                                if saw_auto_merge:
                                    m_tgts = ["gh-pr-merge:auto-merge-not-allowed"]
                                elif len(match_shas) != 1 or not FULL_HEX_OID_RE.fullmatch(match_shas[0]):
                                    m_tgts = ["gh-pr-merge:missing-match-head-commit"]
                                else:
                                    m_tgts = [encode_pr_merge_key(pr_slug_m, pr_num_m, match_shas[0])]
                        hit_m = {
                            "action": "merge",
                            "label": f"gh pr merge ({' '.join(pos) or eff_merge_slug or 'current'})",
                            "targets": m_tgts,
                            "chainedGrant": has_grant,
                        }
                        if disp_m:
                            hit_m["displayHint"] = disp_m
                        hits.append(hit_m)
                    else:
                        gh_val_opts_by_cmd = {
                            ("pr", "comment"): {"-b", "--body", "-F", "--body-file"},
                            ("pr", "review"): {"-b", "--body", "-F", "--body-file"},
                            ("pr", "close"): {"-c", "--comment"},
                            ("issue", "create"): {
                                "-b", "--body", "-F", "--body-file", "-t", "--title",
                                "-a", "--assignee", "-l", "--label", "-p", "--project",
                                "-m", "--milestone", "-T", "--template", "--recover",
                            },
                            ("issue", "comment"): {"-b", "--body", "-F", "--body-file"},
                            ("issue", "close"): {"-c", "--comment", "-r", "--reason"},
                            ("issue", "delete"): set(),
                            ("release", "create"): {
                                "-t", "--title", "-n", "--notes", "-F", "--notes-file",
                                "--target", "--discussion-category", "--notes-start-tag",
                            },
                            ("release", "delete"): set(),
                        }
                        val_opts = set(gh_val_opts_by_cmd.get((dom, verb), {"-b", "--body", "-F", "--body-file"}))
                        pos = []
                        saw_other_gh_help = False
                        bad_gh_opt = bad_gh_global or gh_host_tainted
                        repo_vals = [repo_val] if repo_val else []
                        end_opts = False
                        j = 0
                        while j < len(rest):
                            t = rest[j]
                            if end_opts:
                                pos.append(t)
                                j += 1
                                continue
                            if t == "--":
                                end_opts = True
                                j += 1
                                continue
                            if t in ("--help", "-h"):
                                saw_other_gh_help = True
                                j += 1
                                continue
                            if t in ("-R", "--repo") and j + 1 < len(rest):
                                repo_vals.append(rest[j + 1])
                                j += 2
                                continue
                            if t.startswith("--repo="):
                                repo_vals.append(t.split("=", 1)[1])
                                j += 1
                                continue
                            if t.startswith("-R") and len(t) > 2:
                                repo_vals.append(t[3:] if t.startswith("-R=") else t[2:])
                                j += 1
                                continue
                            if t in val_opts and j + 1 < len(rest):
                                j += 2
                                continue
                            if t.startswith("-") and not t.startswith("--") and len(t) > 2:
                                bad_gh_opt = True
                                j += 1
                                continue
                            if not t.startswith("-"):
                                pos.append(t)
                            j += 1
                        if len(repo_vals) > 1:
                            bad_gh_opt = True
                        if saw_other_gh_help and not bad_gh_opt:
                            continue

                        repo_spec = repo_vals[0] if len(repo_vals) == 1 else ""
                        explicit_repo = repo_spec or (env_vars.get("GH_REPO") or "")
                        if not bad_gh_opt and explicit_repo:
                            eff_slug = _normalize_gh_repo_spec(explicit_repo)
                            if not eff_slug:
                                bad_gh_opt = True
                        elif bad_gh_opt:
                            eff_slug = ""
                        else:
                            eff_slug = resolved_gh_slug
                        targets = []
                        if bad_gh_opt:
                            targets = [f"gh-{dom}:unsupported-option"]
                        else:
                            for p in pos:
                                if p.startswith("https://github.com/"):
                                    targets.append(p)
                                elif p.isdigit() and eff_slug:
                                    targets.append(f"{eff_slug}#{p}")
                                elif not p.isdigit():
                                    targets.append(p)
                            if not targets:
                                targets.append(eff_slug if eff_slug else f"gh:{real_cwd}")

                        if dom == "pr" and verb in ("comment", "review", "close"):
                            if not bad_gh_opt and verb == "comment" and _is_bot_only_pr_comment(rest, eff_slug, real_cwd, env_vars, gh_host_tainted):
                                continue
                            p_tgts = targets if (bad_gh_opt or pos) else [f"gh-pr-current:{eff_slug or real_cwd}"]
                            hits.append(
                                {
                                    "action": "external_post",
                                    "label": f"gh pr {verb}",
                                    "targets": p_tgts,
                                    "chainedGrant": has_grant,
                                    "allowExtraPos": len(pos) > 1,
                                }
                            )
                        elif dom == "issue" and verb in ("create", "comment", "close", "delete"):
                            i_tgts = list(targets)
                            if not bad_gh_opt and verb == "create":
                                repo_tgt = eff_slug if eff_slug else f"gh:{real_cwd}"
                                if repo_tgt not in i_tgts:
                                    i_tgts.insert(0, repo_tgt)
                            hits.append(
                                {
                                    "action": "external_post",
                                    "label": f"gh issue {verb}",
                                    "targets": i_tgts,
                                    "chainedGrant": has_grant,
                                    "allowExtraPos": (len(pos) > 0 if verb == "create" else len(pos) > 1),
                                }
                            )
                        elif dom == "release" and verb in ("create", "delete"):
                            if bad_gh_opt:
                                rel_tgts = ["gh-release:unsupported-option"]
                            else:
                                rel_tgts = [f"gh-release:{eff_slug}"] if eff_slug else [f"gh-release:{real_cwd}"]
                                for p in pos:
                                    if eff_slug:
                                        rel_tgts.append(f"{eff_slug}@{p}")
                            hits.append({"action": "deploy", "label": f"gh release {verb}", "targets": rel_tgts, "chainedGrant": has_grant})

            elif prog == "terraform":
                rem, tcap = strip_leading_opts(toks[1:], {"-chdir"})
                if rem and rem[0] in ("apply", "destroy"):
                    t_tgts = _resolve_deploy_targets("terraform", cand_cwds, real_cwd, rel_dir=tcap.get("-chdir", ""))
                    hits.append({"action": "deploy", "label": f"terraform {rem[0]}", "targets": t_tgts, "chainedGrant": has_grant})

            elif prog == "kubectl":
                rem, _ = strip_leading_opts(toks[1:], {"-n", "--namespace", "--context", "--cluster", "--user", "--kubeconfig", "-s", "--server"})
                if rem and (rem[0] in ("apply", "delete", "patch") or rem[:2] == ["rollout", "restart"]):
                    k_tgts = _resolve_deploy_targets("kubectl", cand_cwds, real_cwd)
                    hits.append(
                        {"action": "deploy", "label": f"kubectl {' '.join(rem[:2])}", "targets": k_tgts, "chainedGrant": has_grant}
                    )

            elif prog == "helm":
                rem, _ = strip_leading_opts(toks[1:], {"-n", "--namespace", "--kube-context", "--kubeconfig"})
                if rem and rem[0] in ("upgrade", "install", "uninstall"):
                    h_tgts = _resolve_deploy_targets("helm", cand_cwds, real_cwd)
                    hits.append({"action": "deploy", "label": f"helm {rem[0]}", "targets": h_tgts, "chainedGrant": has_grant})

            elif prog in ("fly", "flyctl", "cdk", "serverless", "sls"):
                rem, _ = strip_leading_opts(toks[1:], {"-c", "--config", "-a", "--app", "--stage", "--region", "--profile"})
                if rem and rem[0] == "deploy":
                    f_tgts = _resolve_deploy_targets(prog, cand_cwds, real_cwd)
                    hits.append({"action": "deploy", "label": f"{prog} deploy", "targets": f_tgts, "chainedGrant": has_grant})

            elif prog == "wrangler":
                rem, _ = strip_leading_opts(toks[1:], {"-c", "--config", "-e", "--env"})
                if rem and rem[0] in ("deploy", "publish"):
                    w_tgts = _resolve_deploy_targets("wrangler", cand_cwds, real_cwd)
                    hits.append({"action": "deploy", "label": f"wrangler {rem[0]}", "targets": w_tgts, "chainedGrant": has_grant})

            elif prog == "vercel":
                rem, vcap = strip_leading_opts(toks[1:], {"--cwd", "--scope", "-t", "--token"})
                if not rem or rem[0] == "deploy" or "--prod" in toks[1:]:
                    v_vals = _extract_opt_values(toks[1:], {"--cwd"})
                    vercel_val_opts = {
                        "--cwd", "--scope", "-S", "-t", "--token", "-e", "--env",
                        "-b", "--build-env", "-m", "--meta", "--regions", "--archive",
                        "-A", "--local-config", "-n", "--name", "--target",
                    }
                    v_pos = _extract_positional_args(rem[1:] if (rem and rem[0] == "deploy") else rem, vercel_val_opts)
                    v_all = v_vals + v_pos
                    v_amb = len(set(v_all)) > 1
                    v_rel = v_all[0] if len(set(v_all)) == 1 else (vcap.get("--cwd", "") if not v_all else "")
                    v_tgts = _resolve_deploy_targets("vercel", cand_cwds, real_cwd, rel_dir=v_rel, ambiguous=v_amb)
                    hits.append({"action": "deploy", "label": "vercel deploy", "targets": v_tgts, "chainedGrant": has_grant})

            elif prog == "pulumi":
                rem, pcap = strip_leading_opts(toks[1:], {"-C", "--cwd", "-s", "--stack"})
                if rem and rem[0] in ("up", "destroy"):
                    p_vals = _extract_opt_values(toks[1:], {"-C", "--cwd"})
                    p_amb = len(set(p_vals)) > 1
                    p_rel = p_vals[0] if len(set(p_vals)) == 1 else (pcap.get("-C") or pcap.get("--cwd") or "")
                    p_tgts = _resolve_deploy_targets("pulumi", cand_cwds, real_cwd, rel_dir=p_rel, ambiguous=p_amb)
                    hits.append({"action": "deploy", "label": f"pulumi {rem[0]}", "targets": p_tgts, "chainedGrant": has_grant})

            elif prog == "gcloud":
                rem, _ = strip_leading_opts(toks[1:], {"--project", "--account", "--configuration", "--region", "--zone"})
                if len(rem) >= 2 and rem[0] in ("run", "app") and rem[1] == "deploy":
                    g_tgts = _resolve_deploy_targets("gcloud", cand_cwds, real_cwd)
                    hits.append({"action": "deploy", "label": f"gcloud {rem[0]} deploy", "targets": g_tgts, "chainedGrant": has_grant})

            elif prog == "aws":
                rem, saw_unknown_pre = _parse_aws_opts(toks[1:])
                matched_aws = None
                if rem:
                    svc = rem[0]
                    op_rem, saw_unknown_op = _parse_aws_opts(rem[1:])
                    if op_rem and op_rem[0] in AWS_DEPLOY_ACTIONS.get(svc, ()):
                        matched_aws = (svc, op_rem[0])
                    elif svc in AWS_DEPLOY_ACTIONS and saw_unknown_op:
                        for tok in op_rem[1:]:
                            if tok in AWS_DEPLOY_ACTIONS[svc]:
                                matched_aws = (svc, tok)
                                break
                if matched_aws is None and saw_unknown_pre:
                    for idx, tok in enumerate(toks[1:], start=1):
                        if tok in AWS_DEPLOY_ACTIONS:
                            after_svc, saw_unknown_after = _parse_aws_opts(toks[idx + 1 :])
                            if after_svc and after_svc[0] in AWS_DEPLOY_ACTIONS[tok]:
                                matched_aws = (tok, after_svc[0])
                                break
                            if saw_unknown_after:
                                for op_cand in after_svc[1:]:
                                    if op_cand in AWS_DEPLOY_ACTIONS[tok]:
                                        matched_aws = (tok, op_cand)
                                        break
                                if matched_aws is not None:
                                    break
                if matched_aws is not None:
                    resolved_aws = sorted({c for c in (cand_cwds or {real_cwd}) if c})
                    if len(resolved_aws) == 1 and "" not in (cand_cwds or set()):
                        aws_cwd = resolved_aws[0]
                        aws_tgts = [f"aws:{aws_cwd}", aws_cwd]
                    else:
                        aws_tgts = [f"aws-unresolved:{real_cwd}"]
                    hits.append(
                        {
                            "action": "deploy",
                            "label": f"aws {matched_aws[0]} {matched_aws[1]}",
                            "targets": aws_tgts,
                            "chainedGrant": has_grant,
                        }
                    )

            elif prog in ("npm", "cargo"):
                rem, ncap = strip_leading_opts(toks[1:], {"-C", "--prefix", "--manifest-path", "--registry"})
                if rem and rem[0] == "publish":
                    if prog == "npm":
                        n_vals = _extract_opt_values(toks[1:], {"-C", "--prefix"})
                        npm_val_opts = {
                            "-C", "--prefix", "--registry", "--tag", "--access", "--otp",
                            "-w", "--workspace", "--userconfig", "--cache", "--cafile",
                        }
                        n_pos = _extract_positional_args(rem[1:], npm_val_opts)
                        n_all = n_vals + n_pos
                        n_amb = len(set(n_all)) > 1
                        n_rel = n_all[0] if len(set(n_all)) == 1 else (ncap.get("-C") or ncap.get("--prefix") or "")
                        n_tgts = _resolve_deploy_targets("npm", cand_cwds, real_cwd, rel_dir=n_rel, ambiguous=n_amb)
                    else:
                        c_c_vals = _extract_opt_values(toks[1:], {"-C"})
                        c_m_vals = _extract_opt_values(toks[1:], {"--manifest-path"})
                        if c_c_vals and c_m_vals:
                            n_tgts = _resolve_deploy_targets("cargo", cand_cwds, real_cwd, ambiguous=True)
                        elif c_m_vals:
                            c_amb = len(set(c_m_vals)) > 1
                            n_tgts = _resolve_deploy_targets("cargo", cand_cwds, real_cwd, rel_dir=c_m_vals[0], manifest_file=True, ambiguous=c_amb)
                        elif c_c_vals:
                            c_amb = len(set(c_c_vals)) > 1
                            n_tgts = _resolve_deploy_targets("cargo", cand_cwds, real_cwd, rel_dir=c_c_vals[0], ambiguous=c_amb)
                        else:
                            n_tgts = _resolve_deploy_targets("cargo", cand_cwds, real_cwd)
                    hits.append({"action": "deploy", "label": f"{prog} publish", "targets": n_tgts, "chainedGrant": has_grant})

        last_toks = token_entries[-1][0] if token_entries else []
        last_is_non_cd = bool(last_toks and os.path.basename(last_toks[0]) not in ("cd", "chdir", "pushd", "popd", "exit", "return"))
        any_via_wrapper = bool(extract_substitutions(command_str)) or any(_vw for _tl, _scwds, _env, _gt, _vx, _vw in token_entries)
        for h in hits:
            h["nonCdCmds"] = non_cd_cmds
            h["totalEntries"] = len(token_entries)
            h["viaWrapper"] = any_via_wrapper
            h["trailingCmd"] = (non_cd_cmds > 1) or (not last_is_non_cd)

    elif tool_name.startswith("mcp__"):
        tl = tool_name.lower()
        if _is_safe_draft_mcp(tl):
            return []

        targets = [tool_name]
        if isinstance(tool_input, dict):
            owner = str(tool_input.get("owner") or "").strip()
            repo = str(tool_input.get("repo") or "").strip()
            pn_vals = []
            for pk in ("pullNumber", "pull_number", "issue_number", "number"):
                pv = tool_input.get(pk)
                if pv is not None and str(pv).strip():
                    s = str(pv).strip()
                    if s not in pn_vals:
                        pn_vals.append(s)
            if owner and repo and pn_vals:
                for pv in pn_vals:
                    targets.append(f"{owner}/{repo}#{pv}")
            elif owner and repo:
                targets.append(f"{owner}/{repo}")
            for k in ("channel", "channel_id", "room_id", "issueId", "issue_id", "url", "to"):
                v = tool_input.get(k)
                if v is not None and str(v).strip():
                    targets.append(str(v).strip())

        if re.search(r"(?:^|__)merge_pull_request$", tl) or re.search(r"github.*merge_pull_request", tl):
            mcp_owner = str(tool_input.get("owner") or "").strip() if isinstance(tool_input, dict) else ""
            mcp_repo = str(tool_input.get("repo") or "").strip() if isinstance(tool_input, dict) else ""
            mcp_pn = (tool_input.get("pullNumber") or tool_input.get("pull_number")) if isinstance(tool_input, dict) else None
            mcp_sha = str(tool_input.get("sha") or "").strip() if isinstance(tool_input, dict) else ""
            if mcp_owner and mcp_repo and mcp_pn and FULL_HEX_OID_RE.fullmatch(mcp_sha):
                mcp_m_tgts = [encode_pr_merge_key(f"{mcp_owner}/{mcp_repo}", str(mcp_pn), mcp_sha)]
                mcp_disp = f"{mcp_owner}/{mcp_repo}#{mcp_pn}"
            else:
                mcp_m_tgts = ["gh-pr-merge:missing-match-head-commit"]
                mcp_disp = f"{mcp_owner}/{mcp_repo}#{mcp_pn}" if (mcp_owner and mcp_repo and mcp_pn) else tool_name
            hits.append({"action": "merge", "label": tool_name, "targets": mcp_m_tgts, "displayHint": mcp_disp, "chainedGrant": False})
        elif re.search(r"(slack|chatwork|discord|teams|gmail|mail).*(post|send|reply|forward|publish|submit|dispatch|schedule(?:_message|_draft|_post|_email|$)|create_message|add_message)", tl):
            hits.append({"action": "external_post", "label": tool_name, "targets": targets, "chainedGrant": False})
        elif re.search(r"linear.*(update_issue|save_issue|create_issue|delete_issue|create_comment|save_comment|add_issue_comment)", tl):
            if not isinstance(tool_input, dict):
                hits.append({"action": "external_post", "label": f"{tool_name} (Linear)", "targets": ["linear:invalid-or-ambiguous-target"], "chainedGrant": False})
            else:
                issue_refs = []
                bad_id_field = False
                for ik in ("id", "issueId", "issue_id", "identifier", "issueKey", "issue_key"):
                    if ik in tool_input and tool_input.get(ik) is not None:
                        iv = tool_input.get(ik)
                        if not isinstance(iv, str) or not iv.strip():
                            bad_id_field = True
                        else:
                            s = iv.strip()
                            if s not in issue_refs:
                                issue_refs.append(s)
                if re.search(r"(delete_issue|create_comment|save_comment|add_issue_comment)", tl):
                    uniq_ids = {r.lower() for r in issue_refs}
                    if not bad_id_field and len(uniq_ids) == 1:
                        c_targets = issue_refs
                    else:
                        c_targets = ["linear:invalid-or-ambiguous-target"]
                    hits.append({"action": "external_post", "label": tool_name, "targets": c_targets, "chainedGrant": False})
                else:
                    bad_state_field = False
                    has_closed_or_opaque_state = False
                    has_non_initial_state = False
                    for sk in ("state", "status", "stateName", "state_name", "statusName", "status_name"):
                        if sk in tool_input and tool_input.get(sk) is not None:
                            sv = tool_input.get(sk)
                            if not isinstance(sv, str) or not sv.strip():
                                bad_state_field = True
                                has_closed_or_opaque_state = True
                                has_non_initial_state = True
                            else:
                                sl = sv.strip().lower()
                                is_uuid = bool(re.fullmatch(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", sl))
                                if is_uuid or sl in ("done", "canceled", "cancelled", "completed", "duplicate", "won't fix", "wontfix", "closed", "archived"):
                                    has_closed_or_opaque_state = True
                                if sl not in ("backlog", "todo", "triage", "unstarted"):
                                    has_non_initial_state = True
                    for sk in ("stateId", "state_id", "statusId", "status_id"):
                        if sk in tool_input and tool_input.get(sk) is not None:
                            sv = tool_input.get(sk)
                            if not isinstance(sv, str) or not sv.strip():
                                bad_state_field = True
                            has_closed_or_opaque_state = True
                            has_non_initial_state = True
                    is_create_call = ("create_issue" in tl) or ("save_issue" in tl and not issue_refs)
                    if is_create_call or has_closed_or_opaque_state:
                        # 既存の Issue の変更は Issue の ID だけで照合する。新規起票は単一の linear-team:* のみとし、不正型・空文字 state・終了/未知 state・複数 ID/チーム矛盾・create_issue のダミー id 混入時は既存ツール名トークンでも通過できない一致不能ターゲットに落とす。
                        if bad_id_field or bad_state_field or ("create_issue" in tl and issue_refs):
                            issue_targets = ["linear:invalid-or-ambiguous-target"]
                        elif issue_refs:
                            uniq_ids = {r.lower() for r in issue_refs}
                            issue_targets = issue_refs if len(uniq_ids) == 1 else ["linear:invalid-or-ambiguous-target"]
                        elif has_non_initial_state:
                            issue_targets = ["linear:invalid-or-ambiguous-target"]
                        else:
                            lt_targets = []
                            bad_team_field = False
                            for tk in ("team", "teamId", "team_id", "teamKey", "team_key", "teamName", "team_name"):
                                if tk in tool_input and tool_input.get(tk) is not None:
                                    tv = tool_input.get(tk)
                                    if not isinstance(tv, str) or not tv.strip():
                                        bad_team_field = True
                                    else:
                                        lt_tok = f"linear-team:{tv.strip()}"
                                        if lt_tok not in lt_targets:
                                            lt_targets.append(lt_tok)
                            uniq_lt = {t.lower() for t in lt_targets}
                            issue_targets = lt_targets if (not bad_team_field and len(uniq_lt) == 1) else ["linear:invalid-or-ambiguous-target"]
                        hits.append({"action": "external_post", "label": f"{tool_name} (create/Done/Canceled)", "targets": issue_targets, "chainedGrant": False})
        elif re.search(
            r"(github|linear|jira|notion).*(create_issue|delete_issue|add_issue_comment|create_comment|save_comment|create_pull_request_review|pull_request_review_write)",
            tl,
        ):
            hits.append({"action": "external_post", "label": tool_name, "targets": targets, "chainedGrant": False})
        elif re.search(r"github.*update_issue", tl) and isinstance(tool_input, dict) and str(tool_input.get("state") or "").lower() == "closed":
            hits.append({"action": "external_post", "label": f"{tool_name} (close)", "targets": targets, "chainedGrant": False})
        elif re.search(r"calendar.*(create_event|update_event|patch_event)", tl) and isinstance(tool_input, dict) and tool_input.get("attendees"):
            hits.append({"action": "external_post", "label": f"{tool_name} (with attendees)", "targets": targets, "chainedGrant": False})

    return hits


_BOT_PR_COMMENT_RE = re.compile(
    r"^@coderabbitai[ \t]+(?:review|full[ \t]+review|summary|run[ \t]+pre-merge[ \t]+checks|help)$",
    re.I,
)
_GH_PR_URL_RE = re.compile(r"^https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/pull/([0-9]+)(?:/.*)?$", re.I)


def _norm_gh_repo_spec(spec: str) -> str:
    s = (spec or "").strip()
    if not s:
        return ""
    if re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", s):
        return s
    m_gh = re.fullmatch(r"github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)", s, re.I)
    if m_gh:
        return m_gh.group(1)
    return ""


def _is_own_github_pr(eff_slug: str, pos_vals: list, repo_vals: list, real_cwd: str, env_vars: dict) -> bool:
    """対象の GitHub PR の作成者が、現在の gh 認証ユーザー本人であることを検証する（失敗・タイムアウト・他者 PR・インライン環境変数上書きはすべて False）。"""
    if env_vars:
        return False
    slug = eff_slug
    pr_num = ""
    if len(pos_vals) == 1:
        p = pos_vals[0]
        m = _GH_PR_URL_RE.fullmatch(p)
        if m:
            if repo_vals:
                return False
            slug, pr_num = m.group(1), m.group(2)
        elif p.isascii() and p.isdigit() and slug:
            if len(repo_vals) == 1 and _norm_gh_repo_spec(repo_vals[0]).lower() != slug.lower():
                return False
            pr_num = p
        else:
            return False
    else:
        return False
    if not slug or not pr_num:
        return False

    def _next_timeout() -> Optional[float]:
        if _ACTIVE_DEADLINE is None:
            return 4.0
        rem = _ACTIVE_DEADLINE - time.monotonic()
        if rem < 0.5:
            return None
        return min(4.0, rem)

    try:
        t1 = _next_timeout()
        if t1 is None:
            return False
        me_p = subprocess.run(
            ["gh", "api", "user", "--jq", ".login"],
            cwd=real_cwd,
            capture_output=True,
            text=True,
            timeout=t1,
            check=False,
        )
        if me_p.returncode != 0:
            return False
        me = (me_p.stdout or "").strip()
        if not me or "\n" in me:
            return False
        t2 = _next_timeout()
        if t2 is None:
            return False
        pr_p = subprocess.run(
            ["gh", "pr", "view", pr_num, "-R", slug, "--json", "author", "--jq", ".author.login"],
            cwd=real_cwd,
            capture_output=True,
            text=True,
            timeout=t2,
            check=False,
        )
        if pr_p.returncode != 0:
            return False
        author = (pr_p.stdout or "").strip()
        if not author or "\n" in author:
            return False
        return me.lower() == author.lower()
    except Exception:
        return False


def _is_bot_only_pr_comment(rest: list, eff_slug: str, real_cwd: str, env_vars: dict, gh_host_tainted: bool) -> bool:
    """`gh pr comment` が自 PR 宛てかつ安全な bot コマンド単体（例: `@coderabbitai run pre-merge checks`）の 1 行リテラルのみなら True。
    他者 PR・approve/resolve 等の状態変更コマンド・-F/--body-file・--edit-last・複数 --body/-R・追加メンション・改行・変数展開・インライン環境変数・不明オプションを含む場合はすべて False（fail-closed）。
    """
    if gh_host_tainted or env_vars:
        return False
    body_vals = []
    repo_vals = []
    pos_vals = []
    end_opts = False
    j = 0
    while j < len(rest):
        t = rest[j]
        if end_opts:
            pos_vals.append(t)
            j += 1
            continue
        if t == "--":
            end_opts = True
            j += 1
            continue
        if t in ("-R", "--repo"):
            if j + 1 >= len(rest) or not rest[j + 1].strip():
                return False
            repo_vals.append(rest[j + 1])
            j += 2
            continue
        if t.startswith("--repo="):
            rv = t.split("=", 1)[1]
            if not rv.strip():
                return False
            repo_vals.append(rv)
            j += 1
            continue
        if t in ("-b", "--body"):
            if j + 1 >= len(rest):
                return False
            body_vals.append(rest[j + 1])
            j += 2
            continue
        if t.startswith("--body="):
            body_vals.append(t.split("=", 1)[1])
            j += 1
            continue
        if t.startswith("-"):
            return False
        pos_vals.append(t)
        j += 1
    if len(body_vals) != 1 or len(pos_vals) != 1 or len(repo_vals) > 1:
        return False
    body = body_vals[0]
    if "\n" in body or "\r" in body:
        return False
    if not _BOT_PR_COMMENT_RE.fullmatch(body.strip()):
        return False
    return _is_own_github_pr(eff_slug, pos_vals, repo_vals, real_cwd, env_vars)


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
    return f"fp:{digest}"


EXPLICIT_ALLOW_BARE_PROGS = {
    "gh",
    "git",
    "aws",
    "gcloud",
    "kubectl",
    "helm",
    "terraform",
    "serverless",
    "sls",
    "vercel",
    "fly",
    "flyctl",
    "wrangler",
    "cdk",
    "pulumi",
    "npm",
    "cargo",
}

DESTRUCTIVE_ALLOW_WORDS = ("delete", "destroy", "uninstall", "remove")


def _strip_safe_quoted_heredocs(command_str: str) -> Optional[str]:
    """クォート外の非展開 heredoc（<<'TAG' / <<"TAG" / <<\\TAG）のみをクォート追跡付きで除去する。

    無クォート heredoc、here-string（<<<）、閉じデリミタ欠落があれば None を返す。
    クォート内の偽 <<'EOF' は heredoc として扱わずそのまま残す。
    """
    n = len(command_str)
    i = 0
    q = None
    out = []
    pending = []  # list of (tag, strip_tabs)
    while i < n:
        ch = command_str[i]
        if ch == "\n":
            out.append("\n")
            i += 1
            if q is None and pending:
                for tag, strip_tabs in pending:
                    found = False
                    while i <= n:
                        nl = command_str.find("\n", i)
                        if nl < 0:
                            line = command_str[i:]
                            next_i = n
                        else:
                            line = command_str[i:nl]
                            next_i = nl + 1
                        cmp_line = line.lstrip("\t") if strip_tabs else line
                        i = next_i
                        if cmp_line == tag:
                            found = True
                            break
                        if nl < 0:
                            break
                    if not found:
                        return None
                pending = []
            continue

        if q == "'":
            out.append(ch)
            if ch == "'":
                q = None
            i += 1
            continue

        if q == '"':
            if ch == "\\" and i + 1 < n:
                out.append(command_str[i : i + 2])
                i += 2
                continue
            out.append(ch)
            if ch == '"':
                q = None
            i += 1
            continue

        # q is None
        if ch == "#" and (i == 0 or command_str[i - 1] in (" ", "\t", "\n", ";", "&", "|", "(", ")")):
            return None  # クォート外コメントは allow 対象外（# <<'tag' 偽装の根絶）
        if ch == "\\" and i + 1 < n:
            out.append(command_str[i : i + 2])
            i += 2
            continue
        if ch in ("'", '"'):
            q = ch
            out.append(ch)
            i += 1
            continue
        if ch == "<" and i + 1 < n and command_str[i + 1] == "<":
            if i + 2 < n and command_str[i + 2] == "<":
                return None  # here-string (<<<) は対象外
            j = i + 2
            strip_tabs = False
            if j < n and command_str[j] == "-":
                strip_tabs = True
                j += 1
            while j < n and command_str[j] in (" ", "\t"):
                j += 1
            if j >= n:
                return None
            # クォート付きデリミタのみ許可: 'TAG', "TAG", \TAG
            if command_str[j] == "'":
                end_q = command_str.find("'", j + 1)
                if end_q < 0 or end_q == j + 1:
                    return None
                tag = command_str[j + 1 : end_q]
                if "\n" in tag:
                    return None
                j = end_q + 1
            elif command_str[j] == '"':
                end_q = command_str.find('"', j + 1)
                if end_q < 0 or end_q == j + 1:
                    return None
                tag = command_str[j + 1 : end_q]
                if any(c in tag for c in ("\n", "$", "`", "\\")):
                    return None
                j = end_q + 1
            elif command_str[j] == "\\":
                k = j + 1
                while k < n and command_str[k] not in (" ", "\t", "\n", ";", "&", "|", "<", ">", "(", ")", "'", '"', "$", "`", "\\"):
                    k += 1
                if k == j + 1:
                    return None
                tag = command_str[j + 1 : k]
                j = k
            else:
                return None  # 無クォート heredoc は展開が起きるため不可
            # デリミタ直後が区切り文字であることを確認
            if j < n and command_str[j] not in (" ", "\t", "\n", ";", "&", "|"):
                return None
            pending.append((tag, strip_tabs))
            out.append(" ")
            i = j
            continue

        out.append(ch)
        i += 1

    if pending:
        return None
    return "".join(out)


def _has_dollar_or_backtick_outside_single_quotes(cleaned: str) -> bool:
    """無クォート・ダブルクォート内（シングルクォート外）に $ または ` が 1 文字でも含まれるか。

    クォート状態（None / ' / "）とバックスラッシュを追跡し、"don't ..." や \\' による反転を防ぐ。
    """
    q = None
    n = len(cleaned)
    i = 0
    while i < n:
        ch = cleaned[i]
        if q == "'":
            if ch == "'":
                q = None
            i += 1
            continue
        if q == '"':
            if ch == "\\" and i + 1 < n:
                if cleaned[i + 1] in ("$", "`"):
                    return True
                i += 2
                continue
            if ch == '"':
                q = None
                i += 1
                continue
            if ch in ("$", "`"):
                return True
            i += 1
            continue
        # q is None
        if ch == "\\" and i + 1 < n:
            if cleaned[i + 1] in ("$", "`"):
                return True
            i += 2
            continue
        if ch in ("'", '"'):
            q = ch
            i += 1
            continue
        if ch in ("$", "`"):
            return True
        i += 1
    return False


def _is_simple_cd_segment(seg: str) -> bool:
    if _strip_unquoted_redirections(seg) != seg:
        return False
    try:
        toks = shlex.split(seg, posix=True)
    except ValueError:
        return False
    if len(toks) != 2 or toks[0] != "cd":
        return False
    dest = toks[1]
    if not dest or dest == "-" or dest.startswith("-") or any(c in dest for c in ("$", "`", "*", "?", "[")):
        return False
    return True


MAIL_ALLOWED_KEYS = {
    "to",
    "subject",
    "body",
    "text",
    "html",
    "content",
    "message",
    "threadid",
    "thread_id",
    "in_reply_to",
    "references",
    "reply_to_message_id",
}
SIMPLE_CHANNEL_ID_RE = re.compile(r"^[A-Za-z0-9._#-]+$")


def _is_strict_allow_bash(command_str: str, hit: dict, meta: dict) -> bool:
    """ボード承認済みトークンで通過した単一 Bash コマンドに限り明示 allow を許可してよいか判定する。"""
    if not command_str or not command_str.strip():
        return False
    if hit.get("allowExtraPos"):
        return False
    cleaned = _strip_safe_quoted_heredocs(command_str)
    if cleaned is None:
        return False
    # 非 heredoc コマンドでは detect_hits 側の単一コマンド指標とも整合を要求
    if cleaned == command_str and (hit.get("viaWrapper") or hit.get("nonCdCmds") != 1 or hit.get("trailingCmd")):
        return False
    if _has_unquoted_function_def(cleaned):
        return False
    if _has_dollar_or_backtick_outside_single_quotes(cleaned):
        return False
    if extract_substitutions(cleaned):
        return False

    events = split_shell_events(cleaned)
    segs = []
    for ev_kind, seg, op in events:
        if ev_kind in ("OPEN_SUB", "CLOSE_SUB"):
            return False
        s = seg.strip()
        if not s:
            if op not in ("", "\n"):
                return False
            continue
        segs.append((s, op))

    if len(segs) == 1:
        cmd_seg, cmd_op = segs[0]
        if cmd_op not in ("", "\n"):
            return False
    elif len(segs) == 2:
        cd_seg, cd_op = segs[0]
        cmd_seg, cmd_op = segs[1]
        if cd_op != "&&" or cmd_op not in ("", "\n"):
            return False
        if not _is_simple_cd_segment(cd_seg):
            return False
    else:
        return False

    if _strip_unquoted_redirections(cmd_seg) != cmd_seg:
        return False
    try:
        raw_toks = shlex.split(cmd_seg, posix=True)
    except ValueError:
        return False
    if not raw_toks:
        return False

    prog = raw_toks[0]
    if prog not in EXPLICIT_ALLOW_BARE_PROGS:
        return False

    if prog == "git":
        for tok in raw_toks[1:]:
            if (tok.startswith("-c") and not tok.startswith("--")) or tok in (
                "--config-env",
                "--exec",
                "--receive-pack",
            ) or tok.startswith(("--config-env=", "--exec=", "--receive-pack=")):
                return False
    elif prog == "terraform":
        for tok in raw_toks[1:]:
            if tok in ("-destroy", "--destroy") or tok.startswith(("-destroy=", "--destroy=")):
                return False

    label_low = str(hit.get("label") or "").lower()
    if any(re.search(rf"(?:^|[\s:/_-]){w}(?:$|[\s:/_-])", label_low) for w in DESTRUCTIVE_ALLOW_WORDS):
        return False

    # external_post は全ターゲットがトークンの正規化ターゲットに一致することを要求
    if hit.get("action") == "external_post":
        hit_targets = [str(t) for t in (hit.get("targets") or []) if str(t)]
        token_norms = {str(x) for x in (meta.get("normalizedTargets") or []) if str(x)}
        if not hit_targets or not token_norms:
            return False
        if not all(bool(normalize_targets(t) & token_norms) for t in hit_targets):
            return False

    return True


def _is_strict_allow_mcp(tool_name: str, tool_input: object, hit: dict, meta: dict) -> bool:
    """ボード承認済みトークンで通過した MCP 呼び出しに限りサービス別の閉じた必須宛先検証で allow を判定する。"""
    if not (meta.get("isBoardOrigin") and meta.get("boardScoped")):
        return False
    if not isinstance(tool_input, dict):
        return False
    tl = tool_name.lower()
    if any(re.search(rf"(?:^|[_-]){w}(?:$|[_-])", tl) for w in DESTRUCTIVE_ALLOW_WORDS):
        return False
    token_norms = {str(x).lower() for x in (meta.get("normalizedTargets") or []) if str(x)}
    if not token_norms:
        return False

    # 1. Mail (gmail / mail): 純粋単一メールアドレスのみ・許可キー以外禁止
    if "gmail" in tl or "mail" in tl:
        for k, v in tool_input.items():
            kl = str(k).lower()
            if kl not in MAIL_ALLOWED_KEYS and v is not None and v != "":
                return False
        to_val = str(tool_input.get("to") or "").strip()
        if not to_val or not EMAIL_RE.fullmatch(to_val):
            return False
        return to_val.lower() in token_norms

    # 2. Slack / Discord / Chatwork: 必須チャネル/ルーム ID キーの全値が単純識別子で完全一致
    if any(svc in tl for svc in ("slack", "discord", "chatwork")):
        ch_vals = []
        for ck in ("channel", "channel_id", "room_id"):
            cv = tool_input.get(ck)
            if cv is not None and str(cv).strip():
                ch_vals.append(str(cv).strip())
        if not ch_vals:
            return False
        return all(bool(SIMPLE_CHANNEL_ID_RE.fullmatch(v)) and (v.lower() in token_norms) for v in ch_vals)

    # 3. GitHub: owner/repo 必須スラグ + 番号付きは全番号一致 / create_issue は repo 一致
    if "github" in tl or re.search(r"(?:^|__)merge_pull_request$", tl):
        owner = str(tool_input.get("owner") or "").strip()
        repo = str(tool_input.get("repo") or "").strip()
        slug = f"{owner}/{repo}"
        if not owner or not repo or not SLUG_ONLY_RE.fullmatch(slug):
            return False
        slug_low = slug.lower()
        if hit.get("action") == "merge":
            pns = []
            for pk in ("pullNumber", "pull_number"):
                pv = tool_input.get(pk)
                if pv is not None and str(pv).strip():
                    pns.append(str(pv).strip())
            if not pns or len(set(pns)) != 1 or not pns[0].isdigit():
                return False
            return True
        if "create_issue" in tl:
            return slug_low in token_norms
        pns = []
        for pk in ("pullNumber", "pull_number", "issue_number", "number"):
            pv = tool_input.get(pk)
            if pv is not None and str(pv).strip():
                pns.append(str(pv).strip())
        if not pns:
            return False
        return all(pv.isdigit() and (f"{slug_low}#{pv}" in token_norms) for pv in pns)

    # 4. Linear: 既存 Issue 更新・コメントは LINEAR_ID_RE 単一一致、新規起票（id なし・初期状態のみ）は team が linear-team:<team> に一致
    if "linear" in tl:
        if not re.search(r"(update_issue|save_issue|create_issue|create_comment|save_comment|add_issue_comment)", tl):
            return False
        l_ids = []
        for ik in ("id", "issueId", "issue_id", "identifier", "issueKey", "issue_key"):
            if ik in tool_input and tool_input.get(ik) is not None:
                iv = tool_input.get(ik)
                if not isinstance(iv, str) or not iv.strip():
                    return False
                l_ids.append(iv.strip())
        for sk in ("state", "status", "stateName", "state_name", "statusName", "status_name", "stateId", "state_id", "statusId", "status_id"):
            if sk in tool_input and tool_input.get(sk) is not None:
                sv = tool_input.get(sk)
                if not isinstance(sv, str) or not sv.strip():
                    return False
        if l_ids:
            if "create_issue" in tl or len({v.lower() for v in l_ids}) != 1:
                return False
            return all(bool(LINEAR_ID_RE.fullmatch(v)) and (v.lower() in token_norms) for v in l_ids)
        if "save_issue" in tl or "create_issue" in tl:
            for sk in ("state", "status", "stateName", "state_name", "statusName", "status_name"):
                if sk in tool_input and tool_input.get(sk) is not None:
                    sv = tool_input.get(sk)
                    if not isinstance(sv, str) or sv.strip().lower() not in ("backlog", "todo", "triage", "unstarted"):
                        return False
            for sk in ("stateId", "state_id", "statusId", "status_id"):
                if sk in tool_input and tool_input.get(sk) is not None:
                    return False
            t_vals = []
            for tk in ("team", "teamId", "team_id", "teamKey", "team_key", "teamName", "team_name"):
                if tk in tool_input and tool_input.get(tk) is not None:
                    tv = tool_input.get(tk)
                    if not isinstance(tv, str) or not tv.strip():
                        return False
                    t_vals.append(tv.strip())
            if not t_vals or len({v.lower() for v in t_vals}) != 1:
                return False
            return all(
                bool(re.fullmatch(r"[A-Za-z0-9_](?:[A-Za-z0-9_.-]*[A-Za-z0-9_-])?", v)) and (f"linear-team:{v.lower()}" in token_norms)
                for v in t_vals
            )
        return False

    # その他（Notion / Jira / Teams / Calendar 等）は自動 allow せず passthrough
    return False


def _try_reserve_record(
    action: str,
    targets: list,
    invocation_id: str,
    releasable: bool,
    remote_sha_fetcher: RemoteShaFetcher,
    pr_meta_fetcher: PrMetaFetcher,
    pure_base_merge_verifier: PureBaseMergeVerifier,
    repo_dir: str,
    deadline: float,
):
    try:
        return reserve_record_with_meta(
            action,
            targets,
            lease_seconds=DEFAULT_LEASE_SECONDS,
            invocation_id=invocation_id,
            releasable=releasable,
            remote_sha_fetcher=remote_sha_fetcher,
            pr_meta_fetcher=pr_meta_fetcher,
            pure_base_merge_verifier=pure_base_merge_verifier,
            repo_dir=repo_dir,
            deadline=deadline,
        )
    except Exception:
        return None


def _run(
    remote_sha_fetcher: RemoteShaFetcher = None,
    pure_base_merge_verifier: PureBaseMergeVerifier = None,
    pr_meta_fetcher: PrMetaFetcher = None,
) -> int:
    global _ACTIVE_DEADLINE
    cfg_file = config_paths()[0]
    if not os.path.isfile(cfg_file):
        return 0
    fallback_cwd = os.getcwd()
    appr_dir = resolve_approval_dir()
    yt_entry = os.path.join(plugin_root(), "scripts", "yt.py")
    raw_input = sys.stdin.read()
    if not raw_input.strip():
        sys.stderr.write("stop-gate internal error: empty hook payload\n")
        return 1
    try:
        payload = json.loads(raw_input)
    except Exception as e:
        sys.stderr.write(f"stop-gate internal error: {e}\n")
        return 1
    if not isinstance(payload, dict):
        sys.stderr.write("stop-gate internal error: hook payload must be a JSON object\n")
        return 1

    deadline = time.monotonic() + 7.0
    _ACTIVE_DEADLINE = deadline
    try:
        hits = detect_hits(payload, fallback_cwd, appr_dir)
    finally:
        _ACTIVE_DEADLINE = None
    if not hits:
        return 0

    has_tu = bool(str(payload.get("tool_use_id") or "").strip())
    inv_id = _invocation_key(payload, fallback_cwd)
    payload_cwd = str(payload.get("cwd") or fallback_cwd or "")
    blocked = []
    must_deny = False
    unspecific = False
    had_chained_grant = False
    reserved_token_ids = []
    reserved_metas = []
    try:
        for h in hits:
            if h.get("forceDeny"):
                blocked.append(f"- `{h['label']}`: {h.get('reason') or '承認状態・内部状態ファイルの直接変更・削除は禁止されています。'}")
                must_deny = True
                unspecific = True
                continue
            if h.get("forceAsk"):
                blocked.append(f"- `{h['label']}`: {h.get('reason') or 'your-turn 設定ファイルの変更にはユーザーの画面確認が必要です。'}")
                continue
            if h.get("chainedGrant"):
                blocked.append(
                    f"- `{h['label']}` ({h['action']}): `yt.py approval`（または承認ディレクトリ操作）と対象コマンドを同じ Bash 呼び出しに含めることはできません。ユーザーの返事を確認した手順で承認レコードを発行してから実行してください。"
                )
                must_deny = True
                had_chained_grant = True
                continue
            res_meta = _try_reserve_record(
                h["action"],
                [str(t) for t in (h.get("targets") or [])],
                invocation_id=inv_id,
                releasable=False,
                remote_sha_fetcher=remote_sha_fetcher,
                pr_meta_fetcher=pr_meta_fetcher,
                pure_base_merge_verifier=pure_base_merge_verifier,
                repo_dir=payload_cwd,
                deadline=deadline,
            )
            if res_meta:
                reserved_token_ids.append(str(res_meta["id"]))
                reserved_metas.append(res_meta)
                continue
            if h.get("optional"):
                continue
            tgts = h.get("targets") or []
            raw_hint = str(tgts[-1] if (len(tgts) >= 2 and str(tgts[0]).startswith("mcp__")) else (tgts[0] if tgts else "<対象>"))
            display_hint = "<owner/repo>@<ブランチ>" if raw_hint.startswith("git-force-push:") else str(h.get("displayHint") or raw_hint)
            if raw_hint.startswith(("gh-pr-merge-current:", "gh-pr-current:")):
                extra_note = "（番号を省略せず `gh pr ... <番号>` で実行してください）"
            elif raw_hint == "gh-graphql-merge":
                extra_note = "（GraphQL ではなく `gh pr merge <番号> --match-head-commit <SHA>` で実行してください）"
            elif raw_hint == "gh-pr-merge:missing-match-head-commit":
                extra_note = "（PR のマージには承認済み 40 桁 head SHA の指定［`gh pr merge <番号> --match-head-commit <SHA>` または `gh api ... -f sha=<SHA>`］が必須です）"
            elif raw_hint == "gh-pr-merge:auto-merge-not-allowed":
                extra_note = "（未レビューコミットの混入を防ぐため `--auto` は使用できません。CI 通過後に `--match-head-commit <SHA>` で実行してください）"
            elif raw_hint == "gh-pr-merge:unsupported-option":
                extra_note = "（連結短オプション・省略形・非標準ホスト指定を使わず、標準オプションで `gh pr merge <番号> -R <owner/repo> --match-head-commit <SHA>` を実行してください）"
            elif raw_hint.startswith("pr-merge-v1:"):
                extra_note = "（承認レコードがないか、承認後に PR の head SHA が変化・検証失敗しています）"
            elif raw_hint == "git-force-push:explicit-ref-required":
                extra_note = "（リモートと宛先ブランチを省略せず `git push --force-with-lease origin <ブランチ>` で実行してください）"
            elif raw_hint == "git-force-push:single-ref-only":
                extra_note = "（複数 ref・タグ追従の一括 push ではなく 1 ブランチずつ実行してください）"
            elif raw_hint == "git-force-push:qualify-dst-ref":
                extra_note = "（`:` を使う refspec ではタグ誤上書き防止のため `HEAD:refs/heads/<ブランチ>` のように宛先を完全修飾してください）"
            elif raw_hint == "git-force-push:delete-not-allowed":
                extra_note = "（リモート ref の削除には force_push トークンを使用できません）"
            elif raw_hint == "git-force-push:unsupported-option":
                extra_note = "（省略形やリース対象不一致のない標準オプションで実行してください）"
            elif raw_hint == "git-force-push:unresolved-cwd":
                extra_note = "（作業リポジトリ・push 先・ローカル ref を一意に特定できません。対象リポジトリ直下で `origin` の実在ブランチ宛てに単独で実行してください）"
            else:
                extra_note = ""
            if raw_hint == "gh-graphql-merge" or raw_hint.startswith(("gh-pr-merge:", "gh-pr-merge-arg:", "gh-pr-merge-current:")) or (raw_hint.startswith("gh-pr-current:") and h["action"] == "merge"):
                must_deny = True
                unspecific = True
            blocked.append(
                f"- `{h['label']}` (`--action {h['action']} --target \"{display_hint}\"`){extra_note}: 有効な一回限り承認レコードがありません。"
            )
    except Exception:
        if reserved_token_ids:
            try:
                release_token_ids(reserved_token_ids, force_rollback=True, deadline=time.monotonic() + 2.0)
            except Exception:
                pass
        raise

    if not blocked:
        if (
            len(hits) == 1
            and len(reserved_metas) == 1
            and reserved_metas[0].get("isBoardOrigin")
            and reserved_metas[0].get("boardScoped")
        ):
            tname = str(payload.get("tool_name") or "")
            tinput = payload.get("tool_input")
            allow_ok = False
            if tname == "Bash" and isinstance(tinput, dict):
                allow_ok = _is_strict_allow_bash(str(tinput.get("command") or ""), hits[0], reserved_metas[0])
            elif tname.startswith("mcp__"):
                allow_ok = _is_strict_allow_mcp(tname, tinput, hits[0], reserved_metas[0])
            if allow_ok:
                allow_out = {
                    "hookSpecificOutput": {
                        "hookEventName": "PreToolUse",
                        "permissionDecision": "allow",
                        "permissionDecisionReason": "ボードで承認済みの操作（一回限り承認レコード確認済み）のため自動許可しました。",
                    }
                }
                print(json.dumps(allow_out, ensure_ascii=False))
        return 0

    partial_rollback = False
    recovered_n = 0
    if reserved_token_ids:
        must_deny = True
        partial_rollback = True
        rollback_deadline = max(deadline, time.monotonic() + 2.0)
        try:
            recovered_n = release_token_ids(reserved_token_ids, force_rollback=True, deadline=rollback_deadline)
        except Exception:
            recovered_n = 0

    if had_chained_grant:
        reason = (
            "停止ルールの決定的ゲート（stop-gate）が、承認レコードの発行と同じ Bash 呼び出しに含まれる操作を止めました。画面での許可にも回せません。\n"
            + "\n".join(blocked)
            + f"\nユーザーの返事を確認した手順で、`python3 -B \"{yt_entry}\" approval grant` で承認レコードを発行してから、別の呼び出しで実行してください。"
        )
    elif unspecific:
        rb_note = f"（予約 {len(reserved_token_ids)} 件中 {recovered_n} 件を回収・温存しました）" if partial_rollback else ""
        reason = (
            f"停止ルールの決定的ゲート（stop-gate）が、対象と版を特定できない操作を止めました。画面での許可にも回せません{rb_note}。\n"
            + "\n".join(blocked)
            + f"\n対象と版を指定して実行し直してください。ボードの返事で承認を得ているときは、`python3 -B \"{yt_entry}\" approval grant` で対象の一回限り承認レコードを発行してから実行してください。"
        )
    elif partial_rollback:
        reason = (
            f"停止ルールの決定的ゲート（stop-gate）が、一部の承認のみ揃った複合コマンドを止めました（予約 {len(reserved_token_ids)} 件中 {recovered_n} 件を回収・温存しました。画面での一括許可には回せません）。\n"
            + "\n".join(blocked)
            + "\n操作ごとに分割して実行するか、不足分の承認レコードを発行してから実行してください。"
        )
    else:
        reason = (
            "停止ルールの決定的ゲート（stop-gate）が、承認レコードの無い操作を止めました。\n"
            + "\n".join(blocked)
            + f"\nユーザーが画面で許可すれば実行できます。ボードの返事で承認を得ているときは、`python3 -B \"{yt_entry}\" approval grant` で対象の一回限り承認レコードを発行してから実行してください。"
        )
    out = {
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny" if must_deny else "ask",
            "permissionDecisionReason": reason,
        }
    }
    print(json.dumps(out, ensure_ascii=False))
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
        cfg_file = config_paths()[0]
        if not os.path.isfile(cfg_file):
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
        cfg_file = config_paths()[0]
        if not os.path.isfile(cfg_file):
            return 0
        payload = _read_hook_payload()
        if not payload:
            return 0
        tu = str(payload.get("tool_use_id") or "").strip()
        if tu:
            # 外部ツール開始後の PostToolUseFailure は副作用完了の否定にならないため fail-closed で消費（削除）する
            commit_reserved(invocation_id=f"tu:{tu}", deadline=time.monotonic() + 5.0)
        record_commit_from_post(payload, require_recent_ref=True)
    except Exception:
        pass
    return 0


def main(
    remote_sha_fetcher: RemoteShaFetcher = None,
    pure_base_merge_verifier: PureBaseMergeVerifier = None,
    pr_meta_fetcher: PrMetaFetcher = None,
) -> int:
    try:
        return _run(
            remote_sha_fetcher=remote_sha_fetcher,
            pure_base_merge_verifier=pure_base_merge_verifier,
            pr_meta_fetcher=pr_meta_fetcher,
        )
    except Exception as e:
        sys.stderr.write(f"stop-gate internal error: {e}\n")
        return 1
