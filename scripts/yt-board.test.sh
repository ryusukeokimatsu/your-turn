#!/bin/bash
#
# yt board のテスト。書き出したボードのフォルダを一時フォルダに置いて、出力を確かめる。
#   bash scripts/yt-board.test.sh
set -u
unset CDPATH

YT="$(cd "$(dirname "$0")" && pwd)/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export STOP_LOG_FILE="$WORK/stop-log.jsonl"  # フックが止めた記録を実際の置き場へ書かない
export YOUR_TURN_STATE_DIR="$WORK/state"
FAILED=0
check() {
  if grep -qF -- "$3" <<<"$2"; then r=yes; else r=no; fi
  if [ "$r" = "$4" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want %s: %s\n  got: %s\n' "$1" "$4" "$3" "$2"
    FAILED=1
  fi
}

B="$WORK/board"
mkdir -p "$B"
# 履歴があり、handledAt より後の返事が 2 つある項目
cat >"$B/pr-a-1.json" <<'J'
{"title":"PR A","column":"you","ask":"マージするか","choices":["マージする","待つ"],"state":"s2","source":"board","url":"https://github.com/o/a/pull/1",
 "reply":"マージする","replyNote":"","repliedAt":"2026-12-02T02:00:00Z","handledAt":"2026-12-02T00:00:00Z",
 "replies":[{"repliedAt":"2026-12-02T00:00:00Z","reply":"待つ","replyNote":"","state":"s1"},
            {"repliedAt":"2026-12-02T01:00:00Z","reply":"","replyNote":"1 行目\n2 行目","state":"s1"},
            {"repliedAt":"2026-12-02T02:00:00Z","reply":"マージする","replyNote":"","state":"s2"}]}
J
# 履歴の無い以前の項目（out_dir の形が {"data": ...} のとき）
echo '{"data":{"title":"B","column":"you","ask":"返す","reply":"","replyNote":"返した","repliedAt":"2026-12-02T03:00:00Z","state":"t1"}}' >"$B/slack-b.json"
# 進め終えた項目
echo '{"title":"C","column":"waiting","ask":"レビュー待ち","waitFor":"approve","repliedAt":"2026-12-01T00:00:00Z","handledAt":"2026-12-01T00:00:00Z","updatedAt":"2026-12-01T05:00:00Z"}' >"$B/pr-c-3.json"
echo '{"title":"D","column":"waiting","ask":"CI 待ち","waitFor":"CI","updatedAt":"2026-12-02T05:00:00Z"}' >"$B/pr-d-4.json"

out="$(python3 -B "$YT" board pending --board "$B")"
check "handledAt より前の返事は出さない" "$out" $'pr-a-1\t2026-12-02T00:00:00Z' no
check "履歴の返事を古い順に出し、改行を ⏎ にする" "$(head -n 1 <<<"$out")" $'pr-a-1\t2026-12-02T01:00:00Z\t\t1 行目⏎2 行目\ts1' yes
check "返事をしたときの state を出す" "$out" $'pr-a-1\t2026-12-02T02:00:00Z\tマージする\t\ts2' yes
check "履歴の無い項目は最新の返事を出す" "$out" $'slack-b\t2026-12-02T03:00:00Z\t\t返した\tt1' yes
check "進め終えた項目は出さない" "$out" 'pr-c-3' no

out="$(python3 -B "$YT" board waiting --board "$B")"
check "WAITING を新しい順に出す" "$(head -n 1 <<<"$out")" $'pr-d-4\tCI 待ち\tCI' yes
check "WAITING だけを出す" "$out" 'pr-a-1' no

cat >"$WORK/changes.json" <<'J'
{"pr-a-1": {"column": "waiting", "ask": "マージした。リリースを待つ", "waitFor": "リリースの告知", "handled": true},
 "slack-b": {"column": "done", "ask": "返した", "doneBy": "user", "handled": "2026-12-02T03:00:00Z"},
 "issue-new": {"title": "新しい Issue", "column": "you", "ask": "始めるか", "choices": ["始める"], "rank": 1, "rankReason": "期限が 12/10"}}
J
out="$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/changes.json" --now 2026-12-02T06:00:00Z)"
a="$(jq -c '.[] | select(.doc_id == "pr-a-1")' <<<"$out")"
check "書き出しにある項目は update で書く" "$a" '"op":"update","collection":"items","doc_id":"pr-a-1"' yes
check "handled が true なら、書き出しの repliedAt を handledAt に入れる" "$a" '"handledAt":"2026-12-02T02:00:00Z"' yes
check "返事の欄は書き込みに入れない" "$a" 'replies' no
check "変更に書かない聞き方の欄は空にする" "$a" '"choices":[],"links":[]' yes
check "updatedAt は --now" "$a" '"updatedAt":"2026-12-02T06:00:00Z"' yes
check "handled は欄として書かない" "$a" '"handled"' no
b="$(jq -c '.[] | select(.doc_id == "slack-b")' <<<"$out")"
check "handled が文字列なら、その値を handledAt に入れる" "$b" '"handledAt":"2026-12-02T03:00:00Z"' yes
check "DONE に移すときの doneBy を書く" "$b" '"doneBy":"user"' yes
n="$(jq -c '.[] | select(.doc_id == "issue-new")' <<<"$out")"
check "書き出しに無い項目は set で作る" "$n" '"op":"set"' yes
check "新しい項目には空の欄を足さない" "$n" '"waitFor"' no
check "進めた返事の無い新しい項目にも、空の handledAt を入れる" "$n" '"handledAt":""' yes
echo '{"todo-no-col": {"title": "列省略の新規", "ask": "確認するか", "rank": 1, "rankReason": "期限が 12/10"}, "todo-empty-wait": {"title": "空待ち新規", "ask": "確認するか", "waitFor": "", "rank": 1, "rankReason": "期限が 12/10"}, "wait-no-col": {"title": "待ち新規", "ask": "CI 待ち", "waitFor": "https://github.com/o/a/pull/2"}}' >"$WORK/new-nocol.json"
out_new="$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/new-nocol.json")"
check "新規項目で column も waitFor も無ければ column: you を補う" "$(jq -c '.[] | select(.doc_id == "todo-no-col")' <<<"$out_new")" '"column":"you"' yes
check "新規項目で空の waitFor なら column: you にし空の waitFor を落とす" "$(jq -c '.[] | select(.doc_id == "todo-empty-wait")' <<<"$out_new")" '"waitFor"' no
check "新規項目で column が無く waitFor があれば column: waiting を補う" "$(jq -c '.[] | select(.doc_id == "wait-no-col")' <<<"$out_new")" '"column":"waiting"' yes
HTML="$(cd "$(dirname "$0")/../skills/board/assets" && pwd)/board.html"
check "board.html が実在し column 省略項目でも colOf(d) で Put on hold を出す" "$([ -f "$HTML" ] && cat "$HTML" || echo 'd.column === "you"')" 'd.column === "you"' no
echo '{"pr-d-4": {"column": "you", "ask": "CI が落ちた", "choices": ["直す"], "rank": 1, "rankReason": "期限が 12/10"}}' >"$WORK/nohandled.json"
check "進めた返事の無い今ある項目には、いまの handledAt を入れる" "$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/nohandled.json")" '"handledAt":' yes

echo '{"pr-d-4": {"ask": "CI を待つ"}}' >"$WORK/nocolumn.json"
out="$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/nocolumn.json")"
check "列を変えない書き込みには column を入れない（書き出しのあとにユーザーが変えた列を戻さないため）" "$out" '"column"' no
check "列を変えない待ちの項目では、waitFor を空にしない" "$out" '"waitFor"' no
echo '{"pr-a-1": {"ask": "まだ決めない", "choices": ["待つ"], "handled": "2026-12-02T02:00:00Z", "rank": 1, "rankReason": "期限が 12/10"}}' >"$WORK/nocolumn-todo.json"
out_todo="$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/nocolumn-todo.json")"
check "列を変えない TODO の項目でも、waitFor を書き込みに入れない" "$out_todo" '"waitFor"' no
# 生成した書き込みを board-guard に通す（TODO と WAITING の両方）
for w in "$out" "$out_todo"; do
  req="$(jq -nc --argjson w "$w" '{session_id: "board-test", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/board-test", db_op: "batch", writes: $w}}')"
  d="$(BOARD_GUARD_BOARD_ID=board-test BOARD_GUARD_STATE_DIR="$WORK/guard" python3 -B "$YT" hook board-guard <<<"$req" | jq -r '.hookSpecificOutput.permissionDecision // "none"')"
  check "列を変えない書き込みを board-guard が通す" "${d:-none}" none yes
done

echo '{"pr-a-1": {"detail": "CI が通った"}}' >"$WORK/detail-only.json"
d="$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/detail-only.json")"
check "列も ask も変えない書き込みは、指定した欄を書く" "$d" '"detail": "CI が通った"' yes
check "列も ask も変えない書き込みは、choices を空にしない" "$d" '"choices"' no
check "列も ask も変えない書き込みは、hold を外さない" "$d" '"hold"' no
check "列も ask も choices も変えず handled も無い書き込みには handledAt を入れない（他セッションの完了を巻き戻さない）" "$d" '"handledAt"' no

cat >"$WORK/forbid-reply.json" <<'J'
{"pr-a-1": {"detail": "更新", "reply": "偽造", "replyNote": "偽造メモ", "repliedAt": "2026-12-02T05:00:00Z", "replies": [{"reply": "偽造"}]},
 "new-with-reply": {"title": "新規", "column": "you", "ask": "確認", "reply": "偽造", "replyNote": "偽造メモ", "repliedAt": "2026-12-02T05:00:00Z", "replies": [], "rank": 1, "rankReason": "期限が 12/10"},
 "reply-only-new": {"reply": "偽造のみ"}}
J
out_forbid="$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/forbid-reply.json")"
check "changes に reply 欄が混入しても update 出力から除外し正当な欄は残す" "$(jq -c '[.[] | select(.doc_id == "pr-a-1") | {op, detail: .data.detail, bad: [.data | keys[] | select(. == "reply" or . == "replyNote" or . == "repliedAt" or . == "replies")]}]' <<<"$out_forbid")" '[{"op":"update","detail":"更新","bad":[]}]' yes
check "changes に reply 欄が混入しても set 出力から除外し正当な欄は残す" "$(jq -c '[.[] | select(.doc_id == "new-with-reply") | {op, title: .data.title, bad: [.data | keys[] | select(. == "reply" or . == "replyNote" or . == "repliedAt" or . == "replies")]}]' <<<"$out_forbid")" '[{"op":"set","title":"新規","bad":[]}]' yes
check "changes が禁止欄だけの ID は空の書き込みを作らない" "$(jq -c '[.[] | select(.doc_id == "reply-only-new")]' <<<"$out_forbid")" '[]' yes

echo '{"pr-d-4": {"column": "you", "handled": true}}' >"$WORK/bad.json"
check "repliedAt の無い項目に handled を付けると止まる" "$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/bad.json" 2>&1; echo "exit=$?")" 'exit=1' yes

echo '{"pr-a-1": {"detail": "更新", "handledAt": "2026-12-01T00:00:00Z"}}' >"$WORK/bad-handledat.json"
check "changes に handledAt を直接書くと黙って上書きせず止まる" "$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/bad-handledat.json" 2>&1; echo "exit=$?")" 'exit=1' yes

