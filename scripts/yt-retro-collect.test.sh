#!/bin/bash
#
# collect.py のテスト。セッションの記録とボードの書き出しを一時フォルダに置いて、返事とスキル使用の拾い方を確かめる。
#   bash scripts/yt-retro-collect.test.sh
set -u
unset CDPATH

YT="$(cd "$(dirname "$0")" && pwd)/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
FAILED=0
check() {
  if grep -qF -- "$3" <<<"$2"; then r=yes; else r=no; fi
  if [ "$r" = "$4" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want $4: $3"; echo "$2" | sed 's/^/  got: /'; FAILED=1; fi
}

mkdir -p "$WORK/skills/board" "$WORK/projects/p" "$WORK/board/items" "$WORK/board/archive"
echo '---' >"$WORK/skills/board/SKILL.md"

cat >"$WORK/board/items/issue-A-1.json" <<'J'
{"title":"A","reply":"進める","replyNote":"2 回目","repliedAt":"2026-12-02T01:00:00Z",
 "replies":[{"repliedAt":"2026-12-02T00:00:00Z","reply":"","replyNote":"1 回目","state":"s1"},
            {"repliedAt":"2026-12-02T01:00:00Z","reply":"進める","replyNote":"2 回目","state":"s2"}]}
J
echo '{"title":"B","reply":"やらない","replyNote":"","repliedAt":"2026-12-02T02:00:00Z"}' >"$WORK/board/archive/pr-x-2.json"
echo '{"title":"C","reply":"","replyNote":"古い","repliedAt":"2026-11-01T00:00:00Z"}' >"$WORK/board/items/old.json"

cat >"$WORK/projects/p/s.jsonl" <<'J'
{"type":"assistant","timestamp":"2026-12-02T03:00:00Z","message":{"content":[{"type":"text","text":"前の返答"},{"type":"tool_use","id":"t1","name":"Artifact","input":{"action":"read_db"}},{"type":"tool_use","id":"t2","name":"Skill","input":{"skill":"your-turn:board"}}]}}
{"type":"user","timestamp":"2026-12-02T03:00:01Z","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"x"}]},"toolUseResult":{"db_read":{"docs":[{"id":"issue-A-1","data":{"title":"A","reply":"","replyNote":"1 回目","repliedAt":"2026-12-02T00:00:00Z"}},{"id":"slack-1","data":{"title":"D","reply":"返す","replyNote":"","repliedAt":"2026-12-02T04:00:00Z"}}]}}}
{"type":"user","timestamp":"2026-12-02T03:05:00Z","origin":{"kind":"human"},"message":{"content":"さあやるぞ"}}
J

out="$(python3 -B "$YT" retro collect --since 2026-12-02 --out "$WORK/out" --projects "$WORK/projects" --skills "$WORK/skills" \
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
check "Plugin 名前空間付きの Skill 呼び出しもスキル使用セッションに数える" "$out" '| board | 1 | 0 |' yes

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
out="$(python3 -B "$YT" retro collect --since 2026-12-02 --out "$WORK/out2" --projects "$WORK/projects" --skills "$WORK/skills" \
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
check "返事履歴の state を残す" "$r1" '"state": "s1"' yes

# 単発返信（replies 配列なし）・doneBy・--replies-only・--since 省略の検証
cat >"$WORK/board/items/single-you.json" <<'J'
{"title":"S1","url":"https://github.com/o/r/pull/9","work":"o/r#9","column":"you",
 "state":"abc1234:main:ready","detail":"おすすめ: 進める\n読んだもの: PR","choices":["進める","待つ"],
 "reply":"進める","replyNote":"単発未処理","repliedAt":"2026-12-03T00:00:00Z"}
J
cat >"$WORK/board/archive/single-done.json" <<'J'
{"title":"S2","column":"done","doneBy":"user","state":"def5678:main:ready",
 "detail":"完了後の説明（おすすめ: 誤判定しない）","choices":["誤判定しない","別案"],
 "reply":"済んだ","replyNote":"","repliedAt":"2026-11-15T00:00:00Z"}
J
# --replies-only に --board が無ければエラーになる
if python3 -B "$YT" retro collect --replies-only --out "$WORK/out-err" >/dev/null 2>&1; then
  echo "FAIL --replies-only で --board 未指定時は失敗する"; FAILED=1
else
  echo "ok   --replies-only で --board 未指定時は失敗する"
fi
# --replies-only（--since 省略＝全期間）でセッション走査せず replies.jsonl のみ書き出す
ro_out="$(python3 -B "$YT" retro collect --replies-only --board "$WORK/board/items" --board "$WORK/board/archive" --out "$WORK/out-ro" --projects "$WORK/nonexistent-projects")"
ro_replies="$(cat "$WORK/out-ro/replies.jsonl")"
check "--replies-only の完了行を出す" "$ro_out" '返事履歴書き出し完了:' yes
if [ ! -e "$WORK/out-ro/messages.jsonl" ]; then
  echo "ok   --replies-only では messages.jsonl を作らない"
else
  echo "FAIL --replies-only では messages.jsonl を作らない"; FAILED=1
fi
check "--since 省略時は過去月の項目もすべて書き出す" "$ro_replies" '"id": "old"' yes
s1_line="$(grep '"id": "single-you"' <<<"$ro_replies")"
s2_line="$(grep '"id": "single-done"' <<<"$ro_replies")"
check "単発未処理返信の detail を保持する" "$s1_line" '"detail": "おすすめ: 進める' yes
check "単発未処理返信の choices を保持する" "$s1_line" '"choices": ["進める", "待つ"]' yes
check "単発未処理返信の state を保持する" "$s1_line" '"state": "abc1234:main:ready"' yes
check "単発未処理返信のおすすめ採用を判定する" "$s1_line" '"adopted": true' yes
check "単発 done 項目の doneBy を保持する" "$s2_line" '"doneBy": "user"' yes
check "単発 done 項目の detail・choices・state を保持する" "$s2_line" '"state": "def5678:main:ready"' yes
check "単発 done 項目では列移動後の detail から recommended を誤判定しない" "$s2_line" '"recommended": ""' yes

# --replies-only + --since 指定時は期間で絞る
python3 -B "$YT" retro collect --replies-only --since 2026-12-03 --board "$WORK/board/items" --board "$WORK/board/archive" --out "$WORK/out-ro-since" >/dev/null
ro_since="$(cat "$WORK/out-ro-since/replies.jsonl")"
check "--replies-only --since 指定時は対象日以降のみ残す" "$ro_since" '"id": "single-you"' yes
check "--replies-only --since 指定時は対象日より前を除く" "$ro_since" '"id": "single-done"' no
check "read_db と --board の両方に同一返事があるとき --board 側の state を補完保持する" "$(grep '"replyNote": "1 回目"' "$WORK/out/replies.jsonl")" '"state": "s1"' yes

# 非文字列の repliedAt / timestamp や空 timestamp・id 欠落が混入してもクラッシュせず空日付行を出さない
echo '{"title":"Bad","reply":"x","repliedAt":9999999999}' >"$WORK/board/items/bad-ts.json"
cat >>"$WORK/projects/p/s.jsonl" <<'J'
{"type":"user","timestamp":1733443200,"origin":{"kind":"human"},"message":{"content":"数値ts"}}
{"type":"user","timestamp":"","origin":{"kind":"human"},"message":{"content":"空ts"}}
J
all_out="$(python3 -B "$YT" retro collect --out "$WORK/out-all" --projects "$WORK/projects" --skills "$WORK/skills" --board "$WORK/board/items" --board "$WORK/board/archive")"
check "--since 省略・不正型混入でも完走し全期間見出しを出す" "$all_out" '# 数えた結果（全期間、UTC）' yes
check "空 timestamp の発言があっても日別表に空セル行を出さない" "$all_out" '|  |' no
check "非文字列 repliedAt の壊れた項目を混入させない" "$(cat "$WORK/out-all/replies.jsonl")" '"id": "bad-ts"' no

# 改名前後（your-turn:flow-board -> board）の合算と他プラグイン同名スキル（unrelated:review）の除外
mkdir -p "$WORK/skills-ns/board" "$WORK/skills-ns/review" "$WORK/projects-ns/p" "$WORK/board-ns/items"
echo '---' >"$WORK/skills-ns/board/SKILL.md"
echo '---' >"$WORK/skills-ns/review/SKILL.md"
cat >"$WORK/projects-ns/p/s1.jsonl" <<'J'
{"type":"assistant","timestamp":"2026-12-02T01:00:00Z","message":{"content":[{"type":"tool_use","id":"t1","name":"Skill","input":{"skill":"your-turn:flow-board"}}]}}
J
cat >"$WORK/projects-ns/p/s2.jsonl" <<'J'
{"type":"assistant","timestamp":"2026-12-02T02:00:00Z","message":{"content":[{"type":"tool_use","id":"t2","name":"Skill","input":{"skill":"your-turn:board"}},{"type":"tool_use","id":"t3","name":"Skill","input":{"skill":"unrelated:review"}},{"type":"tool_use","id":"t4","name":"Read","input":{"file_path":"/Users/example/.claude/plugins/cache/other-plugin/1.0.0/skills/review/SKILL.md"}}]}}
J
ns_out="$(python3 -B "$YT" retro collect --since 2026-12-02 --out "$WORK/out-ns" --projects "$WORK/projects-ns" --skills "$WORK/skills-ns" --board "$WORK/board-ns/items")"
check "旧名 your-turn:flow-board と新名 your-turn:board を同一の board として 2 セッション合算する" "$ns_out" '| board | 2 | 0 |' yes
check "他プラグインの同名スキル（unrelated:review / other-plugin の Read）を未使用の review に誤算入しない" "$ns_out" '使った跡の無いスキル: review' yes

exit "$FAILED"
