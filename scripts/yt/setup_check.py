"""setup の初期段階・完了時および help から呼ばれる自己点検モジュール。

前提条件の正本定義（docs/configuration.md の「前提環境」節と yt-setup-check.test.sh で双方向照合）。
"""
import argparse
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
from typing import Any, Dict, List, Optional, Tuple

from yt.config import config_paths, pack_enabled, pack_explicit, parse_profile_external_pair, plugin_root
from yt.markdown_util import iter_non_fenced_lines

PREREQ_REQUIRED_CMDS = ("python3",)
PREREQ_REQUIRED_AUTH_CMDS = ("gh",)
PREREQ_GITHUB_CMDS = ("git",)  # packs.github 有効時だけ必須
PREREQ_MCP_CONNECTORS = (
    "Linear",
    "Jira",
    "Notion",
    "Slack",
    "Chatwork",
    "Discord",
    "Teams",
    "Google Calendar",
    "Outlook",
)
PREREQ_PAIR_CLIS = ("codex", "agy")
PREREQ_LOCAL_SCOPES_JA = ("メモの置き場", "振り返りの置き場")

MCP_DEFS = [
    ("Linear", ("linear",), "Linear の担当 Issue・コメント・依存関係を取得・更新するために必要です", "Claude Code デスクトップの Connectors または /mcp から Linear を追加・接続し、ブラウザの OAuth 画面で本人がログインしてください"),
    ("Jira", ("jira", "atlassian"), "Jira の担当課題を読むために必要です", "Claude Code の Connectors または claude mcp add で Atlassian MCP を追加し、/mcp またはブラウザで本人がログインしてください"),
    ("Notion", ("notion",), "Notion の課題データベースを読むために必要です", "Claude Code の Connectors または claude mcp add で Notion MCP を追加し、/mcp またはブラウザで本人がログインしてください"),
    ("Slack", ("slack",), "Slack の自分宛てメンション・DM・関連スレッドを読むために必要です", "Claude Code デスクトップの Connectors または /mcp から Slack を接続し、ブラウザで本人が対象ワークスペースを認可してください"),
    ("Chatwork", ("chatwork",), "Chatwork の自分宛て連絡を読むために必要です", "Chatwork MCP サーバーを登録し、本人の API トークンまたは OAuth 認証を設定して /mcp で接続を確認してください"),
    ("Discord", ("discord",), "Discord の自分宛て連絡を読むために必要です", "Discord MCP サーバーを登録し、本人の認証設定を完了して /mcp で接続を確認してください"),
    ("Teams", ("teams", "microsoft teams"), "Teams の自分宛て連絡を読むために必要です", "Microsoft 365 / Teams MCP を追加し、/mcp またはブラウザで本人がサインインしてください"),
    ("Google Calendar", ("google_calendar", "google-calendar", "google calendar", "gcal"), "当日以降の予定をボード収集で読むために必要です", "Claude Code デスクトップの Connectors または /mcp から Google Calendar を接続し、ブラウザで本人が Google アカウントを認可してください"),
    ("Outlook", ("outlook", "microsoft outlook"), "Outlook の予定を読むために必要です", "Microsoft 365 / Outlook MCP を追加し、/mcp またはブラウザで本人がサインインしてください"),
]


def _find_repo_root(start_dir: str) -> str:
    d = start_dir or ""
    if not d:
        return ""
    d = os.path.abspath(d)
    while not os.path.isdir(d):
        parent = os.path.dirname(d)
        if not parent or parent == d:
            return ""
        d = parent
    d = os.path.realpath(d)
    while True:
        if os.path.exists(os.path.join(d, ".git")):
            return d
        if d == "/":
            break
        parent = os.path.dirname(d)
        if not parent or parent == d:
            break
        d = parent
    return ""


def _pkg_install_hint(cmd: str) -> str:
    brew_pkg = "python" if cmd == "python3" else cmd
    apt_pkg = cmd
    if shutil.which("brew") is not None:
        return f"brew install {brew_pkg}"
    if shutil.which("apt-get") is not None:
        return f"sudo apt-get update && sudo apt-get install -y {apt_pkg}"
    return f"OS のパッケージマネージャで {cmd} を install"


def _cmd_why(cmd: str) -> str:
    if cmd == "python3":
        return "統合 CLI（scripts/yt.py）・全 5 系統フック（session-start / stop-gate / board-guard / path-guard / stop-check）・設定移行・集計に必要です"
    return "YOUR TURN!!! の基本動作に必要です"


def _ascii_has(word: str, text: str) -> bool:
    return bool(re.search(rf"(?<![A-Za-z0-9_]){re.escape(word)}(?![A-Za-z0-9_])", text, re.I))


