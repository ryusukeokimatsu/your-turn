#!/bin/bash
# yt retro audit のテスト（0呼び出しMCP・未使用スキル・allowルール形式別の精密照合・期間境界・読み取り専用保証）。
#   bash scripts/yt-retro-audit.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/projects/p1" "$WORK/skills/alpha" "$WORK/skills/beta"
printf '# alpha\n' >"$WORK/skills/alpha/SKILL.md"
printf '# beta\n' >"$WORK/skills/beta/SKILL.md"

cat >"$WORK/claude.json" <<'EOF'
{
  "mcpServers": {"github": {"command": "gh"}},
  "projects": {"/tmp/p": {"mcpServers": {"unused_proj": {"command": "x"}}}}
}
EOF
cat >"$WORK/mcp.json" <<'EOF'
{
  "mcpServers": {"local_unused": {"command": "y"}}
}
EOF
cat >"$WORK/settings.json" <<'EOF'
{
  "permissions": {
    "allow": [
      "Bash(git status:*)",
      "Bash(git status)",
      "Bash(pytest * --cov)",
      "Bash(npm publish:*)",
      "mcp__github__get_pull_request",
      "mcp__unused_proj__ping",
      "Read(/tmp/foo)"
    ]
  }
}
EOF
settings_before="$(cat "$WORK/settings.json")"

cat >"$WORK/projects/p1/old.jsonl" <<'EOF'
{"type":"system","subtype":"init","mcp_servers":[{"name":"out_of_window_old"}]}
{"type":"assistant","timestamp":"2026-11-01T01:00:00Z","message":{"content":[{"type":"tool_use","name":"mcp__out_of_window_old__ping","input":{}}]}}
EOF

cat >"$WORK/projects/p1/s1.jsonl" <<'EOF'
{"type":"system","subtype":"init","mcp_servers":[{"name":"init_unused"}],"tools":["mcp__github__get_pull_request"]}
{"type":"assistant","timestamp":"2026-12-05T01:00:00Z","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"your-turn:alpha"}},{"type":"tool_use","name":"mcp__github__get_pull_request","input":{}},{"type":"tool_use","name":"mcp__ad_hoc__call","input":{}},{"type":"tool_use","name":"Bash","input":{"command":"git status -sb"}},{"type":"tool_use","name":"Bash","input":{"command":"echo \"a; git status\""}},{"type":"tool_use","name":"Bash","input":{"command":"pytest tests/unit --cov"}}]}}
EOF

out_json="$(python3 -B "$YT" retro audit --since 2026-12-01 --projects "$WORK/projects" --skills "$WORK/skills" --claude-json "$WORK/claude.json" --mcp-json "$WORK/mcp.json" --settings "$WORK/settings.json" --json)"

FAILED=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

check "期間内 0 呼び出しの MCP を検出し、期間外 init 専用 out_of_window_old は除外する" \
  "$(jq -r '.unusedMcps | join(",")' <<<"$out_json")" \
  "init_unused,local_unused,unused_proj"

check "設定外の観測 MCP（ad_hoc）も mcpCalls 一覧に含める" \
  "$(jq -r '.mcpCalls.ad_hoc' <<<"$out_json")" \
  "1"

check "未使用スキル（beta）のみ検出し、alpha を除外する" \
  "$(jq -r '.unusedSkills | join(",")' <<<"$out_json")" \
  "beta"

check "exact一致 Bash(git status) と prefix:*・glob と対象外 Read を正しく分類する" \
  "$(jq -r '[(.staleAllowCandidates | join(",")), (.unclassifiedAllowRules | join(","))] | join("|")' <<<"$out_json")" \
  "Bash(git status),Bash(npm publish:*),mcp__unused_proj__ping|Read(/tmp/foo)"

check "audit 実行後も settings.json を一切書き換えない（読み取り専用）" \
  "$(cat "$WORK/settings.json")" \
  "$settings_before"

split_res="$(PYTHONPATH="$ROOT/scripts" python3 -B - <<'PY'
from yt import retro_audit as ra
segs = ra._split_bash_segments("echo ';'; git status && echo 'a | b'")
m1 = ra._bash_rule_matched("echo ';'", ["echo ';'"])
m2 = ra._bash_rule_matched("git status", ["echo 'git status'"])
m3 = ra._bash_rule_matched("git status", ["echo ';'; git status"])
print(f"{len(segs)}|{segs[0]}|{m1}-{m2}-{m3}")
PY
)"
check "M5: クオートを壊さず ';' 分割と過剰一致を防止する" "$split_res" "3|echo ';'|True-False-True"

