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
unset BOARD_GUARD_BOARD_ID
unset BOARD_GUARD_CLAUDE_MD
export YOUR_TURN_CONFIG="$WORK/config.json"
FAILED=0
BOARD="https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"
jq -nc --arg u "$BOARD" '{boardUrl: $u, packs: {pair: true}, decidePairReview: "all"}' >"$YOUR_TURN_CONFIG"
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
check "ask を変えて handledAt が無ければ再送しても止める" "$(decision "$(run "$(call s2 "$T_ASK")")")" deny
check "先の updatedAt を止める" "$(decision "$(run "$(call s3 "$(one update "$D_FUT_UPD")")")")" deny
check "先の updatedAt は再送しても止め続ける" "$(decision "$(run "$(call s3 "$(one update "$D_FUT_UPD")")")")" deny
check "先の handledAt を止める" "$(decision "$(run "$(call s3 "$(one update "$D_FUT_HND")")")")" deny

batch="$(jq -nc --arg u "$BOARD" '{action: "write_db", url: $u, db_op: "batch", writes: [
  {op: "update", collection: "items", doc_id: "ok", data: {detail: "d"}},
  {op: "update", collection: "items", doc_id: "ng", data: {column: "done"}}]}')"
out="$(run "$(call s4 "$batch")")"
check "batch の中の 1 件でも止める" "$(decision "$out")" deny
check "止めた項目の ID を理由に書く" "$(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out" | grep -c '^- ng:')" 1

