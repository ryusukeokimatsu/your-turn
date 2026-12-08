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

# バイト列prefix不変性 + writes と再同期でも既存行は変更されず重複しない
cp "$jsonl" "$WORK/jsonl.before"
printf '{"pr-o-r-1":{"handled":true}}\n' >"$WORK/changes.json"
python3 -B "$YT" board writes --board "$WORK/board" --changes "$WORK/changes.json" >/dev/null
sync_second="$(python3 -B "$YT" retro sync-decisions --board "$WORK/board" | jq -r '.synced')"
byte_eq="$(python3 -B -c "b=open('$WORK/jsonl.before','rb').read(); a=open('$jsonl','rb').read(); print('ok' if a.startswith(b) and len(a)==len(b) else 'diff')")"
check "重複同期は追加 0 件かつ既存行バイト列を 1 バイトも変更しない" "$(wc -l <"$jsonl" | tr -d ' ')-${sync_second}-${byte_eq}" "2-0-ok"

# M7: board.py 直接実行と yt.py board の完全一致
direct_out="$(python3 -B "$ROOT/scripts/yt/board.py" pending --board "$WORK/board")"
check "scripts/yt/board.py 直接実行も yt.py board pending と同一出力・終了0になる" \
  "$([ "$direct_out" = "$pending_out" ] && echo match || echo diff)" "match"

# summary --json + --update-cursor 動作確認
sum_json="$(python3 -B "$YT" retro summary --json --update-cursor)"
check "retro summary が件数と採用率（1/2 = 50.0%）を正しく集計する" \
  "$(jq -r '[.total, .withRecommendation, .adopted, .rejected, .adoptionRate] | join("-")' <<<"$sum_json")" \
  "2-2-1-1-50.0"

cursor_val="$(jq -r '.last_retro_at' "$WORK/state/retro-state.json")"
check "--update-cursor が最新 repliedAt を retro-state.json に保存する" "$cursor_val" "2026-12-02T11:00:00Z"

# 2 回目カーソル基準の summary は 0 件、空サマリに --update-cursor しても cursor を未来へ進めない
sum_after="$(python3 -B "$YT" retro summary --json --update-cursor)"
cursor_after_empty="$(jq -r '.last_retro_at' "$WORK/state/retro-state.json")"
check "更新直後の cursor 基準 summary は 0 件を返し last_retro_at を保持する" \
  "$(jq -r '.total' <<<"$sum_after")-${cursor_after_empty}" "0-2026-12-02T11:00:00Z"

# M4: cursor より前の遅着・同一時刻の新規項目も summarized_keys により漏れなく拾う
cp "$jsonl" "$WORK/jsonl.pre_late"
cat >"$WORK/board/note-late.json" <<'EOF'
{
  "title": "Late Item",
  "column": "you",
  "ask": "反映しますか？",
  "choices": ["反映する", "待つ"],
  "detail": "おすすめ: 反映する\n根拠: doc チェック完了",
  "reply": "反映する",
  "repliedAt": "2026-12-01T08:00:00Z",
  "handledAt": ""
}
EOF
python3 -B "$YT" retro sync-decisions --board "$WORK/board" >/dev/null
byte_append_ok="$(python3 -B -c "b=open('$WORK/jsonl.pre_late','rb').read(); a=open('$jsonl','rb').read(); print('ok' if a.startswith(b) and len(a)>len(b) else 'diff')")"
sum_late="$(python3 -B "$YT" retro summary --json --update-cursor)"
check "遅着した過去日時の新規判断も追記バイト列不変を保ちつつサマリに拾われる" \
  "${byte_append_ok}-$(jq -r '[.total, .adopted, .adoptionRate] | join("-")' <<<"$sum_late")" \
  "ok-1-1-100.0"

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

# M4: save_retro_state はロック内で最新状態をマージし古い書き込み順序でもキー和集合と最大カーソルを失わない
merge_ok="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/state" <<'PY'
import sys
from yt import decisions

sdir = sys.argv[1]
decisions.save_retro_state("2026-12-05T00:00:00Z", summarized_keys=["k2\x002026-12-05T00:00:00Z"], out_dir=sdir)
decisions.save_retro_state("2026-12-04T00:00:00Z", summarized_keys=["k1\x002026-12-04T00:00:00Z"], out_dir=sdir)
st = decisions.load_retro_state(out_dir=sdir)
print(st["last_retro_at"] + "|" + str(all(k in st["summarized_keys"] for k in ("k1\x002026-12-04T00:00:00Z", "k2\x002026-12-05T00:00:00Z"))))
PY
)"
check "save_retro_state がロック内マージで最大カーソルとキー和集合を保持する" "$merge_ok" "2026-12-05T00:00:00Z|True"

# M6: UTC 基準比較（オフセット混在時も文字列順ではなく瞬間比較でカーソルとフィルタを扱う）
tz_res="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/tz-state" <<'PY'
import json, os, sys
from yt import decisions

tdir = sys.argv[1]
os.makedirs(tdir, exist_ok=True)
open(os.path.join(tdir, "decisions-2026-12.jsonl"), "w", encoding="utf-8").write(
    "\n".join([
        json.dumps({"id": "t1", "ask": "a", "reply": "r1", "recommended": "r1", "adopted": True, "repliedAt": "2026-12-09T01:00:00+09:00"}),
        json.dumps({"id": "t2", "ask": "b", "reply": "r2", "recommended": "r2", "adopted": False, "repliedAt": "2026-12-08T20:00:00Z"}),
    ]) + "\n"
)
decisions.save_retro_state("2026-12-09T01:00:00+09:00", out_dir=tdir)
decisions.save_retro_state("2026-12-08T20:00:00Z", out_dir=tdir)
st = decisions.load_retro_state(out_dir=tdir)

import io, contextlib
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    decisions.main_summary(["--since", "2026-12-08T18:00:00Z", "--state-dir", tdir, "--json"])
cnt = json.loads(buf.getvalue())["total"]
print(f"{st['last_retro_at']}|{cnt}")
PY
)"
check "M6: UTC 瞬間比較により +09:00 と Z の混在でもカーソル最大値と --since 境界を誤らない" "$tz_res" "2026-12-08T20:00:00Z|1"

# R5-RegM4: history-less board item compares repliedAt vs handledAt in UTC so recommendation is preserved
mkdir -p "$WORK/tz-collect-board" "$WORK/tz-collect-state"
cat >"$WORK/tz-collect-board/item-tz.json" <<'EOF'
{
  "title": "TZ Compare",
  "column": "you",
  "ask": "進めますか？",
  "choices": ["進める", "待つ"],
  "detail": "おすすめ: 進める\n根拠: doc OK",
  "reply": "進める",
  "repliedAt": "2026-12-08T20:00:00Z",
  "handledAt": "2026-12-09T01:00:00+09:00"
}
EOF
tz_collect_out="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/tz-collect-board" "$WORK/tz-collect-state" <<'PY'
import contextlib, io, json, sys
from yt import decisions, retro_collect

bdir, sdir = sys.argv[1], sys.argv[2]
rows = retro_collect.exported_replies(bdir)
decisions.sync_board_decisions([bdir], out_dir=sdir)
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    decisions.main_summary(["--state-dir", sdir, "--json"])
summary = json.loads(buf.getvalue())
print(f"{rows[0]['recommended']}|{summary['withRecommendation']}|{summary['adopted']}")
PY
)"
check "R5-RegM4: 履歴なし項目でも repliedAt > handledAt を UTC 比較しおすすめと adoptionRate 母数を落とさない" \
  "$tz_collect_out" "進める|1|1"

exit "$FAILED"
