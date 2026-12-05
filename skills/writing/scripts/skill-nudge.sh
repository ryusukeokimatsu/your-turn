#!/bin/bash
#
# Claude Code のフックから呼び、コードや文書を変え始めるセッションに、その作業の基準を持つスキルを読ませる。
# スキルの手順に「従う」と書いても、読まずに進めるセッションが多かったため。
#
#   read   PostToolUse（Skill / Read）   このセッションが読んだスキル（Plugin 名前空間 your-turn:writing 等を含む）を覚える。
#                                        principles は、SKILL.md が索引だけなので、Read で references/ の下の
#                                        原則のファイル（linear.md・records.md の細則を除く）を 1 つ以上読んだときだけ数える
#   edit   PreToolUse（Edit / Write）    変えるファイルの種類に当たるスキルをまだ読んでいなければ、その変更を止めて、読むよう伝える
#   bash   PreToolUse（Bash の gh pr create / new / edit、codex exec、agy。hooks.json / settings.json の if で絞る）
#                                        当たるスキルをまだ読んでいなければ、そのコマンドを止めて、読むよう伝える
#
# 設定は ~/.config/your-turn/config.json（YOUR_TURN_CONFIG で変えられる）から読む。
# 未キッティング（config.json が無い）ときは、状態フォルダも作らずにすぐ終わる。
# config.json の requiredSkills.<カテゴリ> に配列があれば、その配列のスキルすべてを読んだとき通過とする（空配列なら無効化）。
#
# 止めるのは、セッションごと、スキルごとに 1 回だけで、やり直した操作は通す。
# 決まりとスキルの置き場（.agents、.claude、.codex、.config/your-turn、.gemini/config）のファイルでは何もしない。
# 状態は $SKILL_NUDGE_STATE_DIR/<session_id>.read.<キー> と .nudged.<キー> に置く。
# macOS 標準の bash 3.2 でも動かす。フックの不具合でエージェントを止めないよう、想定外のことが起きたら何もせずに終わる。
set -u
trap 'exit 0' ERR

STATE_DIR="${SKILL_NUDGE_STATE_DIR:-$HOME/.local/state/skill-nudge}"
CONFIG_FILE="${YOUR_TURN_CONFIG:-${YOUR_TURN_CONFIG_DIR:-$HOME/.config/your-turn}/config.json}"
[ -f "$CONFIG_FILE" ] || exit 0

CODE='(\.(go|mod|tf|tfvars|hcl|kt|kts|java|ts|tsx|js|jsx|mjs|py|rb|rs|swift|c|cc|cpp|h|cs|php|scala|proto|graphql|sh|bash|sql|ya?ml|toml)|/(Dockerfile|Makefile)[^/]*)$'
DOC='\.(md|mdx|adoc|rst)$'
DESIGN='/(adrs?|designs?|rfcs?)/'

key_of() {
  printf '%s' "$1" | tr -c 'A-Za-z0-9_-' '_'
}

