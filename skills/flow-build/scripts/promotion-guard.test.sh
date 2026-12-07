#!/bin/bash
#
# promotion-guard.sh のテスト。フックに渡る JSON を流し、止めるかを確かめる。
#   bash promotion-guard.test.sh
set -u
unset CDPATH

HOOK="$(cd "$(dirname "$0")" && pwd)/promotion-guard.sh"
raw_work="$(mktemp -d)" || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export YOUR_TURN_CONFIG="$WORK/config.json"
echo '{}' >"$YOUR_TURN_CONFIG"
FAILED=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want: $3"; echo "  got:  $2"; FAILED=1; fi
}
GIT="git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false"

# 共通の既定を持つリポジトリ（plugin.json あり）と、持たないリポジトリ
mk() { # dir plugin(1/0)
  mkdir -p "$1/skills/x" "$1/docs" && cd "$1" || exit 1
  git init -q -b main . && [ "$2" = 1 ] && { mkdir -p .claude-plugin; echo '{"name":"your-turn"}' >.claude-plugin/plugin.json; }
  echo a >skills/x/SKILL.md; echo a >docs/a.md; git add -A; $GIT commit -qm init
}
mk "$WORK/plug" 1
git checkout -q -b feat; echo b >>skills/x/SKILL.md; $GIT commit -qam skill
mk "$WORK/plain" 0
git checkout -q -b feat; echo b >>skills/x/SKILL.md; $GIT commit -qam skill
mk "$WORK/docsonly" 1
git checkout -q -b feat; echo b >>docs/a.md; $GIT commit -qam doc
mk "$WORK/team" 0
mkdir .your-turn; echo r >.your-turn/stop-rules.md; git add -A; $GIT commit -qm team
git checkout -q -b feat; echo b >>.your-turn/stop-rules.md; $GIT commit -qam rule

# 止めたら deny、通したら pass
run() { # dir command
  local in out
  in="$(jq -nc --arg c "$2" --arg d "$1" '{session_id:"s",cwd:$d,tool_name:"Bash",tool_input:{command:$c}}')"
  out="$(bash "$HOOK" <<<"$in")"
  if jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 <<<"$out"; then echo deny; else echo pass; fi
}

