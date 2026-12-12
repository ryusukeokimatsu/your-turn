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
export YOUR_TURN_STATE_DIR="$WORK/state"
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
check "おすすめ採用件数（無修正・条件付き内訳）を出す" "$out" 'おすすめ採用の返事: 2 件（無修正 2 件 / 条件付き 0 件' yes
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

# 改名前後（your-turn:flow-board / cache/team/your-turn 等）の合算、および他プラグイン・英語一般語の除外
mkdir -p "$WORK/skills-ns/board" "$WORK/skills-ns/review" "$WORK/skills-ns/work" "$WORK/skills-ns/help" "$WORK/projects-ns/p" "$WORK/board-ns/items"
echo '---' >"$WORK/skills-ns/board/SKILL.md"
echo '---' >"$WORK/skills-ns/review/SKILL.md"
echo '---' >"$WORK/skills-ns/work/SKILL.md"
echo '---' >"$WORK/skills-ns/help/SKILL.md"
cat >"$WORK/projects-ns/p/s1.jsonl" <<'J'
{"type":"assistant","timestamp":"2026-12-02T01:00:00Z","message":{"content":[{"type":"tool_use","id":"t1","name":"Skill","input":{"skill":"your-turn:flow-board"}},{"type":"tool_use","id":"t1b","name":"Skill","input":{"skill":"your-turn:flow-build"}},{"type":"tool_use","id":"t1c","name":"Read","input":{"file_path":"/Users/example/.claude/plugins/cache/team/your-turn/2.0.0/skills/flow-pr-review/SKILL.md"}}]}}
J
cat >"$WORK/projects-ns/p/s2.jsonl" <<'J'
{"type":"assistant","timestamp":"2026-12-02T02:00:00Z","message":{"content":[{"type":"tool_use","id":"t2","name":"Skill","input":{"skill":"your-turn:board"}},{"type":"tool_use","id":"t3","name":"Skill","input":{"skill":"unrelated:review"}},{"type":"tool_use","id":"t4","name":"Read","input":{"file_path":"/Users/example/.claude/plugins/cache/your-turn/other-plugin/2.0.0/skills/review/SKILL.md"}},{"type":"tool_use","id":"t5","name":"Bash","input":{"command":"cat /Users/example/.claude/plugins/cache/your-turn/other-plugin/2.0.0/skills/review/SKILL.md"}},{"type":"tool_use","id":"t6","name":"Agent","input":{"prompt":"Please review the work on this board. Also use unrelated:review and work スキルに従って進める"}}]}}
J
ns_out="$(python3 -B "$YT" retro collect --since 2026-12-02 --out "$WORK/out-ns" --projects "$WORK/projects-ns" --skills "$WORK/skills-ns" --board "$WORK/board-ns/items")"
ns_sessions="$(awk '/^## スキルを使ったセッション/{f=1} f && /^## / && $0 !~ /スキルを使ったセッション/{exit} f' <<<"$ns_out")"
ns_calls="$(awk '/^## スキルの呼び出し/{f=1} f && /^## / && $0 !~ /スキルの呼び出し/{exit} f' <<<"$ns_out")"
ns_reads="$(awk '/^## スキルのファイルの読み込み/{f=1} f && /^## / && $0 !~ /スキルのファイルの読み込み/{exit} f' <<<"$ns_out")"
ns_deleg="$(awk '/^## 依頼文に名前を書いたスキル/{f=1} f && /^## / && $0 !~ /依頼文に名前/{exit} f' <<<"$ns_out")"
check "旧名 your-turn:flow-board と新名 your-turn:board を同一の board として 2 セッション合算する" "$ns_sessions" '| board | 2 | 0 |' yes
check "cache/team/your-turn 配下の旧名 flow-pr-review のみを自プラグイン review として 1 セッション数える（s2 の他プラグインは除外）" "$ns_sessions" '| review | 1 | 0 |' yes
check "未使用スキルは help のみになり review は重複除外された 1 セッションに留まる" "$ns_out" '使った跡の無いスキル: help' yes
check "Skill 呼び出し表で your-turn:flow-build を work に正規化し、unrelated:review を除外する" "$ns_calls" '| work | 1 | 0 |' yes
check "Skill 呼び出し表に未正規化の your-turn:flow-build や unrelated:review を残さない" "$ns_calls" 'unrelated:review' no
check "Read/Bash 読み込み表で cache/team/your-turn を拾い cache/your-turn/other-plugin を除外する" "$ns_reads" '| review/SKILL.md | 1 | 0 |' yes
check "依頼文の英語一般語 review/board や unrelated:review を拾わず明示の work スキルのみを 1 件数える" "$ns_deleg" '| work | 1 | 0 |' yes
check "英語一般語だけの review が依頼文表に入らない" "$ns_deleg" '| review |' no