for field in reply replyNote repliedAt replies userAfter userMovedAt sentAt sentRepliedAt; do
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
check "待ち: 対象の無い waitFor は再送しても止める" "$(decision "$(run "$(call s12 "$(one update "$D_W_VAGUE")")")")" deny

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
D_POST_FULL='{"column":"you","handledAt":"","ask":"PR にレビューを投稿してよいか","detail":"--- 投稿する文面 ---\nLGTM です！CI 通過を確認しました。\n---"}'
D_POST_REF_ONLY='{"column":"you","handledAt":"","ask":"Slack に返信してよいか","detail":"文面は作業のセッションの報告にある"}'
D_POST_NO_SECTION='{"column":"you","handledAt":"","ask":"PR にレビューを投稿してよいか","detail":"LGTM です！CI 通過を確認しました。"}'
D_POST_UA_NO_SECTION='{"column":"you","handledAt":"","ask":"どう進めるか決める","userAction":"Slack に返信して","detail":"お疲れさまです。確認しました。"}'
D_POST_CHOICE_NO_SECTION='{"column":"you","handledAt":"","ask":"どう進めるか決める","choices":["この文面を送信して","やらない"],"detail":"お疲れさまです。確認しました。"}'
D_POST_MULTI_OK='{"column":"you","handledAt":"","ask":"bot 以外の 2 スレッドに返信して","detail":"--- 返信 1 ---\n直しました。\n---\n--- 返信 2 ---\n対象外です。\n---"}'
D_POST_EMPTY_SECTION='{"column":"you","handledAt":"","ask":"PR にコメントを投稿して","detail":"--- 投稿する文面 ---\n---"}'
D_APPROVE_ONLY='{"column":"you","handledAt":"","ask":"approve のレビューを出す","choices":["approve する","やらない"],"detail":"CI 緑、差分 3 行"}'
D_APPROVE_NOBODY='{"column":"you","handledAt":"","ask":"本文なしの approve のレビューを出す","detail":"CI 通過"}'
D_WAIT_REPLY='{"column":"you","handledAt":"","ask":"Slack の返信を待つか決める","choices":["待つ","調べる"],"detail":"相手は休暇中"}'
D_POST_DIFF_OK='{"column":"you","handledAt":"","ask":"PR にコメントを投稿して","detail":"--- 投稿する文面 ---\n--- a/app.py\n+++ b/app.py\n-x\n+y\n---"}'
D_POST_UNCLOSED='{"column":"you","handledAt":"","ask":"PR にコメントを投稿して","detail":"--- 投稿する文面 ---\n確認しました"}'
D_NO_SEND='{"column":"you","handledAt":"","ask":"マージするか決める","choices":["マージする","やらない"],"detail":"CI 緑"}'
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
check "#314: 送信判断の項目で「報告にある」とだけ書いた detail は止める" "$(decision "$(run "$(call s14 "$(one update "$D_POST_REF_ONLY")")")")" deny
check "#314: 送信判断の項目で区切り節の無い detail は止め、区切り節の書き方を示す" "$(decision "$(run "$(call s14 "$(one update "$D_POST_NO_SECTION")")")")|$(run "$(call s14 "$(one update "$D_POST_NO_SECTION")")" | grep -q -- '--- 投稿する文面 ---' && echo hint)" "deny|hint"
check "#314: userAction が送信を求め区切り節が無ければ止める" "$(decision "$(run "$(call s14 "$(one update "$D_POST_UA_NO_SECTION")")")")" deny
check "#314: choices が送信を求め区切り節が無ければ止める" "$(decision "$(run "$(call s14 "$(one update "$D_POST_CHOICE_NO_SECTION")")")")" deny
check "#314: 見出しだけで本文が空の区切り節は止める" "$(decision "$(run "$(call s14 "$(one update "$D_POST_EMPTY_SECTION")")")")" deny
check "#314: 見出し付きで複数件を順に囲んだ detail は通す" "$(decision "$(run "$(call s14 "$(one update "$D_POST_MULTI_OK")")")")" none
check "#314: 本文なしの approve は区切り節が無くても通す" "$(decision "$(run "$(call s14 "$(one update "$D_APPROVE_ONLY")")")")" none
check "#314: 「本文なしの approve」と書いた項目は区切り節が無くても通す" "$(decision "$(run "$(call s14 "$(one update "$D_APPROVE_NOBODY")")")")" none
check "#314: 返信を待つかの判断は送信判断として止めない" "$(decision "$(run "$(call s14 "$(one update "$D_WAIT_REPLY")")")")" none
check "#314: 区切り節の本文に差分（--- a/…）があっても通す" "$(decision "$(run "$(call s14 "$(one update "$D_POST_DIFF_OK")")")")" none
check "#314: 閉じの --- の無い区切り節は止める" "$(decision "$(run "$(call s14 "$(one update "$D_POST_UNCLOSED")")")")" deny
check "#314: 送信判断を求めない項目は区切り節が無くても通す" "$(decision "$(run "$(call s14 "$(one update "$D_NO_SEND")")")")" none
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
from yt.decisions import recommended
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
check "M2: decisions.recommended が番号付き・見出し・太字斜体・次行パターンでも board_guard と整合する" "$rc_parity" "案B|案B|Option A|案B|案B|案B|案B"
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
check "環境変数のボードを、config.json より先に使う" "$(BOARD_GUARD_BOARD_ID=env-board decision "$(BOARD_GUARD_BOARD_ID=env-board run "$(call s6 "$T_ASK2")")")" deny
printf 'やることボード: [board](%s?x=1)\n' "$BOARD" >"$WORK/link.md"
check "BOARD_GUARD_CLAUDE_MD を明示したときは旧形式のリンク行も読む" "$( YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/link.md" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/link.md" run "$(call s7 "$T_ASK")")")" deny
printf 'やることボード: https://claude.ai/code/artifact/old-board\n- YOUR TURN?: https://claude.ai/code/artifact/old-board2\n- YOUR TURN!!!: %s\n' "$BOARD" >"$WORK/both.md"
check "旧形式の新旧の行があれば、新しい名前の行のボードを使う" "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/both.md" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/both.md" run "$(call s9 "$T_ASK")")")" deny
printf 'やることボード: https://claude.ai/code/artifact/old-board\n- YOUR TURN?: %s\n' "$BOARD" >"$WORK/prev.md"
check "旧形式の前の名前どうしでは、YOUR TURN? の行を先に使う" "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/prev.md" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/prev.md" run "$(call s10 "$T_ASK")")")" deny
check "ボードが決まっていなければ何もしない" "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/none.md" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" BOARD_GUARD_CLAUDE_MD="$WORK/none.md" run "$(call s8 "$T_ASK")")")" none

