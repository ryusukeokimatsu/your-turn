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

SHELL_BINS = {"sh", "bash", "zsh", "dash", "ksh"}
HEREDOC_RE = re.compile(
    r"([^\n]*?)<<-?[ \t]*(['\"]?)(\w+)\2([^\n]*)\n(.*?)\n[ \t]*\3[ \t]*(?=\n|$)",
    re.S,
)


def origin_slug(repo_dir: str) -> str:
    try:
        r = subprocess.run(
            ["git", "-C", repo_dir, "config", "--get", "remote.origin.url"],
            capture_output=True,
            text=True,
            timeout=2,
        )
        url = (r.stdout or "").strip()
    except Exception:
        return ""
    m = re.search(r"github\.com[:/]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$", url)
    return f"{m.group(1)}/{m.group(2)}" if m else ""


def extract_substitutions(cmd: str):
    subs = []
    n = len(cmd)
    i = 0
    in_sq = False
    while i < n:
        ch = cmd[i]
        if ch == "\\" and not in_sq and i + 1 < n:
            i += 2
            continue
        if ch == "'":
            in_sq = not in_sq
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
        prefix, _q, _tag, rest_line, body = m.groups()
        head = f"{prefix} {rest_line}"
        if re.search(r"(?:^|[|;&\s])(?:ba|z|da|k)?sh\b|\beval\b", head):
            extra_scripts.append(body)
        return f"{prefix} {rest_line}\n"

    cleaned = HEREDOC_RE.sub(repl, cmd)
    return cleaned, extra_scripts


def split_shell_segments(cleaned: str):
    segs, buf, q = [], [], None
    esc = False
    for ch in cleaned:
        if esc:
            buf.append(ch)
            esc = False
            continue
        if ch == "\\" and q != "'":
            buf.append(ch)
            esc = True
            continue
        if q:
            buf.append(ch)
            if ch == q:
                q = None
            continue
        if ch in ("'", '"'):
            q = ch
            buf.append(ch)
            continue
        if ch in (";", "&", "|", "\n", "(", ")"):
            s = "".join(buf).strip()
            if s:
                segs.append(s)
            buf = []
            continue
        buf.append(ch)
    tail = "".join(buf).strip()
    if tail:
        segs.append(tail)
    return segs


