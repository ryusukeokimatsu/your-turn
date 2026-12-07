#!/bin/bash
#
# Claude Code のフックから呼ぶ（PreToolUse: Bash）。仕組みを共通の既定へ上げる PR を、
# 試した数字か「未計測の提案」の明記なしに作らせない（CONTRIBUTING.md の 2、stop-rules.md の「仕組みを共通の既定へ上げる変更」）。
#
# 見るのは gh pr create と、本文を変える gh pr edit（--body / -b / --body-file / -F）だけ。
# 変更が次に当たるとき、コマンド（と --body-file の中身）に「未計測の提案」か「採用率」が無ければ止める。
#   - .your-turn/ の下
#   - .claude-plugin/plugin.json を持つリポジトリの skills/ と hooks/
# 「止まる条件を緩める」と書いた本文に「未計測の提案」だけがあるときも止める（数字が要る）。
# 差分は、--base（無ければ origin/HEAD の指す枝、無ければ main）との merge-base から HEAD まで。
# config.json が無い（未キッティング）、差分を読めない、想定外のことが起きたときは何もしない。
# macOS 標準の bash 3.2 でも動かす。
set -u
unset CDPATH
trap 'exit 0' ERR

CONFIG_FILE="${YOUR_TURN_CONFIG:-${YOUR_TURN_CONFIG_DIR:-$HOME/.config/your-turn}/config.json}"
[ -f "$CONFIG_FILE" ] || exit 0
command -v jq >/dev/null || exit 0

input="$(cat)"
cmd="$(jq -r '.tool_input.command // empty' <<<"$input" 2>/dev/null)"
cwd="$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)"
[ -n "$cmd" ] || exit 0
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"

# gh pr create / gh pr edit が、コマンドの先頭（; & | 改行 ( ) の区切りのあと）にあるものだけ。
# ヒアドキュメントの本文と、引用符の中の文字列は、見る前に除く
kind="$(printf '%s' "$cmd" | perl -0777 -ne '
  s/<<-?[ \t]*([\x27"]?)(\w+)\1[^\n]*\n.*?\n[ \t]*\2[ \t]*(?=\n|$)//gs;
  s/\x27[^\x27]*\x27//g; s/"(?:\\.|[^"\\])*"//g;
  for (split /[;&|\n()]+/) {
    s/^\s+//; s/^(?:\w+=\S*\s+)*//;
    if (/^gh(?:\s+(?:-R|--repo)[\s=]\S+)?\s+pr\s+(?:create|new)(?:\s|$)/) { print "create\n"; last }
    if (/^gh(?:\s+(?:-R|--repo)[\s=]\S+)?\s+pr\s+edit(?:\s|$)/) { print "edit\n"; last }
  }' 2>/dev/null | head -n 1)"
[ -n "$kind" ] || exit 0
BODY_FLAG='(^|[[:space:]])(--body|-b|--body-file|-F)([[:space:]=]|$)'
if [ "$kind" = edit ] && ! grep -qE "$BODY_FLAG" <<<"$cmd"; then exit 0; fi

headref="$(sed -n -E 's/.*(^|[[:space:]])(--head|-H)[[:space:]=]+([^[:space:]"'"'"':]+).*/\3/p' <<<"$cmd" | head -n 1)"
[ -n "$headref" ] && git -C "$cwd" rev-parse --verify --quiet "$headref^{commit}" >/dev/null 2>&1 || headref=HEAD
# 作業ディレクトリ: コマンドの先頭の cd <dir> && を反映する
cdir="$(sed -n -E 's/^[[:space:]]*cd[[:space:]]+["'"'"']?([^[:space:]"'"'"';&|]+)["'"'"']?[[:space:]]*(&&|;).*/\1/p' <<<"$cmd" | head -n 1)"
if [ -n "$cdir" ]; then
  case "$cdir" in "~"*) cdir="$HOME${cdir#\~}" ;; esac
  case "$cdir" in /*) ;; *) cdir="$cwd/$cdir" ;; esac
  [ -d "$cdir" ] && cwd="$cdir"
fi
# -R / --repo で、作業ディレクトリの origin と違うリポジトリを指すときは、差分を読めない。
# リポジトリ名が your-turn なら、共通の既定への PR として扱う
repo_flag="$(sed -n -E 's/.*(^|[[:space:]])(--repo|-R)[[:space:]=]+([^[:space:]"'"'"']+).*/\3/p' <<<"$cmd" | head -n 1)"
foreign=0
if [ -n "$repo_flag" ]; then
  origin="$(git -C "$cwd" remote get-url origin 2>/dev/null || true)"
  origin_lc="$(printf '%s' "$origin" | tr 'A-Z' 'a-z')"
  repo_lc="$(printf '%s' "${repo_flag##*github.com/}" | tr 'A-Z' 'a-z')"
  repo_lc="${repo_lc%.git}"
  case "$origin_lc" in *"$repo_lc"|*"$repo_lc".git) ;; *) foreign=1 ;; esac
