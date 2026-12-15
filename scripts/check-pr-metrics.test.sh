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

exit "$FAILED"
