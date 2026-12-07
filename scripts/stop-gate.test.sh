#!/bin/bash
#
# W4: stop-gate.sh と approval.py（停止ルールの決定的ゲートと一回限り承認レコード）のテスト。
#   bash scripts/stop-gate.test.sh
set -u
unset CDPATH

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
mkdir -p "$WORK/cfg" "$WORK/repo/.git" "$WORK/bin"
git -C "$WORK/repo" init -q --template=""
git -C "$WORK/repo" remote add origin "https://github.com/acme/app.git"

SHA_42="8a3d10c4a1b2c3d4e5f60718293a4b5c6d7e8f90"
SHA_42_MOVED="ffffffff11111111222222223333333344444444"
SHA_12="12121212a1b2c3d4e5f60718293a4b5c6d7e8f90"
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": "$SHA_42",
  "acme/web-app#12": "$SHA_12"
}
EOF
cat >"$WORK/bin/gh" <<'EOF'
#!/bin/bash
set -u
STATE_FILE="${MOCK_GH_HEADS_FILE:-}"
if [ "${MOCK_GH_FAIL:-0}" = "1" ]; then
  exit 1
fi
if [ "${1:-}" = "api" ]; then
  ep=""
  for arg in "${@:2}"; do
    case "$arg" in
      -*) ;;
      repos/*/pulls/*) ep="$arg"; break ;;
    esac
  done
  if [[ "$ep" =~ ^repos/([^/]+)/([^/]+)/pulls/([0-9]+)$ ]] && [ -f "$STATE_FILE" ]; then
    key="$(printf '%s/%s#%s' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" | tr '[:upper:]' '[:lower:]')"
    sha="$(jq -r --arg k "$key" '.[$k] // empty' "$STATE_FILE" 2>/dev/null)"
    if [ -n "$sha" ]; then
      printf '%s\n' "$sha"
      exit 0
    fi
  fi
fi
exit 1
EOF
chmod +x "$WORK/bin/gh"
export MOCK_GH_HEADS_FILE="$WORK/gh-pr-heads.json"
export PATH="$WORK/bin:$PATH"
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

# 4. ターゲット厳格一致・PR head SHA 束縛: 別リポジトリ同番号 PR・--match-head-commit 欠落・承認後の追加 push へは流用できないこと
cat >"$WORK/pr-acme-app-42.json" <<EOF
{
  "id": "pr-acme-app-42",
  "url": "https://github.com/acme/app/pull/42",
  "state": "$SHA_42",
  "choices": ["マージする", "保留して差分を確認する"],
  "reply": "マージする",
  "repliedAt": "2026-12-06T03:00:00Z",
  "handledAt": "2026-12-06T01:00:00Z"
}
EOF
python3 "$APPR" grant --action merge --target "https://github.com/acme/app/pull/42" --from-board "$WORK/pr-acme-app-42.json" >/dev/null
check "acme/app#42 の承認レコードでは別リポジトリ evil/prod#42 のマージは通らない（deny）" \
  "$(run_bash_gate "gh pr merge 42 -R evil/prod --squash --match-head-commit $SHA_42")" "deny"
check "--match-head-commit を省略した gh pr merge 42 は承認トークンがあっても deny される（トークンは温存）" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash")" "deny"
check "異なる SHA を渡した gh pr merge 42 --match-head-commit は deny される" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42_MOVED")" "deny"
check "--auto を付けた gh pr merge 42 は将来の別コミット自動マージ防止のため deny される" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --auto --match-head-commit $SHA_42")" "deny"
check "gh api で現在 head を検証できない障害時はフェイルクローズ（deny）になる" \
  "$(MOCK_GH_FAIL=1 run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "deny"
check "正しい対象かつ一致する --match-head-commit 付きの gh pr merge 42 は 1 回だけ通る" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "allow"
check "消費後の 2 回目の gh pr merge 42 は再び deny される" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "deny"

# 承認トークン発行後に通常 push で PR の head SHA が動いたケース（敵対的監査指摘の核心テスト）
cat >"$WORK/pr-acme-app-42-move.json" <<EOF
{
  "id": "pr-acme-app-42",
  "url": "https://github.com/acme/app/pull/42",
  "state": "$SHA_42",
  "choices": ["マージする"],
  "reply": "マージする",
  "repliedAt": "2026-12-06T03:10:00Z",
  "handledAt": "2026-12-06T03:00:00Z"
}
EOF
python3 "$APPR" grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42-move.json" >/dev/null
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": "$SHA_42_MOVED",
  "acme/web-app#12": "$SHA_12"
}
EOF
MCP_MERGE_42_JSON="$(jq -nc --arg s "$SHA_42" '{owner:"acme",repo:"app",pullNumber:42,sha:$s}')"
check "トークン発行後に PR head が動いたら旧 SHA・新 SHA・gh api・MCP いずれでもトークン消費が deny される" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")-$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42_MOVED")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge -f sha=$SHA_42")-$(run_mcp_gate "mcp__github__merge_pull_request" "$MCP_MERGE_42_JSON")" \
  "deny-deny-deny-deny"

# ボード返事後に PR head が動いていた場合、grant 自体も拒否されること
cat >"$WORK/pr-acme-app-42-premove.json" <<EOF
{
  "id": "pr-acme-app-42",
  "url": "https://github.com/acme/app/pull/42",
  "state": "$SHA_42",
  "choices": ["マージする"],
  "reply": "マージする",
  "repliedAt": "2026-12-06T03:20:00Z",
  "handledAt": "2026-12-06T03:10:00Z"
}
EOF
python3 "$APPR" grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42-premove.json" >/dev/null 2>&1
check "ボード返事時点の state と現在 PR head が食い違う場合は grant 自体を拒否する" "$?" "1"

# PR head を戻し、gh api PUT pulls/42/merge と MCP merge_pull_request でも sha 指定一致時のみ通ることを確認
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": "$SHA_42",
  "acme/web-app#12": "$SHA_12"
}
EOF
python3 "$APPR" grant --action merge --target "acme/app#42" --chat-approved --source "api merge ok" --head-sha "$SHA_42" >/dev/null
check "gh api PUT repos/acme/app/pulls/42/merge は sha 未指定では deny され、一致する -f sha= 付きで 1 回通る" \
  "$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge -f sha=$SHA_42")" \
  "deny-allow-deny"
python3 "$APPR" grant --action merge --target "acme/app#42" --chat-approved --source "mcp merge ok" --head-sha "$SHA_42" >/dev/null
check "mcp__github__merge_pull_request も sha 未指定では deny され、一致する sha 付きで 1 回だけ通る" \
  "$(run_mcp_gate "mcp__github__merge_pull_request" '{"owner":"acme","repo":"app","pullNumber":42}')-$(run_mcp_gate "mcp__github__merge_pull_request" "$MCP_MERGE_42_JSON")-$(run_mcp_gate "mcp__github__merge_pull_request" "$MCP_MERGE_42_JSON")" \
  "deny-allow-deny"
# 二重発行防止テスト用に pr-acme-app-42.json の使用履歴を再登録
python3 "$APPR" grant --action merge --target "https://github.com/acme/app/pull/42" --from-board "$WORK/pr-acme-app-42.json" >/dev/null
rm -f "$WORK/approvals"/*.json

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

cat >"$WORK/issue-ABC-298-done.json" <<'EOF'
{"id":"issue-ABC-298","url":"https://example.com/linear/ABC-298","choices":["Done にする"],"reply":"Done にする","repliedAt":"2026-12-06T06:01:30Z","handledAt":""}
EOF
python3 "$APPR" grant --action external_post --target "ABC-298" --from-board "$WORK/issue-ABC-298-done.json" >/dev/null
check "Linear ボード承認項目から発行した ABC-298 トークンで、id で渡す save_issue（Done）は別の Issue では通らず ABC-298 だけ 1 回通る" \
  "$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"ABC-999","state":"Done"}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"ABC-298","state":"Done"}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"ABC-298","state":"Done"}')" "deny-allow-deny"
python3 "$APPR" grant --action external_post --target "mcp__claude_ai_Linear__save_issue" --chat-approved --source "tool-name token" >/dev/null
check "ツール名で出した承認では、既存の Issue を Done にする save_issue は通らない" \
  "$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"ABC-300","state":"Done"}')" "deny"
python3 "$APPR" grant --action external_post --target "ABC-298" --from-board "$WORK/issue-ABC-298-done.json" >/dev/null
check "ABC-298 の承認は、id が別の Issue で issueId や url に ABC-298 を添えた save_issue（Done）には使われない" \
  "$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"ABC-999","issueId":"ABC-298","url":"https://example.com/linear/ABC-298","state":"Done"}')" "deny"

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
{"url":"https://github.com/acme/app/pull/51","links":[{"label":"dep","url":"https://github.com/acme/app/pull/40"},{"label":"ext","url":"https://github.com/other/dep/pull/9"}],"choices":["ローカルマージする"],"reply":"ローカルマージする","repliedAt":"2026-12-06T06:03:00Z","handledAt":""}
EOF
mkdir -p "$WORK/evil_repo/sub" "$WORK/repo_clone2" "$WORK/repo/sub"
git -C "$WORK/evil_repo" init -q --template=""
git -C "$WORK/evil_repo" remote add origin "https://github.com/evil/prod.git"
git -C "$WORK/repo_clone2" init -q --template=""
git -C "$WORK/repo_clone2" remote add origin "https://github.com/acme/app.git"

python3 "$APPR" grant --action merge --target "feat/51" --chat-approved --source "branch only" >/dev/null 2>&1
check "ブランチ名単体（feat/51）での merge 承認発行は別リポジトリ流用防止のため拒否する" "$?" "1"
python3 "$APPR" grant --action merge --target "acme/app" --from-board "$WORK/pr-acme-app-51.json" >/dev/null 2>&1
check "PR 項目からリポジトリ名単体（acme/app）での merge 承認発行は別 PR 流用防止のため拒否する" "$?" "1"
python3 "$APPR" grant --action merge --target "$WORK/repo" --from-board "$WORK/pr-acme-app-51.json" >/dev/null 2>&1
check "ブランチ指定のないリポジトリパス単体（\$WORK/repo）での merge 承認発行も拒否する" "$?" "1"
python3 "$APPR" grant --action merge --target "acme/app#40" --from-board "$WORK/pr-acme-app-51.json" >/dev/null 2>&1
check "links 内の別 PR（acme/app#40）に対する merge 承認発行も拒否する" "$?" "1"
python3 "$APPR" grant --action merge --target "other/dep@feat/51" --from-board "$WORK/pr-acme-app-51.json" >/dev/null 2>&1
check "links 内の別リポジトリ（other/dep@feat/51）に対するローカル merge 承認発行も拒否する" "$?" "1"
python3 "$APPR" grant --action merge --target "$WORK/evil_repo@feat/51" --from-board "$WORK/pr-acme-app-51.json" >/dev/null 2>&1
check "origin が異なる別クローン（\$WORK/evil_repo@feat/51）に対する merge 承認発行も拒否する" "$?" "1"

python3 "$APPR" grant --action merge --target "acme/app@feat/51" --from-board "$WORK/pr-acme-app-51.json" >/dev/null
check "acme/app@feat/51 のトークンでは別リポジトリ（evil/prod）での同名ブランチ git merge は通らない（cwd / cd / cd||exit / { cd; } / if-then cd / builtin cd / chdir / 2引数cd / pipe cd / コメント引用符 / redir cd / eval cd / export GIT_DIR / CDPATH cd / env -C / -C / GIT_DIR+WT すべて deny）" \
  "$(run_bash_gate "git merge feat/51" "$WORK/evil_repo")-$(run_bash_gate "cd \"$WORK/evil_repo\" && git merge feat/51" "$WORK/repo")-$(run_bash_gate "cd \"$WORK/evil_repo\" || exit 1; git merge feat/51" "$WORK/repo")-$(run_bash_gate "{ cd \"$WORK/evil_repo\" && git merge feat/51; }" "$WORK/repo")-$(run_bash_gate "if true; then cd \"$WORK/evil_repo\" && git merge feat/51; fi" "$WORK/repo")-$(run_bash_gate "builtin cd \"$WORK/evil_repo\" && git merge feat/51" "$WORK/repo")-$(run_bash_gate "chdir \"$WORK/evil_repo\"; git merge feat/51" "$WORK/repo")-$(run_bash_gate "cd \"$WORK/repo\" \"$WORK/evil_repo\" && git merge feat/51" "$WORK/repo")-$(run_bash_gate "true | cd \"$WORK/evil_repo\"; git merge feat/51" "$WORK/repo")-$(run_bash_gate $'true # it\'s\ncd "'"$WORK/evil_repo"$'"\ntrue # \'\ngit merge feat/51' "$WORK/repo")-$(run_bash_gate ">/dev/null cd \"$WORK/evil_repo\" && git merge feat/51" "$WORK/repo")-$(run_bash_gate "eval cd \"$WORK/evil_repo\"; git merge feat/51" "$WORK/repo")-$(run_bash_gate "export GIT_DIR=\"$WORK/evil_repo/.git\" && git merge feat/51" "$WORK/repo")-$(run_bash_gate "CDPATH=\"$WORK/evil_repo\" cd sub && git merge feat/51" "$WORK/repo")-$(run_bash_gate "CDPATH=\"$WORK/evil_repo\" FOO=1 && cd sub && git merge feat/51" "$WORK/repo")-$(run_bash_gate "env -C\"$WORK/evil_repo\" git merge feat/51" "$WORK/repo")-$(run_bash_gate "GIT_DIR=.git git -C \"$WORK/evil_repo\" merge feat/51" "$WORK/repo")-$(run_bash_gate "GIT_DIR=\"$WORK/evil_repo/.git\" GIT_WORK_TREE=\"$WORK/repo\" git merge feat/51" "$WORK/repo")-$(run_bash_gate "(cd \"$WORK/repo\" && true); git merge feat/51" "$WORK/evil_repo")-$(run_bash_gate "false && cd \"$WORK/repo\"; git merge feat/51" "$WORK/evil_repo")-$(run_bash_gate "git -C \"$WORK/evil_repo\" merge feat/51" "$WORK/repo")-$(run_bash_gate "git -C\"$WORK/evil_repo\" merge feat/51" "$WORK/repo")-$(run_bash_gate "GIT_DIR=\"$WORK/evil_repo/.git\" GIT_WORK_TREE=\"$WORK/evil_repo\" git merge feat/51" "$WORK/repo")" \
  "deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny"
check "acme/app@feat/51 のトークンでは別大文字小文字（Feat/51）・省略 merge・git merge -・複数 ref・!alias・gh pr merge は通らない（deny）" \
  "$(run_bash_gate "git merge Feat/51")-$(run_bash_gate "git merge")-$(run_bash_gate "git merge -")-$(run_bash_gate "git merge feat/51 -")-$(run_bash_gate "git merge feat/51 feat/99")-$(run_bash_gate "git -c alias.m='!git merge feat/99' m")-$(run_bash_gate "gh pr merge --squash")-$(run_bash_gate "gh pr merge acme/app@feat/51")" \
  "deny-deny-deny-deny-deny-deny-deny-deny"
check "git merge -m --abort feat/99 および git merge -qm --abort feat/99 は --abort 中断扱いにならず deny される" \
  "$(run_bash_gate "git merge -m --abort feat/99")-$(run_bash_gate "git merge -qm --abort feat/99")" "deny-deny"
check "PR ボード承認項目から発行した acme/app@feat/51 トークンで cd <repo> || exit 1 後の > 付きメッセージ git merge が 1 回だけ通る" \
  "$(run_bash_gate "cd \"$WORK/repo/sub\" || exit 1; git -C '' merge -qm '>Merge 51' feat/51" "$WORK")-$(run_bash_gate "git merge feat/51" "$WORK/repo/sub")" "allow-deny"

mkdir -p "$WORK/not_a_git_dir"
python3 "$APPR" grant --action merge --target "$WORK/not_a_git_dir@feat/51" --chat-approved --source "not git" >/dev/null 2>&1
check "Git リポジトリ外のディレクトリ（\$WORK/not_a_git_dir@feat/51）への merge 承認発行を拒否する" "$?" "1"

cat >"$WORK/pr-nourl-acme-app-60.json" <<'EOF'
{"id":"pr-acme-app-60","choices":["送信"],"reply":"送信","repliedAt":"2026-12-06T06:05:00Z","handledAt":""}
EOF
python3 "$APPR" grant --action external_post --target "C0EVIL" --from-board "$WORK/pr-nourl-acme-app-60.json" >/dev/null 2>&1
check "url の無い pr-* 項目でも doc_id スコープ照合が働き無関係ターゲット（C0EVIL）を拒否する" "$?" "1"

python3 "$APPR" grant --action force_push --target "feat/x" --chat-approved --source "bare ref" >/dev/null 2>&1
check "ブランチ名単体（feat/x）での force_push 承認発行は別リポジトリ流用防止のため拒否する" "$?" "1"
python3 "$APPR" grant --action force_push --target "origin" --chat-approved --source "bare remote" >/dev/null 2>&1
check "リモート名単体（origin）での force_push 承認発行を拒否する" "$?" "1"
python3 "$APPR" grant --action force_push --target "$WORK/repo" --chat-approved --source "repo only" >/dev/null 2>&1
check "ブランチ指定のないリポジトリパス単体（\$WORK/repo）での force_push 承認発行も拒否する" "$?" "1"
python3 "$APPR" grant --action force_push --target "acme/app@HEAD" --chat-approved --source "head ref" >/dev/null 2>&1
check "現在ブランチ依存の HEAD / @ / @{-1} / 生 OID / 非Gitディレクトリへの force_push 承認発行を拒否する" \
  "$?-$(python3 "$APPR" grant --action force_push --target "acme/app@@" --chat-approved --source x >/dev/null 2>&1; echo $?)-$(python3 "$APPR" grant --action force_push --target "acme/app@@{-1}" --chat-approved --source x >/dev/null 2>&1; echo $?)-$(python3 "$APPR" grant --action force_push --target "acme/app@deadbeef" --chat-approved --source x >/dev/null 2>&1; echo $?)-$(python3 "$APPR" grant --action force_push --target "$WORK/not_a_git_dir@feat/x" --chat-approved --source x >/dev/null 2>&1; echo $?)" \
  "1-1-1-1-1"

fp_tree="$(git -C "$WORK/repo" write-tree)"
fp_commit="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com git -C "$WORK/repo" commit-tree "$fp_tree" -m init)"
git -C "$WORK/repo" update-ref refs/heads/feat/70 "$fp_commit"
git -C "$WORK/repo" update-ref refs/heads/feat/71 "$fp_commit"
fp_tree2="$(git -C "$WORK/repo_clone2" write-tree)"
fp_commit2="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com git -C "$WORK/repo_clone2" commit-tree "$fp_tree2" -m init)"
git -C "$WORK/repo_clone2" update-ref refs/heads/feat/71 "$fp_commit2"

cat >"$WORK/pr-fp-nobranch-70.json" <<'EOF'
{"url":"https://github.com/acme/app/pull/70","choices":["force push する"],"reply":"force push する","repliedAt":"2026-12-06T06:06:30Z","handledAt":""}
EOF
python3 "$APPR" grant --action force_push --target "acme/app@main" --from-board "$WORK/pr-fp-nobranch-70.json" >/dev/null 2>&1
check "headRefName / branch も本文明記も無いボード項目からは force_push 承認発行を拒否する" "$?" "1"

cat >"$WORK/pr-fp-ambig-fork-70.json" <<'EOF'
{"url":"https://github.com/acme/app/pull/70","headRefName":"feat/70","choices":["force push する"],"reply":"force push する","repliedAt":"2026-12-06T06:06:45Z","handledAt":""}
EOF
python3 "$APPR" grant --action force_push --target "acme/app@feat/70" --from-board "$WORK/pr-fp-ambig-fork-70.json" >/dev/null 2>&1
check "headRepository も isCrossRepository=false も本文明記も無い PR 項目からは fork 誤発行防止のため拒否する" "$?" "1"

cat >"$WORK/pr-fp-acme-app-70.json" <<'EOF'
{"url":"https://github.com/acme/app/pull/70","ask":"acme/app@feat/70 へ rebase 後の force push を実行してよいですか？","headRefName":"feat/70","isCrossRepository":false,"links":[{"label":"ext","url":"https://github.com/other/dep/pull/9"}],"choices":["force push する"],"reply":"force push する","repliedAt":"2026-12-06T06:07:00Z","handledAt":""}
EOF
python3 "$APPR" grant --action force_push --target "other/dep@feat/70" --from-board "$WORK/pr-fp-acme-app-70.json" >/dev/null 2>&1
check "links 内の別リポジトリ（other/dep@feat/70）に対する force_push 承認発行を拒否する" "$?" "1"
python3 "$APPR" grant --action force_push --target "acme/app@main" --from-board "$WORK/pr-fp-acme-app-70.json" >/dev/null 2>&1
check "ボード項目の headRefName（feat/70）と異なるブランチ（main）への force_push 承認発行を拒否する" "$?" "1"
python3 "$APPR" grant --action force_push --target "acme/app@feat/70" --from-board "$WORK/pr-fp-acme-app-70.json" >/dev/null
check "acme/app@feat/70 の force_push トークンでは別リポジトリ・別宛先URL・-c include.path・値省略 -c push.followTags・同一呼び出しファイル書込・HOME/XDG/GIT_CONFIG_GLOBAL・xargs・submodule.recurse・非修飾コロン宛先・--follow-tags・別ブランチ・削除・タグ・mirror はすべて deny する" \
  "$(run_bash_gate "git push --force origin feat/70" "$WORK/evil_repo")-$(run_bash_gate "cd \"$WORK/evil_repo\" && git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate 'E='"$WORK/evil_repo"'; git -C "$E" push --force origin feat/70' "$WORK/repo")-$(run_bash_gate "git push --force https://github.com/evil/prod.git feat/70" "$WORK/repo")-$(run_bash_gate "git -C \"$WORK/evil_repo\" push --force https://github.com/acme/app.git HEAD:refs/heads/feat/70" "$WORK/evil_repo")-$(run_bash_gate "git -c remote.origin.pushurl=https://github.com/evil/prod.git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "git -c include.path=\"$WORK/evil.cfg\" push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "git -c push.followTags push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "printf 'x\n' >> \"$WORK/evil.cfg\" && git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "HOME=\"$WORK\" git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "XDG_CONFIG_HOME=\"$WORK\" git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "GIT_CONFIG_GLOBAL=\"$WORK/evil.cfg\" git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "git remote set-url --push origin https://github.com/evil/prod.git && git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=remote.origin.pushurl GIT_CONFIG_VALUE_0=https://github.com/evil/prod.git git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "echo --force origin feat/70 | xargs git push" "$WORK/repo")-$(run_bash_gate "git push --force origin HEAD:feat/70" "$WORK/repo")-$(run_bash_gate "git push --force --follow-tags origin feat/70" "$WORK/repo")-$(run_bash_gate "git push --force origin main" "$WORK/repo")-$(run_bash_gate "git push --force origin Feat/70" "$WORK/repo")-$(run_bash_gate "git push --force origin HEAD" "$WORK/repo")-$(run_bash_gate "git push --force origin" "$WORK/repo")-$(run_bash_gate "git push --force origin :refs/heads/feat/70" "$WORK/repo")-$(run_bash_gate "git push --force origin HEAD:refs/tags/feat/70" "$WORK/repo")-$(run_bash_gate "git push --force-w origin feat/70" "$WORK/repo")-$(run_bash_gate "git push --force-with-lease=main:deadbeef origin feat/70" "$WORK/repo")-$(run_bash_gate "git push --mirror origin" "$WORK/repo")" \
  "deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny"
git -C "$WORK/repo" config remote.origin.mirror true
check "remote.origin.mirror=true が設定されたリポジトリでは -f 無しの git push origin も force_push として deny する" \
  "$(run_bash_gate "git push origin" "$WORK/repo")" "deny"
git -C "$WORK/repo" config --unset remote.origin.mirror
git -C "$WORK/repo" config submodule.recurse true
check "submodule.recurse=true が設定されたリポジトリでは --no-recurse-submodules 無しの force push を deny する" \
  "$(run_bash_gate "git push --force origin feat/70" "$WORK/repo")" "deny"
git -C "$WORK/repo" config --unset submodule.recurse
git -C "$WORK/repo" config "url./tmp/space dir/.pushInsteadOf" "https://github.com/acme/"
check "空白を含む url.<base>.pushInsteadOf で別パスへ書き換わる直 URL force push も deny する" \
  "$(run_bash_gate "git push --force https://github.com/acme/app.git HEAD:refs/heads/feat/70" "$WORK/repo")" "deny"
git -C "$WORK/repo" config --unset "url./tmp/space dir/.pushInsteadOf"
git -C "$WORK/repo" config alias.pf "push --force-with-lease"
git -C "$WORK/repo" config push.default upstream
git -C "$WORK/repo" config "branch.feat/70.merge" "refs/heads/main"
git -C "$WORK/repo" config remote.backup.mirror true
check "多段alias・先頭フラグ/入れ子-c付きalias・設定alias・-c remote.origin.mirror・env -i・前置HOME代入・push.default=upstream 別上流は deny し、無関係 backup remote の mirror は通常 push を止めない" \
  "$(run_bash_gate "git -c alias.a=b -c alias.b='push --force origin main' a" "$WORK/repo")-$(run_bash_gate "git -c alias.p='-p push --force origin main' p" "$WORK/repo")-$(run_bash_gate "git -c alias.p='-c remote.origin.mirror push origin main' p" "$WORK/repo")-$(run_bash_gate "git -c alias.a='-c alias.b=\"push --force origin main\" b' a" "$WORK/repo")-$(run_bash_gate "git pf origin main" "$WORK/repo")-$(run_bash_gate "git -c remote.origin.mirror push origin" "$WORK/repo")-$(run_bash_gate "env -i git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "HOME=\"$WORK\"; git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "git push origin feat/x" "$WORK/repo")" \
  "deny-deny-deny-deny-deny-deny-deny-deny-deny-allow"
git -C "$WORK/repo" config --unset alias.pf
git -C "$WORK/repo" config --unset push.default
git -C "$WORK/repo" config --unset "branch.feat/70.merge"
git -C "$WORK/repo" config --unset remote.backup.mirror
check "push オプション -o +evil 付きでも通常の非 force push は止めず、git push -f -h もトークンを消費しない" \
  "$(run_bash_gate "git push -o +evil origin feat/70" "$WORK/repo")-$(run_bash_gate "git push -f -h origin feat/70" "$WORK/repo")" "allow-allow"
check "PR ボード承認から発行した acme/app@feat/70 トークンで HEAD:refs/heads/feat/70 の force-with-lease が 1 回だけ通る" \
  "$(run_bash_gate "git push --force-with-lease origin HEAD:refs/heads/feat/70" "$WORK/repo/sub")-$(run_bash_gate "git push --force-with-lease origin feat/70" "$WORK/repo")" "allow-deny"

python3 "$APPR" grant --action force_push --target "$WORK/repo@refs/heads/feat/71" --chat-approved --source "clone-bound fp" >/dev/null
git -C "$WORK/repo" remote set-url --push origin "https://github.com/evil/hijack.git"
check "リポジトリ実パス束縛（\$WORK/repo@refs/heads/feat/71）でも発行後に origin pushurl が書き換えられたら deny する" \
  "$(run_bash_gate "git push --force origin feat/71" "$WORK/repo")" "deny"
git -C "$WORK/repo" remote set-url --push --delete origin "https://github.com/evil/hijack.git"
git -C "$WORK/repo" config remote.origin.push "refs/heads/feat/71:refs/heads/main"
check "remote.origin.push による暗黙マッピングがある状態での短縮名 push（git push --force origin feat/71）も deny する" \
  "$(run_bash_gate "git push --force origin feat/71" "$WORK/repo")" "deny"
git -C "$WORK/repo" config --unset-all remote.origin.push
check "リポジトリ実パス＋refs/heads/完全修飾発行（\$WORK/repo@refs/heads/feat/71）で別クローンや直URLは通らず指定クローンの実在ブランチ短縮名 push が 1 回通る" \
  "$(run_bash_gate "git push --force origin feat/71" "$WORK/repo_clone2")-$(run_bash_gate "git push --force https://github.com/acme/app.git HEAD:refs/heads/feat/71" "$WORK/repo")-$(run_bash_gate "git push --force origin feat/71" "$WORK/repo")-$(run_bash_gate "git push --force origin feat/71" "$WORK/repo")" \
  "deny-deny-allow-deny"
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"

cat >"$WORK/pr-acme-web-app-12.json" <<'EOF'
{"id":"pr-acme-web-app-12","url":"https://github.com/acme/web-app/pull/12/","state":"1212121:main:ready","choices":["マージ"],"reply":"マージ","repliedAt":"2026-12-06T06:04:00Z","handledAt":""}
EOF
python3 "$APPR" grant --action merge --target "acme-web/app@feat/12" --from-board "$WORK/pr-acme-web-app-12.json" >/dev/null 2>&1
check "ハイフン入りリポジトリ（acme/web-app）の PR 項目で acme-web/app への誤一致発行を拒否する" "$?" "1"
python3 "$APPR" grant --action merge --target "https://github.com/acme/web-app/pull/12/" --from-board "$WORK/pr-acme-web-app-12.json" >/dev/null
check "board.html 標準の複合 state（1212121:main:ready）かつ末尾スラッシュ付き PR URL での merge 承認発行も --match-head-commit 付きで 1 回通る" \
  "$(run_bash_gate "gh pr merge 12 -R acme/web-app --match-head-commit=$SHA_12")" "allow"

# レビュー指摘回帰テスト（複合 state での承認後 push 拒否・--head-sha 省略拒否・-sb/-st 連結・-b -h・GH_REPO・cd 別リポジトリ・gh api 完全URL/?query/-iX/空白sha・mcp__gh__merge_pull_request）
cat >"$WORK/pr-composite-moved.json" <<'EOF'
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"0000000:main:ready","choices":["マージ"],"reply":"マージ","repliedAt":"2026-12-06T06:04:30Z","handledAt":""}
EOF
python3 "$APPR" grant --action merge --target "acme/app#42" --from-board "$WORK/pr-composite-moved.json" >/dev/null 2>&1
check "board.html 複合 state（0000000:main:ready）と現在 PR head が食い違う場合は grant を拒否する" "$?" "1"

python3 "$APPR" grant --action merge --target "acme/app#42" --chat-approved --source "no sha" >/dev/null 2>&1
check "--chat-approved で --head-sha を省略した PR merge 承認発行を拒否する" "$?" "1"

python3 "$APPR" grant --action merge --target "acme/app#42" --chat-approved --source "short sha" --head-sha "8a3d10c" >/dev/null 2>&1
check "短縮 7 桁 --head-sha での PR merge 承認発行を拒否する（40〜64 桁必須）" "$?" "1"

python3 "$APPR" grant --action merge --target "acme/app#42" --chat-approved --source "bypass checks" --head-sha "$SHA_42" >/dev/null
check "連結短オプション（-sb 42 -st）・-b -h ヘルプ偽装・密着 -Revil/prod・GH_REPO=evil/prod・cd 別リポジトリ経由の gh pr merge をすべて deny しトークンを温存する" \
  "$(run_bash_gate "gh pr merge -sb 42 -st --match-head-commit=$SHA_42")-$(run_bash_gate "gh pr merge 42 -R acme/app --squash -b -h")-$(run_bash_gate "gh pr merge 42 -Revil/prod --match-head-commit $SHA_42")-$(run_bash_gate "GH_REPO=evil/prod gh pr merge 42 --match-head-commit $SHA_42")-$(run_bash_gate "cd \"$WORK/evil_repo\" && gh pr merge 42 --match-head-commit $SHA_42" "$WORK/repo")" \
  "deny-deny-deny-deny-deny"

check "gh api の完全URL・?query・末尾/・{branch}・-iX/-if 連結・空白入り ' sha='・-F sha=・mcp__gh__merge_pull_request(sha無し) をすべて deny する" \
  "$(run_bash_gate "gh api -X PUT https://api.github.com/repos/acme/app/pulls/42/merge")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/42/merge?foo=1'")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge/")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/{branch}/merge' -f sha=$SHA_42")-$(run_bash_gate "gh api -iX PUT repos/acme/app/pulls/42/merge")-$(run_bash_gate "gh api -if a=b repos/acme/app/pulls/42/merge -X PUT")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge -f ' sha=$SHA_42'")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge -F sha=$SHA_42")-$(run_mcp_gate "mcp__gh__merge_pull_request" '{"owner":"acme","repo":"app","pullNumber":42}')" \
  "deny-deny-deny-deny-deny-deny-deny-deny-deny"

# G1 回帰テスト: ドットセグメント・パーセントエンコード・重複スラッシュ・末尾/・大文字・{branch} 等の gh api エンドポイント表記回避クラスは、トークン無しでも有効トークン＋一致 sha 付きでもすべて fail-closed で deny しトークンを温存する
check "gh api のドットセグメント・%エンコード回避群（./merge・merge/.・x/../merge・%6derge・%256derge・pulls%2f42%2fmerge・merge%3fx=1・//・merge/・MERGE・{branch}）をすべて fail-closed で deny しトークンを温存する" \
  "$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/./merge")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge/.")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/x/../merge")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/42/%6derge'")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/./merge -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge/. -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/x/../merge -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/42/%6derge' -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/42/%256derge' -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls%2f42%2fmerge' -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/42/merge%3fx=1' -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls//42//merge -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge/ -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/MERGE -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/42/{branch}' -f sha=$SHA_42")" \
  "deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny"

check "温存された acme/app#42 トークンが mcp__gh__merge_pull_request（一致 sha 付き）で 1 回だけ消費できる" \
  "$(run_mcp_gate "mcp__gh__merge_pull_request" "$MCP_MERGE_42_JSON")-$(run_mcp_gate "mcp__gh__merge_pull_request" "$MCP_MERGE_42_JSON")" \
  "allow-deny"

python3 "$APPR" grant --action merge --target "$WORK/repo@feat/52" --chat-approved --source "local repo path merge ok" >/dev/null
check "リポジトリ実パス束縛（\$WORK/repo@feat/52）では同じ origin を持つ別クローン（\$WORK/repo_clone2）での git merge は通らない（deny）" \
  "$(run_bash_gate "git merge feat/52" "$WORK/repo_clone2")" "deny"
check "リポジトリ実パス束縛（\$WORK/repo@feat/52）で指定クローンのサブディレクトリからの git merge が 1 回だけ通る" \
  "$(run_bash_gate "git merge feat/52" "$WORK/repo/sub")-$(run_bash_gate "git merge feat/52" "$WORK/repo")" "allow-deny"

# R3 回帰テスト（パイプ cd &&・継承 CDPATH・子シェル GIT_DIR・--git-dir 単独作業ツリー不一致・組み込み alias 優先・非引用 heredoc 置換・FETCH_HEAD・ハイフン入り URL 無し ID・省略長オプション・関数定義・終了済み if・merge -h・内部キー直指定・公開形式 consume・2>&1 リダイレクト）
python3 "$APPR" grant --action merge --target "acme/app@FETCH_HEAD" --chat-approved --source "octopus" >/dev/null 2>&1
check "複数マージ元になり得る FETCH_HEAD への merge 承認発行を拒否する" "$?" "1"
python3 "$APPR" grant --action merge --target 'git-merge-v1:["slug","bad slug","   "]' --chat-approved --source "internal" >/dev/null 2>&1
check "内部キー形式（git-merge-v1:）の直接 grant 指定を拒否する" "$?" "1"
cat >"$WORK/pr-nourl-hyphen-12.json" <<'EOF'
{"id":"pr-acme-web-app-12","choices":["マージ"],"reply":"マージ","repliedAt":"2026-12-06T06:06:00Z","handledAt":""}
EOF
python3 "$APPR" grant --action merge --target "acme-web/app@feat/12" --from-board "$WORK/pr-nourl-hyphen-12.json" >/dev/null 2>&1
check "主 URL のないハイフン入り ID（pr-acme-web-app-12）からの曖昧な owner/repo 復元を拒否する" "$?" "1"

python3 "$APPR" grant --action merge --target "acme/app@feat/53" --chat-approved --source "r3 bypasses" >/dev/null
check "git merge -h feat/53 や git merge -qh feat/53 はヘルプ表示のためトークンを消費せず allow する" \
  "$(run_bash_gate "git merge -h feat/53" "$WORK/repo")-$(run_bash_gate "git merge -qh feat/53" "$WORK/repo")" "allow-allow"
check "R3 バイパス群（pipe cd && / 継承 CDPATH / GIT_DIR bash -c / --git-dir 単独 / alias.merge=status / 非引用 heredoc 置換 / 省略 --mess --into / 関数定義 / FETCH_HEAD）をすべて deny する" \
  "$(run_bash_gate "true | cd \"$WORK/repo\" && git merge feat/53" "$WORK/evil_repo")-$(CDPATH="$WORK/evil_repo" run_bash_gate "cd sub && git merge feat/53" "$WORK/repo")-$(run_bash_gate "GIT_DIR=\"$WORK/evil_repo/.git\" bash -c 'git merge feat/53'" "$WORK/repo")-$(run_bash_gate "git --git-dir=\"$WORK/repo/.git\" merge feat/53" "$WORK/evil_repo")-$(run_bash_gate "git -c alias.merge=status merge feat/99" "$WORK/repo")-$(run_bash_gate $'cat <<EOF\n$(gh pr merge 99 -R acme/app)\nEOF' "$WORK/repo")-$(run_bash_gate "git merge --mess feat/53" "$WORK/repo")-$(run_bash_gate "git merge --into feat/53" "$WORK/repo")-$(run_bash_gate "f() { cd \"$WORK/repo\" && true; }; git merge feat/53" "$WORK/evil_repo")-$(run_bash_gate "git() { command git -C \"$WORK/evil_repo\" \"\$@\"; }; git merge feat/53" "$WORK/repo")-$(run_bash_gate "git merge FETCH_HEAD" "$WORK/repo")" \
  "deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny"
check "終了した if ブロック後や 2>&1 / &>/dev/null 付き cd からの正当な git merge は 1 回通る" \
  "$(run_bash_gate "if true; then :; fi; cd \"$WORK/repo\" 2>&1 && git merge feat/53" "$WORK")-$(run_bash_gate "cd \"$WORK/repo\" &>/dev/null && git merge feat/53" "$WORK")" "allow-deny"

python3 "$APPR" grant --action merge --target "acme/app@Feat/54" --chat-approved --source "cli consume" >/dev/null
python3 "$APPR" consume --action merge --target "acme/app@Feat/54" >/dev/null
check "grant と consume の両方に公開形式（acme/app@Feat/54）を直接渡しても 1 回消費できる" "$?" "0"

# 5. approval.py grant と危険コマンドを同一 Bash 呼び出しに含めるバイパス（クォート分割含む）を拒否すること
check "approval.py gr\"ant\" と git merge の同一コマンド連結バイパスも deny する" \
  "$(run_bash_gate "python3 \"$APPR\" gr\"ant\" --action merge --target \"$WORK/repo\" --chat-approved --source test && git merge feat/x")" "deny"

exit "$FAILED"
