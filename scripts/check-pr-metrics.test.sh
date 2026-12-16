#!/bin/bash
#
# scripts/check-pr-metrics.py のテスト。PR テンプレートに印を付けた本文と、変えたファイルの一覧を渡し、止めるかを確かめる。
#   bash scripts/check-pr-metrics.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK="$ROOT/scripts/check-pr-metrics.py"
TEMPLATE="$ROOT/.github/pull_request_template.md"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
FAILED=0

check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want: $3"; echo "  got:  $2"; FAILED=1; fi
}
# $1: 印を付けるチェックボックスの文言（テンプレートの行に含まれる語。空なら印を付けない）, $2: 本文に足す文
body() {
  python3 - "$TEMPLATE" "$1" "$2" <<'PY'
import sys
tpl, mark, extra = open(sys.argv[1], encoding="utf-8").read(), sys.argv[2], sys.argv[3]
out = []
for line in tpl.splitlines():
    if mark and line.lstrip().startswith("- [ ]") and mark in line:
        line = line.replace("- [ ]", "- [x]", 1)
    out.append(line)
print("\n".join(out) + "\n" + extra)
PY
}
# $1: 本文, $2: 変えたファイル（空白区切り）。終了コードを返す
run() {
  printf '%s' "$1" >"$WORK/body.md"
  printf '%s\n' $2 >"$WORK/files.txt"
  python3 -B "$CHECK" --body-file "$WORK/body.md" --changed-files "$WORK/files.txt" >/dev/null 2>&1
  echo $?
}

SKILL_FILES="skills/work/playbooks/decide.md scripts/yt/board_guard.py"
CODE_FILES="scripts/yt/board_guard.py README.md"
HOW=$'\n## 測り方\n\n導入後 2 週間の decide のおすすめで、後から撤回した件数を数える。'

