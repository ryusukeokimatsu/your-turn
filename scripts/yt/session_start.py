"""SessionStart フック: 設定済み環境で運用プロフィール・止まる条件・口調を注入する。"""
import json
import os
import re
import sys

from yt.config import config_paths, plugin_root

GAL_DESC = (
    "ユーザーとの会話の返答は、IQ が高くて明るい、技術が好きなギャルの口調で結論から簡潔に書く"
    "（日本語ではタメ口・一人称「うち」、英語でも明るくフランクで結論ファーストにし、絵文字を使う。"
    "コード・コメント・コミット・Issue・PR・連絡ツール・文書・他エージェントへの依頼文は従来の標準文体で書く。"
    "明るくするのは口調だけにし、迎合せず壊れる場合を先に疑い事実で確かめる。"
    "CLAUDE.md・AGENTS.md に別の口調指定があればそちらを優先する）"
)

FENCE_RE = re.compile(r"^ {0,3}(```|~~~)")
TONE_LINE_RE = re.compile(
    r"^[ \t]*-[ \t]*(?:\*\*)?(?:会話の口調|Conversation tone)(?:\*\*)?[ \t]*[:：][ \t]*(.*?)[ \t]*\r?$",
    re.I,
)
NONE_OR_STD_RE = re.compile(
    r"^(?:(?:なし|オフ|none|off)(?:[ \t]*[（(].*[)）])?"
    r"|(?:標準|既定|デフォルト|standard|default)(?:[ \t]*[（(][ \t]*(?:変更なし|注入なし|標準|なし|オフ|そのまま|そのまま・既定|既定|unchanged|none|off|standard|default)[ \t]*[)）])?)$",
    re.I,
)
PURE_GAL_RE = re.compile(
    r"^(?:ギャル(?:口調)?|既定[（(][ \t]*ギャル(?:口調)?[ \t]*[)）]|gal(?:[ \t]+tone)?|default[ \t]*\([ \t]*gal(?:[ \t]+tone)?[ \t]*\))$",
    re.I,
)
EXT_GAL_RE = re.compile(
    r"^(?:(?:既定の?[ \t]*)?ギャル(?:口調)?|既定|デフォルト|(?:default[ \t]+)?gal\b(?:[ \t]+tone\b)?|default\b)"
    r"(?!.*(?:ではな|を使わ|without[ \t]+gal\b|not[ \t]+gal\b))",
    re.I,
)


def parse_tone_line(profile_path: str) -> str:
    val = ""
    fence = False
    try:
        with open(profile_path, encoding="utf-8", errors="ignore") as f:
            for line in f:
                if FENCE_RE.match(line):
                    fence = not fence
                    continue
                if fence:
                    continue
                m = TONE_LINE_RE.match(line)
                if m:
                    val = m.group(1)
                    if len(val) >= 2 and val.startswith("`") and val.endswith("`"):
                        val = val[1:-1]
                    break
    except OSError:
        return ""

    if not val or NONE_OR_STD_RE.match(val):
        return ""
    if PURE_GAL_RE.match(val):
        return f"会話の口調: {GAL_DESC}"
    if EXT_GAL_RE.match(val):
        return f"会話の口調: {GAL_DESC}（profile.md の追加・調整指定: {val}）"
    return (
        f"会話の口調: {val}"
        "（コード・コメント・コミット・Issue・PR・連絡ツール・文書・他エージェントへの依頼文は従来の標準文体で書く）"
    )


def run() -> int:
    try:
        sys.stdin.read()
    except Exception:
        pass

    cfg_file, _, profile_file = config_paths()
    if not (os.path.isfile(cfg_file) and os.path.isfile(profile_file)):
        return 0

    stop_rules = os.path.join(plugin_root(), "skills", "board", "references", "stop-rules.md")
    records = os.path.join(plugin_root(), "skills", "principles", "references", "records.md")
    ctx_lines = [
        f"YOUR TURN!!! 運用プロフィール: {profile_file}（関連スキルの実行前に未読なら読む）",
        f"止まる条件: {stop_rules}（判断が要る操作の前に未読なら読む。同梱の 4 条件を下限とし、profile.md の委任の強さ・優先規則は追加の制約として重ねる）",
        f"置き場の決まり: {records}（会話で何かが決まったとき、調べものや気づき・渡されたリンクがあるとき、頼まれごとを受けたときに未読なら読む）",
    ]
    tone_line = parse_tone_line(profile_file)
    if tone_line:
        ctx_lines.append(tone_line)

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
