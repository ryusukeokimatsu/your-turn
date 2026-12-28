"""SessionStart フック: 設定済み環境で運用プロフィールと止まる条件の場所を注入する。"""
import json
import os

from yt.config import config_paths, plugin_root, profile_legacy_notice


def run() -> int:
    cfg_file, _, profile_file = config_paths()
    if not (os.path.isfile(cfg_file) and os.path.isfile(profile_file)):
        return 0

    stop_rules = os.path.join(plugin_root(), "skills", "board", "references", "stop-rules.md")
    ctx_lines = [
        f"YOUR TURN!!! 運用プロフィール: {profile_file}（関連スキルの実行前に未読なら読む）",
        f"止まる条件: {stop_rules}（判断が要る操作の前に未読なら読む。同梱の 4 条件を既定とし、profile.md の「止まる所」で足し引きする）",
    ]
    legacy = profile_legacy_notice(profile_file)
    if legacy:
        # 古い書き方のまま窓口が動くと、厳しくしていた止まり方が効かないまま進むので、書き直すまで聞かせる
        ctx_lines.append(f"{legacy}。書き直しの案をユーザーに出し、書き直すまでは、外部に残る書き込みの前に聞く")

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
