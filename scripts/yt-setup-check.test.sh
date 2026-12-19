#!/bin/bash
#
# setup の自己点検スクリプト（self-check.sh）および前提条件正本突き合わせのテスト。
#   bash scripts/yt-setup-check.test.sh
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
YT="$DIR/yt.py"
ROOT="$(cd "$DIR/.." && pwd)"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export STOP_LOG_FILE="$WORK/stop-log.jsonl"  # フックが止めた記録を実際の置き場へ書かない
FAILED=0

check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

# ホストや CI ランナーの gh ログイン状態に依存しない決定的なモック gh を用意
mkdir -p "$WORK/mock-bin" "$WORK/plain-repo/.git"
cat >"$WORK/mock-bin/gh" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "auth" ] && [ "${2:-}" = "status" ]; then
  [ "${MOCK_GH_UNAUTH:-0}" = "1" ] && exit 1
  exit 0
fi
exit 0
EOF
chmod +x "$WORK/mock-bin/gh"

run_check() {
  local cfg_dir="$1"
  local proj_dir="${2:-$WORK/plain-repo}"
  local plug_root="${3:-$ROOT}"
  shift $(( $# >= 3 ? 3 : $# ))
  PATH="$WORK/mock-bin:$PATH" YOUR_TURN_CONFIG_DIR="$cfg_dir" CLAUDE_PLUGIN_ROOT="$plug_root" \
    python3 -B "$YT" setup check --project "$proj_dir" "$@" 2>&1
  echo "rc=$?"
}

# 1. 引数エラー
python3 -B "$YT" setup check --project >/dev/null 2>&1
check "--project の値抜けは rc=2 を返す" "$?" "2"
python3 -B "$YT" setup check --project= >/dev/null 2>&1
check "--project= の明示的空値は rc=2 を返す" "$?" "2"

out_missing_dir="$(run_check "$WORK/no-cfg" "missing-rel-dir" "$ROOT" --prereq-only)"
check "存在しない相対パス --project missing-rel-dir でもハングせず完了する" "$(tail -n 1 <<<"$out_missing_dir")" "rc=0"

# 2. 未セットアップ（通常モード・ファイル無し）は NG（rc=1）
out_missing="$(run_check "$WORK/no-cfg")"
check "未セットアップ（通常モード）では NG と rc=1 を返す" \
  "$(grep -c '^\[NG\]' <<<"$out_missing" | awk '{print ($1>=1)?"yes":"no"}')-$(tail -n 1 <<<"$out_missing")" "yes-rc=1"

# 3. 壊れた config.json・拡張トップレベルキー許容・requiredSkills 不正・空 profile.md・不正 boardUrl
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

mkdir -p "$WORK/ext-top"
printf '{"boardUrl":"","packs":{"github":true}}\n' >"$WORK/ext-top/config.json"
printf '# profile\n' >"$WORK/ext-top/profile.md"
out_exttop="$(run_check "$WORK/ext-top")"
check "packs 等の拡張トップレベルキー（bool 値）を許容する" \
  "$(tail -n 1 <<<"$out_exttop")" "rc=0"

mkdir -p "$WORK/bad-packs"
printf '{"boardUrl":"","packs":{"github":"yes"}}\n' >"$WORK/bad-packs/config.json"
printf '# profile\n' >"$WORK/bad-packs/profile.md"
out_badpacks="$(run_check "$WORK/bad-packs")"
check "packs に boolean 以外の値がある場合は NG として検出する" \
  "$(grep -c 'packs' <<<"$out_badpacks" | awk '{print ($1>=1)?"yes":"no"}')-$(tail -n 1 <<<"$out_badpacks")" "yes-rc=1"

mkdir -p "$WORK/gh-remote-repo" "$WORK/gh-off-cfg"
git -C "$WORK/gh-remote-repo" init -q --template=""
git -C "$WORK/gh-remote-repo" remote add origin https://github.com/acme/app.git
printf '{"boardUrl":""}\n' >"$WORK/gh-off-cfg/config.json"
printf '# profile\n- 課題の置き場: なし\n' >"$WORK/gh-off-cfg/profile.md"
out_gh_on_remote="$(MOCK_GH_UNAUTH=1 run_check "$WORK/gh-off-cfg" "$WORK/gh-remote-repo")"
check "GitHub origin かつ packs.github 既定では未認証 gh を NG・rc=1 にする" \
  "$(grep -c '^\[NG\].*(gh)' <<<"$out_gh_on_remote")-$(tail -n 1 <<<"$out_gh_on_remote")" "1-rc=1"
printf '{"boardUrl":"","packs":{"github":false}}\n' >"$WORK/gh-off-cfg/config.json"
mkdir -p "$WORK/probe-gh-bin"
cat >"$WORK/probe-gh-bin/gh" <<EOF
#!/bin/sh
echo "called" >"$WORK/gh-called"
exit 1
EOF
chmod +x "$WORK/probe-gh-bin/gh"
rm -f "$WORK/gh-called"
out_gh_off_remote="$(PATH="$WORK/probe-gh-bin:$PATH" YOUR_TURN_CONFIG_DIR="$WORK/gh-off-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --project "$WORK/gh-remote-repo" 2>&1; echo "rc=$?")"
check "packs.github=false 時は gh を一切呼ばず OK・rc=0 で検査を省略する" \
  "$([ ! -e "$WORK/gh-called" ] && echo uncalled || echo called)-$(grep -c '^\[NG\]' <<<"$out_gh_off_remote")-$(grep -c '^\[WARN\].*(gh)' <<<"$out_gh_off_remote")-$(grep -c 'packs\.github=false のため検査を省略' <<<"$out_gh_off_remote")-$(tail -n 1 <<<"$out_gh_off_remote")" "uncalled-0-0-1-rc=0"

# packs.github が有効（既定）なら git も必須（stop-check と PR・ブランチ操作が remote を確かめる）。git の無い PATH では NG を出す
mkdir -p "$WORK/nogit-bin"
ln -s "$(command -v python3)" "$WORK/nogit-bin/python3"
cp "$WORK/mock-bin/gh" "$WORK/nogit-bin/gh"
out_nogit="$(PATH="$WORK/nogit-bin" YOUR_TURN_CONFIG_DIR="$WORK/no-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "$(command -v python3)" -B "$YT" setup check --project "$WORK/plain-repo" --prereq-only 2>&1)"
out_git="$(run_check "$WORK/no-cfg" "$WORK/plain-repo" "$ROOT" --prereq-only)"
check "packs.github 有効時は git が無ければ NG、あれば OK を出す" \
  "$(grep -c '^\[NG\].*(git): 未導入' <<<"$out_nogit")|$(grep -c '^\[OK\].*(git)' <<<"$out_git")" "1|1"

