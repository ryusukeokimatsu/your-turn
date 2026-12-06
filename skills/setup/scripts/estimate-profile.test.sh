#!/bin/bash
#
# P3b: estimate-profile.py（ワークスペース境界限定・tool_use のみ・2セッション以上条件の setup 初期値推定）のテスト。
#   bash skills/setup/scripts/estimate-profile.test.sh
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/estimate-profile.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
FAILED=0

check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

mkdir -p "$WORK/ws-target" "$WORK/ws_target" "$WORK/ws-other" "$WORK/projects"
enc_target="$(python3 -c 'import os,re,sys; print(re.sub(r"[^A-Za-z0-9]", "-", os.path.realpath(sys.argv[1])))' "$WORK/ws-target")"
enc_other="$(python3 -c 'import os,re,sys; print(re.sub(r"[^A-Za-z0-9]", "-", os.path.realpath(sys.argv[1])))' "$WORK/ws-other")"
mkdir -p "$WORK/projects/$enc_target" "$WORK/projects/$enc_other"

# 対象ワークスペース: Linear は 2 セッションで実際に tool_use、Slack は 1 セッションのみ＋もう 1 セッションは会話本文で「mcp__slack は使わない」と言及しただけ
printf '{"cwd":"%s","timestamp":"2026-12-01T23:55:00Z","message":{"content":[{"type":"tool_use","name":"mcp__linear__list_issues"}]}}\n' "$WORK/ws-target" >"$WORK/projects/$enc_target/s1.jsonl"
printf '{"cwd":"%s","timestamp":"2026-12-02T00:05:00Z","message":{"content":[{"type":"tool_use","name":"mcp__slack__search"}]}}\n' "$WORK/ws-target" >>"$WORK/projects/$enc_target/s1.jsonl"
printf '{"cwd":"%s","timestamp":"2026-12-02T09:00:00Z","message":{"content":[{"type":"tool_use","name":"mcp__linear__get_issue"},{"type":"text","text":"mcp__slack__post_message は使わない"}]}}\n' "$WORK/ws-target" >"$WORK/projects/$enc_target/s2.jsonl"

# エンコード名が衝突する ws_target のセッションが同じフォルダに混ざっていても cwd 不一致で除外すること
printf '{"cwd":"%s","timestamp":"2026-12-02T10:00:00Z","message":{"content":[{"type":"tool_use","name":"mcp__slack__post_message"}]}}\n' "$WORK/ws_target" >"$WORK/projects/$enc_target/s3.jsonl"

# 別ワークスペース: Chatwork が 3 セッションあっても対象外なので混入しないこと
for i in 1 2 3; do
  printf '{"cwd":"%s","message":{"content":[{"type":"tool_use","name":"mcp__chatwork__list"}]}}\n' "$WORK/ws-other" >"$WORK/projects/$enc_other/o${i}.jsonl"
done

est_json="$(python3 "$SCRIPT" --project "$WORK/ws-target" --projects-root "$WORK/projects" --json)"
check "同一ワークスペースで 2 セッション以上 tool_use された Linear のみ高信頼推定し、会話本文言及・深夜日跨ぎ 1 セッション・cwd 衝突・別ワークスペースは除外する" \
  "$(jq -r '"\(.highConfidenceEstimates.issueTracker.value // "none")-\(.highConfidenceEstimates.chatTool.value // "none")"' <<<"$est_json")" "Linear-none"

exit "$FAILED"
