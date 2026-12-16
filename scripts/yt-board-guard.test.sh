#!/bin/bash
#
# yt hook board-guard のテスト。フックに渡る JSON を流し、止めるかを確かめる。
#   bash scripts/yt-board-guard.test.sh
#   LC_ALL=en_US.UTF-8 TEST_BASH=/bin/bash /bin/bash scripts/yt-board-guard.test.sh   # macOS 標準の bash 3.2 で
set -u
unset CDPATH

YT="$(cd "$(dirname "$0")" && pwd)/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export STOP_LOG_FILE="$WORK/stop-log.jsonl"  # フックが止めた記録を実際の置き場へ書かない
export BOARD_GUARD_STATE_DIR="$WORK/state"
export YOUR_TURN_STATE_DIR="$WORK/yt-state"
export YOUR_TURN_APPROVAL_DIR="$WORK/yt-approvals"
unset BOARD_GUARD_BOARD_ID
unset BOARD_GUARD_CLAUDE_MD
export YOUR_TURN_CONFIG="$WORK/config.json"
FAILED=0
BOARD="https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"
jq -nc --arg u "$BOARD" '{boardUrl: $u, packs: {pair: true}}' >"$YOUR_TURN_CONFIG"
PAST="2020-01-01T00:00:00.000Z"
FUTURE="2999-01-01T00:00:00Z"

run() {
  local out rc=0
  out="$(python3 -B "$YT" hook board-guard <<<"$1")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf '{"hookSpecificOutput":{"permissionDecision":"exit:%s"}}\n' "$rc"
    return "$rc"
  fi
  printf '%s' "$out"
}
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want: $3"; echo "  got:  $2"; FAILED=1; fi
}
decision() {
  if [ -z "$1" ]; then
    echo "none"
    return 0
  fi
  local d
  if ! jq -se 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1 <<<"$1"; then
    echo "bad-json:$1"
    return 0
  fi
  if ! d="$(jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null <<<"$1")"; then
    echo "bad-json:$1"
    return 0
  fi
  echo "${d:-none}"
}
# $1: セッション, $2: tool_input の JSON
call() { jq -nc --arg s "$1" --argjson t "$2" '{session_id: $s, tool_name: "Artifact", tool_input: $t}'; }
one() { jq -nc --arg u "${3:-$BOARD}" --argjson d "$2" --arg op "$1" '{action: "write_db", url: $u, db_op: $op, collection: "items", doc_id: "x", data: $d}'; }

# bash 3.2 は、入れ子の $( ) の中の "{...}" を中括弧の展開で崩すので、JSON は先に変数に入れる
D_ASK='{"ask":"a"}'
D_ASK_OK="{\"ask\":\"a\",\"rank\":1,\"rankReason\":\"r\",\"handledAt\":\"$PAST\",\"updatedAt\":\"$PAST\"}"
D_COL_EMPTY='{"column":"you","handledAt":""}'
D_DETAIL="{\"detail\":\"d\",\"updatedAt\":\"$PAST\"}"
D_FUT_UPD="{\"detail\":\"d\",\"updatedAt\":\"$FUTURE\"}"
D_FUT_HND="{\"handledAt\":\"$FUTURE\"}"
T_OTHER="$(one update "$D_ASK" https://claude.ai/code/artifact/other)"
T_READ="$(jq -nc --arg u "$BOARD" '{action: "read_db", url: $u}')"
T_DELETE="$(jq -nc --arg u "$BOARD" '{action: "write_db", url: $u, db_op: "delete", collection: "items", doc_id: "x"}')"
T_ARCHIVE="$(jq -nc --arg u "$BOARD" '{action: "write_db", url: $u, db_op: "set", collection: "archive", doc_id: "x", data: {ask: "a"}}')"
T_ASK="$(one update "$D_ASK")"

check "ボードでない Artifact は見ない" "$(decision "$(run "$(call s1 "$T_OTHER")")")" none
check "write_db でない操作は見ない" "$(decision "$(run "$(call s1 "$T_READ")")")" none
check "handledAt を入れて ask を変えれば通す" "$(decision "$(run "$(call s1 "$(one set "$D_ASK_OK")")")")" none
check "handledAt を空で入れても通す" "$(decision "$(run "$(call s1 "$(one update "$D_COL_EMPTY")")")")" none
check "ask・column・choices を変えない書き込みは通す" "$(decision "$(run "$(call s1 "$(one update "$D_DETAIL")")")")" none
check "削除は見ない" "$(decision "$(run "$(call s1 "$T_DELETE")")")" none
check "ほかの collection は見ない" "$(decision "$(run "$(call s1 "$T_ARCHIVE")")")" none

check "ask を変えて handledAt が無ければ止める" "$(decision "$(run "$(call s2 "$T_ASK")")")" deny
check "同じ書き込みの 2 回目は通す" "$(decision "$(run "$(call s2 "$T_ASK")")")" none
check "先の updatedAt を止める" "$(decision "$(run "$(call s3 "$(one update "$D_FUT_UPD")")")")" deny
check "先の updatedAt は再送しても止め続ける" "$(decision "$(run "$(call s3 "$(one update "$D_FUT_UPD")")")")" deny
check "先の handledAt を止める" "$(decision "$(run "$(call s3 "$(one update "$D_FUT_HND")")")")" deny

batch="$(jq -nc --arg u "$BOARD" '{action: "write_db", url: $u, db_op: "batch", writes: [
  {op: "update", collection: "items", doc_id: "ok", data: {detail: "d"}},
  {op: "update", collection: "items", doc_id: "ng", data: {column: "done"}}]}')"
out="$(run "$(call s4 "$batch")")"
check "batch の中の 1 件でも止める" "$(decision "$out")" deny
check "止めた項目の ID を理由に書く" "$(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out" | grep -c '^- ng:')" 1

for field in reply replyNote repliedAt replies userAfter userMovedAt; do
  data="$(jq -nc --arg key "$field" '{($key): null}')"
  request="$(call s11 "$(one update "$data")")"
  check "$field を書くと止める" "$(decision "$(run "$request")")" deny
  check "$field のある同じ書き込みを再送しても止める" "$(decision "$(run "$request")")" deny
done
D_REPLIES='{"replies":[]}'
check "返事の履歴を書く set も止める" "$(decision "$(run "$(call s11 "$(one set "$D_REPLIES")")")")" deny

