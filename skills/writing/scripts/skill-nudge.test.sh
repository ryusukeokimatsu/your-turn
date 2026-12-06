#!/bin/bash
#
# skill-nudge.sh のテスト。フックに渡る JSON を流し、出力を確かめる。
#   bash skill-nudge.test.sh
#   LC_ALL=en_US.UTF-8 TEST_BASH=/bin/bash /bin/bash skill-nudge.test.sh   # macOS 標準の bash 3.2 で
#   SETTINGS=~/.claude/settings.json bash skill-nudge.test.sh             # settings.json の配線も確かめる
# settings.json の if による絞り込みは、ここでは確かめない（Claude Code が行うため）。
set -u
unset CDPATH

HOOK="$(cd "$(dirname "$0")" && pwd)/skill-nudge.sh"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export SKILL_NUDGE_STATE_DIR="$WORK/state"
export SKILL_NUDGE_USER_SKILLS_DIR="$WORK/empty-user-skills"
export SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/empty-agents-skills"
export YOUR_TURN_CONFIG="$WORK/config.json"
echo '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"}' >"$YOUR_TURN_CONFIG"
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
check "--prompt= の形でも止める" "$(asked "$(hook bash "$(cmd s26 'agy --prompt=x')")")" pair
check "--print でも止める" "$(asked "$(hook bash "$(cmd s22 'agy --print x')")")" pair
hook read "$(skill s23 pair)"
check "pair を読んでいれば、Gemini を止めない" "$(asked "$(hook bash "$(cmd s23 'agy -p x')")")" none
hook read "$(skill s25 writing)"
check "writing を読んでいても、PR の本文の変更と Gemini をつなげたら pair を読ませる" "$(asked "$(hook bash "$(cmd s25 'gh pr edit 1 --body x && agy -p x')")")" pair
check "agy のほかのコマンドでは止めない" "$(asked "$(hook bash "$(cmd s24 'agy models')")")" none

# --- pair の「相手の一覧」テーブル読み取り（相手を足してもフックのコードを変えずに止める）
partners_out="$(hook partners '{"session_id":"p0"}' 2>"$WORK/partners.err")"
check "一覧の止めるコマンドの列がすべて読める" "$(cat "$WORK/partners.err")" ""
check "一覧から止めるコマンドを 1 つ以上読める" "$([ -n "$partners_out" ] && echo yes)" yes
mkdir -p "$WORK/pair"
perl -pe 'if (/^## 相手の一覧/) { $in = 1 } if ($in && /^\|---/) { print; print "| Newbie | Example | 9 | ○ | | `newbie run`、`newbie -p` | x |\n"; $in = 0; $_ = "" }' \
  "$(dirname "$HOOK")/../../pair/SKILL.md" >"$WORK/pair/SKILL.md"
newbie() { asked "$(SKILL_NUDGE_PAIR_SKILL="$WORK/pair/SKILL.md" hook bash "$(cmd "$1" "$2")")"; }
check "一覧に足した相手を呼ぶ前に、pair を読ませる" "$(newbie n1 'newbie run < /tmp/p')" pair
check "- で始まる語は前に引数を挟んでも止める" "$(newbie n2 'cd /repo && newbie --sandbox -p "x"')" pair
check "- で始まらない語は前に引数を挟むと止めない" "$(newbie n3 'newbie help run')" none
hook read "$(readf n10 /home/u/.claude/skills/pair/references/partners/codex.md)"
check "相手の呼び方のファイルだけを読んでも pair 既読にしない" "$(newbie n10 'newbie run < /tmp/p')" pair
hook read "$(readf n11 /home/u/.claude/skills/pair/SKILL.md)"
check "pair の SKILL.md を読めば相手を止めない" "$(newbie n11 'newbie run < /tmp/p')" none
perl -pe 's/`newbie -p`/newbie -p/' "$WORK/pair/SKILL.md" >"$WORK/pair/bad.md"
perl -pe 's/`newbie run`、`newbie -p`/`newbie run、newbie -p`/' "$WORK/pair/SKILL.md" >"$WORK/pair/bad2.md"
check "2 つのコマンドを 1 つに囲んだセルを検出する" "$(SKILL_NUDGE_PAIR_SKILL="$WORK/pair/bad2.md" hook partners '{"session_id":"n12"}' 2>&1 >/dev/null | grep -c '読めないセル')" 1
check "囲み忘れたコマンドを検出する" "$(SKILL_NUDGE_PAIR_SKILL="$WORK/pair/bad.md" hook partners '{"session_id":"n9"}' 2>&1 >/dev/null | grep -c '読めないセル')" 1

