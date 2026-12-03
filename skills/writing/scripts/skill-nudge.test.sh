#!/bin/bash
#
# skill-nudge.sh のテスト。フックに渡る JSON を流し、出力を確かめる。
#   bash skill-nudge.test.sh
#   LC_ALL=en_US.UTF-8 TEST_BASH=/bin/bash /bin/bash skill-nudge.test.sh   # macOS 標準の bash 3.2 で
#   SETTINGS=~/.claude/settings.json bash skill-nudge.test.sh             # settings.json の配線も確かめる
# settings.json の if による絞り込みは、ここでは確かめない（Claude Code が行うため）。
set -u

HOOK="$(cd "$(dirname "$0")" && pwd)/skill-nudge.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export SKILL_NUDGE_STATE_DIR="$WORK/state"
FAILED=0

hook() { "${TEST_BASH:-bash}" "$HOOK" "$1" <<<"$2"; }
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want: $3"; echo "  got:  $2"; FAILED=1; fi
}
edit() { jq -nc --arg s "$1" --arg p "$2" '{session_id: $s, tool_name: "Edit", tool_input: {file_path: $p}}'; }
cmd() { jq -nc --arg s "$1" --arg c "$2" '{session_id: $s, tool_name: "Bash", tool_input: {command: $c}}'; }
skill() { jq -nc --arg s "$1" --arg k "$2" '{session_id: $s, tool_name: "Skill", tool_input: {skill: $k}}'; }
readf() { jq -nc --arg s "$1" --arg p "$2" '{session_id: $s, tool_name: "Read", tool_input: {file_path: $p}}'; }
# 止めたときは、読むよう伝えたスキル。何も出さなければ none
asked() {
  local r
  r="$(jq -r '.hookSpecificOutput | select(.hookEventName == "PreToolUse" and .permissionDecision == "deny") | .permissionDecisionReason' 2>/dev/null <<<"$1")"
  [ -n "$r" ] || { echo none; return; }
  sed -n 's/.*このセッションで、\(.*\) スキルをまだ読んでいません.*/\1/p' <<<"$r"
}

# --- コード
check "Go を初めて変える前に、principles と writing（コードコメント）を読ませる" "$(asked "$(hook edit "$(edit s1 /repo/internal/auth/token.go)")")" "principles と writing"
check "やり直した変更と、そのあとのコードの変更は止めない" "$(asked "$(hook edit "$(edit s1 /repo/main.tf)")")" none
for f in /repo/go.mod /repo/main.tf /repo/app/Main.kt /repo/.github/workflows/ci.yml /repo/Dockerfile /repo/Makefile /repo/q.sql; do
  check "コードとして扱う: $f" "$(asked "$(hook edit "$(edit "code$(basename "$f" | tr -c 'A-Za-z0-9' _)" "$f")")")" "principles と writing"
done
check "コードでも文書でもないファイルでは止めない" "$(asked "$(hook edit "$(edit s2 /repo/data.csv)")")" none

# --- 文書
check "文書を初めて変える前に、writing を読ませる" "$(asked "$(hook edit "$(edit s3 /repo/README.md)")")" writing
check "文書のあとでも、コードを変える前には principles を読ませる" "$(asked "$(hook edit "$(edit s3 /repo/a.go)")")" principles
check "設計の文書では、writing と principles を読ませる" "$(asked "$(hook edit "$(edit s4 /repo/docs/adrs/2026-01-01-x.md)")")" "writing と principles"
hook read "$(skill s5 writing)"
check "writing だけ読んでいれば、設計の文書では principles を読ませる" "$(asked "$(hook edit "$(edit s5 /repo/docs/design/auth.md)")")" principles

# --- 読んでいるとき
hook read "$(readf s6 /Users/u/.claude/skills/principles/references/test-first.md)"
check "principles だけ読んでいれば、コードでは writing を読ませる" "$(asked "$(hook edit "$(edit s6 /repo/a.go)")")" writing
hook read "$(readf s16 /Users/u/.claude/skills/principles/references/test-first.md)"; hook read "$(skill s16 writing)"
check "principles と writing を読んでいれば、コードで止めない" "$(asked "$(hook edit "$(edit s16 /repo/a.go)")")" none
hook read "$(readf s7 /Users/u/.claude/skills/principles/references/read-before-changing.md)"
check "principles の原則のファイルを Read で読んでいれば、コードでは writing だけを読ませる" "$(asked "$(hook edit "$(edit s7 /repo/a.go)")")" writing
hook read "$(skill s20 principles)"; hook read "$(skill s20 writing)"
check "principles の索引を Skill で読んだだけなら、原則のファイルを読ませる" "$(asked "$(hook edit "$(edit s20 /repo/a.go)")")" principles
hook read "$(readf s21 /Users/u/.claude/skills/principles/SKILL.md)"; hook read "$(skill s21 writing)"
check "principles の SKILL.md を Read で読んだだけなら、原則のファイルを読ませる" "$(asked "$(hook edit "$(edit s21 /repo/a.go)")")" principles
hook read "$(readf s22 /Users/u/.claude/skills/principles/references/linear.md)"; hook read "$(skill s22 writing)"
check "原則でない細則（linear.md）を読んだだけなら、原則のファイルを読ませる" "$(asked "$(hook edit "$(edit s22 /repo/a.go)")")" principles
r="$(hook edit "$(edit s23 /repo/a.go)")"
check "止めたときに、principles の原則のファイルを Read で読むよう伝える" "$(grep -c 'references/' <<<"$r")" 1
hook read "$(skill s8 flow-build)"
check "ほかのスキルを読んだだけなら止める" "$(asked "$(hook edit "$(edit s8 /repo/a.go)")")" "principles と writing"

