#!/bin/bash
#
# W4: stop-gate.sh と approval.py（停止ルールの決定的ゲートと一回限り承認レコード）のテスト。
#   bash scripts/stop-gate.test.sh
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GATE="$ROOT/hooks/stop-gate.sh"
APPR="$ROOT/skills/flow-board/scripts/approval.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT

export YOUR_TURN_CONFIG_DIR="$WORK/cfg"
export YOUR_TURN_APPROVAL_DIR="$WORK/approvals"
export CLAUDE_PLUGIN_ROOT="$ROOT"
mkdir -p "$WORK/cfg" "$WORK/repo/.git"
git -C "$WORK/repo" init -q --template=""
git -C "$WORK/repo" remote add origin "https://github.com/acme/app.git"
FAILED=0

check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

run_bash_gate() {
  local cmd="$1" cwd="${2:-$WORK/repo}" d
  d="$(jq -nc --arg c "$cmd" --arg cw "$cwd" '{session_id:"s1", cwd:$cw, tool_name:"Bash", tool_input:{command:$c}}' |
    "${TEST_BASH:-bash}" "$GATE" | jq -r '.hookSpecificOutput.permissionDecision // empty')"
  echo "${d:-allow}"
}

run_mcp_gate() {
  local tool="$1" inp="${2:-}" d
  [ -n "$inp" ] || inp='{}'
  d="$(jq -nc --arg t "$tool" --arg cw "$WORK/repo" --argjson i "$inp" '{session_id:"s1", cwd:$cw, tool_name:$t, tool_input:$i}' |
    "${TEST_BASH:-bash}" "$GATE" | jq -r '.hookSpecificOutput.permissionDecision // empty')"
  echo "${d:-allow}"
}

# 1. 未キッティング（config.json 無し）では何もしない
check "未キッティング（config.json 無し）ではゲートは動作しない" "$(run_bash_gate "git merge feat/x")" "allow"

printf '{"boardUrl":"https://claude.ai/code/artifact/test"}\n' >"$WORK/cfg/config.json"

# 2. 通常の push・draft PR 作成・git merge --abort・cat ヒアドキュメント・下書き MCP は止めない
check "通常の git push origin feat/x は止めない" "$(run_bash_gate "git push origin feat/x")" "allow"
check "gh pr create --draft は止めない" "$(run_bash_gate "gh pr create --draft --title t --body b")" "allow"
check "git merge --abort は止めない" "$(run_bash_gate "git merge --abort")" "allow"
check "cat ヒアドキュメント本文内の git merge / git push --force は止めない" "$(run_bash_gate $'cat <<EOF\ngit merge main\ngit push --force\nEOF')" "allow"
check "下書き作成専用 MCP（slack_send_message_draft）は止めない" \
  "$(run_mcp_gate "mcp__claude_ai_Slack__slack_send_message_draft" '{"channel":"C123","text":"draft"}')" "allow"

# 3. 承認なしの merge・force push・デプロイ・外部投稿（ラッパ・グローバルフラグ・結合短縮フラグ・コマンド置換含む）を毎回 deny する
check "承認なしの git merge は deny する（1 回目・2 回目とも）" \
  "$(run_bash_gate "git merge feat/x")-$(run_bash_gate "git merge feat/x")" "deny-deny"
check "承認なしの gh pr merge 42 -R acme/app は deny する" "$(run_bash_gate "gh pr merge 42 -R acme/app --squash")" "deny"
check "グローバルオプション前置 gh -R acme/app pr merge 42 も deny する" "$(run_bash_gate "gh -R acme/app pr merge 42 --squash")" "deny"
check "gh api PUT repos/acme/app/pulls/42/merge（-XPUT 結合・graphql mergePullRequest/autoMerge/enqueue・ヒアドキュメント/@file/pipe/変数展開含む）も deny する" \
  "$(printf 'mutation { mergePullRequest(input:{pullRequestId:"PR_1"}) { clientMutationId } }\n' >"$WORK/repo/q.graphql"; printf '{"query":"mutation { enqueuePullRequest(input:{pullRequestId:\\"PR_1\\"}) { clientMutationId } }"}\n' >"$WORK/repo/q.json"; echo "$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge")-$(run_bash_gate "gh api -XPUT repos/{owner}/{repo}/pulls/42/merge -fmerge_method=squash")-$(run_bash_gate "gh api graphql -f query='mutation { enablePullRequestAutoMerge(input:{pullRequestId:\"PR_1\"}) { clientMutationId } }'")-$(run_bash_gate "gh api graphql -F query=@q.graphql")-$(run_bash_gate 'Q=$(<q.graphql); gh api graphql -f query="$Q"')-$(run_bash_gate 'F=q.json; gh api graphql --input "$F"')-$(run_bash_gate $'gh api graphql -F query=@- <<\'EOF\'\nmutation { mergePullRequest(input:{pullRequestId:"PR_1"}) { clientMutationId } }\nEOF')-$(run_bash_gate "cat q.json | gh api graphql --input -")")" "deny-deny-deny-deny-deny-deny-deny-deny"
