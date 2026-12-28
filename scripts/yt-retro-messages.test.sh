#!/bin/bash
# yt retro messages のテスト（人が打った発言だけを書き出す・自動の札を除く・期間の境界・読み取り専用）。
#   bash scripts/yt-retro-messages.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
FAILED=0

check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1"
    echo "     期待: $3"
    echo "     実際: $2"
    FAILED=1
  fi
}

mkdir -p "$WORK/proj/p"
cat >"$WORK/proj/p/s1.jsonl" <<'EOF'
{"type":"user","timestamp":"2026-12-01T23:00:00Z","origin":{"kind":"human"},"message":{"content":"期間より前の発言"}}
{"type":"assistant","timestamp":"2026-12-02T01:00:00Z","message":{"content":[{"type":"text","text":"前の返答"},{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"/x"}}]}}
{"type":"user","timestamp":"2026-12-02T01:00:05Z","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"道具の結果"}]}}
{"type":"user","timestamp":"2026-12-02T01:00:10Z","origin":{"kind":"human"},"message":{"content":"<artifact-view-context artifact=\"a1\">{\"mode\":\"view\"}</artifact-view-context>"}}
{"type":"user","timestamp":"2026-12-02T01:01:00Z","origin":{"kind":"human"},"message":{"content":"<artifact-view-context artifact=\"a1\">{\"mode\":\"view\"}</artifact-view-context>\n答えた！"}}
{"type":"user","timestamp":"2026-12-02T01:02:00Z","origin":{"kind":"human"},"message":{"content":"<command-message>your-turn:help</command-message> <command-name>/your-turn:help</command-name>"}}
{"type":"user","timestamp":"2026-12-02T01:03:00Z","origin":{"kind":"human"},"isSidechain":true,"message":{"content":"サブエージェントへの依頼文"}}
{"type":"user","timestamp":"2026-12-02T01:04:00Z","origin":{"kind":"agent"},"message":{"content":"ほかのセッションからの連絡"}}
EOF
before_sum="$(shasum "$WORK/proj/p/s1.jsonl")"

out_json="$(python3 -B "$YT" retro messages --since 2026-12-02 --tz Z --projects "$WORK/proj" --out "$WORK/msgs.jsonl")"
check "人が打った発言だけを書き出す（道具の結果・自動の札だけの行・サブエージェント・ほかのセッションの連絡・期間より前を除く）" \
  "$(jq -r '.messagesCount' <<<"$out_json")|$(jq -r '[.before, .text, .session] | join("|")' "$WORK/msgs.jsonl")" \
  "1|前の返答|答えた！|p/s1.jsonl"

check "書き出したファイルは本人だけが読める" "$(python3 -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "$WORK/msgs.jsonl")" "600"

all_json="$(python3 -B "$YT" retro messages --tz Z --projects "$WORK/proj" --out "$WORK/all.jsonl")"
check "--since を省くと全期間を時刻順に書き出す" \
  "$(jq -r '.messagesCount' <<<"$all_json")|$(jq -rs 'map(.text) | join(",")' "$WORK/all.jsonl")" \
  "2|期間より前の発言,答えた！"

jst_json="$(python3 -B "$YT" retro messages --since 2026-12-02 --tz +09:00 --projects "$WORK/proj" --out "$WORK/jst.jsonl")"
check "日の区切りは --tz の時刻で決める（UTC 12/1 23:00 は +09:00 では 12/2）" "$(jq -r '.messagesCount' <<<"$jst_json")" "2"

python3 -B "$YT" retro messages --since 2026/12/02 --projects "$WORK/proj" --out "$WORK/bad.jsonl" >/dev/null 2>&1
check "--since の形が違えば終了コード 1 で止まる" "$?" "1"

check "セッション記録を書き換えない" "$(shasum "$WORK/proj/p/s1.jsonl")" "$before_sum"

exit "$FAILED"