# --- decide のおすすめ（「残す先:」のある項目）と構造化 pair 欄 JSON の検証 ---
DEC_BASE='おすすめ: 案 B にする\n根拠: `docs/ops.md:12` に前提がある\n読んだもの: docs/ops.md\n残す先: 設計の文書の監視の節'
dec() { printf '{"column":"you","handledAt":"","detail":"%s"}' "$1"; }
dcheck() { check "decide: $1" "$(decision "$(run "$(call s20 "$(one update "$(dec "$2")")")")")" "$3"; }
dcheck "pair が無ければ止める" "$DEC_BASE" deny
dcheck "英語の Record to: で decide と見分ける" 'Recommended: option B\nEvidence: `docs/ops.md:12`\nSources: docs/ops.md\nRecord to: design doc' deny
dcheck "「・ 残す先:」でも decide と見分ける" 'おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n・ 残す先: Issue' deny
dcheck "残す先の無い項目（build・PR）は見ない" 'おすすめ: マージする\n根拠: CI 通過、PR #3\n読んだもの: PR #3' none
D_DEC_NULLCOL='{"column":null,"rank":1,"rankReason":"r","handledAt":"","detail":"おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue"}'
check "decide: column が null の set は、ボードが TODO に出すので見る" "$(decision "$(run "$(call s20 "$(one set "$D_DEC_NULLCOL")")")")" deny
D_DEC_WAIT='{"column":"waiting","handledAt":"","waitFor":"owner/repo#3","detail":"おすすめ: 案 B\n残す先: Issue"}'
D_DEC_YOU_WAITFOR='{"column":"you","handledAt":"","waitFor":"owner/repo#3","detail":"おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue"}'
D_DEC_NOCOL='{"rank":1,"rankReason":"r","handledAt":"","detail":"おすすめ: 案 B\n根拠: `docs/ops.md:12`\n読んだもの: docs/ops.md\n残す先: Issue"}'
check "decide: 同じ項目は再送しても止め続ける" "$(decision "$(run "$(call s20 "$(one update "$(dec "$DEC_BASE")")")")")" deny
check "decide: column が you なら waitFor が残っていても見る" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_YOU_WAITFOR")")")")" deny
check "decide: 列を書かない update は、WAITING かもしれないので見ない" "$(decision "$(run "$(call s21 "$(one update "$D_DEC_NOCOL")")")")" none
check "decide: 列を書かない set は TODO なので見る" "$(decision "$(run "$(call s20 "$(one set "$D_DEC_NOCOL")")")")" deny
check "decide: 待ちの項目は見ない" "$(decision "$(run "$(call s20 "$(one update "$D_DEC_WAIT")")")")" none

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

# --- v4.2.0: decidePairReview 既定 "off"（強制しない）と "all" / "auto" 明示指定 ---
mkdir -p "$WORK/cfg-default" "$WORK/cfg-prof-pair" "$WORK/cfg-pair-auto" "$WORK/cfg-force-all"
jq -nc --arg u "$BOARD" '{boardUrl: $u}' >"$WORK/cfg-default/config.json"
jq -nc --arg u "$BOARD" '{boardUrl: $u}' >"$WORK/cfg-prof-pair/config.json"
printf '# profile\n- 外部モデル（pair）: 使う\n' >"$WORK/cfg-prof-pair/profile.md"
jq -nc --arg u "$BOARD" '{boardUrl: $u, packs: {pair: true}, decidePairReview: "auto"}' >"$WORK/cfg-pair-auto/config.json"
jq -nc --arg u "$BOARD" '{boardUrl: $u, packs: {pair: false}, decidePairReview: "all"}' >"$WORK/cfg-force-all/config.json"
D_DEC_NO_PAIR="$(jq -nc --arg det "$(printf '%b' "$DEC_BASE")" '{column:"you",handledAt:"",detail:$det}')"
check "v4.2.0: 既定環境（decidePairReview 未指定=off）では pair 欠落の decide 項目を通す" \
  "$(decision "$(YOUR_TURN_CONFIG="$WORK/cfg-default/config.json" run "$(call s25a "$(one update "$D_DEC_NO_PAIR")")")")" none
check "v4.2.0: profile.md で外部モデル（pair）が「使う」でも decidePairReview 未指定なら pair 欠落を通す" \
  "$(decision "$(YOUR_TURN_CONFIG="$WORK/cfg-prof-pair/config.json" run "$(call s25b "$(one update "$D_DEC_NO_PAIR")")")")" none