def _strip_parens(text: str) -> str:
    prev = None
    cur = text
    while prev != cur:
        prev = cur
        cur = re.sub(r"（[^（）]*）|\([^()]*\)", "", cur)
    return cur


def _is_none_val(val: str) -> bool:
    v = val.strip().lower()
    return (not v) or v in ("なし", "none", "未設定", "-") or v.startswith(("<", "なし（", "none ("))


_URL_RE = re.compile(r"^https?://", re.I)
_TRACKER_PHRASE_RE = re.compile(r"^(?:github(?:\s+issues?)?|issues?|linear|notion|jira|confluence)$", re.I)
_TRACKER_WORD_RE = re.compile(r"(?<![A-Za-z])(?:github|issues?|linear|notion|jira|confluence)(?![A-Za-z])", re.I)
_UNQUOTED_TRACKER_SUFFIX_RE = re.compile(
    r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:\s*の\s*(?:github(?:\s+issues?)?|issues?|linear|notion|jira|confluence)|\s+(?:github(?:\s+issues?)?|linear|notion|jira|confluence)\s*$)",
    re.I,
)
_LOCAL_PREFIX_RE = re.compile(r"^(?:~(?:/|$)|/|\.\.?/|[A-Za-z]:[\\/])")


def _split_clauses(text: str) -> List[str]:
    clauses: List[str] = []
    start = 0
    in_tick = False
    in_url = False
    paren_depth = 0
    n = len(text)
    for i, ch in enumerate(text):
        if ch == "`":
            in_tick = not in_tick
            in_url = False
            continue
        if in_tick:
            continue
        if ch in ("(", "（"):
            paren_depth += 1
            in_url = False
            continue
        if ch in (")", "）"):
            paren_depth = max(0, paren_depth - 1)
            in_url = False
            continue
        if not in_url and text[i : i + 8].lower().startswith(("http://", "https://")):
            in_url = True
        if ch.isspace():
            in_url = False
        if paren_depth == 0:
            if ch == "、":
                clauses.append(text[start:i])
                start = i + 1
                in_url = False
                continue
            if ch == "," and (not in_url or i + 1 == n or text[i + 1].isspace()):
                clauses.append(text[start:i])
                start = i + 1
                in_url = False
                continue
    clauses.append(text[start:])
    return clauses


def _extract_local_paths(val: str) -> List[str]:
    text = re.sub(r"[\t\r\n]+", " ", val).strip()
    if _is_none_val(_strip_parens(text)):
        return []
    out: List[str] = []
    for clause in _split_clauses(text):
        for sub in re.split(r"(?<=`)\s*と\s*(?=`)", clause):
            s = sub.strip()
            s_no_parens = _strip_parens(s).strip()
            if not s or _is_none_val(s_no_parens):
                continue
            ticked = [m.strip() for m in re.findall(r"`([^`]+)`", s_no_parens) if m.strip()]
            if ticked:
                outside_ticks = re.sub(r"`[^`]+`", " ", s)
                has_tracker = any(_TRACKER_PHRASE_RE.match(t) for t in ticked) or bool(_TRACKER_WORD_RE.search(outside_ticks))
                candidates = [t for t in ticked if not _TRACKER_PHRASE_RE.match(t)]
            else:
                cand = s_no_parens.strip("\"' ")
                if not cand or _is_none_val(cand) or _URL_RE.match(cand) or _TRACKER_PHRASE_RE.match(cand):
                    continue
                parens_text = re.findall(r"（[^（）]*）|\([^()]*\)", s)
                has_tracker = any(_TRACKER_WORD_RE.search(p) for p in parens_text)
                if not has_tracker and not _LOCAL_PREFIX_RE.match(cand) and _UNQUOTED_TRACKER_SUFFIX_RE.search(cand):
                    has_tracker = True
                candidates = [cand]
            for cand in candidates:
                if not cand or _is_none_val(cand) or _URL_RE.match(cand):
                    continue
                if has_tracker and not _LOCAL_PREFIX_RE.match(cand):
                    continue
                out.append(os.path.expanduser(cand))
    return out


def _project_scope_matches(proj_key: str, targets: List[str]) -> bool:
    """~/.claude.json の projects キーが現在の作業対象（project_dir / repo_root）に一致するか。"""
    if not proj_key or not targets:
        return False
    p_real = os.path.realpath(os.path.expanduser(proj_key)).rstrip(os.sep) or os.sep
    return any(t == p_real for t in targets)


