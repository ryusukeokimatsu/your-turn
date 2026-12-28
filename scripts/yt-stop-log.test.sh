#!/bin/bash
# フックが止めた理由の共有記録（scripts/yt/stop_log.py・STOP_LOG_FILE）のテスト。
#   bash scripts/yt-stop-log.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT

export YOUR_TURN_STATE_DIR="$WORK/state"
export BOARD_GUARD_STATE_DIR="$WORK/bg-state"
export YOUR_TURN_CONFIG_DIR="$WORK/cfg"
export STOP_LOG_FILE="$WORK/log/stop-log.jsonl"
mkdir -p "$WORK/state" "$WORK/bg-state" "$WORK/cfg" "$WORK/proj"

FAILED=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

BOARD="https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"
jq -nc --arg u "$BOARD" '{boardUrl: $u}' >"$WORK/cfg/config.json"
# ボードの返事欄（人だけが書く欄）への書き込みは board-guard が拒否する
DENY_IN="$(jq -nc --arg u "$BOARD" \
  '{session_id:"sess-1", tool_name:"Artifact", tool_input:{action:"write_db", url:$u, db_op:"update", collection:"items", doc_id:"x", data:{reply:"x"}}}')"
ALLOW_IN="$(jq -nc --arg u "$BOARD" \
  '{session_id:"sess-1", tool_name:"Artifact", tool_input:{action:"read_db", url:$u}}')"

# 出力と終了コードを 1 つの文字列にまとめる（記録の有無で判定・出力が変わらないことを比べるため）
run_pg() {
  local out rc=0
  out="$(python3 -B "$YT" hook board-guard <<<"$1" 2>/dev/null)" || rc=$?
  printf 'rc=%s out=%s' "$rc" "$out"
}

# 記録を通さず board_guard を直に呼んだときの出力と終了コード（比べる基準）
direct_pg() {
  local out rc=0
  out="$(PYTHONPATH="$ROOT/scripts" python3 -B -c 'import sys; from yt import board_guard; sys.exit(board_guard.main())' <<<"$1" 2>/dev/null)" || rc=$?
  printf 'rc=%s out=%s' "$rc" "$out"
}
baseline="$(direct_pg "$DENY_IN")"

# test_denied_call_leaves_one_line_with_hook_and_reason
check "記録が書けるときも判定・出力・終了コードは記録なしと同じ" "$(run_pg "$DENY_IN")" "$baseline"
check "拒否したフックの出力は deny のまま" \
  "$(printf '%s' "${baseline#*out=}" | jq -r '.hookSpecificOutput.permissionDecision')" deny
check "拒否した呼び出しは記録をちょうど 1 行残す" "$(wc -l <"$STOP_LOG_FILE" | tr -d ' ')" 1
want_reason="$(printf '%s' "${baseline#*out=}" | jq -r '.hookSpecificOutput.permissionDecisionReason | split("\n")[0]')"
check "1 行にフック名・ツール・判定・理由の 1 行目・session_id が入る" \
  "$(jq -c --arg r "$want_reason" '[.hook, .tool, .decision, (.reason == $r), .session_id, (.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"))]' "$STOP_LOG_FILE")" \
  '["your-turn:board-guard","Artifact","deny",true,"sess-1",true]'
check "1 行のキーは共有の形式と同じ 6 つ" \
  "$(jq -c 'keys' "$STOP_LOG_FILE")" '["decision","hook","reason","session_id","tool","ts"]'

# test_allowed_call_leaves_no_line
run_pg "$ALLOW_IN" >/dev/null
check "止めなかった呼び出しは記録しない" "$(wc -l <"$STOP_LOG_FILE" | tr -d ' ')" 1

# test_logging_failure_leaves_decision_unchanged
mkdir -p "$WORK/notdir"
: >"$WORK/notdir/file"
check "置き場に書けなくても判定・出力・終了コードは同じ" \
  "$(STOP_LOG_FILE="$WORK/notdir/file/sub/log.jsonl" run_pg "$DENY_IN")" "$baseline"
mkdir -p "$WORK/isdir"
check "置き場がディレクトリでも判定・出力・終了コードは同じ" \
  "$(STOP_LOG_FILE="$WORK/isdir" run_pg "$DENY_IN")" "$baseline"

# test_fifo_log_does_not_block
mkfifo "$WORK/fifo"
start="$(date +%s)"
got="$(STOP_LOG_FILE="$WORK/fifo" run_pg "$DENY_IN")"
elapsed=$(( $(date +%s) - start ))
check "置き場が読み手のない FIFO でも判定・出力・終了コードは同じ" "$got" "$baseline"
check "置き場が FIFO でも待たない（3 秒未満）" "$([ "$elapsed" -lt 3 ] && echo fast || echo "slow:${elapsed}s")" fast

# test_block_and_ask_are_recorded_in_shared_format
check "Stop フックの block と ask も同じ形式の 1 行になる" "$(PYTHONPATH="$ROOT/scripts" python3 -B - <<'PY'
import json
from yt import stop_log
b = json.loads(stop_log._line("your-turn:stop-check", json.dumps({"decision": "block", "reason": "未 push\n詳細"}), json.dumps({"session_id": "s"})))
a = json.loads(stop_log._line("your-turn:board-guard", json.dumps({"hookSpecificOutput": {"permissionDecision": "ask", "permissionDecisionReason": "確認"}}), "not json"))
n = stop_log._line("your-turn:board-guard", json.dumps({"hookSpecificOutput": {"permissionDecision": "allow"}}), "{}")
print(b["decision"], b["reason"], b["tool"] == "", a["decision"], a["reason"], a["session_id"] == "", n == "")
PY
)" "block 未 push True ask 確認 True True"

# STOP_LOG_FILE 未指定時は state_dir()/stop-log.jsonl へ記録される
mkdir -p "$WORK/state-default"
env -u STOP_LOG_FILE YOUR_TURN_STATE_DIR="$WORK/state-default" python3 -B "$YT" hook board-guard <<<"$DENY_IN" >/dev/null 2>&1
check "STOP_LOG_FILE 未指定時は state_dir()/stop-log.jsonl に記録される" \
  "$([ -f "$WORK/state-default/stop-log.jsonl" ] && wc -l <"$WORK/state-default/stop-log.jsonl" | tr -d ' ' || echo 0)" 1

if [ "$FAILED" -ne 0 ]; then
  exit 1
fi
echo "all yt-stop-log tests passed"