check "skills/ を変える PR に数字も未計測の明記もなければ止める" "$(run "$WORK/plug" 'gh pr create --draft --title t --body "変えた"')" deny
check "「未計測の提案」の明記があれば通す" "$(run "$WORK/plug" 'gh pr create --draft --title t --body "未計測の提案。外す条件は…"')" pass
check "採用率の数字があれば通す" "$(run "$WORK/plug" 'gh pr create --title t --body "採用率 80%（18 件・2 週間）"')" pass
check "ヒアドキュメントの本文も読む" "$(run "$WORK/plug" 'gh pr create --title t --body "$(cat <<'"'"'X'"'"'
未計測の提案
X
)"')" pass
echo "未計測の提案" >"$WORK/body.md"
check "--body-file の中身を読む" "$(run "$WORK/plug" "gh pr create --title t --body-file $WORK/body.md")" pass
echo "変えた" >"$WORK/body2.md"
check "--body-file に明記が無ければ止める" "$(run "$WORK/plug" "gh pr create --title t -F $WORK/body2.md")" deny
check "止まる条件を緩める変更は、未計測だけでは止める" "$(run "$WORK/plug" 'gh pr create --title t --body "未計測の提案。止まる条件を緩める"')" deny
check "止まる条件を緩める変更でも、採用率があれば通す" "$(run "$WORK/plug" 'gh pr create --title t --body "止まる条件を緩める。採用率 90%（20 件）"')" pass
check "本文を変える gh pr edit も止める" "$(run "$WORK/plug" 'gh pr edit 3 --body "変えた"')" deny
check "本文を変えない gh pr edit は通す" "$(run "$WORK/plug" 'gh pr edit 3 --add-assignee @me')" pass
check "チームの .your-turn/ を変える PR も止める" "$(run "$WORK/team" 'gh pr create --title t --body "変えた"')" deny
check "plugin.json の無いリポジトリの skills/ は対象にしない" "$(run "$WORK/plain" 'gh pr create --title t --body "変えた"')" pass
check "docs だけの変更は対象にしない" "$(run "$WORK/docsonly" 'gh pr create --title t --body "変えた"')" pass
check "gh pr create 以外のコマンドは対象にしない" "$(run "$WORK/plug" 'git status')" pass
check "引用符の中の gh pr create は対象にしない" "$(run "$WORK/plug" 'echo "gh pr create --body x"')" pass
check "--base を読む（base と同じ枝なら差分なしで通す）" "$(run "$WORK/plug" 'gh pr create --base feat --title t --body x')" pass
check "題名にだけ未計測の提案があっても止める" "$(run "$WORK/plug" 'gh pr create --title "未計測の提案" --body "変えた"')" deny
check "本文より前の題名の語でも通さない（--title が --body の後ろ）" "$(run "$WORK/plug" 'gh pr create --body "変えた" --title "採用率"')" deny
check "ラベルなど本文以外の引数にある語では通さない" "$(run "$WORK/plug" 'gh pr create --title t --label 未計測の提案 --body "変えた"')" deny
check "本文を渡さない（--fill）と止める" "$(run "$WORK/plug" 'gh pr create --fill')" deny
check "-R で別のリポジトリ（your-turn）を指すときも止める" "$(run "$WORK/plain" 'gh pr create -R ryusukeokimatsu/your-turn --title t --body "変えた"')" deny
check "--repo=owner/repo の形でも止める" "$(run "$WORK/plain" 'gh pr create --repo=someone/Your-Turn --title t --body "変えた"')" deny
check "-R で your-turn を指し、本文に明記があれば通す" "$(run "$WORK/plain" 'gh pr create -R ryusukeokimatsu/your-turn --title t --body "未計測の提案"')" pass
check "-R で your-turn 以外を指すなら対象にしない" "$(run "$WORK/plain" 'gh pr create -R someone/other --title t --body "変えた"')" pass
check "cd で作業ディレクトリを変えた gh pr create も見る" "$(run "$WORK/docsonly" "cd $WORK/plug && gh pr create --title t --body 変えた")" deny
printf -- '- [ ] 未計測の提案である\n- [ ] 採用率を添えた\n' >"$WORK/tpl.md"
check "テンプレートの未チェックの項目では通さない" "$(run "$WORK/plug" "gh pr create --title t --body-file $WORK/tpl.md")" deny
printf -- '- [x] 未計測の提案である\n' >"$WORK/tpl2.md"
check "チェックを入れた項目は通す" "$(run "$WORK/plug" "gh pr create --title t --body-file $WORK/tpl2.md")" pass
check "採用率が数字でなければ実測と見なさない" "$(run "$WORK/plug" 'gh pr create --title t --body "採用率は未集計"')" deny
check "未計測でも、承認不要にする書き方なら止める" "$(run "$WORK/plug" 'gh pr create --title t --body "未計測の提案。以後この操作は承認不要とする"')" deny
check "gh の直後の -R でも your-turn を止める" "$(run "$WORK/plain" 'gh -R ryusukeokimatsu/your-turn pr create --title t --body 変えた')" deny
check "単引用符の cd も反映する" "$(run "$WORK/docsonly" "cd '$WORK/plug' && gh pr create --title t --body 変えた")" deny
git -C "$WORK/plug" checkout -q main
check "--head の枝の差分を見る（作業ディレクトリは main）" "$(run "$WORK/plug" 'gh pr create --head feat --title t --body 変えた')" deny
check "--head なしで main にいれば差分なしで通す" "$(run "$WORK/plug" 'gh pr create --title t --body 変えた')" pass
check "導入前後の訂正件数は実測として通す" "$(run "$WORK/team" 'gh pr create -t t -b "繰り返す訂正は導入前2週間で8件、導入後2週間で1件"')" pass
check "本文の後ろのラベルにある語では通さない" "$(run "$WORK/team" 'gh pr create -t t -b 変えた --label 未計測の提案')" deny
check "引用符つきの --body-file のパスも読む" "$(run "$WORK/team" "gh pr create -t t --body-file \"$WORK/body.md\"")" pass
check "インライン本文の未チェック項目では通さない" "$(run "$WORK/team" "gh pr create -t t -b '- [ ] 未計測の提案'")" deny
rm "$YOUR_TURN_CONFIG"
check "未キッティング（config.json なし）では何もしない" "$(run "$WORK/plug" 'gh pr create --title t --body "変えた"')" pass

[ "$FAILED" -eq 0 ]
