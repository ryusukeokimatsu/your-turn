#!/bin/bash
#
# Claude Code Plugin 構成・session-start.sh・スキル整合性のテスト。
#   bash scripts/plugin.test.sh
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT
FAILED=0

check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want: $3"; echo "  got:  $2"; FAILED=1; fi
}

# --- マニフェストとアイコン
PJ="$ROOT/.claude-plugin/plugin.json"
MJ="$ROOT/.claude-plugin/marketplace.json"
HJ="$ROOT/hooks/hooks.json"
ICON="$ROOT/assets/icon.png"

check "plugin.json がある" "$([ -f "$PJ" ] && echo yes || echo no)" yes
check "marketplace.json がある" "$([ -f "$MJ" ] && echo yes || echo no)" yes
check "hooks.json がある" "$([ -f "$HJ" ] && echo yes || echo no)" yes
check "icon.png がある" "$([ -f "$ICON" ] && echo yes || echo no)" yes

if [ -f "$PJ" ] && [ -f "$MJ" ]; then
  check "plugin.json の name が your-turn" "$(jq -r '.name // empty' "$PJ")" "your-turn"
  check "plugin.json に version がある" "$(jq -r 'if (.version // "") != "" then "yes" else "no" end' "$PJ")" "yes"
  check "plugin.json に author.name がある" "$(jq -r 'if (.author.name // "") != "" then "yes" else "no" end' "$PJ")" "yes"
  check "plugin.json の license が MIT" "$(jq -r '.license // empty' "$PJ")" "MIT"
  check "marketplace.json の source が ./" "$(jq -r '.plugins[0].source // empty' "$MJ")" "./"
  check "marketplace.json と plugin.json の version が一致" "$(jq -r '.plugins[0].version // empty' "$MJ")" "$(jq -r '.version // empty' "$PJ")"
  CL="$ROOT/CHANGELOG.md"
  check "CHANGELOG.md がある" "$([ -f "$CL" ] && echo yes || echo no)" yes
  has_ver_heading() {
    awk -v h="## [$2]" '/^(```|~~~)/ { fence = !fence; next } !fence && ($0 == h || index($0, h " ") == 1) { found=1 } END { exit !found }' "$1" 2>/dev/null
  }
  check "CHANGELOG.md に plugin.json と同じバージョンの見出しがある" \
    "$([ -f "$CL" ] && has_ver_heading "$CL" "$(jq -r '.version // empty' "$PJ")" && echo yes || echo no)" yes
  printf '## [2.3.00build.1] - 2026-12-05\n```markdown\n## [2.3.0+build.1] - 2026-12-05\n```\n' >"$WORK/cl-bad.md"
  printf '## [2.3.0+build.1] - 2026-12-05\n' >"$WORK/cl-good.md"
  check "CHANGELOG 見出し検査が SemVer の + メタ文字を誤解釈しない" \
    "$(has_ver_heading "$WORK/cl-bad.md" "2.3.0+build.1" && echo bad || echo ok)-$(has_ver_heading "$WORK/cl-good.md" "2.3.0+build.1" && echo ok || echo bad)" "ok-ok"
fi

if [ -f "$ICON" ]; then
  icon_ok="$(python3 - "$ICON" <<'PY'
import struct, sys
with open(sys.argv[1], "rb") as f:
    sig = f.read(8)
    length, chunk = struct.unpack(">I4s", f.read(8))
    w, h = struct.unpack(">II", f.read(8))
if sig == b"\x89PNG\r\n\x1a\n" and chunk == b"IHDR" and w == h and 512 <= w <= 2048:
    print("yes")
else:
    print(f"no ({w}x{h})")
PY
)"
  check "icon.png が 512〜2048px の正方形 PNG" "$icon_ok" "yes"
fi

# --- hooks.json の参照先スクリプトがすべて実在するか
if [ -f "$HJ" ]; then
  missing_scripts="$(jq -r '.. | objects | .command? // empty' "$HJ" |
    sed -n 's#.*\${CLAUDE_PLUGIN_ROOT}/\([^"]*\)".*#\1#p' |
    while IFS= read -r rel; do [ -f "$ROOT/$rel" ] || echo "$rel"; done)"
  check "hooks.json が指すスクリプトがすべて実在する" "${missing_scripts:-none}" "none"
  check "SessionStart が startup|resume|clear|compact を受ける" \
    "$(jq -r '.hooks.SessionStart[0].matcher // empty' "$HJ")" "startup|resume|clear|compact"
