#!/bin/bash
#
# setup の自己点検スクリプト（self-check.sh）のテスト。
#   bash skills/setup/scripts/self-check.test.sh
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/self-check.sh"
ROOT="$(cd "$DIR/../../.." && pwd)"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
FAILED=0

check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

run_check() {
  YOUR_TURN_CONFIG_DIR="$1" CLAUDE_PLUGIN_ROOT="${3:-$ROOT}" "${TEST_BASH:-bash}" "$SCRIPT" --project "${2:-$WORK/plain-repo}" 2>&1
  echo "rc=$?"
}

mkdir -p "$WORK/plain-repo/.git"

# 1. 引数エラー
"${TEST_BASH:-bash}" "$SCRIPT" --project >/dev/null 2>&1
check "--project の値抜けは rc=2 を返す" "$?" "2"

# 2. 未セットアップ（ファイル無し）は NG（rc=1）
out_missing="$(run_check "$WORK/no-cfg")"
check "未セットアップでは NG と rc=1 を返す" \
  "$(grep -c '^\[NG\]' <<<"$out_missing" | awk '{print ($1>=1)?"yes":"no"}')-$(tail -n 1 <<<"$out_missing")" "yes-rc=1"

# 3. 壊れた config.json・未知トップレベルキー・requiredSkills 不正・空 profile.md・不正 boardUrl
mkdir -p "$WORK/bad-json"
printf '{broken\n' >"$WORK/bad-json/config.json"
printf '# profile\n- 課題の置き場: GitHub Issues\n' >"$WORK/bad-json/profile.md"
out_badjson="$(run_check "$WORK/bad-json")"
check "壊れた config.json では NG と rc=1 を返す" \
  "$(grep -c 'config.json' <<<"$out_badjson" | awk '{print ($1>=1)?"yes":"no"}')-$(tail -n 1 <<<"$out_badjson")" "yes-rc=1"

mkdir -p "$WORK/multi-json"
printf '{} {}\n' >"$WORK/multi-json/config.json"
printf '# profile\n' >"$WORK/multi-json/profile.md"
out_multi="$(run_check "$WORK/multi-json")"
check "複数 JSON 値（{} {}）の config.json では NG とフック単体実行 WARN・rc=1 を返す" \
  "$(grep -c 'JSON 構文が不正' <<<"$out_multi")-$(grep -c '^\[WARN\].*フック単体実行:' <<<"$out_multi")-$(tail -n 1 <<<"$out_multi")" "1-1-rc=1"

mkdir -p "$WORK/bad-top"
printf '{"boardUrl":"","extraKey":1}\n' >"$WORK/bad-top/config.json"
printf '# profile\n' >"$WORK/bad-top/profile.md"
out_badtop="$(run_check "$WORK/bad-top")"
check "未対応トップレベルキーを NG として検出する" \
  "$(grep -c 'extraKey' <<<"$out_badtop")-$(tail -n 1 <<<"$out_badtop")" "1-rc=1"

mkdir -p "$WORK/ws-top"
printf '{"boardUrl":""," ":1}\n' >"$WORK/ws-top/config.json"
printf '# profile\n' >"$WORK/ws-top/profile.md"
out_wstop="$(run_check "$WORK/ws-top")"
check "空白文字だけの未対応トップレベルキーも NG として検出する" \
  "$(grep -c '未対応のキーがあります' <<<"$out_wstop")-$(tail -n 1 <<<"$out_wstop")" "1-rc=1"

mkdir -p "$WORK/bad-key"
printf '{"boardUrl":"","requiredSkills":{"unknown":["x"]}}\n' >"$WORK/bad-key/config.json"
printf '# profile\n- 課題の置き場: GitHub Issues\n' >"$WORK/bad-key/profile.md"
out_badkey="$(run_check "$WORK/bad-key")"
check "requiredSkills の不正カテゴリを NG として検出する" \
  "$(grep -c 'requiredSkills' <<<"$out_badkey" | awk '{print ($1>=1)?"yes":"no"}')-$(tail -n 1 <<<"$out_badkey")" "yes-rc=1"

mkdir -p "$WORK/empty-elem"
printf '{"boardUrl":"","requiredSkills":{"writing":[""]}}\n' >"$WORK/empty-elem/config.json"
printf '# profile\n' >"$WORK/empty-elem/profile.md"
out_emptyelem="$(run_check "$WORK/empty-elem")"
check "requiredSkills に空文字要素がある場合は NG として検出する" \
  "$(grep -c '空でない文字列配列以外' <<<"$out_emptyelem")-$(tail -n 1 <<<"$out_emptyelem")" "1-rc=1"