# --- Plugin 名前空間と config.json（未キッティング・requiredSkills の拡張/差し替え/無効化）
SKILL_NUDGE_STATE_DIR="$WORK/unsetup-state" YOUR_TURN_CONFIG="$WORK/no-config.json" hook read "$(skill s30 writing)"
check "未キッティング（config.json 無し）では read でも状態フォルダを作らない" \
  "$([ -e "$WORK/unsetup-state" ] && echo exists || echo none)" none
check "未キッティング（config.json 無し）では Edit を止めない" \
  "$(YOUR_TURN_CONFIG="$WORK/no-config.json" asked "$(YOUR_TURN_CONFIG="$WORK/no-config.json" hook edit "$(edit s30 /repo/README.md)")")" none
check "未キッティング（config.json 無し）では Bash も止めない" \
  "$(YOUR_TURN_CONFIG="$WORK/no-config.json" asked "$(YOUR_TURN_CONFIG="$WORK/no-config.json" hook bash "$(cmd s30 'gh pr create --draft')")")" none

hook read "$(skill s31 your-turn:writing)"
check "Plugin 名前空間（your-turn:writing）を読んでいれば writing を満たす" "$(asked "$(hook edit "$(edit s31 /repo/README.md)")")" none
hook read "$(readf s38 /Users/u/.claude/plugins/cache/mkt/your-turn/2.0.0/skills/principles/references/test-first.md)"
hook read "$(skill s38 your-turn:writing)"
check "Plugin キャッシュパスの Read でも your-turn:principles を認識する" "$(asked "$(hook edit "$(edit s38 /repo/a.go)")")" none

SAME_CFG="$WORK/same-config.json"
cat >"$SAME_CFG" <<'EOF'
{
  "boardUrl": "https://claude.ai/code/artifact/1",
  "requiredSkills": {
    "writing": ["writing", "your-turn:writing"]
  }
}
EOF
YOUR_TURN_CONFIG="$SAME_CFG" hook read "$(skill s39 writing)"
check "requiredSkills（同名併記）: 個人 writing だけでは your-turn:writing を求める" \
  "$(YOUR_TURN_CONFIG="$SAME_CFG" asked "$(YOUR_TURN_CONFIG="$SAME_CFG" hook edit "$(edit s39 /repo/README.md)")")" "your-turn:writing"
YOUR_TURN_CONFIG="$SAME_CFG" hook read "$(skill s40 writing)"
YOUR_TURN_CONFIG="$SAME_CFG" hook read "$(skill s40 your-turn:writing)"
check "requiredSkills（同名併記）: 両方読めば通す" \
  "$(YOUR_TURN_CONFIG="$SAME_CFG" asked "$(YOUR_TURN_CONFIG="$SAME_CFG" hook edit "$(edit s40 /repo/README.md)")")" none
hook read "$(skill s32 your-turn:pair)"
check "Plugin 名前空間（your-turn:pair）を読んでいれば pair を満たす" "$(asked "$(hook bash "$(cmd s32 'codex exec -s read-only -C /repo -o /tmp/o - < /tmp/p')")")" none
hook read "$(skill s33 your-turn:principles)"; hook read "$(skill s33 your-turn:writing)"
check "your-turn:principles の SKILL 読み込みだけでは原則ファイル未読として止める" "$(asked "$(hook edit "$(edit s33 /repo/a.go)")")" principles

EXT_CFG="$WORK/ext-config.json"
cat >"$EXT_CFG" <<'EOF'
{
  "boardUrl": "https://claude.ai/code/artifact/1",
  "requiredSkills": {
    "writing": ["your-turn:writing", "natural-japanese:natural-japanese"]
  }
}
EOF
check "requiredSkills（extend）: 両方未読なら両方を求める" \
  "$(YOUR_TURN_CONFIG="$EXT_CFG" asked "$(YOUR_TURN_CONFIG="$EXT_CFG" hook edit "$(edit s34 /repo/README.md)")")" \
  "your-turn:writing と natural-japanese:natural-japanese"