# 待ちの項目の waitFor に、読み直せる対象（URL、Issue の ID、セッションの ID、日付）があるか
D_W_VAGUE="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"1 件の試しの結果\"}"
D_W_MTG="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"次の開発フロー改善の MTG\"}"
D_W_NONE="{\"column\":\"waiting\",\"handledAt\":\"\"}"
D_W_ONLY='{"waitFor":"レビュー待ち"}'
D_W_PR="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"https://github.com/o/r/pull/17 が approve される\"}"
D_W_ISSUE="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"ABC-123 が Done になる\"}"
D_W_GH_ISSUE="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"owner/repo#42 が close される\"}"
D_W_BAD_DOT="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"./README.md#2 を直す\"}"
D_W_BAD_PATH="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"docs/setup/file.md#12 を読む\"}"
D_W_BAD_TAIL="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"owner/repo#42abc を待つ\"}"
D_W_SESSION="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"session_01ABCdef の報告\"}"
D_W_DATE="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"2026-12-05 の MTG で決まる\"}"
D_W_TODO="{\"column\":\"you\",\"handledAt\":\"\",\"waitFor\":\"\"}"
check "待ち: 対象の無い waitFor を止める" "$(decision "$(run "$(call s12 "$(one update "$D_W_VAGUE")")")")" deny
check "待ち: 日付の無い会議の waitFor を止める" "$(decision "$(run "$(call s12 "$(one update "$D_W_MTG")")")")" deny
check "待ち: waitFor の無い待ちを止める" "$(decision "$(run "$(call s12 "$(one set "$D_W_NONE")")")")" deny
check "待ち: column を書かずに waitFor だけ書くときも見る" "$(decision "$(run "$(call s12 "$(one update "$D_W_ONLY")")")")" deny
D_W_EMPTY='{"waitFor":""}'
check "待ち: column を書かずに waitFor を空にする書き込みも止める" "$(decision "$(run "$(call s13 "$(one update "$D_W_EMPTY")")")")" deny
check "待ち: PR の URL があれば通す" "$(decision "$(run "$(call s12 "$(one update "$D_W_PR")")")")" none
check "待ち: Issue の ID があれば通す" "$(decision "$(run "$(call s12 "$(one update "$D_W_ISSUE")")")")" none
check "待ち: GitHub Issue（owner/repo#番号）があれば通す" "$(decision "$(run "$(call s12 "$(one update "$D_W_GH_ISSUE")")")")" none
check "待ち: 相対パス（./README.md#2）は対象として通さない" "$(decision "$(run "$(call s12 "$(one update "$D_W_BAD_DOT")")")")" deny
check "待ち: 複数階層のパス（docs/setup/file.md#12）は対象として通さない" "$(decision "$(run "$(call s12 "$(one update "$D_W_BAD_PATH")")")")" deny
check "待ち: 番号の後ろに英字が続く形（owner/repo#42abc）は通さない" "$(decision "$(run "$(call s12 "$(one update "$D_W_BAD_TAIL")")")")" deny
check "待ち: セッションの ID があれば通す" "$(decision "$(run "$(call s12 "$(one update "$D_W_SESSION")")")")" none
check "待ち: 日付があれば通す" "$(decision "$(run "$(call s12 "$(one update "$D_W_DATE")")")")" none
check "待ち: 待ちでない項目は見ない" "$(decision "$(run "$(call s12 "$(one update "$D_W_TODO")")")")" none
D_W_USER_NO_LINK="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"ユーザーが ABC-123 を確認して答えたら進む\"}"
D_W_USER_FROM_NO_LINK="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"2026-12-10 までユーザーからの返事待ち\"}"
D_W_USER_LINKED="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"issue-ABC-123（ユーザーの判断待ち）が終わったら着手\"}"
D_W_USER_PR_ID="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"ユーザーの判断は pr-acme-app-42 の回答待ち\"}"
D_W_USER_CHAT_JA="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"ユーザーの判断は chat-公開可否 の返事待ち\"}"
D_W_USER_RESEARCH="{\"column\":\"waiting\",\"handledAt\":\"\",\"waitFor\":\"2026-12-09 のユーザー調査で調査会社が結果を納品したら進む\"}"
check "待ち: ユーザー自身を待つのに TODO 項目 ID が無い waitFor を止める" "$(decision "$(run "$(call s12 "$(one update "$D_W_USER_NO_LINK")")")")" deny
check "待ち: ユーザーからの返事待ちも TODO 項目 ID が無ければ止める" "$(decision "$(run "$(call s12 "$(one update "$D_W_USER_FROM_NO_LINK")")")")" deny
check "待ち: ユーザー自身を待つが TODO 項目 ID（issue-...）が紐づいていれば通す" "$(decision "$(run "$(call s12 "$(one update "$D_W_USER_LINKED")")")")" none
check "待ち: ユーザー自身を待つが TODO 項目 ID（pr-...）が紐づいていれば通す" "$(decision "$(run "$(call s12 "$(one update "$D_W_USER_PR_ID")")")")" none
check "待ち: ユーザー自身を待つが日本語 TODO ID（chat-公開可否）が紐づいていれば通す" "$(decision "$(run "$(call s12 "$(one update "$D_W_USER_CHAT_JA")")")")" none
check "待ち: ユーザー調査など外部待ちの複合語は誤遮断しない" "$(decision "$(run "$(call s12 "$(one update "$D_W_USER_RESEARCH")")")")" none
D_W_KEEP="{\"column\":\"waiting\",\"handledAt\":\"\",\"ask\":\"CI 待ち\"}"
check "待ち: waitFor を書かない update は、今の waitFor を残すので通す" "$(decision "$(run "$(call s12 "$(one update "$D_W_KEEP")")")")" none
check "待ち: 同じ書き込みの 2 回目は通す" "$(decision "$(run "$(call s12 "$(one update "$D_W_VAGUE")")")")" none

echo '{"choices":["a"]}' >"$WORK/doc.json"
check "file_path の中身も見る" "$(decision "$(run "$(call s5 "$(jq -nc --arg u "$BOARD" --arg f "$WORK/doc.json" '{action: "write_db", url: $u, db_op: "update", collection: "items", doc_id: "x", file_path: $f}')")")")" deny

