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
export BOARD_GUARD_STATE_DIR="$WORK/state"
unset BOARD_GUARD_BOARD_ID
unset BOARD_GUARD_CLAUDE_MD
export YOUR_TURN_CONFIG="$WORK/config.json"
FAILED=0
BOARD="https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"
jq -nc --arg u "$BOARD" '{boardUrl: $u}' >"$YOUR_TURN_CONFIG"
PAST="2020-01-01T00:00:00.000Z"
FUTURE="2999-01-01T00:00:00Z"

run() { python3 -B "$YT" hook board-guard <<<"$1"; }
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want: $3"; echo "  got:  $2"; FAILED=1; fi
}
decision() { local d; d="$(jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null <<<"$1")"; echo "${d:-none}"; }
# $1: セッション, $2: tool_input の JSON
call() { jq -nc --arg s "$1" --argjson t "$2" '{session_id: $s, tool_name: "Artifact", tool_input: $t}'; }
one() { jq -nc --arg u "${3:-$BOARD}" --argjson d "$2" --arg op "$1" '{action: "write_db", url: $u, db_op: $op, collection: "items", doc_id: "x", data: $d}'; }

# bash 3.2 は、入れ子の $( ) の中の "{...}" を中括弧の展開で崩すので、JSON は先に変数に入れる
D_ASK='{"ask":"a"}'
D_ASK_OK="{\"ask\":\"a\",\"handledAt\":\"$PAST\",\"updatedAt\":\"$PAST\"}"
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
D_POST_NODETAIL='{"column":"you","handledAt":"","ask":"PR にレビューを投稿してよいか"}'
D_POST_LBLPATH='{"column":"you","handledAt":"","ask":"Slack に送信してよいか","detail":"下書きファイル: /tmp/draft.md"}'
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
BOARD_GUARD_STATE_DIR="$WORK/guard-keep" run "$(call s21 "$T_ASK")" >/dev/null
check "board-guard は状態ディレクトリの .denied 以外の古いファイルを消さない" \
  "$([ -f "$WORK/guard-keep/keep.txt" ] && echo yes || echo no)" yes
check "環境変数のボードを、config.json より先に使う" "$(BOARD_GUARD_BOARD_ID=env-board decision "$(BOARD_GUARD_BOARD_ID=env-board run "$(call s6 "$T_ASK2")")")" deny
printf 'やることボード: [board](%s?x=1)\n' "$BOARD" >"$WORK/link.md"
check "BOARD_GUARD_CLAUDE_MD を明示したときは旧形式のリンク行も読む" "$( YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/link.md" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/link.md" run "$(call s7 "$T_ASK")")")" deny
printf 'やることボード: https://claude.ai/code/artifact/old-board\n- YOUR TURN?: https://claude.ai/code/artifact/old-board2\n- YOUR TURN!!!: %s\n' "$BOARD" >"$WORK/both.md"
check "旧形式の新旧の行があれば、新しい名前の行のボードを使う" "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/both.md" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/both.md" run "$(call s9 "$T_ASK")")")" deny
printf 'やることボード: https://claude.ai/code/artifact/old-board\n- YOUR TURN?: %s\n' "$BOARD" >"$WORK/prev.md"
check "旧形式の前の名前どうしでは、YOUR TURN? の行を先に使う" "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/prev.md" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/prev.md" run "$(call s10 "$T_ASK")")")" deny
check "ボードが決まっていなければ何もしない" "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/none.md" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/none.md" run "$(call s8 "$T_ASK")")")" none