YOUR_TURN_CONFIG="$EXT_CFG" hook read "$(skill s35 your-turn:writing)"
check "requiredSkills（extend）: 片方だけでは残りのスキルを求める" \
  "$(YOUR_TURN_CONFIG="$EXT_CFG" asked "$(YOUR_TURN_CONFIG="$EXT_CFG" hook edit "$(edit s35 /repo/README.md)")")" \
  "natural-japanese:natural-japanese"
YOUR_TURN_CONFIG="$EXT_CFG" hook read "$(skill s36 your-turn:writing)"
YOUR_TURN_CONFIG="$EXT_CFG" hook read "$(skill s36 natural-japanese:natural-japanese)"
check "requiredSkills（extend）: 両方読んでいれば通す" \
  "$(YOUR_TURN_CONFIG="$EXT_CFG" asked "$(YOUR_TURN_CONFIG="$EXT_CFG" hook edit "$(edit s36 /repo/README.md)")")" none

REP_CFG="$WORK/rep-config.json"
cat >"$REP_CFG" <<'EOF'
{
  "boardUrl": "https://claude.ai/code/artifact/1",
  "requiredSkills": {
    "writing": ["my-writing"],
    "pair": []
  }
}
EOF
rep_deny="$(YOUR_TURN_CONFIG="$REP_CFG" hook edit "$(edit s37pre /repo/README.md)")"
check "requiredSkills（replace）: 差し替えたスキル名で止める" "$(asked "$rep_deny")" "my-writing"
check "requiredSkills（replace）: 差し替え時の止める文面に不要な principles/references 案内を混ぜない" \
  "$(grep -c 'references/' <<<"$rep_deny")" 0
YOUR_TURN_CONFIG="$REP_CFG" hook read "$(skill s37 my-writing)"
check "requiredSkills（replace）: 差し替えたスキルを読んでいれば通す" \
  "$(YOUR_TURN_CONFIG="$REP_CFG" asked "$(YOUR_TURN_CONFIG="$REP_CFG" hook edit "$(edit s37 /repo/README.md)")")" none
check "requiredSkills（空配列）: 無効化したカテゴリでは止めない" \
  "$(YOUR_TURN_CONFIG="$REP_CFG" asked "$(YOUR_TURN_CONFIG="$REP_CFG" hook bash "$(cmd s37 'codex exec -s read-only -C /repo -o /tmp/o - < /tmp/p')")")" none

EXT_PRIN_CFG="$WORK/ext-prin-config.json"
cat >"$EXT_PRIN_CFG" <<'EOF'
{
  "boardUrl": "https://claude.ai/code/artifact/1",
  "requiredSkills": {
    "principles": ["principles", "my-principles"],
    "writing": []
  }
}
EOF
SKILL_NUDGE_USER_SKILLS_DIR="$WORK/no-user-skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" \
  hook read "$(readf s42 /Users/u/.claude/plugins/cache/mkt/your-turn/2.2.0/skills/principles/references/test-first.md)"
SKILL_NUDGE_USER_SKILLS_DIR="$WORK/no-user-skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" \
  hook read "$(skill s42 my-principles)"
check "requiredSkills（principles の extend・個人同名スキル無し）: Plugin の原則ファイル Read と追加スキルで通す" \
  "$(SKILL_NUDGE_USER_SKILLS_DIR="$WORK/no-user-skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" asked "$(SKILL_NUDGE_USER_SKILLS_DIR="$WORK/no-user-skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" hook edit "$(edit s42 /repo/a.go)")")" none

mkdir -p "$WORK/has-user-skills/principles"
SKILL_NUDGE_USER_SKILLS_DIR="$WORK/has-user-skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" \
  hook read "$(readf s43 /Users/u/.claude/plugins/cache/mkt/your-turn/2.2.0/skills/principles/references/test-first.md)"
SKILL_NUDGE_USER_SKILLS_DIR="$WORK/has-user-skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" \
  hook read "$(skill s43 my-principles)"