# --- おすすめの根拠（TODO でおすすめを出すときは、読んだ原典か links が要る）
D_REC_NG='{"column":"you","handledAt":"","detail":"おすすめ: マージする"}'
D_REC_SRC='{"column":"you","handledAt":"","detail":"おすすめ: マージする\n読んだもの: PR #3 の CI と差分"}'
D_REC_LNK='{"column":"you","handledAt":"","detail":"おすすめ: マージする","links":[{"label":"PR","url":"https://github.com/o/r/pull/3"}]}'
D_REC_EN_NG='{"handledAt":"","detail":"Recommended: Review resource usage"}'
D_REC_EN_EMPTY=$'{"handledAt":"","detail":"Recommended: Merge now\\nSources:\\nRisk: cost"}'
D_REC_BAD_LNK='{"handledAt":"","detail":"おすすめ: マージする","links":[""]}'
D_REC_EN_OK='{"handledAt":"","detail":"Recommended: Merge now\nSources: PR #3"}'
D_REC_WAIT='{"column":"waiting","handledAt":"","waitFor":"owner/repo#3","detail":"おすすめ: マージする"}'
check "おすすめ: 原典も links も無い TODO を止める" "$(decision "$(run "$(call s14 "$(one update "$D_REC_NG")")")")" deny
check "おすすめ: 原典の無い TODO は再送しても止め続ける" "$(decision "$(run "$(call s14 "$(one update "$D_REC_NG")")")")" deny
D_POST_NOPATH='{"column":"you","handledAt":"","ask":"PR にレビューを投稿してよいか","detail":"/tmp/draft.md"}'
D_POST_FULL='{"column":"you","handledAt":"","ask":"PR にレビューを投稿してよいか","detail":"LGTM です！CI 通過を確認しました。"}'
check "投稿承認項目で detail がファイルパスだけなら止める" "$(decision "$(run "$(call s14 "$(one update "$D_POST_NOPATH")")")")" deny
check "投稿承認項目で detail がファイルパスだけなら再送しても止め続ける" "$(decision "$(run "$(call s14 "$(one update "$D_POST_NOPATH")")")")" deny
D_POST_NODETAIL='{"column":"you","rank":1,"rankReason":"r","handledAt":"","ask":"PR にレビューを投稿してよいか"}'
D_POST_LBLPATH='{"column":"you","rank":1,"rankReason":"r","handledAt":"","ask":"Slack に送信してよいか","detail":"下書きファイル: /tmp/draft.md"}'
D_BOT_OK='{"column":"you","handledAt":"","ask":"bot のコメントに対応してよいか"}'
D_REC_EMPTY_WAIT='{"column":"you","waitFor":"","handledAt":"","detail":"おすすめ: マージする"}'
D_FUT_OFFSET='{"detail":"d","updatedAt":"2999-01-01T00:00:00+09:00"}'
check "投稿承認項目で detail キー自体を省略しても止める" "$(decision "$(run "$(call s14 "$(one set "$D_POST_NODETAIL")")")")" deny
check "投稿承認項目でラベル付きパスのみの detail も止める" "$(decision "$(run "$(call s14 "$(one set "$D_POST_LBLPATH")")")")" deny
check "bot のコメント対応確認（外部投稿承認ではない）は detail 無しでも止めない" "$(decision "$(run "$(call s14 "$(one update "$D_BOT_OK")")")")" none
check "waitFor 空文字付きの TODO でも原典なきおすすめを止める" "$(decision "$(run "$(call s14 "$(one update "$D_REC_EMPTY_WAIT")")")")" deny
check "+09:00 オフセット付きの未来時刻もクラッシュせず止める" "$(decision "$(run "$(call s14 "$(one update "$D_FUT_OFFSET")")")")" deny
batch_offset="$(jq -nc --arg u "$BOARD" '{action: "write_db", url: $u, db_op: "batch", writes: [
  {op: "update", collection: "items", doc_id: "tz", data: {detail: "ok", updatedAt: "2020-01-01T09:00:00+09:00"}},
  {op: "update", collection: "items", doc_id: "badrec", data: {column: "you", handledAt: "", detail: "おすすめ: 進める"}}]}')"
check "batch 内に +09:00 日時があっても他項目の原典なきおすすめを止められる" "$(decision "$(run "$(call s14 "$batch_offset")")")" deny
check "投稿承認項目で detail に投稿文面があれば通す" "$(decision "$(run "$(call s14 "$(one update "$D_POST_FULL")")")")" none
check "おすすめ: detail に読んだものと具体的根拠があれば通す" "$(decision "$(run "$(call s14 "$(one update "$D_REC_SRC")")")")" none
check "おすすめ: links だけで detail に根拠が無い TODO は止める（URL アリバイ防止）" "$(decision "$(run "$(call s14 "$(one update "$D_REC_LNK")")")")" deny
D_REC_LNK_EV='{"column":"you","handledAt":"","detail":"おすすめ: マージする\n根拠: PR #3 の CI 4件緑・diff 確認済み","links":[{"label":"PR","url":"https://github.com/o/r/pull/3"}]}'
check "おすすめ: links と detail 内の具体的根拠の両方があれば通す" "$(decision "$(run "$(call s14 "$(one update "$D_REC_LNK_EV")")")")" none
D_REC_VAGUE_SRC='{"column":"you","handledAt":"","detail":"おすすめ: マージする\n読んだもの: 資料"}'
check "おすすめ: 読んだもの欄だけで具体的根拠が無い TODO は止める" "$(decision "$(run "$(call s14 "$(one update "$D_REC_VAGUE_SRC")")")")" deny
D_REC_EV_ONLY='{"column":"you","handledAt":"","detail":"おすすめ: マージする\nEvidence: x"}'
check "おすすめ: Evidence だけで原典が無い TODO は止める（1トークン二役防止）" "$(decision "$(run "$(call s14 "$(one update "$D_REC_EV_ONLY")")")")" deny
D_REC_URL_ONLY_IN_SRC='{"column":"you","handledAt":"","detail":"おすすめ: マージする\n読んだもの: https://github.com/o/r/pull/3"}'
check "おすすめ: 読んだもの欄の URL だけで具体根拠が無い TODO は止める" "$(decision "$(run "$(call s14 "$(one update "$D_REC_URL_ONLY_IN_SRC")")")")" deny
D_REC_MD_BOLD='{"column":"you","handledAt":"","detail":"- **おすすめ**: マージする"}'
check "おすすめ: Markdown 箇条書き太字の見出しでも根拠が無ければ止める" "$(decision "$(run "$(call s14 "$(one update "$D_REC_MD_BOLD")")")")" deny
D_REC_ATX='{"column":"you","handledAt":"","detail":"## おすすめ: マージする"}'
check "おすすめ: ATX 見出し ## おすすめ でも根拠が無ければ止める" "$(decision "$(run "$(call s14 "$(one update "$D_REC_ATX")")")")" deny
D_REC_URL_FRAG='{"column":"you","handledAt":"","detail":"おすすめ: マージする\n読んだもの: https://github.com/o/r/blob/main/a.py#L10"}'
check "おすすめ: 行番号フラグメント付き URL のみの読んだもの欄は根拠無しで止める" "$(decision "$(run "$(call s14 "$(one update "$D_REC_URL_FRAG")")")")" deny
D_REC_LNK_URL_EV='{"column":"you","handledAt":"","detail":"おすすめ: マージする\n根拠: https://github.com/o/r/pull/3","links":[{"label":"PR","url":"https://github.com/o/r/pull/3"}]}'
check "おすすめ: links + URL だけの根拠欄は止める" "$(decision "$(run "$(call s14 "$(one update "$D_REC_LNK_URL_EV")")")")" deny
check "おすすめ: 英語見出しで本文の resource には誤一致せず止める" "$(decision "$(run "$(call s15 "$(one update "$D_REC_EN_NG")")")")" deny
D_REC_ANGLE_URL='{"column":"you","handledAt":"","detail":"おすすめ: マージする\n読んだもの: <https://example.com/a.py:12>\n根拠: <https://example.com/a.py:12>"}'
check "M3: 山括弧付き URL <https://.../a.py:12> の残留文字列で根拠偽装を通さない" "$(decision "$(run "$(call s14 "$(one update "$D_REC_ANGLE_URL")")")")" deny
D_REC_ATX_NL='{"column":"you","handledAt":"","detail":"## おすすめ\n承認する"}'
check "M2: 見出し ## おすすめ の次行おすすめも根拠必須で止める" "$(decision "$(run "$(call s14 "$(one update "$D_REC_ATX_NL")")")")" deny
D_REC_NUM='{"column":"you","handledAt":"","detail":"1. **おすすめ**: 承認する"}'
check "M2: 番号付き太字見出し 1. **おすすめ** も根拠必須で止める" "$(decision "$(run "$(call s14 "$(one update "$D_REC_NUM")")")")" deny
rc_parity="$(PYTHONPATH="$(dirname "$YT")" python3 -B - <<'PY'
from yt.retro_collect import recommended
a = recommended("1. *おすすめ*: 案B\n", ["案A", "案B"])
b = recommended("## おすすめ\n案B\n", ["案A", "案B"])
c = recommended("Recommended:\nOption A", ["Option A", "Option B"])
d = recommended("## **おすすめ**\n案B\n", ["案A", "案B"])
e = recommended("1. **おすすめ**\n案B\n", ["案A", "案B"])
f = recommended("***おすすめ***\n案B\n", ["案A", "案B"])
g = recommended("おすすめ\n案B\n", ["案A", "案B"])
print(f"{a}|{b}|{c}|{d}|{e}|{f}|{g}")
PY
)"
check "M2: retro_collect.recommended が番号付き・見出し・太字斜体・次行パターンでも board_guard と整合する" "$rc_parity" "案B|案B|Option A|案B|案B|案B|案B"
for pat_d in \
  '{"column":"you","handledAt":"","detail":"## **おすすめ**\n承認する"}' \
  '{"column":"you","handledAt":"","detail":"1. **おすすめ**\n承認する"}' \
  '{"column":"you","handledAt":"","detail":"***おすすめ***\n承認する"}' \
  '{"column":"you","handledAt":"","detail":"おすすめ\n承認する"}'; do
  check "R5-M3: guard が見出し揺れ(${pat_d:35:12})を根拠必須で止める" "$(decision "$(run "$(call s14 "$(one update "$pat_d")")")")" deny