def _check_connectors(
    profile_path: str,
    extra_conns: str,
    active_mcp_spec: str,
    repo_root: str,
    pair_pack: Optional[bool] = None,
    project_dir: str = "",
) -> List[Tuple[str, str]]:
    if [n for n, _, _, _ in MCP_DEFS] != list(PREREQ_MCP_CONNECTORS):
        raise RuntimeError("PREREQ_MCP_CONNECTORS and MCP_DEFS out of sync")

    selected_mcp: List[str] = []
    pair_enabled, pair_raw = parse_profile_external_pair(profile_path)
    local_dirs: List[Tuple[str, str, str]] = []

    if profile_path and os.path.isfile(profile_path):
        with open(profile_path, encoding="utf-8", errors="ignore") as f:
            for _, raw_ln in iter_non_fenced_lines(f):
                s = raw_ln.rstrip("\r\n")
                m = re.match(r"^[ \t]*-[ \t]*(?:\*\*)?([^:：*]+)(?:\*\*)?[ \t]*[:：][ \t]*(.*)$", s)
                if not m:
                    continue
                key, val = m.group(1).strip(), m.group(2).strip()
                kl = key.lower()
                val_head = _strip_parens(val)
                if key in ("課題の置き場",) or kl == "issue tracker":
                    if not _is_none_val(val_head):
                        for name in ("Linear", "Jira", "Notion"):
                            if _ascii_has(name, val_head) and name not in selected_mcp:
                                selected_mcp.append(name)
                elif key in ("連絡ツール",) or kl == "chat tool":
                    if not _is_none_val(val_head):
                        for name in ("Slack", "Chatwork", "Discord", "Teams"):
                            if _ascii_has(name, val_head) and name not in selected_mcp:
                                selected_mcp.append(name)
                elif key in ("予定ツール",) or kl == "calendar":
                    if not _is_none_val(val_head):
                        if (re.search(r"google\s*calendar", val_head, re.I) or _ascii_has("gcal", val_head)) and "Google Calendar" not in selected_mcp:
                            selected_mcp.append("Google Calendar")
                        if _ascii_has("outlook", val_head) and "Outlook" not in selected_mcp:
                            selected_mcp.append("Outlook")
                elif "外部モデル" in key or "external model" in kl or kl == "pair":
                    pass
                elif key in ("メモの置き場",) or kl == "notes folder":
                    for p in _extract_local_paths(val):
                        local_dirs.append(("メモの置き場", p, "メモの「次にすること」をボードに集めるために必要です"))
                elif key in ("振り返りの置き場",) or kl == "retrospectives folder":
                    for p in _extract_local_paths(val):
                        local_dirs.append(("振り返りの置き場", p, "retro の振り返り記録を保存するために必要です"))

    if extra_conns:
        for tok in re.split(r"[、,]", extra_conns):
            t = tok.strip()
            if not t:
                continue
            tl = t.lower()
            if tl in ("pair", "codex", "agy") or tl.startswith("pair:"):
                pair_enabled = True
                pair_raw = f"{pair_raw} {t}".strip()
            for name, _, _, _ in MCP_DEFS:
                if tl == name.lower() or tl == name.lower().replace(" ", "-"):
                    if name not in selected_mcp:
                        selected_mcp.append(name)

    if pair_pack is True:
        pair_enabled = True
    elif pair_pack is False:
        pair_enabled = False
        pair_raw = ""

    def load_local_mcp_names() -> set:
        found = set()
        mcp_override = os.environ.get("YOUR_TURN_MCP_CONFIG") or ""
        paths = (
            [mcp_override]
            if mcp_override
            else [
                os.path.expanduser("~/.claude.json"),
                os.path.join(repo_root, ".mcp.json") if repo_root else "",
            ]
        )
        for p in paths:
            if not p or not os.path.isfile(p):
                continue
            try:
                data = json.load(open(p, encoding="utf-8"))
            except Exception:
                continue
            if not isinstance(data, dict):
                continue
            srv = data.get("mcpServers")
            if isinstance(srv, dict):
                found.update(k.lower() for k in srv.keys())
            projs = data.get("projects")
            if isinstance(projs, dict):
                scope_targets = [
                    os.path.realpath(os.path.expanduser(d)).rstrip(os.sep) or os.sep
                    for d in (project_dir, repo_root)
                    if d
                ]
                for pk, pv in projs.items():
                    if not isinstance(pk, str) or not isinstance(pv, dict):
                        continue
                    if not _project_scope_matches(pk, scope_targets):
                        continue
                    if isinstance(pv.get("mcpServers"), dict):
                        found.update(k.lower() for k in pv["mcpServers"].keys())
        return found

    session_mcp_given = bool(active_mcp_spec.strip())
    if session_mcp_given:
        active_set = (
            set()
            if active_mcp_spec.strip().lower() == "none"
            else {x.strip().lower() for x in active_mcp_spec.split(",") if x.strip()}
        )
    else:
        active_set = load_local_mcp_names()

    def mcp_matches(keywords: Tuple[str, ...]) -> bool:
        for a in active_set:
            norm_a = re.sub(r"[\s.-]+", "_", a.lower())
            for kw in keywords:
                norm_kw = re.sub(r"[\s.-]+", "_", kw.lower())
                if re.search(rf"(?<![a-z0-9]){re.escape(norm_kw)}(?![a-z0-9])", norm_a):
                    return True
        return False

    def_map = {name: (kws, why, how) for name, kws, why, how in MCP_DEFS}
    out: List[Tuple[str, str]] = []

    for name in selected_mcp:
        kws, why, how = def_map[name]
        if mcp_matches(kws):
            if session_mcp_given:
                out.append(("OK", f"連携 ({name}): セッション内で MCP 接続を確認済み"))
            else:
                out.append(("OK", f"連携 ({name}): MCP 設定を確認済み（OAuth ログイン状態は Claude Code の /mcp で確認）"))
        else:
            if session_mcp_given:
                out.append(("NG", f"連携 ({name}): MCP が未接続または未ログイン — {why}。直し方: [本人操作・完了待ち] {how}"))
            else:
                out.append(("WARN", f"連携 ({name}): ローカル設定（~/.claude.json / .mcp.json）に未記載 — {why}。claude.ai コネクタ接続済みならそのまま動作します。未接続の場合は [本人操作・完了待ち] {how}"))

    if pair_enabled:
        only_codex = _ascii_has("codex", pair_raw) and not (_ascii_has("agy", pair_raw) or _ascii_has("gemini", pair_raw))
        only_agy = (_ascii_has("agy", pair_raw) or _ascii_has("gemini", pair_raw)) and not _ascii_has("codex", pair_raw)
        found_clis = [c for c in PREREQ_PAIR_CLIS if shutil.which(c) is not None]
        missing_req: List[str] = []
        if only_codex and "codex" not in found_clis:
            missing_req.append("codex")
        elif only_agy and "agy" not in found_clis:
            missing_req.append("agy")
        elif not only_codex and not only_agy and not found_clis:
            missing_req.append(" / ".join(PREREQ_PAIR_CLIS))
        if missing_req:
            disable_hint = (
                "使わない場合は config.json の packs.pair を false に変更"
                if pair_pack is True
                else "使わない場合は profile.md の「外部モデル（pair）: 使わない」に変更"
            )
            out.append(
                (
                    "NG",
                    f"連携 (pair): 外部モデル（pair）が有効ですが CLI（{', '.join(missing_req)}）が未導入 — "
                    "pair スキルで外部モデルに設計・実装・レビューを依頼するために必要です。直し方: "
                    "[承認後実行可] Codex CLI（npm install -g @openai/codex）または Antigravity CLI（agy）を導入したあと、"
                    f"[本人操作・完了待ち] 各 CLI で本人がログインしてください（{disable_hint}）",
                )
            )
        else:
            out.append(("OK", f"連携 (pair): 外部モデル CLI（{', '.join(found_clis)}）を確認済み（認証状態は各 CLI の本人ログインに従う）"))
            sp = os.environ.get("YOUR_TURN_CLAUDE_SETTINGS") or os.path.expanduser("~/.claude/settings.json")
            if os.path.isfile(sp):
                try:
                    st = json.load(open(sp, encoding="utf-8"))
                    denies = ((st.get("permissions") or {}).get("deny") or []) if isinstance(st, dict) else []
                    if any(isinstance(d, str) and any(_ascii_has(c, d) for c in PREREQ_PAIR_CLIS) for d in denies):
                        deny_disable = "config.json の packs.pair を false に" if pair_pack is True else "profile.md を「使わない」に"
                        out.append(("WARN", f"連携 (pair): ~/.claude/settings.json の permissions.deny に外部モデル CLI の遮断設定があります — pair で呼ぶ場合は本人判断で設定を見直すか、{deny_disable}してください"))
                except Exception:
                    pass

    for scope_label, dpath, why in local_dirs:
        if os.path.isdir(dpath):
            out.append(("OK", f"連携 ({scope_label}): フォルダ確認済み（{dpath}）"))
        else:
            out.append(("WARN", f"連携 ({scope_label}): 指定フォルダが未作成です（{dpath}） — {why}。直し方: [承認後実行可] mkdir -p {shlex.quote(dpath)} で作成できます"))

    if not out:
        out.append(("OK", "使う連携の前提: 追加の外部連携指定なし（使う連携のみ確認）"))
    return out