check "v4.2.0: packs.pair=false でも decidePairReview=all 明示時は pair 欠落を止める" \
  "$(decision "$(YOUR_TURN_CONFIG="$WORK/cfg-force-all/config.json" run "$(call s25c "$(one update "$D_DEC_NO_PAIR")")")")" deny
check "v4.2.0: packs.pair=true かつ decidePairReview=auto 明示時は pair 欠落を止める" \
  "$(decision "$(YOUR_TURN_CONFIG="$WORK/cfg-pair-auto/config.json" run "$(call s25 "$(one update "$D_DEC_NO_PAIR")")")")" deny

# --- v3.3.21: session_id 空・ドット入りでも hard deny を実行し、読取不可 file_path は fail-closed（exit 1） ---
D_BAD_REPLY='{"reply":"偽造"}'
check "v3.3.21: session_id が空やドット入りでも返事欄書き込みを hard deny する" \
  "$(decision "$(run "$(call "" "$(one update "$D_BAD_REPLY")")")")|$(decision "$(run "$(call "sess.v1" "$(one update "$D_BAD_REPLY")")")")" "deny|deny"
bg_bad_fp_req="$(call s26 "$(jq -nc --arg u "$BOARD" '{action: "write_db", url: $u, db_op: "update", collection: "items", doc_id: "x", file_path: "/nonexistent/board-doc.json"}')")" || bg_bad_fp_req=""
bg_bad_fp_rc="$(rc=0; [ -n "$bg_bad_fp_req" ] || { echo "bad-input"; exit 0; }; run "$bg_bad_fp_req" >/dev/null 2>&1 || rc=$?; echo "$rc")"
check "v3.3.21: write_db の file_path が読めないときはスキップせず fail-closed（exit 1）にする" "$bg_bad_fp_rc" "1"

# --- v3.4.0 & v5.0.0: __delete__ (set拒否/update許可・rank:null許可)・PR番号不一致阻止・external_post 全文強制・スナップショット連動直 write_db・domain/stopReason 検証 ---
D_SET_DEL='{"column":"you","rank":1,"rankReason":"r","handledAt":"","choices":["A"],"pair":{"peer":{"__delete__":true}},"url":"https://github.com/acme/app/pull/1","detail":"ok"}'
D_UPD_DEL='{"column":"you","handledAt":"","choices":["A"],"pair":{"peer":"Codex","verdict":"指摘なし","unreached":{"__delete__":true}},"url":"https://github.com/acme/app/pull/1","detail":"ok"}'
D_SET_RANK_NULL='{"column":"done","handledAt":"","rank":null,"rankReason":"","detail":"ok"}'
Req_RECEIPT_DEL="$(call s27 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"set",collection:"items",doc_id:"_receipt",data:{sources:[],stale:{"__delete__":true}}}')")"
check "v3.4.0: op=set で __delete__（_receipt 含む）は hard deny し、rank:null の op=set と op=update の __delete__ は通す" \
  "$(decision "$(run "$(call s27 "$(one set "$D_SET_DEL")")")")|$(decision "$(run "$Req_RECEIPT_DEL")")|$(decision "$(run "$(call s27 "$(one set "$D_SET_RANK_NULL")")")")|$(decision "$(run "$(call s27 "$(one update "$D_UPD_DEL")")")")" "deny|deny|none|none"

Req_PR_PIGGY="$(call s27 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-my-app-381",data:{column:"you",handledAt:"",url:"https://github.com/acme/my-app/pull/383",choices:["マージする","やらない"],detail:"ok"}}')")"
Req_CB_REJECT="$(call s27 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"set",collection:"items",doc_id:"pr-my-app-381",data:{column:"you",rank:1,rankReason:"r",handledAt:"",url:"https://github.com/acme/my-app/pull/381",choices:["コメント投稿","やらない"],choiceBindings:{"コメント投稿":{action:"external_post",target:"acme/my-app#381"}},detail:"投稿文全文"}}')")"
check "v5.0.0: pr-*-381 項目への別 PR (#383) url 相乗りおよび廃止済み choiceBindings 混入を hard deny する" \
  "$(decision "$(run "$Req_PR_PIGGY")")|$(decision "$(run "$Req_CB_REJECT")")" "deny|deny"

