#!/bin/bash
# 手元に置いたボードの正本の読み書き（scripts/yt/board_store.py・board export / board apply）のテスト。
#   bash tests/yt-board-store.test.sh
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
mkdir -p "$WORK/state" "$WORK/bg-state" "$WORK/cfg"

FAILED=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

STORE="$WORK/store"
yt() { python3 -B "$YT" "$@"; }
# 書き出し → 変更の組み立て → 正本への書き込み、を 1 回行う。終了コードを返す
write_changes() { # write_changes <書き出し先> <変更 JSON の文字列>
  local snap="$1" rc=0
  printf '%s' "$2" >"$snap.changes.json"
  yt board writes --board "$snap" --changes "$snap.changes.json" >"$snap.writes.json" 2>"$snap.writes.err" || return 90
  yt board apply --store "$STORE" --writes "$snap.writes.json" 2>"$snap.apply.err" || rc=$?
  return "$rc"
}
item() { jq -c "${2:-.}" "$STORE/items/$1.json"; }

# --- 空の置き場に新しい項目を書く ---
yt board export --store "$STORE" --out "$WORK/s1" >/dev/null 2>&1
write_changes "$WORK/s1" '{"note-a": {"ask": "A を進める？", "choices": ["はい", "いいえ"], "detail": "本文 A", "stopReason": "policy"}}'
check "新しい項目を正本に書ける" "$?" "0"
check "新しい項目に項番を振り、TODO に置く" "$(item note-a '[.no, .column, .ask]')" '[1,"you","A を進める？"]'
check "振った最後の項番を _seq に残す" "$(item _seq '.lastNo')" "1"

# --- 書き出しは read_db の書き出しと同じ形で、前の書き出しの項目を残さない ---
mkdir -p "$WORK/s2/items" && echo '{}' >"$WORK/s2/items/gone.json"
out_path="$(yt board export --store "$STORE" --out "$WORK/s2" 2>/dev/null)"
check "書き出したフォルダのパスを出す" "$out_path" "$WORK/s2"
check "書き出しは <フォルダ>/items/<ID>.json に置き、前の書き出しの項目を消す" "$(ls "$WORK/s2/items" | tr '\n' ' ')" "_seq.json note-a.json "
check "書き出しを board waiting がそのまま読める" "$(yt board waiting --board "$WORK/s2" >/dev/null 2>&1; echo $?)" "0"

# --- 人の返事の欄は書けない。止めたときは 1 件も書かない ---
before="$(cat "$STORE/items/note-a.json")"
printf '%s' '[{"op":"update","collection":"items","doc_id":"note-a","data":{"reply":"はい","repliedAt":"2026-01-01T00:00:00Z"}},{"op":"set","collection":"items","doc_id":"note-z","data":{"ask":"z","column":"you","handledAt":""}}]' >"$WORK/bad-reply.json"
yt board apply --store "$STORE" --writes "$WORK/bad-reply.json" >/dev/null 2>"$WORK/bad-reply.err"
check "返事の欄を書く writes を止める" "$?" "1"
check "止めた理由に返事の欄と書く" "$(grep -c '返事の欄' "$WORK/bad-reply.err")" "1"
check "止めたときは同じ writes のほかの項目も書かない" "$([ -e "$STORE/items/note-z.json" ] && echo written || echo none)" "none"
check "止めたときは既存の項目を変えない" "$(cat "$STORE/items/note-a.json")" "$before"
check "止めた理由を board-guard の名前で停止ログに残す" "$(jq -r '.hook + " " + .decision' "$STOP_LOG_FILE" | tail -1)" "your-turn:board-guard deny"

# --- フックが止める書き込み（待ち先の無い WAITING）も止める ---
printf '%s' '[{"op":"set","collection":"items","doc_id":"note-w","data":{"ask":"w","column":"waiting","waitFor":"そのうち","handledAt":""}}]' >"$WORK/bad-wait.json"
yt board apply --store "$STORE" --writes "$WORK/bad-wait.json" >/dev/null 2>"$WORK/bad-wait.err"
check "待ち先の無い WAITING を止める" "$?:$([ -e "$STORE/items/note-w.json" ] && echo written || echo none)" "1:none"

# --- 書き出しのあとに届いた返事は、未処理のまま残る ---
jq '. + {reply: "はい", repliedAt: "2026-01-01T00:00:00Z", replies: [{reply: "はい", repliedAt: "2026-01-01T00:00:00Z"}]}' "$STORE/items/note-a.json" >"$WORK/t.json" && mv "$WORK/t.json" "$STORE/items/note-a.json"
yt board export --store "$STORE" --out "$WORK/s3" >/dev/null 2>&1
# 窓口が返事 A を進めているあいだに、人が返事 B を保存する
jq '. + {reply: "いいえ", repliedAt: "2026-01-02T00:00:00Z", replies: (.replies + [{reply: "いいえ", repliedAt: "2026-01-02T00:00:00Z"}])}' "$STORE/items/note-a.json" >"$WORK/t.json" && mv "$WORK/t.json" "$STORE/items/note-a.json"
write_changes "$WORK/s3" '{"note-a": {"handled": true}}'
check "読んだ返事までを処理済みにする書き込みは通る" "$?" "0"
check "処理済みは読んだ返事までで、あとから届いた返事は未処理で残る" "$(item note-a '[.handledAt, .repliedAt, .reply]')" '["2026-01-01T00:00:00Z","2026-01-02T00:00:00Z","いいえ"]'
yt board export --store "$STORE" --out "$WORK/s4" >/dev/null 2>&1
check "あとから届いた返事が、次の pending に出る" "$(yt board pending --board "$WORK/s4" --plan 2>/dev/null | jq -r '[.items[] | select(.id == "note-a") | .replies[].reply] | join(",")')" "いいえ"