mkdir -p "$WORK/empty-prof"
printf '{"boardUrl":""}\n' >"$WORK/empty-prof/config.json"
: >"$WORK/empty-prof/profile.md"
out_emptyprof="$(run_check "$WORK/empty-prof")"
check "空の profile.md を NG として検出する" \
  "$(grep -c 'プロフィールが空です' <<<"$out_emptyprof")-$(tail -n 1 <<<"$out_emptyprof")" "1-rc=1"

for bad_url_json in '{"boardUrl":false}' '{"boardUrl":null}' '{"boardUrl":"https://"}' '{"boardUrl":"http://example.com/a"}' '{"boardUrl":"https://example.com/a b"}'; do
  mkdir -p "$WORK/bad-url"
  printf '%s\n' "$bad_url_json" >"$WORK/bad-url/config.json"
  printf '# profile\n' >"$WORK/bad-url/profile.md"
  out_badurl="$(run_check "$WORK/bad-url")"
  check "不正な boardUrl (${bad_url_json}) を NG にする" "$(tail -n 1 <<<"$out_badurl")" "rc=1"
done

# 4. 正常な設定（boardUrl あり）は全項目 OK で rc=0
mkdir -p "$WORK/good-cfg"
printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"}\n' >"$WORK/good-cfg/config.json"
printf '# profile\n- 課題の置き場: GitHub Issues\n- 会話の口調: 標準\n' >"$WORK/good-cfg/profile.md"
out_good="$(run_check "$WORK/good-cfg")"
check "正常設定（boardUrl あり）では NG 0 件・WARN 0 件・rc=0 になる" \
  "$(grep -c '^\[NG\]' <<<"$out_good")-$(grep -c '^\[WARN\]' <<<"$out_good")-$(tail -n 1 <<<"$out_good")" "0-0-rc=0"
check "正常設定でフック登録と単体実行 OK が出る" \
  "$(grep -c '^\[OK\][[:space:]]*フック登録と単体実行:' <<<"$out_good")" "1"
check "正常設定の出力に Codex・Antigravity 単体でのフック不在と実行時 fail-open 範囲外が明示される" \
  "$(grep -c 'Codex・Antigravity' <<<"$out_good")-$(grep -c 'fail-open' <<<"$out_good")" "1-1"

# 5. boardUrl が空文字のとき（会話出力モード、および旧 profile.md フォールバック）
mkdir -p "$WORK/chat-cfg"
printf '{"boardUrl":""}\n' >"$WORK/chat-cfg/config.json"
printf '# profile\n- 課題の置き場: なし\n' >"$WORK/chat-cfg/profile.md"
out_chat="$(run_check "$WORK/chat-cfg")"
check "boardUrl が空文字なら WARN（会話出力モード）を出し rc=0 にする" \
  "$(grep -c '^\[WARN\].*会話出力モード' <<<"$out_chat")-$(tail -n 1 <<<"$out_chat")" "1-rc=0"

printf '# profile\n- ボード: https://claude.ai/code/artifact/legacy-123\n' >"$WORK/chat-cfg/profile.md"
out_legacy="$(run_check "$WORK/chat-cfg")"
check "boardUrl 空でも profile.md に旧 URL があれば旧 URL の WARN を出す" \
  "$(grep -c 'legacy-123' <<<"$out_legacy")-$(tail -n 1 <<<"$out_legacy")" "1-rc=0"

# 6. Agent Skills 単体導入（.claude-plugin 無し）は WARN・rc=0、壊れた Plugin（plugin.json あり・hooks 無し／空 hooks.json）は NG・rc=1
mkdir -p "$WORK/standalone-root/skills/setup/scripts"
out_standalone="$(run_check "$WORK/good-cfg" "$WORK/plain-repo" "$WORK/standalone-root")"
check "Agent Skills 単体導入（plugin.json 無し）ではフック不在を WARN にし rc=0 で通す" \
  "$(grep -c '^\[WARN\].*単体導入モード' <<<"$out_standalone")-$(grep -c 'Codex・Antigravity' <<<"$out_standalone")-$(grep -c 'fail-open' <<<"$out_standalone")-$(tail -n 1 <<<"$out_standalone")" "1-1-1-rc=0"
check "未セットアップ時もフック未動作・Codex/Antigravity フック不在・fail-open 範囲外が WARN に明示される" \
  "$(grep -c 'Codex・Antigravity' <<<"$out_missing")-$(grep -c 'fail-open' <<<"$out_missing")" "1-1"