def unwrap_tokens(seg: str):
    try:
        toks = shlex.split(seg, posix=True)
    except ValueError:
        toks = seg.split()
    nested = []
    while toks:
        t0 = toks[0]
        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", t0):
            toks.pop(0)
            continue
        b0 = os.path.basename(t0)
        if b0 == "env":
            toks.pop(0)
            while toks and (toks[0].startswith("-") or re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", toks[0])):
                opt = toks.pop(0)
                if opt in ("-u", "--unset", "-C", "--chdir") and toks:
                    toks.pop(0)
            continue
        if b0 in ("command", "exec", "nohup", "time"):
            toks.pop(0)
            while toks and toks[0].startswith("-"):
                opt = toks.pop(0)
                if opt in ("-v", "-V"):
                    return [], nested
            continue
        if b0 == "sudo":
            toks.pop(0)
            while toks and toks[0].startswith("-"):
                opt = toks.pop(0)
                if opt in ("-u", "-g", "-C", "-D", "-R", "-T", "-p") and toks:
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
            return [], nested
        if b0 in SHELL_BINS:
            idx = 1
            while idx < len(toks):
                arg = toks[idx]
                if arg == "-c" or (arg.startswith("-") and not arg.startswith("--") and arg.endswith("c")):
                    if idx + 1 < len(toks):
                        nested.append(toks[idx + 1])
                    return [], nested
                if not arg.startswith("-"):
                    break
                idx += 1
        break
    return toks, nested


def collect_all_token_lists(root_cmd: str):
    queue = [(root_cmd, 0)]
    all_toks = []
    while queue:
        script, depth = queue.pop(0)
        if depth > 5 or not script.strip():
            continue
        for sub in extract_substitutions(script):
            queue.append((sub, depth + 1))
        cleaned, heredoc_scripts = process_heredocs(script)
        for hs in heredoc_scripts:
            queue.append((hs, depth + 1))
        for seg in split_shell_segments(cleaned):
            toks, nested = unwrap_tokens(seg)
            if toks:
                all_toks.append(toks)
            for ns in nested:
                queue.append((ns, depth + 1))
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


def git_subcommand(toks, real_cwd: str):
    i = 1
    repo_dir = real_cwd
    aliases = {}
    opts_with_arg = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env"}
    while i < len(toks):
        t = toks[i]
        if t in opts_with_arg and i + 1 < len(toks):
            val = toks[i + 1]
            if t == "-C":
                repo_dir = os.path.realpath(val if os.path.isabs(val) else os.path.join(real_cwd, val))
            elif t == "-c" and "=" in val:
                k, v = val.split("=", 1)
                if k.lower().startswith("alias."):
                    aliases[k[6:]] = v
            i += 2
            continue
        if any(t.startswith(o + "=") for o in opts_with_arg):
            if t.startswith("-C="):
                cand = t.split("=", 1)[1]
                repo_dir = os.path.realpath(cand if os.path.isabs(cand) else os.path.join(real_cwd, cand))
            elif t.startswith("-c="):
                kv = t.split("=", 1)[1]
                if "=" in kv:
                    k, v = kv.split("=", 1)
                    if k.lower().startswith("alias."):
                        aliases[k[6:]] = v
            i += 1
            continue
        if t.startswith("-"):
            i += 1
            continue
        sub = t
        rest = toks[i + 1 :]
        if sub in aliases:
            alias_val = aliases[sub].strip()
            if not alias_val.startswith("!"):
                try:
                    atoks = shlex.split(alias_val)
                except ValueError:
                    atoks = alias_val.split()
                if atoks:
                    sub = atoks[0]
                    rest = atoks[1:] + rest
        return repo_dir, sub, rest
    return repo_dir, "", []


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
        token_lists = collect_all_token_lists(command_str)
        real_appr_dir = os.path.realpath(os.path.expanduser(approval_dir))
        has_grant = False
        for tl in token_lists:
            joined = " ".join(tl)
            if (
                any(os.path.basename(x) == "approval.py" for x in tl)
                or "minted-replies.log" in joined
                or real_appr_dir in joined
                or approval_dir in joined
            ):
                has_grant = True
                break

        for toks in token_lists:
            prog = os.path.basename(toks[0])
            if any(t in ("--help", "-h") for t in toks[1:]):
                continue

            if prog == "git":
                gdir, sub, rest = git_subcommand(toks, real_cwd)
                if sub == "merge":
                    if any(t in ("--abort", "--quit", "--continue") for t in rest):
                        continue
                    targets = [gdir] + [t for t in rest if not t.startswith("-")]
                    hits.append(
                        {"action": "merge", "label": f"git merge ({' '.join(rest) or gdir})", "targets": targets, "chainedGrant": has_grant}
                    )
                elif sub == "push":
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
                        targets = [gdir] + [t.lstrip("+") for t in rest if not t.startswith("-")]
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
                        m_tgts = targets if pos else [f"gh-pr-merge-current:{eff_slug or real_cwd}"]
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
            hint_tgt = tgts[-1] if (len(tgts) >= 2 and str(tgts[0]).startswith("mcp__")) else (tgts[0] if tgts else "<対象>")
            extra_note = (
                "（番号を省略せず `gh pr ... <番号>` で実行してください）"
                if str(hint_tgt).startswith(("gh-pr-merge-current:", "gh-pr-current:"))
                else ("（GraphQL ではなく `gh pr merge <番号>` で実行してください）" if str(hint_tgt) == "gh-graphql-merge" else "")
            )
            blocked.append(
                f"- `{h['label']}` (`--action {h['action']} --target \"{hint_tgt}\"`){extra_note}: 有効な一回限り承認レコードがありません。"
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
