#!/bin/bash
#
# yt hook board-guard のテスト。フックに渡る JSON を流し、止めるかを確かめる。
#   bash tests/yt-board-guard.test.sh
#   LC_ALL=en_US.UTF-8 TEST_BASH=/bin/bash /bin/bash tests/yt-board-guard.test.sh   # macOS 標準の bash 3.2 で
set -u
unset CDPATH

YT="$(cd "$(dirname "$0")/.." && pwd)/scripts/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export STOP_LOG_FILE="$WORK/stop-log.jsonl"  # フックが止めた記録を実際の置き場へ書かない
export BOARD_GUARD_STATE_DIR="$WORK/state"
export YOUR_TURN_STATE_DIR="$WORK/yt-state"
unset BOARD_GUARD_BOARD_ID
export YOUR_TURN_CONFIG="$WORK/config.json"
FAILED=0
BOARD="https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"
jq -nc --arg u "$BOARD" '{boardUrl: $u}' >"$YOUR_TURN_CONFIG"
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
check "待ち: セッション ID だけでは元の置き場を読み直せないので止める" "$(decision "$(run "$(call s12 "$(one update "$D_W_SESSION")")")")" deny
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

D_FUT_OFFSET='{"detail":"d","updatedAt":"2999-01-01T00:00:00+09:00"}'
check "+09:00 オフセット付きの未来時刻もクラッシュせず止める" "$(decision "$(run "$(call s14 "$(one update "$D_FUT_OFFSET")")")")" deny

# --- ボードの決め方
T_ASK2="$(one update "$D_ASK" https://claude.ai/code/artifact/env-board)"
check "未キッティング（config.json 無し）では何もしない" \
  "$(YOUR_TURN_CONFIG="$WORK/no-config.json" decision "$(YOUR_TURN_CONFIG="$WORK/no-config.json" run "$(call s16 "$T_ASK")")")" none
jq -nc --arg u "${BOARD}?x=1" '{boardUrl: $u}' >"$WORK/q-config.json"
check "config.json の boardUrl にクエリが付いていても読む" \
  "$(YOUR_TURN_CONFIG="$WORK/q-config.json" decision "$(YOUR_TURN_CONFIG="$WORK/q-config.json" run "$(call s17 "$T_ASK")")")" deny
printf '{"boardUrl":""}\n' >"$WORK/empty-url-config.json"
check "config.json の boardUrl が空なら何もしない" \
  "$(YOUR_TURN_CONFIG="$WORK/empty-url-config.json" decision "$(YOUR_TURN_CONFIG="$WORK/empty-url-config.json" run "$(call s18 "$T_ASK")")")" none
check "環境変数のボードを、config.json より先に使う" "$(BOARD_GUARD_BOARD_ID=env-board decision "$(BOARD_GUARD_BOARD_ID=env-board run "$(call s6 "$T_ASK2")")")" deny

# --- decide のおすすめ（「残す先:」のある項目）は、ほかの項目と同じ検査だけを受ける ---
DEC_BASE='おすすめ: 案 B にする\n根拠: `docs/ops.md:12` に前提がある\n読んだもの: docs/ops.md\n残す先: 設計の文書の監視の節'
dec() { printf '{"column":"you","handledAt":"","detail":"%s"}' "$1"; }
check "decide: 残す先のある項目に、レビューの記録欄を求めない" "$(decision "$(run "$(call s20 "$(one update "$(dec "$DEC_BASE")")")")")" none
D_OLD_PAIR="$(jq -nc --arg det "$(printf '%b' "$DEC_BASE")" '{column:"you",handledAt:"",detail:$det,pair:{peer:"self",verdict:"x"}}')"
check "decide: 廃止した pair 欄が書かれていても中身を検査しない" "$(decision "$(run "$(call s22 "$(one update "$D_OLD_PAIR")")")")" none

# --- Issue #143: ISO epoch 比較・fail-closed ---
mkdir -p "$WORK/iso143-board/items" "$WORK/iso143-state"
cat >"$WORK/iso143-board/items/x.json" <<'EOF'
{"column":"you","ask":"旧","choices":["A"],"reply":"A","repliedAt":"2026-12-12T00:00:00.500Z","handledAt":"2026-12-12T00:00:00Z"}
EOF
BOARD_GUARD_STATE_DIR="$WORK/iso143-state" python3 -B "$YT" board waiting --board "$WORK/iso143-board" >/dev/null
D_HND_TZ_OK='{"ask":"新","handledAt":"2026-12-12T09:00:00.500+09:00"}'
D_HND_SUBSEC_DENY='{"ask":"新","handledAt":"2026-12-12T00:00:00Z"}'
check "Issue#143: handledAt == repliedAt(+09:00 と .500Z) は epoch 比較で通し、サブ秒遅れは deny する" \
  "$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/iso143-state" run "$(call s23 "$(one update "$D_HND_SUBSEC_DENY")")")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/iso143-state" run "$(call s23 "$(one update "$D_HND_TZ_OK")")")")" "deny|none"