mkdir -p "$WORK/broken-plugin/.claude-plugin"
printf '{"name":"your-turn"}\n' >"$WORK/broken-plugin/.claude-plugin/plugin.json"
out_broken_plugin="$(run_check "$WORK/good-cfg" "$WORK/plain-repo" "$WORK/broken-plugin")"
check "plugin.json があるのに hooks.json が欠落していれば NG・rc=1 にする" \
  "$(grep -c '^\[NG\].*Plugin フックが見つかりません' <<<"$out_broken_plugin")-$(tail -n 1 <<<"$out_broken_plugin")" "1-rc=1"

mkdir -p "$WORK/empty-hooks/.claude-plugin" "$WORK/empty-hooks/hooks"
printf '{"name":"your-turn"}\n' >"$WORK/empty-hooks/.claude-plugin/plugin.json"
printf '{"hooks":{}}\n' >"$WORK/empty-hooks/hooks/hooks.json"
cp "$ROOT/hooks/session-start.sh" "$WORK/empty-hooks/hooks/session-start.sh"
out_empty_hooks="$(run_check "$WORK/good-cfg" "$WORK/plain-repo" "$WORK/empty-hooks")"
check "hooks.json の登録が空（{}）なら NG・rc=1 にする" \
  "$(grep -c '^\[NG\].*hooks\.json の登録内容が不正' <<<"$out_empty_hooks")-$(tail -n 1 <<<"$out_empty_hooks")" "1-rc=1"

mkdir -p "$WORK/partial-hooks/.claude-plugin" "$WORK/partial-hooks/hooks"
printf '{"name":"your-turn"}\n' >"$WORK/partial-hooks/.claude-plugin/plugin.json"
jq 'del(.hooks.PreToolUse[] | select(.matcher == "Edit|Write"))' "$ROOT/hooks/hooks.json" >"$WORK/partial-hooks/hooks/hooks.json"
cp "$ROOT/hooks/session-start.sh" "$WORK/partial-hooks/hooks/session-start.sh"
out_partial_hooks="$(run_check "$WORK/good-cfg" "$WORK/plain-repo" "$WORK/partial-hooks")"
check "hooks.json から Edit|Write マッチャが欠落していれば NG・rc=1 にする" \
  "$(grep -c '^\[NG\].*hooks\.json の登録内容が不正' <<<"$out_partial_hooks")-$(tail -n 1 <<<"$out_partial_hooks")" "1-rc=1"

# 7. リポジトリに .your-turn/ があるときは検出し、.your-turn/ 外への symlink は無視する
mkdir -p "$WORK/team-repo/.git" "$WORK/team-repo/.your-turn/principles" "$WORK/team-repo/sub/dir" "$WORK/outside"
printf '# team stop rules\n' >"$WORK/team-repo/.your-turn/stop-rules.md"
printf '# team principle\n' >"$WORK/team-repo/.your-turn/principles/tenant.md"
out_team="$(run_check "$WORK/good-cfg" "$WORK/team-repo/sub/dir")"
check "サブディレクトリからでも .your-turn/ の stop-rules と principles を検出する" \
  "$(grep -c '\.your-turn/stop-rules\.md' <<<"$out_team")-$(grep -c '\.your-turn/principles' <<<"$out_team")-$(tail -n 1 <<<"$out_team")" "1-1-rc=0"

mkdir -p "$WORK/escape-repo/.git" "$WORK/escape-repo/.your-turn"
printf '# secret\n' >"$WORK/outside/secret.md"
ln -s "$WORK/outside/secret.md" "$WORK/escape-repo/.your-turn/stop-rules.md"
out_escape="$(run_check "$WORK/good-cfg" "$WORK/escape-repo")"
check "リポジトリ外を指す .your-turn/stop-rules.md の symlink は無視する" \
  "$(grep -c '\.your-turn/stop-rules\.md' <<<"$out_escape")" "0"

mkdir -p "$WORK/inrepo-escape/.git" "$WORK/inrepo-escape/.your-turn"
printf '# readme\n' >"$WORK/inrepo-escape/README.md"
ln -s "../README.md" "$WORK/inrepo-escape/.your-turn/stop-rules.md"
out_inrepo_escape="$(run_check "$WORK/good-cfg" "$WORK/inrepo-escape")"
check "リポジトリ内でも .your-turn/ 外を指す stop-rules.md の symlink は無視する" \
  "$(grep -c '\.your-turn/stop-rules\.md' <<<"$out_inrepo_escape")" "0"

exit "$FAILED"