done
check "R5-M3+: 空白だけの行を挟んだ改行見出しも止める" "$(decision "$(run "$(call s14 "$(one update '{"column":"you","handledAt":"","detail":"おすすめ\n   \n承認する"}')")")")" deny
check "R5-M3+: 全大文字の英語見出し RECOMMENDED も止める" "$(decision "$(run "$(call s14 "$(one update '{"column":"you","handledAt":"","detail":"RECOMMENDED\nApprove"}')")")")" deny
check "おすすめ: Sources: の同じ行が空で次行があるときも止める" "$(decision "$(run "$(call s15 "$(one update "$D_REC_EN_EMPTY")")")")" deny
check "おすすめ: 空文字だけの links は通さない" "$(decision "$(run "$(call s15 "$(one update "$D_REC_BAD_LNK")")")")" deny
check "おすすめ: 英語見出しで Sources があれば通す" "$(decision "$(run "$(call s15 "$(one update "$D_REC_EN_OK")")")")" none
check "おすすめ: TODO 以外の列では見ない" "$(decision "$(run "$(call s15 "$(one update "$D_REC_WAIT")")")")" none

# --- ボードの決め方
T_ASK2="$(one update "$D_ASK" https://claude.ai/code/artifact/env-board)"
check "未キッティング（config.json 無し・CLAUDE_MD 指定無し）では何もしない" \
  "$(YOUR_TURN_CONFIG="$WORK/no-config.json" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" run "$(call s16 "$T_ASK")")")" none
jq -nc --arg u "${BOARD}?x=1" '{boardUrl: $u}' >"$WORK/q-config.json"
check "config.json の boardUrl にクエリが付いていても読む" \
  "$(YOUR_TURN_CONFIG="$WORK/q-config.json" decision "$(YOUR_TURN_CONFIG="$WORK/q-config.json" run "$(call s17 "$T_ASK")")")" deny
mkdir -p "$WORK/legacy-cfg"
printf '{"boardUrl":""}\n' >"$WORK/legacy-cfg/config.json"
printf '# profile\n- ボード: %s\n' "$BOARD" >"$WORK/legacy-cfg/profile.md"
check "config.json の boardUrl が空でも同じフォルダの profile.md に URL があれば読む" \
  "$(YOUR_TURN_CONFIG="$WORK/legacy-cfg/config.json" decision "$(YOUR_TURN_CONFIG="$WORK/legacy-cfg/config.json" run "$(call s18 "$T_ASK")")")" deny
rm -f "$WORK/legacy-cfg/config.json"
check "config.json が無ければ隣に旧 profile.md だけ残っていても何もしない" \
  "$(YOUR_TURN_CONFIG="$WORK/legacy-cfg/config.json" decision "$(YOUR_TURN_CONFIG="$WORK/legacy-cfg/config.json" run "$(call s19 "$T_ASK")")")" none

mkdir -p "$WORK/split-cfg-a" "$WORK/split-cfg-b"
printf '{"boardUrl":""}\n' >"$WORK/split-cfg-a/config.json"
printf '# profile\n- ボード: %s\n' "$BOARD" >"$WORK/split-cfg-b/profile.md"
check "YOUR_TURN_CONFIG と YOUR_TURN_CONFIG_DIR が別でも profile.md から旧 URL を読む" \
  "$(YOUR_TURN_CONFIG="$WORK/split-cfg-a/config.json" YOUR_TURN_CONFIG_DIR="$WORK/split-cfg-b" decision "$(YOUR_TURN_CONFIG="$WORK/split-cfg-a/config.json" YOUR_TURN_CONFIG_DIR="$WORK/split-cfg-b" run "$(call s20 "$T_ASK")")")" deny

mkdir -p "$WORK/guard-keep"
touch -t 202001010000 "$WORK/guard-keep/keep.txt"
keep_dec="$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/guard-keep" run "$(call s21 "$T_ASK")")")"
check "board-guard は状態ディレクトリの .denied 以外の古いファイルを消さない" \
  "${keep_dec}-$([ -f "$WORK/guard-keep/keep.txt" ] && echo yes || echo no)" "deny-yes"
check "環境変数のボードを、config.json より先に使う" "$(BOARD_GUARD_BOARD_ID=env-board decision "$(BOARD_GUARD_BOARD_ID=env-board run "$(call s6 "$T_ASK2")")")" deny
printf 'やることボード: [board](%s?x=1)\n' "$BOARD" >"$WORK/link.md"
check "BOARD_GUARD_CLAUDE_MD を明示したときは旧形式のリンク行も読む" "$( YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/link.md" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/link.md" run "$(call s7 "$T_ASK")")")" deny
printf 'やることボード: https://claude.ai/code/artifact/old-board\n- YOUR TURN?: https://claude.ai/code/artifact/old-board2\n- YOUR TURN!!!: %s\n' "$BOARD" >"$WORK/both.md"
check "旧形式の新旧の行があれば、新しい名前の行のボードを使う" "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/both.md" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/both.md" run "$(call s9 "$T_ASK")")")" deny
printf 'やることボード: https://claude.ai/code/artifact/old-board\n- YOUR TURN?: %s\n' "$BOARD" >"$WORK/prev.md"
check "旧形式の前の名前どうしでは、YOUR TURN? の行を先に使う" "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/prev.md" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/prev.md" run "$(call s10 "$T_ASK")")")" deny
check "ボードが決まっていなければ何もしない" "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/none.md" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/none.md" run "$(call s8 "$T_ASK")")")" none

