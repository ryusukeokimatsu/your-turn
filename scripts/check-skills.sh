#!/bin/bash
#
# skills/ 配下のスキルが型・リンク・必須メタデータに合っているかを確かめる。
# 合わない点を 1 行ずつ出し、1 つでもあれば 1 で終わる。
set -u
unset CDPATH

cd "$(dirname "$0")/.." || exit 1
root=skills
failed=0
ng() { echo "NG $*"; failed=1; }

[ -f "$root/flow-board/references/stop-rules.md" ] || ng "skills/flow-board/references/stop-rules.md が無い"
[ -f "$root/setup/SKILL.md" ] || ng "skills/setup/SKILL.md が無い"
[ -f "$root/help/SKILL.md" ] || ng "skills/help/SKILL.md が無い"

names=""
for dir in "$root"/*/; do
  dir="${dir%/}"
  name="$(basename "$dir")"
  skill="$dir/SKILL.md"
  [ -f "$skill" ] || { ng "$dir: SKILL.md が無い"; continue; }
  names="$names $name"

  [ "$(head -1 "$skill")" = "---" ] || ng "$skill: 1 行目が --- でない"
  front="$(awk '/^---$/{n++; next} n==1' "$skill")"
  [ "$(printf '%s\n' "$front" | sed -n 's/^name: //p')" = "$name" ] || ng "$skill: name がフォルダの名前（${name}）と違う"
  desc="$(printf '%s\n' "$front" | sed -n 's/^description: //p')"
  [ -n "$desc" ] || ng "$skill: description が無い"
  [ "$(printf '%s' "$desc" | wc -m)" -le 1536 ] || ng "$skill: description が 1,536 文字を超える"
  [ "$(printf '%s\n' "$front" | sed -n 's/^license: //p')" = "MIT" ] || ng "$skill: license: MIT が無い"

  grep -m1 '^# ' "$skill" | grep -q "^# ${name}（.*）\$" || ng "$skill: 見出しが「# ${name}（何をするか）」で始まっていない"
  case "$name" in flow-*) grep -q '^## 手順$' "$skill" || ng "$skill: 「## 手順」が無い" ;; esac

  yaml="$dir/agents/openai.yaml"
  if [ -f "$yaml" ]; then
    grep -qE "^  default_prompt: .*\\\$${name}([^a-z0-9-]|$)" "$yaml" || ng "$yaml: default_prompt に \$${name} が無い"
  else
    ng "$yaml が無い"
  fi

  # 相対リンクの先があるか、かつスキルフォルダの外へ ../ で出ていないか
  while IFS= read -r md; do
    grep -oE '\]\([^)#]+' "$md" | sed 's/^](//' | grep -vE '^(https?:|mailto:|\.?/?path$)' | sort -u | while IFS= read -r link; do
      target="$(dirname "$md")/$link"
      if [ ! -e "$target" ]; then
        echo "NG $md: リンクの先が無い（${link}）"
      else
        real_dir="$(cd "$dir" && pwd -P)"
        real_target="$(cd "$(dirname "$target")" && pwd -P)/$(basename "$target")"
        case "$real_target" in
          "$real_dir"/*) ;;
          *) echo "NG $md: スキルフォルダの外へ相対リンクしている（${link}）" ;;
        esac
      fi
    done
  done < <(find "$dir" -name '*.md') | grep . && failed=1

  # 旧形式の「~/.claude/CLAUDE.md の『止まる所』」参照が残っていないか（setup の移行案内を除く）
  if [ "$name" != "setup" ]; then
    if grep -rn 'CLAUDE\.md.*止まる所' "$dir" --include='*.md' >/dev/null 2>&1; then
      ng "$dir: 旧形式の CLAUDE.md「止まる所」参照が残っている"
    fi
  fi
done

[ "$failed" = 0 ] && echo "ok スキル:$names"
exit "$failed"