heredoc_res="$(PYTHONPATH="$ROOT/scripts" python3 -B - <<'PY'
from yt import retro_audit as ra
cmd = "cat <<'EOF'\ngit status\nEOF\necho done"
segs = ra._split_bash_segments(cmd)
m_git = ra._bash_rule_matched("git status", [cmd])
m_echo = ra._bash_rule_matched("echo done", [cmd])
print(f"{len(segs)}|{m_git}-{m_echo}")
PY
)"
check "R5-L2: ヒアドキュメント本文のコマンド記述を実行済みルールとして誤認しない" "$heredoc_res" "2|False-True"

all_md="$(python3 -B "$YT" retro audit --projects "$WORK/projects" --skills "$WORK/skills" --claude-json "$WORK/claude.json" --mcp-json "$WORK/mcp.json" --settings "$WORK/settings.json")"
check "observedFrom/To/Days・historicalOnlyMcps が出力され、--since 省略時は全期間走査の注記が出る" \
  "$(jq -r '[.observedFrom, .observedTo, .observedDays, (.historicalOnlyMcps | join(","))] | join("|")' <<<"$out_json")|$(grep -c '全期間走査' <<<"$all_md")" \
  "2026-12-05|2026-12-05|1|out_of_window_old|1"

# Issue#144: 対象ログ 0 件では confidence が normal にならず no_data になる
mkdir -p "$WORK/empty_projects"
empty_json="$(python3 -B "$YT" retro audit --since 2026-12-01 --projects "$WORK/empty_projects" --skills "$WORK/skills" --claude-json "$WORK/claude.json" --mcp-json "$WORK/mcp.json" --settings "$WORK/settings.json" --json)"
empty_md="$(python3 -B "$YT" retro audit --since 2026-12-01 --projects "$WORK/empty_projects" --skills "$WORK/skills" --claude-json "$WORK/claude.json" --mcp-json "$WORK/mcp.json" --settings "$WORK/settings.json")"
check "Issue#144: ログ 0 件で confidence=no_data と保留警告が出る" \
  "$(jq -r '.confidence' <<<"$empty_json")|$(grep -c 'confidence: no_data' <<<"$empty_md")" \
  "no_data|1"

# v5.0.0: stop-log フック発火集計と発火 0 件個人フックの検出
cat >"$WORK/settings-hooks.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "~/.claude/hooks/active-guard.py"}, {"type": "command", "command": "~/.claude/hooks/dormant-guard.sh"}]}
    ]
  }
}
EOF
cat >"$WORK/stop-log.jsonl" <<'EOF'
{"ts":"2026-11-15T00:00:00Z","hook":"dormant-guard","decision":"deny"}
{"ts":"2026-11-30T16:00:00Z","hook":"active-guard","decision":"deny"}
{"ts":"2026-12-07T00:00:00Z","hook":"active-guard","decision":"deny"}
EOF
hk_json="$(STOP_LOG_FILE="$WORK/stop-log.jsonl" python3 -B "$YT" retro audit --since 2026-12-01 --tz +09:00 --projects "$WORK/projects" --skills "$WORK/skills" --claude-json "$WORK/claude.json" --mcp-json "$WORK/mcp.json" --settings "$WORK/settings-hooks.json" --json)"
hk_no_log="$(STOP_LOG_FILE="$WORK/missing-stop-log.jsonl" python3 -B "$YT" retro audit --since 2026-12-01 --tz +09:00 --projects "$WORK/projects" --skills "$WORK/skills" --claude-json "$WORK/claude.json" --mcp-json "$WORK/mcp.json" --settings "$WORK/settings-hooks.json" --json)"
check "v5.0.0: retro audit が --tz (+09:00 の 12/01 01:00 JST = 11/30 16:00Z) を揃えて stop-log を集計し、ログ未存在時は zeroFireHooks を空にする" \
  "$(jq -r '[.hookFires["active-guard"], (.hookFires["dormant-guard"] // 0), (.zeroFireHooks | join(","))] | join("|")' <<<"$hk_json")|$(jq -r '[.stopLogAvailable, (.zeroFireHooks | length)] | join("|")' <<<"$hk_no_log")" \
  "2|0|dormant-guard|false|0"

cat >"$WORK/settings-unver.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "$UNKNOWN_DIR/never-seen-hook.sh"}]}
    ]
  }
}
EOF
hk_unver="$(STOP_LOG_FILE="$WORK/stop-log.jsonl" python3 -B "$YT" retro audit --since 2026-12-01 --tz Z --projects "$WORK/projects" --skills "$WORK/skills" --claude-json "$WORK/claude.json" --mcp-json "$WORK/mcp.json" --settings "$WORK/settings-unver.json" --json)"
check "v5.0.4: retro audit が --tz Z を受け付け、stop-log 出力確認不能なフックを zeroFireHooks に誤計上しない" \
  "$(jq -r '[.tz, (.zeroFireHooks | length)] | join("|")' <<<"$hk_unver")" "Z|0"