# --- decide のおすすめ（「残す先:」のある項目）は、決まった形の「ペア:」の 1 行が要る
#   ペア: 相手=<相手> / 採否=<採否か指摘なし>［ / 呼べなかった=<相手と理由>］、または ペア: 対象外=<理由>
DEC_BASE='おすすめ: 案 B にする\n根拠: `docs/ops.md:12` に前提がある\n読んだもの: docs/ops.md\n残す先: 設計の文書の監視の節'
dec() { printf '{"column":"you","handledAt":"","detail":"%s"}' "$1"; }
dcheck() { check "decide: $1" "$(decision "$(run "$(call s20 "$(one update "$(dec "$2")")")")")" "$3"; }
# 形が合えば通す
dcheck "相手と指摘ごとの採否の 1 行を通す" "$DEC_BASE\nペア: 相手=Codex / 採否=指摘 1 前提の取り違え → 採用、指摘 2 → 不採用（範囲外）" none
dcheck "指摘なしを通す" "$DEC_BASE\nペア: 相手=会話の経緯を渡さないサブエージェント / 採否=指摘なし" none
dcheck "呼べなかった= の付いた 1 行を通す" "$DEC_BASE\nペア: 相手=サブエージェント / 採否=指摘なし / 呼べなかった=Codex（CLI が無い）" none
dcheck "対象外= の 1 行を通す" "$DEC_BASE\nペア: 対象外=事実を確かめる Issue" none
dcheck "採否の中の「/」は採否の一部として読む" "$DEC_BASE\nペア: 相手=Gemini / 採否=指摘 1 採用 / 指摘 2 不採用" none
dcheck "全角のコロンと「- 」の頭も読む" "$DEC_BASE\n- ペア：相手=Codex / 採否=採用" none
dcheck "ほかの行の位置に関係なく 1 行を読む" "ペア: 相手=Codex / 採否=指摘なし\n$DEC_BASE" none
dcheck "英語の形も読む" "$DEC_BASE\nPair: peer=Codex / verdict=no findings" none
# 形が違えば止める
dcheck "ペアの行が無ければ止める" "$DEC_BASE" deny
dcheck "空の「ペア:」を止める" "$DEC_BASE\nペア:" deny
dcheck "自由文の「ペア:」を止める" "$DEC_BASE\nペア: Codex に当てた。指摘なし" deny
dcheck "採否の無い 1 行を止める" "$DEC_BASE\nペア: 相手=Codex" deny
dcheck "空の採否を止める" "$DEC_BASE\nペア: 相手=Codex / 採否=" deny
dcheck "採否の語の無い採否を止める" "$DEC_BASE\nペア: 相手=Codex / 採否=あとで確認" deny
dcheck "空の相手を止める" "$DEC_BASE\nペア: 相手= / 採否=指摘なし" deny
dcheck "相手=自分を止める" "$DEC_BASE\nペア: 相手=自分 / 採否=指摘なし" deny
dcheck "相手= に呼べなかった相手を書いたら止める" "$DEC_BASE\nペア: 相手=Codex を呼べなかったため自分で確認 / 採否=指摘なし" deny
dcheck "空の対象外= を止める" "$DEC_BASE\nペア: 対象外=" deny
dcheck "順番の違う 1 行を止める" "$DEC_BASE\nペア: 採否=採用 / 相手=Codex" deny
dcheck "次の行に分けた相手と採否を止める" "$DEC_BASE\nペア:\n相手=Codex / 採否=採用" deny
dcheck "見出しの形を止める" "$DEC_BASE\n## ペア\n相手=Codex / 採否=採用" deny
dcheck "別の欄の「採用」を数えない" "$DEC_BASE\nペア: 相手=Codex / 採否=\nリスク: 採用しても戻しやすい" deny
# 形の読み違い（判定 13ffa23 の指摘）
dcheck "採否= の重複を止める" "$DEC_BASE\nペア: 相手=Codex / 採否= / 採否=採用" deny
dcheck "空の呼べなかった= を止める" "$DEC_BASE\nペア: 相手=Codex / 採否=指摘なし / 呼べなかった=" deny
dcheck "空の対象外= のあとに別の欄があっても止める" 'Recommended: option B\nEvidence: `docs/ops.md:12`\nSources: docs/ops.md\nRecord to: design doc\nPair: exempt= / verdict=no findings' deny
dcheck "相手の中の「/」は相手の一部として読む" "$DEC_BASE\nペア: 相手=team/reviewer / 採否=指摘なし" none
dcheck "日英の欄名の混在を止める" 'Recommended: option B\nEvidence: `docs/ops.md:12`\nSources: docs/ops.md\nRecord to: design doc\nPair: 相手=Codex / verdict=no findings' deny
dcheck "日本語の頭に英語の欄名を混ぜたら止める" "$DEC_BASE\nペア: 相手=Codex / verdict=no findings" deny
# 形の読み違い（判定 c21ddd8 の指摘）
EN_BASE='Recommended: option B\nEvidence: `docs/ops.md:12`\nSources: docs/ops.md\nRecord to: design doc'
dcheck "採否の中のパスの「/verdict=」は値の一部として読む" "$EN_BASE\nPair: peer=Codex / verdict=accepted the fix to reports/verdict=old.json" none
dcheck "対象外の理由の中のパスの「/対象外=」は値の一部として読む" "$DEC_BASE\nペア: 対象外=ログの reports/対象外=旧.csv を確認する Issue" none
dcheck "英語の行の途中の日本語の欄名を止める" "$EN_BASE\nPair: peer=Codex / 相手=Gemini / verdict=no findings" deny
dcheck "空の exempt= のあとの日本語の欄を止める" "$EN_BASE\nPair: exempt= / 採否=採用" deny
dcheck "日本語の行の末尾の英語の欄名を止める" "$DEC_BASE\nペア: 相手=Codex / 採否=指摘なし / unreached=Gemini（CLI が無い）" deny
dcheck "最初の欄の前の余分な「/」を止める" "$DEC_BASE\nペア: / 相手=Codex / 採否=指摘なし" deny
# 検査の入口（判定 8c605fc の指摘）
dcheck "点のない ı の「Paır:」をペアの行と読まない" "$EN_BASE\nPaır: peer=Codex / verdict=no findings" deny
dcheck "コロンの前に全角空白のあるおすすめも見る" 'おすすめ　: B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue' deny
D_DEC_NULLCOL='{"column":null,"rank":1,"rankReason":"r","handledAt":"","detail":"おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue"}'
check "decide: column が null の set は、ボードが TODO に出すので見る" "$(decision "$(run "$(call s20 "$(one set "$D_DEC_NULLCOL")")")")" deny
# decide の見分けと、見ない項目
dcheck "英語の Record to: で decide と見分ける" 'Recommended: option B\nEvidence: `docs/ops.md:12`\nSources: docs/ops.md\nRecord to: design doc' deny
dcheck "「・ 残す先:」でも decide と見分ける" 'おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n・ 残す先: Issue' deny
dcheck "「・ おすすめ:」でも見る" '・ おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue' deny
dcheck "行頭の全角空白のおすすめも見る" '　おすすめ: B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue' deny
dcheck "バッククォート付き \`残す先:\` でも decide と見分ける" 'おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n`残す先:` Issue #81' deny
dcheck "バッククォート付き \`残す先:\` にペア行があれば通す（上の対照）" 'おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n`残す先:` Issue #81\nペア: 相手=Codex / 採否=指摘なし' none
dcheck "バッククォート付き \`残す先\`: でも decide と見分ける" 'おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n`残す先`: Issue #81' deny
dcheck "残す先の無い項目（build・PR）は見ない" 'おすすめ: マージする\n根拠: CI 通過、PR #3\n読んだもの: PR #3' none
D_DEC_WAIT='{"column":"waiting","handledAt":"","waitFor":"owner/repo#3","detail":"おすすめ: 案 B\n残す先: Issue"}'
D_DEC_YOU_WAITFOR='{"column":"you","handledAt":"","waitFor":"owner/repo#3","detail":"おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue"}'
D_DEC_NOCOL='{"rank":1,"rankReason":"r","handledAt":"","detail":"おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue"}'
check "decide: 同じ項目は再送しても止め続ける" "$(decision "$(run "$(call s20 "$(one update "$(dec "$DEC_BASE")")")")")" deny
check "decide: column が you なら waitFor が残っていても見る" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_YOU_WAITFOR")")")")" deny
check "decide: 列を書かない update は、WAITING かもしれないので見ない" "$(decision "$(run "$(call s21 "$(one update "$D_DEC_NOCOL")")")")" none
check "decide: 列を書かない set は TODO なので見る" "$(decision "$(run "$(call s20 "$(one set "$D_DEC_NOCOL")")")")" deny
check "decide: 待ちの項目は見ない" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_WAIT")")")")" none

