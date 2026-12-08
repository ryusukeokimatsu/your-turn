"""Edit|Write|MultiEdit PreToolUse guard protecting your-turn state and config directories."""
import json
import os
import sys
from typing import Dict, List, Tuple

from yt.config import approval_dir, board_guard_state_dir, config_paths, state_dir


def _resolve_target(raw_path: str, cwd: str) -> str:
    p = os.path.expanduser(raw_path.strip())
    if not os.path.isabs(p):
        p = os.path.join(cwd or os.getcwd(), p)
    return os.path.realpath(p)


def _norm_cmp(p: str) -> str:
    return p.casefold() if sys.platform == "darwin" else p


def _same_or_within_existing(target: str, root: str) -> bool:
    if os.path.exists(root):
        cur = target
        while True:
            if os.path.exists(cur):
                try:
                    if os.path.samefile(cur, root):
                        return True
                except OSError:
                    pass
            parent = os.path.dirname(cur)
            if parent == cur:
                break
            cur = parent
    return False


def _is_within(target: str, root: str) -> bool:
    if not target or not root:
        return False
    if _same_or_within_existing(target, root):
        return True
    t_cmp = _norm_cmp(target)
    r_cmp = _norm_cmp(root.rstrip(os.sep) or os.sep)
    return t_cmp == r_cmp or t_cmp.startswith((os.sep if r_cmp == os.sep else r_cmp + os.sep))


def _is_exact_or_within(target: str, root_or_file: str) -> bool:
    if not target or not root_or_file:
        return False
    return _is_within(target, root_or_file)


def _extract_paths(tool_name: str, tool_input: Dict[str, object]) -> List[str]:
    paths: List[str] = []
    fp = tool_input.get("file_path")
    if isinstance(fp, str) and fp.strip():
        paths.append(fp.strip())
    if tool_name == "MultiEdit":
        edits = tool_input.get("edits")
        if isinstance(edits, list):
            for ed in edits:
                if isinstance(ed, dict):
                    ep = ed.get("file_path")
                    if isinstance(ep, str) and ep.strip():
                        paths.append(ep.strip())
    return paths


def evaluate(payload: Dict[str, object], fallback_cwd: str = "") -> Tuple[str, List[str]]:
    """Return ('deny'|'ask'|'allow', matched_descriptions) for Edit/Write/MultiEdit."""
    tool_name = str(payload.get("tool_name") or "")
    if tool_name not in ("Edit", "Write", "MultiEdit"):
        return "allow", []
    tool_input = payload.get("tool_input")
    if not isinstance(tool_input, dict):
        return "allow", []
    raw_paths = _extract_paths(tool_name, tool_input)
    if not raw_paths:
        return "allow", []

    cwd = str(payload.get("cwd") or fallback_cwd or os.getcwd())
    deny_roots = (
        ("your-turn state", os.path.realpath(os.path.expanduser(state_dir()))),
        ("your-turn approvals", os.path.realpath(os.path.expanduser(approval_dir()))),
        ("board-guard state", os.path.realpath(os.path.expanduser(board_guard_state_dir()))),
    )
    cfg_file, cfg_dir, profile_file = config_paths()
    ask_targets = (
        ("your-turn config", os.path.realpath(os.path.expanduser(cfg_dir))),
        ("your-turn config file", os.path.realpath(os.path.expanduser(cfg_file))),
        ("your-turn profile file", os.path.realpath(os.path.expanduser(profile_file))),
    )

    deny_hits: List[str] = []
    ask_hits: List[str] = []
    for rp in raw_paths:
        resolved = _resolve_target(rp, cwd)
        matched_deny = False
        for label, root in deny_roots:
            if _is_within(resolved, root):
                deny_hits.append(f"`{rp}` ({label})")
                matched_deny = True
                break
        if matched_deny:
            continue
        for label, tgt in ask_targets:
            if _is_exact_or_within(resolved, tgt):
                ask_hits.append(f"`{rp}` ({label})")
                break

    if deny_hits:
        return "deny", deny_hits
    if ask_hits:
        return "ask", ask_hits
    return "allow", []


def main() -> int:
    try:
        raw_input = sys.stdin.read()
        if not raw_input.strip():
            return 0
        payload = json.loads(raw_input)
        if not isinstance(payload, dict):
            return 0
        decision, hits = evaluate(payload, fallback_cwd=os.getcwd())
        if decision == "allow":
            return 0
        if decision == "deny":
            reason = (
                "path-guard が your-turn の承認状態・内部状態ディレクトリへの直接書き込みを禁止しました: "
                + ", ".join(hits)
                + "\n承認トークンや状態ファイルの直接編集は禁止されています。"
            )
        else:
            reason = (
                "path-guard が your-turn 設定ディレクトリへの書き込みに確認を求めています: "
                + ", ".join(hits)
                + "\nユーザーが画面で許可した場合のみ続行してください。"
            )
        out = {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": decision,
                "permissionDecisionReason": reason,
            }
        }
        print(json.dumps(out, ensure_ascii=False))
    except Exception:
        return 0
    return 0
