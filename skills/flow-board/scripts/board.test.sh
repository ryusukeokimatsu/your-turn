#!/bin/bash
#
# board.py のテスト。書き出したボードのフォルダを一時フォルダに置いて、出力を確かめる。
#   bash board.test.sh
set -u
unset CDPATH

SCRIPT="$(cd "$(dirname "$0")" && pwd)/board.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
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

out="$(python3 "$SCRIPT" pending --board "$B")"
check "handledAt より前の返事は出さない" "$out" $'pr-a-1\t2026-12-02T00:00:00Z' no
check "履歴の返事を古い順に出し、改行を ⏎ にする" "$(head -n 1 <<<"$out")" $'pr-a-1\t2026-12-02T01:00:00Z\t\t1 行目⏎2 行目\ts1' yes
check "返事をしたときの state を出す" "$out" $'pr-a-1\t2026-12-02T02:00:00Z\tマージする\t\ts2' yes
check "履歴の無い項目は最新の返事を出す" "$out" $'slack-b\t2026-12-02T03:00:00Z\t\t返した\tt1' yes
check "進め終えた項目は出さない" "$out" 'pr-c-3' no

out="$(python3 "$SCRIPT" waiting --board "$B")"
check "WAITING を新しい順に出す" "$(head -n 1 <<<"$out")" $'pr-d-4\tCI 待ち\tCI' yes
check "WAITING だけを出す" "$out" 'pr-a-1' no

cat >"$WORK/changes.json" <<'J'
{"pr-a-1": {"column": "waiting", "ask": "マージした。リリースを待つ", "waitFor": "リリースの告知", "handled": true},
 "slack-b": {"column": "done", "ask": "返した", "doneBy": "user", "handled": "2026-12-02T03:00:00Z"},
 "issue-new": {"title": "新しい Issue", "column": "you", "ask": "始めるか", "choices": ["始める"]}}
J
out="$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/changes.json" --now 2026-12-02T06:00:00Z)"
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
echo '{"todo-no-col": {"title": "列省略の新規", "ask": "確認するか"}, "todo-empty-wait": {"title": "空待ち新規", "ask": "確認するか", "waitFor": ""}, "wait-no-col": {"title": "待ち新規", "ask": "CI 待ち", "waitFor": "https://github.com/o/a/pull/2"}}' >"$WORK/new-nocol.json"
out_new="$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/new-nocol.json")"
check "新規項目で column も waitFor も無ければ column: you を補う" "$(jq -c '.[] | select(.doc_id == "todo-no-col")' <<<"$out_new")" '"column":"you"' yes
check "新規項目で空の waitFor なら column: you にし空の waitFor を落とす" "$(jq -c '.[] | select(.doc_id == "todo-empty-wait")' <<<"$out_new")" '"waitFor"' no
check "新規項目で column が無く waitFor があれば column: waiting を補う" "$(jq -c '.[] | select(.doc_id == "wait-no-col")' <<<"$out_new")" '"column":"waiting"' yes
HTML="$(cd "$(dirname "$0")/../assets" && pwd)/board.html"
check "board.html が column 省略項目でも colOf(d) で Put on hold を出す" "$(cat "$HTML")" 'd.column === "you"' no
echo '{"pr-d-4": {"column": "you", "ask": "CI が落ちた"}}' >"$WORK/nohandled.json"
check "進めた返事の無い今ある項目には、いまの handledAt を入れる" "$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/nohandled.json")" '"handledAt":' yes

echo '{"pr-d-4": {"ask": "CI を待つ"}}' >"$WORK/nocolumn.json"
out="$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/nocolumn.json")"
check "列を変えない書き込みには column を入れない（書き出しのあとにユーザーが変えた列を戻さないため）" "$out" '"column"' no
check "列を変えない待ちの項目では、waitFor を空にしない" "$out" '"waitFor"' no
echo '{"pr-a-1": {"ask": "まだ決めない"}}' >"$WORK/nocolumn-todo.json"
out_todo="$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/nocolumn-todo.json")"
check "列を変えない TODO の項目でも、waitFor を書き込みに入れない" "$out_todo" '"waitFor"' no
# 生成した書き込みを board-guard に通す（TODO と WAITING の両方）
GUARD="$(dirname "$SCRIPT")/board-guard.sh"
for w in "$out" "$out_todo"; do
  req="$(jq -nc --argjson w "$w" '{session_id: "board-test", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/board-test", db_op: "batch", writes: $w}}')"
  d="$(BOARD_GUARD_BOARD_ID=board-test BOARD_GUARD_STATE_DIR="$WORK/guard" bash "$GUARD" write <<<"$req" | jq -r '.hookSpecificOutput.permissionDecision // "none"')"
  check "列を変えない書き込みを board-guard が通す" "${d:-none}" none yes