# --- Issue #103 ②: 構造化 pair 欄 JSON の検証 ---
pcheck() {
  local name="$1" pair_json="$2" want="$3"
  local doc
  doc="$(jq -nc --arg det "$(printf '%b' "$DEC_BASE")" --argjson p "$pair_json" '{column:"you",handledAt:"",detail:$det,pair:$p}')"
  check "decide pair JSON: $name" "$(decision "$(run "$(call s22 "$(one update "$doc")")")")" "$want"
}
pcheck "peer + verdict を通す" '{"peer":"Codex","verdict":"指摘なし"}' none
pcheck "peer + verdict + unreached を通す" '{"peer":"subagent","verdict":"指摘1件を採用","unreached":"Gemini (CLI未設定)"}' none
pcheck "exempt を通す" '{"exempt":"事実を確かめる Issue"}' none
pcheck "peer が self なら止める" '{"peer":"self","verdict":"指摘なし"}' deny
pcheck "verdict に採否語が無ければ止める" '{"peer":"Codex","verdict":"あとで確認"}' deny
pcheck "未知キーがあれば止める" '{"peer":"Codex","verdict":"指摘なし","extra":"x"}' deny
pcheck "exempt と peer の混在を止める" '{"exempt":"事実確認","peer":"Codex"}' deny
pcheck "空の unreached を止める" '{"peer":"Codex","verdict":"指摘なし","unreached":"  "}' deny
pcheck "文字列の pair を止める" '"Codex"' deny
# pair: null は decide 以外（CLEAR）では許可し、decide 項目ではペア欠落として止める
D_NONDEC_PAIRNULL='{"column":"you","handledAt":"","detail":"通常の詳細","pair":null}'
check "decide pair JSON: 非 decide 項目の pair: null（CLEAR）は通す" "$(decision "$(run "$(call s22 "$(one update "$D_NONDEC_PAIRNULL")")")")" none
pcheck "decide 項目の pair: null はペア欠落として止める" 'null' deny

