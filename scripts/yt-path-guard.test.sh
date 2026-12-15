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
  local tool="$1" inp="$2" payload out rc=0 d
  payload="$(jq -nc --arg t "$tool" --arg cw "$WORK/proj" --argjson i "$inp" '{tool_name:$t, cwd:$cw, tool_input:$i}')" || { echo "bad-input"; return 0; }
  out="$(python3 -B "$YT" hook path-guard <<<"$payload")" || rc=$?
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
  if ! d="$(jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null <<<"$out")"; then
    echo "bad-json:$out"
    return 0
  fi
  echo "${d:-allow}"
}

check "state_dir 配下の Write は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/decisions-2026-12.jsonl" '{file_path:$p}')")" deny

check "approval_dir 配下の Edit は deny する" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/state/approvals/tok.json" '{file_path:$p}')")" deny

check "board_guard_state_dir 配下の Edit は deny する" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/bg-state/last.json" '{file_path:$p}')")" deny

check "stop-check 配下の Write は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/stop-check/s1.json" '{file_path:$p}')")" deny

check "retro-state.json への Write は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/retro-state.json" '{file_path:$p}')")" deny

check "state_dir 配下でも retro サブディレクトリの振り返り文書は allow する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/retro/2026-12-09.md" '{file_path:$p}')")" allow

ln -s "$WORK/state/approvals" "$WORK/proj/escape-link"
check "symlink 経由で approval_dir を指す書込も deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/proj/escape-link/tok.json" '{file_path:$p}')")" deny

check "相対 .. トラバーサルで state_dir を指す書込も deny する" \
  "$(run_pg Edit '{"file_path":"../state/retro-state.json"}')" deny

check "未承認の config_dir 配下の Edit は ask ではなく deny する" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/cfg/config.json" '{file_path:$p}')")" deny

check "MultiEdit で config と state の両方に触れたら deny を返す" \
  "$(run_pg MultiEdit "$(jq -nc --arg c "$WORK/cfg/config.json" --arg s "$WORK/state/approvals/a.json" '{file_path:$c, edits:[{file_path:$s}]}')")" deny

check "通常プロジェクトファイルへの Edit/Write は allow する" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/proj/app.py" '{file_path:$p}')")" allow

# 人間発言トランスクリプト検証つき config_edit リースで profile.md の複数回 Edit が allow になり、state_dir はリースがあっても deny 維持
TP_HUMAN="$WORK/hub-human.jsonl"
NOW_ISO="$(python3 -B -c 'import datetime; print(datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
printf '{"type":"user","uuid":"u-hum-1","timestamp":"%s","origin":{"kind":"human"},"message":{"role":"user","content":"直していいよ"}}\n' "$NOW_ISO" >"$TP_HUMAN"
CLAUDE_TRANSCRIPT_PATH="$TP_HUMAN" python3 -B "$YT" approval grant --action config_edit --target "$WORK/cfg/profile.md" --chat-approved --source "hub chat ok" >/dev/null
raw_lease_allow="$(python3 -B "$YT" hook path-guard <<<"$(jq -nc --arg p "$WORK/cfg/profile.md" --arg cw "$WORK/proj" '{tool_name:"Edit",cwd:$cw,tool_input:{file_path:$p}}')" | jq -r '.hookSpecificOutput.permissionDecision // "passthrough"')"
check "config_edit リース発行後は profile.md への複数回 Edit が明示 allow JSON になり、他設定ファイルや通常ファイル混在 MultiEdit・state_dir は deny 維持" \
  "${raw_lease_allow}|$(run_pg Edit "$(jq -nc --arg p "$WORK/cfg/profile.md" '{file_path:$p}')")|$(run_pg MultiEdit "$(jq -nc --arg p1 "$WORK/cfg/profile.md" --arg p2 "$WORK/proj/other.txt" '{edits:[{file_path:$p1},{file_path:$p2}]}')")|$(run_pg Edit "$(jq -nc --arg p "$WORK/cfg/config.json" '{file_path:$p}')")|$(run_pg Write "$(jq -nc --arg p "$WORK/state/decisions-2026-12.jsonl" '{file_path:$p}')")" \
  "allow|allow|deny|deny|deny"

