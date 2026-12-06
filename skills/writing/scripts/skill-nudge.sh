#!/bin/bash
#
# Claude Code のフックから呼び、コードや文書を変え始めるセッションに、その作業の基準を持つスキルを読ませる。
# スキルの手順に「従う」と書いても、読まずに進めるセッションが多かったため。
#
#   read      PostToolUse（Skill / Read）  このセッションが読んだスキル（Plugin 名前空間 your-turn:writing 等を含む）を覚える。
#                                          principles は、SKILL.md が索引だけなので、Read で references/ の下の
#                                          原則のファイル（linear.md・records.md の細則を除く）を 1 つ以上読んだときだけ数える
#   edit      PreToolUse（Edit / Write）   変えるファイルの種類に当たるスキルをまだ読んでいなければ、その変更を止めて、読むよう伝える
#   partners                               pair の「相手の一覧」から読んだ止めるコマンドを出す（テストで使う）
#   bash      PreToolUse（Bash）           PR 作成・編集または pair の「相手の一覧」の「止めるコマンド」に当たるとき、
#                                          当たるスキルをまだ読んでいなければ、そのコマンドを止めて、読むよう伝える
#
# 設定は ~/.config/your-turn/config.json（YOUR_TURN_CONFIG で変えられる）から読む。
# 未キッティング（config.json が無い）ときは、状態フォルダも作らずにすぐ終わる（partners の検査のみ設定不要）。
# config.json の requiredSkills.<カテゴリ> に配列があれば、その配列のスキルすべてを読んだとき通過とする（空配列なら無効化）。
#
# 止めるのは、セッションごと、スキルごとに 1 回だけで、やり直した操作は通す。
# 決まりとスキルの置き場（.agents、.claude、.codex、.config/your-turn、.gemini/config、.your-turn）のファイルでは何もしない。
# 状態は $SKILL_NUDGE_STATE_DIR/<session_id>.read.<キー> と .nudged.<キー> に置く。
# macOS 標準の bash 3.2 でも動かす。フックの不具合でエージェントを止めないよう、想定外のことが起きたら何もせずに終わる。
set -u
unset CDPATH
trap 'exit 0' ERR

PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/../../.." 2>/dev/null && pwd)}"
PAIR_SKILL="${SKILL_NUDGE_PAIR_SKILL:-$PLUGIN_ROOT/skills/pair/SKILL.md}"

