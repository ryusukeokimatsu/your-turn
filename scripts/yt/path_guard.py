"""Edit|Write|MultiEdit PreToolUse guard protecting your-turn state and config directories."""
import json
import os
import sys
from typing import Dict, List, Tuple

from yt.approval import has_valid_config_edit_lease, is_subsession_transcript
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


def _is_same_dir(dir_a: str, dir_b: str) -> bool:
    if os.path.exists(dir_a) and os.path.exists(dir_b):
        try:
            return os.path.samefile(dir_a, dir_b)
        except OSError:
            pass
    a_cmp = _norm_cmp(dir_a.rstrip(os.sep) or os.sep)
    b_cmp = _norm_cmp(dir_b.rstrip(os.sep) or os.sep)
    return a_cmp == b_cmp


def _is_internal_state_file(resolved: str, sdir_real: str) -> bool:
    """Protect internal state files directly in state_dir() while allowing user subdirs like retro/."""
    if not sdir_real:
        return False
    if _is_same_dir(resolved, sdir_real):
        return True
    parent = os.path.dirname(resolved)
    if not _is_same_dir(parent, sdir_real):
        return False
    bn = _norm_cmp(os.path.basename(resolved))
    return (
        bn in ("retro-state.json", ".decisions.lock", "item-snapshots.json")
        or bn.startswith(".retro-state.")
        or bn.startswith(".item-snapshots.")
        or (bn.startswith("decisions-") and bn.endswith(".jsonl"))
    )


def evaluate(payload: Dict[str, object], fallback_cwd: str = "") -> Tuple[str, List[str], str]:
    """Return ('deny'|'allow'|'passthrough', matched_descriptions, kind) for Edit/Write/MultiEdit."""
    tool_name = str(payload.get("tool_name") or "")
    if tool_name not in ("Edit", "Write", "MultiEdit"):
        return "passthrough", [], ""
    tool_input = payload.get("tool_input")
    if not isinstance(tool_input, dict):
        return "passthrough", [], ""
    raw_paths = _extract_paths(tool_name, tool_input)
    if not raw_paths:
        return "passthrough", [], ""

    cwd = str(payload.get("cwd") or fallback_cwd or os.getcwd())
    sdir_real = os.path.realpath(os.path.expanduser(state_dir()))
    deny_roots = (
        ("your-turn approvals", os.path.realpath(os.path.expanduser(approval_dir()))),
        ("your-turn stop-check", os.path.realpath(os.path.join(sdir_real, "stop-check"))),
        ("your-turn board-snapshots", os.path.realpath(os.path.join(sdir_real, "board-snapshots"))),
        ("board-guard state", os.path.realpath(os.path.expanduser(board_guard_state_dir()))),
    )
    cfg_file, cfg_dir, profile_file = config_paths()
    config_targets = (
        ("your-turn config", os.path.realpath(os.path.expanduser(cfg_dir))),
        ("your-turn config file", os.path.realpath(os.path.expanduser(cfg_file))),
        ("your-turn profile file", os.path.realpath(os.path.expanduser(profile_file))),
    )

    deny_hits: List[str] = []
    config_hits: List[str] = []
    config_resolved: List[str] = []
    for rp in raw_paths:
        resolved = _resolve_target(rp, cwd)
        matched_deny = False
        if _is_internal_state_file(resolved, sdir_real):
            deny_hits.append(f"`{rp}` (your-turn state)")
            matched_deny = True
        if not matched_deny:
            for label, root in deny_roots:
                if _is_within(resolved, root):
                    deny_hits.append(f"`{rp}` ({label})")
                    matched_deny = True
                    break
        if matched_deny:
            continue
        for label, tgt in config_targets:
            if _is_exact_or_within(resolved, tgt):
                config_hits.append(f"`{rp}` ({label})")
                config_resolved.append(resolved)
                break

    if deny_hits:
        return "deny", deny_hits, "state"
    if config_hits:
        if len(config_resolved) == len(raw_paths) and has_valid_config_edit_lease(config_resolved):
            return "allow", config_hits, "config"
        return "deny", config_hits, "config"
    return "passthrough", [], ""


def main() -> int:
    try:
        raw_input = sys.stdin.read()
        if not raw_input.strip():
            sys.stderr.write("path-guard internal error: empty hook payload\n")
            return 1
        payload = json.loads(raw_input)
        if not isinstance(payload, dict):
            sys.stderr.write("path-guard internal error: hook payload must be a JSON object\n")
            return 1
        decision, hits, kind = evaluate(payload, fallback_cwd=os.getcwd())
        if decision == "passthrough":
            return 0
        if decision == "allow":
            reason = "承認済みの設定ファイル編集（有効な config_edit 承認リース確認済み）のため自動許可しました。"
        elif kind == "state":
            reason = (
                "path-guard が your-turn の承認状態・内部状態ディレクトリへの直接書き込みを禁止しました: "
                + ", ".join(hits)
                + "\n承認トークンや状態ファイルの直接編集は禁止されています。"
            )
        else:
            tp = str(payload.get("transcript_path") or "").strip()
            yt_entry = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "yt.py")
            if is_subsession_transcript(tp):
                reason = (
                    "path-guard が未承認の your-turn 設定ファイル編集を差し止めました（システム確認ダイアログは出しません）: "
                    + ", ".join(hits)
                    + f"\n回避・再試行はせず、窓口セッションへ `send_message` で差し止め内容と判断材料・選択肢を返してボードの TODO（`action: \"config_edit\"`）で承認を待ってください。すでにボード返事で承認済みの場合は `python3 -B \"{yt_entry}\" approval grant --action config_edit --target <パス> --from-board <項目>` を先に実行してください。"
                )
            else:
                reason = (
                    "path-guard が未承認の your-turn 設定ファイル編集を差し止めました（システム確認ダイアログは出しません）: "
                    + ", ".join(hits)
                    + f"\nボードの TODO（`choiceBindings` の `action: \"config_edit\"`）または会話でユーザーの明示承認を得てから、`python3 -B \"{yt_entry}\" approval grant --action config_edit --target <パス> (--from-board <項目> | --chat-approved --source \"...\")` を発行して実行してください。"
                )
        out = {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": decision,
                "permissionDecisionReason": reason,
            }
        }
        print(json.dumps(out, ensure_ascii=False))
    except Exception as e:
        sys.stderr.write(f"path-guard internal error: {e}\n")
        return 1
    return 0