# サブセッション（task-notification）の未承認設定編集は窓口報告案内の deny を返し、子セッションからの --chat-approved 偽造も拒否する
TP_SUB="$WORK/subsession.jsonl"
printf '{"type":"user","uuid":"u-sub-1","timestamp":"%s","origin":{"kind":"task-notification"},"clientPlatform":"claude_code_mcp_seed","message":{"role":"user","content":"task"}}\n' "$NOW_ISO" >"$TP_SUB"
sub_forged_rc=0
CLAUDE_TRANSCRIPT_PATH="$TP_SUB" python3 -B "$YT" approval grant --action config_edit --target "$WORK/cfg/config.json" --chat-approved --source "forged" >/dev/null 2>&1 || sub_forged_rc=$?
sub_deny_out="$(python3 -B "$YT" hook path-guard <<<"$(jq -nc --arg p "$WORK/cfg/config.json" --arg tp "$TP_SUB" --arg cw "$WORK/proj" '{tool_name:"Edit",cwd:$cw,transcript_path:$tp,tool_input:{file_path:$p}}')")"
check "サブセッションからの --chat-approved 偽造を拒否し、未承認 Edit には窓口 send_message 案内付き deny を返す" \
  "$([ "$sub_forged_rc" -ne 0 ] && echo blocked || echo leaked)|$(jq -r '[.hookSpecificOutput.permissionDecision, (.hookSpecificOutput.permissionDecisionReason | contains("send_message"))] | join("|")' <<<"$sub_deny_out")" \
  "blocked|deny|true"

mkdir -p "$WORK/CaseDir"
ln -s "$WORK/state/approvals/tok.json" "$WORK/CaseDir/tok.json" 2>/dev/null || true
if [ "$(stat -f '%i' "$WORK/CaseDir" 2>/dev/null || echo x)" = "$(stat -f '%i' "$WORK/casedir" 2>/dev/null || echo y)" ]; then
  case_upper="$(printf '%s' "$WORK/STATE/approvals/tok.json" | sed 's/state/STATE/')"
  check "大文字小文字混在パス（同一実体 inode）も deny する" \
    "$(run_pg Write "$(jq -nc --arg p "$WORK/state/../state/approvals/tok2.json" '{file_path:$p}')")" deny
fi
if [ -d "$WORK/state" ]; then
  upper_var="$(python3 -B -c "import os; p='$WORK/state/approvals/tok.json'; d=os.path.dirname(p); print(d.replace('/state/', '/STATE/') if os.path.exists(d.replace('/state/', '/STATE/')) else p)")"
  check "大文字小文字バリエーション（macOS等）でも保護対象を見逃さない" \
    "$(run_pg Edit "$(jq -nc --arg p "$upper_var" '{file_path:$p}')")" deny
fi

printf '{"boardUrl":"https://claude.ai/code/artifact/test"}\n' >"$WORK/custom-cfg.json"
out_custom_cfg="$(YOUR_TURN_CONFIG="$WORK/custom-cfg.json" run_pg Edit "$(jq -nc --arg p "$WORK/custom-cfg.json" '{file_path:$p}')")"
check "YOUR_TURN_CONFIG が YOUR_TURN_CONFIG_DIR 外を指していても deny で保護する" \
  "$out_custom_cfg" deny

check "Issue#143: item-snapshots.json への Write は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/item-snapshots.json" '{file_path:$p}')")" deny

check "Issue#143: .item-snapshots.* 一時ファイルへの Write は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/.item-snapshots.tmp" '{file_path:$p}')")" deny

pg_bad_rc="$(YOUR_TURN_STATE_DIR="$WORK/state" YOUR_TURN_CONFIG_DIR="$WORK/cfg" python3 -B "$YT" hook path-guard <<<"{" >/dev/null 2>&1; echo "$?")"
pg_empty_rc="$(YOUR_TURN_STATE_DIR="$WORK/state" YOUR_TURN_CONFIG_DIR="$WORK/cfg" python3 -B "$YT" hook path-guard </dev/null >/dev/null 2>&1; echo "$?")"
pg_arr_rc="$(YOUR_TURN_STATE_DIR="$WORK/state" YOUR_TURN_CONFIG_DIR="$WORK/cfg" python3 -B "$YT" hook path-guard <<<"[]" >/dev/null 2>&1; echo "$?")"
check "Issue#143: 不正 JSON・空入力・配列入力時は fail-closed（exit 1）になる" "${pg_bad_rc}|${pg_empty_rc}|${pg_arr_rc}" "1|1|1"

exit "$FAILED"
