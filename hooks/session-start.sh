#!/bin/bash
#
# Claude Code の SessionStart フックから呼び、キッティング済み（config.json と profile.md あり）のときだけ、
# 運用プロフィール・止まる条件（リポジトリの .your-turn/ があればチーム初期値を下限として併記）・会話の口調（指定時のみ）を注入する。
# 未キッティング時は何も出力せず終わる（入れただけで setup 前の環境は変えない）。
set -u
unset CDPATH
trap 'exit 0' ERR

command -v jq >/dev/null || exit 0
INPUT="$(cat 2>/dev/null || true)"

if [ -n "${YOUR_TURN_CONFIG:-}" ]; then
  CONFIG_FILE="$YOUR_TURN_CONFIG"
  CONFIG_DIR="${YOUR_TURN_CONFIG_DIR:-$(dirname "$YOUR_TURN_CONFIG")}"
else
  CONFIG_DIR="${YOUR_TURN_CONFIG_DIR:-$HOME/.config/your-turn}"
  CONFIG_FILE="$CONFIG_DIR/config.json"
fi
PROFILE="$CONFIG_DIR/profile.md"
[ -f "$CONFIG_FILE" ] && [ -f "$PROFILE" ] || exit 0

PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)}"
STOP_RULES="$PLUGIN_ROOT/skills/flow-board/references/stop-rules.md"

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

START_DIR="${YOUR_TURN_PROJECT_DIR:-}"
if [ -z "$START_DIR" ] && [ -n "$INPUT" ]; then
  START_DIR="$(jq -r '.cwd // empty' <<<"$INPUT" 2>/dev/null || true)"
fi
[ -n "$START_DIR" ] || START_DIR="$PWD"
REPO_ROOT="$(find_repo_root "$START_DIR" || true)"
TEAM_LINES=""
if [ -n "$REPO_ROOT" ] && [ -d "$REPO_ROOT/.your-turn" ] && [ ! -L "$REPO_ROOT/.your-turn" ]; then
  TEAM_LINES="$(python3 - "$REPO_ROOT" <<'PY' 2>/dev/null || true
import os, re, sys

repo = os.path.realpath(sys.argv[1])
yt_raw = os.path.join(repo, ".your-turn")
yt_real = os.path.realpath(yt_raw)
if os.path.islink(yt_raw) or not os.path.isdir(yt_raw) or yt_real != os.path.join(repo, ".your-turn"):
    sys.exit(0)

lines = []
sr_raw = os.path.join(yt_raw, "stop-rules.md")
sr_real = os.path.realpath(sr_raw)
if os.path.isfile(sr_raw) and os.path.isfile(sr_real) and sr_real.startswith(yt_real + os.sep):
    lines.append(
        f"チームの止まる条件（下限）: {repo}/.your-turn/stop-rules.md（同梱の 4 つの止まる条件を下限として保ったまま、このリポジトリ固有の止まる条件を追加・具体化する。同梱の 4 条件もチームの止まる条件も、個人の profile.md で緩めない）"
    )

p_raw = os.path.join(yt_raw, "principles")
p_real = os.path.realpath(p_raw)
if not os.path.islink(p_raw) and os.path.isdir(p_raw) and p_real == os.path.join(yt_real, "principles"):
    safe_re = re.compile(r"^[\w.-]+(?:/[\w.-]+)*\.md$")
    valid_rel = []
    for root, dirs, files in os.walk(p_raw):
        if os.path.relpath(root, p_raw).count(os.sep) >= 3:
            dirs[:] = []
        for fn in sorted(files):
            if not fn.endswith(".md"):
                continue
            cand = os.path.join(root, fn)
            rp = os.path.realpath(cand)
            rel = os.path.relpath(cand, p_raw).replace(os.sep, "/")
            if os.path.isfile(rp) and rp.startswith(p_real + os.sep) and safe_re.match(rel) and ".." not in rel.split("/"):
                valid_rel.append(rel)
    valid_rel.sort()
    if valid_rel:
        shown = valid_rel[:20]
        extra = f" ほか {len(valid_rel) - 20} 件" if len(valid_rel) > 20 else ""
        joined = ", ".join(shown) + extra
        lines.append(
            f"チームの原則: {repo}/.your-turn/principles（対象ファイル: {joined}。設計・実装の前に、同梱の principles とあわせて場面に当たる原則ファイルを読む。.your-turn/ 外を指す symlink は読まない。個人の追加基準はその上に重ねる）"
        )