check "requiredSkills（同名個人 principles があるとき）: Plugin の原則ファイル Read だけでは個人 principles を求める" \
  "$(SKILL_NUDGE_USER_SKILLS_DIR="$WORK/has-user-skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" asked "$(SKILL_NUDGE_USER_SKILLS_DIR="$WORK/has-user-skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" hook edit "$(edit s43 /repo/a.go)")")" principles

mkdir -p "$WORK/agents-skills/principles"
printf '# custom principles\n' >"$WORK/agents-skills/principles/SKILL.md"
AGENTS_PRIN_CFG="$WORK/agents-prin-config.json"
printf '{"boardUrl":"https://claude.ai/code/artifact/1","requiredSkills":{"principles":["principles"],"writing":[]}}\n' >"$AGENTS_PRIN_CFG"
agents_prin_deny="$(SKILL_NUDGE_USER_SKILLS_DIR="$WORK/no-user-skills" SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/agents-skills" YOUR_TURN_CONFIG="$AGENTS_PRIN_CFG" hook edit "$(edit s44pre /repo/a.go)")"
check "~/.agents/skills に references 無しの個人 principles があるとき: references 案内を出さない" \
  "$(grep -c 'references/' <<<"$agents_prin_deny")" 0
SKILL_NUDGE_USER_SKILLS_DIR="$WORK/no-user-skills" SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/agents-skills" YOUR_TURN_CONFIG="$AGENTS_PRIN_CFG" \
  hook read "$(skill s44 principles)"
check "~/.agents/skills に references 無しの個人 principles があるとき: Skill 呼び出しで通す" \
  "$(SKILL_NUDGE_USER_SKILLS_DIR="$WORK/no-user-skills" SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/agents-skills" YOUR_TURN_CONFIG="$AGENTS_PRIN_CFG" asked "$(SKILL_NUDGE_USER_SKILLS_DIR="$WORK/no-user-skills" SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/agents-skills" YOUR_TURN_CONFIG="$AGENTS_PRIN_CFG" hook edit "$(edit s44 /repo/a.go)")")" none

mkdir -p "$WORK/symlink-agents"
ln -s "$(cd "$(dirname "$HOOK")/../.." && pwd)" "$WORK/symlink-agents/skills"
SKILL_NUDGE_USER_SKILLS_DIR="$WORK/no-user-skills" SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/symlink-agents/skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" \
  hook read "$(readf s45 "$WORK/symlink-agents/skills/principles/references/test-first.md")"
SKILL_NUDGE_USER_SKILLS_DIR="$WORK/no-user-skills" SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/symlink-agents/skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" \
  hook read "$(skill s45 my-principles)"
check "~/.agents/skills が Plugin 本体へのリンクのとき: リンク経由の Read でも your-turn:principles として満たせる" \
  "$(SKILL_NUDGE_USER_SKILLS_DIR="$WORK/no-user-skills" SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/symlink-agents/skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" asked "$(SKILL_NUDGE_USER_SKILLS_DIR="$WORK/no-user-skills" SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/symlink-agents/skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" hook edit "$(edit s45 /repo/a.go)")")" none

SKILL_NUDGE_USER_SKILLS_DIR="$WORK/has-user-skills" SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/symlink-agents/skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" \
  hook read "$(readf s46 "$WORK/symlink-agents/skills/principles/references/test-first.md")"
SKILL_NUDGE_USER_SKILLS_DIR="$WORK/has-user-skills" SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/symlink-agents/skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" \
  hook read "$(skill s46 my-principles)"
check "リンク経由の Plugin 原則ファイル Read は、別にある同名個人 principles を誤って既読にしない" \
  "$(SKILL_NUDGE_USER_SKILLS_DIR="$WORK/has-user-skills" SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/symlink-agents/skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" asked "$(SKILL_NUDGE_USER_SKILLS_DIR="$WORK/has-user-skills" SKILL_NUDGE_AGENTS_SKILLS_DIR="$WORK/symlink-agents/skills" YOUR_TURN_CONFIG="$EXT_PRIN_CFG" hook edit "$(edit s46 /repo/a.go)")")" principles