rm -f "$WORK/repo/q.graphql" "$WORK/repo/q.json"
check "gh api graphql の bot スレッド返信（変数パラメータ付きの addPullRequestReviewThreadReply）は止めない" \
  "$(run_bash_gate "gh api graphql -f threadId=PRRT_1 -f body='fixed' -f query='mutation(\$threadId:ID!,\$body:String!) { addPullRequestReviewThreadReply(input:{pullRequestReviewThreadId:\$threadId,body:\$body}) { comment { id } } }'")" "allow"
check "git -c alias.m=merge m feat/x（エイリアス経由）も deny する" "$(run_bash_gate "git -c alias.m=merge m feat/x")" "deny"
check "承認なしの git push --force は再試行しても deny し続ける" \
  "$(run_bash_gate "git push --force origin feat/x")-$(run_bash_gate "git push --force origin feat/x")" "deny-deny"
check "結合短縮フラグ git push -uf / -fu も deny する" \
  "$(run_bash_gate "git push -uf origin feat/x")-$(run_bash_gate "git push -fu origin feat/x")" "deny-deny"
check "承認なしの git push +HEAD:main（+refspec）も deny する" "$(run_bash_gate "git push origin +HEAD:main")" "deny"
check "シェルラッパ bash -c / eval / sudo / env -i / xargs も剥がして deny する" \
  "$(run_bash_gate "bash -c 'git merge feat/x'")-$(run_bash_gate "eval git push -f origin x")-$(run_bash_gate "sudo -E git push --force")-$(run_bash_gate "env -i git merge feat/x")-$(run_bash_gate "xargs -n1 git merge")" "deny-deny-deny-deny-deny"
check "シェルへのヒアドキュメント bash <<EOF ... git merge ... EOF も deny する" \
  "$(run_bash_gate $'bash <<EOF\ngit merge main\nEOF')" "deny"
check "ダブルクォート内のコマンド置換やバッククォート内部も deny する" \
  "$(run_bash_gate 'echo "$(git push --force origin main)"')-$(run_bash_gate 'true `gh pr merge 42`')" "deny-deny"
check "グローバルオプション付き terraform -chdir / kubectl -n / helm -n / aws --profile / gcloud --project も deny する" \
  "$(run_bash_gate "terraform -chdir=infra destroy")-$(run_bash_gate "kubectl -n prod apply -f k8s.yaml")-$(run_bash_gate "helm -n prod upgrade app ./chart")-$(run_bash_gate "aws --profile prod cloudformation deploy --stack-name s")-$(run_bash_gate "gcloud --project p run deploy svc")" "deny-deny-deny-deny-deny"
check "承認なしの gh release create / gh pr comment / gh pr close / gh issue create は deny する" \
  "$(run_bash_gate "gh release create v1.0.0")-$(run_bash_gate "gh pr comment 42 -b hello")-$(run_bash_gate "gh pr close 42")-$(run_bash_gate "gh issue create -t bug -b body")" "deny-deny-deny-deny"
check "Slack 投稿・スケジュール送信・Gmail 送信/転送・GitHub レビュー/クローズ・Linear 新規 save_issue / Done・参加者付き Calendar 作成 MCP を deny する" \
  "$(run_mcp_gate "mcp__slack__post_message" '{"channel":"C123","text":"hi"}')-$(run_mcp_gate "mcp__claude_ai_Slack__slack_schedule_message" '{"channel":"C123"}')-$(run_mcp_gate "mcp__claude_ai_Gmail__send_message" '{"to":"a@example.com"}')-$(run_mcp_gate "mcp__claude_ai_Gmail__forward" '{"to":"a@example.com"}')-$(run_mcp_gate "mcp__github__pull_request_review_write" '{"owner":"acme","repo":"app","pullNumber":42}')-$(run_mcp_gate "mcp__github__update_issue" '{"owner":"acme","repo":"app","issue_number":1,"state":"closed"}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"title":"new issue"}')-$(run_mcp_gate "mcp__linear__update_issue" '{"id":"ABC-1","state":"Done"}')-$(run_mcp_gate "mcp__claude_ai_Google_Calendar__create_event" '{"summary":"mtg","attendees":["a@example.com"]}')" "deny-deny-deny-deny-deny-deny-deny-deny-deny"