# --- yt.py --version、decisions-*.jsonl 補完、システム自動注入タグ除去 ---
ver_expected="your-turn $(jq -r '.version' "$(dirname "$YT")/../.claude-plugin/plugin.json")"
check "yt.py --version が plugin.json のバージョンを返す" "$(python3 -B "$YT" --version)" "$ver_expected" yes

mkdir -p "$WORK/dec-state" "$WORK/dec-proj/p"
cat >"$WORK/dec-state/decisions-2026-11.jsonl" <<'J'
{"id":"issue-OLD-1","repliedAt":"2026-11-30T23:00:00Z","reply":"A","replyNote":"","recommended":"A","adopted":true,"title":"old"}
{"id":"issue-TZ-1","repliedAt":"2026-12-02T00:30:00+09:00","reply":"B","replyNote":"","recommended":"B","adopted":true,"title":"tz-before-utc"}
J
cat >"$WORK/dec-state/decisions-2026-12.jsonl" <<'J'
{"id":"issue-NEW-1","repliedAt":"2026-12-02T01:00:00Z","reply":"進める","replyNote":"確認済み","recommended":"進める","adopted":true,"title":"new"}
{"id":"issue-NEW-0","repliedAt":"2026-12-02T09:00:00+09:00","reply":"先に進める","replyNote":"","recommended":"先に進める","adopted":true,"title":"earlier-utc"}
J
cat >"$WORK/dec-proj/p/s1.jsonl" <<'J'
{"type":"user","timestamp":"2026-12-02T01:00:00Z","origin":{"kind":"human"},"message":{"content":"<artifact-view-context artifact=\"a1\">{\"mode\":\"view\"}</artifact-view-context>"}}
{"type":"user","timestamp":"2026-12-02T01:01:00Z","origin":{"kind":"human"},"message":{"content":"<artifact-view-context artifact=\"a1\">{\"mode\":\"view\"}</artifact-view-context>\n答えた！"}}
{"type":"user","timestamp":"2026-12-02T01:02:00Z","origin":{"kind":"human"},"message":{"content":"<command-message>your-turn:help</command-message> <command-name>/your-turn:help</command-name>"}}
J
dec_out="$(python3 -B "$YT" retro collect --since 2026-12-02 --out "$WORK/out-dec" --projects "$WORK/dec-proj" --skills "$WORK/skills" --state-dir "$WORK/dec-state")"
dec_msgs="$(cat "$WORK/out-dec/messages.jsonl")"
dec_reps="$(cat "$WORK/out-dec/replies.jsonl")"
check "--board なしでも decisions-*.jsonl から返事を拾う" "$dec_reps" '"id": "issue-NEW-1"' yes
check "UTC 時系列順で +09:00（UTC 00:00）が Z（UTC 01:00）より先に並ぶ" "$(head -n 1 "$WORK/out-dec/replies.jsonl")" '"id": "issue-NEW-0"' yes
check "--since より前（UTC 換算で前日になる +09:00 含む）の decisions は拾わない" "$dec_reps" '"id": "issue-TZ-1"' no
check "artifact-view-context 単体と command-message 単体を除外し同居の本物発言だけ残す" "$dec_out" '人が打った発言: 1 件（セッション 1 本）' yes
check "同居メッセージから artifact-view-context を剥がして本物発言を残す" "$dec_msgs" '"text": "答えた！"' yes
check "messages.jsonl に artifact-view-context タグが残らない" "$dec_msgs" 'artifact-view-context' no

