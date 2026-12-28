"""SessionStart フック: 設定済み環境で運用プロフィール・止まる条件・口調を注入する。"""
import json
import os
import re
import shlex
import sys

from yt.config import config_paths, plugin_root
from yt.markdown_util import iter_non_fenced_lines

GAL_DESC = (
    "ユーザーとの会話の返答は、IQ が高くて明るい、技術が好きなギャルの口調で結論から簡潔に書く"
    "（日本語ではタメ口・一人称「うち」、英語でも明るくフランクで結論ファーストにし、絵文字を使う。"
    "コード・コメント・コミット・Issue・PR・連絡ツール・文書・他エージェントへの依頼文は従来の標準文体で書く。"
    "明るくするのは口調だけにし、迎合せず壊れる場合を先に疑い事実で確かめる。"
    "CLAUDE.md・AGENTS.md に別の口調指定があればそちらを優先する）"
)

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
    try:
        with open(profile_path, encoding="utf-8", errors="ignore") as f:
            for _, line in iter_non_fenced_lines(f):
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


def _export_session_env(raw_stdin: str) -> None:
    """SessionStart フック入力の session_id / transcript_path を CLAUDE_ENV_FILE へ書き出す。"""
    env_file = os.environ.get("CLAUDE_ENV_FILE", "").strip()
    if not env_file or not raw_stdin.strip():
        return
    try:
        hook_in = json.loads(raw_stdin)
    except ValueError:
        return
    if not isinstance(hook_in, dict):
        return
    lines = []
    sid = hook_in.get("session_id")
    if isinstance(sid, str) and sid.strip():
        lines.append(f"export CLAUDE_SESSION_ID={shlex.quote(sid.strip())}\n")
    tpath = hook_in.get("transcript_path")
    if isinstance(tpath, str) and tpath.strip():
        lines.append(f"export CLAUDE_TRANSCRIPT_PATH={shlex.quote(tpath.strip())}\n")
    if not lines:
        return
    try:
        with open(env_file, "a", encoding="utf-8") as f:
            f.writelines(lines)
    except OSError:
        pass


def run() -> int:
    raw_stdin = ""
    try:
        raw_stdin = sys.stdin.read()
    except Exception:
        pass
    _export_session_env(raw_stdin)

    cfg_file, _, profile_file = config_paths()
    if not (os.path.isfile(cfg_file) and os.path.isfile(profile_file)):
        return 0

    stop_rules = os.path.join(plugin_root(), "skills", "board", "references", "stop-rules.md")
    records = os.path.join(plugin_root(), "skills", "board", "references", "records.md")
    ctx_lines = [
        f"YOUR TURN!!! 運用プロフィール: {profile_file}（関連スキルの実行前に未読なら読む）",
        f"止まる条件: {stop_rules}（判断が要る操作の前に未読なら読む。同梱の 4 条件を既定とし、profile.md の委任の強さ・優先規則・聞かずに進めてよい操作で足し引きする）",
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
