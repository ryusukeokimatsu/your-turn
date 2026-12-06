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
  check "口調未指定の profile.md では口調を注入しない" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c '^会話の口調:')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c 'ギャルの口調')" "0-0"

  for std_val in "標準" "標準（そのまま・既定）" "standard" "既定" "既定（なし）" "default" "default (none)" "なし（CLAUDE.md に従う）" "none"; do
    printf '# profile\n- 会話の口調: %s\n' "$std_val" >"$WORK/cfg/profile.md"
    out_std="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
    check "口調が「${std_val}」のときは SessionStart を維持しつつ口調を注入しない" \
      "$(jq -r '.hookSpecificOutput.hookEventName // empty' <<<"$out_std" 2>/dev/null)-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_std" 2>/dev/null | grep -c '^会話の口調:')" "SessionStart-0"
  done

  for gal_val in "ギャル口調" "ギャル" "gal tone" "既定（ギャル口調）" "default (gal tone)"; do
    printf '# profile\n- 会話の口調: %s\n' "$gal_val" >"$WORK/cfg/profile.md"
    out_gal="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
    check "口調が「${gal_val}」のときはギャル口調が注入される" \
      "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_gal" 2>/dev/null | grep -c 'ギャルの口調')" "1"
  done

  for ext_val in "ギャル口調（ただし絵文字は控えめ）" "既定（絵文字は控えめ）" "gal tone (keep emojis minimal)" "default (keep emojis minimal)"; do
    printf '# profile\n- 会話の口調: %s\n' "$ext_val" >"$WORK/cfg/profile.md"
    out_ext="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
    check "口調の追加条件指定「${ext_val}」ではギャル口調と追加条件の両方が注入される" \
      "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_ext" 2>/dev/null | grep -c 'ギャルの口調')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_ext" 2>/dev/null | grep -E -c '絵文字は控えめ|keep emojis minimal')" "1-1"
  done

  for custom_val in "丁寧・簡潔" "標準（丁寧・簡潔）"; do
    printf '# profile\n- 会話の口調: %s\n' "$custom_val" >"$WORK/cfg/profile.md"
    out_rep="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
    check "カスタム口調「${custom_val}」ではギャル口調を含まず指定口調が注入される" \
      "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_rep" 2>/dev/null | grep -c 'ギャルの口調')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_rep" 2>/dev/null | grep -F -c "$custom_val")" "0-1"
  done

  printf '# profile\n- 会話の口調: ギャル口調を使わず丁寧語にする\n' >"$WORK/cfg/profile.md"
  out_neg="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "ギャル口調の否定指定ではギャル口調展開を行わない" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_neg" 2>/dev/null | grep -c '技術が好きなギャル')" "0"

  printf '# profile\n- Conversation tone: Gallant butler\n' >"$WORK/cfg/profile.md"
  out_word="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "英単語先頭の gal（Gallant 等）をギャル口調と誤判定しない" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_word" 2>/dev/null | grep -c '技術が好きなギャル')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_word" 2>/dev/null | grep -c 'Gallant butler')" "0-1"
fi

# --- CI と仕様文の整合検査
WF="$ROOT/.github/workflows/test.yml"
check "test.yml に macos-latest ジョブがある" \
  "$(grep -c 'runs-on: macos-latest' "$WF" 2>/dev/null)" "1"
SETUP_MD="$ROOT/skills/setup/SKILL.md"
check "setup の手順 5 に新規・更新両対応の任意の口調選択があり、v2.5.0 既定利用者の更新時一度きり確認がある" \
  "$(grep -c '^5\. \*\*最後に会話の口調を任意の 1 問として案内する' "$SETUP_MD" 2>/dev/null)-$(grep -c '新規作成時および（手順 2 で口調を変更しなかった）更新時の最後に' "$SETUP_MD" 2>/dev/null)-$(grep -c '口調行が未記載・空' "$SETUP_MD" 2>/dev/null)-$(grep -c '2 回目以降の `setup` では再確認しない' "$SETUP_MD" 2>/dev/null)" "1-1-1-1"
RETRO="$ROOT/skills/flow-retro/SKILL.md"
check "flow-retro の撤回判定ウィンドウが既定 7 日・日英設定変更可・期間未満除外・採用推奨限定になっている" \
  "$(grep -c '既定は \*\*7 日\*\*' "$RETRO" 2>/dev/null)-$(grep -c '撤回判定ウィンドウ:' "$RETRO" 2>/dev/null)-$(grep -c 'Reversal window:' "$RETRO" 2>/dev/null)-$(grep -c '判定ウィンドウの日数がたっていない返事は、分母に入れず' "$RETRO" 2>/dev/null)-$(grep -c '採用された推奨への撤回チェックにのみ適用し、仕組み・方針の変更' "$RETRO" 2>/dev/null)-$(grep -E -c '(^|[^0-9])30[[:space:]]*日' "$RETRO" 2>/dev/null)" "1-1-1-1-1-0"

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