# pair の「相手の一覧」の「止めるコマンド」の列にある、`` で囲んだコマンドを 1 行ずつ出す。
# `` の外に、区切りの「、」と空白のほかの文字があるセルは、標準エラーに出す（読めないコマンドを黙って見逃さないため）
partner_commands() {
  [ -f "$PAIR_SKILL" ] || return 0
  perl -ne '
    if (/^## /) { $in = /^## 相手の一覧\s*$/; next }
    next unless $in;
    if (!/^\|/) { last if defined $col; next }
    my @c = split /\|/;
    if (!defined $col) { for my $i (0..$#c) { $col = $i if $c[$i] =~ /止めるコマンド/ } next }
    next unless defined $c[$col];
    next if $c[$col] =~ /^[\s-]+$/;
    while ($c[$col] =~ /`([^`]+)`/g) { my $cmd = $1; if ($cmd =~ /、/) { print STDERR "読めないセル: $c[$col]\n" } else { print "$cmd\n" } }
    (my $rest = $c[$col]) =~ s/`[^`]*`|、|\s//g;
    print STDERR "読めないセル: $c[$col]\n" if length $rest;' "$PAIR_SKILL"
}

if [ "${1:-}" = "partners" ]; then
  cat >/dev/null 2>&1 || true
  partner_commands
  exit 0
fi

STATE_DIR="${SKILL_NUDGE_STATE_DIR:-$HOME/.local/state/skill-nudge}"
CONFIG_FILE="${YOUR_TURN_CONFIG:-${YOUR_TURN_CONFIG_DIR:-$HOME/.config/your-turn}/config.json}"
[ -f "$CONFIG_FILE" ] || exit 0

CODE='(\.(go|mod|tf|tfvars|hcl|kt|kts|java|ts|tsx|js|jsx|mjs|py|rb|rs|swift|c|cc|cpp|h|cs|php|scala|proto|graphql|sh|bash|sql|ya?ml|toml)|/(Dockerfile|Makefile)[^/]*)$'
DOC='\.(md|mdx|adoc|rst)$'
DESIGN='/(adrs?|designs?|rfcs?)/'

key_of() {
  printf '%s' "$1" | tr -c 'A-Za-z0-9_-' '_'
}

find_repo_root() {
  local d="$1"
  [ -n "$d" ] || return 1
  while [ ! -d "$d" ] && [ "$d" != "/" ] && [ "$d" != "." ]; do
    d="$(dirname "$d")"
  done
  [ -d "$d" ] || return 1
  d="$(cd "$d" 2>/dev/null && pwd -P)" || return 1
  while :; do
    if [ -e "$d/.git" ]; then
      printf '%s\n' "$d"
      return 0
    fi
    [ "$d" = "/" ] && break
    d="$(dirname "$d")"
  done
  return 1
}

team_prin_key() {
  printf 'team_prin_%s' "$(printf '%s' "$1" | shasum -a 256 | cut -c1-16)"
}

team_stop_key() {
  printf 'team_stop_%s' "$(printf '%s' "$1" | shasum -a 256 | cut -c1-16)"
}

has_team_stop_rules() {
  local repo="$1"
  [ -n "$repo" ] && [ -f "$repo/.your-turn/stop-rules.md" ] && [ ! -L "$repo/.your-turn" ] || return 1
  python3 - "$repo" <<'PY' >/dev/null 2>&1
import os, sys
repo = os.path.realpath(sys.argv[1])
yt_raw = os.path.join(repo, ".your-turn")
yt_real = os.path.realpath(yt_raw)
sr_raw = os.path.join(yt_raw, "stop-rules.md")
sr_real = os.path.realpath(sr_raw)
if os.path.islink(yt_raw) or not os.path.isdir(yt_raw) or yt_real != os.path.join(repo, ".your-turn"):
    sys.exit(1)
if not os.path.isfile(sr_raw) or not os.path.isfile(sr_real) or not sr_real.startswith(yt_real + os.sep):
    sys.exit(1)
sys.exit(0)
PY
}

# リポジトリ直下の .your-turn/principles 内に実在する（.your-turn/ 外への symlink を除く）.md を列挙する
team_prin_files() {
  local repo="$1"
  [ -n "$repo" ] && [ -d "$repo/.your-turn/principles" ] && [ ! -L "$repo/.your-turn" ] || return 0
  python3 - "$repo" <<'PY' 2>/dev/null || true
import os, sys
repo = os.path.realpath(sys.argv[1])
yt_raw = os.path.join(repo, ".your-turn")
yt_real = os.path.realpath(yt_raw)
pdir = os.path.join(yt_raw, "principles")
pdir_real = os.path.realpath(pdir)
if os.path.islink(yt_raw) or not os.path.isdir(yt_raw) or yt_real != os.path.join(repo, ".your-turn"):
    sys.exit(0)
if os.path.islink(pdir) or not os.path.isdir(pdir) or pdir_real != os.path.join(yt_real, "principles"):
    sys.exit(0)
for root, dirs, files in os.walk(pdir):
    if os.path.relpath(root, pdir).count(os.sep) >= 3:
        dirs[:] = []
    for fn in sorted(files):
        if not fn.endswith(".md"):
            continue
        rp = os.path.realpath(os.path.join(root, fn))
        if rp.startswith(pdir_real + os.sep) and os.path.isfile(rp):
            print(rp)
PY
}

has_team_principles() {
  [ -n "$(team_prin_files "$1")" ]
}

team_prin_has_specific() {
  team_prin_files "$1" | grep -vE '/(SKILL|README)\.md$' | grep -q .
}

# コマンドとして実行されるものだけを見る。ヒアドキュメントの本文と、引用符の中の文字列は除き、
# ; & | 改行 ( ) で区切った各部分の先頭（環境変数の代入は除く）を見て、pr か partner を出す。
# 相手のコマンドの語のうち、- で始まる語は前にほかの引数を挟んでも当たり（--opt=val も含む）、
# そのほかの語は、すぐ前の語に続いたときだけ当たる（codex help exec は codex exec に当たらない）
commands_run() {
  PARTNERS="$(partner_commands 2>/dev/null)" perl -0777 -ne '
    BEGIN {
      for (grep { /\S/ } split /\n/, ($ENV{PARTNERS} // "")) {
        my @w = split " ";
        my $re = "^\Q$w[0]\E";
        for my $i (1..$#w) {
          my $tok = $w[$i];
          my $tail = ($i == $#w && $tok =~ /^--/) ? "(?:\\s|=|\$)" : ($i == $#w ? "(?:\\s|\$)" : "");
          $re .= ($tok =~ /^-/ ? "(?:\\s+\\S+)*?" : "") . "\\s+\Q$tok\E" . $tail;
        }
        $re .= "(?:\\s|\$)" if $#w == 0;
        push @partner, $re;
      }
    }
    s/<<-?[ \t]*([\x27"]?)(\w+)\1[^\n]*\n.*?\n[ \t]*\2[ \t]*(?=\n|$)//gs;
    s/\x27[^\x27]*\x27//g; s/"(?:\\.|[^"\\])*"//g;
    for (split /[;&|\n()]+/) {
      s/^\s+//; s/^(?:\w+=\S*\s+)*//;
      print "pr\n" if /^gh\s+pr\s+(?:create|new|edit)(?:\s|$)/;
      for my $re (@partner) { if (/$re/) { print "partner\n"; last } }
    }' 2>/dev/null
}

has_custom_targets() {
  jq -e --arg c "$1" '(.requiredSkills | type) == "object" and (.requiredSkills | has($c)) and (.requiredSkills[$c] | type) == "array"' "$CONFIG_FILE" >/dev/null 2>&1
}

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

personal_principles_dir() {
  local base real plugin_real=""
  if [ -d "$PLUGIN_ROOT/skills/principles" ]; then
    plugin_real="$(cd "$PLUGIN_ROOT/skills/principles" 2>/dev/null && pwd -P)"
  fi
  for base in "${SKILL_NUDGE_USER_SKILLS_DIR:-$HOME/.claude/skills}" "${SKILL_NUDGE_AGENTS_SKILLS_DIR:-$HOME/.agents/skills}"; do
    [ -d "$base/principles" ] || continue
    real="$(cd "$base/principles" 2>/dev/null && pwd -P)"
    [ -n "$real" ] && [ "$real" != "$plugin_real" ] && { printf '%s\n' "$real"; return 0; }
  done
  return 1
}

needs_prin_refs() {
  local target="$1"
  [ "$target" = "your-turn:principles" ] && return 0
  [ "$target" = "principles" ] || return 1
  personal_principles_dir >/dev/null && return 1
  return 0
}

is_read() {
  local s="$1" explicit="$2" k
  k="$(key_of "$s")"
  [ -f "$STATE_DIR/$session.read.$k" ] && return 0
  if [ "$explicit" = "0" ] || { [ "$s" = "principles" ] && ! personal_principles_dir >/dev/null; }; then
    [ -f "$STATE_DIR/$session.read.$(key_of "your-turn:$s")" ] && return 0
  fi
  return 1
}

require() {
  local missing="" cat s k seen=" " explicit has_prin=0 want_prin=0 team_dir="" team_stop="" repo_root tk tsk hint msg extra=""
  for cat in "$@"; do
    explicit=0
    has_custom_targets "$cat" && explicit=1
    while IFS= read -r s; do
      [ -n "$s" ] || continue
      [ "$cat" = "principles" ] && want_prin=1
      k="$(key_of "$s")"
      case "$seen" in *" $k "*) continue ;; esac
      seen="$seen$k "
      is_read "$s" "$explicit" && continue
      ( set -o noclobber; : >"$STATE_DIR/$session.nudged.$k" ) 2>/dev/null || continue
      if needs_prin_refs "$s"; then
        has_prin=1
      fi
      missing="${missing:+$missing と }$s"
    done < <(targets_for "$cat")
  done
  if [ -n "${EDIT_PATH:-}" ]; then
    repo_root="$(find_repo_root "$(dirname "$EDIT_PATH")" || true)"
    if [ -n "$repo_root" ]; then
      tsk="$(team_stop_key "$repo_root")"
      if [ ! -f "$STATE_DIR/$session.read.$tsk" ] && [ ! -f "$STATE_DIR/$session.nudged.$tsk" ] && has_team_stop_rules "$repo_root"; then
        if ( set -o noclobber; : >"$STATE_DIR/$session.nudged.$tsk" ) 2>/dev/null; then
          team_stop="$repo_root/.your-turn/stop-rules.md"
        fi
      fi
      if [ "$want_prin" = 1 ]; then
        tk="$(team_prin_key "$repo_root")"
        if [ ! -f "$STATE_DIR/$session.read.$tk" ] && [ ! -f "$STATE_DIR/$session.nudged.$tk" ] && has_team_principles "$repo_root"; then
          if ( set -o noclobber; : >"$STATE_DIR/$session.nudged.$tk" ) 2>/dev/null; then
            team_dir="$repo_root/.your-turn/principles"
          fi
        fi
      fi
    fi
  fi
  [ -n "$missing" ] || [ -n "$team_dir" ] || [ -n "$team_stop" ] || exit 0
  if [ -z "$missing" ]; then
    if [ -n "$team_stop" ] && [ -n "$team_dir" ]; then
      msg="この操作を 1 回だけ止めました。このセッションで、対象リポジトリのチームの止まる条件（${team_stop}）とチーム原則（${team_dir}/）をまだ読んでいません。Read で読んで従ってから、操作をやり直してください。やり直した操作は止めません。"
    elif [ -n "$team_stop" ]; then
      msg="この操作を 1 回だけ止めました。このセッションで、対象リポジトリのチームの止まる条件（${team_stop}）をまだ読んでいません。Read で読んで従ってから、操作をやり直してください。やり直した操作は止めません。"
    else
      msg="この操作を 1 回だけ止めました。このセッションで、リポジトリのチーム原則（${team_dir}/）をまだ読んでいません。この作業に当たる原則ファイルを Read で読んで従ってから、操作をやり直してください。やり直した操作は止めません。"
    fi
  else
    hint="Skill ツールで"
    if [ "$has_prin" = 1 ]; then
      if [ "$missing" = "principles" ] || [ "$missing" = "your-turn:principles" ]; then
        hint="SKILL.md の索引で当たる原則のファイル（principles の references/）を Read で"
      else
        hint="principles は SKILL.md の索引で当たる原則のファイル（principles の references/）を Read で、ほかのスキルは Skill ツールで"
      fi
    fi
    [ -n "$team_stop" ] && extra="あわせて対象リポジトリのチームの止まる条件（${team_stop}）も Read で読んでください。"
    [ -n "$team_dir" ] && extra="${extra}あわせてリポジトリのチーム原則（${team_dir}/）で当たるファイルも Read で読んでください。"
    msg="この操作を 1 回だけ止めました。このセッションで、${missing} スキルをまだ読んでいません。この作業に当たる基準を${hint}読んで従ってから、操作をやり直してください。${extra}やり直した操作は止めません。"
  fi
  jq -nc --arg r "$msg" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
    permissionDecisionReason: $r}}'
}

case "${1:-}" in
read)
  case "$(jq -r '.tool_name // empty' <<<"$input")" in
  Skill)
    name="$(jq -r '.tool_input.skill // empty' <<<"$input")"
    if needs_prin_refs "$name"; then
      name=""
    fi
    [ -n "$name" ] && touch "$STATE_DIR/$session.read.$(key_of "$name")"
    ;;
  Read)
    path="$(jq -r '.tool_input.file_path // empty' <<<"$input")"
    name="$(sed -n -E 's#.*/skills/([a-z0-9_-]+)/.*#\1#p' <<<"$path")"
    [ "$name" = "pair" ] && ! grep -q '/skills/pair/SKILL\.md$' <<<"$path" && name=""
    plugin_ns=""
    case "$path" in
      "$PLUGIN_ROOT"/skills/*) plugin_ns="your-turn" ;;
    esac
    if [ -z "$plugin_ns" ] && [ -n "$name" ] && [ -d "$PLUGIN_ROOT/skills/$name" ]; then
      skill_dir="$(sed -n -E 's#(.*/skills/[a-z0-9_-]+)/.*#\1#p' <<<"$path")"
      if [ -d "$skill_dir" ] && [ "$(cd "$skill_dir" 2>/dev/null && pwd -P)" = "$(cd "$PLUGIN_ROOT/skills/$name" 2>/dev/null && pwd -P)" ]; then
        plugin_ns="your-turn"
      fi
    fi
    [ -z "$plugin_ns" ] && plugin_ns="$(sed -n -E 's#.*/plugins/cache/[^/]+/([^/]+)/[^/]+/skills/.*#\1#p' <<<"$path")"
    [ -z "$plugin_ns" ] && plugin_ns="$(sed -n -E 's#.*/plugins/marketplaces/([^/]+)/skills/.*#\1#p' <<<"$path")"
    target_name="${plugin_ns:+$plugin_ns:}$name"
    if [ "$name" = "principles" ] && needs_prin_refs "$target_name"; then
      if ! grep -q '/skills/principles/references/[^/]*\.md$' <<<"$path" || grep -qE '/skills/principles/references/(linear|records)\.md$' <<<"$path"; then
        name=""
      fi
    fi
    if [ -n "$name" ]; then
      touch "$STATE_DIR/$session.read.$(key_of "$target_name")"
    fi
    if grep -qE '/\.your-turn/stop-rules\.md$' <<<"$path" && [ -f "$path" ]; then
      repo_root="$(find_repo_root "$(dirname "$path")" || true)"
      if has_team_stop_rules "$repo_root"; then
        real_sr="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$path" 2>/dev/null || true)"
        want_sr="$(python3 -c 'import os,sys; print(os.path.realpath(os.path.join(sys.argv[1], ".your-turn", "stop-rules.md")))' "$repo_root" 2>/dev/null || true)"
        if [ -n "$real_sr" ] && [ "$real_sr" = "$want_sr" ]; then
          touch "$STATE_DIR/$session.read.$(team_stop_key "$repo_root")"
        fi
      fi
    fi
    if grep -qE '/\.your-turn/principles/.*\.md$' <<<"$path" && [ -f "$path" ]; then
      repo_root="$(find_repo_root "$(dirname "$path")" || true)"
      if has_team_principles "$repo_root"; then
        real_read="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$path" 2>/dev/null || true)"
        if [ -n "$real_read" ] && team_prin_files "$repo_root" | grep -qxF "$real_read"; then
          base_md="$(basename "$real_read")"
          if ! team_prin_has_specific "$repo_root" || { [ "$base_md" != "SKILL.md" ] && [ "$base_md" != "README.md" ]; }; then
            touch "$STATE_DIR/$session.read.$(team_prin_key "$repo_root")"
          fi
        fi
      fi
    fi
    ;;
  esac
  ;;

edit)
  find "$STATE_DIR" -type f ! -name "$session.*" -mtime +14 -delete 2>/dev/null
  path="$(jq -r '.tool_input.file_path // empty' <<<"$input")"
  grep -qE '/(\.agents|\.claude|\.codex|\.config/your-turn|\.gemini/config|\.your-turn)/' <<<"$path" && exit 0
  EDIT_PATH="$path"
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
  grep -qx partner <<<"$run" && has_pair=1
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
