#!/bin/bash
#
# Claude Code のフックから呼び、コードや文書を変え始めるセッションに、その作業の基準を持つスキルを読ませる。
# スキルの手順に「従う」と書いても、読まずに進めるセッションが多かったため。
#
#   read   PostToolUse（Skill / Read）   このセッションが principles・writing・pair を読んだことを覚える。
#                                        principles は、SKILL.md が索引だけなので、Read で references/ の下の
#                                        原則のファイル（linear.md・records.md の細則を除く）を 1 つ以上読んだときだけ数える
#   edit   PreToolUse（Edit / Write）    変えるファイルの種類に当たるスキルをまだ読んでいなければ、その変更を止めて、読むよう伝える
#   bash   PreToolUse（Bash の gh pr create / new / edit、codex exec、agy。settings.json の if で絞る）
#                                        当たるスキルをまだ読んでいなければ、そのコマンドを止めて、読むよう伝える
#
# 当たるスキルは、次のとおり。
#   コード（Go、Terraform、Kotlin、TypeScript、シェル、マニフェストなど）  principles と writing（コードコメントの基準）
#   文書（Markdown など）                                                  writing
#   設計の文書（パスに adr・design・rfc を含む文書）                       writing と principles
#   PR の作成と本文の変更                                                  writing
#   Codex を呼ぶ（codex exec）                                             pair
#   Gemini を呼ぶ（agy -p、--print、--prompt）                             pair
#
# 止めるのは、セッションごと、スキルごとに 1 回だけで、やり直した操作は通す。伝えるだけ（additionalContext）だと、
# 届くのが変更のあとになり、変更の前の確認に間に合わなかった。
# 決まりとスキルの置き場（.agents、.claude、.codex）のファイルでは何もしない。
# 状態は $SKILL_NUDGE_STATE_DIR/<session_id>.read.<スキル> と .nudged.<スキル> に置く。
# macOS 標準の bash 3.2 でも動かす。フックの不具合でエージェントを止めないよう、想定外のことが起きたら何もせずに終わる。
# 使うコマンドは jq と perl である。
#
# 入れ方: ~/.claude/settings.json の hooks に、次を足す（パスは、writing を入れた場所に合わせる）。
#   "PreToolUse": [
#     {"matcher": "Edit|Write", "hooks": [{"type": "command", "command": "bash \"$HOME/.claude/skills/writing/scripts/skill-nudge.sh\" edit", "timeout": 10}]},
#     {"matcher": "Bash", "hooks": [
#       {"type": "command", "if": "Bash(gh pr create *)", "command": "bash \"$HOME/.claude/skills/writing/scripts/skill-nudge.sh\" bash", "timeout": 10},
#       {"type": "command", "if": "Bash(gh pr new *)", "command": "bash \"$HOME/.claude/skills/writing/scripts/skill-nudge.sh\" bash", "timeout": 10},
#       {"type": "command", "if": "Bash(gh pr edit *)", "command": "bash \"$HOME/.claude/skills/writing/scripts/skill-nudge.sh\" bash", "timeout": 10},
#       {"type": "command", "if": "Bash(codex exec *)", "command": "bash \"$HOME/.claude/skills/writing/scripts/skill-nudge.sh\" bash", "timeout": 10},
#       {"type": "command", "if": "Bash(agy *)", "command": "bash \"$HOME/.claude/skills/writing/scripts/skill-nudge.sh\" bash", "timeout": 10}
#     ]}
#   ],
#   "PostToolUse": [
#     {"matcher": "Skill|Read", "hooks": [{"type": "command", "command": "bash \"$HOME/.claude/skills/writing/scripts/skill-nudge.sh\" read", "timeout": 10}]}
#   ]
set -u
trap 'exit 0' ERR

