#!/bin/bash
# yt hook path-guard のテスト（state/approvals への直接書込 deny、config ask、symlink/.. 解決）。
#   bash scripts/yt-path-guard.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT

export YOUR_TURN_STATE_DIR="$WORK/state"
export YOUR_TURN_APPROVAL_DIR="$WORK/state/approvals"
export BOARD_GUARD_STATE_DIR="$WORK/bg-state"
export YOUR_TURN_CONFIG_DIR="$WORK/cfg"
mkdir -p "$WORK/state/approvals" "$WORK/bg-state" "$WORK/cfg" "$WORK/proj"

FAILED=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

run_pg() {
  local tool="$1" inp="$2" d
  d="$(jq -nc --arg t "$tool" --arg cw "$WORK/proj" --argjson i "$inp" '{tool_name:$t, cwd:$cw, tool_input:$i}' |
    python3 -B "$YT" hook path-guard | jq -r '.hookSpecificOutput.permissionDecision // empty')"
  echo "${d:-allow}"
}

check "state_dir 配下の Write は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/decisions-2026-12.jsonl" '{file_path:$p}')")" deny

check "approval_dir 配下の Edit は deny する" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/state/approvals/tok.json" '{file_path:$p}')")" deny

check "board_guard_state_dir 配下の Edit は deny する" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/bg-state/last.json" '{file_path:$p}')")" deny

ln -s "$WORK/state/approvals" "$WORK/proj/escape-link"
check "symlink 経由で approval_dir を指す書込も deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/proj/escape-link/tok.json" '{file_path:$p}')")" deny

check "相対 .. トラバーサルで state_dir を指す書込も deny する" \
  "$(run_pg Edit '{"file_path":"../state/retro-state.json"}')" deny

check "config_dir 配下の Edit は ask する" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/cfg/config.json" '{file_path:$p}')")" ask

check "MultiEdit で config と state の両方に触れたらより強い deny を返す" \
  "$(run_pg MultiEdit "$(jq -nc --arg c "$WORK/cfg/config.json" --arg s "$WORK/state/approvals/a.json" '{file_path:$c, edits:[{file_path:$s}]}')")" deny

check "通常プロジェクトファイルへの Edit/Write は allow する" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/proj/app.py" '{file_path:$p}')")" allow

exit "$FAILED"