fi

# 変えたファイル
base="$(sed -n -E 's/.*(^|[[:space:]])(--base|-B)[[:space:]=]+([^[:space:]"'"'"']+).*/\3/p' <<<"$cmd" | head -n 1)"
if [ -z "$base" ]; then
  base="$(git -C "$cwd" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)" || base=""
  base="${base#origin/}"
  [ -n "$base" ] || base=main
fi
ref=""
for c in "origin/$base" "$base"; do
  git -C "$cwd" rev-parse --verify --quiet "$c^{commit}" >/dev/null 2>&1 && { ref="$c"; break; }
done
[ -n "$ref" ] || [ "$foreign" = 1 ] || exit 0
root="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)" || exit 0
if [ "$foreign" = 1 ]; then
  case "${repo_lc##*/}" in your-turn) hit="${repo_flag}（差分は読めない）" ;; *) exit 0 ;; esac
else
  root="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)" || exit 0
  files="$(git -C "$cwd" diff --name-only "$ref...$headref" 2>/dev/null)" || exit 0
  [ -n "$files" ] || exit 0
  hit="$(grep -E '^\.your-turn/' <<<"$files" | head -n 1)"
  if [ -z "$hit" ] && [ -f "$root/.claude-plugin/plugin.json" ]; then
    hit="$(grep -E '^(skills|hooks)/' <<<"$files" | head -n 1)"
  fi
  [ -n "$hit" ] || exit 0
fi

# 本文: --body / -b のあとのコマンドの残り（--title / -t の値は除く）と、--body-file の中身。
# 題名やほかの引数にある語では通さない
text="$(printf '%s' "$cmd" | perl -0777 -ne '
  if (/(?:^|\s)(?:--body|-b)(?:[\s=])(.*)\z/s) { $b = $1; $b =~ s/(?:^|\s)(?:--title|-t|--label|-l|--milestone|-m|--project|-p|--reviewer|-r|--assignee|-a)(?:[\s=])(?:"(?:\\.|[^"\\])*"|\x27[^\x27]*\x27|\S+)//g; print $b }' 2>/dev/null)"
bf="$(sed -n -E 's/.*(^|[[:space:]])(--body-file|-F)[[:space:]=]+["'"'"']?([^[:space:]"'"'"']+).*/\3/p' <<<"$cmd" | head -n 1)"
if [ -n "$bf" ]; then
  case "$bf" in /*) ;; *) bf="$cwd/$bf" ;; esac
  [ -f "$bf" ] && text="$text
$(cat "$bf")"
fi

# テンプレートの未チェックの項目（- [ ] ...）は、書いたことにならない
text="$(grep -vE '^[[:space:]"'"'"']*[-*][[:space:]]+\[ \]' <<<"$text") || true)"

deny() {
  jq -nc --arg r "$1" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
  exit 0
}
HEAD_MSG="この PR は、共通の既定（${hit} など）を変えるのに、"
MEASURED='(採用率|導入前)[^0-9]{0,60}[0-9]'
LOOSEN='緩め|承認(を待たず|なし|不要)|聞かずに(行|進)'
if ! grep -qE "$MEASURED|未計測の提案" <<<"$text"; then
  deny "${HEAD_MSG}本文に、試した結果の数字（対象、件数と期間、採用率と撤回。採用率は数字で）も「未計測の提案」の明記もありません。個人の profile.md で試した数字を添えるか、「未計測の提案」と書いて効きの数え方と外す条件を添えてください（CONTRIBUTING.md の 2、flow-board の references/stop-rules.md の「仕組みを共通の既定へ上げる変更」）。"
fi
if grep -qE "$LOOSEN" <<<"$text" && ! grep -qE "$MEASURED" <<<"$text"; then
  deny "${HEAD_MSG}止まる条件を緩める（承認を待たずに行う操作を増やす）ように読める本文ですが、採用率の数字がありません。この種の変更は未計測では出せません（CONTRIBUTING.md の 2）。実測値（採用率と撤回）を数字で添えるか、緩める部分を外してください。緩める変更ではないなら、「緩め」「承認なし」などの言い回しを避けて書いてください。"
fi
exit 0