# --- 2 つの書き出しから同時に項目を足しても、項番が重ならない ---
yt board export --store "$STORE" --out "$WORK/p1" >/dev/null 2>&1
yt board export --store "$STORE" --out "$WORK/p2" >/dev/null 2>&1
write_changes "$WORK/p1" '{"note-b": {"ask": "B", "choices": ["はい"], "detail": "本文 B"}}'
rc1=$?
write_changes "$WORK/p2" '{"note-c": {"ask": "C", "choices": ["はい"], "detail": "本文 C"}}'
rc2=$?
check "先の書き込みは通り、同じ項番を振った後の書き込みは止まる" "$rc1:$rc2:$([ -e "$STORE/items/note-c.json" ] && echo written || echo none)" "0:1:none"
yt board export --store "$STORE" --out "$WORK/p3" >/dev/null 2>&1
write_changes "$WORK/p3" '{"note-c": {"ask": "C", "choices": ["はい"], "detail": "本文 C"}}'
check "書き出し直すと、次の項番で書ける" "$?:$(item note-b '.no'):$(item note-c '.no'):$(item _seq '.lastNo')" "0:2:3:3"

# --- 書き出しのあとに届いた返事を、聞き直しで上書きしない ---
jq '. + {reply: "はい", repliedAt: "2026-01-03T00:00:00Z", replies: [{reply: "はい", repliedAt: "2026-01-03T00:00:00Z"}]}' "$STORE/items/note-c.json" >"$WORK/t.json" && mv "$WORK/t.json" "$STORE/items/note-c.json"
write_changes "$WORK/p3" '{"note-c": {"ask": "聞き直す", "choices": ["はい"], "detail": "新しい本文"}}'
check "書き出しのあとに返事が届いた項目の聞き直しを止める" "$?:$(item note-c '.ask')" '1:"C"'

# --- 返事 1 回分のロック（mark-sent）を書ける ---
yt board mark-sent --board "$WORK/p3" >"$WORK/sent.json" 2>/dev/null
yt board apply --store "$STORE" --writes "$WORK/sent.json" 2>/dev/null
check "mark-sent の writes を書ける" "$?:$(item note-a '.sentRepliedAt')" '0:"2026-01-02T00:00:00Z"'

# --- 退避: archive へ書いてから items を消す。書き出しに退避した項目は出ない ---
yt board export --store "$STORE" --out "$WORK/d1" >/dev/null 2>&1
write_changes "$WORK/d1" '{"note-b": {"column": "done", "detail": ""}}'
printf '%s' '[{"op":"set","collection":"archive","doc_id":"note-b","data":{"ask":"B","column":"done"}},{"op":"delete","collection":"items","doc_id":"note-b"}]' >"$WORK/arch.json"
yt board apply --store "$STORE" --writes "$WORK/arch.json" 2>/dev/null
check "退避の writes を書ける" "$?:$([ -e "$STORE/archive/note-b.json" ] && echo archived):$([ -e "$STORE/items/note-b.json" ] && echo left || echo removed)" "0:archived:removed"
yt board export --store "$STORE" --out "$WORK/d2" >/dev/null 2>&1
check "items の書き出しに、退避した項目は出ない" "$(ls "$WORK/d2/items" | tr '\n' ' ')" "_seq.json note-a.json note-c.json "
yt board export --store "$STORE" --collection archive --out "$WORK/d2" >/dev/null 2>&1
check "archive は別の collection として書き出す" "$(ls "$WORK/d2/archive" | tr '\n' ' ')" "note-b.json "

# --- 書き出しのあとに消えた項目への update を止める ---
printf '%s' '[{"op":"update","collection":"items","doc_id":"note-b","data":{"rank":1}}]' >"$WORK/gone.json"
yt board apply --store "$STORE" --writes "$WORK/gone.json" >/dev/null 2>"$WORK/gone.err"
check "正本に無い項目への update を止める" "$?:$(grep -c '正本に無い項目' "$WORK/gone.err")" "1:1"

# --- DONE でない項目の削除と、置き場の外を指す ID を止める ---
printf '%s' '[{"op":"delete","collection":"items","doc_id":"note-a"}]' >"$WORK/del.json"
yt board apply --store "$STORE" --writes "$WORK/del.json" >/dev/null 2>&1
check "DONE でない項目の削除を止める" "$?:$([ -e "$STORE/items/note-a.json" ] && echo left)" "1:left"
printf '%s' '[{"op":"set","collection":"items","doc_id":"../escape","data":{"ask":"x"}}]' >"$WORK/esc.json"
yt board apply --store "$STORE" --writes "$WORK/esc.json" >/dev/null 2>&1
check "置き場の外を指す項目の ID を止める" "$?:$([ -e "$STORE/escape.json" ] && echo written || echo none)" "1:none"

exit "$FAILED"
