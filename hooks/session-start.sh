#!/bin/bash
#
# Claude Code の SessionStart フックから呼び、キッティング済み（profile.md あり）のときだけ、
# 運用プロフィールと既定の止まる条件ファイルの場所を 2 行のポインタとして注入する。
# 未キッティング時は何も出力せず終わる（勝手に口調や挙動を変えない）。
set -u
trap 'exit 0' ERR

command -v jq >/dev/null || exit 0
cat >/dev/null 2>&1 || true

if [ -n "${YOUR_TURN_CONFIG:-}" ]; then
  CONFIG_FILE="$YOUR_TURN_CONFIG"
  CONFIG_DIR="${YOUR_TURN_CONFIG_DIR:-$(dirname "$YOUR_TURN_CONFIG")}"
else
  CONFIG_DIR="${YOUR_TURN_CONFIG_DIR:-$HOME/.config/your-turn}"
  CONFIG_FILE="$CONFIG_DIR/config.json"
fi
PROFILE="$CONFIG_DIR/profile.md"
[ -f "$CONFIG_FILE" ] && [ -f "$PROFILE" ] || exit 0

PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)}"
STOP_RULES="$PLUGIN_ROOT/skills/flow-board/references/stop-rules.md"

jq -nc --arg profile "$PROFILE" --arg stop "$STOP_RULES" '{
  hookSpecificOutput: {
    hookEventName: "SessionStart",
    additionalContext: ("YOUR TURN!!! 運用プロフィール: " + $profile + "（関連スキルの実行前に未読なら読む）\n止まる条件と記録の既定: " + $stop + "（判断が要る操作や、会話で渡されたリンク・気づきの残し方は未読なら読む。profile.md に優先指定があればそちらに従う）")
  }
}'