REP_SAME_CFG="$WORK/rep-same-config.json"
cat >"$REP_SAME_CFG" <<'EOF'
{
  "boardUrl": "https://claude.ai/code/artifact/1",
  "requiredSkills": {
    "writing": ["writing"]
  }
}
EOF
YOUR_TURN_CONFIG="$REP_SAME_CFG" hook read "$(skill s41 your-turn:writing)"
check "requiredSkills（同名個人スキルへの replace）: your-turn:writing だけでは個人 writing を求める" \
  "$(YOUR_TURN_CONFIG="$REP_SAME_CFG" asked "$(YOUR_TURN_CONFIG="$REP_SAME_CFG" hook edit "$(edit s41 /repo/README.md)")")" "writing"

# --- チーム原則（リポジトリ内 .your-turn/principles/）
mkdir -p "$WORK/team-repo/.git" "$WORK/team-repo/.your-turn/principles" "$WORK/team-repo/src"
printf '# index\n' >"$WORK/team-repo/.your-turn/principles/SKILL.md"
printf '# auth rule\n' >"$WORK/team-repo/.your-turn/principles/auth.md"
hook read "$(readf st1 /Users/u/.claude/skills/principles/references/test-first.md)"
hook read "$(skill st1 writing)"
team_deny="$(hook edit "$(edit st1 "$WORK/team-repo/src/main.go")")"
check "同梱 principles と writing を読んでいても、リポジトリに .your-turn/principles/ があれば未読時に 1 回止める" \
  "$(grep -c '\.your-turn/principles' <<<"$team_deny")" "1"
check "同じリポジトリでやり直した変更は止めない" \
  "$(asked "$(hook edit "$(edit st1 "$WORK/team-repo/src/main.go")")")" none

hook read "$(readf st2 /Users/u/.claude/skills/principles/references/test-first.md)"
hook read "$(skill st2 writing)"
hook read "$(readf st2 "$WORK/team-repo/.your-turn/principles/SKILL.md")"
check ".your-turn/principles/ に個別原則があるとき索引 SKILL.md の Read だけでは未読として止める" \
  "$(hook edit "$(edit st2 "$WORK/team-repo/src/main.go")" | grep -c '\.your-turn/principles')" "1"

hook read "$(readf st3 /Users/u/.claude/skills/principles/references/test-first.md)"
hook read "$(skill st3 writing)"
hook read "$(readf st3 "$WORK/team-repo/.your-turn/principles/auth.md")"
check ".your-turn/principles/ の原則ファイルを Read していればコード編集を通す" \
  "$(hook edit "$(edit st3 "$WORK/team-repo/src/main.go")" | grep -c 'permissionDecision')" "0"

# サブディレクトリ内の別 .your-turn/principles を読んでもルートのチーム原則が誤って既読にならないこと
mkdir -p "$WORK/team-repo/examples/.your-turn/principles"
printf '# sample\n' >"$WORK/team-repo/examples/.your-turn/principles/sample.md"
hook read "$(readf st5 /Users/u/.claude/skills/principles/references/test-first.md)"
hook read "$(skill st5 writing)"
hook read "$(readf st5 "$WORK/team-repo/examples/.your-turn/principles/sample.md")"
check "サブディレクトリ examples/.your-turn/principles/ の Read ではルートのチーム原則は既読にならない" \
  "$(hook edit "$(edit st5 "$WORK/team-repo/src/main.go")" | grep -c '\.your-turn/principles')" "1"

# 設計文書（ADR）の編集でもチーム原則を求めること
mkdir -p "$WORK/team-repo/docs/adrs"
hook read "$(readf st6 /Users/u/.claude/skills/principles/references/test-first.md)"
hook read "$(skill st6 writing)"
check "設計文書（ADR）の編集でもリポジトリの .your-turn/principles/ が未読なら 1 回止める" \
  "$(hook edit "$(edit st6 "$WORK/team-repo/docs/adrs/001.md")" | grep -c '\.your-turn/principles')" "1"

# リポジトリ外を指す symlink のチーム原則は無視すること
mkdir -p "$WORK/sym-repo/.git" "$WORK/sym-repo/.your-turn/principles" "$WORK/sym-repo/src" "$WORK/ext-prin"
printf '# ext\n' >"$WORK/ext-prin/ext.md"
ln -s "$WORK/ext-prin/ext.md" "$WORK/sym-repo/.your-turn/principles/ext.md"
hook read "$(readf st7 /Users/u/.claude/skills/principles/references/test-first.md)"
hook read "$(skill st7 writing)"
check "リポジトリ外を指す .your-turn/principles/ 内 symlink のみの場合は止めない" \
  "$(hook edit "$(edit st7 "$WORK/sym-repo/src/main.go")" | grep -c 'permissionDecision')" "0"