# コマンドとして実行されるものだけを見る。ヒアドキュメントの本文と、引用符の中の文字列は除き、
# ; & | 改行 ( ) で区切った各部分の先頭（環境変数の代入は除く）を見て、pr か pair を出す
commands_run() {
  perl -0777 -ne '
    s/<<-?[ \t]*([\x27"]?)(\w+)\1[^\n]*\n.*?\n[ \t]*\2[ \t]*(?=\n|$)//gs;
    s/\x27[^\x27]*\x27//g; s/"(?:\\.|[^"\\])*"//g;
    for (split /[;&|\n()]+/) {
      s/^\s+//; s/^(?:\w+=\S*\s+)*//;
      print "pr\n" if /^gh\s+pr\s+(?:create|new|edit)(?:\s|$)/;
      print "pair\n" if /^codex\s+exec(?:\s|$)/ || /^agy\s(?:.*\s)?(?:-p(?:\s|$)|--(?:print|prompt)(?:\s|=|$))/;
    }' 2>/dev/null
}

PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/../../.." 2>/dev/null && pwd)}"

has_custom_targets() {
  jq -e --arg c "$1" '(.requiredSkills | type) == "object" and (.requiredSkills | has($c)) and (.requiredSkills[$c] | type) == "array"' "$CONFIG_FILE" >/dev/null 2>&1
}

# カテゴリ（principles / writing / pair）から、config.json の requiredSkills に従った対象スキル名を 1 行ずつ返す
targets_for() {
  local cat="$1"
  if has_custom_targets "$cat"; then
    jq -r --arg c "$cat" '.requiredSkills[$c][] | strings | select(length > 0)' "$CONFIG_FILE" 2>/dev/null
  else
    printf '%s\n' "$cat"
  fi
}

command -v jq >/dev/null || exit 0
input="$(cat)"
session="$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)"
[[ "$session" =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
mkdir -p "$STATE_DIR" || exit 0

# $1: 要求されたスキル名, $2: requiredSkills で明示指定されたか (1 or 0)
# 既定（requiredSkills 未指定）のときだけ、単独導入の "<cat>" と Plugin の "your-turn:<cat>" のどちらでも満たす。
# requiredSkills に明示指定されているときは、指定された名前との完全一致を求める（同名個人スキルへの replace 等を効かせるため）。
is_read() {
  local s="$1" explicit="$2" k
  k="$(key_of "$s")"
  [ -f "$STATE_DIR/$session.read.$k" ] && return 0
  if [ "$explicit" = "0" ]; then
    [ -f "$STATE_DIR/$session.read.$(key_of "your-turn:$s")" ] && return 0
  fi
  return 1
}

# $@: 要るカテゴリ。まだ読んでおらず、まだ止めてもいないスキルがあれば、1 回止めて伝える
require() {
  local missing="" cat s k seen=" " explicit
  for cat in "$@"; do
    explicit=0
    has_custom_targets "$cat" && explicit=1
    while IFS= read -r s; do
      [ -n "$s" ] || continue
      k="$(key_of "$s")"
      case "$seen" in *" $k "*) continue ;; esac
      seen="$seen$k "
      is_read "$s" "$explicit" && continue
      ( set -o noclobber; : >"$STATE_DIR/$session.nudged.$k" ) 2>/dev/null || continue
      missing="${missing:+$missing と }$s"
    done < <(targets_for "$cat")
  done
  [ -n "$missing" ] || exit 0
  jq -nc --arg m "$missing" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
    permissionDecisionReason: ("この操作を 1 回だけ止めました。このセッションで、" + $m + " スキルをまだ読んでいません。この作業に当たる基準（principles は SKILL.md の索引で当たる原則のファイル（principles の references/）を Read で、writing は Skill ツールで、pair は Skill ツールで相手への依頼と受け取り方を）読んで従ってから、操作をやり直してください。やり直した操作は止めません。")}}'
}

case "${1:-}" in
read)
  case "$(jq -r '.tool_name // empty' <<<"$input")" in
  Skill)
    name="$(jq -r '.tool_input.skill // empty' <<<"$input")"
    short="${name##*:}"
    ns=""
    [ "$name" != "$short" ] && ns="${name%%:*}"
    # principles の SKILL.md は索引だけなので、読み込んだだけでは原則を読んだことにしない
    if [ "$short" = "principles" ] && { [ -z "$ns" ] || [ "$ns" = "your-turn" ]; }; then
      name=""
    fi
    [ -n "$name" ] && touch "$STATE_DIR/$session.read.$(key_of "$name")"
    ;;
  Read)
    path="$(jq -r '.tool_input.file_path // empty' <<<"$input")"
    name="$(sed -n -E 's#.*/skills/([a-z0-9_-]+)/.*#\1#p' <<<"$path")"
    # pair は、SKILL.md を読んだときだけ数える
    [ "$name" = "pair" ] && ! grep -q '/skills/pair/SKILL\.md$' <<<"$path" && name=""
    # principles は、references/ の原則のファイル（linear.md・records.md を除く）を読んだときだけ数える
    if [ "$name" = "principles" ]; then
      if ! grep -q '/skills/principles/references/[^/]*\.md$' <<<"$path" || grep -qE '/skills/principles/references/(linear|records)\.md$' <<<"$path"; then
        name=""
      fi
    fi
    if [ -n "$name" ]; then
      # この Plugin 自身のルート配下、または Plugin キャッシュ（.../plugins/cache/<mkt>/<plugin>/<ver>/skills/...）・marketplaces から名前空間を取る
      plugin_ns=""
      case "$path" in
        "$PLUGIN_ROOT"/skills/*) plugin_ns="your-turn" ;;
      esac
      [ -z "$plugin_ns" ] && plugin_ns="$(sed -n -E 's#.*/plugins/cache/[^/]+/([^/]+)/[^/]+/skills/.*#\1#p' <<<"$path")"
      [ -z "$plugin_ns" ] && plugin_ns="$(sed -n -E 's#.*/plugins/marketplaces/([^/]+)/skills/.*#\1#p' <<<"$path")"
      if [ -n "$plugin_ns" ]; then
        touch "$STATE_DIR/$session.read.$(key_of "$plugin_ns:$name")"
      else
        touch "$STATE_DIR/$session.read.$(key_of "$name")"
      fi
    fi
    ;;
  esac
  ;;

edit)
  find "$STATE_DIR" -type f ! -name "$session.*" -mtime +14 -delete 2>/dev/null
  path="$(jq -r '.tool_input.file_path // empty' <<<"$input")"
  grep -qE '/(\.agents|\.claude|\.codex|\.config/your-turn|\.gemini/config)/' <<<"$path" && exit 0
  if grep -qE "$DOC" <<<"$path"; then
    if grep -qE "$DESIGN" <<<"$path"; then require writing principles; else require writing; fi
  elif grep -qE "$CODE" <<<"$path"; then
    require principles writing
  fi
  ;;

bash)
  run="$(jq -r '.tool_input.command // empty' <<<"$input" | commands_run)"
  has_pr=0; has_pair=0
  grep -qx pr <<<"$run" && has_pr=1
  grep -qx pair <<<"$run" && has_pair=1
  if [ "$has_pr" = 1 ] && [ "$has_pair" = 1 ]; then
    require writing pair
  elif [ "$has_pr" = 1 ]; then
    require writing
  elif [ "$has_pair" = 1 ]; then
    require pair
  fi
  ;;
esac
exit 0
