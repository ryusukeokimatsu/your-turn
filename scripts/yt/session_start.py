"""SessionStart フック: 設定済み環境で運用プロフィールと止まる条件の場所を注入する。"""
import json
import os

from yt.config import config_paths, plugin_root


def run() -> int:
    cfg_file, _, profile_file = config_paths()
    if not (os.path.isfile(cfg_file) and os.path.isfile(profile_file)):
        return 0

    stop_rules = os.path.join(plugin_root(), "skills", "board", "references", "stop-rules.md")
    ctx_lines = [
        f"YOUR TURN!!! 運用プロフィール: {profile_file}（関連スキルの実行前に未読なら読む）",
        f"止まる条件: {stop_rules}（判断が要る操作の前に未読なら読む。同梱の 4 条件を既定とし、profile.md の委任の強さ・優先規則・聞かずに進めてよい操作で足し引きする）",
    ]

    payload = {
        "hookSpecificOutput": {
            "hookEventName": "SessionStart",
            "additionalContext": "\n".join(ctx_lines),
        }
    }
    print(json.dumps(payload, ensure_ascii=False))
    return 0


def main() -> int:
    try:
        return run()
    except Exception:
        return 0
