#!/usr/bin/env python3
"""ワークスペース内のセッション履歴（2 スライス以上の反復 tool_use パターン）から setup 初期設定の推定案を出す。

出典: pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は skills/principles/references/pstack-LICENSE.txt）の skills/automate-me/SKILL.md の読み取り範囲境界と反復スライス条件を参考にした。

使い方:
    python3 skills/setup/scripts/estimate-profile.py --project <workspace-dir> [--projects-root ~/.claude/projects] [--json]

規律:
- 読み取り範囲は指定されたワークスペースに対応する Claude Code プロジェクト記録フォルダのみに限定し、
  レコード内の cwd が別パスを指す場合も除外する（エンコード名衝突による混入を防ぐ）。
- 会話本文のテキスト言及は数えず、実際の tool_use 呼び出しのみを対象にする。
- 2 つ以上の独立セッション（スライス）に現れたツール連携パターンだけを高信頼推定として提案する。
"""

import argparse
import collections
import glob
import json
import os
import re
import sys
from typing import Dict, List, Set

MCP_PATTERNS = {
    "issue_linear": re.compile(r"^mcp__.*linear", re.I),
    "chat_slack": re.compile(r"^mcp__.*slack", re.I),
    "chat_chatwork": re.compile(r"^mcp__.*chatwork", re.I),
    "cal_gcal": re.compile(r"^mcp__.*(?:gcal|google[_-]?calendar|calendar)", re.I),
}

BASH_PATTERNS = {
    "issue_gh": re.compile(r"\bgh\s+(?:issue|pr|search)\b"),
    "pair_codex": re.compile(r"\bcodex\s+exec\b"),
    "pair_gemini": re.compile(r"\bagy\s+(?:-p|--print|--prompt)\b"),
}


def encode_workspace_dir(workspace_path: str) -> str:
    real = os.path.realpath(os.path.expanduser(workspace_path))
    return re.sub(r"[^A-Za-z0-9]", "-", real)


def candidate_project_dirs(projects_root: str, workspace_path: str) -> List[str]:
    root = os.path.expanduser(projects_root)
    if not os.path.isdir(root):
        return []
    real_ws = os.path.realpath(os.path.expanduser(workspace_path))
    encoded = encode_workspace_dir(real_ws)
    raw_encoded = re.sub(r"[^A-Za-z0-9]", "-", os.path.abspath(os.path.expanduser(workspace_path)))
    found = []
    for name in sorted(os.listdir(root)):
        full = os.path.join(root, name)
        if os.path.isdir(full) and name in {encoded, raw_encoded}:
            found.append(full)
    return found


def scan_workspace_slices(proj_dirs: List[str], real_ws: str) -> Dict[str, Set[str]]:
    hits: Dict[str, Set[str]] = collections.defaultdict(set)
    for pdir in proj_dirs:
        for jpath in sorted(glob.glob(os.path.join(pdir, "*.jsonl"))):
            session_key = os.path.splitext(os.path.basename(jpath))[0]
            with open(jpath, errors="ignore") as f:
                for line in f:
                    try:
                        d = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(d, dict):
                        continue
                    rec_cwd = str(d.get("cwd") or "").strip()
                    if rec_cwd:
                        try:
                            rc_real = os.path.realpath(rec_cwd)
                        except OSError:
                            rc_real = rec_cwd
                        if rc_real != real_ws and not rc_real.startswith(real_ws + os.sep):
                            continue
                    msg = d.get("message")
                    content = msg.get("content") if isinstance(msg, dict) else None
                    if not isinstance(content, list):
                        continue
                    for blk in content:
                        if not isinstance(blk, dict) or blk.get("type") != "tool_use":
                            continue
                        tname = str(blk.get("name") or "")
                        for key, pat in MCP_PATTERNS.items():
                            if pat.search(tname):
                                hits[key].add(session_key)
                        if tname == "Bash" and isinstance(blk.get("input"), dict):
                            cmd_str = str(blk["input"].get("command") or "")
                            for key, pat in BASH_PATTERNS.items():
                                if pat.search(cmd_str):
                                    hits[key].add(session_key)
    return hits


def main() -> int:
    p = argparse.ArgumentParser(description="Estimate setup profile defaults from workspace transcripts")
    p.add_argument("--project", required=True, help="Target workspace directory")
    p.add_argument("--projects-root", default="~/.claude/projects")
    p.add_argument("--json", action="store_true")
    args = p.parse_args()

    real_ws = os.path.realpath(os.path.expanduser(args.project))
    proj_dirs = candidate_project_dirs(args.projects_root, args.project)
    hits = scan_workspace_slices(proj_dirs, real_ws)

    def high(key: str) -> bool:
        return len(hits.get(key, set())) >= 2

    estimates: Dict[str, object] = {}
    if high("issue_linear"):
        estimates["issueTracker"] = {"value": "Linear", "slices": len(hits["issue_linear"])}
    elif high("issue_gh"):
        estimates["issueTracker"] = {"value": "GitHub Issues", "slices": len(hits["issue_gh"])}

    chats = []
    if high("chat_slack"):
        chats.append(f"Slack ({len(hits['chat_slack'])} slices)")
    if high("chat_chatwork"):
        chats.append(f"Chatwork ({len(hits['chat_chatwork'])} slices)")
    if chats:
        estimates["chatTool"] = {
            "value": "、".join(c.split(" (")[0] for c in chats),
            "detail": ", ".join(chats),
        }

    if high("cal_gcal"):
        estimates["calendar"] = {"value": "Google Calendar", "slices": len(hits["cal_gcal"])}

    if high("pair_codex") or high("pair_gemini"):
        partners = []
        if high("pair_codex"):
            partners.append("Codex")
        if high("pair_gemini"):
            partners.append("Gemini")
        estimates["pair"] = {"value": f"使う（{' / '.join(partners)}）"}

    payload = {
        "workspace": real_ws,
        "matchedProjectDirs": proj_dirs,
        "minSlicesRequired": 2,
        "highConfidenceEstimates": estimates,
    }

    if args.json:
        print(json.dumps(payload, ensure_ascii=False, indent=2))
        return 0

    if not estimates:
        print("履歴からの高信頼推定（2スライス以上）: 該当なし（環境自動検出の既定値を使用）")
        return 0

    print("履歴からの高信頼推定（同一ワークスペース内・2スライス以上で確認）:")
    if "issueTracker" in estimates:
        it = estimates["issueTracker"]  # type: ignore[assignment]
        print(f"- 課題の置き場: {it['value']}（{it['slices']} スライスで使用）")  # type: ignore[index]
    if "chatTool" in estimates:
        ct = estimates["chatTool"]  # type: ignore[assignment]
        print(f"- 連絡ツール: {ct['value']}（{ct['detail']}）")  # type: ignore[index]
    if "calendar" in estimates:
        ca = estimates["calendar"]  # type: ignore[assignment]
        print(f"- 予定ツール: {ca['value']}（{ca['slices']} スライスで使用）")  # type: ignore[index]
    if "pair" in estimates:
        pa = estimates["pair"]  # type: ignore[assignment]
        print(f"- 外部モデル（pair）: {pa['value']}")  # type: ignore[index]
    return 0


if __name__ == "__main__":
    sys.exit(main())