D_DOM_EXT_NOPATH='{"column":"you","rank":1,"rankReason":"r","handledAt":"","url":"https://github.com/acme/app/pull/1","domain":"external_post","stopReason":"external","ask":"どうする？","choices":["送る","やらない"],"detail":"/tmp/body.md"}'
D_DOM_EXT_WAIT_BYPASS='{"column":"you","rank":1,"rankReason":"r","waitFor":"2026-12-20","handledAt":"","url":"https://github.com/acme/app/pull/1","domain":"external_post","stopReason":"external","ask":"どうする？","choices":["送る","やらない"],"detail":"/tmp/body.md"}'
D_DOM_EXT_OK='{"column":"you","rank":1,"rankReason":"r","handledAt":"","url":"https://github.com/acme/app/pull/1","domain":"external_post","stopReason":"external","ask":"どうする？","choices":["送る","やらない"],"detail":"投稿する本文の全文です。"}'
check "v5.0.0: domain=external_post で detail がパスのみ（waitFor 残存の column=you 含む）なら hard deny し全文なら通す" \
  "$(decision "$(run "$(call s27 "$(one set "$D_DOM_EXT_NOPATH")")")")|$(decision "$(run "$(call s27 "$(one set "$D_DOM_EXT_WAIT_BYPASS")")")")|$(decision "$(run "$(call s27 "$(one set "$D_DOM_EXT_OK")")")")" "deny|deny|none"

mkdir -p "$WORK/snap-board/items" "$WORK/snap-state"
cat >"$WORK/snap-board/items/pr-acme-app-50.json" <<'EOF'
{"column":"you","url":"https://github.com/acme/app/pull/50","domain":"external_post","stopReason":"external","ask":"PR にコメントを投稿してよいか","choices":["旧案","やらない"],"detail":"--- 投稿する文面 ---\n元の投稿文全文です。\n---","handledAt":""}
EOF
cat >"$WORK/snap-board/items/pr-acme-app-51.json" <<'EOF'
{"column":"you","url":"https://github.com/acme/app/pull/51","domain":"pr_review","stopReason":"external","ask":"どう進める？","choices":["送信する","やらない"],"detail":"おすすめ: 送信する\n根拠: PR #51\n読んだもの: https://github.com/acme/app/pull/51\n--- 返信文 ---\n元の返信文\n---","reply":"送信する","repliedAt":"2026-12-16T01:00:00Z","handledAt":""}
EOF
BOARD_GUARD_STATE_DIR="$WORK/snap-state" python3 -B "$YT" board pending --board "$WORK/snap-board" >/dev/null
Req_WIPE_DET="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-50",data:{detail:"/tmp/only-path.md"}}')")"
Req_SET_EXISTING="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"set",collection:"items",doc_id:"pr-acme-app-50",data:{column:"you",rank:1,rankReason:"r",handledAt:"",detail:"上書き"}}')")"
Req_BAD_DOM="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-50",data:{domain:"unknown_dom"}}')")"
Req_BAD_SR="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-50",data:{stopReason:"unknown_sr"}}')")"
Req_OK_SCOPE="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-50",data:{handledAt:"",choices:["新案","やらない"],domain:"design_policy",stopReason:"scope"}}')")"
Req_DEL_UNHANDLED="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"delete",collection:"items",doc_id:"pr-acme-app-51"}')")"
Req_SWAP_DRAFT="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-51",data:{handledAt:"",detail:"おすすめ: 送信する\n根拠: PR #51\n読んだもの: https://github.com/acme/app/pull/51\n--- 返信文 ---\n差し替えた返信文\n---"}}')")"
check "v5.0.0: スナップショット連動で直 write_db の下書きパス化・既存項目への op=set・不正 domain/stopReason・未処理返事 delete・回答後 --- 下書き差し替えを止め、scope 更新を通す" \
  "$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_WIPE_DET")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_SET_EXISTING")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_BAD_DOM")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_BAD_SR")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_DEL_UNHANDLED")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_SWAP_DRAFT")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_OK_SCOPE")")" \
  "deny|deny|deny|deny|deny|deny|none"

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