# --- Issue #143: ISO epoch 比較・decide column 省略 pair:null・fail-closed ---
D_FWD_SUBSEC_OK='{"forwardedAt":"2026-12-12T00:00:00.500Z","handledAt":"2026-12-12T00:00:00Z"}'
check "Issue#143: forwardedAt(.500Z) > handledAt(Z) は epoch 比較で通す" "$(decision "$(run "$(call s23 "$(one update "$D_FWD_SUBSEC_OK")")")")" none
D_FWD_TZ_DENY='{"forwardedAt":"2026-12-12T00:00:00Z","handledAt":"2026-12-12T09:00:00+09:00"}'
check "Issue#143: forwardedAt(Z) == handledAt(+09:00) は epoch 比較で hard deny する" "$(decision "$(run "$(call s23 "$(one update "$D_FWD_TZ_DENY")")")")" deny
bg_bad_rc="$(BOARD_GUARD_BOARD_ID="board-test" BOARD_GUARD_STATE_DIR="$WORK/bg-bad" python3 -B "$YT" hook board-guard <<<"{" >/dev/null 2>&1; echo "$?")"
bg_empty_rc="$(BOARD_GUARD_BOARD_ID="board-test" BOARD_GUARD_STATE_DIR="$WORK/bg-bad" python3 -B "$YT" hook board-guard </dev/null >/dev/null 2>&1; echo "$?")"
bg_null_rc="$(BOARD_GUARD_BOARD_ID="board-test" BOARD_GUARD_STATE_DIR="$WORK/bg-bad" python3 -B "$YT" hook board-guard <<<"null" >/dev/null 2>&1; echo "$?")"
check "Issue#143: 不正 JSON・空入力・null 入力時は fail-closed（exit 1）になる" "${bg_bad_rc}|${bg_empty_rc}|${bg_null_rc}" "1|1|1"

# --- Step 1: recommendedChoice 解決ガード ---
D_REC_UNMATCHED='{"column":"you","rank":1,"rankReason":"r","handledAt":"","choices":["案A","案B"],"detail":"おすすめ: 曖昧な表現\n根拠: `docs/a.md:1`\n読んだもの: docs/a.md"}'
check "Step1: choices あり・おすすめ未解決で recommendedChoice 未指定なら hard deny" "$(decision "$(run "$(call s24 "$(one set "$D_REC_UNMATCHED")")")")" deny
D_REC_WITH_CHOICE='{"column":"you","rank":1,"rankReason":"r","handledAt":"","choices":["案A","案B"],"recommendedChoice":"案A","detail":"おすすめ: 曖昧な表現\n根拠: `docs/a.md:1`\n読んだもの: docs/a.md"}'
check "Step1: recommendedChoice が choices と一致していれば通す" "$(decision "$(run "$(call s24 "$(one set "$D_REC_WITH_CHOICE")")")")" none
D_REC_BAD_CHOICE='{"column":"you","rank":1,"rankReason":"r","handledAt":"","choices":["案A","案B"],"recommendedChoice":"存在しない","detail":"おすすめ: 案A\n根拠: `docs/a.md:1`\n読んだもの: docs/a.md"}'
check "Step1: recommendedChoice が choices に含まれなければ hard deny" "$(decision "$(run "$(call s24 "$(one set "$D_REC_BAD_CHOICE")")")")" deny
D_REC_EXPLICIT_NONE='{"column":"you","rank":1,"rankReason":"r","handledAt":"","choices":["案A","案B"],"detail":"おすすめ: なし\n根拠: `docs/a.md:1`\n読んだもの: docs/a.md"}'
check "Step1: おすすめ: なし は recommendedChoice 未指定でも通す" "$(decision "$(run "$(call s24 "$(one set "$D_REC_EXPLICIT_NONE")")")")" none

# --- v3.3.19 / v3.4.1: decidePairReview 既定 "auto"（外部モデル有効時のみ強制）と "all" / "off" 明示指定 ---
mkdir -p "$WORK/cfg-default" "$WORK/cfg-prof-pair" "$WORK/cfg-pair-off" "$WORK/cfg-force-all"
jq -nc --arg u "$BOARD" '{boardUrl: $u}' >"$WORK/cfg-default/config.json"
jq -nc --arg u "$BOARD" '{boardUrl: $u}' >"$WORK/cfg-prof-pair/config.json"
printf '# profile\n- 外部モデル（pair）: 使う\n' >"$WORK/cfg-prof-pair/profile.md"
jq -nc --arg u "$BOARD" '{boardUrl: $u, packs: {pair: true}, decidePairReview: "off"}' >"$WORK/cfg-pair-off/config.json"
jq -nc --arg u "$BOARD" '{boardUrl: $u, packs: {pair: false}, decidePairReview: "all"}' >"$WORK/cfg-force-all/config.json"
D_DEC_NO_PAIR="$(jq -nc --arg det "$(printf '%b' "$DEC_BASE")" '{column:"you",handledAt:"",detail:$det}')"
check "v3.4.1: 外部モデル無効の既定環境（decidePairReview 未指定=auto）では pair 欠落の decide 項目を通す" \
  "$(decision "$(YOUR_TURN_CONFIG="$WORK/cfg-default/config.json" run "$(call s25a "$(one update "$D_DEC_NO_PAIR")")")")" none
check "v3.4.1: profile.md で外部モデル（pair）が「使う」なら decidePairReview 未指定でも pair 欠落を止める" \
  "$(decision "$(YOUR_TURN_CONFIG="$WORK/cfg-prof-pair/config.json" run "$(call s25b "$(one update "$D_DEC_NO_PAIR")")")")" deny
check "v3.4.1: packs.pair=false でも decidePairReview=all 明示時は pair 欠落を止める" \
  "$(decision "$(YOUR_TURN_CONFIG="$WORK/cfg-force-all/config.json" run "$(call s25c "$(one update "$D_DEC_NO_PAIR")")")")" deny
check "v3.3.19: packs.pair=true でも decidePairReview=off 明示時は pair 欠落の decide 項目を通す" \
  "$(decision "$(YOUR_TURN_CONFIG="$WORK/cfg-pair-off/config.json" run "$(call s25 "$(one update "$D_DEC_NO_PAIR")")")")" none

# --- v3.3.21: session_id 空・ドット入りでも hard deny を実行し、読取不可 file_path は fail-closed（exit 1） ---
D_BAD_REPLY='{"reply":"偽造"}'
check "v3.3.21: session_id が空やドット入りでも返事欄書き込みを hard deny する" \
  "$(decision "$(run "$(call "" "$(one update "$D_BAD_REPLY")")")")|$(decision "$(run "$(call "sess.v1" "$(one update "$D_BAD_REPLY")")")")" "deny|deny"
bg_bad_fp_req="$(call s26 "$(jq -nc --arg u "$BOARD" '{action: "write_db", url: $u, db_op: "update", collection: "items", doc_id: "x", file_path: "/nonexistent/board-doc.json"}')")" || bg_bad_fp_req=""
bg_bad_fp_rc="$(rc=0; [ -n "$bg_bad_fp_req" ] || { echo "bad-input"; exit 0; }; run "$bg_bad_fp_req" >/dev/null 2>&1 || rc=$?; echo "$rc")"
check "v3.3.21: write_db の file_path が読めないときはスキップせず fail-closed（exit 1）にする" "$bg_bad_fp_rc" "1"

# --- v3.4.0: __delete__ (set拒否/update許可・rank:null許可)・PR相乗り阻止・external_post choiceBindings 全文強制・スナップショット連動直 write_db 検証 ---
D_SET_DEL='{"column":"you","handledAt":"","choices":["A"],"choiceBindings":{"A":{"action":"merge","target":"acme/app#1"},"OLD":{"__delete__":true}},"url":"https://github.com/acme/app/pull/1","detail":"ok"}'
D_UPD_DEL='{"column":"you","handledAt":"","choices":["A"],"choiceBindings":{"A":{"action":"merge","target":"acme/app#1"},"OLD":{"__delete__":true}},"url":"https://github.com/acme/app/pull/1","detail":"ok"}'
D_SET_RANK_NULL='{"column":"done","handledAt":"","rank":null,"rankReason":"","detail":"ok"}'
Req_RECEIPT_DEL="$(call s27 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"set",collection:"items",doc_id:"_receipt",data:{sources:[],stale:{"__delete__":true}}}')")"
check "v3.4.0: op=set で __delete__（_receipt 含む）は hard deny し、rank:null の op=set と op=update の __delete__ は通す" \
  "$(decision "$(run "$(call s27 "$(one set "$D_SET_DEL")")")")|$(decision "$(run "$Req_RECEIPT_DEL")")|$(decision "$(run "$(call s27 "$(one set "$D_SET_RANK_NULL")")")")|$(decision "$(run "$(call s27 "$(one update "$D_UPD_DEL")")")")" "deny|deny|none|none"