# --- PR
check "PR を作る前に、writing を読ませる" "$(asked "$(hook bash "$(cmd s9 'gh pr create --draft --title x --body-file /tmp/b.md')")")" writing
check "PR の作成をやり直したら止めない" "$(asked "$(hook bash "$(cmd s9 'gh pr create --draft --title x --body-file /tmp/b.md')")")" none
check "PR の本文を変える前にも読ませる" "$(asked "$(hook bash "$(cmd s10 'cd repo && gh pr edit 12 --body-file b.md')")")" writing
check "ヒアドキュメントの中の gh pr create では止めない" "$(asked "$(hook bash "$(cmd s17 "python3 - <<'EOF'
print('gh pr create')
EOF")")")" none
check "引用符の中の gh pr create では止めない" "$(asked "$(hook bash "$(cmd s18 'echo "gh pr create を使う" && git commit -m "gh pr create の前"')")")" none
check "環境変数の代入のあとの gh pr create では止める" "$(asked "$(hook bash "$(cmd s19 'GH_PROMPT_DISABLED=1 gh pr create --draft')")")" writing
check "ほかの gh のコマンドでは止めない" "$(asked "$(hook bash "$(cmd s11 'gh pr view 12 --json title')")")" none

# --- Codex
check "Codex を呼ぶ前に、pair を読ませる" "$(asked "$(hook bash "$(cmd s13 'codex exec -s read-only -C /repo -o /tmp/o - < /tmp/p')")")" pair
hook read "$(skill s14 pair)"
check "pair を読んでいれば、Codex を止めない" "$(asked "$(hook bash "$(cmd s14 'codex exec -s read-only -C /repo -o /tmp/o - < /tmp/p')")")" none
check "codex のほかのコマンドでは止めない" "$(asked "$(hook bash "$(cmd s15 'codex --version')")")" none

# --- Gemini（Antigravity CLI）
# shellcheck disable=SC2016 # $(cat …) は、フックに渡すコマンドの文字列としてそのまま渡す
check "Gemini を呼ぶ前に、pair を読ませる" "$(asked "$(hook bash "$(cmd s20 'cd /repo && agy -p "$(cat /tmp/p)" --sandbox --output-format json < /dev/null > /tmp/o')")")" pair
check "-p の前に引数があっても止める" "$(asked "$(hook bash "$(cmd s21 'agy --model gemini-4-neon-xhigh --prompt x')")")" pair
check "--print でも止める" "$(asked "$(hook bash "$(cmd s22 'agy --print x')")")" pair
hook read "$(skill s23 pair)"
check "pair を読んでいれば、Gemini を止めない" "$(asked "$(hook bash "$(cmd s23 'agy -p x')")")" none
hook read "$(skill s25 writing)"
check "writing を読んでいても、PR の本文の変更と Gemini をつなげたら pair を読ませる" "$(asked "$(hook bash "$(cmd s25 'gh pr edit 1 --body x && agy -p x')")")" pair
check "agy のほかのコマンドでは止めない" "$(asked "$(hook bash "$(cmd s24 'agy models')")")" none

# --- 何もしないとき
check "決まりとスキルの置き場では止めない" "$(asked "$(hook edit "$(edit s12 /home/u/dotfiles/.agents/skills/pair/SKILL.md)")")$(asked "$(hook edit "$(edit s12 /home/u/dotfiles/.claude/hooks/x.sh)")")" nonenone
check "セッションの ID が無ければ何もしない" "$(asked "$(hook edit '{"tool_input":{"file_path":"/repo/a.go"}}')")" none
check "壊れた入力では何もしない" "$(hook edit 'not json'; echo "rc=$?")" "rc=0"

# --- settings.json の配線（SETTINGS を渡したときだけ）
if [ -n "${SETTINGS:-}" ]; then
  check "Edit と Write の前に呼ぶ" "$(jq -r '[.hooks.PreToolUse[] | select(any(.hooks[]; .command | endswith("skill-nudge.sh\" edit"))) | .matcher] | join(",")' "$SETTINGS")" "Edit|Write"
  check "PR の作成と本文の変更、Codex と Gemini の呼び出しの前に呼ぶ" "$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[] | select(.command | endswith("skill-nudge.sh\" bash")) | .if] | join(",")' "$SETTINGS")" "Bash(gh pr create *),Bash(gh pr new *),Bash(gh pr edit *),Bash(codex exec *),Bash(agy *)"
  check "Skill と Read のあとに覚える" "$(jq -r '[.hooks.PostToolUse[] | select(any(.hooks[]; .command | endswith("skill-nudge.sh\" read"))) | .matcher] | join(",")' "$SETTINGS")" "Skill|Read"
fi

exit "$FAILED"