STATE_DIR="${SKILL_NUDGE_STATE_DIR:-$HOME/.local/state/skill-nudge}"
CODE='(\.(go|mod|tf|tfvars|hcl|kt|kts|java|ts|tsx|js|jsx|mjs|py|rb|rs|swift|c|cc|cpp|h|cs|php|scala|proto|graphql|sh|bash|sql|ya?ml|toml)|/(Dockerfile|Makefile)[^/]*)$'
DOC='\.(md|mdx|adoc|rst)$'
DESIGN='/(adrs?|designs?|rfcs?)/'
# コマンドとして実行されるものだけを見る。ヒアドキュメントの本文と、引用符の中の文字列は除き、
# ; & | 改行 ( ) で区切った各部分の先頭（環境変数の代入は除く）を見て、pr か pair を出す
commands_run() {
  perl -0777 -ne '
    s/<<-?[ \t]*([\x27"]?)(\w+)\1[^\n]*\n.*?\n[ \t]*\2[ \t]*(?=\n|$)//gs;
    s/\x27[^\x27]*\x27//g; s/"(?:\\.|[^"\\])*"//g;
    for (split /[;&|\n()]+/) {
      s/^\s+//; s/^(?:\w+=\S*\s+)*//;
      print "pr\n" if /^gh\s+pr\s+(?:create|new|edit)(?:\s|$)/;
      print "pair\n" if /^codex\s+exec(?:\s|$)/ || /^agy\s(?:.*\s)?(?:-p|--print|--prompt)(?:[\s=]|$)/;
    }' 2>/dev/null
}

command -v jq >/dev/null || exit 0
input="$(cat)"
session="$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)"
[[ "$session" =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
mkdir -p "$STATE_DIR" || exit 0

# $@: 要るスキル。まだ読んでおらず、まだ止めてもいないスキルがあれば、1 回止めて伝える
require() {
  local missing="" s
  for s in "$@"; do
    [ -f "$STATE_DIR/$session.read.$s" ] && continue
    # 並列の呼び出しでも 1 回だけ止めるよう、印を作れたときだけ数える
    ( set -o noclobber; : >"$STATE_DIR/$session.nudged.$s" ) 2>/dev/null || continue
    missing="${missing:+$missing と }$s"
  done
  [ -n "$missing" ] || exit 0
  jq -nc --arg m "$missing" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
    permissionDecisionReason: ("この操作を 1 回だけ止めました。このセッションで、" + $m + " スキルをまだ読んでいません。Skill ツールで " + $m + " を読み込み、この作業に当たる基準（principles は索引で場面に当たる原則のファイル（principles の references/ の下）を Read で読む。索引を読んだだけでは読んだことにならない。writing は文章の書き方、pair は相手への依頼と受け取り方）に従ってから、操作をやり直してください。やり直した操作は止めません。")}}'
}

case "${1:-}" in
read)
  case "$(jq -r '.tool_name // empty' <<<"$input")" in
  Skill) name="$(jq -r '.tool_input.skill // empty' <<<"$input")" ;;
  Read)
    file="$(jq -r '.tool_input.file_path // empty' <<<"$input")"
    name="$(sed -n 's#.*/skills/\([a-z-]*\)/.*#\1#p' <<<"$file")"
    # principles の索引（SKILL.md）と細則は、原則を読んだことにしない
    if [ "$name" = principles ]; then
      grep -qE '/skills/principles/references/[a-z-]+\.md$' <<<"$file" && ! grep -qE '/(linear|records)\.md$' <<<"$file" \
        && touch "$STATE_DIR/$session.read.principles"
      exit 0
    fi
    ;;
  *) exit 0 ;;
  esac
  case "$name" in writing | pair) touch "$STATE_DIR/$session.read.$name" ;; esac
  ;;

edit)
  find "$STATE_DIR" -type f ! -name "$session.*" -mtime +14 -delete 2>/dev/null
  path="$(jq -r '.tool_input.file_path // empty' <<<"$input")"
  grep -qE '/(\.agents|\.claude|\.codex)/' <<<"$path" && exit 0
  if grep -qE "$DOC" <<<"$path"; then
    if grep -qE "$DESIGN" <<<"$path"; then require writing principles; else require writing; fi
  elif grep -qE "$CODE" <<<"$path"; then
    require principles writing
  fi
  ;;

bash)
  # if はコマンドを分解できないと、どのコマンドでもフックを動かすので、ここでも確かめる
  run="$(jq -r '.tool_input.command // empty' <<<"$input" | commands_run)"
  # 1 つのコマンドに PR の作成と Codex・Gemini の呼び出しが並ぶこともあるので、要るスキルを集めて 1 回で確かめる
  need=""
  grep -qx pr <<<"$run" && need="$need writing"
  grep -qx pair <<<"$run" && need="$need pair"
  # shellcheck disable=SC2086 # スキルの名前ごとに引数に分ける
  [ -n "$need" ] && require $need
  ;;
esac
exit 0
