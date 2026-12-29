#!/bin/bash
#
# setup の自己点検（前提のコマンド・設定ファイル・ボード URL）と、前提条件の正本突き合わせのテスト。
#   bash tests/yt-setup-check.test.sh
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
YT="$ROOT/scripts/yt.py"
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

mkdir -p "$WORK/plain-repo"

run_check() {
  local cfg_dir="$1"
  local proj_dir="${2:-$WORK/plain-repo}"
  local plug_root="${3:-$ROOT}"
  shift $(( $# >= 3 ? 3 : $# ))
  YOUR_TURN_CONFIG_DIR="$cfg_dir" CLAUDE_PLUGIN_ROOT="$plug_root" \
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

# 3. 壊れた config.json・拡張トップレベルキー許容・廃止キーの警告・空 profile.md・不正 boardUrl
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
check "複数 JSON 値（{} {}）の config.json では NG・rc=1 を返す" \
  "$(grep -c 'JSON 構文が不正' <<<"$out_multi")-$(tail -n 1 <<<"$out_multi")" "1-rc=1"

mkdir -p "$WORK/removed-keys"
printf '{"boardUrl":"","requiredSkills":{"principles":["x"]},"decidePairReview":"all","packs":{"github":true,"pair":true}}\n' >"$WORK/removed-keys/config.json"
printf '# profile\n- 課題の置き場: なし\n' >"$WORK/removed-keys/profile.md"
out_removed="$(run_check "$WORK/removed-keys")"
check "廃止したキー（requiredSkills・decidePairReview・packs）が残っていても NG にせず、WARN 1 行で知らせる" \
  "$(grep -c '^\[WARN\].*廃止されたキー.*requiredSkills.*decidePairReview.*packs' <<<"$out_removed")-$(grep -c '^\[NG\]' <<<"$out_removed")-$(tail -n 1 <<<"$out_removed")" "1-0-rc=0"

mkdir -p "$WORK/legacy-prof"
printf '{"boardUrl":"","maxWorkSessions":3}\n' >"$WORK/legacy-prof/config.json"
printf '# profile\n## 集める所\n- 課題の置き場: なし\n\n## 優先する規則\n- 委任の強さ: 最小委任\n' >"$WORK/legacy-prof/profile.md"
out_legacy="$(run_check "$WORK/legacy-prof")"
check "profile.md に読まなくなった「優先する規則」の節が残っていれば、NG にせず WARN で書き直しを促す" \
  "$(grep -c '^\[WARN\].*読まなくなった書き方が残っている（`## 優先する規則`、`- 委任の強さ:`）.*`## 止まる所`.*maxWorkSessions' <<<"$out_legacy")-$(grep -c '^\[NG\]' <<<"$out_legacy")-$(tail -n 1 <<<"$out_legacy")" "1-0-rc=0"
for bad_mws in '0' '"3"' 'true' '2.5'; do
  mkdir -p "$WORK/bad-mws"
  printf '{"boardUrl":"","maxWorkSessions":%s}\n' "$bad_mws" >"$WORK/bad-mws/config.json"
  printf '# profile\n- 課題の置き場: なし\n' >"$WORK/bad-mws/profile.md"
  out_mws="$(run_check "$WORK/bad-mws")"
  check "config.json の maxWorkSessions が 1 以上の整数でなければ NG（$bad_mws）" \
    "$(grep -c '^\[NG\].*maxWorkSessions は 1 以上の整数' <<<"$out_mws")-$(tail -n 1 <<<"$out_mws")" "1-rc=1"
done

mkdir -p "$WORK/store-cfg"
printf '{"boardUrl":"http://127.0.0.1:8787/","boardStore":"~/.your-turn/board"}\n' >"$WORK/store-cfg/config.json"
printf '# profile\n- 課題の置き場: なし\n' >"$WORK/store-cfg/profile.md"
out_store="$(run_check "$WORK/store-cfg")"
check "boardStore があれば、手元の正本として OK を出し、board serve の URL（http）を NG にしない" \
  "$(grep -c '^\[OK\].*ボードの正本（手元）.*/\.your-turn/board' <<<"$out_store")-$(grep -c '^\[NG\]' <<<"$out_store")-$(tail -n 1 <<<"$out_store")" "1-0-rc=0"
for bad_store in '""' '3' 'null'; do
  printf '{"boardUrl":"","boardStore":%s}\n' "$bad_store" >"$WORK/store-cfg/config.json"
  out_bad_store="$(run_check "$WORK/store-cfg")"
  check "config.json の boardStore がフォルダのパスの文字列でなければ NG（$bad_store）" \
    "$(grep -c '^\[NG\].*boardStore は' <<<"$out_bad_store")-$(tail -n 1 <<<"$out_bad_store")" "1-rc=1"
done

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

# 4. 正常な設定（boardUrl あり）は、最小限のコマンド（python3 のみ）しか無い PATH でも全項目 OK で rc=0
mkdir -p "$WORK/good-cfg" "$WORK/min-bin"
for base_cmd in bash sh dirname basename sed grep awk tr cat head wc sort find jq perl shasum python3; do
  real_p="$(command -v "$base_cmd" 2>/dev/null || true)"
  [ -n "$real_p" ] && ln -sf "$real_p" "$WORK/min-bin/$base_cmd"
done

printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"}\n' >"$WORK/good-cfg/config.json"
cat >"$WORK/good-cfg/profile.md" <<'EOF'
# profile
- 課題の置き場: GitHub Issues
- 連絡ツール: なし
- 予定ツール: なし
- メモの置き場: なし
- 振り返りの置き場: なし
EOF
out_good="$(PATH="$WORK/min-bin" YOUR_TURN_CONFIG_DIR="$WORK/good-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" setup check --project "$WORK/plain-repo" 2>&1; echo "rc=$?")"
check "正常設定は NG 0・WARN 0・rc=0 になる" \
  "$(grep -c '^\[NG\]' <<<"$out_good")-$(grep -c '^\[WARN\]' <<<"$out_good")-$(tail -n 1 <<<"$out_good")" "0-0-rc=0"
check "自己点検は使う連携（MCP・フォルダ）とフック登録を確かめない" \
  "$(grep -cE 'フック登録|MCP|メモの置き場|単体導入' <<<"$out_good")" "0"
out_unknown_opt="$(run_check "$WORK/good-cfg" "$WORK/plain-repo" "$ROOT" --active-mcp none)"
check "廃止した引数 --active-mcp は rc=2 で拒む" "$(tail -n 1 <<<"$out_unknown_opt")" "rc=2"

# 5. boardUrl が空文字のとき（会話出力モード）
mkdir -p "$WORK/chat-cfg"
printf '{"boardUrl":""}\n' >"$WORK/chat-cfg/config.json"
printf '# profile\n- 課題の置き場: なし\n' >"$WORK/chat-cfg/profile.md"
out_chat="$(run_check "$WORK/chat-cfg")"
check "boardUrl が空文字なら WARN（会話出力モード）を出し rc=0 にする" \
  "$(grep -c '^\[WARN\].*会話出力モード' <<<"$out_chat")-$(tail -n 1 <<<"$out_chat")" "1-rc=0"

# 8. --prereq-only（setup 初期段階: config.json / profile.md 未作成でも前提条件だけを機械確認）
out_prereq_ok="$(run_check "$WORK/no-cfg" "$WORK/plain-repo" "$ROOT" --prereq-only)"
check "--prereq-only は未セットアップでも必須ツール（python3）が揃っていれば NG 0・rc=0 を返す" \
  "$(grep -c '^\[NG\]' <<<"$out_prereq_ok")-$(grep -c '必須コマンド' <<<"$out_prereq_ok")-$(tail -n 1 <<<"$out_prereq_ok")" "0-1-rc=0"

# 9. 必須コマンド欠落（python3 が PATH に無い）時の「何が・なぜ・直し方（承認後実行可）」
PY_BIN="$(python3 -c 'import sys; print(sys.executable)')"
mkdir -p "$WORK/no-python-bin"
for c in "$WORK/min-bin"/*; do
  bn="$(basename "$c")"
  [ "$bn" != "python3" ] && ln -sf "$c" "$WORK/no-python-bin/$bn"
done
out_no_py="$(PATH="$WORK/no-python-bin" YOUR_TURN_CONFIG_DIR="$WORK/no-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "$PY_BIN" -B "$YT" setup check --prereq-only --project "$WORK/plain-repo" 2>&1; echo "rc=$?")"
check "python3 欠落時に何が・なぜ必要かと導入コマンド・[承認後実行可] を出して rc=1 にする" \
  "$(grep -c '^\[NG\].*python3' <<<"$out_no_py")-$(grep -c '承認後実行可' <<<"$out_no_py")-$(grep -c 'install' <<<"$out_no_py" | awk '{print ($1>=1)?"yes":"no"}')-$(tail -n 1 <<<"$out_no_py")" "1-1-yes-rc=1"

# 10. 正本（scripts/yt/setup_check.py の PREREQ_REQUIRED_CMDS 宣言）と docs/configuration.md・setup/SKILL.md の突き合わせ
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

canonical_ja = extract_var("PREREQ_REQUIRED_CMDS")

def parse_prereq_section(doc_path: str, start_h3: str, end_h3: str):
    txt = open(doc_path, encoding="utf-8").read()
    m = re.search(rf"^### {re.escape(start_h3)}\n(.*?)\n^### {re.escape(end_h3)}\b", txt, flags=re.M | re.S)
    if not m:
        return None, ""
    sec = m.group(1)
    ignored = {"profile.md", "setup check"}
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

# 変異検証: 文書に未登録ツール `curl` が足された場合や `python3` が消えた場合に不一致として検出できること
if ja_tokens is not None:
    assert (ja_tokens | {"curl"}) != canonical_ja
    assert (ja_tokens - {"python3"}) != canonical_ja

setup_txt = open(os.path.join(root, "skills", "setup", "SKILL.md"), encoding="utf-8").read()
if not ("--prereq-only" in setup_txt and "本人" in setup_txt and "解決する" in setup_txt and "前提条件の確認結果の要約" in setup_txt):
    errs.append("setup/SKILL.md:missing-prereq-flow")

print(",".join(errs) if errs else "ok")
PY
)"
check "yt.py setup check の確認対象一覧と docs/configuration.md・setup の記述が双方向で一致している" "$prereq_sync_check" "ok"

# config.json に使わないキーが残っていても、点検は止めない
mkdir -p "$WORK/unused-key-cfg"
cp "$WORK/good-cfg/profile.md" "$WORK/unused-key-cfg/profile.md"
printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001","evidenceUrlPrefixes":"https://chat.example.com/"}\n' >"$WORK/unused-key-cfg/config.json"
out_unused_key="$(run_check "$WORK/unused-key-cfg" "$WORK/plain-repo" "$ROOT")"
check "config.json に使わないキー（evidenceUrlPrefixes）が残っていても NG にせず rc=0 で通す" \
  "$(grep -c '^\[NG\]' <<<"$out_unused_key")|$(tail -n 1 <<<"$out_unused_key")" "0|rc=0"

exit "$FAILED"
