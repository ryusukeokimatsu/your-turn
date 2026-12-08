#!/bin/bash
#
# W4: 停止ルールの決定的ゲート（PreToolUse: Bash / MCP）。
# キッティング済み（config.json あり）の環境で、列挙された不可逆・外部露出操作パターンを検出したら、
# ローカルの一回限り承認レコード（skills/flow-board/scripts/approval.py）を照合・消費する。
# 承認レコードが無ければ ask を返し、ユーザーが画面で許可するまで通さない（誤実行・確認漏れ防止用のガードレール。承認レコードの発行と同じ Bash 呼び出しに操作を含めるものは deny）。
# macOS 標準の bash 3.2 でも動かす。
set -u
CALLER_HAS_CDPATH="${CDPATH+1}"
unset CDPATH
trap 'exit 0' ERR

PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)}"
CHECK_PY="$PLUGIN_ROOT/skills/flow-board/scripts/stop-gate-check.py"
APPROVAL_PY="$PLUGIN_ROOT/skills/flow-board/scripts/approval.py"
APPROVAL_DIR="${YOUR_TURN_APPROVAL_DIR:-$HOME/.local/state/your-turn/approvals}"
CONFIG_FILE="${YOUR_TURN_CONFIG:-${YOUR_TURN_CONFIG_DIR:-$HOME/.config/your-turn}/config.json}"

[ -f "$CONFIG_FILE" ] || exit 0
[ -f "$CHECK_PY" ] || exit 0
command -v python3 >/dev/null || exit 0

YOUR_TURN_CALLER_CDPATH="$CALLER_HAS_CDPATH" python3 "$CHECK_PY" "$APPROVAL_PY" "$PWD" "$APPROVAL_DIR" 2>/dev/null || exit 0