bg_bad_rc="$(BOARD_GUARD_BOARD_ID="board-test" BOARD_GUARD_STATE_DIR="$WORK/bg-bad" python3 -B "$YT" hook board-guard <<<"{" >/dev/null 2>&1; echo "$?")"
bg_empty_rc="$(BOARD_GUARD_BOARD_ID="board-test" BOARD_GUARD_STATE_DIR="$WORK/bg-bad" python3 -B "$YT" hook board-guard </dev/null >/dev/null 2>&1; echo "$?")"
bg_null_rc="$(BOARD_GUARD_BOARD_ID="board-test" BOARD_GUARD_STATE_DIR="$WORK/bg-bad" python3 -B "$YT" hook board-guard <<<"null" >/dev/null 2>&1; echo "$?")"
check "Issue#143: 不正 JSON・空入力・null 入力時は fail-closed（exit 1）になる" "${bg_bad_rc}|${bg_empty_rc}|${bg_null_rc}" "1|1|1"

# --- recommendedChoice は choices の 1 つ ---
D_REC_WITH_CHOICE='{"column":"you","rank":1,"rankReason":"r","handledAt":"","choices":["案A","案B"],"recommendedChoice":"案A","detail":"d"}'
check "recommendedChoice が choices と一致していれば通す" "$(decision "$(run "$(call s24 "$(one set "$D_REC_WITH_CHOICE")")")")" none
D_REC_BAD_CHOICE='{"column":"you","rank":1,"rankReason":"r","handledAt":"","choices":["案A","案B"],"recommendedChoice":"存在しない","detail":"d"}'
check "recommendedChoice が choices に含まれなければ hard deny" "$(decision "$(run "$(call s24 "$(one set "$D_REC_BAD_CHOICE")")")")" deny

# --- v3.3.21: session_id 空・ドット入りでも hard deny を実行し、読取不可 file_path は fail-closed（exit 1） ---
D_BAD_REPLY='{"reply":"偽造"}'
check "v3.3.21: session_id が空やドット入りでも返事欄書き込みを hard deny する" \
  "$(decision "$(run "$(call "" "$(one update "$D_BAD_REPLY")")")")|$(decision "$(run "$(call "sess.v1" "$(one update "$D_BAD_REPLY")")")")" "deny|deny"
bg_bad_fp_req="$(call s26 "$(jq -nc --arg u "$BOARD" '{action: "write_db", url: $u, db_op: "update", collection: "items", doc_id: "x", file_path: "/nonexistent/board-doc.json"}')")" || bg_bad_fp_req=""
bg_bad_fp_rc="$(rc=0; [ -n "$bg_bad_fp_req" ] || { echo "bad-input"; exit 0; }; run "$bg_bad_fp_req" >/dev/null 2>&1 || rc=$?; echo "$rc")"
check "v3.3.21: write_db の file_path が読めないときはスキップせず fail-closed（exit 1）にする" "$bg_bad_fp_rc" "1"

# --- v3.4.0 & v5.0.0: __delete__ (set拒否/update許可・rank:null許可)・PR番号不一致阻止・スナップショット連動直 write_db・stopReason 検証 ---
D_SET_DEL='{"column":"you","rank":1,"rankReason":"r","handledAt":"","choices":["A"],"choiceWork":{"A":{"__delete__":true}},"url":"https://github.com/acme/app/pull/1","detail":"ok"}'
D_UPD_DEL='{"column":"you","handledAt":"","choices":["A"],"choiceWork":{"A":"pr-fix","B":{"__delete__":true}},"url":"https://github.com/acme/app/pull/1","detail":"ok"}'
D_SET_RANK_NULL='{"column":"done","handledAt":"","rank":null,"rankReason":"","detail":"ok"}'
Req_RECEIPT_DEL="$(call s27 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"set",collection:"items",doc_id:"_receipt",data:{sources:[],stale:{"__delete__":true}}}')")"
check "v3.4.0: op=set で __delete__（_receipt 含む）は hard deny し、rank:null の op=set と op=update の __delete__ は通す" \
  "$(decision "$(run "$(call s27 "$(one set "$D_SET_DEL")")")")|$(decision "$(run "$Req_RECEIPT_DEL")")|$(decision "$(run "$(call s27 "$(one set "$D_SET_RANK_NULL")")")")|$(decision "$(run "$(call s27 "$(one update "$D_UPD_DEL")")")")" "deny|deny|none|none"