mkdir -p "$WORK/bad-key"
printf '{"boardUrl":"","requiredSkills":{"unknown":["x"]}}\n' >"$WORK/bad-key/config.json"
printf '# profile\n- 課題の置き場: GitHub Issues\n' >"$WORK/bad-key/profile.md"
out_badkey="$(run_check "$WORK/bad-key")"
check "requiredSkills の不正カテゴリを NG として検出する" \
  "$(grep -c 'requiredSkills' <<<"$out_badkey" | awk '{print ($1>=1)?"yes":"no"}')-$(tail -n 1 <<<"$out_badkey")" "yes-rc=1"

mkdir -p "$WORK/empty-elem"
printf '{"boardUrl":"","requiredSkills":{"principles":[""]}}\n' >"$WORK/empty-elem/config.json"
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

# 4. 正常な設定（boardUrl あり・使わない連携は未導入でも要求されない）は全項目 OK で rc=0
mkdir -p "$WORK/good-cfg" "$WORK/no-pair-bin"
for base_cmd in bash sh dirname basename sed grep awk tr cat head wc sort find jq perl shasum python3 git; do
  real_p="$(command -v "$base_cmd" 2>/dev/null || true)"
  [ -n "$real_p" ] && ln -sf "$real_p" "$WORK/no-pair-bin/$base_cmd"
done
ln -sf "$WORK/mock-bin/gh" "$WORK/no-pair-bin/gh"

printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"}\n' >"$WORK/good-cfg/config.json"
cat >"$WORK/good-cfg/profile.md" <<'EOF'
# profile
- 課題の置き場: GitHub Issues
- 連絡ツール: なし
- 予定ツール: なし
- メモの置き場: なし
- 振り返りの置き場: なし
- 外部モデル（pair）: 使わない
- 会話の口調: 標準
EOF
out_good="$(PATH="$WORK/no-pair-bin" YOUR_TURN_CONFIG_DIR="$WORK/good-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --project "$WORK/plain-repo" --active-mcp none 2>&1; echo "rc=$?")"
check "正常設定（使わない MCP・外部 CLI が一切無い環境）でも使う連携のみ確認し NG 0・WARN 0・rc=0 になる" \
  "$(grep -c '^\[NG\]' <<<"$out_good")-$(grep -c '^\[WARN\]' <<<"$out_good")-$(tail -n 1 <<<"$out_good")" "0-0-rc=0"
check "正常設定でフック登録と単体実行 OK が出る" \
  "$(grep -c '^\[OK\][[:space:]]*フック登録と単体実行:' <<<"$out_good")" "1"
check "正常設定の出力に Codex・Antigravity 単体でのフック不在と実行時 fail-open 範囲外が明示される" \
  "$(grep -c 'Codex・Antigravity' <<<"$out_good")-$(grep -c 'fail-open' <<<"$out_good")" "1-1"

# 4b. packs.pair の優先規則（明示時は profile.md より優先）
mkdir -p "$WORK/pair-pack-on" "$WORK/pair-pack-off"
printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001","packs":{"pair":true}}\n' >"$WORK/pair-pack-on/config.json"
printf '# profile\n- 課題の置き場: GitHub Issues\n' >"$WORK/pair-pack-on/profile.md"
out_pair_on="$(PATH="$WORK/no-pair-bin" YOUR_TURN_CONFIG_DIR="$WORK/pair-pack-on" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --project "$WORK/plain-repo" --active-mcp none 2>&1; echo "rc=$?")"
check "packs.pair=true なら profile.md 未記載でも pair CLI 不足を NG・rc=1 にし packs.pair=false への案内を出す" \
  "$(grep -c '^\[NG\].*pair' <<<"$out_pair_on")-$(grep -c 'packs\.pair を false' <<<"$out_pair_on")-$(tail -n 1 <<<"$out_pair_on")" "1-1-rc=1"

printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001","packs":{"pair":false}}\n' >"$WORK/pair-pack-off/config.json"
printf '# profile\n- 課題の置き場: GitHub Issues\n- 外部モデル（pair）: 使う\n' >"$WORK/pair-pack-off/profile.md"
out_pair_off="$(PATH="$WORK/no-pair-bin" YOUR_TURN_CONFIG_DIR="$WORK/pair-pack-off" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --project "$WORK/plain-repo" --active-mcp none 2>&1; echo "rc=$?")"
check "packs.pair=false なら profile.md に使うが残っていても pair CLI を要求せず rc=0 にする" \
  "$(grep -c '^\[NG\]' <<<"$out_pair_off")-$(grep -c 'pair CLI' <<<"$out_pair_off")-$(tail -n 1 <<<"$out_pair_off")" "0-0-rc=0"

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

# 6. Agent Skills 単体導入（.claude-plugin 無し）は WARN・rc=0、壊れた Plugin は NG・rc=1
mkdir -p "$WORK/standalone-root/skills/setup"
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

mkdir -p "$WORK/empty-hooks/.claude-plugin" "$WORK/empty-hooks/hooks" "$WORK/empty-hooks/scripts"
printf '{"name":"your-turn"}\n' >"$WORK/empty-hooks/.claude-plugin/plugin.json"
printf '{"hooks":{}}\n' >"$WORK/empty-hooks/hooks/hooks.json"
cp "$ROOT/scripts/yt.py" "$WORK/empty-hooks/scripts/yt.py"
cp -R "$ROOT/scripts/yt" "$WORK/empty-hooks/scripts/yt"
out_empty_hooks="$(run_check "$WORK/good-cfg" "$WORK/plain-repo" "$WORK/empty-hooks")"
check "hooks.json の登録が空（{}）なら NG・rc=1 にする" \
  "$(grep -c '^\[NG\].*hooks\.json の登録内容が不正' <<<"$out_empty_hooks")-$(tail -n 1 <<<"$out_empty_hooks")" "1-rc=1"

mkdir -p "$WORK/partial-hooks/.claude-plugin" "$WORK/partial-hooks/hooks" "$WORK/partial-hooks/scripts"
printf '{"name":"your-turn"}\n' >"$WORK/partial-hooks/.claude-plugin/plugin.json"
jq 'del(.hooks.PostToolUse[] | select(.matcher == "Bash"))' "$ROOT/hooks/hooks.json" >"$WORK/partial-hooks/hooks/hooks.json"
cp "$ROOT/scripts/yt.py" "$WORK/partial-hooks/scripts/yt.py"
cp -R "$ROOT/scripts/yt" "$WORK/partial-hooks/scripts/yt"
out_partial_hooks="$(run_check "$WORK/good-cfg" "$WORK/plain-repo" "$WORK/partial-hooks")"
check "hooks.json から PostToolUse Bash マッチャが欠落していれば NG・rc=1 にする" \
  "$(grep -c '^\[NG\].*hooks\.json の登録内容が不正' <<<"$out_partial_hooks")-$(tail -n 1 <<<"$out_partial_hooks")" "1-rc=1"

mkdir -p "$WORK/badcmd-hooks/.claude-plugin" "$WORK/badcmd-hooks/hooks" "$WORK/badcmd-hooks/scripts"
printf '{"name":"your-turn"}\n' >"$WORK/badcmd-hooks/.claude-plugin/plugin.json"
sed 's/" hook board-guard"/" board-guard"/' "$ROOT/hooks/hooks.json" >"$WORK/badcmd-hooks/hooks/hooks.json"
cp "$ROOT/scripts/yt.py" "$WORK/badcmd-hooks/scripts/yt.py"
cp -R "$ROOT/scripts/yt" "$WORK/badcmd-hooks/scripts/yt"
out_badcmd_hooks="$(run_check "$WORK/good-cfg" "$WORK/plain-repo" "$WORK/badcmd-hooks")"
check "hooks.json のコマンドから hook サブコマンドが欠落していれば NG・rc=1 にする" \
  "$(grep -c '^\[NG\].*hooks\.json の登録内容が不正' <<<"$out_badcmd_hooks")-$(tail -n 1 <<<"$out_badcmd_hooks")" "1-rc=1"

sed 's/"python3 -B /"python33 -B /' "$ROOT/hooks/hooks.json" >"$WORK/badcmd-hooks/hooks/hooks.json"
out_badbin_hooks="$(run_check "$WORK/good-cfg" "$WORK/plain-repo" "$WORK/badcmd-hooks")"
check "hooks.json の起動コマンドが不正（python33）なら NG・rc=1 にする" \
  "$(grep -c '^\[NG\].*hooks\.json の登録内容が不正' <<<"$out_badbin_hooks")-$(tail -n 1 <<<"$out_badbin_hooks")" "1-rc=1"