def _valid_hook_tokens(cmd: str, subcmd: str) -> Optional[List[str]]:
    try:
        toks = shlex.split(cmd)
    except ValueError:
        return None
    for i in range(len(toks) - 2):
        norm = toks[i].replace("\\", "/")
        if (norm == "scripts/yt.py" or norm.endswith("/scripts/yt.py")) and toks[i + 1] == "hook" and toks[i + 2] == subcmd:
            if i == 0:
                return toks
            if os.path.basename(toks[0]) in ("python", "python3") and all(
                t in ("-B", "-u", "-E", "-s", "-S", "-I") for t in toks[1:i]
            ):
                return toks
    return None


def _check_hooks_json(hooks_data: Any) -> Optional[str]:
    if not isinstance(hooks_data, dict):
        return None
    hooks = hooks_data.get("hooks")
    if not isinstance(hooks, dict):
        return None

    def find_cmd(
        event: str,
        matcher: Optional[str],
        subcmd: str,
        *,
        require_on_failure: Optional[str] = None,
    ) -> Optional[str]:
        entries = hooks.get(event)
        if not isinstance(entries, list):
            return None
        for ent in entries:
            if not isinstance(ent, dict):
                continue
            ent_m = ent.get("matcher")
            if matcher is None:
                if ent_m not in (None, ""):
                    continue
            elif ent_m != matcher:
                continue
            hook_list = ent.get("hooks")
            if not isinstance(hook_list, list):
                continue
            for h in hook_list:
                if not isinstance(h, dict) or h.get("type") != "command":
                    continue
                if require_on_failure is not None and h.get("onFailure") != require_on_failure:
                    continue
                cmd = h.get("command")
                if isinstance(cmd, str) and _valid_hook_tokens(cmd, subcmd) is not None:
                    return cmd
        return None

    ss = hooks.get("SessionStart")
    if not (isinstance(ss, list) and ss and isinstance(ss[0], dict) and ss[0].get("matcher") == "startup|resume|clear|compact"):
        return None

    ss_cmd = find_cmd("SessionStart", "startup|resume|clear|compact", "session-start")
    if (
        ss_cmd
        and find_cmd("PreToolUse", "^Artifact$", "board-guard", require_on_failure="block")
        and find_cmd("PreToolUse", "Bash", "stop-gate", require_on_failure="block")
        and find_cmd("PreToolUse", "^mcp__.*", "stop-gate", require_on_failure="block")
        and find_cmd("PreToolUse", "^(Edit|Write|MultiEdit)$", "path-guard", require_on_failure="block")
        and find_cmd("PostToolUse", "Bash", "stop-gate-post")
        and find_cmd("PostToolUse", "^mcp__.*", "stop-gate-post")
        and find_cmd("PostToolUseFailure", "Bash", "stop-gate-failure")
        and find_cmd("PostToolUseFailure", "^mcp__.*", "stop-gate-failure")
        and find_cmd("Stop", None, "stop-check")
    ):
        return ss_cmd
    return None


