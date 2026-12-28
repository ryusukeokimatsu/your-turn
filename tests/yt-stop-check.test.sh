#!/bin/bash
# yt hook stop-check のテスト（窓口が会話でだけ人に聞いた問いを、transcript_path の増分走査で見つけて 1 回止める）。
#   bash tests/yt-stop-check.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export STOP_LOG_FILE="$WORK/stop-log.jsonl"  # フックが止めた記録を実際の置き場へ書かない

export YOUR_TURN_STATE_DIR="$WORK/state"
export YOUR_TURN_CONFIG_DIR="$WORK/cfg"
mkdir -p "$WORK/state" "$WORK/cfg" "$WORK/transcripts"
printf '{"boardUrl":"https://claude.ai/code/artifact/test"}\n' >"$WORK/cfg/config.json"

FAILED=0
TOOL_SEQ=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

transcript_for() {
  printf '%s/transcripts/%s.jsonl' "$WORK" "$1"
}

record_bash_turn() {
  local mode="$1" sid="$2" cwd="$3" cmd="$4" target_tp="${5:-}"
  local tp is_err="false" ts tid
  tp="${target_tp:-$(transcript_for "$sid")}"
  mkdir -p "$(dirname "$tp")"
  if [ "$mode" = "failure" ]; then
    is_err="true"
  fi
  TOOL_SEQ=$((TOOL_SEQ + 1))
  tid="toolu_sc_${TOOL_SEQ}"
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  jq -nc --arg cw "$cwd" --arg t "$ts" --arg id "$tid" --arg c "$cmd" \
    '{type:"assistant",timestamp:$t,cwd:$cw,message:{role:"assistant",content:[{type:"tool_use",id:$id,name:"Bash",input:{command:$c}}]}}' >>"$tp"
  jq -nc --arg cw "$cwd" --arg t "$ts" --arg id "$tid" --argjson err "$is_err" \
    '{type:"user",timestamp:$t,cwd:$cw,message:{role:"user",content:[{type:"tool_result",tool_use_id:$id,is_error:$err,content:"done"}]}}' >>"$tp"
}

run_stop_check() {
  local sid="$1" active="$2" cwd="$3"
  local tp payload out rc=0 d
  tp="$(transcript_for "$sid")"
  payload="$(jq -nc --arg s "$sid" --argjson a "$active" --arg cw "$cwd" --arg tp "$tp" '{session_id:$s, stop_hook_active:$a, cwd:$cw, transcript_path:$tp}')" || { echo "bad-input"; return 0; }
  out="$(python3 -B "$YT" hook stop-check <<<"$payload")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "exit:$rc"
    return 0
  fi
  if [ -z "$out" ]; then
    echo "allow"
    return 0
  fi
  if ! jq -se 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1 <<<"$out"; then
    echo "bad-json:$out"
    return 0
  fi
  if ! d="$(jq -r '.decision // "allow"' 2>/dev/null <<<"$out")"; then
    echo "bad-json:$out"
    return 0
  fi
  echo "${d:-allow}"
}

# post-bash / post-bash-failure が廃止されていることを確認
post_rc=0
post_fail_rc=0
python3 -B "$YT" hook post-bash </dev/null >/dev/null 2>&1 || post_rc=$?
python3 -B "$YT" hook post-bash-failure </dev/null >/dev/null 2>&1 || post_fail_rc=$?
check "廃止された post-bash / post-bash-failure フックは非ゼロ終了する" "$([ "$post_rc" -ne 0 ] && [ "$post_fail_rc" -ne 0 ] && echo ok || echo ng)" "ok"

# ナノ秒・2桁小数秒 ISO 時刻の互換性
iso_compat="$(PYTHONPATH="$ROOT/scripts" python3 -B - <<'PY'
from yt.util import parse_iso_epoch, parse_iso_utc
ok1 = parse_iso_epoch("2026-12-19T15:00:01.12Z") is not None and parse_iso_epoch("2026-12-19T15:00:01.123456789Z") is not None
ok2 = parse_iso_utc("2026-12-19T15:00:01.12Z") is not None and parse_iso_utc("2026-12-19T15:00:01.123456789Z") is not None
print("ok" if (ok1 and ok2) else "ng")
PY
)"
check "2桁・9桁小数秒の ISO8601 時刻を Python 3.9 互換でパースできる" "$iso_compat" "ok"

