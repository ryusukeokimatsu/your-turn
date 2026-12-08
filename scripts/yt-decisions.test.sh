#!/bin/bash
# yt retro sync-decisions / summary と board pending|writes 自動同期のテスト。
#   bash scripts/yt-decisions.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT

export YOUR_TURN_STATE_DIR="$WORK/state"
mkdir -p "$WORK/state" "$WORK/board"

FAILED=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

cat >"$WORK/board/pr-o-r-1.json" <<'EOF'
{
  "title": "PR 1",
  "column": "you",
  "ask": "マージしますか？",
  "choices": ["マージする", "保留する"],
  "detail": "おすすめ: マージする\n根拠: PR #1 CI 緑",
  "reply": "マージする",
  "replyNote": "",
  "repliedAt": "2026-12-01T10:00:00Z",
  "handledAt": ""
}
EOF
cat >"$WORK/board/pr-o-r-2.json" <<'EOF'
{
  "title": "PR 2",
  "column": "you",
  "ask": "進めますか？",
  "choices": ["進める", "差し戻す"],
  "detail": "おすすめ: 進める\n根拠: PR #2 確認済み",
  "reply": "差し戻す",
  "replyNote": "条件見直し",
  "repliedAt": "2026-12-02T11:00:00Z",
  "handledAt": ""
}
EOF
cat >"$WORK/board/done-3.json" <<'EOF'
{
  "title": "Done 3",
  "column": "done",
  "reply": "済んだ",
  "repliedAt": "2026-12-02T12:00:00Z",
  "handledAt": "2026-12-02T12:00:00Z"
}
EOF
cat >"$WORK/board/done-4.json" <<'EOF'
{
  "title": "Done 4",
  "column": "done",
  "reply": "Already done",
  "repliedAt": "2026-12-02T13:00:00Z",
  "handledAt": "2026-12-02T13:00:00Z"
}
EOF

# board pending で自動同期（stdout を汚さない・Already done / 済んだ 除外・重複なし）
pending_out="$(python3 -B "$YT" board pending --board "$WORK/board")"
jsonl="$WORK/state/decisions-2026-12.jsonl"
line_cnt="$(wc -l <"$jsonl" | tr -d ' ')"
check "board pending が 2 件を decisions JSONL へ自動同期し、済んだ/Already done を除外する" "$line_cnt" "2"
check "board pending の標準出力は元のタブ区切り行だけを保つ" "$(printf '%s\n' "$pending_out" | wc -l | tr -d ' ')" "2"

# writes と再同期でも既存行は上書きされず重複しない
printf '{"pr-o-r-1":{"handled":true}}\n' >"$WORK/changes.json"
python3 -B "$YT" board writes --board "$WORK/board" --changes "$WORK/changes.json" >/dev/null
sync_second="$(python3 -B "$YT" retro sync-decisions --board "$WORK/board" | jq -r '.synced')"
check "重複同期は追加 0 件で不変追記を保つ" "$(wc -l <"$jsonl" | tr -d ' ')-${sync_second}" "2-0"

# summary --json + --update-cursor 動作確認
sum_json="$(python3 -B "$YT" retro summary --json --update-cursor)"
check "retro summary が件数と採用率（1/2 = 50.0%）を正しく集計する" \
  "$(jq -r '[.total, .withRecommendation, .adopted, .rejected, .adoptionRate] | join("-")' <<<"$sum_json")" \
  "2-2-1-1-50.0"

cursor_val="$(jq -r '.last_retro_at' "$WORK/state/retro-state.json")"
check "--update-cursor が最新 repliedAt を retro-state.json に保存する" "$cursor_val" "2026-12-02T11:00:00Z"

# 2 回目カーソル基準の summary は 0 件、新規項目追加後は 1 件のみ拾う
sum_after="$(python3 -B "$YT" retro summary --json)"
check "更新直後の cursor 基準 summary は 0 件を返す" "$(jq -r '.total' <<<"$sum_after")" "0"

cat >"$WORK/board/note-5.json" <<'EOF'
{
  "title": "Note 5",
  "column": "you",
  "ask": "公開しますか？",
  "choices": ["公開する", "待つ"],
  "detail": "おすすめ: 公開する\n根拠: doc チェック完了",
  "reply": "公開する",
  "repliedAt": "2026-12-03T09:00:00Z",
  "handledAt": ""
}
EOF
python3 -B "$YT" retro sync-decisions --board "$WORK/board" >/dev/null
sum_new="$(python3 -B "$YT" retro summary --json)"
check "新着追加後の cursor 基準 summary は追加分 1 件だけを集計する" \
  "$(jq -r '[.total, .adopted, .adoptionRate] | join("-")' <<<"$sum_new")" \
  "1-1-100.0"

exit "$FAILED"