mkdir -p "$WORK/broken" && cp "$B"/*.json "$WORK/broken/" && echo '{"title":' >"$WORK/broken/pr-a-1.json"
check "読めない項目があれば、書き込みを作らずに止まる" "$(python3 -B "$YT" board writes --board "$WORK/broken" --changes "$WORK/changes.json" 2>&1; echo "exit=$?")" 'exit=1' yes

# TODO の並べる順（rank）とその理由（rankReason）
cat >"$WORK/rank.json" <<'J'
{"pr-a-1": {"rank": 1, "rankReason": "#297 のマージ待ちで、prod への反映が止まっている", "userAfter": "x", "userMovedAt": "2026-12-07T00:00:00Z"},
 "rank-new": {"title": "新規", "column": "you", "ask": "確認", "rank": 2, "rankReason": "期限が 12/10"}}
J
out_rank="$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/rank.json" --now 2026-12-07T00:00:00Z)"
ra="$(jq -c '.[] | select(.doc_id == "pr-a-1")' <<<"$out_rank")"
check "rank と rankReason を書き込みに入れる" "$ra" '"rank":1,"rankReason":"#297 のマージ待ちで、prod への反映が止まっている"' yes
check "rank と rankReason だけの変更では updatedAt を変えない" "$ra" '"updatedAt"' no
check "ユーザーが手で並べた位置（userAfter、userMovedAt）は書き込みに入れない" "$ra" '"user' no
check "rank だけの変更では、聞き方の欄を空にしない" "$ra" '"choices"' no
check "新しい項目では rank があっても updatedAt を入れる" "$(jq -c '.[] | select(.doc_id == "rank-new")' <<<"$out_rank")" '"updatedAt":"2026-12-07T00:00:00Z"' yes
req="$(jq -nc --argjson w "$out_rank" '{session_id: "board-test", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/board-test", db_op: "batch", writes: $w}}')"
g_out="$(BOARD_GUARD_BOARD_ID=board-test BOARD_GUARD_STATE_DIR="$WORK/guard" python3 -B "$YT" hook board-guard <<<"$req")"
g_rc=$?
d="$(jq -r '.hookSpecificOutput.permissionDecision // "none"' <<<"$g_out")"
check "rank を書く書き込みを board-guard が通す" "${g_rc}:${d:-none}" "0:none" yes
echo '{"pr-a-1": {"column": "waiting", "ask": "リリース待ち", "waitFor": "https://github.com/o/a/pull/1", "handled": "2026-12-02T02:00:00Z"}}' >"$WORK/rank-move.json"
check "列か ask が変わるときは、書かなかった rank と rankReason を空にする" "$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/rank-move.json" | jq -c '.[0].data | {rank, rankReason}')" '{"rank":null,"rankReason":""}' yes
echo '{"pr-a-1": {"rank": 1}}' >"$WORK/rank-noreason.json"
check "rank を書くのに rankReason が無ければ止まる" "$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/rank-noreason.json" 2>&1; echo "exit=$?")" 'exit=1' yes
echo '{"pr-a-1": {"rank": "1", "rankReason": "x"}}' >"$WORK/rank-str.json"
check "rank が数でなければ止まる" "$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/rank-str.json" 2>&1; echo "exit=$?")" 'exit=1' yes
echo '{"pr-a-1": {"rank": 1, "rankReason": "1 行目\n2 行目"}}' >"$WORK/rank-nl.json"
check "rankReason に改行があれば止まる" "$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/rank-nl.json" 2>&1; echo "exit=$?")" 'exit=1' yes
for bad in NaN Infinity -Infinity; do
  echo "{\"pr-a-1\": {\"rank\": $bad, \"rankReason\": \"x\"}}" >"$WORK/rank-inf.json"
  check "rank が $bad なら止まる" "$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/rank-inf.json" 2>&1; echo "exit=$?")" 'exit=1' yes
done
echo '{"pr-a-1": {"rank": null, "rankReason": ""}}' >"$WORK/rank-null.json"
check "rank を null にして順番を外せる" "$(python3 -B "$YT" board writes --board "$B" --changes "$WORK/rank-null.json" | jq -c '.[0].data.rank')" 'null' yes

# W2 + P8: receipt サブコマンドと _receipt の除外
cat >"$WORK/sources.json" <<'J'
[{"name": "GitHub PRs", "status": "ok", "found": 2, "placed": 2},
 {"name": "Slack", "status": "unverified", "found": 0, "placed": 0, "reason": "MCP disconnected"}]
J
rc_out="$(python3 -B "$YT" board receipt --board "$B" --sources "$WORK/sources.json" --now 2026-12-06T01:00:00Z)"
check "receipt が _receipt 文書（sources）を出力する" "$(jq -c '.[0] | {op, doc_id, n: (.data.sources | length)}' <<<"$rc_out")" '{"op":"set","doc_id":"_receipt","n":2}' yes
jq '.[0].data' <<<"$rc_out" >"$B/_receipt.json"
check "_receipt があっても waiting や pending に混ざらない" "$(python3 -B "$YT" board waiting --board "$B")" "_receipt" no
rc_out2="$(python3 -B "$YT" board receipt --board "$B" --sources "$WORK/sources.json" --now 2026-12-06T02:00:00Z)"
check "2 回目以降の receipt 更新は op=update で出力する" "$(jq -c '.[0] | {op, n: (.data.sources | length)}' <<<"$rc_out2")" '{"op":"update","n":2}' yes
# 窓口がレシートの中身を出力と write_db の writes で 2 回流さない（bootstrap#26 の対策 2）
rc_slim="$(python3 -B "$YT" board receipt --board "$B" --sources "$WORK/sources.json" --now 2026-12-06T02:00:00Z --out "$WORK/rc-out" 2>&1)"
check "receipt --out は中身を _receipt.json に置き、write_db に渡す writes には op・doc_id・file_path だけを出す" \
  "$(jq -c '[.[0].op, .[0].doc_id, (.[0] | has("data")), (.[0].file_path | endswith("/rc-out/_receipt.json"))]' <<<"$rc_slim" 2>&1)" '["update","_receipt",false,true]' yes
check "receipt --out のファイルの中身は、--out なしの出力の data と同じ" \
  "$(jq -c --slurpfile f "$WORK/rc-out/_receipt.json" '.[0].data == $f[0]' <<<"$rc_out2" 2>&1)" "true" yes

# Issue #72: 古い書き出しの拒否と column/ask 変更時の detail 消失防止
B_STALE="$WORK/board-stale"
mkdir -p "$B_STALE"
cat >"$B_STALE/issue-1.json" <<'J'
{"title":"本文あり項目","column":"you","ask":"投稿してよいか","detail":"送る予定の本文全文","handledAt":"2026-12-09T01:00:00Z"}
J
echo '{"issue-1": {"column": "waiting", "ask": "返事待ち"}}' >"$WORK/drop-detail.json"
check "Issue#72: column/ask 変更で既存 detail があるのに detail 省略すると止まる" \
  "$(python3 -B "$YT" board writes --board "$B_STALE" --changes "$WORK/drop-detail.json" 2>&1; echo "exit=$?")" "exit=1" yes

echo '{"issue-1": {"column": "waiting", "ask": "返事待ち", "detail": ""}}' >"$WORK/clear-detail.json"
check "Issue#72: detail を明示的に空文字列で指定したときは通る" \
  "$(python3 -B "$YT" board writes --board "$B_STALE" --changes "$WORK/clear-detail.json" | jq -c '.[0].data.detail')" '""' yes

echo '{"issue-1": {"column": "done", "ask": "完了", "doneBy": "ai"}}' >"$WORK/done-detail.json"
check "Issue#72: done への移行時は detail 省略でも通る" \
  "$(python3 -B "$YT" board writes --board "$B_STALE" --changes "$WORK/done-detail.json" | jq -c '.[0].data.column')" '"done"' yes

touch -t 202001010000 "$B_STALE/issue-1.json"
echo '{"sources":[]}' >"$B_STALE/_receipt.json"
check "Issue#72: _receipt.json が新しくても変更対象項目が古ければ board writes が止まる" \
  "$(python3 -B "$YT" board writes --board "$B_STALE" --changes "$WORK/clear-detail.json" 2>&1; echo "exit=$?")" "exit=1" yes
check "Issue#72: --max-age-minutes 0 なら古い書き出しでも明示許可できる" \
  "$(python3 -B "$YT" board writes --board "$B_STALE" --changes "$WORK/clear-detail.json" --max-age-minutes 0 | jq -c '.[0].data.column')" '"waiting"' yes

# --- pending --plan（4 ルート分類・session/url/file マニフェスト一括取得） ---
PLAN_DIR="$WORK/plan-board"
mkdir -p "$PLAN_DIR"
cat >"$PLAN_DIR/pr-acme-1.json" <<'EOF'
{"title":"PR #1","session":"session_w1","url":"https://github.com/acme/app/pull/1","work":"acme/app#1","reply":"マージする","repliedAt":"2026-12-10T01:00:00Z","handledAt":""}
EOF
cat >"$PLAN_DIR/issue-acme-2.json" <<'EOF'
{"title":"Issue #2","reply":"やらない","replyNote":"","repliedAt":"2026-12-10T01:01:00Z","handledAt":""}
EOF
cat >"$PLAN_DIR/issue-acme-3.json" <<'EOF'
{"title":"Issue #3","reply":"あとで","replyNote":"","repliedAt":"2026-12-10T01:02:00Z","handledAt":""}
EOF
cat >"$PLAN_DIR/issue-acme-4.json" <<'EOF'
{"title":"Issue #4","reply":"A案で進める","replyNote":"テストも追加","repliedAt":"2026-12-10T01:03:00Z","handledAt":""}
EOF
plan_json="$(YOUR_TURN_STATE_DIR="$WORK/plan-state" python3 -B "$YT" board pending --board "$PLAN_DIR" --plan)"
check "pending --plan が 4 ルートを分類し session・url・file パスを 1 発で返す" \
  "$(jq -r '[.count, .summary.forward_session, .summary.close_only, .summary.hold, .summary.handle_in_hub, (.items | map("\(.id):\(.route)") | join(",")), (.items[0].session), (.items[0].file | endswith("pr-acme-1.json"))] | join("|")' <<<"$plan_json")" \
  "4|1|1|1|1|pr-acme-1:forward_session,issue-acme-2:close_only,issue-acme-3:hold,issue-acme-4:handle_in_hub|session_w1|true" yes

# --- forwarded / forwardedAt（配送済み 3 状態管理） ---
echo '{"pr-acme-1": {"forwarded": true}}' >"$WORK/fwd.json"
fwd_out="$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/fwd.json" --now 2026-12-10T02:00:00Z)"
fwd_doc="$(jq -c '.[0]' <<<"$fwd_out")"
check "forwarded: true で repliedAt が forwardedAt に入り handledAt/column/updatedAt を変えない" \
  "$(jq -r '[.op, .data.forwardedAt, .data.handledAt, (.data | has("column")), (.data | has("updatedAt")), (.data | has("forwarded"))] | join("|")' <<<"$fwd_doc")" \
  "update|2026-12-10T01:00:00Z||false|false|false" yes

echo '{"pr-acme-1": {"forwardedAt": "2026-12-10T01:00:00Z"}}' >"$WORK/bad-fwdat.json"
check "changes に forwardedAt を直接書くと止まる" \
  "$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/bad-fwdat.json" 2>&1; echo "exit=$?")" "exit=1" yes
echo '{"pr-acme-1": {"forwarded": "2026-12-10T01:00:00Z"}}' >"$WORK/bad-fwdstr.json"
check "changes に forwarded を文字列で書くと止まる（true のみ許可）" \
  "$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/bad-fwdstr.json" 2>&1; echo "exit=$?")" "exit=1" yes
echo '{"nonexistent-item": {"forwarded": true}}' >"$WORK/bad-fwdnew.json"
check "書き出しに無い項目に forwarded: true を渡すと止まる" \
  "$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/bad-fwdnew.json" 2>&1; echo "exit=$?")" "exit=1" yes

# forwardedAt >= repliedAt の項目は pending --plan から除外され alreadyForwarded に入り、--include-forwarded で含まれる
cat >"$PLAN_DIR/pr-acme-1.json" <<'EOF'
{"title":"PR #1","session":"session_w1","url":"https://github.com/acme/app/pull/1","work":"acme/app#1","reply":"マージする","repliedAt":"2026-12-10T01:00:00Z","forwardedAt":"2026-12-10T01:00:00Z","handledAt":""}
EOF
plan_fwd="$(YOUR_TURN_STATE_DIR="$WORK/plan-state" python3 -B "$YT" board pending --board "$PLAN_DIR" --plan)"
check "pending --plan は配送済み項目を既定で除外し alreadyForwarded に載せる" \
  "$(jq -r '[.count, .alreadyForwardedCount, .alreadyForwarded[0].id] | join("|")' <<<"$plan_fwd")" \
  "3|1|pr-acme-1" yes
plan_inc="$(YOUR_TURN_STATE_DIR="$WORK/plan-state" python3 -B "$YT" board pending --board "$PLAN_DIR" --plan --include-forwarded)"
check "pending --plan --include-forwarded は配送済み項目を items に含める" \
  "$(jq -r '[.count, (.items | map(select(.id == "pr-acme-1") | .forwarded) | .[0])] | join("|")' <<<"$plan_inc")" \
  "4|true" yes
check "TSV の board pending は配送済みでも未処理として出し続ける（collect.md での回収用）" \
  "$(YOUR_TURN_STATE_DIR="$WORK/plan-state" python3 -B "$YT" board pending --board "$PLAN_DIR")" "pr-acme-1" yes

# board-guard が未来時刻の forwardedAt を拒否する
req_fut="$(jq -nc '{session_id: "board-test", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/board-test", db_op: "batch", writes: [{op: "update", collection: "items", doc_id: "pr-acme-1", data: {forwardedAt: "2099-01-01T00:00:00Z", handledAt: ""}}]}}')"
d_fut="$(BOARD_GUARD_BOARD_ID=board-test BOARD_GUARD_STATE_DIR="$WORK/guard" python3 -B "$YT" hook board-guard <<<"$req_fut" | jq -r '.hookSpecificOutput.permissionDecision // "none"')"
check "board-guard が未来時刻の forwardedAt を deny で止める" "${d_fut:-none}" "deny" yes

# --- Issue #117: 未処理/配送済み返事がある項目の column/ask/choices 変更は handled 必須 ---
echo '{"pr-acme-1": {"column": "you", "ask": "版が変わったので聞き直し", "choices": ["新 head で進める", "待つ"]}}' >"$WORK/reask-no-handled.json"
check "Issue#117: 配送済み未処理返事あり項目の ask/choices 変更を handled 無しで行うと止まる" \
  "$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/reask-no-handled.json" 2>&1; echo "exit=$?")" "exit=1" yes

echo '{"issue-acme-4": {"ask": "質問を書き換え"}}' >"$WORK/unfwd-no-handled.json"
check "Issue#117: 未配送の未処理返事あり項目の ask 変更も handled 無しなら止まる" \
  "$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/unfwd-no-handled.json" 2>&1; echo "exit=$?")" "exit=1" yes

echo '{"pr-acme-1": {"column": "you", "ask": "版が変わったので聞き直し", "choices": ["新 head で進める", "待つ"], "handled": "2026-12-10T01:00:00Z", "rank": 1, "rankReason": "期限が 12/10"}}' >"$WORK/reask-with-handled.json"
check "Issue#117: 配送済み項目の聞き直しに handled を付ければ handledAt が埋まり forwardedAt がクリアされて通る" \
  "$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/reask-with-handled.json" | jq -r '.[0].data | "\(.column)|\(.handledAt)|\(.forwardedAt)"')" \
  "you|2026-12-10T01:00:00Z|" yes

# --- Issue #125: forwarded と handled の同時指定禁止・処理時の forwardedAt クリア・board.html フェイルセーフ ---
echo '{"pr-acme-1": {"forwarded": true, "handled": true}}' >"$WORK/bad-fwd-handled-bool.json"
check "Issue#125: forwarded: true と handled: true の同時指定を止める" \
  "$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/bad-fwd-handled-bool.json" 2>&1; echo "exit=$?")" "exit=1" yes

echo '{"pr-acme-1": {"forwarded": true, "handled": "2026-12-10T01:00:00Z"}}' >"$WORK/bad-fwd-handled-str.json"
check "Issue#125: forwarded: true と handled 文字列の同時指定も止める" \
  "$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/bad-fwd-handled-str.json" 2>&1; echo "exit=$?")" "exit=1" yes

cat >"$PLAN_DIR/pr-acme-handled.json" <<'EOF'
{"title":"PR #9","session":"session_w9","url":"https://github.com/acme/app/pull/9","work":"acme/app#9","reply":"マージする","repliedAt":"2026-12-10T01:00:00Z","handledAt":"2026-12-10T01:00:00Z"}
EOF
echo '{"pr-acme-handled": {"forwarded": true}}' >"$WORK/bad-fwd-already-handled.json"
check "Issue#125: すでに処理済み（handledAt >= repliedAt）の項目への forwarded: true を止める" \
  "$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/bad-fwd-already-handled.json" 2>&1; echo "exit=$?")" "exit=1" yes
rm -f "$PLAN_DIR/pr-acme-handled.json"

echo '{"pr-acme-1": {"handled": true}}' >"$WORK/handled-only-clear-fwd.json"
check "Issue#125: column/ask を変えない handled: true でも既存の forwardedAt を空にクリアする" \
  "$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/handled-only-clear-fwd.json" | jq -r '.[0].data | "\(.handledAt)|\(.forwardedAt)"')" \
  "2026-12-10T01:00:00Z|" yes

echo '{"pr-acme-1": {"column": "you", "ask": "古い返事だけ部分処理", "handled": "2026-12-10T00:30:00Z", "rank": 1, "rankReason": "期限が 12/10"}}' >"$WORK/partial-handled-keep-fwd.json"
check "Issue#125: 部分処理（handledAt < forwardedAt）では column/ask 変更時でも進行中の forwardedAt を消さない" \
  "$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/partial-handled-keep-fwd.json" | jq -r '.[0].data | "\(.handledAt)|\(has("forwardedAt"))"')" \
  "2026-12-10T00:30:00Z|false" yes

req_fwd_hnd="$(jq -nc '{session_id: "board-test", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/board-test", db_op: "batch", writes: [{op: "update", collection: "items", doc_id: "pr-acme-1", data: {forwardedAt: "2026-12-10T01:00:00Z", handledAt: "2026-12-10T01:00:00Z"}}]}}')"
d_fwd_hnd="$(BOARD_GUARD_BOARD_ID=board-test BOARD_GUARD_STATE_DIR="$WORK/guard" python3 -B "$YT" hook board-guard <<<"$req_fwd_hnd" | jq -r '.hookSpecificOutput.permissionDecision // "none"')"
check "Issue#125: board-guard が forwardedAt と handledAt >= forwardedAt の同時書き込みを deny で止める" "${d_fwd_hnd:-none}" "deny" yes

req_fwd_hnd_split="$(jq -nc '{session_id: "board-test", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/board-test", db_op: "batch", writes: [{op: "update", collection: "items", doc_id: "pr-acme-1", data: {forwardedAt: "2026-12-10T01:00:00Z"}}, {op: "update", collection: "items", doc_id: "pr-acme-1", data: {handledAt: "2026-12-10T01:00:00Z"}}]}}')"
d_fwd_hnd_split="$(BOARD_GUARD_BOARD_ID=board-test BOARD_GUARD_STATE_DIR="$WORK/guard" python3 -B "$YT" hook board-guard <<<"$req_fwd_hnd_split" | jq -r '.hookSpecificOutput.permissionDecision // "none"')"
check "Issue#125: board-guard が同一 batch 内で分割された forwardedAt と handledAt >= forwardedAt も deny で止める" "${d_fwd_hnd_split:-none}" "deny" yes

req_fwd_ok="$(jq -nc '{session_id: "board-test", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/board-test", db_op: "batch", writes: [{op: "update", collection: "items", doc_id: "pr-acme-1", data: {forwardedAt: "2026-12-10T01:00:00Z", handledAt: ""}}]}}')"
d_fwd_ok="$(BOARD_GUARD_BOARD_ID=board-test BOARD_GUARD_STATE_DIR="$WORK/guard" python3 -B "$YT" hook board-guard <<<"$req_fwd_ok" | jq -r '.hookSpecificOutput.permissionDecision // "none"')"
check "Issue#125: board-guard が正常な forwardedAt（handledAt 空）を通す" "${d_fwd_ok:-none}" "none" yes

if command -v node >/dev/null 2>&1; then
  html_check="$(node -e '
const fs = require("fs");
const html = fs.readFileSync(process.argv[1], "utf8");
const m = html.match(/function colOf[\s\S]*?function hasActiveDispatch[^\n]+/);
if (!m) { console.error("extract failed"); process.exit(1); }
const COLS = ["you", "waiting", "done"];
const fn = new Function("COLS", m[0] + "; return {colOf, waitingForClaude, isDispatched, hasActiveDispatch};")(COLS);
const T1 = "2026-12-10T01:00:00Z", T2 = "2026-12-10T02:00:00Z";
const res = [
  fn.isDispatched({column:"you", repliedAt:T1, forwardedAt:T1, handledAt:""}),
  fn.isDispatched({column:"you", repliedAt:T1, forwardedAt:T1, handledAt:T1}),
  fn.isDispatched({column:"you", repliedAt:T1, forwardedAt:"", handledAt:T1}),
  fn.isDispatched({column:"done", repliedAt:T1, forwardedAt:T1, handledAt:T1}),
  fn.isDispatched({column:"you", repliedAt:T2, forwardedAt:T1, handledAt:""}),
  fn.waitingForClaude({column:"you", repliedAt:T2, forwardedAt:T1, handledAt:""}),
];
console.log(res.join("|"));
' "$(cd "$(dirname "$0")/.." && pwd)/skills/board/assets/board.html")"
  check "Issue#125: board.html の isDispatched が壊れた handledAt==forwardedAt でも Dispatched 扱いしクリア後/DONE/再返事で適切に切り替わる" \
    "$html_check" "true|true|false|false|false|true" yes

  # 配送した返事を進めたあと（handledAt >= forwardedAt）に作業のセッションが forwardedAt を残したまま問いを書き換えた項目は、
  # 新しい問いとして TODO に出す（Dispatched として WAITING に隠さない）。進めていない配送・問いが同じ項目は Dispatched のまま。
  reask_check="$(node -e '
const fs = require("fs");
const html = fs.readFileSync(process.argv[1], "utf8");
const m = html.match(/function colOf[\s\S]*?function hasActiveDispatch[^\n]+/);
if (!m) { console.error("extract failed"); process.exit(1); }
const COLS = ["you", "waiting", "done"];
const fn = new Function("COLS", m[0] + "; return {isDispatched};")(COLS);
const T1 = "2026-12-24T17:30:42.401Z";
const rep = [{repliedAt: T1, askVersion: "v-old"}];
console.log([
  fn.isDispatched({column:"you", repliedAt:T1, forwardedAt:T1, handledAt:T1, askVersion:"v-new", replies:rep}),
  fn.isDispatched({column:"you", repliedAt:T1, forwardedAt:T1, handledAt:T1, askVersion:"", replies:rep}),
  fn.isDispatched({column:"you", repliedAt:T1, forwardedAt:T1, handledAt:T1, askVersion:"v-old", replies:rep}),
  fn.isDispatched({column:"you", repliedAt:T1, forwardedAt:T1, handledAt:"", askVersion:"v-new", replies:rep}),
  fn.isDispatched({column:"you", repliedAt:T1, forwardedAt:T1, handledAt:T1, askVersion:"v-new"}),
].join("|"));
' "$(cd "$(dirname "$0")/.." && pwd)/skills/board/assets/board.html")"
  check "board.html の isDispatched が配送した返事を進めたあとに問いが変わった項目を Dispatched にしない" \
    "$reask_check" "false|false|true|true|true" yes
fi

# 境界: handledAt == forwardedAt の項目で、handled を付けずに問いだけ書き換える writes も配送印を消す
mkdir -p "$WORK/reask-board"
cat >"$WORK/reask-board/issue-reask-1.json" <<'EOF'
{"title":"聞き直し","column":"you","ask":"前の問い","reply":"A","repliedAt":"2026-12-24T17:30:42.401Z","handledAt":"2026-12-24T17:30:42.401Z","forwardedAt":"2026-12-24T17:30:42.401Z","askVersion":"v-old","rank":1,"rankReason":"期限が 12/25"}
EOF
echo '{"issue-reask-1": {"ask": "新しい問い", "rank": 1, "rankReason": "期限が 12/25"}}' >"$WORK/reask-no-handled.json"
check "handledAt == forwardedAt の項目を handled なしで聞き直す writes でも forwardedAt を空にする" \
  "$(python3 -B "$YT" board writes --board "$WORK/reask-board" --changes "$WORK/reask-no-handled.json" 2>/dev/null | jq -r '.[0].data | "\(.handledAt)|\(.forwardedAt)"')" \
  "2026-12-24T17:30:42.401Z|" yes

echo '{"pr-acme-1": {"detail": "補足追記のみ"}}' >"$WORK/fwd-detail-only.json"
check "Issue#117: 配送済み項目でも column/ask/choices を変えない detail 追記は handled 無しで通る" \
  "$(python3 -B "$YT" board writes --board "$PLAN_DIR" --changes "$WORK/fwd-detail-only.json" | jq -r '.[0].data.detail')" \
  "補足追記のみ" yes

# --- Issue #122: PR 本文に未チェックの確認項目（- [ ]）が残る項目の DONE 遷移を機械的に止める ---
PR_GH_BIN="$WORK/pr-gh-bin"
mkdir -p "$PR_GH_BIN"
cat >"$PR_GH_BIN/gh" <<'EOF'
#!/bin/bash
if [ "$1" = "api" ]; then
  case "$2" in
    repos/acme/app/pulls/10)
      printf '%s\n' "- [x] テスト通過" "- [ ] 別 PR マージ後に dev で確認"
      exit 0
      ;;
    repos/acme/app/pulls/11)
      printf '%s\n' '```markdown' '- [ ] コードブロック内の例' '```' '<!-- - [ ] コメント内の例 -->' '> - [ ] 引用内の例' '- [ ] ~~打ち消し済みの項目~~' '- [x] 確認完了'
      exit 0
      ;;
    repos/acme/app/pulls/12)
      exit 1
      ;;
    repos/acme/app/pulls/13)
      printf '%s\n' '{"state":"closed","merged_at":"2026-12-11T00:00:00Z","body":"- [ ] 別 PR マージ後に dev で確認","reviewers":0}'
      exit 0
      ;;
  esac
fi
exit 1
EOF
chmod +x "$PR_GH_BIN/gh"

PR_DIR="$WORK/pr-check-board"
mkdir -p "$PR_DIR"
cat >"$PR_DIR/issue-10.json" <<'EOF'
{"title":"Issue 10","column":"waiting","ask":"マージ済み","links":[{"label":"PR #10","url":"https://github.com/acme/app/pull/10"}],"handledAt":""}
EOF
cat >"$PR_DIR/pr-11.json" <<'EOF'
{"title":"PR 11","column":"waiting","ask":"マージ済み","url":"https://github.com/acme/app/pull/11","handledAt":""}
EOF
cat >"$PR_DIR/pr-12.json" <<'EOF'
{"title":"PR 12","column":"waiting","ask":"マージ済み","url":"https://github.com/acme/app/pull/12","handledAt":""}
EOF

echo '{"issue-10": {"column": "done", "ask": "完了", "doneBy": "ai"}}' >"$WORK/done-10-fail.json"
out_10_fail="$(PATH="$PR_GH_BIN:$PATH" python3 -B "$YT" board writes --board "$PR_DIR" --changes "$WORK/done-10-fail.json" 2>&1; echo "exit=$?")"
check "Issue#122: links の PR 本文に - [ ] が残る DONE 遷移を doneReason 無しで止める" "$out_10_fail" "exit=1" yes
check "Issue#122: エラーに未チェック項目と WAITING 誘導が出る" "$out_10_fail" "別 PR マージ後に dev で確認" yes

echo '{"issue-10": {"column": "done", "ask": "完了", "doneBy": "ai", "doneReason": "別 Issue で追跡する"}}' >"$WORK/done-10-reason.json"
out_10_ok="$(PATH="$PR_GH_BIN:$PATH" python3 -B "$YT" board writes --board "$PR_DIR" --changes "$WORK/done-10-reason.json")"
check "Issue#122: doneReason を明示すれば doneReason と doneUncheckedDigest 付きで通る" \
  "$(jq -r '.[0].data | "\(.column)|\(.doneReason)|\((.doneUncheckedDigest | length) > 0)"' <<<"$out_10_ok")" \
  "done|別 Issue で追跡する|true" yes

echo '{"issue-10": {"column": "done", "ask": "やらない", "doneBy": "user"}}' >"$WORK/done-10-user.json"
check "Issue#122: doneBy=user の完了は PR チェック対象外で通る" \
  "$(PATH="$PR_GH_BIN:$PATH" python3 -B "$YT" board writes --board "$PR_DIR" --changes "$WORK/done-10-user.json" | jq -r '.[0].data.column')" \
  "done" yes

echo '{"pr-11": {"column": "done", "ask": "完了", "doneBy": "ai"}}' >"$WORK/done-11-ok.json"
check "Issue#122: フェンス/HTMLコメント/引用/打ち消し線のみの - [ ] は誤検知せず通る" \
  "$(PATH="$PR_GH_BIN:$PATH" python3 -B "$YT" board writes --board "$PR_DIR" --changes "$WORK/done-11-ok.json" | jq -r '.[0].data.column')" \
  "done" yes

echo '{"pr-12": {"column": "done", "ask": "完了", "doneBy": "ai"}}' >"$WORK/done-12-fail.json"
check "Issue#122: PR 本文の取得失敗時は doneReason 無しなら fail-closed で止める" \
  "$(PATH="$PR_GH_BIN:$PATH" python3 -B "$YT" board writes --board "$PR_DIR" --changes "$WORK/done-12-fail.json" 2>&1; echo "exit=$?")" \
  "exit=1" yes

# check done による取りこぼし保険テスト
cat >"$PR_DIR/pr-13-done.json" <<'EOF'
{"title":"PR 13","column":"done","ask":"完了","doneBy":"ai","url":"https://github.com/acme/app/pull/13","handledAt":""}
EOF
chk_done_out="$(PATH="$PR_GH_BIN:$PATH" python3 -B "$YT" check done --board "$PR_DIR")"
check "Issue#122: check done が DONE 項目の PR 本文に残る - [ ] を検出する" "$chk_done_out" "pr-13-done: https://github.com/acme/app/pull/13 に未チェック項目が 1 件残っている" yes

# E2E: links 経由 PR を doneReason 付きで DONE にしたあと、check done は同一チェックリストならスキップし、新規 - [ ] 追記で再検出する
PR_E2E="$WORK/pr-e2e-board"
mkdir -p "$PR_E2E"
jq '.[0].data' <<<"$out_10_ok" >"$PR_E2E/issue-10.json"
jq '{lastNo: .no}' "$PR_E2E/issue-10.json" >"$PR_E2E/_seq.json"  # 全件の書き出しには _seq がある
cat >"$PR_GH_BIN/gh" <<'EOF'
#!/bin/bash
if [ "$1" = "api" ] && [ "$2" = "repos/acme/app/pulls/10" ]; then
  if [ "${PR10_APPEND:-0}" = "1" ]; then
    printf '%s\n' '{"state":"closed","merged_at":"2026-12-11T00:00:00Z","body":"- [x] テスト通過\n- [ ] 別 PR マージ後に dev で確認\n- [ ] あとから増えた確認項目","reviewers":0}'
  else
    printf '%s\n' '{"state":"closed","merged_at":"2026-12-11T00:00:00Z","body":"- [x] テスト通過\n- [ ] 別 PR マージ後に dev で確認","reviewers":0}'
  fi
  exit 0
fi
exit 1
EOF
chmod +x "$PR_GH_BIN/gh"
e2e_same="$(PATH="$PR_GH_BIN:$PATH" python3 -B "$YT" check done --board "$PR_E2E")"
check "Issue#122 E2E: links 由来でも doneReason+digest 一致なら check done は再警告しない" "$e2e_same" "issue-10" no
e2e_added="$(PR10_APPEND=1 PATH="$PR_GH_BIN:$PATH" python3 -B "$YT" check done --board "$PR_E2E")"
check "Issue#122 E2E: links が CLEAR されても donePrUrls により新規 - [ ] 追記を check done が再検出する" "$e2e_added" "issue-10: https://github.com/acme/app/pull/10 に未チェック項目が 2 件残っている" yes

echo '{"issue-10": {"ask": "完了（補足追記）"}}' >"$WORK/done-10-ask.json"
out_10_ask="$(python3 -B "$YT" board writes --board "$PR_E2E" --changes "$WORK/done-10-ask.json")"
check "Issue#122: DONE のまま ask だけ変えても doneReason/doneUncheckedDigest/donePrUrls を CLEAR で消さない" \
  "$(jq -r '.[0].data | [has("doneReason"), has("doneUncheckedDigest"), has("donePrUrls")] | join("|")' <<<"$out_10_ask")" \
  "false|false|false" yes

# --- P1: board writes の board-guard 事前検査・check missing --changes・github inspect-pr ---
echo '{"pr-99": {"title": "テスト", "column": "you", "ask": "どうする？", "detail": "おすすめ: A", "rank": 1, "rankReason": "期限が 12/10"}}' >"$WORK/preguard-fail.json"
pg_fail="$(python3 -B "$YT" board writes --board "$PR_E2E" --changes "$WORK/preguard-fail.json" 2>&1; echo "exit=$?")"
check "P1: board writes が原典・根拠なしのおすすめを Artifact 前に事前停止する" "$pg_fail" "exit=1" yes

echo '{"pr-99": {"title": "テスト", "column": "you", "ask": "どうする？", "detail": "おすすめ: A\n読んだもの: app.py\n根拠: app.py:10 で確認", "rank": 1, "rankReason": "期限が 12/10"}}' >"$WORK/preguard-ok.json"
check "P1: 原典・根拠ありのおすすめは board writes を通過する" \
  "$(python3 -B "$YT" board writes --board "$PR_E2E" --changes "$WORK/preguard-ok.json" | jq -r '.[0].doc_id')" \
  "pr-99" yes

printf '%s\n' "APP-42 既存チェック用" >"$WORK/missing-issues.txt"
miss_before="$(python3 -B "$YT" check missing --board "$PR_E2E" --issues "$WORK/missing-issues.txt" 2>&1)"
check "P1: check missing は変更前ボードでは未掲載 Issue を検出する" "$miss_before" "APP-42" yes
echo '{"issue-APP-42": {"title": "APP-42", "column": "you", "ask": "進める？"}}' >"$WORK/missing-changes.json"
miss_after="$(python3 -B "$YT" check missing --board "$PR_E2E" --changes "$WORK/missing-changes.json" --issues "$WORK/missing-issues.txt" 2>&1)"
check "P1: check missing --changes は変更 JSON をメモリ上で重ねて掲載済みとみなす" "$miss_after" "APP-42" no

INSPECT_GH_BIN="$WORK/inspect-gh-bin"
mkdir -p "$INSPECT_GH_BIN"
cat >"$INSPECT_GH_BIN/gh" <<'EOF'
#!/bin/bash
if [ "$1" = "pr" ] && [ "$2" = "view" ] && [ "$3" = "77" ]; then
  cat <<'JSON'
{"number":77,"url":"https://github.com/acme/app/pull/77","title":"Fix parser","state":"OPEN","isDraft":false,"headRefOid":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","baseRefName":"main","mergeStateStatus":"CLEAN","reviewDecision":"APPROVED","mergedAt":null,"body":"- [x] unit test\n- [ ] deploy check","statusCheckRollup":[{"name":"ci-unit","conclusion":"SUCCESS"},{"name":"ci-lint","conclusion":"FAILURE"},{"name":"ci-e2e","status":"IN_PROGRESS"}]}
JSON
  exit 0
fi
if [ "$1" = "pr" ] && [ "$2" = "diff" ] && [ "$3" = "77" ]; then
  cat <<'DIFF'
diff --git a/a.txt b/a.txt
index e69de29..d00491f 100644
--- a/a.txt
+++ b/a.txt
@@ -0,0 +1 @@
+1
DIFF
  exit 0
fi
exit 1
EOF
chmod +x "$INSPECT_GH_BIN/gh"

insp_out="$(PATH="$INSPECT_GH_BIN:$PATH" python3 -B "$YT" github inspect-pr "https://github.com/acme/app/pull/77")"
check "P1: github inspect-pr が版・CI 集計・未チェック項目・diffSha256・patchId を 1 発で返す" \
  "$(jq -r '.[0] | "\(.headRefOid)|\(.checks.passed)|\(.checks.failed)|\(.checks.pending)|\(.uncheckedChecklist | length)|\((.patchId | length) == 40)|\((.diffSha256 | length) == 64)"' <<<"$insp_out")" \
  "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|1|1|1|1|true|true" yes

insp_nodiff="$(PATH="$INSPECT_GH_BIN:$PATH" python3 -B "$YT" github inspect-pr --no-diff "acme/app#77")"
check "P1: github inspect-pr --no-diff は diffSha256/patchId を省略して slug 形式も受理する" \
  "$(jq -r '.[0] | "\(.number)|\(has("patchId"))|\(has("diffSha256"))"' <<<"$insp_nodiff")" \
  "77|false|false" yes

insp_bad="$(PATH="$INSPECT_GH_BIN:$PATH" python3 -B "$YT" github inspect-pr "not-a-pr" 2>&1; echo "exit=$?")"
check "P1: github inspect-pr は不正参照で終了コード 1 を返す" "$insp_bad" "exit=1" yes

# 必須1: ask 変更で links を引き継ぎ忘れたとき、check missing --changes が CLEAR を再現して脱落 Issue を検出する
CLEAR_BOARD="$WORK/clear-missing-board"
mkdir -p "$CLEAR_BOARD"
cat >"$CLEAR_BOARD/issue-APP-1.json" <<'EOF'
{"title":"APP-1","column":"you","ask":"元の質問","detail":"元の本文","links":[{"label":"APP-99","url":"https://example.com/issue/APP-99"}],"handledAt":""}
EOF
printf '%s\n' "APP-99 関連イシュー" >"$WORK/clear-issues.txt"
echo '{"issue-APP-1": {"ask": "新しい質問", "detail": "新しい本文"}}' >"$WORK/clear-drop-links.json"
clear_miss="$(python3 -B "$YT" check missing --board "$CLEAR_BOARD" --changes "$WORK/clear-drop-links.json" --issues "$WORK/clear-issues.txt" 2>&1)"
check "P1: check missing --changes は ask 変更による links CLEAR 脱落を載せ漏れとして検出する" "$clear_miss" "APP-99" yes

# 必須2: 空 diff 時の patchId="" + patchIdError と無名失敗チェックの (unnamed) フォールバック
cat >"$INSPECT_GH_BIN/gh" <<'EOF'
#!/bin/bash
if [ "$1" = "pr" ] && [ "$2" = "view" ] && [ "$3" = "78" ]; then
  cat <<'JSON'
{"number":78,"url":"https://github.com/acme/app/pull/78","title":"Mode only","state":"OPEN","isDraft":false,"headRefOid":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","baseRefName":"main","mergeStateStatus":"CLEAN","reviewDecision":"","mergedAt":null,"body":"","statusCheckRollup":[{"conclusion":"FAILURE"}]}
JSON
  exit 0
fi
if [ "$1" = "pr" ] && [ "$2" = "diff" ] && [ "$3" = "78" ]; then
  exit 0
fi
exit 1
EOF
chmod +x "$INSPECT_GH_BIN/gh"
insp_empty="$(PATH="$INSPECT_GH_BIN:$PATH" python3 -B "$YT" github inspect-pr "acme/app#78")"
check "P1: 空 diff 時は patchId 空・patchIdError 設定・無名失敗チェックに (unnamed) が入る" \
  "$(jq -r '.[0] | "\(.patchId)|\(.patchIdError)|\(.checks.failedNames[0])"' <<<"$insp_empty")" \
  "|empty patch-id|(unnamed)" yes

# 推奨1: soft_problems（waitFor 対象欠落）は stderr に事前警告しつつ stdout に ops JSON を返す
echo '{"pr-100": {"title": "待ち", "column": "waiting", "waitFor": "確認中"}}' >"$WORK/soft-warn.json"
soft_err="$(python3 -B "$YT" board writes --board "$PR_E2E" --changes "$WORK/soft-warn.json" 2>&1 >/dev/null)"
check "P1: board writes が soft_problems を stderr に事前警告する" "$soft_err" "board-guard 事前警告" yes

# R2必須1: column/waitFor 省略の ask 更新で既存 waitFor（Issue ID 等）を保持する
WAIT_BOARD="$WORK/wait-keep-board"
mkdir -p "$WAIT_BOARD"
cat >"$WAIT_BOARD/issue-APP-2.json" <<'EOF'
{"title":"APP-2","column":"waiting","ask":"旧質問","detail":"旧本文","waitFor":"APP-88 の完了待ち","handledAt":""}
EOF
printf '%s\n' "APP-88 待ち先イシュー" >"$WORK/wait-issues.txt"
echo '{"issue-APP-2": {"ask": "新質問", "detail": "新本文"}}' >"$WORK/wait-ask-only.json"
wait_miss="$(python3 -B "$YT" check missing --board "$WAIT_BOARD" --changes "$WORK/wait-ask-only.json" --issues "$WORK/wait-issues.txt" 2>&1)"
check "P1 R2: column/waitFor 省略の ask 更新では既存 waitFor が保持され未掲載誤検知しない" "$wait_miss" "APP-88" no

# R2必須2: --receipt がボード上の古い _receipt.json より優先して今回レシートを評価する
cat >"$WAIT_BOARD/_receipt.json" <<'EOF'
{"sources":[{"name":"GitHub","status":"unverified","reason":"前回タイムアウト"}]}
EOF
printf '%s\n' '[{"name":"GitHub","status":"ok","found":1,"placed":1}]' >"$WORK/fresh-receipt.json"
rcpt_stale="$(python3 -B "$YT" check missing --board "$WAIT_BOARD" --expected-sources "GitHub" 2>&1)"
check "P1 R2: --receipt 無しではボード上の古い unverified _receipt が検出される" "$rcpt_stale" "未確認の発生源: GitHub" yes
rcpt_fresh="$(python3 -B "$YT" check missing --board "$WAIT_BOARD" --receipt "$WORK/fresh-receipt.json" --expected-sources "GitHub" 2>&1)"
check "P1 R2: --receipt 指定時は今回の ok レシートが優先され未確認誤検知しない" "$rcpt_fresh" "未確認の発生源: GitHub" no

# --- v5.0.0: domain と stopReason (scope / release_deploy 含む) の保存、choiceBindings 廃止エラーの検証 ---
V5_DOM_DIR="$WORK/v5-dom-board"
mkdir -p "$V5_DOM_DIR"
v5_dom_out="$(python3 -B "$YT" board writes --board "$V5_DOM_DIR" --changes - <<'EOF'
{"rel-acme-1": {"column": "you", "title": "本番デプロイ", "ask": "反映する？", "detail": "おすすめ: 反映する\n根拠: `a.py:1`\n読んだもの: a.py", "choices": ["反映する", "待つ"], "domain": "release_deploy", "stopReason": "scope", "rank": 1, "rankReason": "r"}}
EOF
)"
check "v5.0.0: board writes が domain (release_deploy) と stopReason (scope) を書き込みに含める" \
  "$(jq -r '.[0].data | "\(.domain)|\(.stopReason)"' <<<"$v5_dom_out")" "release_deploy|scope" yes

v5_bad_dom="$(echo '{"rel-acme-2": {"column": "you", "title": "不正dom", "ask": "?", "domain": "unknown_dom", "rank": 1, "rankReason": "r"}}' | python3 -B "$YT" board writes --board "$V5_DOM_DIR" --changes - 2>&1; echo "exit=$?")"
check "v5.0.0: 不正な domain は board writes で exit 1 になる" "$v5_bad_dom" "exit=1" yes

v5_cb_dep="$(echo '{"rel-acme-3": {"column": "you", "title": "廃止CB", "ask": "?", "choices": ["マージ"], "choiceBindings": {"マージ": {"action": "merge", "target": "acme/app#1"}}, "rank": 1, "rankReason": "r"}}' | python3 -B "$YT" board writes --board "$V5_DOM_DIR" --changes - 2>&1; echo "exit=$?")"
check "v5.0.0: 廃止された choiceBindings を渡すと domain/stopReason への移行案内を出して exit 1 になる" "$v5_cb_dep" "choiceBindings は v5.0.0 で廃止されました" yes

# --- Issue #103 ②: board writes の pair CLEAR と board.html の formatPair ---
PAIR_DIR="$WORK/pair-board"
mkdir -p "$PAIR_DIR"
cat >"$PAIR_DIR/issue-P1.json" <<'EOF'
{"title":"P1","column":"you","ask":"旧質問","detail":"旧本文","pair":{"peer":"Codex","verdict":"指摘なし"},"handledAt":""}
EOF
echo '{"issue-P1": {"ask": "新質問", "detail": "新本文", "rank": 1, "rankReason": "期限が 12/10"}}' >"$WORK/pair-clear.json"
pair_clear_out="$(python3 -B "$YT" board writes --board "$PAIR_DIR" --changes "$WORK/pair-clear.json")"
check "Issue#103: ask 変更時に未指定の pair 欄は CLEAR で null になる" "$(jq -r '.[0].data | has("pair") and .pair == null' <<<"$pair_clear_out")" "true" yes
if command -v node >/dev/null 2>&1; then
  pair_html_chk="$(node -e '
const fs = require("fs");
const html = fs.readFileSync(process.argv[1], "utf8");
const m = html.match(/function formatPair\(p\)\{[\s\S]*?\n  \}/);
const fn = new Function(m[0] + "\nreturn formatPair;")();
console.log([
  fn({peer:"Codex", verdict:"指摘なし"}),
  fn({peer:"sub", verdict:"採用", unreached:"Gemini"}),
  fn({exempt:"事実確認"}),
  fn(null),
].join("|"));
' "$(cd "$(dirname "$0")/.." && pwd)/skills/board/assets/board.html")"
  check "Issue#103: board.html の formatPair が構造化 pair を整形する" "$pair_html_chk" "Pair: Codex / 指摘なし|Pair: sub / 採用 (unreached: Gemini)|Pair (exempt): 事実確認|" yes
fi

# --- Issue #143: fail-closed 読み込み・epoch 比較・ORDER_ONLY handledAt 省略・decide column 省略事前検査・board.html ---
no_dir_out="$(python3 -B "$YT" board writes --board "$WORK/no-such-board" --changes "$WORK/pair-clear.json" 2>&1; echo "exit=$?")"
check "Issue#143: 存在しない --board フォルダは fail-closed（exit 1）で止める" "$no_dir_out" "exit=1" yes

ARR_BOARD="$WORK/arr-board"
mkdir -p "$ARR_BOARD"
printf '[]\n' >"$ARR_BOARD/pr-arr.json"
arr_out="$(python3 -B "$YT" board writes --board "$ARR_BOARD" --changes "$WORK/pair-clear.json" 2>&1; echo "exit=$?")"
check "Issue#143: ルートが配列の JSON を含む --board は fail-closed（exit 1）で止める" "$arr_out" "exit=1" yes

ISO_BOARD="$WORK/iso-board"
mkdir -p "$ISO_BOARD"
cat >"$ISO_BOARD/pr-subsec.json" <<'EOF'
{"title":"Subsec","no":1,"column":"you","ask":"どうする？","reply":"進める","repliedAt":"2026-12-12T00:00:00.500Z","handledAt":"2026-12-12T00:00:00Z","forwardedAt":"2026-12-12T09:00:00.500+09:00"}
EOF
iso_pend="$(python3 -B "$YT" board pending --board "$ISO_BOARD")"
check "Issue#143: repliedAt(.500Z) > handledAt(Z) を未処理返事として検出する" "$iso_pend" "pr-subsec" yes
iso_plan="$(python3 -B "$YT" board pending --board "$ISO_BOARD" --plan)"
check "Issue#143: forwardedAt(+09:00) == repliedAt(.500Z) を配送済みとして扱う" "$(jq -r '.alreadyForwarded | length' <<<"$iso_plan")" "1" yes

echo '{"pr-subsec": {"rank": 1, "rankReason": "最優先"}}' >"$WORK/order-only.json"
order_err_file="$WORK/order-only.err"
order_out="$(python3 -B "$YT" board writes --board "$ISO_BOARD" --changes "$WORK/order-only.json" 2>"$order_err_file")"
check "Issue#143: ORDER_ONLY 更新では handledAt を出力に含めず事前警告も出さない" "$(jq -r '.[0].data | has("handledAt")' <<<"$order_out")|$(wc -c <"$order_err_file" | tr -d ' ')" "false|0" yes

echo '{"pr-subsec": {"ask": "聞き直し", "detail": "詳細"}}' >"$WORK/subsec-ask.json"
subsec_ask_out="$(python3 -B "$YT" board writes --board "$ISO_BOARD" --changes "$WORK/subsec-ask.json" 2>&1; echo "exit=$?")"
check "Issue#143: repliedAt(.500Z) > handledAt(Z) の未処理返事あり項目は handled 無しの ask 変更を止める" "$subsec_ask_out" "exit=1" yes

DEC_BOARD="$WORK/dec-nocol-board"
mkdir -p "$DEC_BOARD"
cat >"$DEC_BOARD/issue-DEC-1.json" <<'EOF'
{"title":"DEC-1","column":"you","ask":"旧質問","detail":"おすすめ: 案A\n読んだもの: a.py\n根拠: a.py:1\n残す先: Issue","pair":{"peer":"Codex","verdict":"指摘なし"},"handledAt":""}
EOF
cat >"$DEC_BOARD/issue-DEC-WAIT.json" <<'EOF'
{"title":"DEC-WAIT","column":"waiting","waitFor":"owner/repo#9","ask":"旧質問","detail":"おすすめ: 案A\n読んだもの: a.py\n根拠: a.py:1\n残す先: Issue","handledAt":""}
EOF
cat >"$DEC_BOARD/issue-DEC-NOCOLKEY.json" <<'EOF'
{"title":"DEC-NOCOLKEY","ask":"旧質問","detail":"おすすめ: 案A\n読んだもの: a.py\n根拠: a.py:1\n残す先: Issue","pair":{"peer":"Codex","verdict":"指摘なし"},"handledAt":""}
EOF
echo '{"boardUrl":"https://claude.ai/code/artifact/1","decidePairReview":"all"}' >"$WORK/cfg-dec-all.json"
echo '{"issue-DEC-1": {"ask": "新質問", "detail": "おすすめ: 案B\n読んだもの: a.py\n根拠: a.py:2\n残す先: Issue"}}' >"$WORK/dec-ask-only.json"
dec_nocol_out="$(YOUR_TURN_CONFIG="$WORK/cfg-dec-all.json" python3 -B "$YT" board writes --board "$DEC_BOARD" --changes "$WORK/dec-ask-only.json" 2>&1; echo "exit=$?")"
check "Issue#143: 既存 decide(you) 項目の column 省略 ask 更新で pair 欠落を事前停止する" "$dec_nocol_out" "exit=1" yes
echo '{"issue-DEC-1": {"detail": "おすすめ: 案A\n読んだもの: a.py\n根拠: a.py:2\n残す先: Issue"}}' >"$WORK/dec-detail-only.json"
dec_det_out="$(YOUR_TURN_CONFIG="$WORK/cfg-dec-all.json" python3 -B "$YT" board writes --board "$DEC_BOARD" --changes "$WORK/dec-detail-only.json")"
check "Issue#143: 構造化 pair 付き decide(you) 項目の detail のみ部分更新は既存 pair を保持して通す" "$(jq -r '.[0].doc_id' <<<"$dec_det_out")" "issue-DEC-1" yes
echo '{"issue-DEC-1": {"pair": null}}' >"$WORK/dec-pair-null.json"
dec_pnull_out="$(YOUR_TURN_CONFIG="$WORK/cfg-dec-all.json" python3 -B "$YT" board writes --board "$DEC_BOARD" --changes "$WORK/dec-pair-null.json" 2>&1; echo "exit=$?")"
check "Issue#143: decide(you) 項目の pair: null 単独消去を事前停止する" "$dec_pnull_out" "exit=1" yes
echo '{"issue-DEC-NOCOLKEY": {"ask": "新質問", "detail": "おすすめ: 案B\n読んだもの: a.py\n根拠: a.py:2\n残す先: Issue"}}' >"$WORK/dec-nocolkey-ask.json"
dec_nck_out="$(YOUR_TURN_CONFIG="$WORK/cfg-dec-all.json" python3 -B "$YT" board writes --board "$DEC_BOARD" --changes "$WORK/dec-nocolkey-ask.json" 2>&1; echo "exit=$?")"
check "Issue#143: column キー省略の既存 decide 項目でも ask 更新時の pair 欠落を事前停止する" "$dec_nck_out" "exit=1" yes
echo '{"issue-DEC-WAIT": {"ask": "新質問", "detail": "おすすめ: 案B\n読んだもの: a.py\n根拠: a.py:2\n残す先: Issue"}}' >"$WORK/dec-wait-ask.json"
dec_wait_out="$(python3 -B "$YT" board writes --board "$DEC_BOARD" --changes "$WORK/dec-wait-ask.json")"
check "Issue#143: 既存 waiting 項目の column 省略 ask 更新は誤ブロックせず通す" "$(jq -r '.[0].doc_id' <<<"$dec_wait_out")" "issue-DEC-WAIT" yes

if command -v node >/dev/null 2>&1; then
  iso_html_chk="$(TZ=Asia/Tokyo node -e '
const fs = require("fs");
const html = fs.readFileSync(process.argv[1], "utf8");
const m = html.match(/var NAIVE_ISO_RE[\s\S]*?function hasActiveDispatch\(d\)\{[^\n]+\}/);
const fn = new Function("var COLS=[\"you\",\"waiting\",\"done\"];function colOf(d){return COLS.indexOf(d.column)>=0?d.column:\"you\";}\n" + m[0] + "\nreturn {waitingForClaude,isDispatched,hasActiveDispatch,isoCmp};")();
console.log([
  fn.waitingForClaude({repliedAt:"2026-12-12T00:00:00.500Z", handledAt:"2026-12-12T00:00:00Z"}),
  fn.isDispatched({column:"you", repliedAt:"2026-12-12T00:00:00.500Z", forwardedAt:"2026-12-12T09:00:00.500+09:00"}),
  fn.hasActiveDispatch({forwardedAt:"2026-12-12T00:00:00.500Z", handledAt:"2026-12-12T00:00:00Z"}),
  fn.isoCmp("2026-12-12T09:00:00+09:00", "2026-12-12T00:00:00Z"),
  fn.isoCmp("2026-12-12T00:00:00", "2026-12-12T00:00:00Z"),
  fn.isoCmp("2026-12-12T00:00:00.000501Z", "2026-12-12T00:00:00.000500Z") > 0,
].join("|"));
' "$(cd "$(dirname "$0")/.." && pwd)/skills/board/assets/board.html")"
  check "Issue#143: board.html の isoCmp がタイムゾーン省略(UTC)・マイクロ秒差を Python と一致させる" "$iso_html_chk" "true|true|true|0|0|true" yes
fi

# --- Issue #145 PR 1: askVersion 自動算出・replyId 保護・stopReason バリデーション ---
echo '{"issue-P3-1": {"column": "you", "title": "P3テスト", "ask": "進める？", "detail": "おすすめ: 進める\n読んだもの: a.py\n根拠: a.py:1", "choices": ["進める", "待つ"], "stopReason": "routine", "replyId": "forged", "askVersion": "forged", "rank": 1, "rankReason": "期限が 12/10"}}' >"$WORK/p3-new.json"
p3_out="$(python3 -B "$YT" board writes --board "$DEC_BOARD" --changes "$WORK/p3-new.json")"
check "Issue#145: board writes が askVersion を自動算出し replyId/手動 askVersion を除外・stopReason を保持する" \
  "$(jq -r '.[0].data | [((.askVersion | length) == 12 and .askVersion != "forged"), (has("replyId") | not), .stopReason] | join("|")' <<<"$p3_out")" \
  "true|true|routine" yes

echo '{"issue-P3-2": {"column": "you", "title": "不正SR", "ask": "?", "stopReason": "invalid_val"}}' >"$WORK/p3-bad-sr.json"
p3_bad_sr="$(python3 -B "$YT" board writes --board "$DEC_BOARD" --changes "$WORK/p3-bad-sr.json" 2>&1; echo "exit=$?")"
check "Issue#145: 不正な stopReason は board writes で exit 1 になる" "$p3_bad_sr" "exit=1" yes

# --- v5.0.0: 旧版の choiceBindings が残る既存項目の choices 更新はブロックされず通る ---
echo '{"title":"既存旧CB","column":"you","ask":"?","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#1"}},"rank":1,"rankReason":"r"}' >"$DEC_BOARD/issue-P3-CB5.json"
echo '{"issue-P3-CB5": {"choices": ["別選択肢", "やらない"]}}' >"$WORK/p3-cb-choices-only.json"
check "v5.0.0: 旧版の choiceBindings が残る既存項目でも choices 更新がブロックされず通る" \
  "$(python3 -B "$YT" board writes --board "$DEC_BOARD" --changes "$WORK/p3-cb-choices-only.json" >/dev/null 2>&1; echo "exit=$?")" "exit=0" yes

# 優先度4: recommendedChoice 上流バリデーション
echo '{"issue-P4-RC1": {"column": "you", "title": "RC正常", "ask": "?", "choices": ["案A", "案B"], "recommendedChoice": "案A", "rank": 1, "rankReason": "期限が 12/10"}}' >"$WORK/p4-rc-ok.json"
check "優先度4: choices に含まれる recommendedChoice は board writes を通る" \
  "$(python3 -B "$YT" board writes --board "$DEC_BOARD" --changes "$WORK/p4-rc-ok.json" | jq -r '.[0].data.recommendedChoice')" "案A" yes

echo '{"issue-P4-RC2": {"column": "you", "title": "RC不正", "ask": "?", "choices": ["案A", "案B"], "recommendedChoice": "存在しない案"}}' >"$WORK/p4-rc-bad.json"
check "優先度4: choices に含まれない recommendedChoice は board writes で exit 1 になる" \
  "$(python3 -B "$YT" board writes --board "$DEC_BOARD" --changes "$WORK/p4-rc-bad.json" 2>&1; echo "exit=$?")" "exit=1" yes

# Step 1 回帰: detail のみ更新したときに古い recommendedChoice が残留せず新 detail から再解決されること
mkdir -p "$WORK/rc-upd-board/items"
cat >"$WORK/rc-upd-board/items/issue-RC-UPD.json" <<'EOF'
{"column":"you","title":"再出題","ask":"どれにする？","choices":["案A","案B"],"recommendedChoice":"案A","detail":"おすすめ: 案A\n根拠: `a.py:1`\n読んだもの: a.py","handledAt":""}
EOF
echo '{"issue-RC-UPD": {"detail": "おすすめ: 案B\n根拠: `a.py:2`\n読んだもの: a.py"}}' >"$WORK/rc-upd-b.json"
check "Step1: detail 更新でおすすめが案Bへ変わると recommendedChoice も案Bへ自動更新される" \
  "$(python3 -B "$YT" board writes --board "$WORK/rc-upd-board" --changes "$WORK/rc-upd-b.json" | jq -r '.[0].data.recommendedChoice')" "案B" yes
echo '{"issue-RC-UPD": {"detail": "おすすめ: 曖昧表現\n根拠: `a.py:2`\n読んだもの: a.py"}}' >"$WORK/rc-upd-ambig.json"
check "Step1: detail 更新でおすすめが曖昧になると旧 recommendedChoice を引き継がず exit 1 で止める" \
  "$(python3 -B "$YT" board writes --board "$WORK/rc-upd-board" --changes "$WORK/rc-upd-ambig.json" 2>&1; echo "exit=$?")" "exit=1" yes

# Step 2: board pending --plan の 1発集約欄（external_post は長い detail でも切り詰めない）、board writes/receipt の stdin ("-") 対応
mkdir -p "$WORK/s2-board/items"
python3 -c '
import json, sys
d = {
    "column": "you", "title": "PR確認", "ask": "マージする？", "state": "sha1234",
    "choices": ["マージする", "やめる"], "recommendedChoice": "マージする",
    "domain": "pr_merge", "stopReason": "irreversible",
    "detail": "おすすめ: マージする\n" + ("あ" * 700),
    "reply": "マージする", "repliedAt": "2026-12-12T01:00:00Z", "handledAt": ""
}
open(sys.argv[1], "w", encoding="utf-8").write(json.dumps(d, ensure_ascii=False))
d_ext = {
    "column": "you", "title": "投稿確認", "ask": "投稿する？", "state": "v1",
    "choices": ["投稿する", "やめる"], "recommendedChoice": "投稿する",
    "domain": "external_post", "stopReason": "external",
    "detail": "おすすめ: 投稿する\n--- 投稿する文面 ---\n" + ("い" * 700) + "\n---",
    "reply": "投稿する", "repliedAt": "2026-12-12T01:01:00Z", "handledAt": ""
}
open(sys.argv[2], "w", encoding="utf-8").write(json.dumps(d_ext, ensure_ascii=False))
' "$WORK/s2-board/items/pr-acme-app-1.json" "$WORK/s2-board/items/pr-acme-app-2.json"
cat >"$WORK/s2-session.jsonl" <<'EOF'
{"type":"assistant","message":{"id":"msg_1","content":[]}}
{"type":"assistant","message":{"id":"msg_1","content":[]}}
{"type":"assistant","isSidechain":true,"message":{"id":"msg_side","content":[]}}
{"type":"system","subtype":"compact_boundary"}
EOF
s2_plan="$(python3 -B "$YT" board pending --board "$WORK/s2-board" --plan)"
check "Step2: board pending --plan が state/choices/domain/stopReason/detailTruncated を返し external_post 下書きは全文保持する（#244・v5.0.0）" \
  "$(jq -r '[.items[0].state, .items[0].recommendedChoice, .items[0].domain, .items[0].stopReason, .items[0].detailTruncated, (.items[1].detailTruncated // false), (.items[1].detail | length > 700), has("sessionHealth")] | join("|")' <<<"$s2_plan")" \
  "sha1234|マージする|pr_merge|irreversible|true|false|true|false" yes
s2_writes_err="$(CLAUDE_TRANSCRIPT_PATH="$WORK/s2-session.jsonl" python3 -B "$YT" board writes --board "$WORK/s2-board" --changes - <<<'{"issue-STDIN-1": {"column": "you", "title": "stdin", "ask": "?", "rank": 1, "rankReason": "期限が 12/10"}}' 2>&1 >/dev/null)"
check "Step2: board writes はコンパクション済みセッションでも switch.md の自動交代警告を出さない（#244）" \
  "$(grep -c 'switch.md' <<<"$s2_writes_err")" "0" yes
s2_env_file="$WORK/s2-claude-env.sh"
CLAUDE_ENV_FILE="$s2_env_file" YOUR_TURN_CONFIG_DIR="$WORK/no-cfg" python3 -B "$YT" hook session-start <<<'{"session_id":"sess-abc","transcript_path":"/tmp/sess-abc.jsonl"}' >/dev/null
check "Step2: session-start が CLAUDE_ENV_FILE へ CLAUDE_SESSION_ID と CLAUDE_TRANSCRIPT_PATH を書き出す" \
  "$(grep -c 'CLAUDE_SESSION_ID=sess-abc' "$s2_env_file")|$(grep -c 'CLAUDE_TRANSCRIPT_PATH=/tmp/sess-abc.jsonl' "$s2_env_file")" "1|1" yes
s2_stdin_w="$(printf '%s\n' '{"issue-STDIN-1": {"column": "you", "title": "stdin", "ask": "?", "rank": 1, "rankReason": "期限が 12/10"}}' | python3 -B "$YT" board writes --board "$WORK/s2-board" --changes - | jq -r '.[0].doc_id')"
s2_stdin_r="$(printf '%s\n' '[{"name":"github","status":"ok","found":1,"placed":1}]' | python3 -B "$YT" board receipt --board "$WORK/s2-board" --sources - | jq -r '.[0].doc_id')"
check "Step2: board writes --changes - と board receipt --sources - が標準入力から JSON を受け取る" \
  "${s2_stdin_w}|${s2_stdin_r}" "issue-STDIN-1|_receipt" yes

# --- v3.4.0 & v5.0.0: pair 削除 tombstone、PR番号相乗り阻止、external_post 全文必須、ON HOLD セッション集約、board.html links/domain 保存 ---
mkdir -p "$WORK/v340-board/items"
cat >"$WORK/v340-board/items/pr-acme-app-10.json" <<'EOF'
{"column":"you","title":"PR 10","url":"https://github.com/acme/app/pull/10","ask":"進める？","choices":["旧選択肢","やらない"],"domain":"pr_merge","stopReason":"irreversible","pair":{"peer":"Codex","verdict":"指摘なし","unreached":"Gemini"},"detail":"おすすめ: 旧選択肢\n根拠: `a.py:1`\n読んだもの: a.py\n残す先: Issue","handledAt":""}
EOF
cat >"$WORK/v340-board/items/issue-hold-1.json" <<'EOF'
{"column":"you","hold":true,"holdAt":"2026-12-01T00:00:00Z","session":"session_hold_abc","title":"保留中案件","updatedAt":"2026-12-01T00:00:00Z"}
EOF
v340_upd="$(python3 -B "$YT" board writes --board "$WORK/v340-board" --changes - <<'EOF'
{"pr-acme-app-10": {"choices": ["新選択肢", "やらない"], "pair": {"exempt": "事実を確かめる Issue"}, "detail": "おすすめ: 新選択肢\n根拠: `a.py:2`\n読んだもの: a.py\n残す先: Issue"}}
EOF
)"
check "v3.4.0: board writes(update) が消えた pair キーに {\"__delete__\": true} を補完する" \
  "$(jq -r '.[0].data | [.pair.peer.__delete__, .pair.unreached.__delete__, .pair.exempt] | join("|")' <<<"$v340_upd")" \
  "true|true|事実を確かめる Issue" yes

v340_set="$(python3 -B "$YT" board writes --board "$WORK/v340-board" --changes - <<'EOF'
{"pr-acme-app-11": {"column": "you", "url": "https://github.com/acme/app/pull/11", "title": "PR 11", "ask": "マージ？", "choices": ["マージする", "やらない"], "domain": "pr_merge", "stopReason": "irreversible", "detail": "おすすめ: マージする\n根拠: `a.py:1`\n読んだもの: a.py", "rank": 1, "rankReason": "期限が 12/10"}}
EOF
)"
check "v3.4.0: board writes(set) の新規作成には __delete__ を混入させない" \
  "$(jq -r '.[0] | "\(.op)|\(tostring | contains("__delete__"))"' <<<"$v340_set")" \
  "set|false" yes

v340_piggy="$(python3 -B "$YT" board writes --board "$WORK/v340-board" --changes - <<'EOF' 2>&1; echo "exit=$?"
{"pr-acme-app-10": {"url": "https://github.com/acme/app/pull/99", "choices": ["#99をマージ", "やらない"], "detail": "おすすめ: #99をマージ\n根拠: `a.py:1`\n読んだもの: a.py\n残す先: Issue"}}
EOF
)"
check "v5.0.0: 別 PR 番号への url 相乗りを board writes が上流で拒否する" "$v340_piggy" "exit=1" yes

v340_ext_nodraft="$(python3 -B "$YT" board writes --board "$WORK/v340-board" --changes - <<'EOF' 2>&1; echo "exit=$?"
{"pr-acme-app-12": {"column": "you", "url": "https://github.com/acme/app/pull/12", "title": "PR 12", "ask": "どう進める？", "choices": ["コメントする", "やらない"], "domain": "external_post", "stopReason": "external", "detail": "/tmp/draft.md", "rank": 1, "rankReason": "期限が 12/10"}}
EOF
)"
check "v5.0.0: ask に投稿語が無くても domain=external_post で detail がパスのみなら board writes が拒否する" "$v340_ext_nodraft" "exit=1" yes

python3 -c '
import json, sys
with open(sys.argv[1], "w", encoding="utf-8") as f:
    for i in range(100):
        f.write(json.dumps({"type": "assistant", "message": {"id": f"msg_{i}", "content": []}}) + "\n")
' "$WORK/v340-100turns.jsonl"
v340_plan="$(python3 -B "$YT" board pending --board "$WORK/v340-board" --plan)"
check "v3.4.0: board pending --plan が ON HOLD 件数・セッション一覧を返す" \
  "$(jq -r '[has("sessionHealth"), .onHoldCount, .onHoldSessions[0].session] | join("|")' <<<"$v340_plan")" \
  "false|1|session_hold_abc" yes

if command -v node >/dev/null 2>&1; then
  html_links_chk="$(node -e '
const fs = require("fs");
const html = fs.readFileSync(process.argv[1], "utf8");
const hasLinksInSave = /var entry = \{[\s\S]*?links:\s*Array\.isArray\(cur\.links\)\s*\?\s*cur\.links\s*:\s*\[\]/.test(html);
const m = html.match(/function formatPair\(p\)\{[\s\S]*?\n  \}/);
const formatPair = new Function(m[0] + "\nreturn formatPair;")();
console.log([
  hasLinksInSave,
  formatPair({__delete__: true}),
  formatPair({exempt: "事実確認", peer: {__delete__: true}}),
].join("|"));
' "$(cd "$(dirname "$0")/.." && pwd)/skills/board/assets/board.html")"
  check "v3.4.0: board.html の saveReply が replies[] に links を保存し formatPair が __delete__ を無視する" \
    "$html_links_chk" "true||Pair (exempt): 事実確認" yes
fi

# --- v3.4.2: 疎ランク自動維持・No-Op 差分除去（60 件 TODO ボードでの書き込み圧縮・手並べ保全・レガシー補完・check missing 互換） ---
SPARSE_DIR="$WORK/sparse-board/items"
mkdir -p "$SPARSE_DIR"
python3 -B - "$YT" "$SPARSE_DIR" "$WORK/sparse-changes.json" "$WORK/sparse-diffonly.json" <<'PY'
import importlib.util, json, os, sys
yt_dir = os.path.dirname(os.path.realpath(sys.argv[1]))
sys.path.insert(0, yt_dir)
from yt.decisions import compute_ask_version

bdir, full_chg_path, diff_chg_path = sys.argv[2], sys.argv[3], sys.argv[4]
for i in range(1, 61):
    det = f"おすすめ: 進める\n根拠: `item_{i}.py:1`\n読んだもの: item_{i}.py"
    ch = ["進める", "待つ"]
    doc = {
        "column": "you",
        "title": f"既存項目 {i}",
        "ask": f"項目 {i} を進めるか",
        "detail": det,
        "choices": ch,
        "recommendedChoice": "進める",
        "askVersion": compute_ask_version(det, ch, None),
        "rank": i,
        "rankReason": f"優先度 {i}",
        "no": i,
        "handledAt": "",
        "updatedAt": "2026-12-10T00:00:00Z",
    }
    if i == 5:
        doc["userAfter"] = "todo-02"
        doc["userMovedAt"] = "2026-12-11T00:00:00Z"
    with open(os.path.join(bdir, f"todo-{i:02d}.json"), "w", encoding="utf-8") as f:
        json.dump(doc, f, ensure_ascii=False)

# 60 件既存のうち先頭 2 件新規挿入 + 10番目と11番目の間に 1 件新規挿入 + todo-50 を 3 番目へ移動（他 59 件は実質変更なしのまま全 63 件を 1..63 で渡す）
desired = [
    ("new-top-1", True),
    ("new-top-2", True),
    ("todo-01", False),
    ("todo-02", False),
    ("todo-50", False),
] + [(f"todo-{i:02d}", False) for i in range(3, 11)] + [
    ("new-mid-1", True),
] + [(f"todo-{i:02d}", False) for i in range(11, 61) if i != 50]

full_changes = {}
for idx, (iid, is_new) in enumerate(desired, 1):
    if is_new:
        full_changes[iid] = {
            "column": "you",
            "title": f"新規 {iid}",
            "ask": f"{iid} を確認",
            "detail": f"おすすめ: 進める\n根拠: `{iid}.py:1`\n読んだもの: {iid}.py",
            "choices": ["進める", "待つ"],
            "rank": idx,
            "rankReason": f"新規緊急 {idx}",
        }
    else:
        num = int(iid.split("-")[1])
        full_changes[iid] = {
            "column": "you",
            "title": f"既存項目 {num}",
            "ask": f"項目 {num} を進めるか",
            "detail": f"おすすめ: 進める\n根拠: `item_{num}.py:1`\n読んだもの: item_{num}.py",
            "choices": ["進める", "待つ"],
            "rank": idx,
            "rankReason": "緊急割り込みへ変更" if iid == "todo-50" else f"優先度 {num}",
        }
with open(full_chg_path, "w", encoding="utf-8") as f:
    json.dump(full_changes, f, ensure_ascii=False)

with open(diff_chg_path, "w", encoding="utf-8") as f:
    json.dump({
        "issue-APP-777": {
            "column": "you",
            "title": "APP-777 差分のみ先頭挿入",
            "ask": "始めるか",
            "detail": "おすすめ: 始める\n根拠: `app.py:1`\n読んだもの: app.py",
            "choices": ["始める", "待つ"],
            "rank": 1,
            "rankReason": "最優先",
        }
    }, f, ensure_ascii=False)
PY
echo '{"lastNo":60}' >"$SPARSE_DIR/_seq.json"  # 全件の書き出しには _seq がある（無いと一部だけの書き出しと見なして項番を振らない）

sparse_out="$(python3 -B "$YT" board writes --board "$WORK/sparse-board" --changes "$WORK/sparse-changes.json" --now 2026-12-15T00:00:00Z)"
check "v3.4.2: 63 件全渡しでも未変更 59 件は No-Op 除外され新規 3 件 + 順位移動 1 件の計 4 件のみ出力される" \
  "$(jq -r 'map(select(.doc_id != "_seq")) | [length, (map(.doc_id) | sort | join(",")), (.[] | select(.doc_id == "todo-50") | .data | [has("updatedAt"), has("detail"), .rank] | join(":"))] | join("|")' <<<"$sparse_out")" \
  "4|new-mid-1,new-top-1,new-top-2,todo-50|false:false:2.5" yes

if command -v node >/dev/null 2>&1; then
  sparse_sort_chk="$(node -e '
const fs = require("fs"), path = require("path");
const html = fs.readFileSync(process.argv[1], "utf8");
const m = html.match(/var NAIVE_ISO_RE[\s\S]*?function arrange\(list\)\{[\s\S]*?\n  \}/);
const fn = new Function("var COLS=[\"you\",\"waiting\",\"done\"];function colOf(d){return COLS.indexOf(d.column)>=0?d.column:\"you\";}\n" + m[0] + "\nreturn {byOrder, manual};")();
const bdir = process.argv[2];
const ops = JSON.parse(process.argv[3]);
const db = {};
for (const fnm of fs.readdirSync(bdir)) {
  if (fnm.endsWith(".json") && !fnm.startsWith("_")) db[fnm.slice(0, -5)] = JSON.parse(fs.readFileSync(path.join(bdir, fnm), "utf8"));
}
for (const op of ops) {
  if (op.doc_id.startsWith("_")) continue;
  if (op.op === "set") db[op.doc_id] = op.data;
  else Object.assign(db[op.doc_id], op.data);
}
const entries = Object.entries(db).sort(fn.byOrder).map(e => e[0]);
const expected = ["new-top-1","new-top-2","todo-01","todo-02","todo-50",
  ...Array.from({length: 8}, (_, k) => "todo-" + String(k + 3).padStart(2, "0")),
  "new-mid-1",
  ...Array.from({length: 50}, (_, k) => k + 11).filter(n => n !== 50).map(n => "todo-" + String(n).padStart(2, "0")),
];
console.log([JSON.stringify(entries) === JSON.stringify(expected), fn.manual(db["todo-05"]), db["todo-01"].updatedAt].join("|"));
process.exit(0);
' "$(cd "$(dirname "$0")/.." && pwd)/skills/board/assets/board.html" "$SPARSE_DIR" "$sparse_out")"
  check "v3.4.2: board.html 実ソートで 63 件の希望順位が完全一致し未変更項目の manual 手並べと updatedAt が保全される" \
    "$sparse_sort_chk" "true|true|2026-12-10T00:00:00Z" yes
fi

diffonly_out="$(python3 -B "$YT" board writes --board "$WORK/sparse-board" --changes "$WORK/sparse-diffonly.json" --now 2026-12-15T00:00:00Z)"
printf '%s\n' "APP-777 新規案件" >"$WORK/sparse-issues.txt"
diffonly_miss="$(python3 -B "$YT" check missing --board "$WORK/sparse-board" --changes "$WORK/sparse-diffonly.json" --issues "$WORK/sparse-issues.txt" 2>&1)"
check "v3.4.2: 差分のみ changes でも既存 rank=1 と衝突しない 0.5 が採番され check missing --changes も通過する" \
  "$(jq -r 'map(select(.doc_id != "_seq")) | [length, .[0].data.rank] | join("|")' <<<"$diffonly_out")|$(grep -c 'APP-777' <<<"$diffonly_miss")" \
  "1|0.5|0" yes

# 完全同一内容の単体 update は [] になり、askVersion/recommendedChoice 未設定の旧項目はバックフィルされる
cat >"$SPARSE_DIR/legacy-todo.json" <<'EOF'
{"column":"you","title":"旧形式","no":61,"ask":"確認","detail":"おすすめ: 進める\n根拠: `a.py:1`\n読んだもの: a.py","choices":["進める","待つ"],"handledAt":""}
EOF
noop_and_backfill="$(python3 -B "$YT" board writes --board "$WORK/sparse-board" --changes - <<'EOF'
{
  "todo-01": {
    "column": "you",
    "title": "既存項目 1",
    "ask": "項目 1 を進めるか",
    "detail": "おすすめ: 進める\n根拠: `item_1.py:1`\n読んだもの: item_1.py",
    "choices": ["進める", "待つ"]
  },
  "legacy-todo": {
    "column": "you",
    "title": "旧形式",
    "ask": "確認",
    "detail": "おすすめ: 進める\n根拠: `a.py:1`\n読んだもの: a.py",
    "choices": ["進める", "待つ"]
  }
}
EOF
)"
check "v3.4.2: 完全同一項目は 0 件に除外しつつ、recommendedChoice/askVersion 欠落の旧項目はバックフィルする" \
  "$(jq -r 'map(select(.doc_id != "_seq")) | [length, .[0].doc_id, .[0].data.recommendedChoice, ((.[0].data.askVersion | length) == 12)] | join("|")' <<<"$noop_and_backfill")" \
  "1|legacy-todo|進める|true" yes

# Codex レビュー回帰:
# 1) 差分入力で既存項目の rank だけを 0.5 に動かす更新が No-Op で消えないこと
# 2) 旧項目への ORDER_ONLY 更新で updatedAt を進めず userMovedAt を壊さないこと
# 3) 既存 links に原典 URL を持つ項目で同じ links + 新しい detail を渡しても No-Op 除去後に board-guard が誤拒否しないこと
cat >"$SPARSE_DIR/legacy-manual.json" <<'EOF'
{"column":"you","title":"旧手並べ","no":62,"ask":"確認","detail":"おすすめ: 進める\n根拠: `a.py:1`\n読んだもの: a.py","choices":["進める","待つ"],"rank":90,"rankReason":"旧理由","userAfter":"todo-01","userMovedAt":"2026-12-11T00:00:00Z","updatedAt":"2026-12-10T00:00:00Z","handledAt":""}
EOF
cat >"$SPARSE_DIR/links-source-only.json" <<'EOF'
{"column":"you","title":"links原典","no":63,"ask":"確認","detail":"おすすめ: 進める\n根拠: 旧根拠 #1","choices":["進める","待つ"],"recommendedChoice":"進める","links":[{"label":"PR","url":"https://github.com/acme/app/pull/1"}],"handledAt":""}
EOF
codex_reg_out="$(python3 -B "$YT" board writes --board "$WORK/sparse-board" --now 2026-12-15T00:00:00Z --changes - <<'EOF'
{
  "todo-03": {"rank": 0.5, "rankReason": "優先度 3"},
  "new-slot-1": {"column": "you", "title": "先頭挿入X", "ask": "?", "rank": 1, "rankReason": "先頭"},
  "new-slot-3": {"column": "you", "title": "3番手挿入Y", "ask": "?", "rank": 3, "rankReason": "3番手"},
  "legacy-manual": {"rank": 85, "rankReason": "順位のみ微調整"},
  "links-source-only": {
    "detail": "おすすめ: 進める\n根拠: 新根拠 #2",
    "links": [{"label": "PR", "url": "https://github.com/acme/app/pull/1"}]
  }
}
EOF
)"
check "v3.4.2 Codex回帰: 差分複数区間挿入(X<1<2<Y<3)・既存順位移動(0.25)・旧項目ORDER_ONLYのupdatedAt非更新・既存links原典保持更新が通る" \
  "$(jq -r 'map(select(.doc_id != "_seq")) | [length, (.[] | select(.doc_id=="todo-03") | .data.rank), ((.[] | select(.doc_id=="new-slot-1") | .data.rank) < 1), (((.[] | select(.doc_id=="new-slot-3") | .data.rank) > 2) and ((.[] | select(.doc_id=="new-slot-3") | .data.rank) < 4)), (.[] | select(.doc_id=="legacy-manual") | (.data | has("updatedAt"))), (.[] | select(.doc_id=="links-source-only") | (.data | has("links")))] | join("|")' <<<"$codex_reg_out")" \
  "5|0.25|true|true|false|false" yes

mkdir -p "$WORK/respace-board/items"
cat >"$WORK/respace-board/items/u1.json" <<'EOF'
{"column":"you","title":"旧件名","ask":"?","rank":1e-6,"rankReason":"先頭","repliedAt":"2026-12-15T01:00:00Z","handledAt":""}
EOF
cat >"$WORK/respace-board/items/u2.json" <<'EOF'
{"column":"you","title":"2番手","ask":"?","rank":2e-6,"rankReason":"次点","handledAt":""}
EOF
respace_out="$(python3 -B "$YT" board writes --board "$WORK/respace-board" --now 2026-12-15T02:00:00Z --changes - <<'EOF'
{
  "u1": {"title": "更新後件名", "forwarded": true},
  "mid": {"column": "you", "title": "極小間隔挿入", "ask": "?", "rank": 2e-6, "rankReason": "間"}
}
EOF
)"
check "v3.4.2 Round3回帰: 全体再採番(need_respace)発生時も同一バッチのtitle変更とforwardedAtを捨てずに重ねる" \
  "$(jq -r '[(.[] | select(.doc_id=="u1") | .data.rank), (.[] | select(.doc_id=="u1") | .data.title), (.[] | select(.doc_id=="u1") | .data.forwardedAt), (.[] | select(.doc_id=="mid") | .data.rank), (.[] | select(.doc_id=="u2") | .data.rank)] | join("|")' <<<"$respace_out")" \
  "1000|更新後件名|2026-12-15T01:00:00Z|2000|3000" yes

# --- 窓口を軽くする: dispatch_session（#187）・判断の要る項目だけ詳しく返す・待ち先の照合・writes --out ---
LT="$WORK/light-board"
mkdir -p "$LT"
cat >"$LT/issue-acme-20.json" <<'EOF'
{"title":"Issue #20","no":20,"column":"you","url":"https://github.com/acme/app/issues/20","work":"acme/app#20","ask":"作業のセッションで始めるか","choices":["始める","やらない"],"choiceWork":{"始める":"build"},"detail":"長い説明","reply":"始める","replyNote":"テストも足す","repliedAt":"2026-12-10T01:00:00Z","handledAt":""}
EOF
cat >"$LT/pr-acme-app-21.json" <<'EOF'
{"title":"PR 21","no":21,"column":"you","session":"session_w21","url":"https://github.com/acme/app/pull/21","ask":"どうする","choices":["直す"],"detail":"長い説明","reply":"直す","repliedAt":"2026-12-10T01:01:00Z","handledAt":""}
EOF
cat >"$LT/chat-done-dep.json" <<'EOF'
{"title":"前提","no":22,"column":"done","ask":"済み","handledAt":""}
EOF
cat >"$LT/chat-wait-dep.json" <<'EOF'
{"title":"前提待ち","no":23,"column":"waiting","ask":"前提を待つ","waitFor":"chat-done-dep が終わったら再開","handledAt":"","updatedAt":"2026-12-09T00:00:00Z"}
EOF
echo '{"lastNo":23}' >"$LT/_seq.json"  # 全件の書き出しには _seq がある
lt_plan="$(YOUR_TURN_STATE_DIR="$WORK/lt-state" python3 -B "$YT" board pending --board "$LT" --plan)"
check "pending --plan が choiceWork の選択肢を選んだ返事を dispatch_session にし、手順書・対象・補足・項目ファイルを返す" \
  "$(jq -r '.items[] | select(.id=="issue-acme-20") | [.route, .playbook, .url, .work, .replyNote, (.file | endswith("issue-acme-20.json")), has("detail")] | join("|")' <<<"$lt_plan")" \
  "dispatch_session|build|https://github.com/acme/app/issues/20|acme/app#20|テストも足す|true|false" yes
check "pending --plan は作業のセッションへ回すだけの項目に detail・choices を載せない" \
  "$(jq -r '.items[] | select(.id=="pr-acme-app-21") | [.route, .session, has("detail"), has("choices")] | join("|")' <<<"$lt_plan")" \
  "forward_session|session_w21|false|false" yes
check "pending --plan が待ち先の照合で、参照先が DONE になった WAITING の項目を返す" \
  "$(jq -r '.waiting[] | select(.section=="参照先の項目が終わった待ちの項目") | .items[0]' <<<"$lt_plan")" "chat-wait-dep: 参照先 chat-done-dep が DONE" yes

echo '{"issue-acme-20": {"choices": ["始める", "やらない"], "choiceWork": {"始める": "deploy"}}}' >"$WORK/cw-bad.json"
check "board writes が choiceWork に build / decide / pr-fix 以外を書くと止まる" \
  "$(python3 -B "$YT" board writes --board "$LT" --changes "$WORK/cw-bad.json" --max-age-minutes 0 2>&1; echo "exit=$?")" "exit=1" yes
echo '{"pr-acme-app-30": {"column": "you", "url": "https://github.com/acme/app/pull/30", "title": "PR 30", "ask": "?", "choices": ["マージする", "やらない"], "choiceBindings": {"マージする": {"action": "merge", "target": "acme/app#30"}}, "choiceWork": {"マージする": "pr-fix"}}}' >"$WORK/cw-both.json"
check "board writes が同じ選択肢を choiceBindings と choiceWork の両方に書くと止まる" \
  "$(python3 -B "$YT" board writes --board "$LT" --changes "$WORK/cw-both.json" 2>&1; echo "exit=$?")" "exit=1" yes

echo '{"issue-acme-20": {"column": "waiting", "ask": "作業のセッションが進める", "waitFor": "session_w20 の報告", "detail": "", "handled": true}, "chat-new-1": {"title": "新規", "column": "you", "ask": "?", "rank": 1, "rankReason": "期限が 12/10"}}' >"$WORK/lt-changes.json"
lt_full="$(python3 -B "$YT" board writes --board "$LT" --changes "$WORK/lt-changes.json" --now 2026-12-10T02:00:00Z --max-age-minutes 0)"
lt_slim="$(python3 -B "$YT" board writes --board "$LT" --changes "$WORK/lt-changes.json" --now 2026-12-10T02:00:00Z --max-age-minutes 0 --out "$WORK/lt-out")"
# 新しい項目（chat-new-1）に項番を振るので、項番の最後の番号を残す _seq の書き込みも出る
check "board writes --out は中身をファイルに置き、write_db に渡す writes には op・doc_id・file_path だけを出す" \
  "$(jq -r '[length, (map(has("data")) | any), (map(.file_path | test("/lt-out/[^/]+[.]json$")) | all)] | map(tostring) | join("|")' <<<"$lt_slim")" \
  "3|false|true" yes
check "board writes --out のファイルの中身は、--out なしの出力の data と同じ" \
  "$(jq -c --slurpfile f "$WORK/lt-out/issue-acme-20.json" '(.[] | select(.doc_id=="issue-acme-20") | .data) == $f[0]' <<<"$lt_full")" "true" yes
lt_req="$(jq -nc --argjson w "$lt_slim" '{session_id: "board-test", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/board-test", db_op: "batch", writes: $w}}')"
lt_dec="$(BOARD_GUARD_BOARD_ID=board-test BOARD_GUARD_STATE_DIR="$WORK/guard-lt" python3 -B "$YT" hook board-guard <<<"$lt_req" | jq -r '.hookSpecificOutput.permissionDecision // "none"')"
check "board-guard は writes --out の file_path を読んで検査し、正しい書き込みを止めない" "${lt_dec:-none}" "none" yes
lt_bad_req="$(jq -nc --arg fp "$WORK/lt-out/chat-new-1.json" '{session_id: "board-test", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/board-test", db_op: "batch", writes: [{op: "set", collection: "items", doc_id: "chat-new-1", file_path: $fp}]}}')"
jq '. + {reply: "AI が書いた返事"}' "$WORK/lt-out/chat-new-1.json" >"$WORK/lt-out/tmp.json" && mv "$WORK/lt-out/tmp.json" "$WORK/lt-out/chat-new-1.json"
lt_bad="$(BOARD_GUARD_BOARD_ID=board-test BOARD_GUARD_STATE_DIR="$WORK/guard-lt" python3 -B "$YT" hook board-guard <<<"$lt_bad_req" | jq -r '.hookSpecificOutput.permissionDecision // "none"')"
check "board-guard は file_path の中身に返事の欄があれば止める（writes --out でも返事を守る）" "${lt_bad:-none}" "deny" yes

# 返事のあとに対象・手順書を変えて、別の作業へ委任しない（レビュー指摘 1・2）
echo '{"issue-acme-20": {"url": "https://github.com/acme/app/issues/99", "work": "acme/app#99"}}' >"$WORK/cw-retarget.json"
check "board writes は作業のセッションへ回す返事が残る項目の対象（url・work）を handled なしで変えられない" \
  "$(python3 -B "$YT" board writes --board "$LT" --changes "$WORK/cw-retarget.json" --max-age-minutes 0 2>&1; echo "exit=$?")" "exit=1" yes
echo '{"issue-acme-20": {"choiceBindings": {"始める": {"action": "merge", "target": "acme/app#20"}}}}' >"$WORK/cw-addcb.json"
check "board writes は choiceWork の選択肢に、あとから choiceBindings だけを足す更新も止める" \
  "$(python3 -B "$YT" board writes --board "$LT" --changes "$WORK/cw-addcb.json" --max-age-minutes 0 2>&1; echo "exit=$?")" "exit=1" yes
LT2="$WORK/light-board2"
mkdir -p "$LT2"
cat >"$LT2/issue-acme-40.json" <<'EOF'
{"title":"Issue #40","column":"you","state":"v2","ask":"始めるか","choices":["始める","やらない"],"choiceWork":{"始める":"build"},"reply":"始める","repliedAt":"2026-12-10T01:00:00Z","handledAt":"","replies":[{"repliedAt":"2026-12-10T01:00:00Z","reply":"始める","replyNote":"","state":"v1"}]}
EOF
cat >"$LT2/issue-acme-41.json" <<'EOF'
{"title":"Issue #41","column":"you","state":"v1","ask":"どうする","choices":["A"],"reply":"あとで","repliedAt":"2026-12-10T01:02:00Z","handledAt":"","replies":[{"repliedAt":"2026-12-10T01:01:00Z","reply":"","replyNote":"これは何？","state":"v1"},{"repliedAt":"2026-12-10T01:02:00Z","reply":"あとで","replyNote":"","state":"v1"}]}
EOF
lt2_plan="$(YOUR_TURN_STATE_DIR="$WORK/lt2-state" python3 -B "$YT" board pending --board "$LT2" --plan)"
check "pending --plan は返事のあとに対象の版（state）が変わった choiceWork の返事を作業のセッションへ回さない" \
  "$(jq -r '.items[] | select(.id=="issue-acme-40") | .route' <<<"$lt2_plan")" "handle_in_hub" yes
check "pending --plan は進めていない返事が 2 つ以上ある項目では、振り分けにかかわらず全部の返事を返す" \
  "$(jq -r '.items[] | select(.id=="issue-acme-41") | [.route, (.replies | length), .replies[0].replyNote] | join("|")' <<<"$lt2_plan")" "hold|2|これは何？" yes


# --- WAITING の項目に保存した補足も窓口の pending に載る（ページ側は skills/board/scripts/board-html.test.sh）---
WR="$WORK/waiting-reply-board"
mkdir -p "$WR"
cat >"$WR/pr-acme-app-50.json" <<'EOF'
{"title":"PR 50","column":"waiting","waitFor":"acme/app#50 のレビュー","ask":"レビュー待ち","replyNote":"先方に催促して","reply":"","repliedAt":"2026-12-01T01:00:00Z","handledAt":"","replies":[{"repliedAt":"2026-12-01T01:00:00Z","reply":"","replyNote":"先方に催促して","state":""}]}
EOF
check "pending --plan は WAITING の項目に保存された補足も窓口で進める返事として返す" \
  "$(YOUR_TURN_STATE_DIR="$WORK/wr-state" python3 -B "$YT" board pending --board "$WR" --plan | jq -r '.items[] | select(.id=="pr-acme-app-50") | [.route, .replies[0].replyNote] | join("|")')" \
  "handle_in_hub|先方に催促して" yes
check "pending --plan は窓口が待ち先を読めるよう、進める返事の項目に column と waitFor を出す" \
  "$(YOUR_TURN_STATE_DIR="$WORK/wr-state" python3 -B "$YT" board pending --board "$WR" --plan | jq -r '.items[] | select(.id=="pr-acme-app-50") | [.column, .waitFor] | join("|")')" \
  "waiting|acme/app#50 のレビュー" yes
CW="$WORK/close-word-board"
mkdir -p "$CW"
cat >"$CW/pr-acme-app-60.json" <<'EOF'
{"title":"PR 60","column":"waiting","session":"session_worker60","waitFor":"session_worker60","ask":"作業待ち","reply":"やらない","replyNote":"","repliedAt":"2026-12-01T01:00:00Z","handledAt":"","forwardedAt":"","replies":[{"repliedAt":"2026-12-01T01:00:00Z","reply":"やらない","replyNote":"","state":""}]}
EOF
cat >"$CW/issue-acme-61.json" <<'EOF'
{"title":"Issue 61","column":"you","ask":"始めるか","choices":["始める"],"choiceWork":{"始める":"build"},"reply":"済んだ","replyNote":"","repliedAt":"2026-12-01T01:00:00Z","handledAt":"","replies":[{"repliedAt":"2026-12-01T01:00:00Z","reply":"済んだ","replyNote":"","state":""}]}
EOF
cat >"$CW/pr-acme-app-62.json" <<'EOF'
{"title":"PR 62","column":"waiting","waitFor":"acme/app#62 のレビュー","ask":"待ち","reply":"","replyNote":"催促して","repliedAt":"2026-12-01T01:00:00Z","handledAt":"","forwardedAt":"2026-12-01T01:00:00Z","replies":[{"repliedAt":"2026-12-01T01:00:00Z","reply":"","replyNote":"催促して","state":""}]}
EOF
cw_plan="$(YOUR_TURN_STATE_DIR="$WORK/cw-state" python3 -B "$YT" board pending --board "$CW" --plan --include-forwarded)"
check "pending --plan は補足なしの終わりの答え（やらない・済んだ）を、作業のセッションや choiceWork より先に close_only に回す" \
  "$(jq -r '[.items[] | select(.id=="pr-acme-app-60" or .id=="issue-acme-61") | .route] | join("|")' <<<"$cw_plan")" "close_only|close_only" yes
check "board writes は「済んだ」「やらない」に choiceBindings を付けた書き込みを止める（閉じる返事を承認にしない）" \
  "$(echo '{"pr-acme-app-63": {"column": "you", "url": "https://github.com/acme/app/pull/63", "title": "PR 63", "ask": "どうする", "choices": ["済んだ", "見送る"], "choiceBindings": {"済んだ": {"action": "merge", "target": "acme/app#63"}}, "detail": "おすすめ: 見送る\n根拠: `a.py:1`\n読んだもの: a.py"}}' | python3 -B "$YT" board writes --board "$CW" --changes - 2>&1; echo "exit=$?")" "exit=1" yes
check "board writes は配送済みの WAITING の項目を進めて配送印を消すときも updatedAt を進めない" \
  "$(echo '{"pr-acme-app-62": {"handled": true}}' | python3 -B "$YT" board writes --board "$CW" --changes - 2>/dev/null | jq -r '.[0].data | [has("handledAt"), has("updatedAt")] | map(tostring) | join("|")')" \
  "true|false" yes
cat >"$CW/pr-acme-app-64.json" <<'EOF'
{"title":"PR 64","column":"waiting","waitFor":"acme/app#64 のレビュー","ask":"待ち","choices":["済んだ","見送る"],"choiceBindings":{"済んだ":{"action":"merge","target":"acme/app#64"}},"detail":"おすすめ: 見送る\n根拠: `a.py:1`\n読んだもの: a.py","reply":"","replyNote":"催促して","repliedAt":"2026-12-01T01:00:00Z","handledAt":"","replies":[{"repliedAt":"2026-12-01T01:00:00Z","reply":"","replyNote":"催促して","state":""}]}
EOF
check "board writes は前の版で終わりの答えに操作を束ねた項目にも、handled だけの書き込みは止めない（同じ回のほかの項目を巻き込まない）" \
  "$(echo '{"pr-acme-app-64": {"handled": true}}' | python3 -B "$YT" board writes --board "$CW" --changes - 2>/dev/null | jq -r '.[0].doc_id')" "pr-acme-app-64" yes
check "board writes は推奨の自動補完がある WAITING の項目でも、返事を進めただけでは updatedAt を進めない" \
  "$(echo '{"pr-acme-app-64": {"handled": true}}' | python3 -B "$YT" board writes --board "$CW" --changes - 2>/dev/null | jq -r '.[0].data | has("updatedAt") | tostring')" "false" yes
check "pending --plan は close_only の項目に、分岐と停止の宛先に要る reply・session を出す" \
  "$(jq -r '.items[] | select(.id=="pr-acme-app-60") | [.reply, .session] | join("|")' <<<"$cw_plan")" "やらない|session_worker60" yes
check "board writes は WAITING の項目の返事を進めただけでは updatedAt を進めない（その間のレビューを check woken が取りこぼさない）" \
  "$(echo '{"pr-acme-app-50": {"handled": true}}' | python3 -B "$YT" board writes --board "$WR" --changes - 2>/dev/null | jq -r '.[0].data | [has("handledAt"), has("updatedAt")] | map(tostring) | join("|")')" \
  "true|false" yes

# TODO に置く項目の rank と rankReason（人を止めている項目を、rank の無い項目として一番下に埋もれさせない）
RQ="$WORK/rank-required"
mkdir -p "$RQ"
echo '{"title":"待ち","column":"waiting","ask":"レビュー待ち","waitFor":"https://github.com/o/a/pull/9","repliedAt":"2026-12-02T01:00:00Z","handledAt":"","reply":"戻す","replyNote":"","updatedAt":"2026-12-02T00:00:00Z"}' >"$RQ/pr-w-9.json"
echo '{"title":"TODO","column":"you","ask":"直すか","detail":"d","choices":["直す"],"rank":1,"rankReason":"期限が 12/10","repliedAt":"2026-12-02T01:00:00Z","handledAt":"","reply":"直す","replyNote":"","updatedAt":"2026-12-02T00:00:00Z"}' >"$RQ/pr-t-1.json"
echo '{"title":"保留","column":"you","ask":"直すか","hold":true,"holdAt":"2026-12-02T00:00:00Z","updatedAt":"2026-12-02T00:00:00Z"}' >"$RQ/pr-h-8.json"
echo '{"title":"順位なし","column":"you","ask":"直すか","repliedAt":"2026-12-02T01:00:00Z","handledAt":"","reply":"直す","replyNote":"","updatedAt":"2026-12-02T00:00:00Z"}' >"$RQ/pr-u-2.json"
echo '{"title":"待ち","column":"waiting","ask":"CI 待ち","waitFor":"https://github.com/o/a/pull/11","repliedAt":"2026-12-02T01:00:00Z","handledAt":"","reply":"戻す","replyNote":"","replies":[{"repliedAt":"2026-12-02T00:30:00Z","reply":"待つ","replyNote":""},{"repliedAt":"2026-12-02T01:00:00Z","reply":"戻す","replyNote":""}],"updatedAt":"2026-12-02T00:00:00Z"}' >"$RQ/pr-w-11.json"
echo '{"title":"列の無い古い項目","ask":"直すか","rank":1,"rankReason":"期限が 12/10","updatedAt":"2026-12-02T00:00:00Z"}' >"$RQ/pr-l-3.json"
rq() { python3 -B "$YT" board writes --board "$RQ" --changes - --now 2026-12-02T06:00:00Z 2>&1; echo "exit=$?"; }
check "WAITING から TODO に戻した項目に rank が無いと止まる" \
  "$(echo '{"pr-w-9": {"column": "you", "ask": "レビュー待ち", "detail": "", "handled": true}}' | rq)" "exit=1" yes
check "WAITING から TODO に戻した項目に rank と rankReason があれば通る" \
  "$(echo '{"pr-w-9": {"column": "you", "ask": "レビュー待ち", "choices": ["確認する"], "detail": "", "handled": true, "rank": 1, "rankReason": "#9 のマージ待ちで、リリースが止まっている"}}' | rq)" "exit=0" yes
check "TODO に新しく置いた項目に rankReason が無いと止まる" \
  "$(echo '{"issue-n-1": {"title": "新規", "column": "you", "ask": "始めるか", "rank": 1}}' | rq)" "exit=1" yes
check "TODO に新しく置いた項目に rank も rankReason も無いと止まる" \
  "$(echo '{"issue-n-1": {"title": "新規", "column": "you", "ask": "始めるか"}}' | rq)" "playbooks/collect/rank.md" yes
check "列を書かずに新しく置いた項目も TODO なので、rank が無いと止まる" \
  "$(echo '{"issue-n-2": {"title": "新規", "ask": "始めるか"}}' | rq)" "exit=1" yes
check "TODO の項目の ask を変える書き込みに rank が無いと止まる" \
  "$(echo '{"pr-t-1": {"ask": "マージするか", "detail": "", "handled": true}}' | rq)" "exit=1" yes
check "返事を処理するだけの書き込みは通る" \
  "$(echo '{"pr-t-1": {"handled": true}}' | rq)" "exit=0" yes
check "rank の無い TODO の項目でも、返事を処理するだけの書き込みは通って handledAt が進む" \
  "$(echo '{"pr-u-2": {"handled": true}}' | rq)" '"handledAt": "2026-12-02T01:00:00Z"' yes
check "進めていない返事が残っていても、TODO に戻すなら rank が無いと止まる" \
  "$(echo '{"pr-w-11": {"column": "you", "ask": "CI 待ち", "detail": "", "handled": "2026-12-02T00:30:00Z"}}' | rq)" "exit=1" yes
check "保留を外して TODO に戻す書き込みに rank が無いと止まる" \
  "$(echo '{"pr-h-8": {"hold": false}}' | rq)" "exit=1" yes
check "保留を外して TODO に戻す書き込みも、rank と rankReason があれば通る" \
  "$(echo '{"pr-h-8": {"hold": false, "rank": 1, "rankReason": "保留から 14 日たった"}}' | rq)" "exit=0" yes
check "列の無い古い項目に you を書いて rank が消える書き込みは止まる" \
  "$(echo '{"pr-l-3": {"column": "you", "ask": "直すか"}}' | rq)" "exit=1" yes
check "DONE に移す書き込みは通る" \
  "$(echo '{"pr-t-1": {"column": "done", "ask": "直した", "doneBy": "user", "handled": true}}' | rq)" "exit=0" yes
check "WAITING に新しく置く書き込みは rank が無くても通る" \
  "$(echo '{"pr-w-10": {"title": "待ち", "column": "waiting", "ask": "CI 待ち", "waitFor": "https://github.com/o/a/pull/10"}}' | rq)" "exit=0" yes
check "既に rank がある TODO の項目の、ask を変えない書き込みは通る" \
  "$(echo '{"pr-t-1": {"detail": "CI が通った", "handled": true}}' | rq)" "exit=0" yes
check "保留のままでも、TODO の項目の ask を変える書き込みに rank が無いと止まる" \
  "$(echo '{"pr-h-8": {"ask": "あとで直すか", "detail": "", "hold": true}}' | rq)" "exit=1" yes
check "保留のまま WAITING から TODO に戻す書き込みに rank が無いと止まる" \
  "$(echo '{"pr-w-9": {"column": "you", "ask": "レビュー待ち", "detail": "", "handled": true, "hold": true}}' | rq)" "exit=1" yes
check "保留のまま TODO に新しく置く書き込みに rank が無いと止まる" \
  "$(echo '{"issue-n-3": {"title": "新規", "column": "you", "ask": "始めるか", "hold": true}}' | rq)" "exit=1" yes
check "保留のまま TODO に置く書き込みも、rank と rankReason があれば通る" \
  "$(echo '{"issue-n-3": {"title": "新規", "column": "you", "ask": "始めるか", "hold": true, "rank": 1, "rankReason": "期限が 12/10"}}' | rq)" "exit=0" yes

# --- 項番（no）。board writes が振り、項目が消えるまで変えない。振った最後の番号は _seq の lastNo に残す
NB="$WORK/no-board"
mkdir -p "$NB"
echo '{"title":"既存 1","no":1,"column":"you","ask":"?","rank":1,"rankReason":"先","updatedAt":"2026-12-10T00:00:00Z","handledAt":""}' >"$NB/a-1.json"
echo '{"title":"既存 3","no":3,"column":"you","ask":"?","rank":2,"rankReason":"次","updatedAt":"2026-12-10T00:00:00Z","handledAt":""}' >"$NB/a-3.json"
echo '{"lastNo":9}' >"$NB/_seq.json"
no_out="$(echo '{"a-1": {"rank": 5, "rankReason": "下げる", "no": 42}, "a-3": {"column": "waiting", "ask": "待つ", "waitFor": "https://github.com/o/r/pull/3", "detail": "", "no": 7}}' \
  | python3 -B "$YT" board writes --board "$NB" --changes - --now 2026-12-15T00:00:00Z 2>/dev/null)"
check "item_number_is_stable_when_items_reorder: 並べ替え・列の移動・変更に書いた no では、既存の項番を書き換えない" \
  "$(jq -r '[(map(.data | has("no")) | any), (map(.doc_id) | sort | join(","))] | map(tostring) | join("|")' <<<"$no_out")" "false|a-1,a-3" yes
no_new_err="$WORK/no-new.err"
no_new="$(echo '{"chat-n1": {"title": "新 1", "ask": "?", "rank": 3, "rankReason": "新"}, "chat-n2": {"title": "新 2", "ask": "?", "rank": 4, "rankReason": "新"}}' \
  | python3 -B "$YT" board writes --board "$NB" --changes - --now 2026-12-15T00:00:00Z 2>"$no_new_err")"
check "item_number_is_not_reused_after_item_removed: 消えた項目の番号（4〜9）を使い直さず、_seq の lastNo の次から変更の順に振る" \
  "$(jq -r '[(.[] | select(.doc_id=="chat-n1") | .data.no), (.[] | select(.doc_id=="chat-n2") | .data.no), (.[] | select(.doc_id=="_seq") | .op + ":" + (.data.lastNo | tostring))] | map(tostring) | join("|")' <<<"$no_new")" \
  "10|11|update:11" yes
check "board writes は振った項番を標準エラーに出す（--out でも報告のリンクに使えるように）" "$(cat "$no_new_err")" "項番: chat-n1=#10, chat-n2=#11" yes
NB2="$WORK/no-board-legacy"
mkdir -p "$NB2"
echo '{"title":"新しめ","column":"you","ask":"?","updatedAt":"2026-12-12T00:00:00Z","handledAt":""}' >"$NB2/late.json"
echo '{"title":"古め","column":"waiting","ask":"待つ","waitFor":"https://github.com/o/r/pull/9","updatedAt":"2026-12-01T00:00:00Z","handledAt":""}' >"$NB2/early.json"
no_legacy="$(echo '{}' | python3 -B "$YT" board writes --board "$NB2" --changes - --now 2026-12-15T00:00:00Z 2>/dev/null)"
check "board writes は項番の無い既存の項目（項番を入れる前のボード）に、1 から updatedAt の古い順に振り、updatedAt は変えない" \
  "$(jq -r '[(.[] | select(.doc_id=="early") | .data.no), (.[] | select(.doc_id=="late") | .data.no), (map(select(.doc_id != "_seq") | .data | keys | join(",")) | unique | join(";")), (.[] | select(.doc_id=="_seq") | .op + ":" + (.data.lastNo | tostring))] | map(tostring) | join("|")' <<<"$no_legacy")" \
  "1|2|no|set:2" yes
check "item_number_is_not_reused_after_item_removed: 変更に _seq を書くと止まる（lastNo を巻き戻して消えた番号を使い直さない）" \
  "$(echo '{"_seq": {"lastNo": 2}}' | python3 -B "$YT" board writes --board "$NB" --changes - 2>&1; echo "exit=$?")" "exit=1" yes
NB3="$WORK/no-board-noseq"
mkdir -p "$NB3"
echo '{"title":"9","no":9,"column":"you","ask":"?","updatedAt":"2026-12-10T00:00:00Z","handledAt":""}' >"$NB3/n9.json"
echo '{"title":"10","no":10,"column":"done","ask":"済み","updatedAt":"2026-12-10T00:00:00Z","handledAt":""}' >"$NB3/n10.json"
# 項番の付いた項目があるのに _seq が無い書き出しは、一部だけの書き出し（read_db の get など）と見なす
partial_out="$(echo '{"n9": {"rank": 3, "rankReason": "下げる"}}' | python3 -B "$YT" board writes --board "$NB3" --changes - 2>/dev/null)"
check "partial_export_does_not_write_seq: 一部だけの書き出しでは、項目は書くが _seq の set を出さない（小さい lastNo で書き戻さない）" \
  "$(jq -r '[(map(.doc_id) | join(",")), (map(select(.doc_id == "_seq")) | length)] | map(tostring) | join("|")' <<<"$partial_out")" "n9|0" yes
NB5="$WORK/no-board-single"
mkdir -p "$NB5"
echo '{"title":"1 件だけ","no":204,"column":"you","ask":"?","rank":1,"rankReason":"先","updatedAt":"2026-12-10T00:00:00Z","handledAt":""}' >"$NB5/only.json"
single_out="$(echo '{"only": {"title": "書き換える"}}' | python3 -B "$YT" board writes --board "$NB5" --changes - --now 2026-12-15T00:00:00Z 2>/dev/null)"
check "partial_export_does_not_write_seq: 1 件だけの書き出しを渡しても _seq の set が出ない" \
  "$(jq -r '[(map(.doc_id) | join(",")), (map(select(.doc_id == "_seq")) | length)] | map(tostring) | join("|")' <<<"$single_out")" "only|0" yes
check "partial_export_stops_numbering: 一部だけの書き出しで新しい項目に項番を振る回は、理由を出して止まる" \
  "$(echo '{"chat-new": {"title": "新", "ask": "?", "rank": 2, "rankReason": "新"}}' | python3 -B "$YT" board writes --board "$NB5" --changes - 2>&1; echo "exit=$?")" \
  "一部だけの書き出しと見なした" yes
check "partial_export_stops_numbering: 止まるときは終了コード 1 で書き込みを出さない" \
  "$(echo '{"chat-new": {"title": "新", "ask": "?", "rank": 2, "rankReason": "新"}}' | python3 -B "$YT" board writes --board "$NB5" --changes - 2>/dev/null; echo "exit=$?")" \
  "exit=1" yes
NB6="$WORK/no-board-lower"
mkdir -p "$NB6"
echo '{"lastNo":214}' >"$NB6/_seq.json"
echo '{"title":"新しめ","no":204,"column":"you","ask":"?","rank":1,"rankReason":"先","updatedAt":"2026-12-10T00:00:00Z","handledAt":""}' >"$NB6/n204.json"
check "seq_is_never_lowered: _seq の lastNo が今ある最大の項番より大きいときは、lastNo を書かない（下げない）" \
  "$(echo '{"n204": {"title": "書き換える"}}' | python3 -B "$YT" board writes --board "$NB6" --changes - --now 2026-12-15T00:00:00Z 2>/dev/null | jq -r 'map(select(.doc_id == "_seq")) | length')" "0" yes
NB4="$WORK/no-board-dup"
mkdir -p "$NB4"
echo '{"lastNo":10}' >"$NB4/_seq.json"
echo '{"title":"先","no":10,"column":"you","ask":"?","updatedAt":"2026-12-10T00:00:00Z","handledAt":""}' >"$NB4/chat-a.json"
echo '{"title":"後","no":10,"column":"you","ask":"?","updatedAt":"2026-12-09T00:00:00Z","handledAt":""}' >"$NB4/chat-b.json"
check "2 つのセッションが同じ項番を振った項目は、ID の順で最初の項目に残し、ほかを振り直す" \
  "$(echo '{}' | python3 -B "$YT" board writes --board "$NB4" --changes - 2>/dev/null | jq -r '[(.[] | select(.doc_id=="chat-a") | .data.no) // "keep", (.[] | select(.doc_id=="chat-b") | .data.no), (.[] | select(.doc_id=="_seq") | .data.lastNo)] | map(tostring) | join("|")')" \
  "keep|11|11" yes
no_req="$(jq -nc --argjson w "$no_legacy" '{session_id: "board-test", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/board-test", db_op: "batch", writes: $w}}')"
no_dec="$(BOARD_GUARD_BOARD_ID=board-test BOARD_GUARD_STATE_DIR="$WORK/guard-no" python3 -B "$YT" hook board-guard <<<"$no_req" | jq -r '.hookSpecificOutput.permissionDecision // "none"')"
check "board-guard は項番と _seq だけの書き込みを止めない" "${no_dec:-none}" "none" yes
echo '{"title":"返事あり","no":4,"column":"you","ask":"?","reply":"A","repliedAt":"2026-12-12T00:00:00Z","handledAt":""}' >"$NB/a-4.json"
check "pending --plan は項目の項番を no で返す（窓口の報告で項番のリンクを作るため）" \
  "$(python3 -B "$YT" board pending --board "$NB" --plan | jq -r '.items[] | select(.id=="a-4") | .no')" "4" yes
PLAYBOOKS="$(cd "$(dirname "$0")/../skills/board/playbooks" && pwd)"
check "report_refers_items_by_number_link: 返事の報告（answer.md）が項目を項番のリンクで指す" "$(cat "$PLAYBOOKS/answer.md")" '`#<no>` に `<boardUrl>#<no>` へのリンクを付けた項番のリンク' yes
check "report_refers_items_by_number_link: 集める回の報告の形（collect.md）が項目を項番のリンクで指す" "$(cat "$PLAYBOOKS/collect.md")" '`#<no>` に `<boardUrl>#<no>` へのリンクを付けた項番のリンク' yes
# --- v5.0.0: 外への操作の選択肢も choiceBindings 不要で domain/stopReason で書ける ---
XB="$WORK/ext-choice-board"
mkdir -p "$XB"
xb_writes() { printf '%s' "$1" | python3 -B "$YT" board writes --board "$XB" --changes - 2>&1; echo "exit=$?"; }
check "v5.0.0: 外への操作の選択肢も choiceBindings なしで domain/stopReason 付きで通る" \
  "$(xb_writes '{"chat-x-1": {"column": "you", "rank": 1, "rankReason": "r", "title": "起票", "ask": "Issue を立てる？", "domain": "issue_triage", "stopReason": "external", "detail": "linear-team:ENG に立てる", "choices": ["Linear に Issue を立てて進める", "やらない"]}}')" \
  "exit=0" yes
check "writes_accepts_user_report_choice_without_binding" \
  "$(xb_writes '{"chat-x-3": {"column": "you", "rank": 1, "rankReason": "r", "title": "報告", "ask": "送った？", "choices": ["送った", "マージした", "やらない", "まだ残す", "見送る", "マージを待つ", "自分で投稿する", "投稿済み（Slack）"]}}')" \
  "exit=0" yes
check "writes_accepts_work_session_choice_without_binding: choiceWork の選択肢が通る" \
  "$(xb_writes '{"issue-acme-app-9": {"column": "you", "rank": 1, "rankReason": "r", "title": "着手", "ask": "始める？", "url": "https://github.com/acme/app/issues/9", "choices": ["直して PR を出してマージまで進める", "やらない"], "choiceWork": {"直して PR を出してマージまで進める": "build"}}}')" \
  "exit=0" yes
echo '{"title":"PR 7","column":"waiting","waitFor":"acme/app#7 の CI","ask":"CI 待ち","url":"https://github.com/acme/app/pull/7","choices":["マージする","やらない"],"reply":"やらない","repliedAt":"2026-12-01T01:00:00Z","handledAt":""}' >"$XB/pr-acme-app-7.json"
check "writes_accepts_handled_only_without_binding: 返事を処理するだけの書き込みは通る" \
  "$(xb_writes '{"pr-acme-app-7": {"handled": true}}')" \
  "exit=0" yes
check "writes_accepts_done_without_binding: DONE に移す書き込みは通る" \
  "$(xb_writes '{"pr-acme-app-7": {"column": "done", "ask": "マージ済み", "doneBy": "user", "handled": true}}')" \
  "exit=0" yes

# --- #36: 未処理の返事があるまま DONE に移すのを止め、sentAt・sentRepliedAt は FORBIDDEN で落とす ---
PB="$WORK/proc-board"
mkdir -p "$PB"
echo '{"title":"PR 8","column":"you","rank":1,"rankReason":"r","ask":"?","reply":"A","repliedAt":"2026-12-10T01:00:00Z","handledAt":"","sentAt":"2026-12-10T01:01:00Z","sentRepliedAt":"2026-12-10T01:00:00Z"}' >"$PB/pr-8.json"
check "writes_rejects_done_with_unhandled_reply: 未処理の返事を残したまま DONE に移せない" \
  "$(echo '{"pr-8": {"column": "done", "ask": "済", "doneBy": "user"}}' | python3 -B "$YT" board writes --board "$PB" --changes - 2>&1; echo "exit=$?")" "exit=1" yes
check "writes_rejects_done_with_unhandled_reply: handled に日時でない文字列を渡してもすり抜けない" \
  "$(echo '{"pr-8": {"column": "done", "ask": "済", "doneBy": "user", "handled": "true"}}' | python3 -B "$YT" board writes --board "$PB" --changes - 2>&1; echo "exit=$?")" "exit=1" yes
sent_out="$(echo '{"pr-8": {"column": "done", "ask": "済", "doneBy": "user", "handled": true, "sentAt": "x", "sentRepliedAt": "y"}}' | python3 -B "$YT" board writes --board "$PB" --changes - 2>/dev/null)"
check "handled_marks_latest_reply_after_send: handled: true で DONE に移せ、sentAt・sentRepliedAt は書き込みに含めない" \
  "$(jq -r '[(.[] | select(.doc_id=="pr-8") | .data | [has("sentAt"), has("sentRepliedAt"), .handledAt])][0] | map(tostring) | join("|")' <<<"$sent_out")" \
  "false|false|2026-12-10T01:00:00Z" yes

# --- #40: read_db 上限（1,000 件）に達した書き出しで見つからない ID を set にしない ---
CAPB="$WORK/cap-board"
mkdir -p "$CAPB"
python3 - "$CAPB" <<'PY'
import json, os, sys
d = sys.argv[1]
for i in range(1000):
    with open(os.path.join(d, f"done-{i}.json"), "w", encoding="utf-8") as f:
        json.dump({"title": f"D{i}", "column": "done", "ask": "済", "no": i + 1, "updatedAt": "2026-12-01T00:00:00Z"}, f)
PY
check "writes_does_not_set_existing_item_missing_from_capped_export: 1,000 件上限に達した書き出しで未収録 ID の書き込みを set にせず止める" \
  "$(echo '{"chat-z": {"rank": 1, "rankReason": "r"}}' | python3 -B "$YT" board writes --board "$CAPB" --changes - 2>&1; echo "exit=$?")" "exit=1" yes
check "上限に達した書き出しでも、収録済みの既存項目への update は通る" \
  "$(echo '{"done-0": {"ask": "完了済み"}}' | python3 -B "$YT" board writes --board "$CAPB" --changes - 2>/dev/null | jq -r '.[] | select(.doc_id=="done-0") | .op')" "update" yes

# --- #240 & #243: column 省略時の空 waitFor 除去と、ask/column 変更時の choices 消失防止 ---
CB240="$WORK/cb-240-243"
mkdir -p "$CB240"
cat >"$CB240/pr-1.json" <<'J'
{"title":"PR 1","column":"you","url":"https://github.com/acme/app/pull/1","ask":"マージするか","detail":"おすすめ: マージする\n根拠: `a.py:1`\n読んだもの: a.py","choices":["マージする","まだ待つ"],"domain":"pr_merge","stopReason":"irreversible","rank":1,"rankReason":"r","repliedAt":"2026-12-10T01:00:00Z","handledAt":"","reply":"マージする","replyNote":""}
J
cat >"$CB240/pr-w.json" <<'J'
{"title":"PR W","column":"waiting","url":"https://github.com/acme/app/pull/2","ask":"CI 待ち","waitFor":"https://github.com/acme/app/pull/2 CI","detail":"CI 待ち","handledAt":""}
J
w240_out="$(echo '{"pr-1": {"detail": "おすすめ: マージする\n根拠: `a.py:2`\n読んだもの: a.py", "waitFor": "", "handled": true}}' | python3 -B "$YT" board writes --board "$CB240" --changes - 2>/dev/null)"
w240_req="$(jq -nc --argjson w "$w240_out" '{session_id: "b240", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/b240", db_op: "batch", writes: $w}}')"
w240_bg="$(BOARD_GUARD_BOARD_ID=b240 BOARD_GUARD_STATE_DIR="$WORK/guard240" python3 -B "$YT" hook board-guard <<<"$w240_req" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
check "#240: column 省略の既存項目更新で空の waitFor を渡しちゃっても出力から落とし board-guard を通る" \
  "$(jq -r '.[] | select(.doc_id=="pr-1") | .data | has("waitFor") | tostring' <<<"$w240_out")|${w240_bg}" "false|none" yes
check "#243-1: TODO の項目で ask と detail だけ変えて choices を省略すると止まる" \
  "$(echo '{"pr-1": {"ask": "選び直してほしい", "detail": "おすすめ: マージする\n根拠: `a.py:2`\n読んだもの: a.py", "handled": true, "rank": 1, "rankReason": "r"}}' | python3 -B "$YT" board writes --board "$CB240" --changes - 2>&1; echo "exit=$?")" "exit=1" yes
check "#243-2: TODO の項目で ask・detail・choices を揃えて書けば通る" \
  "$(echo '{"pr-1": {"ask": "選び直してほしい", "detail": "おすすめ: マージする\n根拠: `a.py:2`\n読んだもの: a.py", "choices": ["マージする", "まだ待つ"], "domain": "pr_merge", "stopReason": "irreversible", "handled": true, "rank": 1, "rankReason": "r"}}' | python3 -B "$YT" board writes --board "$CB240" --changes - 2>/dev/null | jq -r '.[] | select(.doc_id=="pr-1") | .op')" "update" yes
check "#243-4: WAITING から TODO に移す書き込みで choices を省略すると止まり、\"choices\": [] 明示なら通る" \
  "$(echo '{"pr-w": {"column": "you", "ask": "自由回答してほしい", "detail": "状況を書いてほしい", "rank": 1, "rankReason": "r"}}' | python3 -B "$YT" board writes --board "$CB240" --changes - 2>&1 >/dev/null; echo $?)|$(echo '{"pr-w": {"column": "you", "ask": "自由回答してほしい", "detail": "状況を書いてほしい", "choices": [], "rank": 1, "rankReason": "r"}}' | python3 -B "$YT" board writes --board "$CB240" --changes - 2>/dev/null | jq -r '.[] | select(.doc_id=="pr-w") | .op')" "1|update" yes

# --- #262: 既存と同じ column と空の waitFor を書いたとき column が落ちず board-guard を通る ---
cat >"$CB240/pr-stale-wf.json" <<'J'
{"title":"PR Stale WF","column":"you","url":"https://github.com/acme/app/pull/3","ask":"確認中","waitFor":"session_old_123","detail":"状況","choices":[],"rank":2,"rankReason":"r","handledAt":""}
J
w262_out="$(echo '{"pr-stale-wf": {"column": "you", "waitFor": "", "detail": "待ち解消"}}' | python3 -B "$YT" board writes --board "$CB240" --changes - 2>/dev/null)"
w262_req="$(jq -nc --argjson w "$w262_out" '{session_id: "b262", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/b262", db_op: "batch", writes: $w}}')"
w262_bg="$(BOARD_GUARD_BOARD_ID=b262 BOARD_GUARD_STATE_DIR="$WORK/guard262" python3 -B "$YT" hook board-guard <<<"$w262_req" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
check "#262: 既存と同じ column (you) と空の waitFor を書いても出力に column が残り board-guard を通る" \
  "$(jq -r '.[] | select(.doc_id=="pr-stale-wf") | [.data.column, .data.waitFor] | join("|")' <<<"$w262_out")|${w262_bg}" "you||none" yes
w262_wait_out="$(echo '{"pr-w": {"column": "waiting", "waitFor": "https://github.com/acme/app/pull/2 レビュー完了"}}' | python3 -B "$YT" board writes --board "$CB240" --changes - 2>/dev/null)"
check "#262-2: WAITING のまま waitFor だけ別の対象に変える更新では不要な column 再送をしない" \
  "$(jq -r '.[] | select(.doc_id=="pr-w") | (.data | has("column") | tostring) + "|" + .data.waitFor' <<<"$w262_wait_out")" "false|https://github.com/acme/app/pull/2 レビュー完了" yes

# --- 会話「答えた」時の board mark-sent と board-guard 検証 ---
MS_DIR="$WORK/mark-sent-board"
mkdir -p "$MS_DIR"
ms_now="$(python3 -c 'import datetime; print(datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
cat >"$MS_DIR/item-unlocked.json" <<EOF
{"title":"未ロック返事","column":"you","ask":"進める？","repliedAt":"2026-12-18T01:00:00Z","handledAt":"","reply":"はい"}
EOF
cat >"$MS_DIR/item-already-sent.json" <<EOF
{"title":"送信済み","column":"you","ask":"進める？","repliedAt":"2026-12-18T01:00:00Z","handledAt":"","sentAt":"2026-12-18T01:01:00Z","sentRepliedAt":"2026-12-18T01:00:00Z","reply":"はい"}
EOF
cat >"$MS_DIR/item-dispatched.json" <<EOF
{"title":"配送済み","column":"waiting","ask":"作業中","waitFor":"session_1","repliedAt":"2026-12-18T01:00:00Z","handledAt":"","forwardedAt":"2026-12-18T01:00:00Z","reply":"はい"}
EOF
cat >"$MS_DIR/item-handled.json" <<EOF
{"title":"処理済み","column":"done","ask":"完了","repliedAt":"2026-12-18T01:00:00Z","handledAt":"2026-12-18T01:00:00Z","reply":"はい"}
EOF
ms_out="$(BOARD_GUARD_BOARD_ID=bms BOARD_GUARD_STATE_DIR="$WORK/guard-ms" python3 -B "$YT" board mark-sent --board "$MS_DIR" --now "$ms_now")"
ms_req="$(jq -nc --argjson w "$ms_out" '{session_id:"bms",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/bms",db_op:"batch",writes:$w}}')"
ms_bg="$(BOARD_GUARD_BOARD_ID=bms BOARD_GUARD_STATE_DIR="$WORK/guard-ms" python3 -B "$YT" hook board-guard <<<"$ms_req" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
ms_bad_relock="$(jq -nc --arg s "$ms_now" '{session_id:"bms",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/bms",db_op:"batch",writes:[{op:"update",collection:"items",doc_id:"item-already-sent",data:{sentAt:$s,sentRepliedAt:"2026-12-18T01:00:00Z"}}]}}')"
ms_bad_forge="$(jq -nc --arg s "$ms_now" '{session_id:"bms",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/bms",db_op:"batch",writes:[{op:"update",collection:"items",doc_id:"item-unlocked",data:{sentAt:$s,sentRepliedAt:"2099-01-01T00:00:00Z"}}]}}')"
ms_bad_mix="$(jq -nc --arg s "$ms_now" '{session_id:"bms",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/bms",db_op:"batch",writes:[{op:"update",collection:"items",doc_id:"item-unlocked",data:{sentAt:$s,sentRepliedAt:"2026-12-18T01:00:00Z",detail:"改ざん"}}]}}')"
ms_bg_relock="$(BOARD_GUARD_BOARD_ID=bms BOARD_GUARD_STATE_DIR="$WORK/guard-ms" python3 -B "$YT" hook board-guard <<<"$ms_bad_relock" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
ms_bg_forge="$(BOARD_GUARD_BOARD_ID=bms BOARD_GUARD_STATE_DIR="$WORK/guard-ms" python3 -B "$YT" hook board-guard <<<"$ms_bad_forge" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
ms_bg_mix="$(BOARD_GUARD_BOARD_ID=bms BOARD_GUARD_STATE_DIR="$WORK/guard-ms" python3 -B "$YT" hook board-guard <<<"$ms_bad_mix" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
check "mark-sent は未処理・未ロックの REPLIED 項目だけを PROCESSING にロックし（既存のロックは延長せず）、偽装 sentRepliedAt・再ロック・他欄混在は deny する" \
  "$(jq -r '[length, .[0].doc_id, .[0].data.sentRepliedAt] | join("|")' <<<"$ms_out")|${ms_bg}|${ms_bg_relock}|${ms_bg_forge}|${ms_bg_mix}" \
  "1|item-unlocked|2026-12-18T01:00:00Z|none|deny|deny|deny" yes

# --- #291: 合図でも「答えた」でも、窓口は最初に mark-sent でロックし、ロック時点の最新を読む。2 回目の合図は処理済みで飛ばす ---
R291="$WORK/r291-board"
mkdir -p "$R291"
cat >"$R291/item-a.json" <<'EOF'
{"title":"返事を書き直した項目","column":"you","ask":"進める？","choices":["A","B"],"reply":"B","repliedAt":"2026-12-18T02:05:00Z","handledAt":"","replies":[{"repliedAt":"2026-12-18T02:00:00Z","reply":"A","replyNote":""},{"repliedAt":"2026-12-18T02:05:00Z","reply":"B","replyNote":""}]}
EOF
r291_ms="$(python3 -B "$YT" board mark-sent --board "$R291" --now "$ms_now")"
r291_plan="$(YOUR_TURN_STATE_DIR="$WORK/r291-state" python3 -B "$YT" board pending --board "$R291" --plan)"
check "#291: 送ってから書き出しまでに書き直した返事は、mark-sent がその最新の repliedAt でロックし、pending も同じ最新を読む" \
  "$(jq -r '.[0].data.sentRepliedAt' <<<"$r291_ms")|$(jq -r '[.count, .items[0].replies[-1].reply] | join("|")' <<<"$r291_plan")" \
  "2026-12-18T02:05:00Z|1|B" yes
# 1 回目の処理が handled まで書いたあとの書き出し（2 回目の合図）
jq -c '. + {"sentAt":"2026-12-18T02:06:00Z","sentRepliedAt":"2026-12-18T02:05:00Z","handledAt":"2026-12-18T02:05:00Z"}' "$R291/item-a.json" >"$R291/item-a.json.new" && mv "$R291/item-a.json.new" "$R291/item-a.json"
r291_ms2="$(python3 -B "$YT" board mark-sent --board "$R291" --now "$ms_now")"
r291_plan2="$(YOUR_TURN_STATE_DIR="$WORK/r291-state" python3 -B "$YT" board pending --board "$R291" --plan)"
check "#291: 2 回目の合図では mark-sent も pending も処理済みの返事を飛ばす" \
  "$(jq -r 'length' <<<"$r291_ms2")|$(jq -r '.count' <<<"$r291_plan2")" "0|0" yes
# 処理中（ロック済み・未 handled）に書き出しより後で書き直された返事は、次の回の mark-sent が新しい repliedAt でロックし直す
jq -c '. + {"reply":"A","repliedAt":"2026-12-18T02:10:00Z"}' "$R291/item-a.json" >"$R291/item-a.json.new" && mv "$R291/item-a.json.new" "$R291/item-a.json"
r291_ms3="$(python3 -B "$YT" board mark-sent --board "$R291" --now "$ms_now")"
check "#291: 前の回のロックより新しい返事は、次の回の mark-sent がその repliedAt でロックし直す" \
  "$(jq -r '[length, .[0].data.sentRepliedAt] | join("|")' <<<"$r291_ms3")" "1|2026-12-18T02:10:00Z" yes

# --- #265: 同じ書き出しから並行して作った 2 つの board writes の項番・url 衝突遮断と、既存 url 項目の自動統合 ---
C265_DIR="$WORK/c265-board"
mkdir -p "$C265_DIR"
cat >"$C265_DIR/_seq.json" <<'EOF'
{"lastNo":10}
EOF
cat >"$C265_DIR/pr-acme-app-10.json" <<'EOF'
{"title":"PR 10","no":10,"column":"you","url":"https://github.com/acme/app/pull/10","session":"session_ten","ask":"確認","detail":"おすすめ: 待つ\n根拠: `a.py:1`\n読んだもの: a.py","choices":["待つ"],"rank":1,"rankReason":"r","handledAt":""}
EOF
# 1) 同じ書き出し（lastNo=10）から 2 つのサブエージェントがそれぞれ新規項目を board writes で作る（両方とも #11 を振る）
c265_w1="$(BOARD_GUARD_BOARD_ID=b265 BOARD_GUARD_STATE_DIR="$WORK/guard265" python3 -B "$YT" board writes --board "$C265_DIR" --changes - 2>/dev/null <<'EOF'
{"pr-acme-app-11": {"column": "you", "url": "https://github.com/acme/app/pull/11", "title": "PR 11", "ask": "マージする？", "detail": "おすすめ: 待つ\n根拠: `a.py:2`\n読んだもの: a.py", "choices": ["待つ"], "rank": 2, "rankReason": "r"}}
EOF
)"
c265_w2="$(BOARD_GUARD_BOARD_ID=b265 BOARD_GUARD_STATE_DIR="$WORK/guard265" python3 -B "$YT" board writes --board "$C265_DIR" --changes - 2>/dev/null <<'EOF'
{"pr-acme-app-12": {"column": "you", "url": "https://github.com/acme/app/pull/12", "title": "PR 12", "ask": "マージする？", "detail": "おすすめ: 待つ\n根拠: `a.py:3`\n読んだもの: a.py", "choices": ["待つ"], "rank": 2, "rankReason": "r"}}
EOF
)"
c265_w_dup_url="$(BOARD_GUARD_BOARD_ID=b265 BOARD_GUARD_STATE_DIR="$WORK/guard265" python3 -B "$YT" board writes --board "$C265_DIR" --changes - 2>/dev/null <<'EOF'
{"issue-dup-11": {"column": "you", "url": "https://github.com/acme/app/pull/11", "title": "PR 11 別ID", "ask": "確認？", "detail": "おすすめ: 待つ\n根拠: `a.py:4`\n読んだもの: a.py", "choices": ["待つ"], "rank": 2, "rankReason": "r"}}
EOF
)"
c265_r1="$(jq -nc --argjson w "$c265_w1" '{session_id:"s1",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/b265",db_op:"batch",writes:$w}}')"
c265_r2="$(jq -nc --argjson w "$c265_w2" '{session_id:"s2",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/b265",db_op:"batch",writes:$w}}')"
# 項番を変えただけの偽バッチでも同じ url での別 ID op=set は board-guard が遮断する
c265_r_dup_url="$(jq -nc --argjson w "$(jq 'map(if .doc_id=="issue-dup-11" then .data.no=99 elif .doc_id=="_seq" then .data.lastNo=99 else . end)' <<<"$c265_w_dup_url")" '{session_id:"s3",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/b265",db_op:"batch",writes:$w}}')"
c265_d1="$(BOARD_GUARD_BOARD_ID=b265 BOARD_GUARD_STATE_DIR="$WORK/guard265" python3 -B "$YT" hook board-guard <<<"$c265_r1" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
c265_d1_retry="$(BOARD_GUARD_BOARD_ID=b265 BOARD_GUARD_STATE_DIR="$WORK/guard265" python3 -B "$YT" hook board-guard <<<"$c265_r1" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
c265_d2="$(BOARD_GUARD_BOARD_ID=b265 BOARD_GUARD_STATE_DIR="$WORK/guard265" python3 -B "$YT" hook board-guard <<<"$c265_r2" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
c265_d_url="$(BOARD_GUARD_BOARD_ID=b265 BOARD_GUARD_STATE_DIR="$WORK/guard265" python3 -B "$YT" hook board-guard <<<"$c265_r_dup_url" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
check "#265-1: 同じ書き出しから作った 2 つの board writes を続けて write_db すると 1 つ目と同一再試行は通り、項番または対象 url が重なる 2 つ目は deny になる" \
  "${c265_d1}|${c265_d1_retry}|${c265_d2}|${c265_d_url}" \
  "none|none|deny|deny" yes

# 2) 書き出し内にすでに同じ url を持つ項目がある状態で別 ID を足そうとすると、board writes が警告を出して既存 ID の update に統合する
c265_coal_err="$WORK/c265-coal.err"
c265_coal_out="$(python3 -B "$YT" board writes --board "$C265_DIR" --changes - 2>"$c265_coal_err" <<'EOF'
{"chat-dup-pr10": {"column": "you", "url": "https://github.com/acme/app/pull/10", "title": "PR 10 更新", "ask": "再確認", "detail": "おすすめ: 待つ\n根拠: `a.py:5`\n読んだもの: a.py", "choices": ["待つ"], "rank": 1, "rankReason": "r"}}
EOF
)"
check "#265-2: 同じ url の項目を新しい別 ID で足そうとすると既存項目（pr-acme-app-10）への update に統合され警告が出る" \
  "$(jq -r '[length, .[0].op, .[0].doc_id] | join("|")' <<<"$c265_coal_out")|$(grep -c '警告: chat-dup-pr10' "$c265_coal_err")" \
  "1|update|pr-acme-app-10|1" yes

# 3) スラッシュ入りリリースタグ（releases/tag/comp/v1 と releases/tag/comp/v2）が誤統合されず、write_db 失敗後の新しい read_db 書き出しで claims が再同期する
cat >"$C265_DIR/rel-comp-v1.json" <<'EOF'
{"title":"Release comp/v1","no":11,"column":"you","url":"https://github.com/acme/app/releases/tag/comp/v1","ask":"確認","detail":"おすすめ: 待つ\n根拠: `a.py:1`\n読んだもの: a.py","choices":["待つ"],"rank":1,"rankReason":"r","handledAt":""}
EOF
c265_slash_out="$(python3 -B "$YT" board writes --board "$C265_DIR" --changes - 2>/dev/null <<'EOF'
{"rel-comp-v2": {"column": "you", "url": "https://github.com/acme/app/releases/tag/comp/v2", "title": "Release comp/v2", "ask": "確認", "detail": "おすすめ: 待つ\n根拠: `a.py:2`\n読んだもの: a.py", "choices": ["待つ"], "rank": 2, "rankReason": "r"}}
EOF
)"
rm -f "$C265_DIR/rel-comp-v1.json"
P="$C265_DIR/_seq.json" python3 -c 'import os, time; p = os.environ["P"]; t = time.time() + 1.0; os.utime(p, (t, t))'
c265_resync_w="$(BOARD_GUARD_BOARD_ID=b265 BOARD_GUARD_STATE_DIR="$WORK/guard265" python3 -B "$YT" board writes --board "$C265_DIR" --changes - 2>/dev/null <<'EOF'
{"pr-acme-app-12": {"column": "you", "url": "https://github.com/acme/app/pull/12", "title": "PR 12", "ask": "マージする？", "detail": "おすすめ: 待つ\n根拠: `a.py:3`\n読んだもの: a.py", "choices": ["待つ"], "rank": 2, "rankReason": "r"}}
EOF
)"
c265_resync_req="$(jq -nc --argjson w "$c265_resync_w" '{session_id:"s2",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/b265",db_op:"batch",writes:$w}}')"
c265_resync_d="$(BOARD_GUARD_BOARD_ID=b265 BOARD_GUARD_STATE_DIR="$WORK/guard265" python3 -B "$YT" hook board-guard <<<"$c265_resync_req" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
check "#265-3: スラッシュ入りリリースタグは別対象として新規 set になり、write_db 失敗後の新しい read_db で予約台帳が再同期して次の #11 が通る" \
  "$(jq -r '.[] | select(.doc_id=="rel-comp-v2") | .op' <<<"$c265_slash_out")|${c265_resync_d}" \
  "set|none" yes

# --- v5.0.3: 未処理返事後の state 差し替え拒否と、forward_session の state/askVersion 不一致時の handle_in_hub 降格 ---
V503_DIR="$WORK/v503-board"
mkdir -p "$V503_DIR"
cat >"$V503_DIR/pr-acme-app-70.json" <<'EOF'
{"title":"PR 70","column":"you","session":"session_w70","state":"sha-current","askVersion":"av-new","ask":"マージする？","choices":["マージする","やらない"],"reply":"マージする","repliedAt":"2026-12-18T01:00:00Z","handledAt":"","replies":[{"repliedAt":"2026-12-18T01:00:00Z","reply":"マージする","state":"sha-old","askVersion":"av-old"}]}
EOF
v503_state_err="$(echo '{"pr-acme-app-70": {"state": "sha-tampered"}}' | python3 -B "$YT" board writes --board "$V503_DIR" --changes - --max-age-minutes 0 2>&1; echo "exit=$?")"
v503_plan="$(YOUR_TURN_STATE_DIR="$WORK/v503-state" python3 -B "$YT" board pending --board "$V503_DIR" --plan)"
check "v5.0.3: 未処理返事のある項目の state 変更を board writes が拒否し、state/askVersion がずれた session 項目を pending --plan が stale=true・handle_in_hub に降格する" \
  "$(grep -c 'exit=1' <<<"$v503_state_err")|$(jq -r '.items[] | select(.id=="pr-acme-app-70") | "\(.route)|\(.stale)"' <<<"$v503_plan")" \
  "1|handle_in_hub|true" yes

# --- v5.0.4: 配送中項目への追伸返事の mark-sent ロック、chatwork-* 待ち対象許容、handledAt 完了時の forwardedAt 未クリア遮断 ---
V504_MS="$WORK/v504-ms-board"
mkdir -p "$V504_MS"
cat >"$V504_MS/pr-followup-1.json" <<'EOF'
{"title":"追伸返事","column":"you","session":"session_w1","ask":"どう進める？","reply":"方針変更","repliedAt":"2026-12-18T02:00:00Z","forwardedAt":"2026-12-18T01:00:00Z","handledAt":""}
EOF
v504_ms_now="$(python3 -c 'import datetime; print(datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
v504_ms_out="$(BOARD_GUARD_BOARD_ID=b504 BOARD_GUARD_STATE_DIR="$WORK/guard504" python3 -B "$YT" board mark-sent --board "$V504_MS" --now "$v504_ms_now")"
v504_ms_req="$(jq -nc --argjson w "$v504_ms_out" '{session_id:"b504",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/b504",db_op:"batch",writes:$w}}')"
v504_ms_bg="$(BOARD_GUARD_BOARD_ID=b504 BOARD_GUARD_STATE_DIR="$WORK/guard504" python3 -B "$YT" hook board-guard <<<"$v504_ms_req" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
v504_stale_fwd_req="$(jq -nc '{session_id:"b504",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/b504",db_op:"update",collection:"items",doc_id:"pr-followup-1",data:{handledAt:"2026-12-18T02:00:00Z"}}}')"
v504_stale_fwd_bg="$(BOARD_GUARD_BOARD_ID=b504 BOARD_GUARD_STATE_DIR="$WORK/guard504" python3 -B "$YT" hook board-guard <<<"$v504_stale_fwd_req" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
v504_cw_wait_req="$(jq -nc '{session_id:"b504",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/b504",db_op:"set",collection:"items",doc_id:"issue-cw-1",data:{column:"waiting",title:"CW待ち",ask:"返事待ち",waitFor:"chatwork-100-200 の回答待ち",handledAt:""}}}')"
v504_cw_wait_bg="$(BOARD_GUARD_BOARD_ID=b504 BOARD_GUARD_STATE_DIR="$WORK/guard504" python3 -B "$YT" hook board-guard <<<"$v504_cw_wait_req" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
check "v5.0.4: 配送中項目への新規追伸返事を mark-sent と board-guard が通し、forwardedAt 未クリアの完了更新を deny し、chatwork-* の waitFor を通す" \
  "$(jq -r 'length' <<<"$v504_ms_out")|${v504_ms_bg}|${v504_stale_fwd_bg}|${v504_cw_wait_bg}" \
  "1|none|deny|none" yes

# --- v5.0.5: board html-status と board receipt --html-synced による公開 HTML 追従状態管理 ---
V505_HTML_DIR="$WORK/v505-html-board"
mkdir -p "$V505_HTML_DIR"
v505_hs_before="$(python3 -B "$YT" board html-status --board "$V505_HTML_DIR")"
v505_rc_sync="$(echo '[{"name":"GitHub","status":"ok","found":1,"placed":1}]' | python3 -B "$YT" board receipt --board "$V505_HTML_DIR" --sources - --html-synced --now 2026-12-19T00:00:00Z)"
jq '.[0].data' <<<"$v505_rc_sync" >"$V505_HTML_DIR/_receipt.json"
v505_hs_after="$(python3 -B "$YT" board html-status --board "$V505_HTML_DIR")"
v505_rc_keep="$(echo '[{"name":"GitHub","status":"ok","found":1,"placed":1}]' | python3 -B "$YT" board receipt --board "$V505_HTML_DIR" --sources - --now 2026-12-19T01:00:00Z)"
check "v5.0.5: html-status が未同期を検知し、receipt --html-synced 記録後は空になり、通常の receipt 更新でも htmlSha256 と version を維持する" \
  "$(cut -f1 <<<"$v505_hs_before")|${v505_hs_after:-clean}|$(jq -r '.[0].data | "\(.htmlSha256 | length)|\(.version != "")"' <<<"$v505_rc_keep")" \
  "update-required|clean|64|true" yes

# --- v5.0.6: board archive（前日以前 DONE 退避・履歴統合・--out・board-guard 連携）と回答待ち TODO 別件上書き遮断 ---
V506_ARC="$WORK/v506-arc-board"
V506_EXIST="$WORK/v506-arc-existing"
mkdir -p "$V506_ARC" "$V506_EXIST"
cat >"$V506_ARC/_seq.json" <<'EOF'
{"lastNo":20}
EOF
# 1) JST(+09:00) で当日 00:30（UTC 前日 15:30）の DONE -> 当日分なので退避しない
cat >"$V506_ARC/pr-today-jst.json" <<'EOF'
{"title":"当日DONE","no":15,"column":"done","updatedAt":"2026-12-18T15:30:00Z","ask":"マージ済み","handledAt":""}
EOF
# 2) JST(+09:00) で前日 23:59（UTC 前日 14:59）の DONE（旧形式: replies 無し・repliedAt のみ） -> 退避し 1 件配列へ正規化
cat >"$V506_ARC/chat-legacy-done.json" <<'EOF'
{"title":"旧形式DONE","no":16,"column":"done","updatedAt":"2026-12-18T14:59:59Z","ask":"確認済み","reply":"了解","replyNote":"メモ","repliedAt":"2026-12-18T10:00:00Z","handledAt":"2026-12-18T10:05:00Z"}
EOF
# 3) 既存 archive がある再クローズ項目 -> replies と undoneReplies を repliedAt 重複除去で統合
cat >"$V506_ARC/pr-reclosed-1.json" <<'EOF'
{"title":"再クローズPR","no":17,"column":"done","url":"https://github.com/acme/app/pull/17","updatedAt":"2026-12-17T05:00:00Z","ask":"完了","reply":"マージする","repliedAt":"2026-12-17T04:00:00Z","handledAt":"2026-12-17T04:10:00Z","replies":[{"repliedAt":"2026-12-16T01:00:00Z","reply":"直してから","state":"s1"},{"repliedAt":"2026-12-17T04:00:00Z","reply":"マージする","state":"s2"}],"undoneReplies":[{"repliedAt":"2026-12-17T03:00:00Z","replyId":"u2"}]}
EOF
cat >"$V506_EXIST/pr-reclosed-1.json" <<'EOF'
{"title":"旧クローズPR","column":"done","replies":[{"repliedAt":"2026-12-15T01:00:00Z","reply":"一旦閉じる","state":"s0"},{"repliedAt":"2026-12-16T01:00:00Z","reply":"直してから","state":"s1"}],"undoneReplies":[{"repliedAt":"2026-12-15T00:30:00Z","replyId":"u1"},{"repliedAt":"2026-12-17T03:00:00Z","replyId":"u2"}]}
EOF
# 4) まだ開いている対象で doneBy=user（「やらない」） -> --active-ids に含まれる間は items に残す
cat >"$V506_ARC/issue-still-open.json" <<'EOF'
{"title":"やらない開存","no":18,"column":"done","doneBy":"user","url":"https://github.com/acme/app/issues/18","updatedAt":"2026-12-15T00:00:00Z","ask":"やらない（元は開いたまま）","handledAt":"2026-12-15T00:00:00Z"}
EOF
# 5) 元の置き場で閉じた doneBy=user -> 通常収集では退避、--keep-user-done（「整理して」単体回）では保持（--verified-closed 指定時のみ退避）
cat >"$V506_ARC/issue-user-closed.json" <<'EOF'
{"title":"ユーザー完了","no":19,"column":"done","doneBy":"user","updatedAt":"2026-12-15T00:00:00Z","ask":"済んだ","handledAt":"2026-12-15T00:00:00Z"}
EOF
# 6) 未処理返事が残る DONE -> 退避・削除しない
cat >"$V506_ARC/pr-unhandled-done.json" <<'EOF'
{"title":"未処理追伸あり","no":20,"column":"done","updatedAt":"2026-12-15T00:00:00Z","repliedAt":"2026-12-18T12:00:00Z","handledAt":"2026-12-15T00:00:00Z"}
EOF
printf 'issue-still-open\n' >"$WORK/v506-active.txt"

v506_cand_norm="$(python3 -B "$YT" board archive --board "$V506_ARC" --today 2026-12-19 --tz +09:00 --active-ids "$WORK/v506-active.txt" --candidates | paste -sd ',' -)"
v506_cand_keep="$(python3 -B "$YT" board archive --board "$V506_ARC" --today 2026-12-19 --tz +09:00 --keep-user-done --candidates | paste -sd ',' -)"
check "v5.0.6-1: board archive --candidates が時差境界・active-ids・未処理返事・--keep-user-done を正しく判定する" \
  "<${v506_cand_norm}|${v506_cand_keep}>" \
  "<chat-legacy-done,issue-user-closed,pr-reclosed-1|chat-legacy-done,pr-reclosed-1>" yes

V506_OUT="$WORK/v506-writes-shared"
v506_arc_out="$(BOARD_GUARD_BOARD_ID=b506 BOARD_GUARD_STATE_DIR="$WORK/guard506" python3 -B "$YT" board archive --board "$V506_ARC" --today 2026-12-19 --tz +09:00 --active-ids "$WORK/v506-active.txt" --existing-archive "$V506_EXIST" --out "$V506_OUT")"
v506_arc_req="$(jq -nc --argjson w "$v506_arc_out" '{session_id:"b506",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/b506",db_op:"batch",writes:$w}}')"
v506_arc_bg="$(BOARD_GUARD_BOARD_ID=b506 BOARD_GUARD_STATE_DIR="$WORK/guard506" python3 -B "$YT" hook board-guard <<<"$v506_arc_req" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
v506_leg_file="$(jq -r '.[] | select(.collection=="archive" and .doc_id=="chat-legacy-done") | .file_path' <<<"$v506_arc_out")"
v506_rec_file="$(jq -r '.[] | select(.collection=="archive" and .doc_id=="pr-reclosed-1") | .file_path' <<<"$v506_arc_out")"
check "v5.0.6-2: board archive --out が旧形式正規化・既存履歴重複除去マージを行い、archive/ サブフォルダに書き出して board-guard を通過する" \
  "<$(jq -r '[length, ([.[] | .op + ":" + .collection] | unique | join(","))] | join("|")' <<<"$v506_arc_out")|$(jq -r '[(.replies | length), (.replies[0] | has("detail") or has("choices"))] | join("|")' "$v506_leg_file")|$(jq -r '[(.replies | map(.state) | join(",")), (.undoneReplies | map(.replyId) | join(","))] | join("|")' "$v506_rec_file")|${v506_arc_bg}>" \
  "<6|delete:items,set:archive|1|false|s0,s1,s2|u1,u2|none>" yes

# pair レビュー回帰確認: --changes で再オープンする項目の退避除外、Discord 生 URL の --active-ids 照合、壊れた --existing-archive の fail-closed 停止
cat >"$V506_ARC/discord-open-1.json" <<'EOF'
{"title":"Discord開存","no":21,"column":"done","doneBy":"user","url":"https://discord.com/channels/100/200/300","updatedAt":"2026-12-15T00:00:00Z","ask":"やらない","handledAt":"2026-12-15T00:00:00Z"}
EOF
printf 'issue-still-open\nhttps://discord.com/channels/100/200/300/\n' >"$WORK/v506-active2.txt"
cat >"$WORK/v506-reopen-chg.json" <<'EOF'
{"pr-reclosed-1": {"column": "you", "ask": "残作業あり", "detail": "おすすめ: 確認\n根拠: `a.py:1`\n読んだもの: a.py", "choices": ["確認"], "rank": 1, "rankReason": "r"}}
EOF
v506_cand_chg="$(python3 -B "$YT" board archive --board "$V506_ARC" --changes "$WORK/v506-reopen-chg.json" --today 2026-12-19 --tz +09:00 --active-ids "$WORK/v506-active2.txt" --candidates | paste -sd ',' -)"
v506_bad_exist_rc=0
python3 -B "$YT" board archive --board "$V506_ARC" --today 2026-12-19 --tz +09:00 --existing-archive "$WORK/no-such-archive-dir" >/dev/null 2>&1 || v506_bad_exist_rc=$?
check "v5.0.6-2b: board archive が --changes の再オープン項目と Discord URL の開存対象を除外し、不在の --existing-archive で fail-closed 停止する" \
  "<${v506_cand_chg}|$([ "$v506_bad_exist_rc" -ne 0 ] && echo blocked || echo leaked)>" \
  "<chat-legacy-done,issue-user-closed|blocked>" yes

# 回答待ち TODO 項目（issue-APP-88）に対する別 PR 質問（pr-acme-app-83）の暗黙上書きを fail-closed で止め、WAITING からの昇格は従来どおり統合する
V506_COAL="$WORK/v506-coal-board"
mkdir -p "$V506_COAL"
cat >"$V506_COAL/issue-APP-88.json" <<'EOF'
{"title":"APP-88","no":164,"column":"you","url":"https://github.com/acme/app/pull/83","session":"session_app88","domain":"release_deploy","stopReason":"irreversible","ask":"#81 の反映を進めるか","detail":"おすすめ: 取り消す\n根拠: `tf.plan:1`\n読んだもの: https://github.com/acme/app/pull/81","choices":["取り消す","進める"],"rank":1,"rankReason":"r","handledAt":""}
EOF
v506_coal_todo_rc=0
v506_coal_todo_err="$(python3 -B "$YT" board writes --board "$V506_COAL" --changes - 2>&1 <<'EOF'
{"pr-acme-app-83": {"column": "you", "url": "https://github.com/acme/app/pull/83", "session": "session_app88", "domain": "pr_review", "stopReason": "policy", "title": "PR #83", "ask": "#83 の bot 指摘を直さず進めるか", "detail": "おすすめ: 直さず進める\n根拠: `README.md:10`\n読んだもの: https://github.com/acme/app/pull/83", "choices": ["直さず進める", "直す"], "rank": 2, "rankReason": "r"}}
EOF
)" || v506_coal_todo_rc=$?
cat >"$V506_COAL/issue-APP-88.json" <<'EOF'
{"title":"APP-88","no":164,"column":"waiting","url":"https://github.com/acme/app/pull/83","session":"session_app88","ask":"作業中","waitFor":"session_app88 の完了報告","handledAt":""}
EOF
v506_coal_wait_out="$(python3 -B "$YT" board writes --board "$V506_COAL" --changes - 2>/dev/null <<'EOF'
{"pr-acme-app-83": {"column": "you", "url": "https://github.com/acme/app/pull/83", "session": "session_app88", "domain": "pr_review", "stopReason": "policy", "title": "PR #83", "ask": "#83 の bot 指摘を直さず進めるか", "detail": "おすすめ: 直さず進める\n根拠: `README.md:10`\n読んだもの: https://github.com/acme/app/pull/83", "choices": ["直さず進める", "直す"], "rank": 2, "rankReason": "r"}}
EOF
)"
check "v5.0.6-3: 回答待ち TODO の既存項目と別種別/別 domain の新規項目衝突は暗黙上書きせずエラー終了し、WAITING 項目への昇格は従来どおり update に統合する" \
  "<$([ "$v506_coal_todo_rc" -ne 0 ] && echo blocked || echo leaked)|$(grep -c 'issue-APP-88' <<<"$v506_coal_todo_err")|$(jq -r '.[0].op + ":" + .[0].doc_id' <<<"$v506_coal_wait_out")>" \
  "<blocked|1|update:issue-APP-88>" yes

# 全ページ監査回帰確認:
# (a) 新規 ID で column 省略のまま WAITING/DONE 項目へ合流したときに column="you" と askVersion が補完される
# (b) ON HOLD 項目や session のみ一致の回答待ち TODO 項目への別 ID 合流を fail-closed で止める
# (c) read_db(get) の {"id", "data"} ラッパー付き existing-archive をアンラップし、裸の Issue ID（APP-99 題名）も --active-ids で照合する
# (d) 同一バッチ内の同一 doc_id に対する update と delete の共存を board-guard が deny する
v506_omitted_col_out="$(python3 -B "$YT" board writes --board "$V506_COAL" --changes - 2>/dev/null <<'EOF'
{"pr-acme-app-83": {"url": "https://github.com/acme/app/pull/83", "session": "session_app88", "domain": "pr_review", "stopReason": "policy", "title": "PR #83", "ask": "#83 の確認", "detail": "おすすめ: 進める\n根拠: `README.md:10`\n読んだもの: https://github.com/acme/app/pull/83", "choices": ["進める", "直す"], "rank": 2, "rankReason": "r"}}
EOF
)"
cat >"$V506_COAL/issue-APP-88.json" <<'EOF'
{"title":"APP-88","no":164,"column":"you","hold":true,"url":"https://github.com/acme/app/pull/83","session":"session_app88","ask":"保留中の問い","detail":"おすすめ: 進める\n根拠: `a.py:1`\n読んだもの: https://github.com/acme/app/pull/83","choices":["進める","やめる"],"rank":1,"rankReason":"r","handledAt":""}
EOF
v506_hold_rc=0
python3 -B "$YT" board writes --board "$V506_COAL" --changes - >/dev/null 2>&1 <<'EOF' || v506_hold_rc=$?
{"chat-dup-83": {"url": "https://github.com/acme/app/pull/83", "title": "PR #83", "ask": "別の問い", "detail": "おすすめ: 進める\n根拠: `a.py:2`\n読んだもの: https://github.com/acme/app/pull/83", "choices": ["進める", "やめる"], "rank": 1, "rankReason": "r"}}
EOF
check "v5.0.6-4: 新規 ID（column 省略）の WAITING 合流で column=you と askVersion が補完され、ON HOLD 項目への暗黙上書きはブロックされる" \
  "<$(jq -r '.[0] | "\(.data.column)|\((.data.askVersion // "") | length > 0)"' <<<"$v506_omitted_col_out")|$([ "$v506_hold_rc" -ne 0 ] && echo blocked || echo leaked)>" \
  "<you|true|blocked>" yes

V506_WRAP="$WORK/v506-wrap-exist"
mkdir -p "$V506_WRAP"
cat >"$V506_WRAP/pr-reclosed-1.json" <<'EOF'
{"id":"pr-reclosed-1","data":{"title":"再完了PR","no":14,"column":"done","replies":[{"repliedAt":"2026-12-10T01:00:00Z","reply":"A","state":"wrapped0"}]}}
EOF
cat >"$V506_ARC/issue-APP-99.json" <<'EOF'
{"title":"裸ID開存","no":22,"column":"done","doneBy":"user","updatedAt":"2026-12-15T00:00:00Z","ask":"やらない","handledAt":"2026-12-15T00:00:00Z"}
EOF
printf 'APP-99 開いている課題の題名\nissue-still-open\nhttps://discord.com/channels/100/200/300/\n' >"$WORK/v506-active3.txt"
v506_wrap_out="$(python3 -B "$YT" board archive --board "$V506_ARC" --today 2026-12-19 --tz +09:00 --active-ids "$WORK/v506-active3.txt" --existing-archive "$V506_WRAP" --out "$WORK/v506-wrap-out")"
v506_wrap_rec="$(jq -r '.[] | select(.collection=="archive" and .doc_id=="pr-reclosed-1") | .file_path' <<<"$v506_wrap_out")"
v506_dup_op_req="$(jq -nc '{session_id:"b506d",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/b506d",db_op:"batch",writes:[{op:"update",collection:"items",doc_id:"pr-reclosed-1",data:{column:"you",ask:"再確認",detail:"おすすめ: 確認\n根拠: `a.py:1`\n読んだもの: a.py",choices:["確認"],rank:1,rankReason:"r",handledAt:""}},{op:"delete",collection:"items",doc_id:"pr-reclosed-1"}]}}')"
v506_dup_op_bg="$(BOARD_GUARD_BOARD_ID=b506d BOARD_GUARD_STATE_DIR="$WORK/guard506d" python3 -B "$YT" hook board-guard <<<"$v506_dup_op_req" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"
check "v5.0.6-5: read_db ラッパー付き existing-archive の履歴統合・裸 Issue ID の開存除外・同一バッチ update+delete 共存の board-guard 遮断がすべて働く" \
  "<$(jq -r '[.[] | select(.doc_id=="issue-APP-99")] | length' <<<"$v506_wrap_out")|$(jq -r '.replies | map(.state) | join(",")' "$v506_wrap_rec")|${v506_dup_op_bg}>" \
  "<0|wrapped0,s1,s2|deny>" yes

# pair 最終レビュー回帰確認（v5.0.6-6）:
# 1) 同 PR・同 domain でも既存 chat-* TODO 項目への別質問上書きを止め、Issue の waitFor 内別 PR 待ちも保護する
# 2) board-guard が非 DONE（並行再オープン済み）項目の delete を拒否する
# 3) 項番の無い旧 DONE 項目は --changes 付き archive では writes 自動採番との衝突を避けて除外される
# 4) Chatwork #!rid... の識別維持、links 内 Issue URL への裸 ID 保護、--verified-closed の主対象限定が働く
V506_P2="$WORK/v506-pair2-board"
mkdir -p "$V506_P2"
cat >"$V506_P2/chat-review-a.json" <<'EOF'
{"title":"指摘A相談","no":30,"column":"you","url":"https://github.com/acme/app/pull/9","domain":"pr_review","stopReason":"policy","ask":"指摘Aを直すか","detail":"おすすめ: 直す\n根拠: `a.py:1`\n読んだもの: https://github.com/acme/app/pull/9","choices":["直す","直さない"],"rank":1,"rankReason":"r","handledAt":""}
EOF
cat >"$V506_P2/issue-APP-1.json" <<'EOF'
{"title":"APP-1","no":31,"column":"waiting","url":"https://tracker.example.com/acme/issue/APP-1","session":"session_app1","ask":"PR #8 CI待ち","waitFor":"https://github.com/acme/app/pull/8 の CI 完了","handledAt":""}
EOF
v506_samepr_rc=0
python3 -B "$YT" board writes --board "$V506_P2" --changes - >/dev/null 2>&1 <<'EOF' || v506_samepr_rc=$?
{"pr-acme-app-9": {"column": "you", "url": "https://github.com/acme/app/pull/9", "domain": "pr_review", "stopReason": "policy", "title": "PR #9", "ask": "指摘Bを直すか", "detail": "おすすめ: 直す\n根拠: `a.py:2`\n読んだもの: https://github.com/acme/app/pull/9", "choices": ["直す", "直さない"], "rank": 2, "rankReason": "r"}}
EOF
v506_waitpr_rc=0
python3 -B "$YT" board writes --board "$V506_P2" --changes - >/dev/null 2>&1 <<'EOF' || v506_waitpr_rc=$?
{"pr-acme-app-9b": {"column": "you", "url": "https://github.com/acme/app/pull/9", "session": "session_app1", "domain": "pr_review", "stopReason": "policy", "title": "PR #9", "ask": "PR #9 を確認するか", "detail": "おすすめ: 確認\n根拠: `a.py:3`\n読んだもの: https://github.com/acme/app/pull/9", "choices": ["確認", "後で"], "rank": 2, "rankReason": "r"}}
EOF

# board-guard: スナップショット上で column="you" に再オープンされた項目の delete を拒否
V506_REOPEN_SNAP="$WORK/v506-reopen-snap"
mkdir -p "$V506_REOPEN_SNAP"
cat >"$V506_REOPEN_SNAP/item-reopened.json" <<'EOF'
{"title":"再オープン済み","no":40,"column":"you","ask":"確認","detail":"おすすめ: 進める\n根拠: `a.py:1`\n読んだもの: a.py","choices":["進める"],"rank":1,"rankReason":"r","handledAt":""}
EOF
BOARD_GUARD_BOARD_ID=b506ro BOARD_GUARD_STATE_DIR="$WORK/guard506ro" python3 -B "$YT" board pending --board "$V506_REOPEN_SNAP" >/dev/null
v506_del_act_req="$(jq -nc '{session_id:"b506ro",tool_name:"Artifact",tool_input:{action:"write_db",url:"https://claude.ai/code/artifact/b506ro",db_op:"batch",writes:[{op:"delete",collection:"items",doc_id:"item-reopened"}]}}')"
v506_del_act_bg="$(BOARD_GUARD_BOARD_ID=b506ro BOARD_GUARD_STATE_DIR="$WORK/guard506ro" python3 -B "$YT" hook board-guard <<<"$v506_del_act_req" | jq -sr '.[0].hookSpecificOutput.permissionDecision // "none"')"

# no 無し旧 DONE + Chatwork #! + links 内 Issue + --verified-closed 主対象限定
V506_ARC2="$WORK/v506-arc2"
mkdir -p "$V506_ARC2"
cat >"$V506_ARC2/legacy-no-num.json" <<'EOF'
{"title":"番号なし旧DONE","column":"done","updatedAt":"2026-12-10T00:00:00Z","ask":"完了","handledAt":""}
EOF
cat >"$V506_ARC2/cw-open.json" <<'EOF'
{"title":"CW開存","no":51,"column":"done","doneBy":"user","url":"https://www.chatwork.com/#!rid123-456","updatedAt":"2026-12-10T00:00:00Z","ask":"やらない","handledAt":""}
EOF
cat >"$V506_ARC2/chat-linked-issue.json" <<'EOF'
{"title":"リンクIssue","no":52,"column":"done","doneBy":"user","links":[{"label":"APP-77","url":"https://tracker.example.com/acme/issue/APP-77/task"},{"label":"PR","url":"https://github.com/acme/app/pull/50"}],"updatedAt":"2026-12-10T00:00:00Z","ask":"やらない","handledAt":""}
EOF
printf '{}' >"$WORK/v506-empty-chg.json"
printf 'APP-77\n' >"$WORK/v506-act-cw.txt"
printf 'https://www.chatwork.com/#!rid999-888\nhttps://github.com/acme/app/pull/50\n' >"$WORK/v506-ver-cw.txt"
v506_arc2_with_chg="$(python3 -B "$YT" board archive --board "$V506_ARC2" --changes "$WORK/v506-empty-chg.json" --today 2026-12-19 --tz +09:00 --active-ids "$WORK/v506-act-cw.txt" --keep-user-done --verified-closed "$WORK/v506-ver-cw.txt" --candidates | paste -sd ',' -)"
v506_arc2_standalone="$(python3 -B "$YT" board archive --board "$V506_ARC2" --today 2026-12-19 --tz +09:00 --keep-user-done --verified-closed "$WORK/v506-ver-cw.txt" --candidates | paste -sd ',' -)"
check "v5.0.6-6: 同PR別質問TODO・waitFor別PR待ち・非DONE削除・番号なし旧DONE同時採番・Chatwork #!・links内Issue・verified-closed主対象限定がすべて保護される" \
  "<$([ "$v506_samepr_rc" -ne 0 ] && echo blocked || echo leaked)|$([ "$v506_waitpr_rc" -ne 0 ] && echo blocked || echo leaked)|${v506_del_act_bg}|${v506_arc2_with_chg:-none}|${v506_arc2_standalone}>" \
  "<blocked|blocked|deny|none|legacy-no-num>" yes

# 人が行う操作（userAction）が残る項目は TODO に置き、ask にその操作を書く（窓口が会話でだけ伝えて WAITING に置く漏れを止める）
UA="$WORK/board-ua"
mkdir -p "$UA"
echo '{"title":"PR UA","column":"waiting","ask":"リリース待ち","waitFor":"https://github.com/o/a/pull/9","url":"https://github.com/o/a/pull/9","handledAt":"","updatedAt":"2026-12-02T05:00:00Z"}' >"$UA/pr-o-a-9.json"
echo '{"title":"PR UB","column":"you","ask":"スレッドを resolve する","choices":["済んだ"],"userAction":"スレッドを resolve する","rank":1,"rankReason":"リリース順の先頭","url":"https://github.com/o/a/pull/10","handledAt":"","updatedAt":"2026-12-02T05:00:00Z"}' >"$UA/pr-o-a-10.json"
echo '{"pr-o-a-9": {"userAction": "レビュースレッドを resolve する"}}' >"$WORK/ua-wait.json"
ua_wait="$(python3 -B "$YT" board writes --board "$UA" --changes "$WORK/ua-wait.json" --now 2026-12-02T06:00:00Z 2>&1)"; ua_wait_rc=$?
check "userAction: 人の操作が残るのに WAITING のまま書くと止める" "$ua_wait_rc:$ua_wait" "が残る項目は TODO に置く" yes
echo '{"chat-ua-new": {"title":"新規","column":"waiting","ask":"待つ","waitFor":"2026-12-24","userAction":"設定を開く"}}' >"$WORK/ua-new-wait.json"
python3 -B "$YT" board writes --board "$UA" --changes "$WORK/ua-new-wait.json" >/dev/null 2>&1; ua_new_rc=$?
check "userAction: 新しい項目でも WAITING に置くと止める" "$ua_new_rc" "0" no
echo '{"pr-o-a-9": {"column":"you","ask":"マージを待つ","detail":"","choices":["済んだ"],"rank":1,"rankReason":"リリース順の先頭","userAction":"レビュースレッドを resolve する"}}' >"$WORK/ua-ask.json"
ua_ask="$(python3 -B "$YT" board writes --board "$UA" --changes "$WORK/ua-ask.json" 2>&1)"; ua_ask_rc=$?
check "userAction: TODO でも ask にその操作が無ければ止める" "$ua_ask_rc:$ua_ask" "ask にその操作をそのまま書く" yes
echo '{"pr-o-a-9": {"column":"you","ask":"レビュースレッドを resolve する","detail":"","choices":["済んだ"],"rank":1,"rankReason":"リリース順の先頭","userAction":"レビュースレッドを resolve する"}}' >"$WORK/ua-ok.json"
ua_ok_err="$(python3 -B "$YT" board writes --board "$UA" --changes "$WORK/ua-ok.json" 2>&1 >/dev/null)"; ua_ok_rc=$?
check "userAction: TODO に置き ask に操作を書けば通る" "$ua_ok_rc" "0" yes
check "userAction: 報告用に残った操作を標準エラーに出す" "$ua_ok_err" "ユーザーの操作: pr-o-a-9=レビュースレッドを resolve する" yes
echo '{"pr-o-a-10": {"column":"waiting","ask":"マージを待つ","detail":"","waitFor":"https://github.com/o/a/pull/10"}}' >"$WORK/ua-sticky.json"
python3 -B "$YT" board writes --board "$UA" --changes "$WORK/ua-sticky.json" >/dev/null 2>&1; ua_sticky_rc=$?
check "userAction: 列を移すだけでは消えず、空にしないまま WAITING に移すと止める" "$ua_sticky_rc" "0" no
echo '{"pr-o-a-10": {"column":"waiting","ask":"マージを待つ","detail":"","waitFor":"https://github.com/o/a/pull/10","userAction":""}}' >"$WORK/ua-clear.json"
python3 -B "$YT" board writes --board "$UA" --changes "$WORK/ua-clear.json" >/dev/null 2>&1; ua_clear_rc=$?
check "userAction: 済んで空にすれば WAITING に移せる" "$ua_clear_rc" "0" yes

echo '{"title":"PR UF","column":"you","ask":"スレッドを resolve する","choices":["済んだ"],"userAction":"スレッドを resolve する","rank":1,"rankReason":"r","session":"session_x","url":"https://github.com/o/a/pull/11","reply":"済んだ","replyNote":"対応済み","repliedAt":"2026-12-02T05:30:00Z","handledAt":"","updatedAt":"2026-12-02T05:00:00Z"}' >"$UA/pr-o-a-11.json"
echo '{"pr-o-a-11": {"forwarded": true}}' >"$WORK/ua-fwd.json"
ua_fwd_err="$(python3 -B "$YT" board writes --board "$UA" --changes "$WORK/ua-fwd.json" 2>&1 >/dev/null)"
check "userAction: 作業のセッションへ中継しただけの書き込みでは、済んだと返した操作を残りとして出さない" "$ua_fwd_err" "ユーザーの操作: pr-o-a-11" no

# --- #315: ask・userAction は見出しの行に出す短い 1 文に限り、detail の表は区切り行のある形に限る（書き換える書き込みだけを止める） ---
HL="$WORK/board-hl"
mkdir -p "$HL"
long_ask="$(python3 -c 'print("あ" * 121)')"
jq -nc --arg a "$long_ask" '{title:"既存", column:"you", ask:$a, detail:"| a | b |\n| 1 | 2 |", choices:["済んだ"], rank:1, rankReason:"r", handledAt:"", updatedAt:"2026-12-02T05:00:00Z"}' >"$HL/chat-hl-old.json"
hl_writes() { echo "$1" >"$WORK/hl-chg.json"; python3 -B "$YT" board writes --board "$HL" --changes "$WORK/hl-chg.json" 2>&1 >/dev/null; }
hl_out="$(hl_writes '{"chat-hl-new": {"title":"新規","ask":"手順: 1. 開く\n2. 押す","detail":"","choices":["済んだ"],"rank":2,"rankReason":"r"}}')"; hl_rc=$?
check "#315: 改行を含む ask を新しく書く writes を止める" "$hl_rc:$hl_out" "ask に改行がある" yes
hl_out="$(hl_writes '{"chat-hl-new": {"title":"新規","ask":"https://example.com/x を開いて確かめる","detail":"","choices":["済んだ"],"rank":2,"rankReason":"r"}}')"; hl_rc=$?
check "#315: URL を含む ask を止める" "$hl_rc:$hl_out" "ask にURLがある" yes
hl_out="$(hl_writes '{"chat-hl-new": {"title":"新規","ask":"`yt.py board writes` を流す","detail":"","choices":["済んだ"],"rank":2,"rankReason":"r"}}')"; hl_rc=$?
check "#315: コードを含む ask を止める" "$hl_rc:$hl_out" "ask にコード（\`）がある" yes
hl_out="$(hl_writes "$(jq -nc --arg a "$long_ask" '{"chat-hl-new": {title:"新規", ask:$a, detail:"", choices:["済んだ"], rank:2, rankReason:"r"}}')")"; hl_rc=$?
check "#315: 120 字を超える ask を止める" "$hl_rc:$hl_out" "120 字を超える長さ（121 字）" yes
hl_ua="$(python3 -c 'print("設定を開く" * 25)')"
hl_out="$(hl_writes "$(jq -nc --arg a "$hl_ua" '{"chat-hl-new": {title:"新規", ask:$a, userAction:$a, detail:"", choices:["済んだ"], rank:2, rankReason:"r"}}')")"; hl_rc=$?
check "#315: 120 字を超える userAction を止める" "$hl_rc:$hl_out" "userAction に120 字を超える長さ" yes
hl_out="$(hl_writes '{"chat-hl-new": {"title":"新規","ask":"設定を開く","userAction":"設定を開く","detail":"手順:\n1. 設定を開く\n2. https://example.com/x を確かめる","choices":["済んだ"],"rank":2,"rankReason":"r"}}')"; hl_rc=$?
check "#315: 短い ask・userAction と、手順・URL を detail に書いた writes は通す" "$hl_rc" "0" yes
hl_out="$(hl_writes '{"chat-hl-old": {"rank":3,"rankReason":"r2"}}')"; hl_rc=$?
check "#315: 既存の長い ask と区切り行の無い表は、ask・detail を書き換えない writes では止めない" "$hl_rc" "0" yes
hl_out="$(hl_writes '{"chat-hl-old": {"ask":"確かめる","detail":"| a | b |\n|---|---|\n| 1 | 2 |","choices":["済んだ"],"rank":1,"rankReason":"r"}}')"; hl_rc=$?
check "#315: 既存の長い ask を短く書き直す writes は通す" "$hl_rc" "0" yes
hl_out="$(hl_writes '{"chat-hl-old": {"detail":"| x | y |\n| 1 | 2 |"}}')"; hl_rc=$?
check "#315: 区切り行の無い表を書く detail の writes を止める" "$hl_rc:$hl_out" "detail の表に区切り行が無い" yes
hl_out="$(hl_writes '{"chat-hl-old": {"detail":"| a | b |\n|---|---|---|\n| 1 | 2 |"}}')"; hl_rc=$?
check "#315: 見出しと区切り行の列の数が違う表を止める" "$hl_rc:$hl_out" "列の数が違い" yes
hl_out="$(hl_writes '{"chat-hl-old": {"detail":"> | a | b |\n> |---|---|"}}')"; hl_rc=$?
check "#315: 引用の中の表を止める" "$hl_rc:$hl_out" "引用（>）の中の表" yes
hl_out="$(hl_writes '{"chat-hl-old": {"detail":"項目 | 状況\n認証 | 完了\n決済 | 対応中"}}')"; hl_rc=$?
check "#315: 外側の | を省いた区切り行の無い表も止める" "$hl_rc:$hl_out" "detail の表に区切り行が無い" yes
hl_out="$(hl_writes '{"chat-hl-old": {"detail":"| 項目 | 状況 |\n--- | ---\n| 認証 | 完了 |\n| 決済 | 対応中 |"}}')"; hl_rc=$?
check "#315: 外側の | を省いた区切り行でボードが表にできる表は通す" "$hl_rc" "0" yes
# --- #314: 文面の送信判断を求める項目は、detail に文面の区切り節を要る（board writes も board-guard と同じ検査） ---
hl_out="$(hl_writes '{"chat-hl-post": {"title":"返信","ask":"Slack に返信してよいか","detail":"文面は作業のセッションの報告にある","choices":["送る","やらない"],"rank":2,"rankReason":"r"}}')"; hl_rc=$?
check "#314: 「報告にある」とだけ書いた送信判断の writes を止める" "$hl_rc:$hl_out" "detail に文面の区切り節が無い" yes
hl_out="$(hl_writes '{"chat-hl-post": {"title":"返信","ask":"Slack に返信してよいか","detail":"--- 投稿する文面 ---\n確認しました。\n---","choices":["送る","やらない"],"rank":2,"rankReason":"r"}}')"; hl_rc=$?
check "#314: 区切り節に全文を入れた送信判断の writes は通す" "$hl_rc" "0" yes
hl_out="$(hl_writes '{"chat-hl-new": {"title":"新規","ask":"\nレビューする","detail":"","choices":["済んだ"],"rank":2,"rankReason":"r"}}')"; hl_rc=$?
check "#315: 先頭に改行のある ask も止める" "$hl_rc:$hl_out" "ask に改行がある" yes
hl_out="$(hl_writes '{"chat-hl-old": {"detail":"例:\n```\n| a | b |\n| 1 | 2 |\n```\nパイプ a | b は文"}}')"; hl_rc=$?
check "#315: コードの囲みの中の表と、| を含む文は止めない" "$hl_rc" "0" yes

if command -v node >/dev/null 2>&1; then
  # board.html の markdown() が表にする形・しない形（#315）。書き込み時の検査（board_guard.detail_table_problem）が止める形は、ここで表にならない形とそろえる。
  md_table_chk="$(node -e '
const fs = require("fs");
const html = fs.readFileSync(process.argv[1], "utf8");
const a = html.indexOf("  var TAGS = {"), b = html.indexOf("  var MERMAID_SRC");
if (a < 0 || b < 0) { console.error("extract failed"); process.exit(1); }
function El(tag){ this.tagName = String(tag).toUpperCase(); this.children = []; this.style = {}; this.className = ""; this._t = ""; }
El.prototype.appendChild = function(c){ this.children.push(c); return c; };
Object.defineProperty(El.prototype, "textContent", { set(v){ this._t = String(v); }, get(){ return this._t + this.children.map(c => c.textContent).join(""); } });
const document = { createElement: t => new El(t), createTextNode: s => { const e = new El("#text"); e._t = String(s); return e; } };
function text(tag, s, cls){ const e = document.createElement(tag); e.textContent = s; if(cls) e.className = cls; return e; }
function diagramBlock(){ return new El("div"); }
const markdown = new Function("document", "text", "diagramBlock", html.slice(a, b) + "; return markdown;")(document, text, diagramBlock);
const isTable = src => markdown(src).children.some(c => c.className === "md-table");
const cases = [
  "| a | b |\n|---|---|\n| 1 | 2 |",
  "a | b\n--|--\n1 | 2",
  "文\n| a | b |\n|:--|--:|",
  "| a | b |\n| 1 | 2 |",
  "| a | b |\n|---|---|---|",
  "> | a | b |\n> |---|---|",
  "｜a｜b｜\n｜---｜---｜",
  "| a | b |\n|—|—|",
  "| a | b |\n| - - | - - |",
  "- | a | b |\n|---|---|",
  "| 項目 | 状況 |\n--- | ---\n| 認証 | 完了 |",
];
console.log(cases.map(isTable).join("|"));
' "$(cd "$(dirname "$0")/.." && pwd)/skills/board/assets/board.html")"
  check "#315: board.html の markdown() は区切り行のある表だけを表にし、区切り行の無い表・列の数の違う区切り行・引用・全角・崩れた区切り行・箇条書きの行は表にしない" \
    "$md_table_chk" "true|true|true|false|false|false|false|false|false|false|true" yes
fi

# --- #295: 作業のセッションへの連絡文の窓口 ID は、窓口が記録した値を yt が埋め、手写しの違いを止める ---
HUB_STATE="$WORK/hub-state"
HUB_ID="session_01HubExample0000000000AA"
hub_none="$(YOUR_TURN_STATE_DIR="$HUB_STATE" python3 -B "$YT" board brief forward --item pr-a-1 --file /tmp/x.json 2>&1; echo "rc=$?")"
check "#295: 窓口の ID を記録していなければ連絡文を出さずに止まる" "$hub_none" "rc=1" yes
hub_bad_set="$(YOUR_TURN_STATE_DIR="$HUB_STATE" python3 -B "$YT" board hub set 0b1c2d3e-local-uuid 2>&1; echo "rc=$?")"
check "#295: session_ で始まらない ID（ローカル UUID など）は記録しない" "$hub_bad_set" "rc=1" yes
YOUR_TURN_STATE_DIR="$HUB_STATE" python3 -B "$YT" board hub set "$HUB_ID" >/dev/null
hub_fwd="$(YOUR_TURN_STATE_DIR="$HUB_STATE" python3 -B "$YT" board brief forward --item pr-a-1 --file /tmp/x.json)"
check "#295: forward の連絡文に記録した窓口の ID と項目・書き出しファイルを埋める" "$hub_fwd" "\`pr-a-1\` に返事がある（書き出しファイル: \`/tmp/x.json\`）。報告の宛先（窓口）は $HUB_ID。" yes
hub_typo="$(YOUR_TURN_STATE_DIR="$HUB_STATE" python3 -B "$YT" board brief forward --item pr-a-1 --file /tmp/x.json --hub session_01HubExample0000000000AB 2>&1; echo "rc=$?")"
check "#295: --hub の 1 文字違いは止める" "$hub_typo" "rc=1" yes
hub_other="$(YOUR_TURN_STATE_DIR="$HUB_STATE" python3 -B "$YT" board brief retarget --hub session_01ABCDEFGHJKLMNPQRSTUVWX 2>&1; echo "rc=$?")"
check "#295: --hub が別のセッションなら止める" "$hub_other" "rc=1" yes
hub_shape="$(YOUR_TURN_STATE_DIR="$HUB_STATE" python3 -B "$YT" board brief retarget --hub "sesion_01HubExample0000000000AA" 2>&1; echo "rc=$?")"
check "#295: --hub の形が違えば止める" "$hub_shape" "rc=1" yes
hub_rt="$(YOUR_TURN_STATE_DIR="$HUB_STATE" python3 -B "$YT" board brief retarget --hub "$HUB_ID")"
check "#295: retarget は一致した --hub で記録した ID を埋める" "$hub_rt" "これからの報告の宛先は $HUB_ID" yes
hub_disp="$(echo '{"purpose":"P","target":"https://example.com/i/1","playbook":"build","deliverable":"PR","constraints":"packs.github: true","worktree":true}' | YOUR_TURN_STATE_DIR="$HUB_STATE" python3 -B "$YT" board brief dispatch --spec -)"
check "#295: dispatch の依頼文に記録した窓口の ID を埋める" "$hub_disp" "窓口: $HUB_ID（" yes
check "#295: dispatch の依頼文に worker.md の箇条書きを埋める" "$hub_disp" "- **止まる 4 条件。**" yes
check "#295: dispatch の依頼文に worker.md の出典行は入れない" "$hub_disp" "出典:" no
check "#300: dispatch の依頼文に、おすすめを左右する事実を反証させる決まりを埋める" "$hub_disp" "- **おすすめを左右する事実は反証させてから載せる。**" yes
hub_bad_pb="$(echo '{"purpose":"P","target":"T","playbook":"ship","deliverable":"PR"}' | YOUR_TURN_STATE_DIR="$HUB_STATE" python3 -B "$YT" board brief dispatch --spec - 2>&1; echo "rc=$?")"
check "#295: dispatch の playbook が build / decide / pr-fix でなければ止める" "$hub_bad_pb" "rc=1" yes
hub_notes="$(echo '{"purpose":"P","target":"T","playbook":"decide","deliverable":"D","notes":"replyNote: 先に A を確かめる"}' | YOUR_TURN_STATE_DIR="$HUB_STATE" python3 -B "$YT" board brief dispatch --spec -)"
check "#295: dispatch の notes（補足・書き出しのパス）を依頼文に入れる" "$hub_notes" "補足: replyNote: 先に A を確かめる" yes
hub_unknown="$(echo '{"purpose":"P","target":"T","playbook":"build","deliverable":"D","replyNote":"落とすと困る"}' | YOUR_TURN_STATE_DIR="$HUB_STATE" python3 -B "$YT" board brief dispatch --spec - 2>&1; echo "rc=$?")"
check "#295: dispatch の知らない欄は黙って落とさず、notes に入れるよう言って止める" "$hub_unknown" "notes に入れる" yes
# --- #313: 優先規則が許す定型の投稿操作は、依頼文で人への投稿の禁止の対象外と書く（無ければ今と同じ出力） ---
RP_NONE="$WORK/rp-none"; RP_WITH="$WORK/rp-with"
mkdir -p "$RP_NONE" "$RP_WITH"
printf '## 優先する規則\n- 委任の強さ: 標準\n' >"$RP_NONE/profile.md"
printf '## 優先する規則\n- 委任の強さ: 標準\n- 定型の投稿操作: リリース手順のなかで、告知への完了リアクションと次の担当者への定型の通知は AI が行う\n  - 定型の空き通知（手順の雛形どおり）\n\n  - ただし手順の雛形の文面に限る\n- 会話の口調: なし\n\n## 運用案（未承認）\n- 定型の投稿操作: 未承認の案\n' >"$RP_WITH/profile.md"
rp_spec='{"purpose":"P","target":"T","playbook":"build","deliverable":"D"}'
rp_base="$(echo "$rp_spec" | YOUR_TURN_STATE_DIR="$HUB_STATE" YOUR_TURN_CONFIG_DIR="$WORK/rp-missing" python3 -B "$YT" board brief dispatch --spec -)"
rp_none="$(echo "$rp_spec" | YOUR_TURN_STATE_DIR="$HUB_STATE" YOUR_TURN_CONFIG_DIR="$RP_NONE" python3 -B "$YT" board brief dispatch --spec -)"
rp_with="$(echo "$rp_spec" | YOUR_TURN_STATE_DIR="$HUB_STATE" YOUR_TURN_CONFIG_DIR="$RP_WITH" python3 -B "$YT" board brief dispatch --spec -)"
check "#313: 優先規則に定型の投稿操作が無ければ、依頼文は profile.md が無いときと同じ" "$([ "$rp_none" = "$rp_base" ] && echo same || echo diff)" "same" yes
check "#313: 優先規則に定型の投稿操作が無ければ、例外の行を出さない" "$rp_none" "定型の投稿操作" no
check "#313: 優先規則に定型の投稿操作があれば、ユーザーが決める操作に代えて禁止の対象外と書く" "$rp_with" "定型の投稿操作（作業のセッションの決まりの「ユーザーが決める操作」に代えて" yes
check "#313: 優先規則の該当箇所をそのまま埋める" "$rp_with" "    - リリース手順のなかで、告知への完了リアクションと次の担当者への定型の通知は AI が行う" yes
check "#313: 優先規則の字下げした続きの行も埋める" "$rp_with" "    - 定型の空き通知（手順の雛形どおり）" yes
check "#313: 定型の投稿操作の次のキーは埋めない" "$rp_with" "会話の口調" no
check "#313: 空行を挟んだ字下げの続き（制約）も落とさない" "$rp_with" "    - ただし手順の雛形の文面に限る" yes
check "#313: 優先する規則の節の外にある同じキーは埋めない" "$rp_with" "未承認の案" no
# DONE に移しても domain を残し、check done が反映済みの後始末を見られる
RD="$WORK/board-rd"; mkdir -p "$RD"
echo '{"title":"反映","column":"you","ask":"反映する","domain":"release_deploy","stopReason":"irreversible","detail":"d","choices":["反映する"],"rank":1,"rankReason":"r","handledAt":"","updatedAt":"2026-12-25T00:00:00Z"}' >"$RD/chat-rd.json"
echo '{"chat-rd": {"column":"done","ask":"反映済み","detail":"本番反映済み"}}' >"$WORK/rd-chg.json"
rd_out="$(python3 -B "$YT" board writes --board "$RD" --changes "$WORK/rd-chg.json" 2>&1)"
check "#313: DONE に移す writes は元の domain を消さない" "$rd_out" '"domain": ""' no
check "#313: DONE に移す writes は列を DONE にする" "$rd_out" '"column": "done"' yes
ms_lock_err="$(python3 -B "$YT" board mark-sent --board "$MS_DIR" --now "$ms_now" 2>&1 >/dev/null)"
check "#294: mark-sent はロックの時刻を標準エラーに出す（窓口が依頼文に写す）" "$ms_lock_err" "ロックの時刻: $ms_now" yes

# --- #296: PR の項目の state の head が SHA でなければ、board writes が PR の今の版で埋める ---
S296_BIN="$WORK/s296-bin"
mkdir -p "$S296_BIN"
cat >"$S296_BIN/gh" <<'EOF'
#!/bin/bash
if [ "$1" = "api" ] && [ "$2" = "repos/acme/app/pulls/50" ]; then
  echo "0123456789abcdef0123456789abcdef01234567:main:draft"
  exit 0
fi
exit 1
EOF
chmod +x "$S296_BIN/gh"
S296="$WORK/s296-board"
mkdir -p "$S296"
echo '{"title":"PR 50","column":"you","ask":"マージするか","choices":["マージする"],"url":"https://github.com/acme/app/pull/50","state":"0000000000000000000000000000000000000000:main:ready","handledAt":"","no":1}' >"$S296/pr-acme-app-50.json"
echo '{"title":"PR 51","column":"you","ask":"マージするか","choices":["マージする"],"url":"https://github.com/acme/app/pull/51","state":"","handledAt":"","no":2}' >"$S296/pr-acme-app-51.json"
echo '{"title":"Issue 9","column":"you","ask":"始めるか","choices":["始める"],"url":"https://github.com/acme/app/issues/9","state":"","handledAt":"","no":3}' >"$S296/issue-acme-app-9.json"
s296_fill="$(PATH="$S296_BIN:$PATH" python3 -B "$YT" board writes --board "$S296" --changes - 2>/dev/null <<<'{"pr-acme-app-50": {"state": "feature-x:main:draft"}}')"
check "#296: ブランチ名の state は PR の今の版（head の SHA）に置き換える" \
  "$(jq -r '.[] | select(.doc_id=="pr-acme-app-50") | .data.state' <<<"$s296_fill")" "0123456789abcdef0123456789abcdef01234567:main:draft" yes
s296_fail="$(PATH="$S296_BIN:$PATH" python3 -B "$YT" board writes --board "$S296" --changes - 2>&1 <<<'{"pr-acme-app-51": {"state": "feature-y:main:ready"}}'; echo "rc=$?")"
check "#296: 版を取れないときは、gh pr view で読み直して書く直し方を添えて止める" "$s296_fail" "--json headRefOid,baseRefName,isDraft で読み、state を" yes
check "#296: 版を取れないときは書き込みを出さない" "$s296_fail" "rc=1" yes
s296_sha="$(PATH="$S296_BIN:$PATH" python3 -B "$YT" board writes --board "$S296" --changes - 2>/dev/null <<<'{"pr-acme-app-51": {"state": "fedcba9876543210fedcba9876543210fedcba98:main:ready"}}')"
check "#296: SHA の state は gh を呼ばずに今までどおり通す" \
  "$(jq -r '.[] | select(.doc_id=="pr-acme-app-51") | .data.state' <<<"$s296_sha")" "fedcba9876543210fedcba9876543210fedcba98:main:ready" yes
s296_issue="$(PATH="$S296_BIN:$PATH" python3 -B "$YT" board writes --board "$S296" --changes - 2>/dev/null <<<'{"issue-acme-app-9": {"state": "open"}}')"
check "#296: PR ではない項目の state は今までどおり通す" \
  "$(jq -r '.[] | select(.doc_id=="issue-acme-app-9") | .data.state' <<<"$s296_issue")" "open" yes
SKILLS_DIR="$(cd "$(dirname "$0")/../skills/board" && pwd)"
hub_manual="$(grep -n 'get_session で確かめた窓口\|窓口: <このセッションのリモート ID\|get_session で読む）>' "$SKILLS_DIR/SKILL.md" "$SKILLS_DIR/playbooks/answer.md" "$SKILLS_DIR/playbooks/dispatch.md" "$SKILLS_DIR/playbooks/switch.md")"
check "#295: 連絡文の窓口 ID を手で書く手順が board の文書に残っていない" "${hub_manual:-none}" "none" yes

exit "$FAILED"