# --- 窓口が会話でだけ人に問いを出したターンを 1 回止める ---
HUB_ID="session_hubtest0001"
user_prompt() {  # user_prompt <sid> <文>
  jq -nc --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg c "$2" \
    '{type:"user",timestamp:$t,message:{role:"user",content:$c}}' >>"$(transcript_for "$1")"
}
board_write_turn() {  # board_write_turn <sid>
  TOOL_SEQ=$((TOOL_SEQ + 1))
  jq -nc --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg id "toolu_bw_${TOOL_SEQ}" \
    '{type:"assistant",timestamp:$t,message:{role:"assistant",content:[{type:"tool_use",id:$id,name:"Artifact",input:{action:"write_db",db_op:"batch"}}]}}' >>"$(transcript_for "$1")"
  jq -nc --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg id "toolu_bw_${TOOL_SEQ}" \
    '{type:"user",timestamp:$t,message:{role:"user",content:[{type:"tool_result",tool_use_id:$id,content:"ok"}]}}' >>"$(transcript_for "$1")"
}
run_hub_stop() {  # run_hub_stop <sid> <active> <最後の応答> → block / allow と理由の 1 行目
  local sid="$1" active="$2" last="$3" payload out
  payload="$(jq -nc --arg s "$sid" --argjson a "$active" --arg cw "$WORK" --arg tp "$(transcript_for "$sid")" --arg m "$last" \
    '{session_id:$s, stop_hook_active:$a, cwd:$cw, transcript_path:$tp, last_assistant_message:$m}')"
  out="$(python3 -B "$YT" hook stop-check <<<"$payload")" || { echo "exit:$?"; return 0; }
  [ -z "$out" ] && { echo "allow"; return 0; }
  jq -r '"\(.decision)|\(.reason | split("\n")[0])"' <<<"$out"
}
HUB_BLOCK="block|この応答は人への問いを含みますが、このターンでボードに書き込んでいません:"
Q_TEXT=$'調べたよ。\n\n- A 案: すぐ直す\n- B 案: 次の版で直す\n\nどっちで進める？✨'

python3 -B "$YT" board hub set "$HUB_ID" >/dev/null
user_prompt "s-hub" "窓口をお願い"
record_bash_turn success "s-hub" "$WORK" "python3 -B yt.py board hub set $HUB_ID"
check "窓口: 問いが無い応答は止めない" "$(run_hub_stop "s-hub" false "ボードを更新したよ。TODO 3 件。")" "allow"
check "窓口: 問いがあり、同じターンにボードへの書き込みが無ければ止める" "$(run_hub_stop "s-hub" false "$Q_TEXT")" "$HUB_BLOCK"
check "窓口: 止めたあとの再停止（stop_hook_active）は通す" "$(run_hub_stop "s-hub" true "$Q_TEXT")" "allow"
board_write_turn "s-hub"
check "窓口: 同じターンにボードへ書いていれば、問いがあっても止めない" "$(run_hub_stop "s-hub" false "$Q_TEXT")" "allow"
user_prompt "s-hub" "次をお願い"
check "窓口: 人の発言でターンが替わると、前のターンの書き込みは数えない" "$(run_hub_stop "s-hub" false "$Q_TEXT")" "$HUB_BLOCK"
record_bash_turn success "s-hub" "$WORK" "python3 -B yt.py board apply --writes $WORK/w.json"
check "窓口: 手元の正本への書き込み（board apply）も、ボードへの書き込みとして数える" "$(run_hub_stop "s-hub" false "$Q_TEXT")" "allow"
user_prompt "s-hub" "次をお願い"
check "窓口: 引用・表・見出し・ボードの項番の箇条書き・「」で閉じる行・コードブロックの中の ? は問いとして読まない" \
  "$(run_hub_stop "s-hub" false $'## どうする？\n> これでいい？\n| a | マージする？ |\n- **#12 PR**: マージしていい？\n- 聞いてること: 「どれにする？」\n```\nok?\n```\nボードに載せたよ。')" "allow"
check "窓口: 「〜しますか。」のように ? の無い丁寧な問いも止める" "$(run_hub_stop "s-hub" false "どちらにしますか。")" "$HUB_BLOCK"
check "窓口: last_assistant_message が無ければ止めない" "$(run_stop_check "s-hub" false "$WORK")" "allow"

user_prompt "s-worker" "実装して"
record_bash_turn success "s-worker" "$WORK" "git status"
check "窓口ではないセッションは、問いがあっても止めない" "$(run_hub_stop "s-worker" false "$Q_TEXT")" "allow"

python3 -B "$YT" board hub set "session_hubtest0002" >/dev/null
check "窓口を引き継いだあとの元の窓口は止めない" "$(run_hub_stop "s-hub" false "$Q_TEXT")" "allow"

# 7 日を超えた状態ファイルは、いまのセッションの分を残してほかを掃除する
python3 -B - "$WORK/state/stop-check" <<'PY'
import os, sys, time
d = sys.argv[1]
old_t = time.time() - 8 * 86400
for fn in os.listdir(d):
    os.utime(os.path.join(d, fn), (old_t, old_t))
PY
before="$(find "$WORK/state/stop-check" -name '*.json' | wc -l | tr -d ' ')"
run_hub_stop "s-hub" false "更新したよ。" >/dev/null
check "7 日を超えた状態は、いまのセッションの分だけ残して掃除する" \
  "${before}|$(find "$WORK/state/stop-check" -name '*.json' | sed 's|.*/||; s|-[0-9a-f]*\.json$||' | tr '\n' ' ')" "2|s-hub "

exit "$FAILED"
