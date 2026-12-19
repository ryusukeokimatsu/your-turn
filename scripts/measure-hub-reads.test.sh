#!/bin/bash
#
# 窓口が読む文字数の数え方（scripts/measure-hub-reads.py）と、窓口の手順と board pending --plan の対応を確かめる。
#   bash scripts/measure-hub-reads.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
FAILED=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

out="$(env -u CLAUDE_TRANSCRIPT_PATH -u CLAUDE_SESSION_ID python3 -B "$ROOT/scripts/measure-hub-reads.py" --json)" || FAILED=1
check "measure-hub-reads が窓口の読む文字数を項目ごとに正の数で返す" \
  "$(jq -r '[.session_start, .docs_update, .docs_answer, .pending_plan, .writes, .read_db_list] | map(. > 0) | all' <<<"$out")" "true"
check "窓口の手順は read_db の一覧を窓口の外で読み、board writes --out で同じ変更を何度も流さない" \
  "$(jq -r '"\(.read_db_mode)|\(.writes_mode)"' <<<"$out")" "subagent|out"
check "窓口は「答えた」で answer.md・pending --plan・writes を読まず、返事 1 回分をサブエージェントに任せて報告だけを受ける" \
  "$(jq -r '"\(.answer_mode)|\(.docs_answer_files | join(","))|\(.total_answer < .session_start + .docs_answer + .pending_plan)"' <<<"$out")" "subagent|skills/board/SKILL.md|true"
check "窓口は「更新して」で collect.md・pending --plan・writes を読まず、収集とボード更新をサブエージェントに任せて報告だけを受ける" \
  "$(jq -r '"\(.update_mode)|\(.docs_update_files | join(","))|\(.total_update < .session_start + .docs_update + .pending_plan)"' <<<"$out")" "subagent|skills/board/SKILL.md|true"

# answer.md の route の表が、board.py の返す route をすべて扱う（振り分けの条件は board.py にだけ置く）
routes="$(python3 - "$ROOT" <<'PY'
import re, sys
src = open(sys.argv[1] + "/scripts/yt/board.py", encoding="utf-8").read()
m = re.search(r'summary = \{([^}]*)\}', src)
print(" ".join(sorted(re.findall(r'"([a-z_]+)": 0', m.group(1)))))
PY
)"
missing=""
for r in $routes; do
  grep -Eq "^ *\| \`$r\` \|" "$ROOT/skills/board/playbooks/answer.md" || missing="$missing $r"
done
check "answer.md の route の表が board pending --plan の全 route（${routes}）を扱う" "${missing:-none}" "none"

exit "$FAILED"