# --- Issue #143: --replies-only の fail-closed と既存ファイル保護 ---
mkdir -p "$WORK/out-preserve" "$WORK/bad-board"
printf '{"id":"keep-me","repliedAt":"2026-12-01T00:00:00Z"}\n' >"$WORK/out-preserve/replies.jsonl"
rc_missing_dir="$(python3 -B "$YT" retro collect --replies-only --board "$WORK/no-such-dir" --out "$WORK/out-preserve" >/dev/null 2>&1; echo "$?")"
check "Issue#143: --replies-only は存在しない --board で exit 1 し既存 replies.jsonl を壊さない" \
  "${rc_missing_dir}|$(cat "$WORK/out-preserve/replies.jsonl")" '1|{"id":"keep-me","repliedAt":"2026-12-01T00:00:00Z"}' yes

printf '{broken' >"$WORK/bad-board/item-1.json"
rc_broken_json="$(python3 -B "$YT" retro collect --replies-only --board "$WORK/bad-board" --out "$WORK/out-preserve" >/dev/null 2>&1; echo "$?")"
check "Issue#143: --replies-only は壊れた JSON で exit 1 し既存 replies.jsonl を壊さない" \
  "${rc_broken_json}|$(cat "$WORK/out-preserve/replies.jsonl")" '1|{"id":"keep-me","repliedAt":"2026-12-01T00:00:00Z"}' yes

# --- Issue #144: 通常 collect で EXCLUDED_REPLIES 除外と coalesce_replies を統一適用 ---
mkdir -p "$WORK/excl-board" "$WORK/excl-out"
cat >"$WORK/excl-board/item-excl.json" <<'J'
{"title":"Done","column":"done","replies":[
  {"reply":"進める","replyNote":"","repliedAt":"2026-12-05T00:59:00Z"},
  {"reply":"済んだ","replyNote":"","repliedAt":"2026-12-05T01:00:00Z"}
]}
J
cat >"$WORK/excl-board/item-coal.json" <<'J'
{"title":"Coal","column":"you","detail":"おすすめ: A","choices":["A","B"],
 "replies":[
   {"reply":"A","replyNote":"","repliedAt":"2026-12-05T02:00:00Z"},
   {"reply":"A","replyNote":"補足追加","repliedAt":"2026-12-05T02:02:00Z"}
 ]}
J
python3 -B "$YT" retro collect --board "$WORK/excl-board" --out "$WORK/excl-out" --projects "$WORK/nonexistent-projects" --skills "$WORK/skills" --state-dir "$WORK/no-state" >/dev/null
excl_lines="$(wc -l < "$WORK/excl-out/replies.jsonl" | tr -d ' ')"
excl_txt="$(cat "$WORK/excl-out/replies.jsonl")"
check "Issue#144: 通常 collect --board で「済んだ」を除外し短時間連打を 1 件に畳み込む" \
  "${excl_lines}|$(grep -c 'item-excl' <<<"$excl_txt")|$(grep -c '補足追加' <<<"$excl_txt")" "1|0|1" yes

# --- Issue #145 PR 1: askVersion が異なる短時間 2 返事は coalesce_replies で統合しない ---
av_coal="$(PYTHONPATH="$(dirname "$YT")" python3 -B - <<'PY'
from yt.retro_collect import coalesce_replies
rows = [
    {"id": "x-1", "repliedAt": "2026-12-05T01:00:00Z", "reply": "A", "askVersion": "ver_aaaaaaaa"},
    {"id": "x-1", "repliedAt": "2026-12-05T01:01:00Z", "reply": "B", "askVersion": "ver_bbbbbbbb"},
]
print(len(coalesce_replies(rows)))
PY
)"
check "Issue#145: askVersion が異なる短時間 2 返事は統合せず 2 件のまま残す" "$av_coal" "2" yes

# --- Step 1: 未展開シェル変数（$f.md / *.md）と相対脱出（../../../README.md）をスキル読込集計から除外 ---
sf_filter="$(PYTHONPATH="$(dirname "$YT")" python3 -B - <<'PY'
from yt.retro_collect import extract_skill_files
own = {"board", "work"}
res = (
    extract_skill_files("cat skills/board/playbooks/$f.md", own)
    + extract_skill_files("cat skills/board/playbooks/*.md", own)
    + extract_skill_files("cat skills/board/playbooks/../../../README.md", own)
    + extract_skill_files("cat skills/board/playbooks/answer.md", own)
)
print(",".join(res))
PY
)"
check "Step1: 未展開変数・glob・相対脱出パスをスキルファイル読込表から除外する" "$sf_filter" "board/playbooks/answer.md" yes

exit "$FAILED"