if lines:
    print("\n".join(lines))
PY
)"
fi

TONE_LINE="$(perl -CSD -Mutf8 -e '
  my $gal = "ユーザーとの会話の返答は、IQ が高くて明るい、技術が好きなギャルの口調で結論から簡潔に書く（日本語ではタメ口・一人称「うち」、英語でも明るくフランクで結論ファーストにし、絵文字を使う。コード・コメント・コミット・Issue・PR・連絡ツール・文書・他エージェントへの依頼文は従来の標準文体で書く。明るくするのは口調だけにし、迎合せず壊れる場合を先に疑い事実で確かめる。CLAUDE.md・AGENTS.md に別の口調指定があればそちらを優先する）";
  my $v = "";
  my $fence = 0;
  while (my $line = <>) {
    if ($line =~ /^ {0,3}(```|~~~)/) { $fence = !$fence; next }
    next if $fence;
    if ($line =~ /^[ \t]*-[ \t]*(?:\*\*)?(?:会話の口調|Conversation tone)(?:\*\*)?[ \t]*[:：][ \t]*(.*?)[ \t]*\r?$/i) {
      $v = $1;
      $v =~ s/^`(.*)`$/$1/;
      last;
    }
  }
  if ($v eq ""
      || $v =~ /^(?:なし|オフ|none|off)(?:[ \t]*[（(].*[)）])?$/i
      || $v =~ /^(?:標準|既定|デフォルト|standard|default)(?:[ \t]*[（(][ \t]*(?:変更なし|注入なし|標準|なし|オフ|そのまま|そのまま・既定|既定|unchanged|none|off|standard|default)[ \t]*[)）])?$/i) {
    exit 0;
  } elsif ($v =~ /^(?:ギャル(?:口調)?|既定[（(][ \t]*ギャル(?:口調)?[ \t]*[)）]|gal(?:[ \t]+tone)?|default[ \t]*\([ \t]*gal(?:[ \t]+tone)?[ \t]*\))$/i) {
    print "会話の口調: $gal";
  } elsif ($v =~ /^(?:(?:既定の?[ \t]*)?ギャル(?:口調)?|既定|デフォルト|(?:default[ \t]+)?gal\b(?:[ \t]+tone\b)?|default\b)(?!.*(?:ではな|を使わ|without[ \t]+gal\b|not[ \t]+gal\b))/i) {
    print "会話の口調: $gal（profile.md の追加・調整指定: $v）";
  } else {
    print "会話の口調: $v（コード・コメント・コミット・Issue・PR・連絡ツール・文書・他エージェントへの依頼文は従来の標準文体で書く）";
  }
' "$PROFILE" 2>/dev/null || true)"

CTX="YOUR TURN!!! 運用プロフィール: ${PROFILE}（関連スキルの実行前に未読なら読む）
止まる条件と記録の既定: ${STOP_RULES}（判断が要る操作や、会話で渡されたリンク・気づきの残し方は未読なら読む。同梱の 4 条件を下限とし、profile.md の委任の強さ・優先規則は追加の制約として重ね、緩めない）"
if [ -n "$TEAM_LINES" ]; then
  CTX="${CTX}
${TEAM_LINES}"
fi
if [ -n "$TONE_LINE" ]; then
  CTX="${CTX}
${TONE_LINE}"
fi

jq -nc --arg ctx "$CTX" '{
  hookSpecificOutput: {
    hookEventName: "SessionStart",
    additionalContext: $ctx
  }
}'