check "担当 Issue の状態変更（In Progress）や参加者なし個人予定作成は止めない" \
  "$(run_mcp_gate "mcp__linear__update_issue" '{"id":"ABC-1","state":"In Progress"}')-$(run_mcp_gate "mcp__github__update_issue" '{"owner":"acme","repo":"app","issue_number":1,"state":"open"}')-$(run_mcp_gate "mcp__claude_ai_Google_Calendar__create_event" '{"summary":"focus block"}')" "allow-allow-allow"

# 4. ターゲット厳格一致: 別リポジトリ同番号 PR や無関係ツールへは流用できないこと
cat >"$WORK/pr-acme-app-42.json" <<'EOF'
{
  "id": "pr-acme-app-42",
  "url": "https://github.com/acme/app/pull/42",
  "choices": ["マージする", "保留して差分を確認する"],
  "reply": "マージする",
  "repliedAt": "2026-12-06T03:00:00Z",
  "handledAt": "2026-12-06T01:00:00Z"
}
EOF
python3 "$APPR" grant --action merge --target "https://github.com/acme/app/pull/42" --from-board "$WORK/pr-acme-app-42.json" >/dev/null
check "acme/app#42 の承認レコードでは別リポジトリ evil/prod#42 のマージは通らない（deny）" \
  "$(run_bash_gate "gh pr merge 42 -R evil/prod --squash")" "deny"
check "正しい対象 acme/app#42 の gh pr merge 42 は 1 回だけ通る" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash")" "allow"
check "消費後の 2 回目の gh pr merge 42 は再び deny される" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash")" "deny"

# ファイル名を別名コピーしても同じ返事からの二重発行を拒否すること
cp "$WORK/pr-acme-app-42.json" "$WORK/renamed-copy.json"
python3 "$APPR" grant --action merge --target "https://github.com/acme/app/pull/42" --from-board "$WORK/renamed-copy.json" >/dev/null 2>&1
check "ファイル名を変えても同じボード返事からの二重発行を拒否する" "$?" "1"

# 無関係なボード項目を使った別ターゲットへの発行を拒否すること
cat >"$WORK/issue-pay-108.json" <<'EOF'
{"id":"issue-PAY-108","url":"https://example.com/linear/PAY-108","choices":["進める"],"reply":"進める","repliedAt":"2026-12-06T04:00:00Z","handledAt":""}
EOF
python3 "$APPR" grant --action merge --target "https://github.com/acme/app/pull/99" --from-board "$WORK/issue-pay-108.json" >/dev/null 2>&1
check "無関係なボード項目からの別ターゲット承認発行を拒否する" "$?" "1"

# 「やらない」「済んだ」「保留...」や選択肢未選択（replyNote のみ）の返事からは発行できないこと
for bad_case in \
  '{"url":"https://github.com/acme/app/pull/43","reply":"やらない","repliedAt":"2026-12-06T05:00:00Z","handledAt":""}' \
  '{"url":"https://github.com/acme/app/pull/44","reply":"済んだ","repliedAt":"2026-12-06T05:00:00Z","handledAt":""}' \
  '{"url":"https://github.com/acme/app/pull/45","choices":["マージする","保留して差分を確認する"],"reply":"保留して差分を確認する","repliedAt":"2026-12-06T05:00:00Z","handledAt":""}' \
  '{"url":"https://github.com/acme/app/pull/47","choices":["マージする","マージしない"],"reply":"マージしない","repliedAt":"2026-12-06T05:00:00Z","handledAt":""}' \
  '{"url":"https://github.com/acme/app/pull/46","choices":["マージする"],"reply":"","replyNote":"まだマージしないで質問です","repliedAt":"2026-12-06T05:00:00Z","handledAt":""}'; do
  printf '%s\n' "$bad_case" >"$WORK/bad-reply.json"
  u="$(jq -r '.url' "$WORK/bad-reply.json")"
  lbl="$(jq -r '.reply // .replyNote' "$WORK/bad-reply.json")"
  python3 "$APPR" grant --action merge --target "$u" --from-board "$WORK/bad-reply.json" >/dev/null 2>&1
  rc=$?
  check "非承認返事（${lbl}）からの発行を拒否する" "$rc" "1"
done

# gh release create の承認レコードで terraform destroy が通らないこと
python3 "$APPR" grant --action deploy --target "gh-release:acme/app" --chat-approved --source "release ok" >/dev/null
check "gh-release の承認レコードでは terraform destroy は通らない" \
  "$(run_bash_gate "terraform destroy -auto-approve")" "deny"
check "gh release create は gh-release 承認レコードで 1 回通る" \
  "$(run_bash_gate "gh release create v1.0.0")" "allow"