Req_PR_PIGGY="$(call s27 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-my-app-381",data:{column:"you",handledAt:"",url:"https://github.com/acme/my-app/pull/383",choices:["マージする","やらない"],detail:"ok"}}')")"
check "v5.0.0: pr-*-381 項目への別 PR (#383) url 相乗りを hard deny する" \
  "$(decision "$(run "$Req_PR_PIGGY")")" "deny"

mkdir -p "$WORK/snap-board/items" "$WORK/snap-state"
cat >"$WORK/snap-board/items/pr-acme-app-50.json" <<'EOF'
{"column":"you","url":"https://github.com/acme/app/pull/50","domain":"external_post","stopReason":"external","ask":"PR にコメントを投稿してよいか","choices":["旧案","やらない"],"detail":"--- 投稿する文面 ---\n元の投稿文全文です。\n---","handledAt":""}
EOF
cat >"$WORK/snap-board/items/pr-acme-app-51.json" <<'EOF'
{"column":"you","url":"https://github.com/acme/app/pull/51","domain":"pr_review","stopReason":"external","ask":"どう進める？","choices":["送信する","やらない"],"detail":"おすすめ: 送信する\n根拠: PR #51\n読んだもの: https://github.com/acme/app/pull/51\n--- 返信文 ---\n元の返信文\n---","reply":"送信する","repliedAt":"2026-12-16T01:00:00Z","handledAt":""}
EOF
BOARD_GUARD_STATE_DIR="$WORK/snap-state" python3 -B "$YT" board waiting --board "$WORK/snap-board" >/dev/null
Req_SET_EXISTING="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"set",collection:"items",doc_id:"pr-acme-app-50",data:{column:"you",rank:1,rankReason:"r",handledAt:"",detail:"上書き"}}')")"
Req_BAD_DOM="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-50",data:{domain:"unknown_dom"}}')")"
Req_BAD_SR="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-50",data:{stopReason:"unknown_sr"}}')")"
Req_OK_SCOPE="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-50",data:{handledAt:"",choices:["新案","やらない"],domain:"design_policy",stopReason:"scope"}}')")"
Req_DEL_UNHANDLED="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"delete",collection:"items",doc_id:"pr-acme-app-51"}')")"
Req_SWAP_DRAFT="$(call s28 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-51",data:{handledAt:"",detail:"おすすめ: 送信する\n根拠: PR #51\n読んだもの: https://github.com/acme/app/pull/51\n--- 返信文 ---\n差し替えた返信文\n---"}}')")"
check "v5.0.0: スナップショット連動で既存項目への op=set・不正 stopReason・未処理返事 delete・回答後 --- 下書き差し替えを止め、使わない欄（domain）と scope 更新は通す" \
  "$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_SET_EXISTING")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_BAD_DOM")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_BAD_SR")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_DEL_UNHANDLED")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_SWAP_DRAFT")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/snap-state" run "$Req_OK_SCOPE")")" \
  "deny|none|deny|deny|deny|none"

# --- settings.json の配線（SETTINGS を渡したときだけ）
if [ -n "${SETTINGS:-}" ]; then
  m="$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | contains("board-guard"))) | .matcher' "$SETTINGS")"
  check "Artifact の呼び出しでつないでいる" "$(grep -qE "^($m)$" <<<Artifact && echo yes)" yes
fi