# --- v5.0.3: 未対応 op (str_replace 等) の fail-closed 拒否、handledAt 巻き戻し拒否、未処理返事の state/url 差し替え拒否 ---
mkdir -p "$WORK/v503-board/items" "$WORK/v503-state"
cat >"$WORK/v503-board/items/pr-acme-app-60.json" <<'EOF'
{"column":"you","url":"https://github.com/acme/app/pull/60","state":"sha-old","ask":"マージする？","choices":["マージする","やらない"],"detail":"おすすめ: マージする\n根拠: PR #60\n読んだもの: https://github.com/acme/app/pull/60","reply":"マージする","repliedAt":"2026-12-18T02:00:00Z","handledAt":"2026-12-18T01:00:00Z"}
EOF
BOARD_GUARD_STATE_DIR="$WORK/v503-state" python3 -B "$YT" board pending --board "$WORK/v503-board" >/dev/null
Req_STR_REP="$(call s50 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"str_replace",collection:"items",doc_id:"pr-acme-app-60",old_str:"sha-old",new_str:"sha-new"}')")"
Req_ROLLBACK_HND="$(call s50 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-60",data:{handledAt:""}}')")"
Req_SWAP_STATE="$(call s50 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-60",data:{state:"sha-new"}}')")"
check "v5.0.3: 未対応 db_op (str_replace)・handledAt 巻き戻し・未処理返事あり項目の state 差し替えをすべて hard deny する" \
  "$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/v503-state" run "$Req_STR_REP")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/v503-state" run "$Req_ROLLBACK_HND")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/v503-state" run "$Req_SWAP_STATE")")" \
  "deny|deny|deny"

# 直接 write_db で人の操作（userAction）を残したまま WAITING に置く書き込みを止める
D_UA_WAIT="{\"column\":\"waiting\",\"ask\":\"マージ待ち\",\"waitFor\":\"CI\",\"userAction\":\"スレッドを resolve する\",\"handledAt\":\"$PAST\",\"updatedAt\":\"$PAST\"}"
D_UA_TODO="{\"column\":\"you\",\"ask\":\"スレッドを resolve する\",\"userAction\":\"スレッドを resolve する\",\"rank\":1,\"rankReason\":\"r\",\"handledAt\":\"$PAST\",\"updatedAt\":\"$PAST\"}"
check "userAction を残したまま WAITING に置く直接書き込みを止める" "$(decision "$(run "$(call s-ua1 "$(one set "$D_UA_WAIT")")")")" deny
check "userAction を ask に書いた TODO の直接書き込みは通す" "$(decision "$(run "$(call s-ua2 "$(one set "$D_UA_TODO")")")")" none

# #315: 直接 write_db でも、見出しの行に出せない ask（改行・URL・コード・120 字超え）と、区切り行の無い表の detail を止める
D_HL_NL="{\"column\":\"you\",\"ask\":\"手順:\\n1. 開く\",\"rank\":1,\"rankReason\":\"r\",\"handledAt\":\"$PAST\",\"updatedAt\":\"$PAST\"}"
D_HL_TBL="{\"column\":\"you\",\"ask\":\"表を確かめる\",\"detail\":\"| a | b |\\n| 1 | 2 |\",\"rank\":1,\"rankReason\":\"r\",\"handledAt\":\"$PAST\",\"updatedAt\":\"$PAST\"}"
D_HL_OK="{\"column\":\"you\",\"ask\":\"表を確かめる\",\"detail\":\"| a | b |\\n|---|---|\\n| 1 | 2 |\",\"rank\":1,\"rankReason\":\"r\",\"handledAt\":\"$PAST\",\"updatedAt\":\"$PAST\"}"
check "#315: 改行を含む ask の直接書き込みを止める" "$(decision "$(run "$(call s-hl1 "$(one set "$D_HL_NL")")")")" deny
check "#315: 区切り行の無い表を含む detail の直接書き込みを止める" "$(decision "$(run "$(call s-hl2 "$(one set "$D_HL_TBL")")")")" deny
check "#315: 短い ask と区切り行のある表の直接書き込みは通す" "$(decision "$(run "$(call s-hl3 "$(one set "$D_HL_OK")")")")" none

D_HL_UPD="{\"ask\":\"https://example.com/x を開く\",\"handledAt\":\"$PAST\"}"
check "#315: 手元に書き出しが無い update でも、URL を含む ask の直接書き込みを止める" "$(decision "$(run "$(call s-hl4 "$(one update "$D_HL_UPD")")")")" deny
exit "$FAILED"