def _extract_plugin_rel_paths(hooks_data: Dict[str, Any]) -> List[str]:
    rels: List[str] = []
    pat = re.compile(r"\$\{CLAUDE_PLUGIN_ROOT\}/([^\"\s]+)")

    def walk(obj: Any) -> None:
        if isinstance(obj, dict):
            if "command" in obj and isinstance(obj["command"], str):
                for m in pat.finditer(obj["command"]):
                    rels.append(m.group(1))
            for v in obj.values():
                walk(v)
        elif isinstance(obj, list):
            for x in obj:
                walk(x)

    walk(hooks_data)
    return rels


def _non_empty_arg(val: str) -> str:
    if not val.strip():
        raise argparse.ArgumentTypeError("空でない値を指定してください")
    return val


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt setup check")
    p.add_argument("--project", default=None, type=_non_empty_arg, help="対象リポジトリのディレクトリ")
    p.add_argument("--prereq-only", action="store_true")
    p.add_argument("--active-mcp", default=None, type=_non_empty_arg)
    p.add_argument("--connectors", default=None, type=_non_empty_arg)
    args = p.parse_args(argv)

    active_mcp_arg = args.active_mcp or ""
    connectors_arg = args.connectors or ""

    p_root = plugin_root()
    cfg_file, cfg_dir, profile_file = config_paths()
    project_dir = args.project or os.environ.get("YOUR_TURN_PROJECT_DIR") or os.getcwd()
    repo_root = _find_repo_root(project_dir)

    ng_count = 0

    def ok(msg: str) -> None:
        print(f"[OK]   {msg}")

    def warn(msg: str) -> None:
        print(f"[WARN] {msg}")

    def ng(msg: str) -> None:
        nonlocal ng_count
        print(f"[NG]   {msg}")
        ng_count += 1

    # 1A. 必須コマンド（python3）
    missing_core = 0
    for cmd in PREREQ_REQUIRED_CMDS:
        if shutil.which(cmd) is None:
            missing_core = 1
            ng(f"必須コマンド ({cmd}): 未導入 — {_cmd_why(cmd)}。直し方: [承認後実行可] {_pkg_install_hint(cmd)}")
    if missing_core == 0:
        ok(f"必須コマンド: {', '.join(PREREQ_REQUIRED_CMDS)} が利用可能")

    # 1B. gh とログイン状態
    gh_strict = 1
    gh_pack_on = pack_enabled("github", default=True, config_file=cfg_file)
    pair_pack = pack_explicit("pair", config_file=cfg_file)
    if not gh_pack_on:
        ok("必須ツール (gh): packs.github=false のため検査を省略")
    else:
        if (os.path.isfile(profile_file) and os.path.getsize(profile_file) > 0) or connectors_arg:
            has_gh_issue = False
            if os.path.isfile(profile_file) and os.path.getsize(profile_file) > 0:
                with open(profile_file, encoding="utf-8", errors="ignore") as f:
                    for _, raw_ln in iter_non_fenced_lines(f):
                        if re.match(r"^[ \t]*-[ \t]*(\*\*)?(課題の置き場|issue tracker)(\*\*)?[ \t]*[:：].*github", raw_ln, re.I):
                            has_gh_issue = True
                            break
            has_gh_extra = bool(re.search(r"gh|github", connectors_arg, re.I))
            has_gh_remote = False
            if repo_root and shutil.which("git") is not None:
                try:
                    r = subprocess.run(["git", "-C", repo_root, "config", "--get", "remote.origin.url"], capture_output=True, text=True, timeout=5)
                    if "github.com" in (r.stdout or ""):
                        has_gh_remote = True
                except Exception:
                    pass
            if not has_gh_issue and not has_gh_extra and not has_gh_remote:
                gh_strict = 0

        for gcmd in PREREQ_GITHUB_CMDS:
            if shutil.which(gcmd) is not None:
                ok(f"必須コマンド ({gcmd}): 利用可能（packs.github 有効時の停止ゲートが使う）")
                continue
            ng(
                f"必須コマンド ({gcmd}): 未導入 — packs.github が有効なとき、停止ゲートが force push の宛先（origin の GitHub リポジトリ）を git remote で確かめるのに必要です。"
                f"直し方: [承認後実行可] {_pkg_install_hint(gcmd)}"
            )
        for auth_cmd in PREREQ_REQUIRED_AUTH_CMDS:
            emit = ng if gh_strict == 1 else warn
            if shutil.which(auth_cmd) is None:
                emit(
                    f"必須ツール ({auth_cmd}): GitHub CLI が未導入 — PR・レビュー依頼・GitHub Issues の取得と PR マージ時の head SHA 検証に必要です。直し方: "
                    f"[承認後実行可] {_pkg_install_hint(auth_cmd)} で導入したあと、[本人操作・完了待ち] ターミナルで gh auth login を実行して本人がログインしてください"
                )
            else:
                try:
                    auth_r = subprocess.run([auth_cmd, "auth", "status"], capture_output=True, text=True, timeout=10)
                    auth_ok = auth_r.returncode == 0
                except Exception:
                    auth_ok = False
                if not auth_ok:
                    emit(
                        f"必須ツール ({auth_cmd}): GitHub CLI が未ログイン — PR・レビュー依頼・GitHub Issues の取得と PR マージ時の head SHA 検証に本人の認証が必要です。直し方: "
                        "[本人操作・完了待ち] ターミナルで gh auth login を実行し、ブラウザまたはトークンで本人がログインを完了してください"
                    )
                else:
                    ok(f"必須ツール ({auth_cmd}): 導入・ログイン済み（gh auth status 確認済み）")

    # 1C. 使う連携ごとの前提
    if (os.path.isfile(profile_file) and os.path.getsize(profile_file) > 0) or connectors_arg or args.prereq_only or pair_pack is True:
        for sev, msg in _check_connectors(profile_file, connectors_arg, active_mcp_arg, repo_root, pair_pack=pair_pack, project_dir=project_dir):
            {"OK": ok, "WARN": warn, "NG": ng}[sev](msg)

    if args.prereq_only:
        return 1 if ng_count > 0 else 0

    # 2. 設定ファイル（config.json / profile.md）
    cfg_valid = False
    board_url = ""
    if not os.path.isfile(cfg_file):
        ng(f"設定ファイルがありません: {cfg_file}（/your-turn:setup を実行してください）")
    else:
        cfg_data: Any = None
        try:
            with open(cfg_file, encoding="utf-8") as f:
                cfg_data = json.load(f)
        except Exception:
            cfg_data = None
        if not isinstance(cfg_data, dict):
            ng(f"config.json の JSON 構文が不正です: {cfg_file}")
        else:
            bad_url_type = ""
            if "boardUrl" in cfg_data and not isinstance(cfg_data["boardUrl"], str):
                bad_url_type = type(cfg_data["boardUrl"]).__name__
            bad_req_parts: List[str] = []
            if "requiredSkills" in cfg_data:
                rs = cfg_data["requiredSkills"]
                if not isinstance(rs, dict):
                    bad_req_parts.append("requiredSkills(object以外)")
                else:
                    for k, v in rs.items():
                        if k not in ("principles", "pair"):
                            bad_req_parts.append(json.dumps(k, ensure_ascii=False))
                        elif not isinstance(v, list) or any(not isinstance(el, str) or len(el) == 0 for el in v):
                            bad_req_parts.append(f"{k}(空でない文字列配列以外)")
            bad_packs_parts: List[str] = []
            if "packs" in cfg_data:
                pk = cfg_data["packs"]
                if not isinstance(pk, dict):
                    bad_packs_parts.append("packs(object以外)")
                else:
                    for k, v in pk.items():
                        if not isinstance(v, bool):
                            bad_packs_parts.append(f"{k}(boolean以外)")
            bad_personal_repos = False
            if "personalRepos" in cfg_data:
                pr_cfg = cfg_data["personalRepos"]
                if not isinstance(pr_cfg, list) or any(
                    not isinstance(el, str) or not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", el.strip())
                    for el in pr_cfg
                ):
                    bad_personal_repos = True
            bad_evidence_prefixes = False
            if "approvalEvidenceUrlPrefixes" in cfg_data:
                from yt.config import is_valid_evidence_url_prefix

                ev_cfg = cfg_data["approvalEvidenceUrlPrefixes"]
                if not isinstance(ev_cfg, list) or any(not is_valid_evidence_url_prefix(el) for el in ev_cfg):
                    bad_evidence_prefixes = True
            bad_decide_pair = False
            if "decidePairReview" in cfg_data:
                dpr = cfg_data["decidePairReview"]
                if not isinstance(dpr, bool) and not (isinstance(dpr, str) and dpr.strip().lower() in ("auto", "all", "off")):
                    bad_decide_pair = True
            bad_exec_preflight = False
            if "execPreflight" in cfg_data:
                epf = cfg_data["execPreflight"]
                if not isinstance(epf, str) or not epf.strip():
                    bad_exec_preflight = True
            cfg_has_err = False
            if bad_url_type:
                ng(f"config.json の boardUrl は文字列で指定してください（現在: {bad_url_type}）")
                cfg_has_err = True
            if bad_req_parts:
                ng(f"config.json の requiredSkills が不正です: {' '.join(bad_req_parts)}（指定できるカテゴリは principles・pair の文字列配列のみ）")
                cfg_has_err = True
            if bad_packs_parts:
                ng(f"config.json の packs が不正です: {' '.join(bad_packs_parts)}（各パックの値は true/false のみ）")
                cfg_has_err = True
            if bad_personal_repos:
                ng("config.json の personalRepos は 'owner/repo' 形式の文字列配列で指定してください")
                cfg_has_err = True
            if bad_evidence_prefixes:
                ng("config.json の approvalEvidenceUrlPrefixes は 'https://' で始まる URL 接頭辞の文字列配列で指定してください")
                cfg_has_err = True
            if bad_decide_pair:
                ng("config.json の decidePairReview は \"off\"・\"all\"・\"auto\" または true/false で指定してください")
                cfg_has_err = True
            if bad_exec_preflight:
                ng("config.json の execPreflight は非空のコマンド文字列で指定してください")
                cfg_has_err = True
            if not cfg_has_err:
                cfg_valid = True
                board_url = cfg_data.get("boardUrl") or ""
                ok(f"設定ファイル（フック用）: {cfg_file}")

    profile_valid = False
    if not os.path.isfile(profile_file):
        ng(f"プロフィールがありません: {profile_file}（/your-turn:setup を実行してください）")
    elif os.path.getsize(profile_file) == 0:
        ng(f"プロフィールが空です: {profile_file}")
    else:
        profile_valid = True
        ok(f"プロフィール（AI・人間用）: {profile_file}")

    # 3. フック登録と SessionStart 単体実行
    hooks_json = os.path.join(p_root, "hooks", "hooks.json")
    yt_entry = os.path.join(p_root, "scripts", "yt.py")
    plugin_manifest = os.path.join(p_root, ".claude-plugin", "plugin.json")
    if not os.path.isfile(hooks_json) or not os.path.isfile(yt_entry):
        if os.path.isfile(plugin_manifest):
            ng(f"Plugin フックが見つかりません: {hooks_json}（Plugin を再インストールしてください）")
        else:
            warn("Plugin フックなし（Agent Skills 単体導入モード。停止ゲート等は未動作であり、Codex・Antigravity 単体でもフック不在／実行時 fail-open の検知は self-check の範囲外です。フックを使う場合は Claude Code Plugin として導入してください）")
    else:
        try:
            hooks_data = json.load(open(hooks_json, encoding="utf-8"))
        except Exception:
            hooks_data = None
        ss_cmd = _check_hooks_json(hooks_data)
        if not ss_cmd:
            ng(f"hooks.json の登録内容が不正または不足しています: {hooks_json}")
        else:
            missing = [rel for rel in _extract_plugin_rel_paths(hooks_data) if not os.path.isfile(os.path.join(p_root, rel))]
            if missing:
                ng(f"hooks.json が参照するスクリプトが不足しています: {' '.join(missing)}")
            elif cfg_valid and profile_valid:
                env = dict(os.environ)
                env["YOUR_TURN_CONFIG"] = cfg_file
                env["YOUR_TURN_CONFIG_DIR"] = cfg_dir
                env["CLAUDE_PLUGIN_ROOT"] = p_root
                hook_ok = False
                try:
                    cmd_argv = shlex.split(ss_cmd.replace("${CLAUDE_PLUGIN_ROOT}", p_root))
                    if cmd_argv and cmd_argv[0] in ("python", "python3"):
                        cmd_argv[0] = sys.executable
                    hr = subprocess.run(
                        cmd_argv,
                        input='{"session_id":"selfcheck"}',
                        capture_output=True,
                        text=True,
                        env=env,
                        timeout=10,
                    )
                    if hr.returncode == 0 and hr.stdout.strip():
                        hd = json.loads(hr.stdout)
                        hook_ok = ((hd.get("hookSpecificOutput") or {}).get("hookEventName") == "SessionStart")
                except Exception:
                    hook_ok = False
                if hook_ok:
                    ok("フック登録と単体実行: hooks.json の全イベント配線（停止ゲートを含む）と session-start 単体出力を確認（実効は Claude Code Plugin 有効時のみ。Codex・Antigravity 単体ではフック不在／実行時 fail-open の検知は self-check の範囲外）")
                else:
                    ng("フック動作: session-start が期待された JSON を返しませんでした")
            else:
                warn("フック単体実行: hooks.json の配線は確認済みですが設定ファイルの不備・未作成があるため session-start 単体出力を省略しました（path-guard は常時動作し、stop-gate は config.json 存在時に動作します。全フックの正常動作には設定解消が必要です。実効は Claude Code Plugin 有効時のみ／Codex・Antigravity 単体ではフック不在／フック未起動等による実行時 fail-open の検知は self-check の範囲外）")

    # 4. ボード設定
    if cfg_valid:
        if not board_url:
            legacy_url = ""
            if profile_valid:
                try:
                    with open(profile_file, encoding="utf-8", errors="ignore") as f:
                        for ln in f:
                            m = re.search(r"ボード[ \t]*[:：].*(https://[^ \t\r\n)>`]+)", ln)
                            if m:
                                legacy_url = m.group(1)
                                break
                except OSError:
                    pass
            if legacy_url:
                warn(f"config.json の boardUrl が空ですが profile.md に旧形式の URL があります: {legacy_url}（/your-turn:setup で config.json へ集約できます）")
            else:
                warn("ボード URL が未設定（空文字）です: 会話出力モードで動作します（ボード画面を使う場合は Artifact を公開して config.json の boardUrl に保存してください）")
        elif re.match(r"^https://[^/\s]+/[^\s]+$", board_url):
            ok(f"ボード URL: {board_url}（Claude Code セッション内では read_db で到達も確認してください）")
        else:
            ng(f"ボード URL の形式が不正です（空白を含まない https://<host>/<path> で指定してください）: {board_url}")

    return 1 if ng_count > 0 else 0