# --- v5.0.3: 未対応 op (str_replace 等) の fail-closed 拒否、handledAt 巻き戻し拒否、未処理返事の state/url 差し替え拒否 ---
mkdir -p "$WORK/v503-board/items" "$WORK/v503-state"
cat >"$WORK/v503-board/items/pr-acme-app-60.json" <<'EOF'
{"column":"you","url":"https://github.com/acme/app/pull/60","state":"sha-old","ask":"マージする？","choices":["マージする","やらない"],"detail":"おすすめ: マージする\n根拠: PR #60\n読んだもの: https://github.com/acme/app/pull/60","reply":"マージする","repliedAt":"2026-12-18T02:00:00Z","handledAt":"2026-12-18T01:00:00Z"}
EOF
BOARD_GUARD_STATE_DIR="$WORK/v503-state" python3 -B "$YT" board waiting --board "$WORK/v503-board" >/dev/null
Req_STR_REP="$(call s50 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"str_replace",collection:"items",doc_id:"pr-acme-app-60",old_str:"sha-old",new_str:"sha-new"}')")"
Req_ROLLBACK_HND="$(call s50 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-60",data:{handledAt:""}}')")"
Req_SWAP_STATE="$(call s50 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"pr-acme-app-60",data:{state:"sha-new"}}')")"
check "v5.0.3: 未対応 db_op (str_replace)・handledAt 巻き戻し・未処理返事あり項目の state 差し替えをすべて hard deny する" \
  "$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/v503-state" run "$Req_STR_REP")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/v503-state" run "$Req_ROLLBACK_HND")")|$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/v503-state" run "$Req_SWAP_STATE")")" \
  "deny|deny|deny"

# --- v12.0.0: PreToolUse 通過後に write_db が失敗した場合でも .handled.json が先行更新されず未処理返事保護が維持される ---
mkdir -p "$WORK/v12-board/items" "$WORK/v12-state"
cat >"$WORK/v12-board/items/item-70.json" <<'EOF'
{"column":"you","ask":"やる？","choices":["やる","やめる"],"reply":"やる","repliedAt":"2026-12-20T01:00:00Z","handledAt":""}
EOF
BOARD_GUARD_STATE_DIR="$WORK/v12-state" python3 -B "$YT" board waiting --board "$WORK/v12-board" >/dev/null
Req_HND_PASS="$(call s70 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"item-70",data:{column:"done",ask:"完了",handledAt:"2026-12-20T01:00:00Z"}}')")"
# write_db が実際には反映されず再度 read_db（board waiting）が旧状態を読んだ想定で再同期し、handledAt 無しの ask 上書きが deny され続けることを確認
pass1="$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/v12-state" run "$Req_HND_PASS")")"
BOARD_GUARD_STATE_DIR="$WORK/v12-state" python3 -B "$YT" board waiting --board "$WORK/v12-board" >/dev/null
Req_OVERWRITE_NO_HND="$(call s70 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"item-70",data:{ask:"無断上書き",handledAt:""}}')")"
deny2="$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/v12-state" run "$Req_OVERWRITE_NO_HND")")"
check "v12.0.0: PreToolUse で .handled.json を先行更新せず、実 DB 未反映なら未処理返事の上書きを deny し続ける" "${pass1}|${deny2}" "none|deny"

# 再オープン直後の古い退避 delete 拒否、退避後の同 ID 再作成
cat >"$WORK/v12-board/items/done-reopen.json" <<'EOF'
{"column":"done","ask":"旧完了","repliedAt":"2026-12-10T01:00:00Z","handledAt":"2026-12-10T01:00:00Z"}
EOF
BOARD_GUARD_STATE_DIR="$WORK/v12-state" python3 -B "$YT" board waiting --board "$WORK/v12-board" >/dev/null
Req_REOPEN="$(call s71 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"done-reopen",data:{column:"you",ask:"再開した？",choices:["はい"],rank:1,rankReason:"r",handledAt:"2026-12-10T01:00:00Z"}}')")"
Req_STALE_DEL="$(call s71 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"delete",collection:"items",doc_id:"done-reopen"}')")"
reopen_dec="$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/v12-state" run "$Req_REOPEN")")"
del_after_reopen="$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/v12-state" run "$Req_STALE_DEL")")"
# 退避後に同 ID で返事なしの新規項目として再作成された書き出しを読んだあとは handledAt: "" で ask 更新できる
cat >"$WORK/v12-board/items/done-reopen.json" <<'EOF'
{"column":"you","ask":"再作成","choices":["A"],"handledAt":""}
EOF
BOARD_GUARD_STATE_DIR="$WORK/v12-state" python3 -B "$YT" board waiting --board "$WORK/v12-board" >/dev/null
Req_RECREATED_UPD="$(call s71 "$(jq -nc --arg u "$BOARD" '{action:"write_db",url:$u,db_op:"update",collection:"items",doc_id:"done-reopen",data:{ask:"再作成後の更新",handledAt:""}}')")"
recreated_dec="$(decision "$(BOARD_GUARD_STATE_DIR="$WORK/v12-state" run "$Req_RECREATED_UPD")")"
check "v12.0.0: 再オープン直後の古い delete 拒否・退避後の同 ID 再作成が成立する" \
  "${reopen_dec}|${del_after_reopen}|${recreated_dec}" "none|deny|none"

exit "$FAILED"