# 8. --prereq-only（setup 初期段階: config.json / profile.md 未作成でも前提条件だけを機械確認）
out_prereq_ok="$(run_check "$WORK/no-cfg" "$WORK/plain-repo" "$ROOT" --prereq-only)"
check "--prereq-only は未セットアップでも必須ツール（python3・git）・gh 認証が揃っていれば NG 0・rc=0 を返す" \
  "$(grep -c '^\[NG\]' <<<"$out_prereq_ok")-$(grep -c '必須コマンド' <<<"$out_prereq_ok")-$(grep -c 'gh auth status' <<<"$out_prereq_ok")-$(tail -n 1 <<<"$out_prereq_ok")" "0-2-1-rc=0"

# 9. 必須コマンド欠落（python3 が PATH に無い）・gh 未導入・gh 未ログイン時の「何が・なぜ・直し方（承認後実行可 vs 本人操作・完了待ち）」
PY_BIN="$(command -v python3)"
mkdir -p "$WORK/no-python-bin" "$WORK/no-gh-bin"
for c in "$WORK/no-pair-bin"/*; do
  bn="$(basename "$c")"
  [ "$bn" != "python3" ] && ln -sf "$c" "$WORK/no-python-bin/$bn"
  [ "$bn" != "gh" ] && ln -sf "$c" "$WORK/no-gh-bin/$bn"
done
out_no_py="$(PATH="$WORK/no-python-bin" YOUR_TURN_CONFIG_DIR="$WORK/no-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "$PY_BIN" -B "$YT" setup check --prereq-only --project "$WORK/plain-repo" 2>&1; echo "rc=$?")"
check "python3 欠落時に何が・なぜ必要かと導入コマンド・[承認後実行可] を出して rc=1 にする" \
  "$(grep -c '^\[NG\].*python3' <<<"$out_no_py")-$(grep -c '承認後実行可' <<<"$out_no_py")-$(grep -c 'install' <<<"$out_no_py" | awk '{print ($1>=1)?"yes":"no"}')-$(tail -n 1 <<<"$out_no_py")" "1-1-yes-rc=1"

out_no_gh="$(PATH="$WORK/no-gh-bin" YOUR_TURN_CONFIG_DIR="$WORK/no-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --prereq-only --project "$WORK/plain-repo" 2>&1; echo "rc=$?")"
check "gh 未導入時に導入コマンド [承認後実行可] とログイン [本人操作・完了待ち] の両方を案内して rc=1 にする" \
  "$(grep -c '^\[NG\].*(gh)' <<<"$out_no_gh")-$(grep -c '承認後実行可' <<<"$out_no_gh")-$(grep -c '本人操作・完了待ち' <<<"$out_no_gh")-$(grep -c 'gh auth login' <<<"$out_no_gh")-$(tail -n 1 <<<"$out_no_gh")" "1-1-1-1-rc=1"

out_unauth_gh="$(MOCK_GH_UNAUTH=1 run_check "$WORK/good-cfg" "$WORK/plain-repo" "$ROOT")"
check "gh 導入済み・未ログイン時に [本人操作・完了待ち] gh auth login を案内し自動実行可能とは書かず rc=1 にする" \
  "$(grep -c '^\[NG\].*未ログイン' <<<"$out_unauth_gh")-$(grep -c '本人操作・完了待ち' <<<"$out_unauth_gh")-$(grep -c '承認後実行可.*gh auth login' <<<"$out_unauth_gh")-$(tail -n 1 <<<"$out_unauth_gh")" "1-1-0-rc=1"

# 10. 使う連携ごとの確認（選択した MCP・pair CLI・ローカル置き場のみ検査し、未使用連携は検査しない）
mkdir -p "$WORK/conn-cfg"
printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"}\n' >"$WORK/conn-cfg/config.json"
cat >"$WORK/conn-cfg/profile.md" <<EOF
# profile
- 課題の置き場: Linear
- 連絡ツール: Slack
- 予定ツール: Google Calendar
- メモの置き場: $WORK/missing-notes
- 振り返りの置き場: なし
- 外部モデル（pair）: 使う
EOF

out_conn_missing="$(PATH="$WORK/no-pair-bin" YOUR_TURN_CONFIG_DIR="$WORK/conn-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --project "$WORK/plain-repo" --active-mcp none 2>&1; echo "rc=$?")"
check "使う連携（Linear・Slack・Google Calendar・pair・メモ置き場）の不足だけを検出し未使用連携（Chatwork・Jira・Outlook 等）は要求しない" \
  "$(grep -c '^\[NG\].*Linear' <<<"$out_conn_missing")-$(grep -c '^\[NG\].*Slack' <<<"$out_conn_missing")-$(grep -c '^\[NG\].*Google Calendar' <<<"$out_conn_missing")-$(grep -c '^\[NG\].*pair' <<<"$out_conn_missing")-$(grep -c '^\[WARN\].*メモの置き場.*mkdir -p' <<<"$out_conn_missing")-$(grep -cE 'Chatwork|Jira|Notion|Discord|Teams|Outlook' <<<"$out_conn_missing")-$(tail -n 1 <<<"$out_conn_missing")" \
  "1-1-1-1-1-0-rc=1"

mkdir -p "$WORK/missing-notes"
printf '#!/bin/sh\nexit 0\n' >"$WORK/no-pair-bin/codex"
chmod +x "$WORK/no-pair-bin/codex"
out_conn_ok="$(PATH="$WORK/no-pair-bin" YOUR_TURN_CONFIG_DIR="$WORK/conn-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --project "$WORK/plain-repo" --active-mcp "claude_ai_Linear,claude_ai_Slack,claude_ai_Google_Calendar" 2>&1; echo "rc=$?")"
check "使う連携がすべて接続・導入済みになれば全項目 OK・rc=0 になる" \
  "$(grep -c '^\[NG\]' <<<"$out_conn_ok")-$(grep -c '^\[WARN\]' <<<"$out_conn_ok")-$(grep -c '^\[OK\].*Linear' <<<"$out_conn_ok")-$(grep -c '^\[OK\].*Slack' <<<"$out_conn_ok")-$(grep -c '^\[OK\].*Google Calendar' <<<"$out_conn_ok")-$(grep -c '^\[OK\].*pair' <<<"$out_conn_ok")-$(tail -n 1 <<<"$out_conn_ok")" \
  "0-0-1-1-1-1-rc=0"

# 10b. 実運用の profile.md 表記（バッククォート＋括弧補足、日本語助詞直結、pair の OR 判定、outlook_calendar と Google Calendar の非混同、非 GitHub 構成での --prereq-only 一貫性）
mkdir -p "$WORK/real-style-cfg" "$WORK/notes-a"
printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"}\n' >"$WORK/real-style-cfg/config.json"
cat >"$WORK/real-style-cfg/profile.md" <<EOF
# profile
- 課題の置き場: Linearのみ（業務）
- 連絡ツール: SlackとChatwork
- 予定ツール: Google Calendar（今日の予定）
- メモの置き場: \`$WORK/notes-a\`（業務）、\`$WORK/notes-b\`（個人）
- 振り返りの置き場: \`$WORK/retro-dir\`（対応表は \`$WORK/rules.md\`）
- 外部モデル（pair）: 使う（Codex / Gemini 等。\`agy\` の許可 JSON は \`$WORK/agy.json\`）
EOF

out_real_style="$(MOCK_GH_UNAUTH=1 PATH="$WORK/no-pair-bin" YOUR_TURN_CONFIG_DIR="$WORK/real-style-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --prereq-only --project "$WORK/plain-repo" --active-mcp "linear,slack,chatwork,outlook_calendar" 2>&1; echo "rc=$?")"
check "括弧補足付きパス・日本語助詞直結・pair OR 判定・outlook_calendar 非混同・非 GitHub での gh WARN が正確に動く" \
  "$(grep -c '^\[OK\].*Linear' <<<"$out_real_style")-$(grep -c '^\[OK\].*Slack' <<<"$out_real_style")-$(grep -c '^\[OK\].*Chatwork' <<<"$out_real_style")-$(grep -c '^\[NG\].*Google Calendar' <<<"$out_real_style")-$(grep -c '^\[OK\].*pair' <<<"$out_real_style")-$(grep -c '^\[OK\].*notes-a）$' <<<"$out_real_style")-$(grep -c '^\[WARN\].*notes-b）' <<<"$out_real_style")-$(grep -c 'rules\.md' <<<"$out_real_style")-$(grep -c '^\[WARN\].*(gh)' <<<"$out_real_style")-$(tail -n 1 <<<"$out_real_style")" \
  "1-1-1-1-1-1-1-0-1-rc=1"

# 10c. 空白入り MCP 名・境界誤一致防止・非ローカル先（GitHub Issues / Jira / URL）除外と相対・空白入りパス保持
mkdir -p "$WORK/mixed-notes-cfg" "$WORK/plain-repo/docs/issues" "$WORK/plain-repo/docs/open issues" "$WORK/plain-repo/docs/My GitHub Notes" "$WORK/plain-repo/notes/日本語/issues" "$WORK/plain-repo/notes/team" "$WORK/plain-repo/design,notes" "$WORK/plain-repo/Research and Development" "$WORK/plain-repo/__YT_TOK_42__"
printf '{}\n' >"$WORK/empty-settings.json"
printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"}\n' >"$WORK/mixed-notes-cfg/config.json"
cat >"$WORK/mixed-notes-cfg/profile.md" <<EOF
# profile
- 課題の置き場: Linear、GitHub Issues
- 連絡ツール: Slack
- 予定ツール: Google Calendar
- メモの置き場: \`$WORK/notes-a\`（業務）、\`owner/repo\` の GitHub Issues（個人）、\`https://github.com/org/repo/issues\`、HTTPS://example.org/a?b=1,c=2
- 振り返りの置き場: なし
- 外部モデル（pair）: 使う（codex）
EOF

out_mixed_ok="$(YOUR_TURN_CLAUDE_SETTINGS="$WORK/empty-settings.json" PATH="$WORK/no-pair-bin" YOUR_TURN_CONFIG_DIR="$WORK/mixed-notes-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --project "$WORK/plain-repo" --active-mcp "claude.ai Linear,claude.ai Slack,claude.ai Google Calendar" 2>&1; echo "rc=$?")"
check "claude.ai Google Calendar 等の空白入り MCP 名を OK 判定し、メモ置き場の owner/repo GitHub Issues や大小文字・カンマ入り URL を除外する" \
  "$(grep -c '^\[OK\].*Linear' <<<"$out_mixed_ok")-$(grep -c '^\[OK\].*Slack' <<<"$out_mixed_ok")-$(grep -c '^\[OK\].*Google Calendar' <<<"$out_mixed_ok")-$(grep -c '^\[OK\].*notes-a' <<<"$out_mixed_ok")-$(grep -cE 'owner/repo|github\.com|example\.org|c=2' <<<"$out_mixed_ok")-$(grep -c '^\[NG\]' <<<"$out_mixed_ok")-$(grep -c '^\[WARN\]' <<<"$out_mixed_ok")-$(tail -n 1 <<<"$out_mixed_ok")" \
  "1-1-1-1-0-0-0-rc=0"

cat >"$WORK/mixed-notes-cfg/profile.md" <<EOF
# profile
- メモの置き場: \`$WORK/github-notes\` と \`owner/repo\` の GitHub Issues
EOF
out_mixed_local="$(YOUR_TURN_CLAUDE_SETTINGS="$WORK/empty-settings.json" PATH="$WORK/no-pair-bin" YOUR_TURN_CONFIG_DIR="$WORK/mixed-notes-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --project "$WORK/plain-repo" 2>&1; echo "rc=$?")"
check "GitHub を含む節でも明示的なローカルパス（github-notes）は引き続き検証しつつ owner/repo だけを除外する" \
  "$(grep -c '^\[WARN\].*github-notes' <<<"$out_mixed_local")-$(grep -c 'owner/repo' <<<"$out_mixed_local")-$(tail -n 1 <<<"$out_mixed_local")" \
  "1-0-rc=0"

cat >"$WORK/mixed-notes-cfg/profile.md" <<EOF
# profile
- メモの置き場: docs/issues、docs/open issues、docs/My GitHub Notes、notes/日本語/issues、\`notes/team\` と \`org/tracker-a\` の GitHub Issues、\`org/tracker-b\`（GitHub Issues）、\`org/tracker-c\` のJiraに保存、\`org/tracker-d\` の \`GitHub Issues\`、https://example.org/a, \`./design,notes\`、$WORK/plain-repo/Research and Development、$WORK/plain-repo/__YT_TOK_42__
EOF
out_rel_edge="$(cd "$WORK/plain-repo" && YOUR_TURN_CLAUDE_SETTINGS="$WORK/empty-settings.json" PATH="$WORK/no-pair-bin" YOUR_TURN_CONFIG_DIR="$WORK/mixed-notes-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --project "$WORK/plain-repo" 2>&1; echo "rc=$?")"
check "素の docs/issues（空白・GitHub Notes・日本語入り含む）・空白/カンマ/YT_TOK入りパス・URL後続パスを落としつつ括弧書き・引用付きトラッカーを除外する" \
  "$(grep -c '^\[OK\].*docs/issues）$' <<<"$out_rel_edge")-$(grep -c '^\[OK\].*docs/open issues）$' <<<"$out_rel_edge")-$(grep -c '^\[OK\].*docs/My GitHub Notes）$' <<<"$out_rel_edge")-$(grep -c '^\[OK\].*notes/日本語/issues）$' <<<"$out_rel_edge")-$(grep -c '^\[OK\].*notes/team）$' <<<"$out_rel_edge")-$(grep -c '^\[OK\].*\./design,notes）$' <<<"$out_rel_edge")-$(grep -c '^\[OK\].*Research and Development）$' <<<"$out_rel_edge")-$(grep -c '^\[OK\].*__YT_TOK_42__）$' <<<"$out_rel_edge")-$(grep -cE 'tracker-|GitHub Issues|example\.org' <<<"$out_rel_edge")-$(grep -c '^\[WARN\]' <<<"$out_rel_edge")-$(tail -n 1 <<<"$out_rel_edge")" \
  "1-1-1-1-1-1-1-1-0-0-rc=0"

cat >"$WORK/mixed-notes-cfg/profile.md" <<EOF
# profile
- 課題の置き場: Linear
- 連絡ツール: Teams
- 予定ツール: Google Calendar
EOF
out_mcp_neg="$(YOUR_TURN_CLAUDE_SETTINGS="$WORK/empty-settings.json" PATH="$WORK/no-pair-bin" YOUR_TURN_CONFIG_DIR="$WORK/mixed-notes-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --project "$WORK/plain-repo" --active-mcp "Nonlinear,nonGoogle Calendar,Microsoft 365 Outlook,M365 Outlook" 2>&1; echo "rc=$?")"
check "MCP 名の部分一致誤爆（Nonlinear・nonGoogle Calendar・Microsoft 365 Outlook / M365 Outlook による Teams 誤認定）を防いで NG にする" \
  "$(grep -c '^\[NG\].*Linear' <<<"$out_mcp_neg")-$(grep -c '^\[NG\].*Teams' <<<"$out_mcp_neg")-$(grep -c '^\[NG\].*Google Calendar' <<<"$out_mcp_neg")-$(tail -n 1 <<<"$out_mcp_neg")" \
  "1-1-1-rc=1"

# 11. 正本（scripts/yt/setup_check.py の PREREQ_* 宣言）と docs/configuration.md・setup/SKILL.md・help/SKILL.md の双方向突き合わせ
prereq_sync_check="$(python3 - "$ROOT" <<'PY'
import ast, os, re, sys

root = sys.argv[1]
errs = []

sc_path = os.path.join(root, "scripts", "yt", "setup_check.py")
sc_txt = open(sc_path, encoding="utf-8").read()
tree = ast.parse(sc_txt, filename=sc_path)

consts = {}
for node in tree.body:
    if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
        try:
            consts[node.targets[0].id] = ast.literal_eval(node.value)
        except Exception:
            pass

def extract_var(name: str):
    if name not in consts:
        errs.append(f"setup_check.py:missing-{name}")
        return set()
    return set(consts[name])

req_cmds = extract_var("PREREQ_REQUIRED_CMDS")
req_auth = extract_var("PREREQ_REQUIRED_AUTH_CMDS")
req_gh_cmds = extract_var("PREREQ_GITHUB_CMDS")
mcp_conns = extract_var("PREREQ_MCP_CONNECTORS")
pair_clis = extract_var("PREREQ_PAIR_CLIS")
local_scopes_ja = extract_var("PREREQ_LOCAL_SCOPES_JA")

# setup_check.py 内部の MCP_DEFS 実装リストとも完全一致することを検証
mcp_impl = {entry[0] for entry in consts.get("MCP_DEFS", [])}
if mcp_impl != mcp_conns:
    errs.append(f"setup_check.py:MCP_DEFS-drift({sorted(mcp_impl ^ mcp_conns)})")

canonical_ja = req_cmds | req_auth | req_gh_cmds | mcp_conns | pair_clis | local_scopes_ja

def parse_prereq_section(doc_path: str, start_h3: str, end_h3: str):
    txt = open(doc_path, encoding="utf-8").read()
    m = re.search(rf"^### {re.escape(start_h3)}\n(.*?)\n^### {re.escape(end_h3)}\b", txt, flags=re.M | re.S)
    if not m:
        return None, ""
    sec = m.group(1)
    # 抽出対象: 文書中のバッククォート要素から設定ファイル名（profile.md / ~/.claude/settings.json / permissions.deny / gh auth login 等）を除いた前提識別子集合
    ignored = {"profile.md", "~/.claude/settings.json", "permissions.deny", "gh auth login", "外部モデル（pair）", "使う", "なし", "none"}
    tokens = {t for t in re.findall(r"\x60([^\x60]+)\x60", sec) if t not in ignored}
    return tokens, sec

ja_tokens, ja_sec = parse_prereq_section(
    os.path.join(root, "docs", "configuration.md"), "前提環境", "作られるもの"
)

if ja_tokens is None:
    errs.append("docs/configuration.md:missing-section")
elif ja_tokens != canonical_ja:
    only_code = sorted(canonical_ja - ja_tokens)
    only_doc = sorted(ja_tokens - canonical_ja)
    errs.append(f"docs/configuration.md:mismatch(only_code={only_code},only_doc={only_doc})")

if "gh auth login" not in ja_sec:
    errs.append("docs/configuration:missing-gh-auth-login")

# 変異検証: 文書に未登録ツール `curl` が足された場合や `Slack` が消えた場合に不一致として検出できること
if ja_tokens is not None:
    assert (ja_tokens | {"curl"}) != canonical_ja
    assert (ja_tokens - {"Slack"}) != canonical_ja

setup_txt = open(os.path.join(root, "skills", "setup", "SKILL.md"), encoding="utf-8").read()
if not ("--prereq-only" in setup_txt and "本人" in setup_txt and "解決する" in setup_txt and "前提条件の確認結果の要約" in setup_txt):
    errs.append("setup/SKILL.md:missing-prereq-flow")

help_txt = open(os.path.join(root, "skills", "help", "SKILL.md"), encoding="utf-8").read()
if not ("--prereq-only" in help_txt and "前提条件" in help_txt and "Prerequisites" in help_txt):
    errs.append("help/SKILL.md:missing-prereq-status")

print(",".join(errs) if errs else "ok")
PY
)"
check "self-check.sh の確認対象一覧と docs/configuration.md・setup・help の記述が双方向で一致している" "$prereq_sync_check" "ok"

# Issue#144: 別プロジェクト限定 MCP は現在プロジェクトで OK にしない／PreToolUse の onFailure: block 欠落を NG にする
mkdir -p "$WORK/proj-a" "$WORK/proj-b" "$WORK/mcp-scope-cfg"
printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"}\n' >"$WORK/mcp-scope-cfg/config.json"
printf '# profile\n- 課題の置き場: Linear\n' >"$WORK/mcp-scope-cfg/profile.md"
cat >"$WORK/scoped-claude.json" <<EOF
{
  "projects": {
    "$WORK/proj-b": { "mcpServers": { "linear": { "command": "linear-mcp" } } }
  }
}
EOF
out_other_proj="$(YOUR_TURN_MCP_CONFIG="$WORK/scoped-claude.json" YOUR_TURN_CONFIG_DIR="$WORK/mcp-scope-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" PATH="$WORK/bin:$PATH" python3 -B "$YT" setup check --project "$WORK/proj-a" 2>&1; echo "rc=$?")"
out_same_proj="$(YOUR_TURN_MCP_CONFIG="$WORK/scoped-claude.json" YOUR_TURN_CONFIG_DIR="$WORK/mcp-scope-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" PATH="$WORK/bin:$PATH" python3 -B "$YT" setup check --project "$WORK/proj-b" 2>&1; echo "rc=$?")"
check "Issue#144: 別プロジェクト限定 MCP は現在プロジェクトで WARN（OK にしない）、同一プロジェクトなら OK" \
  "$(grep -c '^\[WARN\].*Linear' <<<"$out_other_proj")-$(grep -c '^\[OK\].*Linear' <<<"$out_other_proj")-$(grep -c '^\[OK\].*Linear' <<<"$out_same_proj")" \
  "1-0-1"

mkdir -p "$WORK/bad-onfailure-plugin/.claude-plugin" "$WORK/bad-onfailure-plugin/hooks" "$WORK/bad-onfailure-plugin/scripts"
cp "$ROOT/.claude-plugin/plugin.json" "$WORK/bad-onfailure-plugin/.claude-plugin/plugin.json"
cp "$ROOT/scripts/yt.py" "$WORK/bad-onfailure-plugin/scripts/yt.py"
python3 -B - "$ROOT/hooks/hooks.json" "$WORK/bad-onfailure-plugin/hooks/hooks.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for ent in data["hooks"]["PreToolUse"]:
    for h in ent.get("hooks", []):
        h.pop("onFailure", None)
json.dump(data, open(sys.argv[2], "w", encoding="utf-8"), indent=2)
PY
out_no_onf="$(run_check "$WORK/good-cfg" "$WORK/plain-repo" "$WORK/bad-onfailure-plugin")"
check "Issue#144: hooks.json の PreToolUse で onFailure: block が欠落していれば NG・rc=1 にする" \
  "$(grep -c '^\[NG\].*hooks.json' <<<"$out_no_onf")-$(tail -n 1 <<<"$out_no_onf")" "1-rc=1"

# v5.0.0: evidenceUrlPrefixes（および旧 approvalEvidenceUrlPrefixes）のスキーマ検証と廃止キー警告
mkdir -p "$WORK/v500-good-cfg" "$WORK/v500-bad-ev-str" "$WORK/v500-bad-ev-http"
cp "$WORK/good-cfg/profile.md" "$WORK/v500-good-cfg/profile.md"
cp "$WORK/good-cfg/profile.md" "$WORK/v500-bad-ev-str/profile.md"
cp "$WORK/good-cfg/profile.md" "$WORK/v500-bad-ev-http/profile.md"
cat >"$WORK/v500-good-cfg/config.json" <<'EOF'
{
  "boardUrl": "https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001",
  "evidenceUrlPrefixes": ["https://chat.example.com/archives/C01/p"]
}
EOF
cat >"$WORK/v500-bad-ev-str/config.json" <<'EOF'
{
  "boardUrl": "https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001",
  "evidenceUrlPrefixes": "https://chat.example.com/archives/C01/p"
}
EOF
cat >"$WORK/v500-bad-ev-http/config.json" <<'EOF'
{
  "boardUrl": "https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001",
  "approvalEvidenceUrlPrefixes": ["http://insecure.example.com/"]
}
EOF
out_v500_good="$(run_check "$WORK/v500-good-cfg" "$WORK/plain-repo" "$ROOT")"
out_v500_bad_str="$(run_check "$WORK/v500-bad-ev-str" "$WORK/plain-repo" "$ROOT")"
out_v500_bad_http="$(run_check "$WORK/v500-bad-ev-http" "$WORK/plain-repo" "$ROOT")"
check "v5.0.0: evidenceUrlPrefixes の正常設定は rc=0、文字列単独指定や旧キーの http:// 指定は NG・rc=1 になる" \
  "$(tail -n 1 <<<"$out_v500_good")|$(grep -c '^\[NG\].*evidenceUrlPrefixes' <<<"$out_v500_bad_str")|$(tail -n 1 <<<"$out_v500_bad_str")|$(grep -c '^\[NG\].*approvalEvidenceUrlPrefixes' <<<"$out_v500_bad_http")|$(tail -n 1 <<<"$out_v500_bad_http")" \
  "rc=0|1|rc=1|1|rc=1"

mkdir -p "$WORK/v504-empty-pair"
cp "$WORK/good-cfg/profile.md" "$WORK/v504-empty-pair/profile.md"
printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001","requiredSkills":{"pair":[]}}\n' >"$WORK/v504-empty-pair/config.json"
out_v504_ep="$(run_check "$WORK/v504-empty-pair" "$WORK/plain-repo" "$ROOT")"
check "v5.0.4: requiredSkills の空配列（pair: []）を NG・rc=1 として検出する" \
  "$(grep -c '^\[NG\].*requiredSkills' <<<"$out_v504_ep")|$(tail -n 1 <<<"$out_v504_ep")" "1|rc=1"

exit "$FAILED"