fi

# --- session-start.sh の振る舞い
SS="$ROOT/hooks/session-start.sh"
check "session-start.sh がある" "$([ -f "$SS" ] && echo yes || echo no)" yes
if [ -f "$SS" ]; then
  out_empty="$(YOUR_TURN_CONFIG_DIR="$WORK/no-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "未キッティング（profile.md 無し）では何も出力しない" "${out_empty:-empty}" "empty"

  mkdir -p "$WORK/cfg"
  printf '{"boardUrl":""}\n' >"$WORK/cfg/config.json"
  printf '# profile\n- 課題の置き場: GitHub Issues\n' >"$WORK/cfg/profile.md"
  out_set="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "profile.md があれば SessionStart の additionalContext を返す" \
    "$(jq -r '.hookSpecificOutput.hookEventName // empty' <<<"$out_set" 2>/dev/null)" "SessionStart"
  check "注入文に profile.md のパスが含まれる" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c "$WORK/cfg/profile.md")" "1"
  check "注入文に stop-rules.md のパスが含まれる" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c 'skills/flow-board/references/stop-rules.md')" "1"
  check "口調未指定の profile.md では既定のギャル口調が注入される" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c 'ギャルの口調')" "1"

  printf '# profile\n- 会話の口調: 既定のギャル口調（ただし絵文字は控えめ）\n' >"$WORK/cfg/profile.md"
  out_ext="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "既定口調の拡張指定ではギャル口調と追加条件の両方が注入される" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_ext" 2>/dev/null | grep -c 'ギャルの口調')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_ext" 2>/dev/null | grep -c '絵文字は控えめ')" "1-1"

  printf '# profile\n- 会話の口調: 標準（丁寧・簡潔）\n' >"$WORK/cfg/profile.md"
  out_rep="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "口調の差し替え指定ではギャル口調を含まず指定口調が注入される" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_rep" 2>/dev/null | grep -c 'ギャルの口調')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_rep" 2>/dev/null | grep -c '標準（丁寧・簡潔）')" "0-1"

  printf '# profile\n- 会話の口調: ギャル口調を使わず丁寧語にする\n' >"$WORK/cfg/profile.md"
  out_neg="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "ギャル口調の否定指定では既定のギャル口調展開を行わない" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_neg" 2>/dev/null | grep -c '技術が好きなギャル')" "0"

  printf '# profile\n- Conversation tone: Gallant butler\n' >"$WORK/cfg/profile.md"
  out_word="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "英単語先頭の gal（Gallant 等）をギャル口調と誤判定しない" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_word" 2>/dev/null | grep -c '技術が好きなギャル')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_word" 2>/dev/null | grep -c 'Gallant butler')" "0-1"

  printf '# profile\n- 会話の口調: なし（CLAUDE.md に従う）\n' >"$WORK/cfg/profile.md"
  out_off="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "口調に なし（括弧書き注記つき）や none を指定したときは口調行を注入しない" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_off" 2>/dev/null | grep -c '^会話の口調:')" "0"
fi

# --- スキル整合性検査
check "check-skills.sh が通る" "$(bash "$ROOT/scripts/check-skills.sh" >/dev/null 2>&1 && echo ok || echo ng)" "ok"

# --- Claude CLI が手元にあれば公式バリデータも通す
CLAUDE_BIN=""
if command -v claude >/dev/null 2>&1; then
  CLAUDE_BIN="claude"
elif [ -x "$HOME/.local/bin/claude" ]; then
  CLAUDE_BIN="$HOME/.local/bin/claude"
fi
if [ -n "$CLAUDE_BIN" ]; then
  check "claude plugin validate --profile directory --strict が通る" \
    "$("$CLAUDE_BIN" plugin validate --profile directory --strict "$ROOT" >/dev/null 2>&1 && echo ok || echo ng)" "ok"
fi

exit "$FAILED"