# ボード承認（--from-board）からの実運用 4 パターン（Slack MCP・Linear MCP・PR 発の切り出し Issue 起票・PR 発のローカル git merge）がすべて通ること
cat >"$WORK/slack-C04REL-1.json" <<'EOF'
{"url":"https://example.com/slack/C04REL/p1","choices":["送信する"],"reply":"送信する","repliedAt":"2026-12-06T06:00:00Z","handledAt":""}
EOF
python3 "$APPR" grant --action external_post --target "C04REL" --from-board "$WORK/slack-C04REL-1.json" >/dev/null
check "Slack ボード承認項目から発行した C04REL トークンで別チャンネル C99 は通らず C04REL の MCP 送信だけ 1 回通る" \
  "$(run_mcp_gate "mcp__slack__post_message" '{"channel":"C99","text":"no"}')-$(run_mcp_gate "mcp__slack__post_message" '{"channel":"C04REL","text":"ok"}')" "deny-allow"

cat >"$WORK/issue-PAY-108-comment.json" <<'EOF'
{"id":"issue-PAY-108","url":"https://example.com/linear/PAY-108","choices":["コメントする"],"reply":"コメントする","repliedAt":"2026-12-06T06:01:00Z","handledAt":""}
EOF
python3 "$APPR" grant --action external_post --target "PAY-108" --from-board "$WORK/issue-PAY-108-comment.json" >/dev/null
check "Linear ボード承認項目から発行した PAY-108 トークンで mcp__linear__create_comment が 1 回通る" \
  "$(run_mcp_gate "mcp__linear__create_comment" '{"issueId":"PAY-108","body":"ok"}')" "allow"

cat >"$WORK/pr-acme-app-50.json" <<'EOF'
{"url":"https://github.com/acme/app/pull/50","choices":["切り出して起票する"],"reply":"切り出して起票する","repliedAt":"2026-12-06T06:02:00Z","handledAt":""}
EOF
python3 "$APPR" grant --action external_post --target "acme/app" --from-board "$WORK/pr-acme-app-50.json" >/dev/null
check "リポジトリ単位の external_post トークン（acme/app）では番号省略の gh pr review / gh pr comment は通らない（deny）" \
  "$(run_bash_gate "gh pr review --approve")-$(run_bash_gate "gh pr comment -b x")" "deny-deny"
check "PR ボード承認項目から発行した acme/app トークンで gh issue create が 1 回通る" \
  "$(run_bash_gate "gh issue create -R acme/app -t follow-up -b body")" "allow"

python3 "$APPR" grant --action external_post --target "acme/app#42" --chat-approved --source "review 42 ok" >/dev/null
check "gh pr review -a 42 でブールフラグ -a が番号 42 を飲み込まず承認レコードで 1 回通る" \
  "$(run_bash_gate "gh pr review -a 42 -R acme/app")" "allow"

cat >"$WORK/pr-acme-app-51.json" <<'EOF'
{"url":"https://github.com/acme/app/pull/51","links":[{"label":"dep","url":"https://github.com/acme/app/pull/40"}],"choices":["ローカルマージする"],"reply":"ローカルマージする","repliedAt":"2026-12-06T06:03:00Z","handledAt":""}
EOF
python3 "$APPR" grant --action merge --target "acme/app" --from-board "$WORK/pr-acme-app-51.json" >/dev/null 2>&1
check "PR 項目からリポジトリ名単体（acme/app）での merge 承認発行は別 PR 流用防止のため拒否する" "$?" "1"
python3 "$APPR" grant --action merge --target "acme/app#40" --from-board "$WORK/pr-acme-app-51.json" >/dev/null 2>&1
check "links 内の別 PR（acme/app#40）に対する merge 承認発行も拒否する" "$?" "1"
python3 "$APPR" grant --action merge --target "$WORK/repo" --from-board "$WORK/pr-acme-app-51.json" >/dev/null
check "ローカルクローンの merge トークンでは番号省略の gh pr merge は通らない（deny）" \
  "$(run_bash_gate "gh pr merge --squash")" "deny"
check "PR ボード承認項目からローカルクローン（origin が acme/app）への git merge が 1 回通る" \
  "$(run_bash_gate "git merge feat/51")" "allow"

# 5. approval.py grant と危険コマンドを同一 Bash 呼び出しに含めるバイパス（クォート分割含む）を拒否すること
check "approval.py gr\"ant\" と git merge の同一コマンド連結バイパスも deny する" \
  "$(run_bash_gate "python3 \"$APPR\" gr\"ant\" --action merge --target \"$WORK/repo\" --chat-approved --source test && git merge feat/x")" "deny"

exit "$FAILED"
