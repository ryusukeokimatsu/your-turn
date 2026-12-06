#!/bin/bash
#
# collect.py のテスト。セッションの記録とボードの書き出しを一時フォルダに置いて、返事とスキル使用の拾い方を確かめる。
#   bash skills/flow-retro/scripts/collect.test.sh
set -u
unset CDPATH

SCRIPT="$(cd "$(dirname "$0")" && pwd)/collect.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
FAILED=0
check() {
  if grep -qF -- "$3" <<<"$2"; then r=yes; else r=no; fi
  if [ "$r" = "$4" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want $4: $3"; echo "$2" | sed 's/^/  got: /'; FAILED=1; fi
}

mkdir -p "$WORK/skills/flow-board" "$WORK/projects/p" "$WORK/board/items" "$WORK/board/archive"
echo '---' >"$WORK/skills/flow-board/SKILL.md"

cat >"$WORK/board/items/issue-A-1.json" <<'J'
{"title":"A","reply":"進める","replyNote":"2 回目","repliedAt":"2026-12-02T01:00:00Z",
 "replies":[{"repliedAt":"2026-12-02T00:00:00Z","reply":"","replyNote":"1 回目","state":"s1"},
            {"repliedAt":"2026-12-02T01:00:00Z","reply":"進める","replyNote":"2 回目","state":"s2"}]}
J
echo '{"title":"B","reply":"やらない","replyNote":"","repliedAt":"2026-12-02T02:00:00Z"}' >"$WORK/board/archive/pr-x-2.json"
echo '{"title":"C","reply":"","replyNote":"古い","repliedAt":"2026-11-01T00:00:00Z"}' >"$WORK/board/items/old.json"

cat >"$WORK/projects/p/s.jsonl" <<'J'
{"type":"assistant","timestamp":"2026-12-02T03:00:00Z","message":{"content":[{"type":"text","text":"前の返答"},{"type":"tool_use","id":"t1","name":"Artifact","input":{"action":"read_db"}},{"type":"tool_use","id":"t2","name":"Skill","input":{"skill":"your-turn:flow-board"}}]}}
{"type":"user","timestamp":"2026-12-02T03:00:01Z","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"x"}]},"toolUseResult":{"db_read":{"docs":[{"id":"issue-A-1","data":{"title":"A","reply":"","replyNote":"1 回目","repliedAt":"2026-12-02T00:00:00Z"}},{"id":"slack-1","data":{"title":"D","reply":"返す","replyNote":"","repliedAt":"2026-12-02T04:00:00Z"}}]}}}
{"type":"user","timestamp":"2026-12-02T03:05:00Z","origin":{"kind":"human"},"message":{"content":"さあやるぞ"}}
J

out="$(python3 "$SCRIPT" --since 2026-12-02 --out "$WORK/out" --projects "$WORK/projects" --skills "$WORK/skills" \
  --board "$WORK/board/items" --board "$WORK/board/archive")"
replies="$(cat "$WORK/out/replies.jsonl")"
messages="$(cat "$WORK/out/messages.jsonl")"
check "人が打った発言を拾う" "$messages" '"text": "さあやるぞ"' yes
check "人が打った発言の件数を出す" "$out" '人が打った発言: 1 件（セッション 1 本）' yes
check "履歴の 1 回目を拾う" "$replies" '"replyNote": "1 回目"' yes
check "履歴の 2 回目を拾う" "$replies" '"replyNote": "2 回目"' yes
check "archive の以前の項目を拾う" "$replies" '"id": "pr-x-2"' yes
check "記録の read_db から拾う" "$replies" '"id": "slack-1"' yes
check "範囲より前は拾わない" "$replies" '古い' no
check "同じ項目と repliedAt は 1 件にする" "$(grep -c '1 回目' <<<"$replies")" '1' yes
check "件数を出す" "$out" 'ボードの返事（--board と、記録の read_db から）: 4 件' yes
check "Plugin 名前空間付きの Skill 呼び出しもスキル使用セッションに数える" "$out" '| flow-board | 1 | 0 |' yes

cat >"$WORK/board/archive/pr-r-5.json" <<'J'
{"title":"R","url":"https://github.com/o/r/pull/5","work":"o/r#5","column":"done","detail":"","choices":[],
 "reply":"残す","replyNote":"","repliedAt":"2026-12-02T06:00:00Z",
 "replies":[{"repliedAt":"2026-12-02T05:00:00Z","reply":"マージする","replyNote":"","state":"s1",
             "detail":"おすすめ: マージする。CI が通った\n読んだもの: CI","choices":["マージする","待つ"]},
            {"repliedAt":"2026-12-02T06:00:00Z","reply":"残す","replyNote":"","state":"s2",
             "detail":"おすすめ: 外す。効きが出ていない","choices":["外す","残す（理由を補足に書く）","残す"]},
            {"repliedAt":"2026-12-02T07:00:00Z","reply":"Merge","replyNote":"","state":"s3",
             "detail":"Recommended: Merge\nEvidence: CI green","choices":["Merge","Hold"]}]}
J
out="$(python3 "$SCRIPT" --since 2026-12-02 --out "$WORK/out2" --projects "$WORK/projects" --skills "$WORK/skills" \
  --board "$WORK/board/items" --board "$WORK/board/archive")"
r1="$(grep '05:00:00Z' "$WORK/out2/replies.jsonl")"
r2="$(grep '06:00:00Z' "$WORK/out2/replies.jsonl")"
r3="$(grep '07:00:00Z' "$WORK/out2/replies.jsonl")"
check "返事のときのおすすめを残す" "$r1" '"detail": "おすすめ: マージする。CI が通った' yes
check "返事のときの選べる答えを残す" "$r1" '"choices": ["マージする", "待つ"]' yes
check "おすすめの答えを出す" "$r1" '"recommended": "マージする"' yes
check "おすすめをそのまま採った返事に印を付ける" "$r1" '"adopted": true' yes
check "対象の URL を出す（戻す PR を探すため）" "$r1" '"url": "https://github.com/o/r/pull/5"' yes
check "長い答えに含まれる短い答えより、おすすめの行に合う答えを選ぶ" "$r2" '"recommended": "外す"' yes
check "おすすめと違う答えには印を付けない" "$r2" '"adopted": false' yes
check "履歴の無い以前の項目では、おすすめを空にする" "$(grep pr-x-2 "$WORK/out2/replies.jsonl")" '"recommended": ""' yes
check "英語の Recommended: もおすすめとして拾う" "$r3" '"adopted": true' yes
check "おすすめをそのまま採った件数を出す" "$out" 'おすすめをそのまま採った返事: 2 件' yes

exit "$FAILED"