# v6.0.0: STOP_LOG_FILE 未指定時、~/.your-turn/state/stop-log.jsonl への出力が確認できない個人フックは unverifiedLogHooks になり zeroFireHooks に誤計上しない
mkdir -p "$WORK/v6-state" "$WORK/v6-hooks"
printf '{"ts":"2026-12-07T00:00:00Z","hook":"your-turn:path-guard","decision":"deny"}\n' >"$WORK/v6-state/stop-log.jsonl"
printf '#!/bin/bash\npython3 stop-log.py old-hook\n' >"$WORK/v6-hooks/old-hook.sh"
printf 'DEFAULT = "/tmp/other-stop-log.jsonl"\n' >"$WORK/v6-hooks/stop-log.py"
printf '#!/bin/bash\n# writes to ~/.your-turn/state/stop-log.jsonl\n' >"$WORK/v6-hooks/v6-hook.sh"
cat >"$WORK/settings-v6-sl.json" <<EOF
{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"$WORK/v6-hooks/old-hook.sh"},{"type":"command","command":"$WORK/v6-hooks/v6-hook.sh"}]}]}}
EOF
hk_v6="$(env -u STOP_LOG_FILE YOUR_TURN_STATE_DIR="$WORK/v6-state" python3 -B "$YT" retro audit --since 2026-12-01 --tz Z --projects "$WORK/projects" --skills "$WORK/skills" --claude-json "$WORK/claude.json" --mcp-json "$WORK/mcp.json" --settings "$WORK/settings-v6-sl.json" --json)"
check "v6.0.0: STOP_LOG_FILE 未指定時は ~/.your-turn/state/stop-log.jsonl 出力フックのみ zeroFireHooks 対象になり別先フックは unverified になる" \
  "$(jq -r '[(.zeroFireHooks | join(",")), (.unverifiedLogHooks | join(","))] | join("|")' <<<"$hk_v6")" "v6-hook|old-hook"

# v7.0.0: --out-messages による 1 パス発言抽出（システム自動注入タグ除去）と旧スキル名・相対脱出除外
mkdir -p "$WORK/v7-proj/p" "$WORK/v7-skills/board" "$WORK/v7-skills/review" "$WORK/v7-skills/work"
printf '# board\n' >"$WORK/v7-skills/board/SKILL.md"
printf '# review\n' >"$WORK/v7-skills/review/SKILL.md"
printf '# work\n' >"$WORK/v7-skills/work/SKILL.md"
cat >"$WORK/v7-proj/p/s1.jsonl" <<'EOF'
{"type":"assistant","timestamp":"2026-12-02T01:00:00Z","message":{"content":[{"type":"text","text":"前の返答"},{"type":"tool_use","id":"t1","name":"Skill","input":{"skill":"your-turn:flow-board"}},{"type":"tool_use","id":"t2","name":"Read","input":{"file_path":"/Users/example/.claude/plugins/cache/your-turn/other-plugin/2.0.0/skills/review/SKILL.md"}},{"type":"tool_use","id":"t3","name":"Agent","input":{"prompt":"unrelated:review and work スキルに従って進める"}}]}}
{"type":"user","timestamp":"2026-12-02T01:00:10Z","origin":{"kind":"human"},"message":{"content":"<artifact-view-context artifact=\"a1\">{\"mode\":\"view\"}</artifact-view-context>"}}
{"type":"user","timestamp":"2026-12-02T01:01:00Z","origin":{"kind":"human"},"message":{"content":"<artifact-view-context artifact=\"a1\">{\"mode\":\"view\"}</artifact-view-context>\n答えた！"}}
{"type":"user","timestamp":"2026-12-02T01:02:00Z","origin":{"kind":"human"},"message":{"content":"<command-message>your-turn:help</command-message> <command-name>/your-turn:help</command-name>"}}
EOF
v7_json="$(python3 -B "$YT" retro audit --since 2026-12-02 --tz Z --projects "$WORK/v7-proj" --skills "$WORK/v7-skills" --claude-json "$WORK/claude.json" --mcp-json "$WORK/mcp.json" --settings "$WORK/settings.json" --out-messages "$WORK/v7-msgs.jsonl" --json)"
check "v7.0.0: --out-messages でシステムタグ単体行を除外して人の発言を抽出し、旧名 flow-board・Agent 依頼文スキルを認識・他プラグイン cache を除外する" \
  "$(jq -r '[.messagesCount, (.unusedSkills | join(","))] | join("|")' <<<"$v7_json")|$(jq -r '[.before, .text] | join("|")' "$WORK/v7-msgs.jsonl")" \
  "1|review|前の返答|答えた！"

sf_filter="$(PYTHONPATH="$ROOT/scripts" python3 -B - <<'PY'
from yt.retro_audit import extract_skill_files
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
check "v7.0.0: 未展開変数・glob・相対脱出パスをスキルファイル読込から除外する" "$sf_filter" "board/playbooks/answer.md"

exit "$FAILED"