done

echo '{"pr-a-1": {"detail": "CI が通った"}}' >"$WORK/detail-only.json"
d="$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/detail-only.json")"
check "列も ask も変えない書き込みは、指定した欄を書く" "$d" '"detail": "CI が通った"' yes
check "列も ask も変えない書き込みは、choices を空にしない" "$d" '"choices"' no
check "列も ask も変えない書き込みは、hold を外さない" "$d" '"hold"' no
check "列も ask も変えない書き込みにも、いまの handledAt を入れる" "$d" '"handledAt": "2026-12-02T00:00:00Z"' yes

cat >"$WORK/forbid-reply.json" <<'J'
{"pr-a-1": {"detail": "更新", "reply": "偽造", "replyNote": "偽造メモ", "repliedAt": "2026-12-02T05:00:00Z", "replies": [{"reply": "偽造"}]},
 "new-with-reply": {"title": "新規", "column": "you", "ask": "確認", "reply": "偽造", "replyNote": "偽造メモ", "repliedAt": "2026-12-02T05:00:00Z", "replies": []},
 "reply-only-new": {"reply": "偽造のみ"}}
J
out_forbid="$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/forbid-reply.json")"
check "changes に reply 欄が混入しても update 出力から除外し正当な欄は残す" "$(jq -c '[.[] | select(.doc_id == "pr-a-1") | {op, detail: .data.detail, bad: [.data | keys[] | select(. == "reply" or . == "replyNote" or . == "repliedAt" or . == "replies")]}]' <<<"$out_forbid")" '[{"op":"update","detail":"更新","bad":[]}]' yes
check "changes に reply 欄が混入しても set 出力から除外し正当な欄は残す" "$(jq -c '[.[] | select(.doc_id == "new-with-reply") | {op, title: .data.title, bad: [.data | keys[] | select(. == "reply" or . == "replyNote" or . == "repliedAt" or . == "replies")]}]' <<<"$out_forbid")" '[{"op":"set","title":"新規","bad":[]}]' yes
check "changes が禁止欄だけの ID は空の書き込みを作らない" "$(jq -c '[.[] | select(.doc_id == "reply-only-new")]' <<<"$out_forbid")" '[]' yes

echo '{"pr-d-4": {"column": "you", "handled": true}}' >"$WORK/bad.json"
check "repliedAt の無い項目に handled を付けると止まる" "$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/bad.json" 2>&1; echo "exit=$?")" 'exit=1' yes