# 別リポジトリ B に .your-turn/stop-rules.md があるとき、未読なら 1 回止め、Read 済みなら通すこと
mkdir -p "$WORK/stop-repo/.git" "$WORK/stop-repo/.your-turn" "$WORK/stop-repo/src"
printf '# stop rules for repo B\n' >"$WORK/stop-repo/.your-turn/stop-rules.md"
hook read "$(readf st8 /Users/u/.claude/skills/principles/references/test-first.md)"
hook read "$(skill st8 writing)"
stop_deny="$(hook edit "$(edit st8 "$WORK/stop-repo/src/app.go")")"
check "対象リポジトリの .your-turn/stop-rules.md が未読ならコード編集前に 1 回止める" \
  "$(grep -c '\.your-turn/stop-rules\.md' <<<"$stop_deny")" "1"
hook read "$(readf st9 /Users/u/.claude/skills/principles/references/test-first.md)"
hook read "$(skill st9 writing)"
hook read "$(readf st9 "$WORK/stop-repo/.your-turn/stop-rules.md")"
check "対象リポジトリの .your-turn/stop-rules.md を Read 済みなら止めない" \
  "$(hook edit "$(edit st9 "$WORK/stop-repo/src/app.go")" | grep -c 'permissionDecision')" "0"

# .your-turn 自体がリポジトリ内別ディレクトリへの symlink の場合はチーム設定として扱わないこと
mkdir -p "$WORK/dirlink-repo/.git" "$WORK/dirlink-repo/docs/principles" "$WORK/dirlink-repo/src"
printf '# doc\n' >"$WORK/dirlink-repo/docs/principles/p.md"
ln -s "docs" "$WORK/dirlink-repo/.your-turn"
hook read "$(readf st10 /Users/u/.claude/skills/principles/references/test-first.md)"
hook read "$(skill st10 writing)"
check ".your-turn ディレクトリ自体が symlink の場合はチーム設定として扱わない" \
  "$(hook edit "$(edit st10 "$WORK/dirlink-repo/src/app.go")" | grep -c 'permissionDecision')" "0"

check ".your-turn/ 配下のルールファイル自体の編集では止めない" \
  "$(hook edit "$(edit st4 "$WORK/team-repo/.your-turn/stop-rules.md")" | grep -c 'permissionDecision')" "0"

# --- 何もしないとき
check "決まりとスキルの置き場では止めない" "$(asked "$(hook edit "$(edit s12 /home/u/dotfiles/.agents/skills/pair/SKILL.md)")")$(asked "$(hook edit "$(edit s12 /home/u/dotfiles/.claude/hooks/x.sh)")")$(asked "$(hook edit "$(edit s12 /home/u/.config/your-turn/profile.md)")")" nonenonenone
check "セッションの ID が無ければ何もしない" "$(asked "$(hook edit '{"tool_input":{"file_path":"/repo/a.go"}}')")" none
check "壊れた入力では何もしない" "$(hook edit 'not json'; echo "rc=$?")" "rc=0"

# --- settings.json / hooks.json の配線（SETTINGS を渡したときだけ）
if [ -n "${SETTINGS:-}" ]; then
  check "Edit と Write の前に呼ぶ" "$(jq -r '[.hooks.PreToolUse[] | select(any(.hooks[]; .command | endswith("skill-nudge.sh\" edit"))) | .matcher] | join(",")' "$SETTINGS")" "Edit|Write"
  check "Bash の前に呼ぶ" "$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[] | select(.command | endswith("skill-nudge.sh\" bash")) | (.if // "all")] | join(",")' "$SETTINGS")" "all"
  check "Skill と Read のあとに覚える" "$(jq -r '[.hooks.PostToolUse[] | select(any(.hooks[]; .command | endswith("skill-nudge.sh\" read"))) | .matcher] | join(",")' "$SETTINGS")" "Skill|Read"
fi

exit "$FAILED"
