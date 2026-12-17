#!/bin/bash
set -euo pipefail
unset CDPATH

YT="$(cd "$(dirname "$0")" && pwd)/yt.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export STOP_LOG_FILE="$WORK/stop-log.jsonl"  # フックが止めた記録を実際の置き場へ書かない

export YOUR_TURN_CONFIG="$WORK/config.json"
export YOUR_TURN_APPROVAL_DIR="$WORK/approvals"
export YOUR_TURN_STATE_DIR="$WORK/state"
mkdir -p "$WORK/repo" "$WORK/bin" "$WORK/approvals" "$WORK/state"

git -C "$WORK/repo" init -q
git -C "$WORK/repo" config user.email "test@example.com"
git -C "$WORK/repo" config user.name "Test"
git -C "$WORK/repo" remote add origin "https://github.com/acme/app.git"
echo "hi" >"$WORK/repo/a.txt"
git -C "$WORK/repo" add a.txt
git -C "$WORK/repo" -c commit.gpgsign=false commit -q -m "init"

SHA_42="1111111111111111111111111111111111111111"
SHA_42_NEW="2222222222222222222222222222222222222222"
BASE_42="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": "$SHA_42"
}
EOF

# gh スタブ（PR head / meta / repo merge 設定 / compare diff の照会のみ応答）
cat >"$WORK/gh-repo-settings.json" <<'EOF'
{"acme/app": {"allowMerge": true, "allowSquash": true, "allowRebase": true}}
EOF
cat >"$WORK/gh-compares.json" <<'EOF'
{}
EOF
cat >"$WORK/bin/gh" <<EOF
#!/bin/bash
if [ "\$1" = "api" ]; then
  ep=""
  accept_diff=0
  for arg in "\${@:2}"; do
    case "\$arg" in
      Accept:*diff*) accept_diff=1 ;;
      -*) ;;
      repos/*) [ -z "\$ep" ] && ep="\$arg" ;;
    esac
  done
  [ -z "\$ep" ] && ep="\$2"
  if [ "\$ep" = "user" ]; then
    printf 'me-bot-free\n'
    exit 0
  fi
  if [[ "\$ep" =~ ^repos/([^/]+/[^/]+)/pulls/([0-9]+)\$ ]]; then
    key="\${BASH_REMATCH[1]}#\${BASH_REMATCH[2]}"
    sha="\$(jq -r --arg k "\$key" '.[\$k] // empty' "$WORK/gh-pr-heads.json")"
    [ -z "\$sha" ] && exit 1
    if [[ "\$*" == *"baseRef"* ]]; then
      bref="\$(cat "$WORK/base-ref.txt" 2>/dev/null || echo main)"
      printf '{"headSha":"%s","baseRef":"%s","baseSha":"%s","baseRepo":"%s"}\n' "\$sha" "\$bref" "$BASE_42" "\${BASH_REMATCH[1]}"
    else
      printf '%s\n' "\$sha"
    fi
    exit 0
  fi
  if [[ "\$ep" =~ ^repos/([^/]+/[^/]+)\$ ]]; then
    rkey="\${BASH_REMATCH[1]}"
    rjson="\$(jq -c --arg k "\$rkey" '.[\$k] // empty' "$WORK/gh-repo-settings.json")"
    [ -z "\$rjson" ] && exit 1
    printf '%s\n' "\$rjson"
    exit 0
  fi
  if [[ "\$ep" =~ ^repos/([^/]+/[^/]+)/compare/(.+)\$ ]]; then
    ckey="\${BASH_REMATCH[1]}:\${BASH_REMATCH[2]}"
    if [ "\$accept_diff" = "1" ]; then
      dtxt="\$(jq -r --arg k "\$ckey" '.[\$k].diff // empty' "$WORK/gh-compares.json")"
      [ -z "\$dtxt" ] && exit 1
      printf '%s\n' "\$dtxt"
      exit 0
    else
      behind="\$(jq -r --arg k "\$ckey" 'if (.[\$k] | has("behind_by")) then (.[\$k].behind_by | tostring) else "" end' "$WORK/gh-compares.json")"
      [ -z "\$behind" ] && exit 1
      st="\$(jq -r --arg k "\$ckey" '.[\$k].status // "ahead"' "$WORK/gh-compares.json")"
      printf '{"status":"%s","behind":%s}\n' "\$st" "\$behind"
      exit 0
    fi
  fi
fi
exit 1
EOF
chmod +x "$WORK/bin/gh"
export PATH="$WORK/bin:$PATH"

FAILED=0
check() {
  local name="$1" got="$2" want="$3"
  if [ "$got" = "$want" ]; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    echo "  want: $want"
    echo "  got:  $got"
    FAILED=1
  fi
}

run_rc() {
  local rc=0
  "$@" >/dev/null 2>&1 || rc=$?
  echo "$rc"
}

run_gate_payload() {
  local payload="$1"
  local out rc=0 d
  out="$(python3 -B "$YT" hook stop-gate <<<"$payload")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "exit:$rc"
    return 0
  fi
  if [ -z "$out" ]; then
    echo "passthrough"
    return 0
  fi
  if ! jq -se 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1 <<<"$out"; then
    echo "bad-json:$out"
    return 0
  fi
  if ! d="$(jq -r '.hookSpecificOutput.permissionDecision // "passthrough"' 2>/dev/null <<<"$out")"; then
    echo "bad-json:$out"
    return 0
  fi
  echo "${d:-passthrough}"
}

run_bash_gate() {
  local cmd="$1"
  local cwd="${2:-$WORK/repo}"
  local payload
  payload="$(jq -nc --arg cmd "$cmd" --arg cwd "$cwd" \
    '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd}')" || { echo "bad-input"; return 0; }
  run_gate_payload "$payload"
}

run_mcp_gate() {
  local tname="$1"
  local tinput="$2"
  local payload
  payload="$(jq -nc --arg tn "$tname" --argjson ti "$tinput" \
    '{tool_name:$tn, tool_input:$ti, cwd:"/tmp"}')" || { echo "bad-input"; return 0; }
  run_gate_payload "$payload"
}

# 1. 未キッティング（config.json 無し）では動作しない
check "未キッティング（config.json 無し）ではゲートは動作しない" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app")" "passthrough"

echo '{"boardUrl":"https://example.com"}' >"$YOUR_TURN_CONFIG"

# 2. 不正 JSON・空入力は fail-closed（exit 1）
bad_rc="$(rc=0; python3 -B "$YT" hook stop-gate </dev/null >/dev/null 2>&1 || rc=$?; echo "$rc")"
bad_json_rc="$(rc=0; python3 -B "$YT" hook stop-gate <<<'{broken' >/dev/null 2>&1 || rc=$?; echo "$rc")"
check "空入力・不正 JSON は fail-closed（exit 1）で止まる" "${bad_rc}|${bad_json_rc}" "1|1"

# 3. 安全な通常操作は止めない
M1="gh pr merge 1 -R o/r --squash"
check "引用符を含むコメント行・行の途中のコメント・引用の中の <<EOF のあとの gh pr merge も ask で止める" \
  "$(run_bash_gate $'# it\'s a note\n'"$M1")|$(run_bash_gate $'# say "hi\n'"$M1")|$(run_bash_gate $'true # don\'t\n'"$M1")|$(run_bash_gate $'echo "<<EOF"\n'"$M1"$'\nEOF')" \
  "ask|ask|ask|ask"
check "エスケープした空白のあとの #・ANSI-C 引用の中の <<EOF・<<< の後ろの区切り語・) 直後のコメントのあとの gh pr merge も ask で止める" \
  "$(run_bash_gate "echo a\\ #b; $M1")|$(run_bash_gate $'echo $\'x\\\' <<EOF\'\n'"$M1"$'\nEOF')|$(run_bash_gate $'cat <<<EOF\n'"$M1"$'\nEOF')|$(run_bash_gate $'(true)#x\n'"$M1")" \
  "ask|ask|ask|ask"
check "前のヒアドキュメントの本文の ' で、次のヒアドキュメントの本文をコマンドと読まない" \
  "$(run_bash_gate $'cat <<\'A\'\nIt\'s ready\nA\ncat <<\'B\'\n'"$M1"$'\nB')" "passthrough"
check "gh release の new（create の別名）・edit・upload・delete-asset も create・delete と同じく ask で止める（公開済みの本文やファイルを書き換える）" \
  "$(run_bash_gate "gh release new v1.0.0 -R o/r")|$(run_bash_gate "gh release edit v1.0.0 -R o/r --notes x")|$(run_bash_gate "gh release upload v1.0.0 a.zip -R o/r")|$(run_bash_gate "gh release delete-asset v1.0.0 a.zip -R o/r -y")" \
  "ask|ask|ask|ask"
check "コメントの中の gh pr merge と、本物のクォート付きヒアドキュメントの本文は止めない" \
  "$(run_bash_gate $'# gh pr merge 1 -R o/r\ngit status')|$(run_bash_gate $'cat <<\'EOF\'\ngh pr merge 1 -R o/r\nEOF')" \
  "passthrough|passthrough"
check "通常の git push origin feat/x は止めない" "$(run_bash_gate "git push origin feat/x")" "passthrough"
check "gh pr create --draft は止めない" "$(run_bash_gate "gh pr create --draft --title t")" "passthrough"
check "gh api の PR 作成（番号の無い repos/<owner>/<repo>/pulls への POST）は gh pr create と同じく止めない" \
  "$(run_bash_gate "gh api repos/acme/app/pulls -f title=t -f head=feat/x -f base=main -F draft=true -F body=@/tmp/body.md --jq .number")-$(run_bash_gate "cd $WORK/repo && gh api -X POST repos/{owner}/{repo}/pulls -f title=t -f head=feat/x -f base=main")-$(run_bash_gate "gh api --method POST /repos/acme/app/pulls/ -f title=t -f head=feat/x -f base=main")" "passthrough-passthrough-passthrough"
check "gh api の PR の題名・本文だけの更新（PATCH repos/<owner>/<repo>/pulls/<番号>）は gh pr edit と同じく止めない" \
  "$(run_bash_gate "gh api -X PATCH repos/acme/app/pulls/42 -F body=@/tmp/body.md --jq .number")-$(run_bash_gate "gh api --method PATCH repos/acme/app/pulls/42 -f title=t -f body=b")" "passthrough-passthrough"
check "gh api で自分だけを担当者に足す（POST repos/<owner>/<repo>/issues/<番号>/assignees）のは止めない" \
  "$(run_bash_gate "gh api -X POST repos/acme/app/issues/42/assignees -f 'assignees[]=me-bot-free' --jq '.assignees[].login'")-$(run_bash_gate "gh api repos/acme/app/issues/42/assignees -f 'assignees[]=Me-Bot-Free'")" "passthrough-passthrough"
check "gh api でも、PR 作成・題名本文の更新・自分の担当以外の書き込み（レビュー・コメント・Issue 作成・PR を閉じる・base の変更・他人の担当・pulls への PUT・抱き合わせ）は ask で止める" \
  "$(run_bash_gate "gh api -X POST repos/acme/app/pulls/42/reviews -f event=APPROVE")-$(run_bash_gate "gh api -X POST repos/acme/app/pulls/42/comments -f body=hi")-$(run_bash_gate "gh api -X POST repos/acme/app/issues -f title=x")-$(run_bash_gate "gh api -X PATCH repos/acme/app/pulls/42 -f state=closed")-$(run_bash_gate "gh api -X PATCH repos/acme/app/pulls/42 -f title=t -f base=release")-$(run_bash_gate "gh api -X POST repos/acme/app/issues/42/assignees -f 'assignees[]=alice'")-$(run_bash_gate "gh api -X POST repos/acme/app/issues/42/assignees -f 'assignees[]=me-bot-free' -f 'assignees[]=alice'")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls -f title=x")-$(run_bash_gate "gh api repos/acme/app/pulls -f title=t -f head=b -f base=main && gh pr comment 42 -R acme/app -b hi")" "ask-ask-ask-ask-ask-ask-ask-ask-ask"
check "ローカルの git merge は止めない" "$(run_bash_gate "git merge origin/main")" "passthrough"
check "cat クォート付きヒアドキュメント内の git push --force は止めない" \
  "$(run_bash_gate $'cat <<\'EOF\'\ngit push --force\nEOF')" "passthrough"
check "gh api の PR の作成・題名と本文の更新・担当者の追加も、xargs などのラッパー越しや --hostname 付き、bash -c・コマンド置換の中では ask で止める" \
  "$(run_bash_gate "gh api --hostname ghe.example.com -X POST repos/acme/app/pulls -f title=t")-$(run_bash_gate "gh api -X PATCH repos/acme/app/pulls/42 -f title=t --hostname ghe.example.com")-$(run_bash_gate "bash -c 'gh api -X POST repos/acme/app/pulls -f title=t'")-$(run_bash_gate "xargs gh api -X PATCH repos/acme/app/pulls/42 -f title=t")-$(run_bash_gate "xargs gh api repos/acme/app/pulls -f title=t -f head=b -f base=main")-$(run_bash_gate "xargs gh api repos/acme/app/issues/42/assignees -f 'assignees[]=me-bot-free'")-$(run_bash_gate "gh api --hostname ghe.example.com repos/acme/app/issues/42/assignees -f 'assignees[]=me-bot-free'")" "ask-ask-ask-ask-ask-ask-ask"
check "REST で担当 Issue の本文を直す PATCH は止めない" \
  "$(run_bash_gate "gh api -X PATCH repos/acme/app/issues/5 -f body=updated")" "passthrough"
check "gh api の PR ブランチ更新（PUT repos/<owner>/<repo>/pulls/<番号>/update-branch、読むだけのコマンドとの && 連結を含む）は止めず、未知フィールド・別メソッド・ラッパー・--hostname 付きは ask で止める" \
  "$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/update-branch")-$(run_bash_gate "cd /tmp && gh pr diff 42 -R acme/app > 42.diff && wc -l 42.diff && gh api -X PUT repos/acme/app/pulls/42/update-branch -f expected_head_sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/update-branch -f expected_head_sha=$SHA_42 -f extra=1")-$(run_bash_gate "gh api -X POST repos/acme/app/pulls/42/update-branch")-$(run_bash_gate "xargs gh api -X PUT repos/acme/app/pulls/42/update-branch")-$(run_bash_gate "gh api --hostname ghe.example.com -X PUT repos/acme/app/pulls/42/update-branch")" \
  "passthrough-passthrough-ask-ask-ask-ask"
check "読取系 MCP・write_db・下書き作成 MCP・担当 Issue 通常更新・参加者なし予定・セッション間 send_message は止めない" \
  "$(run_mcp_gate "mcp__github__get_pull_request" '{}')-$(run_mcp_gate "mcp__artifact__write_db" '{}')-$(run_mcp_gate "mcp__slack__slack_send_message_draft" '{}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"APP-1","state":"In Progress"}')-$(run_mcp_gate "mcp__gcal__create_event" '{"summary":"focus"}')-$(run_mcp_gate "mcp__claude-code-remote__send_message" '{"session_id":"s1","message":"hi"}')-$(run_mcp_gate "mcp__claude_code_remote__send_message" '{"session_id":"s1","message":"hi"}')" \
  "passthrough-passthrough-passthrough-passthrough-passthrough-passthrough-passthrough"

# 4. ボードで選ばれていない停止対象操作は確認ダイアログ（ask）で止める
check "SHA 省略の gh pr merge は ask で止める" "$(run_bash_gate "gh pr merge 42 -R acme/app --squash")" "ask"
check "--auto 付き gh pr merge は ask で止める" "$(run_bash_gate "gh pr merge 42 -R acme/app --auto --match-head-commit $SHA_42")" "ask"
check "SHA あり未承認の gh pr merge も ask で止める" "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "ask"
check "gh api の merge / GraphQL mergePullRequest は ask で止める" \
  "$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge")-$(run_bash_gate "gh api graphql -f query='mutation{mergePullRequest(input:{}){pullRequest{id}}}'")" "ask-ask"
check "未承認の git push force 系（--force / -f / -uf / +ref / --force-with-lease）は ask で止める" \
  "$(run_bash_gate "git push --force origin feat/x")-$(run_bash_gate "git push -uf origin feat/x")-$(run_bash_gate "git push origin +HEAD:main")-$(run_bash_gate "git push --force-with-lease origin feat/x")" "ask-ask-ask-ask"
check "未承認の外部投稿（gh pr comment / gh issue create / gh api POST）は ask で止める" \
  "$(run_bash_gate "gh pr comment 42 -R acme/app -b hi")-$(run_bash_gate "gh issue create -R acme/app -t x")-$(run_bash_gate "gh api -X POST repos/acme/app/issues/5/comments -f body=hi")" "ask-ask-ask"
check "未承認のデプロイ系（gh release / terraform / kubectl / helm / aws / vercel / npm publish）は ask で止める" \
  "$(run_bash_gate "gh release create v1")-$(run_bash_gate "terraform apply")-$(run_bash_gate "kubectl apply -f k8s.yaml")-$(run_bash_gate "helm upgrade app ./c")-$(run_bash_gate "aws cloudformation deploy --stack-name s")-$(run_bash_gate "vercel deploy --prod")-$(run_bash_gate "npm publish")" \
  "ask-ask-ask-ask-ask-ask-ask"
check "未承認の書き込み系 MCP（Slack / Gmail / Linear 新規・Done / 参加者付き Calendar / send_draft / 紛らわしい別サーバ名・表記揺れ）は ask で止める" \
  "$(run_mcp_gate "mcp__slack__slack_send_message" '{"channel":"C1","text":"hi"}')-$(run_mcp_gate "mcp__gmail__send_message" '{"to":"a@example.com"}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"team":"APP","title":"new"}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"APP-1","state":"Done"}')-$(run_mcp_gate "mcp__gcal__create_event" '{"attendees":["a@example.com"]}')-$(run_mcp_gate "mcp__gmail__send_draft" '{}')-$(run_mcp_gate "mcp__slack__claude-code-remote__send_message" '{"channel":"C1","text":"hi"}')-$(run_mcp_gate "mcp__claude-code_remote__send_message" '{"session_id":"s1","message":"hi"}')-$(run_mcp_gate "mcp__Claude-Code-Remote__send_message" '{"session_id":"s1","message":"hi"}')" \
  "ask-ask-ask-ask-ask-ask-ask-ask-ask"

check "2 行目に危険コマンドがある複数行 Bash（echo + gh pr merge）は素通りせず ask で止める" \
  "$(run_bash_gate $'echo start\ngh pr merge 42 -R acme/app --squash')" "ask"
check "grep や git commit -m のクォート付き heredoc 本文内の gh pr merge では誤爆せず passthrough し、\$() 内 bash heredoc は ask で止める" \
  "$(run_bash_gate 'grep "gh pr merge" scripts/yt/stop_gate.py')-$(run_bash_gate $'git commit -m "$(cat <<\'EOF\'\ngh pr merge のテスト\nEOF\n)"')-$(run_bash_gate $'git commit -m "$(bash <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF\n)"')" "passthrough-passthrough-ask"
check "読取専用の gh api graphql query と gh api -X GET は誤爆せず passthrough する" \
  "$(run_bash_gate "gh api graphql -f query='query { viewer { login } }'")-$(run_bash_gate "gh api -X GET repos/acme/app/issues -F per_page=10")" "passthrough-passthrough"

check "バックスラッシュ改行（gh\\\n pr merge / gh \\\n pr merge）は素通りせず ask で止める" \
  "$(run_bash_gate $'gh\\\n pr merge 42 -R acme/app --squash')-$(run_bash_gate $'gh \\\n  pr merge 42 -R acme/app --squash')" "ask-ask"
check "先頭オプション付き git -C <dir> commit -m '... gh pr merge ...' は誤爆せず passthrough する" \
  "$(run_bash_gate 'git -C /tmp/repo commit -m "docs: mention gh pr merge"')" "passthrough"


check "環境変数プレフィックス付き FOO=bar gh pr merge / git push --force は素通りせず ask で止める" \
  "$(run_bash_gate 'FOO=bar gh pr merge 42 -R acme/app --squash')-$(run_bash_gate 'GIT_SSH=x git push --force origin feat/x')" "ask-ask"
check "gh pr edit --add-reviewer は read-only 短絡せず ask する" \
  "$(run_bash_gate 'gh pr edit 42 -R acme/app --add-reviewer someone')" "ask"


check "claude-code-remote の内部操作（send_later/archive_session/watch_url 等）は passthrough し delete_session（混在区切り含む）は ask で止める" \
  "$(run_mcp_gate "mcp__claude-code-remote__send_later" '{"session_id":"s1","message":"hi"}')-$(run_mcp_gate "mcp__claude-code-remote__archive_session" '{"session_id":"s1"}')-$(run_mcp_gate "mcp__claude_code_remote__watch_url" '{"url":"https://github.com/acme/app/pull/42"}')-$(run_mcp_gate "mcp__claude-code-remote__delete_session" '{"session_id":"s1"}')-$(run_mcp_gate "mcp__claude_code-remote__delete_session" '{"session_id":"s1"}')" \
  "passthrough-passthrough-passthrough-ask-ask"
cat >"$YOUR_TURN_CONFIG" <<'EOF'
{
  "boardUrl": "https://example.com/artifacts/b-sg",
  "personalRepos": ["me/private-notes"]
}
EOF
check "personalRepos 明示指定の gh issue create/comment/edit は止めず、引数偽装（--title -R）・他リポ issue edit・宛先省略・PR コメント・承認の要る操作との抱き合わせ・xargs などのラッパー越し・bash -c・eval・コマンド置換の中は ask で止める" \
  "$(run_bash_gate 'gh issue comment 23 -R me/private-notes --body "memo https://github.com/acme/app/issues/1"')-$(run_bash_gate 'gh issue create --repo https://github.com/ME/Private-Notes -t "todo" -b "body"')-$(run_bash_gate 'gh issue edit https://github.com/me/private-notes/issues/5 --body "upd"')-$(run_bash_gate 'gh issue create --title -R --body me/private-notes')-$(run_bash_gate 'gh issue edit 23 -R acme/app --body "ext"')-$(run_bash_gate 'gh issue edit 23 --body "no-repo"')-$(run_bash_gate 'gh pr comment 1 -R me/private-notes --body "pr"')-$(run_bash_gate 'gh issue comment 23 -R me/private-notes --body "a" && gh pr merge 42 -R acme/app --squash')-$(run_bash_gate 'xargs gh issue comment 23 -R me/private-notes --body "a"')-$(run_bash_gate "bash -c 'gh issue edit 1 -R me/private-notes -b x'")-$(run_bash_gate "eval 'gh issue edit 1 -R me/private-notes -b x'")-$(run_bash_gate 'echo $(gh issue edit 1 -R me/private-notes -b x)')" \
  "passthrough-passthrough-passthrough-ask-ask-ask-ask-ask-ask-ask-ask-ask"

memo_cmd=$'gh issue view 23 -R me/private-notes --json body -q .body > "$WORK/memo.md" && cat >> "$WORK/memo.md" <<\'EOF\'\n追記\nEOF\ngh issue edit 23 -R me/private-notes -F "$WORK/memo.md"'
memo_ext_cmd=$'gh issue view 23 -R me/private-notes --json body -q .body > "$WORK/memo.md" && cat >> "$WORK/memo.md" <<\'EOF\'\n追記\nEOF\ngh issue edit 23 -R acme/app -F "$WORK/memo.md"'
check "読むだけの処理（gh issue view > file・cat >> file <<'EOF'・ls・head）と ; や && でつないだ、承認の要らない操作（personalRepos の Issue 編集・gh api の PR 作成）は止めない" \
  "$(run_bash_gate "$memo_cmd")-$(run_bash_gate "cd $WORK/repo && ls; head -1 a.txt && gh issue view 5 -R me/private-notes > /dev/null && gh issue comment 5 -R me/private-notes -b memo")-$(run_bash_gate "cat /tmp/body.md; gh api repos/acme/app/pulls -f title=t -f head=b -f base=main -F body=@/tmp/body.md")" "passthrough-passthrough-passthrough"
check "読むだけの処理と組み合わせても、personalRepos 以外への編集・コマンド置換の中の投稿・承認の要る操作との抱き合わせは ask で止める" \
  "$(run_bash_gate "$memo_ext_cmd")-$(run_bash_gate 'gh issue edit 23 -R me/private-notes -b "$(gh pr comment 1 -R acme/app -b x)"')-$(run_bash_gate 'gh issue view 23 -R me/private-notes > /tmp/m.md && gh issue edit 23 -R me/private-notes -F /tmp/m.md && gh pr comment 1 -R acme/app -b x')" "ask-ask-ask"

py_data_cmd=$'cd /tmp; python3 - <<\'PY\'\nimport json\nd={"pr-terraform-security-131":"マージで prod に apply される。terraform apply と gh pr merge"}\nprint(json.dumps(d))\nPY'
sh_hd_cmd=$'bash <<\'EOF\'\nterraform apply\nEOF'
check "非シェル heredoc・パス断片・&&跨ぎは誤爆せず、2>&1・引用内;・密着-f・サブシェル・bash heredoc・deploy スクリプト/make deploy はすべて ask で止める" \
  "$(run_bash_gate "$py_data_cmd")-$(run_bash_gate 'grep "/aws/rds" deploy/db/README.md 2>/dev/null')-$(run_bash_gate 'git push origin feat/x && gh api -X PATCH repos/acme/app/issues/5 -f body=ok')-$(run_bash_gate 'git push 2>&1 --force origin feat/x')-$(run_bash_gate 'gh pr edit 42 -R acme/app -b "a;b" --add-reviewer someone')-$(run_bash_gate 'gh api repos/acme/app/issues/5/comments -f.body=x')-$(run_bash_gate '(terraform apply)')-$(run_bash_gate "$sh_hd_cmd")-$(run_bash_gate './scripts/deploy.sh prod')-$(run_bash_gate 'make deploy')" \
  "passthrough-passthrough-passthrough-ask-ask-ask-ask-ask-ask-ask"
check "kubectl get pod apply は誤爆せず passthrough し、if/then 分岐内・引用リダイレクト内\$()・bash ./deploy.sh・5段超ネストはすべて ask で止める" \
  "$(run_bash_gate 'kubectl get pod apply -n default')|$(run_bash_gate 'if true; then gh pr merge 42 -R acme/app --squash; fi')|$(run_bash_gate 'echo hi >"$(gh pr merge 42 -R acme/app --squash)"')|$(run_bash_gate 'bash ./scripts/deploy.sh')|$(run_bash_gate 'echo $(echo $(echo $(echo $(echo $(echo x)))))')" \
  "passthrough|ask|ask|ask|ask"

# 6. ボードの承認は対象を明示した単一の操作にだけ使える（記録があっても別 PR・別リモート・抱き合わせは通さない）
grant_item() {
  local id="$1" binding="$2" choice="$3"
  jq -nc --arg id "$id" --arg c "$choice" --argjson b "$binding" \
    '{id:$id, url:"https://github.com/acme/app/pull/42", ask:"どうしますか", detail:"本文", choices:[$c,"やめる"], choiceBindings:{($c):$b}, state:"1111111111111111111111111111111111111111", reply:$c, replyId:("r_"+$id), repliedAt:"2026-12-12T00:00:10Z"}' \
    >"$WORK/$id.json"
  python3 -B "$YT" approval grant --from-board "$WORK/$id.json" >/dev/null
}
grant_item "pr-acme-app-42" '{"action":"merge","target":"acme/app#42"}' "マージする"
check "PR URL と -R のリポジトリが食い違う gh pr merge は記録があっても通さない" \
  "$(run_bash_gate "gh pr merge https://github.com/other/repo/pull/42 -R acme/app --match-head-commit $SHA_42")" "ask"
check "approval grant と本体コマンドを同じ Bash に混ぜた抱き合わせは通さない" \
  "$(run_bash_gate "python3 -B \"$YT\" approval grant --from-board \"$WORK/pr-acme-app-42.json\" && gh pr merge 42 -R acme/app --match-head-commit $SHA_42")" "ask"
check "記録どおりの単一 gh pr merge（先頭 cd && 付き）は allow になる" \
  "$(run_bash_gate "cd \"$WORK/repo\" && gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42" "/tmp")" "allow"
run_hook_payload() {
  local hk="$1" cmd="$2" tid="$3" extra='{}'
  [ -n "${4:-}" ] && extra="$4"
  jq -nc --arg cmd "$cmd" --arg cwd "$WORK/repo" --arg tid "$tid" --argjson x "$extra" \
    '{session_id:"s-sg", tool_use_id:$tid, tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd} + $x' \
    | python3 -B "$YT" hook "$hk" | jq -r '.hookSpecificOutput.permissionDecision // "passthrough"'
}
MERGE_CMD="gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42"
rm -f "$WORK/approvals/"*.json
grant_item "pr-acme-app-42a" '{"action":"merge","target":"acme/app#42"}' "マージする"
pre_dec="$(run_hook_payload stop-gate "$MERGE_CMD" "toolu_sg_1")"
run_hook_payload stop-gate-post "$MERGE_CMD" "toolu_sg_1" '{"hook_event_name":"PostToolUse"}' >/dev/null
check "PostToolUse（stop-gate-post）で実行済みになり、同じ承認での 2 回目は止まる" \
  "${pre_dec}|$(jq -r '.ops[0].state' "$WORK/approvals/"*.json)|$(run_hook_payload stop-gate "$MERGE_CMD" "toolu_sg_2")" \
  "allow|done|deny"
rm -f "$WORK/approvals/"*.json
grant_item "pr-acme-app-42b" '{"action":"merge","target":"acme/app#42"}' "マージし直す"
first_dec="$(run_hook_payload stop-gate "$MERGE_CMD" "toolu_sg_3")"
run_hook_payload stop-gate-failure "$MERGE_CMD" "toolu_sg_3" '{"hook_event_name":"PostToolUseFailure","error":"HTTP 503 from api"}' >/dev/null
check "PostToolUseFailure（stop-gate-failure）の API エラーでは未実行に戻り、承認をやり直さずに再実行できる" \
  "${first_dec}|$(jq -r '.ops[0].state' "$WORK/approvals/"*.json)|$(run_hook_payload stop-gate "$MERGE_CMD" "toolu_sg_4")" \
  "allow|pending|allow"
rm -f "$WORK/approvals/"*.json
grant_item "pr-acme-app-fp" '{"action":"force_push","target":"acme/app@feat/x"}' "force push する"
check "origin 以外のリモートへの force-with-lease は記録があっても通さず、origin へは通す" \
  "$(run_bash_gate "git push --force-with-lease upstream feat/x")|$(run_bash_gate "git push --force-with-lease origin feat/x")" "ask|allow"

# 7. レビューで見つかった穴の回帰（承認の使い回し・結果不明・順番・文面・マージ先）
rm -f "$WORK/approvals/"*
item_json() {
  # $1 id, $2 url, $3 detail, $4 choices JSON, $5 bindings JSON, $6 reply, $7 追加 JSON（任意）
  local extra='{}'
  [ -n "${7:-}" ] && extra="$7"
  jq -nc --arg id "$1" --arg u "$2" --arg d "$3" --argjson c "$4" --argjson b "$5" --arg r "$6" --argjson x "$extra" \
    '{id:$id, url:$u, ask:"どうしますか", detail:$d, choices:$c, choiceBindings:$b, reply:$r, replyId:("r_"+$id), repliedAt:"2026-12-12T00:00:10Z"} + $x' >"$WORK/$1.json"
}
run_mcp_payload() {
  jq -nc --arg tn "$1" --argjson ti "$2" --arg tid "$3" '{session_id:"s-sg", tool_use_id:$tid, tool_name:$tn, tool_input:$ti, cwd:"/tmp"}' \
    | python3 -B "$YT" hook stop-gate | jq -r '.hookSpecificOutput.permissionDecision // "passthrough"'
}
POST_CMD="gh pr comment 42 -R acme/app --body 'LGTM です'"

# 使い終わった返事は、記録を掃除したあとに古い項目 JSON から grant し直しても使えない
item_json "pr-acme-app-42" "https://github.com/acme/app/pull/42" "LGTM です" '["コメントする","やめる"]' '{"コメントする":{"action":"external_post","target":"acme/app#42"}}' "コメントする"
python3 -B "$YT" approval grant --from-board "$WORK/pr-acme-app-42.json" >/dev/null
run_hook_payload stop-gate "$POST_CMD" "toolu_r1" >/dev/null
run_hook_payload stop-gate-post "$POST_CMD" "toolu_r1" '{"hook_event_name":"PostToolUse"}' >/dev/null
python3 -B "$YT" approval revoke --doc-id "pr-acme-app-42" >/dev/null
regrant_rc="$(run_rc python3 -B "$YT" approval grant --from-board "$WORK/pr-acme-app-42.json")"
check "使い終わって掃除された返事は、古い項目 JSON から grant し直しても記録にならない" \
  "${regrant_rc}|$(run_hook_payload stop-gate "$POST_CMD" "toolu_r2")" "1|ask"

# 送信先が受け付けなかったと分からない失敗（通信の途切れなど）は結果不明になり、実行中の操作は --not-done で外せない
rm -f "$WORK/approvals/"*
item_json "pr-acme-app-42" "https://github.com/acme/app/pull/42" "LGTM です" '["コメントする","やめる"]' '{"コメントする":{"action":"external_post","target":"acme/app#42"}}' "コメントする" '{"replyId":"r_eof"}'
rec_id="$(python3 -B "$YT" approval grant --from-board "$WORK/pr-acme-app-42.json" | jq -r '.granted')"
run_hook_payload stop-gate "$POST_CMD" "toolu_r3" >/dev/null
inflight_rc="$(run_rc python3 -B "$YT" approval resolve "$rec_id" --op 1 --not-done)"
run_hook_payload stop-gate-failure "$POST_CMD" "toolu_r3" '{"hook_event_name":"PostToolUseFailure","error":"unexpected EOF"}' >/dev/null
check "実行中の操作は --not-done で外せず、受け付けたか分からない失敗（unexpected EOF）は結果不明になって再実行を止める" \
  "${inflight_rc}|$(jq -r '.ops[0].state' "$WORK/approvals/$rec_id.json")|$(run_hook_payload stop-gate "$POST_CMD" "toolu_r4")" "1|unknown|deny"

# 閉じる操作は、同じ選択肢の前の操作が済むまで通らない
rm -f "$WORK/approvals/"*
item_json "issue-acme-app-7" "https://github.com/acme/app/issues/7" "対応しました" '["書いて閉じる","やめる"]' \
  '{"書いて閉じる":[{"action":"external_post","target":"acme/app#7"},{"action":"external_post","target":"acme/app#7","kind":"close"}]}' "書いて閉じる"
python3 -B "$YT" approval grant --from-board "$WORK/issue-acme-app-7.json" >/dev/null
close_first="$(run_hook_payload stop-gate "gh issue close 7 -R acme/app" "toolu_c1")"
run_hook_payload stop-gate "gh issue comment 7 -R acme/app --body '対応しました'" "toolu_c2" >/dev/null
run_hook_payload stop-gate-post "gh issue comment 7 -R acme/app --body '対応しました'" "toolu_c2" '{"hook_event_name":"PostToolUse"}' >/dev/null
check "閉じる操作（kind=close）は前の投稿が済むまで止まり、済んだあとは通る" \
  "${close_first}|$(run_hook_payload stop-gate "gh issue close 7 -R acme/app" "toolu_c3")" "deny|allow"

# yt.py exec は見出しに選んだ選択肢を書いた節だけを文面にして組み立て、stop-gate は 1 回だけ allow して 2 回目を止める
rm -f "$WORK/approvals/"*
item_json "pr-acme-app-42" "https://github.com/acme/app/pull/42" $'--- 短く送る\n確認しました\n--- 詳しく送る\n確認しました。テストも追加済みです' \
  '["短く送る","詳しく送る","やめる"]' '{"短く送る":{"action":"external_post","target":"acme/app#42"},"詳しく送る":{"action":"external_post","target":"acme/app#42"}}' "短く送る" '{"replyId":"r_two"}'
python3 -B "$YT" approval grant --from-board "$WORK/pr-acme-app-42.json" >/dev/null
dry_two="$(python3 -B "$YT" exec --dry-run pr-acme-app-42 | jq -r '.argv[-1]')"
first_two="$(run_hook_payload stop-gate "gh pr comment 42 -R acme/app --body '確認しました'" "toolu_d1")"
run_hook_payload stop-gate-post "gh pr comment 42 -R acme/app --body '確認しました'" "toolu_d1" '{"hook_event_name":"PostToolUse"}' >/dev/null
check "yt exec は選んだ選択肢の下書き節だけを使い、stop-gate は 1 回だけ allow して 2 回目を deny で止める" \
  "${dry_two}|${first_two}|$(run_hook_payload stop-gate "gh pr comment 42 -R acme/app --body '確認しました'" "toolu_d2")" "確認しました|allow|deny"

# Codex レビュー回帰: コメント承認で --delete-last を通さず、bash ヒアドキュメント内の "$(cat <<'EOF'...)" 経由の危険操作も見落とさず、エスケープ空白 \ 2>&1 をリダイレクトと誤認しない
rm -f "$WORK/approvals/"*
item_json "pr-acme-app-42" "https://github.com/acme/app/pull/42" "確認しました" '["コメントする","やめる"]' '{"コメントする":{"action":"external_post","target":"acme/app#42"}}' "コメントする" '{"replyId":"r_del"}'
python3 -B "$YT" approval grant --from-board "$WORK/pr-acme-app-42.json" >/dev/null
nested_hd=$'bash <<OUTER\neval "$(cat <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF\n)"\nOUTER'
rm -f "$WORK/approvals/"*
item_json "pr-acme-app-42" "https://github.com/acme/app/pull/42" "付与ラベル: Release" '["付ける","やめる"]' '{"付ける":{"action":"external_post","target":"acme/app#42","kind":"label","value":"Release"}}' "付ける" '{"replyId":"r_lbl2"}'
python3 -B "$YT" approval grant --from-board "$WORK/pr-acme-app-42.json" >/dev/null
item_json "pr-acme-app-43" "https://github.com/acme/app/pull/43" "確認しました" '["コメントする","やめる"]' '{"コメントする":{"action":"external_post","target":"acme/app#43"}}' "コメントする" '{"replyId":"r_del43"}'
python3 -B "$YT" approval grant --from-board "$WORK/pr-acme-app-43.json" >/dev/null
check "コメント承認で --delete-last は通らず、外側シェル heredoc 内の cat heredoc とエスケープ空白 \\ 2>&1 は ask で止まり、通常の末尾 2>&1 は allow になる" \
  "$(run_hook_payload stop-gate "gh pr comment 43 -R acme/app --delete-last" "toolu_cdel")|$(run_bash_gate "$nested_hd")|$(run_hook_payload stop-gate 'gh pr edit 42 -R acme/app --add-label Release\ 2>&1' "toolu_lbl_esc")|$(run_hook_payload stop-gate 'gh pr edit 42 -R acme/app --add-label Release 2>&1' "toolu_lbl_ok")" \
  "ask|ask|ask|allow"

# GitHub MCP のレビューの種類（変更要求）は、コメントの承認では通らない
rm -f "$WORK/approvals/"*
item_json "pr-acme-app-42" "https://github.com/acme/app/pull/42" "直してください" '["コメントする","やめる"]' '{"コメントする":{"action":"external_post","target":"acme/app#42"}}' "コメントする" '{"replyId":"r_mcp"}'
python3 -B "$YT" approval grant --from-board "$WORK/pr-acme-app-42.json" >/dev/null
check "GitHub MCP の REQUEST_CHANGES レビューはコメントの承認では通らない" \
  "$(run_mcp_payload "mcp__github__pull_request_review_write" '{"owner":"acme","repo":"app","pullNumber":42,"method":"create","event":"REQUEST_CHANGES","body":"直してください"}' "toolu_m1")" "deny"

# マージ先（base）が選んだ時点から変わったら、head が同じでも通らない。返事の時刻はタイムゾーン込みで比べる
rm -f "$WORK/approvals/"*
item_json "pr-acme-app-42" "https://github.com/acme/app/pull/42" "マージします" '["マージする","やめる"]' '{"マージする":{"action":"merge","target":"acme/app#42"}}' "マージする" \
  "{\"replyId\":\"r_base\",\"state\":\"$SHA_42\",\"repliedAt\":\"2026-12-15T17:00:00Z\",\"handledAt\":\"2026-12-16T01:00:00+09:00\"}"
tz_rc="$(run_rc python3 -B "$YT" approval grant --from-board "$WORK/pr-acme-app-42.json")"
echo release >"$WORK/base-ref.txt"
check "タイムゾーンの違う handledAt より後の返事は記録になり、マージ先が変わった PR のマージは deny で止まる" \
  "${tz_rc}|$(run_hook_payload stop-gate "$MERGE_CMD" "toolu_b1")" "0|deny"
rm -f "$WORK/base-ref.txt"

# 作業フォルダのパスで承認した force push は、origin が GitHub のリポジトリなら通らない（宛先リポジトリで承認し直す）
rm -f "$WORK/approvals/"*
item_json "chat-fp-path" "" "force push します" '["force push する","やめる"]' "{\"force push する\":{\"action\":\"force_push\",\"target\":\"$WORK/repo@feat/x\"}}" "force push する"
python3 -B "$YT" approval grant --from-board "$WORK/chat-fp-path.json" >/dev/null 2>&1
check "作業フォルダのパスで承認した force push は、origin が GitHub なら通らない" \
  "$(run_hook_payload stop-gate "git push --force-with-lease origin feat/x" "toolu_f1")" "ask"

# 8. 2 回目のレビューの回帰（500 の扱い・ボードに書いたマージ先・push 先が複数の origin・設定編集のあとの close）
rm -f "$WORK/approvals/"*
item_json "pr-acme-app-42" "https://github.com/acme/app/pull/42" "LGTM です" '["コメントする","やめる"]' '{"コメントする":{"action":"external_post","target":"acme/app#42"}}' "コメントする" '{"replyId":"r_500"}'
rec_500="$(python3 -B "$YT" approval grant --from-board "$WORK/pr-acme-app-42.json" | jq -r '.granted')"
run_hook_payload stop-gate "$POST_CMD" "toolu_e1" >/dev/null
run_hook_payload stop-gate-failure "$POST_CMD" "toolu_e1" '{"hook_event_name":"PostToolUseFailure","error":"HTTP 500: Internal Server Error"}' >/dev/null
check "HTTP 500 は送信先が受け付けたか分からないので結果不明になる" "$(jq -r '.ops[0].state' "$WORK/approvals/$rec_500.json")" "unknown"

rm -f "$WORK/approvals/"*
echo release >"$WORK/base-ref.txt"
item_json "pr-acme-app-42" "https://github.com/acme/app/pull/42" "マージします" '["マージする","やめる"]' '{"マージする":{"action":"merge","target":"acme/app#42"}}' "マージする" \
  "{\"replyId\":\"r_base2\",\"state\":\"$SHA_42\",\"baseRefName\":\"main\"}"
check "ボードの項目に書いたマージ先（baseRefName）と今のマージ先が違えば、grant の時点で記録にならない" \
  "$(run_rc python3 -B "$YT" approval grant --from-board "$WORK/pr-acme-app-42.json")" "1"
rm -f "$WORK/base-ref.txt"

rm -f "$WORK/approvals/"*
git -C "$WORK/repo" remote set-url --add --push origin "https://github.com/acme/app.git"
git -C "$WORK/repo" remote set-url --add --push origin "https://github.com/other/mirror.git"
item_json "chat-fp-multi" "" "force push します" '["force push する","やめる"]' "{\"force push する\":{\"action\":\"force_push\",\"target\":\"$WORK/repo@feat/x\"}}" "force push する"
python3 -B "$YT" approval grant --from-board "$WORK/chat-fp-multi.json" >/dev/null 2>&1
check "origin の push 先が複数あるときの force push は、作業フォルダのパスの記録では通さない" \
  "$(run_bash_gate "git push --force-with-lease origin feat/x")" "ask"
git -C "$WORK/repo" config --unset-all remote.origin.pushurl

rm -f "$WORK/approvals/"*
item_json "issue-acme-app-8" "https://github.com/acme/app/issues/8" "設定を直して閉じます" '["直して閉じる","やめる"]' \
  "{\"直して閉じる\":[{\"action\":\"config_edit\",\"target\":\"$WORK/state\"},{\"action\":\"external_post\",\"target\":\"acme/app#8\",\"kind\":\"close\"}]}" "直して閉じる"
python3 -B "$YT" approval grant --from-board "$WORK/issue-acme-app-8.json" >/dev/null
check "設定編集（config_edit）を含む選択肢の close は、設定編集が済むのを待たずに通る" \
  "$(run_hook_payload stop-gate "gh issue close 8 -R acme/app" "toolu_k1")" "allow"

exit "$FAILED"