mkdir -p "$WORK/broken" && cp "$B"/*.json "$WORK/broken/" && echo '{"title":' >"$WORK/broken/pr-a-1.json"
check "読めない項目があれば、書き込みを作らずに止まる" "$(python3 "$SCRIPT" writes --board "$WORK/broken" --changes "$WORK/changes.json" 2>&1; echo "exit=$?")" 'exit=1' yes

# TODO の並べる順（rank）とその理由（rankReason）
cat >"$WORK/rank.json" <<'J'
{"pr-a-1": {"rank": 1, "rankReason": "#297 のマージ待ちで、prod への反映が止まっている", "userAfter": "x", "userMovedAt": "2026-12-07T00:00:00Z"},
 "rank-new": {"title": "新規", "column": "you", "ask": "確認", "rank": 2, "rankReason": "期限が 12/10"}}
J
out_rank="$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/rank.json" --now 2026-12-07T00:00:00Z)"
ra="$(jq -c '.[] | select(.doc_id == "pr-a-1")' <<<"$out_rank")"
check "rank と rankReason を書き込みに入れる" "$ra" '"rank":1,"rankReason":"#297 のマージ待ちで、prod への反映が止まっている"' yes
check "rank と rankReason だけの変更では updatedAt を変えない" "$ra" '"updatedAt"' no
check "ユーザーが手で並べた位置（userAfter、userMovedAt）は書き込みに入れない" "$ra" '"user' no
check "rank だけの変更では、聞き方の欄を空にしない" "$ra" '"choices"' no
check "新しい項目では rank があっても updatedAt を入れる" "$(jq -c '.[] | select(.doc_id == "rank-new")' <<<"$out_rank")" '"updatedAt":"2026-12-07T00:00:00Z"' yes
req="$(jq -nc --argjson w "$out_rank" '{session_id: "board-test", tool_name: "Artifact", tool_input: {action: "write_db", url: "https://claude.ai/code/artifact/board-test", db_op: "batch", writes: $w}}')"
d="$(BOARD_GUARD_BOARD_ID=board-test BOARD_GUARD_STATE_DIR="$WORK/guard" bash "$GUARD" write <<<"$req" | jq -r '.hookSpecificOutput.permissionDecision // "none"')"
check "rank を書く書き込みを board-guard が通す" "${d:-none}" none yes
echo '{"pr-a-1": {"column": "waiting", "ask": "リリース待ち", "waitFor": "https://github.com/o/a/pull/1"}}' >"$WORK/rank-move.json"
check "列か ask が変わるときは、書かなかった rank と rankReason を空にする" "$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/rank-move.json" | jq -c '.[0].data | {rank, rankReason}')" '{"rank":null,"rankReason":""}' yes
echo '{"pr-a-1": {"rank": 1}}' >"$WORK/rank-noreason.json"
check "rank を書くのに rankReason が無ければ止まる" "$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/rank-noreason.json" 2>&1; echo "exit=$?")" 'exit=1' yes
echo '{"pr-a-1": {"rank": "1", "rankReason": "x"}}' >"$WORK/rank-str.json"
check "rank が数でなければ止まる" "$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/rank-str.json" 2>&1; echo "exit=$?")" 'exit=1' yes
echo '{"pr-a-1": {"rank": 1, "rankReason": "1 行目\n2 行目"}}' >"$WORK/rank-nl.json"
check "rankReason に改行があれば止まる" "$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/rank-nl.json" 2>&1; echo "exit=$?")" 'exit=1' yes
for bad in NaN Infinity -Infinity; do
  echo "{\"pr-a-1\": {\"rank\": $bad, \"rankReason\": \"x\"}}" >"$WORK/rank-inf.json"
  check "rank が $bad なら止まる" "$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/rank-inf.json" 2>&1; echo "exit=$?")" 'exit=1' yes
done
echo '{"pr-a-1": {"rank": null, "rankReason": ""}}' >"$WORK/rank-null.json"
check "rank を null にして順番を外せる" "$(python3 "$SCRIPT" writes --board "$B" --changes "$WORK/rank-null.json" | jq -c '.[0].data.rank')" 'null' yes

# W2 + P8: receipt サブコマンドと _receipt の除外
cat >"$WORK/sources.json" <<'J'
[{"name": "GitHub PRs", "status": "ok", "found": 2, "placed": 2},
 {"name": "Slack", "status": "unverified", "found": 0, "placed": 0, "reason": "MCP disconnected"}]
J
cat >"$WORK/learn.json" <<'J'
[{"status": "Rejected", "skill": "flow-board", "summary": "毎回全件再取得", "reason": "API レート制限に当たるため"}]
J
rc_out="$(python3 "$SCRIPT" receipt --board "$B" --sources "$WORK/sources.json" --learning "$WORK/learn.json" --now 2026-12-06T01:00:00Z)"
check "receipt が _receipt 文書（sources と learningCandidates）を出力する" "$(jq -c '.[0] | {op, doc_id, n: (.data.sources | length), l: (.data.learningCandidates | length)}' <<<"$rc_out")" '{"op":"set","doc_id":"_receipt","n":2,"l":1}' yes
jq '.[0].data' <<<"$rc_out" >"$B/_receipt.json"
check "_receipt があっても waiting や pending に混ざらない" "$(python3 "$SCRIPT" waiting --board "$B")" "_receipt" no
rc_out2="$(python3 "$SCRIPT" receipt --board "$B" --sources "$WORK/sources.json" --now 2026-12-06T02:00:00Z)"
check "次回以降の receipt 更新でも既存の learningCandidates が消えずに保持される" "$(jq -c '.[0] | {op, l: (.data.learningCandidates | length)}' <<<"$rc_out2")" '{"op":"update","l":1}' yes

cat >"$WORK/bad-learn.json" <<'J'
[{"status": "Rejected", "skill": "flow-board", "summary": "理由なし却下"}]
J
check "Rejected の学び候補に reason が無ければ止まる" "$(python3 "$SCRIPT" receipt --board "$B" --sources "$WORK/sources.json" --learning "$WORK/bad-learn.json" 2>&1; echo "exit=$?")" 'exit=1' yes

exit "$FAILED"