# --- decide のおすすめ（「残す先:」のある項目）は、「ペア:」に相手と指摘ごとの採否か、呼べなかった理由と代わりが要る
DEC_BASE='おすすめ: 案 B にする\n根拠: `docs/ops.md:12` に前提がある\n読んだもの: docs/ops.md\n残す先: 設計の文書の監視の節'
dec() { printf '{"column":"you","handledAt":"","detail":"%s"}' "$1"; }
D_DEC_NONE="$(dec "$DEC_BASE")"
D_DEC_EMPTY="$(dec "$DEC_BASE\nペア:")"
D_DEC_WHO_ONLY="$(dec "$DEC_BASE\nペア: 別のモデルに当てた")"
D_DEC_OK="$(dec "$DEC_BASE\nペア: 別のモデル（経緯なし）。指摘 1 前提の取り違え → 採用、指摘 2 → 不採用（範囲外）")"
D_DEC_LIST="$(dec "$DEC_BASE\n## ペア:\n- 相手: 会話の経緯を渡さないサブエージェント\n- 指摘 1: 費用の見積もりが古い → 採用")"
D_DEC_NOFIND="$(dec "$DEC_BASE\nペア: サブエージェント。指摘なし")"
D_DEC_FALLBACK="$(dec "$DEC_BASE\nペア: 外部モデルを呼べなかった（CLI が無い）ため、代わりに会話の経緯を渡さないサブエージェントに当てた。指摘なし")"
D_DEC_FB_ONLY="$(dec "$DEC_BASE\nペア: 外部モデルを呼べなかった（CLI が無い）")"
D_DEC_FACT="$(dec "$DEC_BASE\nペア: 事実を確かめる Issue なので当てていない")"
D_DEC_EN="$(dec 'Recommended: option B\nEvidence: `docs/ops.md:12`\nSources: docs/ops.md\nRecord to: design doc\nPair review: fresh subagent. Finding 1 accepted, finding 2 rejected (out of scope)')"
D_DEC_EN_NG="$(dec 'Recommended: option B\nEvidence: `docs/ops.md:12`\nSources: docs/ops.md\nRecord to: design doc')"
D_DEC_FAR="$(dec "$DEC_BASE\nペア: 別のモデル\n\nリスク: 採用しても戻しやすい")"
D_BUILD="$(dec 'おすすめ: マージする\n根拠: CI 通過、PR #3\n読んだもの: PR #3')"
D_DEC_WAIT='{"column":"waiting","handledAt":"","waitFor":"owner/repo#3","detail":"おすすめ: 案 B\n残す先: Issue"}'
check "decide: ペアの行が無いおすすめを止める" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_NONE")")")")" deny
check "decide: ペアの行が無いおすすめは再送しても止め続ける" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_NONE")")")")" deny
check "decide: 空のペアの行を止める" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_EMPTY")")")")" deny
check "decide: 相手だけで採否の無いペアの行を止める" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_WHO_ONLY")")")")" deny
check "decide: 相手と指摘ごとの採否があれば通す" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_OK")")")")" none
check "decide: 見出しと箇条書きのペアの欄も読む" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_LIST")")")")" none
check "decide: 指摘なしなら通す" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_NOFIND")")")")" none
check "decide: 呼べなかった理由と代わりの相手があれば通す" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_FALLBACK")")")")" none
check "decide: 呼べなかった理由だけで代わりが無ければ止める" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_FB_ONLY")")")")" deny
check "decide: 事実を確かめる Issue で当てていないと書けば通す" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_FACT")")")")" none
check "decide: 英語の Pair review: も読む" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_EN")")")")" none
check "decide: 英語の Record to: で decide と見分ける" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_EN_NG")")")")" deny
check "decide: 空行のあとの別の欄の「採用」はペアの欄に数えない" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_FAR")")")")" deny
check "decide: 残す先の無い項目（build・PR）は見ない" "$(decision "$(run "$(call s20 "$(one update "$D_BUILD")")")")" none
D_DEC_ITEM_LEAK="$(dec "$DEC_BASE\n- ペア: Claude\n- リスク: 採用コストが高い")"
D_DEC_SKIPPED="$(dec "$DEC_BASE\nペア: 今回は見送り")"
D_DEC_NO_PEER="$(dec "$DEC_BASE\nペア: 指摘なし")"
D_DEC_SELF="$(dec "$DEC_BASE\nペア: 呼べなかったので代わりに自分で確認した")"
D_DEC_NO_ALT="$(dec "$DEC_BASE\nペア: Claude を呼べなかった。代わりは未定")"
D_DEC_H_NOCOLON="$(dec "$DEC_BASE\n## ペア\n- 相手: サブエージェント\n- 指摘なし")"
D_DEC_H_BLANK="$(dec "$DEC_BASE\n## ペア:\n\n- 相手: サブエージェント\n- 指摘なし")"
D_DEC_H_PARA="$(dec "$DEC_BASE\n## ペア:\nサブエージェントに当てた。指摘なし")"
D_DEC_H_NEXT="$(dec "## ペア\n- 相手: サブエージェント\n## リスク\n- 採用しても戻しやすい\n$DEC_BASE")"
D_DEC_ITEM_CHILD="$(dec "$DEC_BASE\n- ペア: サブエージェント\n  - 指摘 1 → 採用")"
D_DEC_LINE_LIST="$(dec "$DEC_BASE\nペア:\n- 相手: Codex\n- 指摘 1 → 不採用（範囲外）")"
check "decide: 箇条書きの次の欄（- リスク: 採用…）は取り込まない" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_ITEM_LEAK")")")")" deny
check "decide: 当てずに「見送り」と書いたものは止める" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_SKIPPED")")")")" deny
check "decide: 相手の無い「指摘なし」は止める" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_NO_PEER")")")")" deny
check "decide: 代わりが自分の確認だけなら止める" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_SELF")")")")" deny
check "decide: 呼べなかったが代わりが未定なら止める" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_NO_ALT")")")")" deny
check "decide: コロンの無い見出し（## ペア）も読む" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_H_NOCOLON")")")")" none
check "decide: 見出しのあとに空行があっても読む" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_H_BLANK")")")")" none
check "decide: 見出しの次の段落も読む" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_H_PARA")")")")" none
check "decide: 見出しの欄は次の見出しで終わる" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_H_NEXT")")")")" deny
check "decide: 箇条書きの子の行は読む" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_ITEM_CHILD")")")")" none
check "decide: 中身の無い「ペア:」の次の箇条書きは読む" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_LINE_LIST")")")")" none
D_DEC_LINE_OTHER="$(dec "$DEC_BASE\nペア:\n相手: Claude\nリスク: 採用コストが高い")"
D_DEC_LINE_FINDING="$(dec "$DEC_BASE\nペア: Codex\n- 指摘 1 → 採用")"
D_DEC_SKIP_REVIEW="$(dec "$DEC_BASE\nペア: Claude を呼べなかったのでレビューを見送った")"
D_DEC_H_OTHER="$(dec "$DEC_BASE\n## ペア以外の補足\nClaude。指摘なし")"
check "decide: 空の「ペア:」の欄は別の欄（リスク:）で終わる" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_LINE_OTHER")")")")" deny
check "decide: 「ペア: 相手」の次の指摘の行は読む" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_LINE_FINDING")")")")" none
check "decide: レビューを見送っただけなら止める" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_SKIP_REVIEW")")")")" deny
check "decide: 名前の違う見出し（## ペア以外の補足）は読まない" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_H_OTHER")")")")" deny
D_DEC_UNREACHED_SELF="$(dec "$DEC_BASE\nペア: Codex を呼べなかったため自分で確認。指摘なし")"
D_DEC_EN_UNREACHED="$(dec "$DEC_BASE\nPair review: Codex was unavailable, so I checked it myself. No findings")"
check "decide: 呼べなかった相手の名前は、当てた相手に数えない" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_UNREACHED_SELF")")")")" deny
check "decide: 英語の unavailable の節も、当てた相手に数えない" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_EN_UNREACHED")")")")" deny
D_DEC_INDENT_OTHER="$(dec "$DEC_BASE\n  ペア: Codex\n  リスク: 採用コストが高い")"
D_DEC_DOT_MARKER="$(dec 'おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n・ 残す先: Issue')"
D_DEC_DOT_PAIR="$(dec "$DEC_BASE\n・ ペア: Codex。指摘なし")"
D_DEC_YOU_WAITFOR='{"column":"you","handledAt":"","waitFor":"owner/repo#3","detail":"おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue"}'
check "decide: 字下げした「リスク:」の行もペアの欄に数えない" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_INDENT_OTHER")")")")" deny
check "decide: 「・ 残す先:」でも decide と見分ける" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_DOT_MARKER")")")")" deny
check "decide: 「・ ペア:」の欄も読む" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_DOT_PAIR")")")")" none
check "decide: column が you なら waitFor が残っていても見る" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_YOU_WAITFOR")")")")" deny
D_DEC_DOT_REC="$(dec '・ おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue')"
D_DEC_RECORD_FILE="$(dec 'おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\nPair review:\nPeer: Codex\nRecord to: docs/accepted-decisions.md')"
D_DEC_BOLD="$(dec "$DEC_BASE\n**ペア**: Codex\n- 指摘 1 → 採用")"
D_DEC_NOCOL='{"handledAt":"","detail":"おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue"}'
check "decide: 「・ おすすめ:」でも見る" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_DOT_REC")")")")" deny
check "decide: 空白を含む欄名（Record to:）でペアの欄を終える" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_RECORD_FILE")")")")" deny
check "decide: 太字の「**ペア**:」の次の指摘の行を読む" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_BOLD")")")")" none
check "decide: 列を書かない update は、WAITING かもしれないので見ない" "$(decision "$(run "$(call s21 "$(one update "$D_DEC_NOCOL")")")")" none
check "decide: 列を書かない set は TODO なので見る" "$(decision "$(run "$(call s20 "$(one set "$D_DEC_NOCOL")")")")" deny
D_DEC_DOT_LABEL="$(dec "$DEC_BASE\nペア:\n相手: Codex\n費用・リスク: 採用時は月1万円")"
D_DEC_ZEN_REC="$(dec '　おすすめ: B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue')"
D_DEC_BOLD_COLON="$(dec "$DEC_BASE\n**ペア:**\nCodex。指摘なし")"
check "decide: 欄名の途中に「・」がある別の欄（費用・リスク:）で終える" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_DOT_LABEL")")")")" deny
check "decide: 行頭の全角空白のおすすめも見る" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_ZEN_REC")")")")" deny
check "decide: コロンまで太字の「**ペア:**」の次の行を読む" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_BOLD_COLON")")")")" none
check "decide: 待ちの項目は見ない" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_WAIT")")")")" none

# --- settings.json の配線（SETTINGS を渡したときだけ）
if [ -n "${SETTINGS:-}" ]; then
  m="$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | contains("board-guard"))) | .matcher' "$SETTINGS")"
  check "Artifact の呼び出しでつないでいる" "$(grep -qE "^($m)$" <<<Artifact && echo yes)" yes
fi

exit "$FAILED"