Req_PR_PIGGY="$(call s27 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-my-app-381",data:{column:"you",handledAt:"",url:"https://github.com/acme/my-app/pull/383",choices:["マージする","やらない"],choiceBindings:{"マージする":{action:"merge",target:"acme/my-app#383"}},detail:"ok"}}')")"
Req_EXT_LINK_PIGGY="$(call s27 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"set",collection:"items",doc_id:"pr-my-app-381",data:{column:"you",handledAt:"",url:"https://github.com/acme/my-app/pull/381",links:[{label:"related",url:"https://github.com/acme/my-app/pull/383"}],choices:["コメント投稿","やらない"],choiceBindings:{"コメント投稿":{action:"external_post",target:"acme/my-app#383"}},detail:"投稿文全文"}}')")"
check "v3.4.0: pr-*-381 項目への別 PR (#383) merge および参考 links 経由の external_post 相乗りを hard deny する" \
  "$(decision "$(run "$Req_PR_PIGGY")")|$(decision "$(run "$Req_EXT_LINK_PIGGY")")" "deny|deny"

D_CB_EXT_NOPATH='{"column":"you","rank":1,"rankReason":"r","handledAt":"","url":"https://github.com/acme/app/pull/1","ask":"どうする？","choices":["送る","やらない"],"choiceBindings":{"送る":{"action":"external_post","target":"acme/app#1"}},"detail":"/tmp/body.md"}'
D_CB_EXT_WAIT_BYPASS='{"column":"you","rank":1,"rankReason":"r","waitFor":"2026-12-20","handledAt":"","url":"https://github.com/acme/app/pull/1","ask":"どうする？","choices":["送る","やらない"],"choiceBindings":{"送る":{"action":"external_post","target":"acme/app#1"}},"detail":"/tmp/body.md"}'
D_CB_EXT_OK='{"column":"you","rank":1,"rankReason":"r","handledAt":"","url":"https://github.com/acme/app/pull/1","ask":"どうする？","choices":["送る","やらない"],"choiceBindings":{"送る":{"action":"external_post","target":"acme/app#1"}},"detail":"投稿する本文の全文です。"}'
check "v3.4.0: external_post choiceBindings で detail がパスのみ（waitFor 残存の column=you 含む）なら hard deny し全文なら通す" \
  "$(decision "$(run "$(call s27 "$(one set "$D_CB_EXT_NOPATH")")")")|$(decision "$(run "$(call s27 "$(one set "$D_CB_EXT_WAIT_BYPASS")")")")|$(decision "$(run "$(call s27 "$(one set "$D_CB_EXT_OK")")")")" "deny|deny|none"

mkdir -p "$WORK/snap-board/items" "$WORK/snap-state"
cat >"$WORK/snap-board/items/pr-acme-app-50.json" <<'EOF'
{"column":"you","url":"https://github.com/acme/app/pull/50","ask":"PR にコメントを投稿してよいか","choices":["旧案","やらない"],"choiceBindings":{"旧案":{"action":"external_post","target":"acme/app#50"}},"detail":"元の投稿文全文です。","handledAt":""}
EOF
BOARD_GUARD_STATE_DIR="$WORK/snap-state" python3 -B "$YT" board pending --board "$WORK/snap-board" >/dev/null
Req_STALE_CB="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-50",data:{handledAt:"",choices:["新案","やらない"],choiceBindings:{"新案":{action:"external_post",target:"acme/app#50"}}}}')")"
Req_WIPE_DET="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-50",data:{detail:"/tmp/only-path.md"}}')")"
Req_SET_EXISTING="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"set",collection:"items",doc_id:"pr-acme-app-50",data:{column:"you",handledAt:"",detail:"上書き"}}')")"
Req_NO_CHOICES_CB="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-uncached-99",data:{handledAt:"",url:"https://github.com/acme/app/pull/99",choiceBindings:{"謎キー":{action:"merge",target:"acme/app#99"}}}}')")"
Req_CLEAN_CB="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-50",data:{handledAt:"",choices:["新案","やらない"],choiceBindings:{"新案":{action:"external_post",target:"acme/app#50"},"旧案":{"__delete__":true}}}}')")"
check "v3.4.0: スナップショット連動で直 write_db の古いキー残留・パス化・既存項目への op=set・未キャッシュ choices 無し binding 更新を止め、__delete__ 付き更新を通す" \
  "$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_STALE_CB")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_WIPE_DET")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_SET_EXISTING")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_NO_CHOICES_CB")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_CLEAN_CB")")" \
  "deny|deny|deny|deny|none"

D_EXT_NO_CB='{"column":"you","rank":1,"rankReason":"r","handledAt":"","url":"https://github.com/acme/app/pull/2","ask":"マージする？","choices":["マージする","やらない"],"detail":"ok"}'
D_EXT_CB='{"column":"you","rank":1,"rankReason":"r","handledAt":"","url":"https://github.com/acme/app/pull/2","ask":"マージする？","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#2"}},"detail":"ok"}'
D_REPORT_NO_CB='{"column":"you","rank":1,"rankReason":"r","handledAt":"","ask":"送った？","choices":["送った","やらない"],"detail":"ok"}'
check "guard_rejects_external_choice_without_binding: 直 write_db でも外への操作の選択肢に束縛が無ければ止め、束縛つきと報告の選択肢は通す" \
  "$(decision "$(run "$(call s29 "$(one set "$D_EXT_NO_CB")")")")|$(decision "$(run "$(call s29 "$(one set "$D_EXT_CB")")")")|$(decision "$(run "$(call s29 "$(one set "$D_REPORT_NO_CB")")")")" "deny|none|none"

# --- settings.json の配線（SETTINGS を渡したときだけ）
if [ -n "${SETTINGS:-}" ]; then
  m="$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | contains("board-guard"))) | .matcher' "$SETTINGS")"
  check "Artifact の呼び出しでつないでいる" "$(grep -qE "^($m)$" <<<Artifact && echo yes)" yes
fi

# TODO に新しく置く項目には rank と rankReason が要る（生の write_db でも board writes と同じに止める）
D_RANK_NONE="{\"column\":\"you\",\"ask\":\"始めるか\",\"handledAt\":\"\",\"updatedAt\":\"$PAST\"}"
D_RANK_OK="{\"column\":\"you\",\"ask\":\"始めるか\",\"handledAt\":\"\",\"updatedAt\":\"$PAST\",\"rank\":1,\"rankReason\":\"期限が 12/10\"}"
check "board-guard は TODO に新しく置く項目に rank が無ければ止める" "$(decision "$(run "$(call s40 "$(one set "$D_RANK_NONE")")")")" deny
check "board-guard は TODO に新しく置く項目に rank が無ければ再送しても止める" "$(decision "$(run "$(call s40 "$(one set "$D_RANK_NONE")")")")" deny
D_RANK_ONLY="{\"column\":\"you\",\"ask\":\"始めるか\",\"handledAt\":\"\",\"updatedAt\":\"$PAST\",\"rank\":1}"
check "board-guard は TODO に新しく置く項目に rankReason が無ければ止める" "$(decision "$(run "$(call s42 "$(one set "$D_RANK_ONLY")")")")" deny
check "board-guard は TODO に新しく置く項目に rank と rankReason があれば通す" "$(decision "$(run "$(call s41 "$(one set "$D_RANK_OK")")")")" none

exit "$FAILED"