check "テンプレートに「該当しない」の選択肢がある" "$(grep -c '該当しない' "$TEMPLATE" | tr -d ' ' | sed 's/^[1-9][0-9]*$/yes/')" yes
check "skills/ を変えない PR は「該当しない」でも通す" "$(run "$(body 該当しない '')" "$CODE_FILES")" 0
check "skills/ を変えない PR は印が無くても通す" "$(run "$(body '' '')" "$CODE_FILES")" 0
check "skills/ の手順を変えて「該当しない」なら止める" "$(run "$(body 該当しない '')" "$SKILL_FILES")" 1
check "skills/ の手順を変えて印が無ければ止める" "$(run "$(body '' '')" "$SKILL_FILES")" 1
check "skills/ の .md 以外（assets・scripts）だけなら見ない" "$(run "$(body 該当しない '')" "skills/board/assets/board.html skills/board/scripts/board-html.test.sh")" 0
check "実測値を添えたなら通す" "$(run "$(body 実測値 '')" "$SKILL_FILES")" 0
check "未計測の提案で、本文に明記と測り方があれば通す" "$(run "$(body 未計測の提案 $'\n未計測の提案。'"$HOW")" "$SKILL_FILES")" 0
check "未計測の提案で、測り方を「測り方:」の行で書いても通す" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n- 測り方: 撤回の件数を数える')" "$SKILL_FILES")" 0
check "未計測の提案に印だけで、本文に明記が無ければ止める" "$(run "$(body 未計測の提案 "$HOW")" "$SKILL_FILES")" 1
check "未計測の提案に印だけで、測り方が無ければ止める" "$(run "$(body 未計測の提案 $'\n未計測の提案。')" "$SKILL_FILES")" 1
check "空の「測り方:」は測り方に数えない" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n測り方:')" "$SKILL_FILES")" 1
check "空の「## 測り方」見出しは測り方に数えない" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n## 測り方\n')" "$SKILL_FILES")" 1
check "計測欄の外の [x] は数えない" "$(run "$(body 'CONTRIBUTING.md' '')" "$SKILL_FILES")" 1
CRLF="$(body 実測値 '' | sed 's/$/\r/')"
FENCED=$'## 計測値\n\n- [ ] 実測値を本文に添えた\n- [ ] 未計測の提案である\n\n記入例:\n\n```markdown\n- [x] 実測値を本文に添えた\n```\n'
check "計測欄のコードブロックの中の [x] は印に数えない" "$(run "$FENCED" "$SKILL_FILES")" 1
check "コードブロックの外の同じ [x] は印に数える（上の対照）" "$(run "${FENCED//\`\`\`markdown/}" "$SKILL_FILES")" 0
check "CRLF の本文も読む" "$(run "$CRLF" "$SKILL_FILES")" 0
crlf() { python3 -c 'import sys; sys.stdout.write(sys.stdin.read().replace("\n", "\r\n"))'; }
check "CRLF の空の「測り方:」は止める" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n測り方:' | crlf)" "$SKILL_FILES")" 1
check "CRLF の「## 測り方」の下の本文は読む" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n## 測り方\n撤回を数える' | crlf)" "$SKILL_FILES")" 0
check "「該当しない」と「実測値」の両方に印があれば止める" "$(run "$(body 実測値 '' | sed 's/- \[ \] 該当しない/- [x] 該当しない/')" "$SKILL_FILES")" 1
check "「実測値」と「未計測」の両方に印があれば止める" "$(run "$(body 実測値 "$HOW" | sed 's/- \[ \] 未計測の提案/- [x] 未計測の提案/')" "$SKILL_FILES")" 1
check "空の「## 測り方」の次に別の見出しがあっても止める" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n## 測り方\n\n## 補足\n本文')" "$SKILL_FILES")" 1
check "「測り方:」の次の行の箇条書きを読む" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n測り方:\n- 撤回を数える')" "$SKILL_FILES")" 0
check "太字の「**測り方**」の次の行を読む" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n**測り方**\n- 撤回を数える')" "$SKILL_FILES")" 0
check "英語の本文（Unmeasured proposal / How to measure）も読む" "$(run "$(body 'Unmeasured proposal' $'\nUnmeasured proposal.\nHow to measure: count reversals')" "$SKILL_FILES")" 0
printf '%s\0%s\0' "skills/x/日本語.md" "docs/a.md" >"$WORK/files0.txt"
body 該当しない '' >"$WORK/body.md"
python3 -B "$CHECK" --body-file "$WORK/body.md" --changed-files "$WORK/files0.txt" >/dev/null 2>&1
check "NUL 区切りと日本語のパスを読む" "$?" 1

NA_EN=$'## Metrics\n- [x] N/A (no measured numbers)\n'
check "説明に measured numbers を含む N/A も止める" "$(run "$NA_EN" "$SKILL_FILES")" 1
check "「測り方はまだ決めていない」は測り方に数えない" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n測り方はまだ決めていない')" "$SKILL_FILES")" 1
check "「## 測り方」の下が空の箇条書きだけなら止める" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n## 測り方\n-')" "$SKILL_FILES")" 1
check "「測り方:」の空行の先の段落は数えない" "$(run "$(body 未計測の提案 $'\n未計測の提案。\nHow to measure:\n\nLocal checks passed.')" "$SKILL_FILES")" 1
printf '%s\0%s\0' $'skills/旧\n手順.md' "docs/a.md" >"$WORK/files0n.txt"
body 該当しない '' >"$WORK/body.md"
python3 -B "$CHECK" --body-file "$WORK/body.md" --changed-files "$WORK/files0n.txt" >/dev/null 2>&1
check "NUL 区切りのとき、改行を含むパスを割らない" "$?" 1

check "HTML コメントの中の明記と測り方は数えない" "$(run "$(body 未計測の提案 $'\n<!--\n未計測の提案。\n測り方: 撤回件数を数える\n-->')" "$SKILL_FILES")" 1

INDENT_CODE=$'## 計測値\n\n- [ ] 実測値を本文に添えた\n- [ ] 未計測の提案である\n\n記入例:\n\n    - [x] 実測値を本文に添えた\n'
check "4 字下げコードブロック内の [x] は印に数えない" "$(run "$INDENT_CODE" "$SKILL_FILES")" 1
TAB_CODE=$'## 計測値\n\n- [ ] 実測値を本文に添えた\n- [ ] 未計測の提案である\n\n記入例:\n\n\t- [x] 実測値を本文に添えた\n'
check "タブ字下げコードブロック内の [x] は印に数えない" "$(run "$TAB_CODE" "$SKILL_FILES")" 1
INDENT_HOW=$'\n未計測の提案。\n\n    測り方: 撤回件数を数える\n'
check "4 字下げコードブロック内の測り方は数えない" "$(run "$(body 未計測の提案 "$INDENT_HOW")" "$SKILL_FILES")" 1
check "空の「- 測り方:」の次にある同じ深さの別箇条書きは測り方に数えない" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n- 測り方:\n- 担当: 開発チーム')" "$SKILL_FILES")" 1
check "空の「1. 測り方:」の次にある同じ深さの別番号項目は測り方に数えない" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n1. 測り方:\n2. 担当: 開発チーム')" "$SKILL_FILES")" 1
check "空の「- **測り方**」の次にある同じ深さの別箇条書きは測り方に数えない" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n- **測り方**\n- 担当: 開発チーム')" "$SKILL_FILES")" 1
check "空の「- 測り方:」の次にある子箇条書き（深いインデント）は測り方として読む" "$(run "$(body 未計測の提案 $'\n未計測の提案。\n- 測り方:\n  - 撤回件数を数える')" "$SKILL_FILES")" 0

na="$(body "該当しない" "")"
check "複雑さ上限のファイルを変える PR で「上限の変更」が無ければ止める" "$(run "$na" "scripts/check-approval-complexity.py scripts/yt/stop_gate.py")" "1"
check "「上限の変更:」の行に理由があれば通す" "$(run "$na
上限の変更: コメント行で gh pr merge が素通りする穴を塞ぐため、stop_gate.py を 805 文字増やす" "scripts/check-approval-complexity.py")" "0"
check "「上限の変更」の見出しの下に理由があれば通す" "$(run "$na
## 上限の変更
下げるだけ" "scripts/check-approval-complexity.py")" "0"
check "「上限の変更:」が強調記号だけで中身が無ければ止める" "$(run "$na
**上限の変更:**" "scripts/check-approval-complexity.py")" "1"
check "上限のファイルを変えない PR では「上限の変更」を求めない" "$(run "$na" "scripts/yt/stop_gate.py")" "0"

# 検査・フックを足す PR の「外せるもの」「守るシナリオ」
# $1: 本文, $2: 足したファイル（改行区切り）, $3: base の hooks.json, $4: head の hooks.json。終了コードを返す
run_added() {
  printf '%s' "$1" >"$WORK/body.md"
  printf '%s\n' "$2" >"$WORK/added.txt"
  printf '%s' "${3:-}" >"$WORK/hooks-base.json"
  printf '%s' "${4:-}" >"$WORK/hooks-head.json"
  python3 -B "$CHECK" --body-file "$WORK/body.md" --changed-files "$WORK/added.txt" --added-files "$WORK/added.txt" \
    --hooks-base "$WORK/hooks-base.json" --hooks-head "$WORK/hooks-head.json" >/dev/null 2>&1
  echo $?
}
BOTH="$na
外せるもの: 同じ操作を止める検査は無く、外せるものは無い
守るシナリオ: scripts/x.test.sh の「止める」"
HOOKS1='{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "a"}]}]}}'
HOOKS2='{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "a"}, {"type": "command", "command": "b"}]}]}}'
check "新しい検査を足す PR で外せるもの・守るシナリオが無ければ止める" "$(run_added "$na" "scripts/check-new.py")" "1"
check "外せるもの・守るシナリオの行があれば新しい検査を足せる" "$(run_added "$BOTH" "scripts/check-new.py")" "0"
check "新しい guard を足す PR も止める" "$(run_added "$na" "scripts/yt/new_guard.py")" "1"
check "hooks.json に新しい command を足す PR は、行が無ければ止める" "$(run_added "$na" "" "$HOOKS1" "$HOOKS2")" "1"
check "hooks.json の command が増えなければ求めない" "$(run_added "$na" "" "$HOOKS1" "$HOOKS1")" "0"
check "外せるもの: が空なら止める" "$(run_added "$na
外せるもの:
守るシナリオ: scripts/x.test.sh" "scripts/check-new.py")" "1"
check "守るシナリオ: にテスト名が無ければ止める" "$(run_added "$na
外せるもの: 無し（理由）
守るシナリオ: なんとなく" "scripts/check-new.py")" "1"
check "見出しの「外せるもの」「守るシナリオ」でも通す" "$(run_added "$na
## 外せるもの
無し（理由）
## 守るシナリオ
\`stop-gate.test.sh\` の「承認した操作は通す」" "scripts/check-new.py")" "0"
printf '%s' "$na" >"$WORK/body.md"; printf 'scripts/check-pr-metrics.py\n' >"$WORK/changed.txt"; : >"$WORK/none.txt"
python3 -B "$CHECK" --body-file "$WORK/body.md" --changed-files "$WORK/changed.txt" --added-files "$WORK/none.txt" >/dev/null 2>&1
check "今ある検査を直すだけの PR は求めない" "$?" "0"
check "テンプレートの記入例の 2 行を書き換えずに出すと止める" "$(run_added "$na
$(grep -E '^(外せるもの|守るシナリオ):' "$TEMPLATE")" "scripts/check-new.py")" "1"
check "記入例の <…> を書き換えれば通す" "$(run_added "$na
$(grep -E '^(外せるもの|守るシナリオ):' "$TEMPLATE" | sed 's/<[^>]*>/scripts\/x.test.sh の「止める」/')" "scripts/check-new.py")" "0"
check "テストだけを足す PR は求めない" "$(run_added "$na" $'scripts/new.test.sh\nhooks/x.test.sh')" "0"
check "中身が子の見出しだけの「外せるもの」見出しは数えない" "$(run_added "$na
## 外せるもの
### 守るシナリオ
scripts/x.test.sh の「止める」" "scripts/check-new.py")" "1"
check "空白を含む名前の検査を足す PR も止める" "$(run_added "$na" "scripts/check-new rule.py")" "1"
check "日本語の名前の検査を足す PR も止める" "$(run_added "$na" "scripts/check-検査.py")" "1"
HOOKS_NEW_MATCHER='{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "a"}]}, {"matcher": "Edit", "hooks": [{"type": "command", "command": "a"}]}]}}'
check "今ある command を新しい matcher に足す PR も、行が無ければ止める" "$(run_added "$na" "" "$HOOKS1" "$HOOKS_NEW_MATCHER")" "1"
check "hooks.json が JSON として読めなければ止める" "$(run_added "$BOTH" "" "$HOOKS1" '{')" "1"
check "hooks.json の最上位が配列なら止める" "$(run_added "$BOTH" "" "$HOOKS1" '[]')" "1"

exit "$FAILED"
