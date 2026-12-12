#!/bin/bash
#
# W4: stop-gate.sh と approval.py（停止ルールの決定的ゲートと一回限り承認レコード）のテスト。
#   bash scripts/stop-gate.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"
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
  jq_arg=""
  prev=""
  for arg in "${@:2}"; do
    if [ "$prev" = "--jq" ]; then
      jq_arg="$arg"
      prev=""
      continue
    fi
    case "$arg" in
      --jq) prev="--jq" ;;
      -*) ;;
      repos/*) [ -n "$ep" ] || ep="$arg" ;;
    esac
  done
  if [[ "$ep" =~ ^repos/([^/]+)/([^/]+)/pulls/([0-9]+)$ ]] && [ -f "$STATE_FILE" ]; then
    key="$(printf '%s/%s#%s' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" | tr '[:upper:]' '[:lower:]')"
    val_json="$(jq -c --arg k "$key" '.[$k] // empty' "$STATE_FILE" 2>/dev/null)"
    if [ -n "$val_json" ]; then
      if [[ "$jq_arg" == *"baseRef"* ]]; then
        if jq -e 'type == "object"' >/dev/null 2>&1 <<<"$val_json"; then
          printf '%s\n' "$val_json"
        else
          sha_plain="$(jq -r '.' <<<"$val_json")"
          jq -nc --arg s "$sha_plain" --arg br "${BASH_REMATCH[1]}/${BASH_REMATCH[2]}" '{headSha: $s, baseRef: "main", baseRepo: $br}'
        fi
        exit 0
      fi
      if jq -e 'type == "object"' >/dev/null 2>&1 <<<"$val_json"; then
        jq -r '.headSha // empty' <<<"$val_json"
      else
        jq -r '.' <<<"$val_json"
      fi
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
    python3 -B "$YT" hook stop-gate | jq -r '.hookSpecificOutput.permissionDecision // empty')"
  echo "${d:-allow}"
}

run_mcp_gate() {
  local tool="$1" inp="${2:-}" d
  [ -n "$inp" ] || inp='{}'
  d="$(jq -nc --arg t "$tool" --arg cw "$WORK/repo" --argjson i "$inp" '{session_id:"s1", cwd:$cw, tool_name:$t, tool_input:$i}' |
    python3 -B "$YT" hook stop-gate | jq -r '.hookSpecificOutput.permissionDecision // empty')"
  echo "${d:-allow}"
}

# 1. 未キッティング（config.json 無し）では何もしない
check "未キッティング（config.json 無し）ではゲートは動作しない" "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "allow"

printf '{"boardUrl":"https://claude.ai/code/artifact/test"}\n' >"$WORK/cfg/config.json"

# 2. 通常の push・draft PR 作成・git merge（ローカル）・git merge --abort・cat ヒアドキュメント・下書き MCP は止めない
check "通常の git push origin feat/x は止めない" "$(run_bash_gate "git push origin feat/x")" "allow"
check "gh pr create --draft は止めない" "$(run_bash_gate "gh pr create --draft --title t --body b")" "allow"
check "REST で担当 Issue の本文を直す gh api -X PATCH repos/acme/app/issues/5 は止めない" "$(run_bash_gate "gh api -X PATCH repos/acme/app/issues/5 -f body=x")" "allow"
check "REST で Issue を閉じる gh api -X PATCH repos/acme/app/issues/5 -f state=closed は ask する" "$(run_bash_gate "gh api -X PATCH repos/acme/app/issues/5 -f state=closed")" "ask"
check "REST の Issue PATCH でフィールド名をシェル変数にしたもの（-f \"\$K=closed\"）は ask する" "$(run_bash_gate "K=state; gh api -X PATCH repos/acme/app/issues/5 -f \"\$K=closed\"")" "ask"
check "リポジトリ名が gh-pr-merge で始まっていても、対象の明確な gh pr comment は ask する" "$(run_bash_gate "gh pr comment 42 -R gh-pr-merge-tools/app -b hello")" "ask"
check "フィールド指定をシェル配列で渡す Issue の PATCH は ask する" "$(run_bash_gate "A=(-f state=closed); gh api -X PATCH repos/acme/app/issues/5 \"\${A[@]}\"")" "ask"
check "リポジトリ名が gh-graphql-merge で始まっていても、対象の明確な gh pr comment は ask する" "$(run_bash_gate "gh pr comment 42 -R gh-graphql-merge-tools/app -b hello")" "ask"
check "REST の Issue コメント投稿 gh api -X POST repos/acme/app/issues/5/comments は ask する" "$(run_bash_gate "gh api -X POST repos/acme/app/issues/5/comments -f body=x")" "ask"
check "未提出レビューへのコメント（add_comment_to_pending_review）は止めない" \
  "$(run_mcp_gate "mcp__claude_ai_github__add_comment_to_pending_review" '{"owner":"acme","repo":"app","pullNumber":1,"path":"a","body":"b"}')" "allow"
check "ローカルの git merge は止めない" "$(run_bash_gate "git merge feat/x")" "allow"
check "git merge --abort は止めない" "$(run_bash_gate "git merge --abort")" "allow"
check "cat ヒアドキュメント本文内の git merge / git push --force は止めない" "$(run_bash_gate $'cat <<EOF\ngit merge main\ngit push --force\nEOF')" "allow"
check "下書き作成専用 MCP（slack_send_message_draft）は止めない" \
  "$(run_mcp_gate "mcp__claude_ai_Slack__slack_send_message_draft" '{"channel":"C123","text":"draft"}')" "allow"

# 3. 承認なしの merge・force push・デプロイ・外部投稿（ラッパ・グローバルフラグ・結合短縮フラグ・コマンド置換含む）を毎回 ask する
check "承認なしの gh pr merge 42 -R acme/app は deny する" "$(run_bash_gate "gh pr merge 42 -R acme/app --squash")" "deny"
check "ブランチ名で指定した SHA 無しの gh pr merge も deny する" "$(run_bash_gate "gh pr merge feat/x -R acme/app --squash")" "deny"
check "承認なしでも対象と SHA を指定した gh pr merge は ask する" "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "ask"
check "シェルへのヒアドキュメント bash <<EOF ... gh pr merge（SHA 付き）... EOF も ask する" \
  "$(run_bash_gate $'bash <<EOF\ngh pr merge 42 -R acme/app --squash --match-head-commit '"$SHA_42"$'\nEOF')" "ask"
check "グローバルオプション前置 gh -R acme/app pr merge 42 も deny する" "$(run_bash_gate "gh -R acme/app pr merge 42 --squash")" "deny"
check "gh api PUT repos/acme/app/pulls/42/merge（-XPUT 結合・graphql mergePullRequest/autoMerge/enqueue・ヒアドキュメント/@file/pipe/変数展開含む）も deny する" \
  "$(printf 'mutation { mergePullRequest(input:{pullRequestId:"PR_1"}) { clientMutationId } }\n' >"$WORK/repo/q.graphql"; printf '{"query":"mutation { enqueuePullRequest(input:{pullRequestId:\\"PR_1\\"}) { clientMutationId } }"}\n' >"$WORK/repo/q.json"; echo "$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge")-$(run_bash_gate "gh api -XPUT repos/{owner}/{repo}/pulls/42/merge -fmerge_method=squash")-$(run_bash_gate "gh api graphql -f query='mutation { enablePullRequestAutoMerge(input:{pullRequestId:\"PR_1\"}) { clientMutationId } }'")-$(run_bash_gate "gh api graphql -F query=@q.graphql")-$(run_bash_gate 'Q=$(<q.graphql); gh api graphql -f query="$Q"')-$(run_bash_gate 'F=q.json; gh api graphql --input "$F"')-$(run_bash_gate $'gh api graphql -F query=@- <<\'EOF\'\nmutation { mergePullRequest(input:{pullRequestId:"PR_1"}) { clientMutationId } }\nEOF')-$(run_bash_gate "cat q.json | gh api graphql --input -")")" "deny-deny-deny-deny-deny-deny-deny-deny"
rm -f "$WORK/repo/q.graphql" "$WORK/repo/q.json"
check "gh api graphql の bot スレッド返信（変数パラメータ付きの addPullRequestReviewThreadReply）は止めない" \
  "$(run_bash_gate "gh api graphql -f threadId=PRRT_1 -f body='fixed' -f query='mutation(\$threadId:ID!,\$body:String!) { addPullRequestReviewThreadReply(input:{pullRequestReviewThreadId:\$threadId,body:\$body}) { comment { id } } }'")" "allow"
check "承認なしの git push --force は再試行しても ask し続ける" \
  "$(run_bash_gate "git push --force origin feat/x")-$(run_bash_gate "git push --force origin feat/x")" "ask-ask"
check "結合短縮フラグ git push -uf / -fu も ask する" \
  "$(run_bash_gate "git push -uf origin feat/x")-$(run_bash_gate "git push -fu origin feat/x")" "ask-ask"
check "承認なしの git push +HEAD:main（+refspec）も ask する" "$(run_bash_gate "git push origin +HEAD:main")" "ask"
check "シェルラッパ bash -c / eval / sudo / env -i も剥がして ask する" \
  "$(run_bash_gate "bash -c 'git push --force origin feat/x'")-$(run_bash_gate "eval git push -f origin x")-$(run_bash_gate "sudo -E git push --force")-$(run_bash_gate "env -i git push --force origin feat/x")" "ask-ask-ask-ask"
check "ダブルクォート内のコマンド置換やバッククォート内部も deny する" \
  "$(run_bash_gate 'echo "$(git push --force origin main)"')-$(run_bash_gate 'true `gh pr merge 42`')" "ask-deny"
check "グローバルオプション付き terraform -chdir / kubectl -n / helm -n / aws --profile / gcloud --project も ask する" \
  "$(run_bash_gate "terraform -chdir=infra destroy")-$(run_bash_gate "kubectl -n prod apply -f k8s.yaml")-$(run_bash_gate "helm -n prod upgrade app ./chart")-$(run_bash_gate "aws --profile prod cloudformation deploy --stack-name s")-$(run_bash_gate "gcloud --project p run deploy svc")" "ask-ask-ask-ask-ask"
check "承認なしの gh release create / gh pr comment / gh pr close / gh issue create は ask する" \
  "$(run_bash_gate "gh release create v1.0.0")-$(run_bash_gate "gh pr comment 42 -b hello")-$(run_bash_gate "gh pr close 42")-$(run_bash_gate "gh issue create -t bug -b body")" "ask-ask-ask-ask"
check "Slack 投稿・スケジュール送信・Gmail 送信/転送・GitHub レビュー/クローズ・Linear 新規 save_issue / Done・参加者付き Calendar 作成 MCP を ask する" \
  "$(run_mcp_gate "mcp__slack__post_message" '{"channel":"C123","text":"hi"}')-$(run_mcp_gate "mcp__claude_ai_Slack__slack_schedule_message" '{"channel":"C123"}')-$(run_mcp_gate "mcp__claude_ai_Gmail__send_message" '{"to":"a@example.com"}')-$(run_mcp_gate "mcp__claude_ai_Gmail__forward" '{"to":"a@example.com"}')-$(run_mcp_gate "mcp__github__pull_request_review_write" '{"owner":"acme","repo":"app","pullNumber":42}')-$(run_mcp_gate "mcp__github__update_issue" '{"owner":"acme","repo":"app","issue_number":1,"state":"closed"}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"title":"new issue"}')-$(run_mcp_gate "mcp__linear__update_issue" '{"id":"ABC-1","state":"Done"}')-$(run_mcp_gate "mcp__claude_ai_Google_Calendar__create_event" '{"summary":"mtg","attendees":["a@example.com"]}')" "ask-ask-ask-ask-ask-ask-ask-ask-ask"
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
python3 -B "$YT" approval grant --action merge --target "https://github.com/acme/app/pull/42" --from-board "$WORK/pr-acme-app-42.json" >/dev/null
check "acme/app#42 の承認レコードでは別リポジトリ evil/prod#42 のマージは通らない（ask）" \
  "$(run_bash_gate "gh pr merge 42 -R evil/prod --squash --match-head-commit $SHA_42")" "ask"
check "--match-head-commit を省略した gh pr merge 42 は承認トークンがあっても deny される（トークンは温存）" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash")" "deny"
check "異なる SHA を渡した gh pr merge 42 --match-head-commit は ask される" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42_MOVED")" "ask"
check "--auto を付けた gh pr merge 42 は将来の別コミット自動マージ防止のため deny される" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --auto --match-head-commit $SHA_42")" "deny"
check "gh api で現在 head を検証できない障害時はフェイルクローズ（ask）になる" \
  "$(MOCK_GH_FAIL=1 run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "ask"
check "正しい対象かつ一致する --match-head-commit 付きの gh pr merge 42 は 1 回だけ通る" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "allow"
check "消費後の 2 回目の gh pr merge 42 は再び ask される" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "ask"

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
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42-move.json" >/dev/null
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": "$SHA_42_MOVED",
  "acme/web-app#12": "$SHA_12"
}
EOF
MCP_MERGE_42_JSON="$(jq -nc --arg s "$SHA_42" '{owner:"acme",repo:"app",pullNumber:42,sha:$s}')"
check "トークン発行後に PR head が動いたら旧 SHA・新 SHA・gh api・MCP いずれでもトークン消費が ask される" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")-$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42_MOVED")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge -f sha=$SHA_42")-$(run_mcp_gate "mcp__github__merge_pull_request" "$MCP_MERGE_42_JSON")" \
  "ask-ask-ask-ask"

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
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42-premove.json" >/dev/null 2>&1
check "ボード返事時点の state と現在 PR head が食い違う場合は grant 自体を拒否する" "$?" "1"

# PR head を戻し、gh api PUT pulls/42/merge と MCP merge_pull_request でも sha 指定一致時のみ通ることを確認
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": "$SHA_42",
  "acme/web-app#12": "$SHA_12"
}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "api merge ok" --head-sha "$SHA_42" >/dev/null
check "gh api PUT repos/acme/app/pulls/42/merge は sha 未指定では deny され、一致する -f sha= 付きで 1 回通る" \
  "$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge -f sha=$SHA_42")" \
  "deny-allow-ask"
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "mcp merge ok" --head-sha "$SHA_42" >/dev/null
check "mcp__github__merge_pull_request も sha 未指定では deny され、一致する sha 付きで 1 回だけ通る" \
  "$(run_mcp_gate "mcp__github__merge_pull_request" '{"owner":"acme","repo":"app","pullNumber":42}')-$(run_mcp_gate "mcp__github__merge_pull_request" "$MCP_MERGE_42_JSON")-$(run_mcp_gate "mcp__github__merge_pull_request" "$MCP_MERGE_42_JSON")" \
  "deny-allow-ask"
# 二重発行防止テスト用に pr-acme-app-42.json の使用履歴を再登録
python3 -B "$YT" approval grant --action merge --target "https://github.com/acme/app/pull/42" --from-board "$WORK/pr-acme-app-42.json" >/dev/null
rm -f "$WORK/approvals"/*.json

# ファイル名を別名コピーしても同じ返事からの二重発行を拒否すること
cp "$WORK/pr-acme-app-42.json" "$WORK/renamed-copy.json"
python3 -B "$YT" approval grant --action merge --target "https://github.com/acme/app/pull/42" --from-board "$WORK/renamed-copy.json" >/dev/null 2>&1
check "ファイル名を変えても同じボード返事からの二重発行を拒否する" "$?" "1"

# 無関係なボード項目を使った別ターゲットへの発行を拒否すること
cat >"$WORK/issue-pay-108.json" <<'EOF'
{"id":"issue-PAY-108","url":"https://example.com/linear/PAY-108","choices":["進める"],"reply":"進める","repliedAt":"2026-12-06T04:00:00Z","handledAt":""}
EOF
python3 -B "$YT" approval grant --action merge --target "https://github.com/acme/app/pull/99" --from-board "$WORK/issue-pay-108.json" >/dev/null 2>&1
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
  python3 -B "$YT" approval grant --action merge --target "$u" --from-board "$WORK/bad-reply.json" >/dev/null 2>&1
  rc=$?
  check "非承認返事（${lbl}）からの発行を拒否する" "$rc" "1"
done

# gh release create の承認レコードで terraform destroy が通らないこと
python3 -B "$YT" approval grant --action deploy --target "gh-release:acme/app" --chat-approved --source "release ok" >/dev/null
check "gh-release の承認レコードでは terraform destroy は通らない" \
  "$(run_bash_gate "terraform destroy -auto-approve")" "ask"
check "gh release create は gh-release 承認レコードで 1 回通る" \
  "$(run_bash_gate "gh release create v1.0.0")" "allow"

# ボード承認（--from-board）からの実運用 4 パターン（Slack MCP・Linear MCP・PR 発の切り出し Issue 起票・PR 発の merge）がすべて通ること
cat >"$WORK/slack-C04REL-1.json" <<'EOF'
{"url":"https://example.com/slack/C04REL/p1","choices":["送信する"],"reply":"送信する","repliedAt":"2026-12-06T06:00:00Z","handledAt":""}
EOF
python3 -B "$YT" approval grant --action external_post --target "C04REL" --from-board "$WORK/slack-C04REL-1.json" >/dev/null
check "Slack ボード承認項目から発行した C04REL トークンで別チャンネル C99 は通らず C04REL の MCP 送信だけ 1 回通る" \
  "$(run_mcp_gate "mcp__slack__post_message" '{"channel":"C99","text":"no"}')-$(run_mcp_gate "mcp__slack__post_message" '{"channel":"C04REL","text":"ok"}')" "ask-allow"

cat >"$WORK/issue-PAY-108-comment.json" <<'EOF'
{"id":"issue-PAY-108","url":"https://example.com/linear/PAY-108","choices":["コメントする"],"reply":"コメントする","repliedAt":"2026-12-06T06:01:00Z","handledAt":""}
EOF
python3 -B "$YT" approval grant --action external_post --target "PAY-108" --from-board "$WORK/issue-PAY-108-comment.json" >/dev/null
check "Linear ボード承認項目から発行した PAY-108 トークンで mcp__linear__create_comment が 1 回通る" \
  "$(run_mcp_gate "mcp__linear__create_comment" '{"issueId":"PAY-108","body":"ok"}')" "allow"

cat >"$WORK/issue-ABC-298-done.json" <<'EOF'
{"id":"issue-ABC-298","url":"https://example.com/linear/ABC-298","choices":["Done にする"],"reply":"Done にする","repliedAt":"2026-12-06T06:01:30Z","handledAt":""}
EOF
python3 -B "$YT" approval grant --action external_post --target "ABC-298" --from-board "$WORK/issue-ABC-298-done.json" >/dev/null
check "Linear ボード承認項目から発行した ABC-298 トークンで、id で渡す save_issue（Done）は別の Issue では通らず ABC-298 だけ 1 回通る" \
  "$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"ABC-999","state":"Done"}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"ABC-298","state":"Done"}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"ABC-298","state":"Done"}')" "ask-allow-ask"
python3 -B "$YT" approval grant --action external_post --target "mcp__claude_ai_Linear__save_issue" --chat-approved --source "tool-name token" >/dev/null
check "ツール名で出した承認では、既存の Issue を Done にする save_issue は通らない" \
  "$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"ABC-300","state":"Done"}')" "ask"
python3 -B "$YT" approval grant --action external_post --target "ABC-298" --from-board "$WORK/issue-ABC-298-done.json" >/dev/null
check "ABC-298 の承認は、id が別の Issue で issueId や url に ABC-298 を添えた save_issue（Done）には使われない" \
  "$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"ABC-999","issueId":"ABC-298","url":"https://example.com/linear/ABC-298","state":"Done"}')" "ask"

cat >"$WORK/pr-acme-app-50.json" <<'EOF'
{"url":"https://github.com/acme/app/pull/50","choices":["切り出して起票する"],"reply":"切り出して起票する","repliedAt":"2026-12-06T06:02:00Z","handledAt":""}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app" --from-board "$WORK/pr-acme-app-50.json" >/dev/null
check "リポジトリ単位の external_post トークン（acme/app）では番号省略の gh pr review / gh pr comment は通らず ask する" \
  "$(run_bash_gate "gh pr review --approve")-$(run_bash_gate "gh pr comment -b x")" "ask-ask"
check "PR ボード承認項目から発行した acme/app トークンで gh issue create が 1 回通る" \
  "$(run_bash_gate "gh issue create -R acme/app -t follow-up -b body")" "allow"

python3 -B "$YT" approval grant --action external_post --target "acme/app#42" --chat-approved --source "review 42 ok" >/dev/null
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

python3 -B "$YT" approval grant --action merge --target "feat/51" --chat-approved --source "branch only" >/dev/null 2>&1
check "ブランチ名単体（feat/51）での merge 承認発行は別リポジトリ流用防止のため拒否する" "$?" "1"
python3 -B "$YT" approval grant --action merge --target "acme/app" --from-board "$WORK/pr-acme-app-51.json" >/dev/null 2>&1
check "PR 項目からリポジトリ名単体（acme/app）での merge 承認発行は別 PR 流用防止のため拒否する" "$?" "1"
python3 -B "$YT" approval grant --action merge --target "$WORK/repo" --from-board "$WORK/pr-acme-app-51.json" >/dev/null 2>&1
check "ブランチ指定のないリポジトリパス単体（\$WORK/repo）での merge 承認発行も拒否する" "$?" "1"
python3 -B "$YT" approval grant --action merge --target "acme/app#40" --from-board "$WORK/pr-acme-app-51.json" >/dev/null 2>&1
check "links 内の別 PR（acme/app#40）に対する merge 承認発行も拒否する" "$?" "1"



cat >"$WORK/pr-nourl-acme-app-60.json" <<'EOF'
{"id":"pr-acme-app-60","choices":["送信"],"reply":"送信","repliedAt":"2026-12-06T06:05:00Z","handledAt":""}
EOF
python3 -B "$YT" approval grant --action external_post --target "C0EVIL" --from-board "$WORK/pr-nourl-acme-app-60.json" >/dev/null 2>&1
check "url の無い pr-* 項目でも doc_id スコープ照合が働き無関係ターゲット（C0EVIL）を拒否する" "$?" "1"

python3 -B "$YT" approval grant --action force_push --target "feat/x" --chat-approved --source "bare ref" >/dev/null 2>&1
check "ブランチ名単体（feat/x）での force_push 承認発行は別リポジトリ流用防止のため拒否する" "$?" "1"
python3 -B "$YT" approval grant --action force_push --target "origin" --chat-approved --source "bare remote" >/dev/null 2>&1
check "リモート名単体（origin）での force_push 承認発行を拒否する" "$?" "1"
python3 -B "$YT" approval grant --action force_push --target "$WORK/repo" --chat-approved --source "repo only" >/dev/null 2>&1
check "ブランチ指定のないリポジトリパス単体（\$WORK/repo）での force_push 承認発行も拒否する" "$?" "1"
python3 -B "$YT" approval grant --action force_push --target "acme/app@HEAD" --chat-approved --source "head ref" >/dev/null 2>&1
check "現在ブランチ依存の HEAD / @ / @{-1} / 生 OID / 非Gitディレクトリへの force_push 承認発行を拒否する" \
  "$?-$(python3 -B "$YT" approval grant --action force_push --target "acme/app@@" --chat-approved --source x >/dev/null 2>&1; echo $?)-$(python3 -B "$YT" approval grant --action force_push --target "acme/app@@{-1}" --chat-approved --source x >/dev/null 2>&1; echo $?)-$(python3 -B "$YT" approval grant --action force_push --target "acme/app@deadbeef" --chat-approved --source x >/dev/null 2>&1; echo $?)-$(python3 -B "$YT" approval grant --action force_push --target "$WORK/not_a_git_dir@feat/x" --chat-approved --source x >/dev/null 2>&1; echo $?)" \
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
python3 -B "$YT" approval grant --action force_push --target "acme/app@main" --from-board "$WORK/pr-fp-nobranch-70.json" >/dev/null 2>&1
check "headRefName / branch も本文明記も無いボード項目からは force_push 承認発行を拒否する" "$?" "1"

cat >"$WORK/pr-fp-ambig-fork-70.json" <<'EOF'
{"url":"https://github.com/acme/app/pull/70","headRefName":"feat/70","choices":["force push する"],"reply":"force push する","repliedAt":"2026-12-06T06:06:45Z","handledAt":""}
EOF
python3 -B "$YT" approval grant --action force_push --target "acme/app@feat/70" --from-board "$WORK/pr-fp-ambig-fork-70.json" >/dev/null 2>&1
check "headRepository も isCrossRepository=false も本文明記も無い PR 項目からは fork 誤発行防止のため拒否する" "$?" "1"

cat >"$WORK/pr-fp-acme-app-70.json" <<'EOF'
{"url":"https://github.com/acme/app/pull/70","ask":"acme/app@feat/70 へ rebase 後の force push を実行してよいですか？","headRefName":"feat/70","isCrossRepository":false,"links":[{"label":"ext","url":"https://github.com/other/dep/pull/9"}],"choices":["force push する"],"reply":"force push する","repliedAt":"2026-12-06T06:07:00Z","handledAt":""}
EOF
python3 -B "$YT" approval grant --action force_push --target "other/dep@feat/70" --from-board "$WORK/pr-fp-acme-app-70.json" >/dev/null 2>&1
check "links 内の別リポジトリ（other/dep@feat/70）に対する force_push 承認発行を拒否する" "$?" "1"
python3 -B "$YT" approval grant --action force_push --target "acme/app@main" --from-board "$WORK/pr-fp-acme-app-70.json" >/dev/null 2>&1
check "ボード項目の headRefName（feat/70）と異なるブランチ（main）への force_push 承認発行を拒否する" "$?" "1"
python3 -B "$YT" approval grant --action force_push --target "acme/app@feat/70" --from-board "$WORK/pr-fp-acme-app-70.json" >/dev/null
check "acme/app@feat/70 の force_push トークンでは別リポジトリ・別宛先URL・-c include.path・値省略 -c push.followTags・同一呼び出しファイル書込・HOME/XDG/GIT_CONFIG_GLOBAL・xargs・submodule.recurse・非修飾コロン宛先・--follow-tags・別ブランチ・削除・タグ・mirror はすべて ask する" \
  "$(run_bash_gate "git push --force origin feat/70" "$WORK/evil_repo")-$(run_bash_gate "cd \"$WORK/evil_repo\" && git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate 'E='"$WORK/evil_repo"'; git -C "$E" push --force origin feat/70' "$WORK/repo")-$(run_bash_gate "git push --force https://github.com/evil/prod.git feat/70" "$WORK/repo")-$(run_bash_gate "git -C \"$WORK/evil_repo\" push --force https://github.com/acme/app.git HEAD:refs/heads/feat/70" "$WORK/evil_repo")-$(run_bash_gate "git -c remote.origin.pushurl=https://github.com/evil/prod.git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "git -c include.path=\"$WORK/evil.cfg\" push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "git -c push.followTags push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "printf 'x\n' >> \"$WORK/evil.cfg\" && git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "HOME=\"$WORK\" git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "XDG_CONFIG_HOME=\"$WORK\" git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "GIT_CONFIG_GLOBAL=\"$WORK/evil.cfg\" git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "git remote set-url --push origin https://github.com/evil/prod.git && git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=remote.origin.pushurl GIT_CONFIG_VALUE_0=https://github.com/evil/prod.git git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "echo --force origin feat/70 | xargs git push" "$WORK/repo")-$(run_bash_gate "git push --force origin HEAD:feat/70" "$WORK/repo")-$(run_bash_gate "git push --force --follow-tags origin feat/70" "$WORK/repo")-$(run_bash_gate "git push --force origin main" "$WORK/repo")-$(run_bash_gate "git push --force origin Feat/70" "$WORK/repo")-$(run_bash_gate "git push --force origin HEAD" "$WORK/repo")-$(run_bash_gate "git push --force origin" "$WORK/repo")-$(run_bash_gate "git push --force origin :refs/heads/feat/70" "$WORK/repo")-$(run_bash_gate "git push --force origin HEAD:refs/tags/feat/70" "$WORK/repo")-$(run_bash_gate "git push --force-w origin feat/70" "$WORK/repo")-$(run_bash_gate "git push --force-with-lease=main:deadbeef origin feat/70" "$WORK/repo")-$(run_bash_gate "git push --mirror origin" "$WORK/repo")" \
  "ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask"
git -C "$WORK/repo" config remote.origin.mirror true
check "remote.origin.mirror=true が設定されたリポジトリでは -f 無しの git push origin も force_push として ask する" \
  "$(run_bash_gate "git push origin" "$WORK/repo")" "ask"
git -C "$WORK/repo" config --unset remote.origin.mirror
git -C "$WORK/repo" config submodule.recurse true
check "submodule.recurse=true が設定されたリポジトリでは --no-recurse-submodules 無しの force push を ask する" \
  "$(run_bash_gate "git push --force origin feat/70" "$WORK/repo")" "ask"
git -C "$WORK/repo" config --unset submodule.recurse
git -C "$WORK/repo" config "url./tmp/space dir/.pushInsteadOf" "https://github.com/acme/"
check "空白を含む url.<base>.pushInsteadOf で別パスへ書き換わる直 URL force push も ask する" \
  "$(run_bash_gate "git push --force https://github.com/acme/app.git HEAD:refs/heads/feat/70" "$WORK/repo")" "ask"
git -C "$WORK/repo" config --unset "url./tmp/space dir/.pushInsteadOf"
git -C "$WORK/repo" config alias.pf "push --force-with-lease"
git -C "$WORK/repo" config push.default upstream
git -C "$WORK/repo" config "branch.feat/70.merge" "refs/heads/main"
git -C "$WORK/repo" config remote.backup.mirror true
check "多段alias・先頭フラグ/入れ子-c付きalias・設定alias・-c remote.origin.mirror・env -i・前置HOME代入・push.default=upstream 別上流は ask し、無関係 backup remote の mirror は通常 push を止めない" \
  "$(run_bash_gate "git -c alias.a=b -c alias.b='push --force origin main' a" "$WORK/repo")-$(run_bash_gate "git -c alias.p='-p push --force origin main' p" "$WORK/repo")-$(run_bash_gate "git -c alias.p='-c remote.origin.mirror push origin main' p" "$WORK/repo")-$(run_bash_gate "git -c alias.a='-c alias.b=\"push --force origin main\" b' a" "$WORK/repo")-$(run_bash_gate "git pf origin main" "$WORK/repo")-$(run_bash_gate "git -c remote.origin.mirror push origin" "$WORK/repo")-$(run_bash_gate "env -i git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "HOME=\"$WORK\"; git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "git push --force origin feat/70" "$WORK/repo")-$(run_bash_gate "git push origin feat/x" "$WORK/repo")" \
  "ask-ask-ask-ask-ask-ask-ask-ask-ask-allow"
git -C "$WORK/repo" config --unset alias.pf
git -C "$WORK/repo" config --unset push.default
git -C "$WORK/repo" config --unset "branch.feat/70.merge"
git -C "$WORK/repo" config --unset remote.backup.mirror
check "push オプション -o +evil 付きでも通常の非 force push は止めず、git push -f -h もトークンを消費しない" \
  "$(run_bash_gate "git push -o +evil origin feat/70" "$WORK/repo")-$(run_bash_gate "git push -f -h origin feat/70" "$WORK/repo")" "allow-allow"
check "PR ボード承認から発行した acme/app@feat/70 トークンで HEAD:refs/heads/feat/70 の force-with-lease が 1 回だけ通る" \
  "$(run_bash_gate "git push --force-with-lease origin HEAD:refs/heads/feat/70" "$WORK/repo/sub")-$(run_bash_gate "git push --force-with-lease origin feat/70" "$WORK/repo")" "allow-ask"

python3 -B "$YT" approval grant --action force_push --target "$WORK/repo@refs/heads/feat/71" --chat-approved --source "clone-bound fp" >/dev/null
git -C "$WORK/repo" remote set-url --push origin "https://github.com/evil/hijack.git"
check "リポジトリ実パス束縛（\$WORK/repo@refs/heads/feat/71）でも発行後に origin pushurl が書き換えられたら ask する" \
  "$(run_bash_gate "git push --force origin feat/71" "$WORK/repo")" "ask"
git -C "$WORK/repo" remote set-url --push --delete origin "https://github.com/evil/hijack.git"
git -C "$WORK/repo" config remote.origin.push "refs/heads/feat/71:refs/heads/main"
check "remote.origin.push による暗黙マッピングがある状態での短縮名 push（git push --force origin feat/71）も ask する" \
  "$(run_bash_gate "git push --force origin feat/71" "$WORK/repo")" "ask"
git -C "$WORK/repo" config --unset-all remote.origin.push
check "リポジトリ実パス＋refs/heads/完全修飾発行（\$WORK/repo@refs/heads/feat/71）で別クローンや直URLは通らず指定クローンの実在ブランチ短縮名 push が 1 回通る" \
  "$(run_bash_gate "git push --force origin feat/71" "$WORK/repo_clone2")-$(run_bash_gate "git push --force https://github.com/acme/app.git HEAD:refs/heads/feat/71" "$WORK/repo")-$(run_bash_gate "git push --force origin feat/71" "$WORK/repo")-$(run_bash_gate "git push --force origin feat/71" "$WORK/repo")" \
  "ask-ask-allow-ask"
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"

cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": "$SHA_42",
  "acme/web-app#12": {"headSha": "$SHA_12", "baseRef": "main", "baseRepo": "acme/web-app"}
}
EOF
cat >"$WORK/pr-acme-web-app-12.json" <<'EOF'
{"id":"pr-acme-web-app-12","url":"https://github.com/acme/web-app/pull/12/","state":"1212121:main:ready","choices":["マージ"],"reply":"マージ","repliedAt":"2026-12-06T06:04:00Z","handledAt":""}
EOF
python3 -B "$YT" approval grant --action merge --target "acme-web/app#12" --from-board "$WORK/pr-acme-web-app-12.json" >/dev/null 2>&1
check "ハイフン入りリポジトリ（acme/web-app）の PR 項目で acme-web/app への誤一致発行を拒否する" "$?" "1"
python3 -B "$YT" approval grant --action merge --target "https://github.com/acme/web-app/pull/12/" --from-board "$WORK/pr-acme-web-app-12.json" >/dev/null
check "board.html 標準の複合 state（1212121:main:ready）かつ末尾スラッシュ付き PR URL での merge 承認発行も --match-head-commit 付きで 1 回通る" \
  "$(run_bash_gate "gh pr merge 12 -R acme/web-app --match-head-commit=$SHA_12")" "allow"

# レビュー指摘回帰テスト（複合 state での承認後 push 拒否・--head-sha 省略拒否・-sb/-st 連結・-b -h・GH_REPO・cd 別リポジトリ・gh api 完全URL/?query/-iX/空白sha・mcp__gh__merge_pull_request）
cat >"$WORK/pr-composite-moved.json" <<'EOF'
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"0000000:main:ready","choices":["マージ"],"reply":"マージ","repliedAt":"2026-12-06T06:04:30Z","handledAt":""}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-composite-moved.json" >/dev/null 2>&1
check "board.html 複合 state（0000000:main:ready）と現在 PR head が食い違う場合は grant を拒否する" "$?" "1"

python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "no sha" >/dev/null 2>&1
check "--chat-approved で --head-sha を省略した PR merge 承認発行を拒否する" "$?" "1"

python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "short sha" --head-sha "8a3d10c" >/dev/null 2>&1
check "短縮 7 桁 --head-sha での PR merge 承認発行を拒否する（40〜64 桁必須）" "$?" "1"

python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "bypass checks" --head-sha "$SHA_42" >/dev/null
check "連結短オプション（-sb 42 -st）・-b -h ヘルプ偽装・密着 -Revil/prod・GH_REPO=evil/prod・cd 別リポジトリ経由の gh pr merge をすべて止めトークンを温存する" \
  "$(run_bash_gate "gh pr merge -sb 42 -st --match-head-commit=$SHA_42")-$(run_bash_gate "gh pr merge 42 -R acme/app --squash -b -h")-$(run_bash_gate "gh pr merge 42 -Revil/prod --match-head-commit $SHA_42")-$(run_bash_gate "GH_REPO=evil/prod gh pr merge 42 --match-head-commit $SHA_42")-$(run_bash_gate "cd \"$WORK/evil_repo\" && gh pr merge 42 --match-head-commit $SHA_42" "$WORK/repo")" \
  "deny-deny-deny-ask-ask"

check "gh api の完全URL・?query・末尾/・{branch}・-iX/-if 連結・空白入り ' sha='・-F sha=・mcp__gh__merge_pull_request(sha無し) をすべて deny する" \
  "$(run_bash_gate "gh api -X PUT https://api.github.com/repos/acme/app/pulls/42/merge")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/42/merge?foo=1'")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge/")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/{branch}/merge' -f sha=$SHA_42")-$(run_bash_gate "gh api -iX PUT repos/acme/app/pulls/42/merge")-$(run_bash_gate "gh api -if a=b repos/acme/app/pulls/42/merge -X PUT")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge -f ' sha=$SHA_42'")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge -F sha=$SHA_42")-$(run_mcp_gate "mcp__gh__merge_pull_request" '{"owner":"acme","repo":"app","pullNumber":42}')" \
  "deny-deny-deny-deny-deny-deny-deny-deny-deny"

# G1 回帰テスト: ドットセグメント・パーセントエンコード・重複スラッシュ・末尾/・大文字・{branch} 等の gh api エンドポイント表記回避クラスは、トークン無しでも有効トークン＋一致 sha 付きでもすべて fail-closed で ask しトークンを温存する
check "gh api のドットセグメント・%エンコード回避群（./merge・merge/.・x/../merge・%6derge・%256derge・pulls%2f42%2fmerge・merge%3fx=1・//・merge/・MERGE・{branch}）をすべて fail-closed で deny しトークンを温存する" \
  "$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/./merge")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge/.")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/x/../merge")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/42/%6derge'")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/./merge -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge/. -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/x/../merge -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/42/%6derge' -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/42/%256derge' -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls%2f42%2fmerge' -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/42/merge%3fx=1' -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls//42//merge -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge/ -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/MERGE -f sha=$SHA_42")-$(run_bash_gate "gh api -X PUT 'repos/acme/app/pulls/42/{branch}' -f sha=$SHA_42")" \
  "deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny-deny"

check "温存された acme/app#42 トークンが mcp__gh__merge_pull_request（一致 sha 付き）で 1 回だけ消費できる" \
  "$(run_mcp_gate "mcp__gh__merge_pull_request" "$MCP_MERGE_42_JSON")-$(run_mcp_gate "mcp__gh__merge_pull_request" "$MCP_MERGE_42_JSON")" \
  "allow-ask"


# R3 回帰テスト（パイプ cd &&・継承 CDPATH・子シェル GIT_DIR・--git-dir 単独作業ツリー不一致・組み込み alias 優先・非引用 heredoc 置換・FETCH_HEAD・ハイフン入り URL 無し ID・省略長オプション・関数定義・終了済み if・merge -h・内部キー直指定・公開形式 consume・2>&1 リダイレクト）
python3 -B "$YT" approval grant --action merge --target "acme/app@FETCH_HEAD" --chat-approved --source "octopus" >/dev/null 2>&1
check "複数マージ元になり得る FETCH_HEAD への merge 承認発行を拒否する" "$?" "1"
cat >"$WORK/pr-nourl-hyphen-12.json" <<'EOF'
{"id":"pr-acme-web-app-12","choices":["マージ"],"reply":"マージ","repliedAt":"2026-12-06T06:06:00Z","handledAt":""}
EOF
python3 -B "$YT" approval grant --action merge --target "acme-web/app#12" --from-board "$WORK/pr-nourl-hyphen-12.json" >/dev/null 2>&1
check "主 URL のないハイフン入り ID（pr-acme-web-app-12）からの曖昧な owner/repo 復元を拒否する" "$?" "1"



# 5. approval.py grant と危険コマンドを同一 Bash 呼び出しに含めるバイパス（クォート分割含む）を拒否すること

check "approval.py grant と gh pr merge の同一コマンド連結は deny する" \
  "$(run_bash_gate "python3 -B \"$YT\" approval grant --action merge --target acme/app#42 --chat-approved --source test && gh pr merge 42 -R acme/app --match-head-commit $SHA_42")" "deny"

check "grant のクォート分割（gr\"ant\"）と gh pr merge の連結も deny する" \
  "$(run_bash_gate "python3 -B \"$YT\" approval gr\"ant\" --action merge --target acme/app#42 --chat-approved --source test && gh pr merge 42 -R acme/app --match-head-commit $SHA_42")" "deny"

check "PR 番号を省略した gh pr comment は、承認なしでも deny でなく ask する" "$(run_bash_gate "gh pr comment -b hello")" "ask"

check "yt.py approval grant と gh pr merge の同一コマンド連結も deny する" \
  "$(run_bash_gate "python3 -B \"$YT\" approval grant --action merge --target acme/app#42 --chat-approved --source test && gh pr merge 42 -R acme/app --match-head-commit $SHA_42")" "deny"

ln -sf "$YT" "$WORK/bin/alias-cli.py"
ln -sf "$YT" "$WORK/bin/my-yt"
check "symlink 別名経由の approval grant と gh pr merge の同一コマンド連結も deny する" \
  "$(run_bash_gate "python3 -B \"$WORK/bin/alias-cli.py\" approval grant --action merge --target acme/app#42 --chat-approved --source test && gh pr merge 42 -R acme/app --match-head-commit $SHA_42")-$(run_bash_gate "my-yt approval grant --action merge --target acme/app#42 --chat-approved --source test && gh pr merge 42 -R acme/app --match-head-commit $SHA_42")" "deny-deny"

printf '[]\n' >"$WORK/approvals/corrupt-array.json"
check "承認ディレクトリに配列 JSON が混入しても fail-open せず ask を返す" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "ask"
rm -f "$WORK/approvals/corrupt-array.json"

# --- PR 5: 2相承認トークン・多段ヒットロールバック・pure-base-merge・AWS デプロイ拡張 ---
run_hook_tu() {
  local ev="$1" tu="$2" cmd="$3" cwd="${4:-$WORK/repo}"
  jq -nc --arg c "$cmd" --arg cw "$cwd" --arg t "$tu" '{session_id:"s1", tool_use_id:$t, cwd:$cw, tool_name:"Bash", tool_input:{command:$c}}' |
    python3 -B "$YT" hook "$ev"
}

rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "2phase ok" --head-sha "$SHA_42" >/dev/null
d_pre="$(run_hook_tu stop-gate "tu-post-1" "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42" | jq -r '.hookSpecificOutput.permissionDecision // empty')"
state_after_pre="$(python3 -B -c "import glob,json; fs=glob.glob('$WORK/approvals/*.json'); print(json.load(open(fs[0]))['state'] if fs else 'none')")"
run_hook_tu stop-gate-post "tu-post-1" "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42" >/dev/null
count_after_post="$(ls -1 "$WORK/approvals"/*.json 2>/dev/null | wc -l | tr -d ' ')"
check "2相トークン: PreToolUse で RESERVED に遷移し PostToolUse で削除され、再試行は ask する" \
  "${d_pre:-allow}-${state_after_pre}-${count_after_post}-$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" \
  "allow-RESERVED-0-ask"

python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "2phase fail closed" --head-sha "$SHA_42" >/dev/null
d_pre2="$(run_hook_tu stop-gate "tu-fail-1" "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42" | jq -r '.hookSpecificOutput.permissionDecision // empty')"
run_hook_tu stop-gate-failure "tu-fail-1" "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42" >/dev/null
count_after_fail="$(ls -1 "$WORK/approvals"/*.json 2>/dev/null | wc -l | tr -d ' ')"
check "2相トークン: PostToolUseFailure も外部副作用未完了を保証できないため fail-closed 削除し再試行は ask になる" \
  "${d_pre2:-allow}-${count_after_fail}-$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" \
  "allow-0-ask"

rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
python3 -B -c "import json,time; open('$WORK/approvals/expired-lease.json','w').write(json.dumps({'id':'expired-lease','action':'deploy','state':'RESERVED','invocationId':'tu:exp','leaseUntil':time.time()-10,'expiresAt':time.time()+600,'normalizedTargets':['aws']}))"
python3 -B -c "import json,time; open('$WORK/approvals/inf-lease.json','w').write(json.dumps({'id':'inf-lease','action':'deploy','state':'RESERVED','invocationId':'tu:inf','leaseUntil':float('inf'),'expiresAt':time.time()+600,'normalizedTargets':['aws']}))"
run_hook_tu stop-gate-failure "exp" "aws ecs update-service --cluster c --service s" >/dev/null
run_hook_tu stop-gate-failure "inf" "aws ecs update-service --cluster c --service s" >/dev/null
exp_count="$(ls -1 "$WORK/approvals"/*.json 2>/dev/null | wc -l | tr -d ' ')"
check "2相トークン: leaseUntil 切れや非有限(inf)の RESERVED トークンは release 時も再利用せず fail-closed 削除する" "$exp_count" "0"

# H4: tool_use_id 欠落の PostToolUseFailure は返却せず、CLI commit/release の --invocation-id と --token-id は AND 照合
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
grant_out_h4="$(python3 -B "$YT" approval grant --action deploy --target "aws:$WORK/repo" --chat-approved --source "h4 ok")"
tid_h4="$(jq -r '.granted' <<<"$grant_out_h4")"
python3 -B "$YT" approval reserve --action deploy --target "aws:$WORK/repo" --invocation-id "tu:owner-a" >/dev/null
and_miss_rc=0
python3 -B "$YT" approval release --invocation-id "tu:owner-b" --token-id "$tid_h4" >/dev/null 2>&1 || and_miss_rc=$?
jq -nc --arg cw "$WORK/repo" '{session_id:"s1", cwd:$cw, tool_name:"Bash", tool_input:{command:"aws ecs update-service --cluster c --service s"}}' |
  python3 -B "$YT" hook stop-gate-failure >/dev/null
state_h4="$(python3 -B -c "import json; print(json.load(open('$WORK/approvals/${tid_h4}.json'))['state'])")"
and_hit="$(python3 -B "$YT" approval release --invocation-id "tu:owner-a" --token-id "$tid_h4" | jq -r '.released')"
check "H4: release の invocation+token AND 照合と tool_use_id 欠落時非返却" "${and_miss_rc}-${state_h4}-${and_hit}" "1-RESERVED-1"

# H5: 複合コマンド・後続コマンド付き（aws ... && cd /tmp）は Pre 後の失敗で返却せず fail-closed 削除する
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
python3 -B "$YT" approval grant --action deploy --target "aws:$WORK/repo" --chat-approved --source "h5 ok" >/dev/null
d_comp="$(run_hook_tu stop-gate "tu-comp-1" "aws ecs update-service --cluster c --service s && cd /tmp" | jq -r '.hookSpecificOutput.permissionDecision // empty')"
run_hook_tu stop-gate-failure "tu-comp-1" "aws ecs update-service --cluster c --service s && cd /tmp" >/dev/null
comp_cnt="$(ls -1 "$WORK/approvals"/*.json 2>/dev/null | wc -l | tr -d ' ')"
check "H5: 複合・後続コマンドあり時は PostToolUseFailure で再利用させず削除する" \
  "${d_comp:-allow}-${comp_cnt}-$(run_bash_gate "aws ecs update-service --cluster c --service s")" \
  "allow-0-ask"

rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "multi rollback" --head-sha "$SHA_42" >/dev/null
multi_res="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42 && gh pr merge 99 -R acme/app --squash --match-head-commit $SHA_42")"
state_after_multi="$(python3 -B -c "import glob,json; fs=glob.glob('$WORK/approvals/*.json'); print(json.load(open(fs[0]))['state'] if fs else 'none')")"
check "多段ヒット片側ブロック時: 予約済みトークンをロールバックして deny し、単独実行が allow になる" \
  "${multi_res}-${state_after_multi}-$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" \
  "deny-AVAILABLE-allow"

# AWS デプロイ検出拡張（全 11 操作 + 値付き/中間--cli-error-format/未知グローバルオプション）
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
aws_10=""
for acmd in \
  "aws cloudformation deploy --stack-name s" \
  "aws amplify start-deployment --app-id a --branch-name main" \
  "aws amplify create-deployment --app-id a --branch-name main" \
  "aws amplify start-job --app-id a --branch-name main --job-type RELEASE" \
  "aws ecs update-service --cluster c --service s" \
  "aws ecs create-service --cluster c --service s" \
  "aws ecs deploy --cluster c --service s" \
  "aws lambda update-function-code --function-name fn --zip-file fileb://a.zip" \
  "aws lambda update-function-configuration --function-name fn --timeout 5" \
  "aws lambda create-function --function-name fn" \
  "aws lambda publish-version --function-name fn" \
  "aws --ca-bundle /etc/ssl/c.pem --cli-read-timeout 10 --query foo ecs --region us-east-1 --cli-error-format json update-service --cluster c --service s" \
  "aws ecs --future-opt val update-service --cluster c --service s" \
  "aws --future-flag val ecs update-service --cluster c --service s"; do
  aws_10="${aws_10}$(run_bash_gate "$acmd")-"
done
check "AWS 全 11 デプロイ操作と値付き/中間--cli-error-format/未知グローバルオプション付き呼出をすべて ask する" \
  "${aws_10%-}" \
  "ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask-ask"
python3 -B "$YT" approval grant --action deploy --target "aws:$WORK/repo" --chat-approved --source "aws deploy ok" >/dev/null
check "aws deploy トークンで --ca-bundle 付きの aws ecs update-service が 1 回だけ通る" \
  "$(run_bash_gate "aws --ca-bundle /etc/ssl/c.pem --region ap-northeast-1 ecs update-service --cluster c --service s")-$(run_bash_gate "aws ecs update-service --cluster c --service s")" \
  "allow-ask"

# 実ローカル Git リポジトリでの pure-base-merge（git merge-tree --write-tree）検証と H1 base 変更拒否
PBM="$WORK/pbm-repo"
mkdir -p "$PBM"
git -C "$PBM" init -q --template="" -b main
git -C "$PBM" config user.name "Test"
git -C "$PBM" config user.email "test@example.com"
git -C "$PBM" config commit.gpgsign false
printf 'base1\n' >"$PBM/base.txt"
git -C "$PBM" add base.txt && git -C "$PBM" commit -q -m "base1"
git -C "$PBM" checkout -q -b feat
printf 'feat1\n' >"$PBM/feat.txt"
git -C "$PBM" add feat.txt && git -C "$PBM" commit -q -m "feat1"
SHA_F1="$(git -C "$PBM" rev-parse HEAD)"
git -C "$PBM" checkout -q main
printf 'base2\n' >>"$PBM/base.txt"
git -C "$PBM" commit -q -am "base2"
SHA_BASE_HEAD="$(git -C "$PBM" rev-parse HEAD)"
git -C "$PBM" checkout -q feat
git -C "$PBM" merge -q --no-ff main -m "merge main"
SHA_PURE="$(git -C "$PBM" rev-parse HEAD)"

# Evil merge（merge-tree と異なるツリーを隠したマージ）
git -C "$PBM" checkout -q "$SHA_F1"
git -C "$PBM" merge -q --no-ff --no-commit main
printf 'sneaky\n' >>"$PBM/feat.txt"
git -C "$PBM" add feat.txt && git -C "$PBM" commit -q -m "evil merge"
SHA_EVIL="$(git -C "$PBM" rev-parse HEAD)"

# Non-base rogue branch merge
git -C "$PBM" checkout -q "$SHA_F1"
git -C "$PBM" checkout -q -b rogue
printf 'rogue\n' >"$PBM/rogue.txt"
git -C "$PBM" add rogue.txt && git -C "$PBM" commit -q -m "rogue"
git -C "$PBM" checkout -q "$SHA_F1"
git -C "$PBM" merge -q --no-ff rogue -m "merge rogue"
SHA_ROGUE="$(git -C "$PBM" rev-parse HEAD)"

rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_F1", "baseRef": "main", "baseSha": "$SHA_BASE_HEAD", "baseRepo": "acme/app"}
}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "pbm ok" --head-sha "$SHA_F1" --base-ref "main" >/dev/null
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_F1", "baseRef": "release-evil", "baseSha": "$SHA_BASE_HEAD", "baseRepo": "acme/app"}
}
EOF
retarget_res="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_F1" "$PBM")"
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_EVIL", "baseRef": "main", "baseSha": "$SHA_BASE_HEAD", "baseRepo": "acme/app"}
}
EOF
evil_res="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_EVIL" "$PBM")"
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_ROGUE", "baseRef": "main", "baseSha": "$SHA_BASE_HEAD", "baseRepo": "acme/app"}
}
EOF
rogue_res="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_ROGUE" "$PBM")"
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_PURE", "baseRef": "main", "baseSha": "$SHA_BASE_HEAD", "baseRepo": "acme/app"}
}
EOF
pure_res="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_PURE" "$PBM")"
check "pure-base-merge: base 先変更(同一SHA)・evil マージ・非 base マージは ask し、同一 base の純粋マージのみ allow する" \
  "${retarget_res}-${evil_res}-${rogue_res}-${pure_res}" "ask-ask-ask-allow"

# H1/H2: ボード state の base と現在 PR base が食い違う場合は grant 自体を拒否する + GitHub API フォールバック（disjoint allow / conflict-overwrite reject）
cat >"$WORK/pr-base-drift.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"${SHA_F1}:main:ready","choices":["マージする"],"reply":"マージする","repliedAt":"2026-12-06T08:00:00Z","handledAt":""}
EOF
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_F1", "baseRef": "evil-base", "baseSha": "$SHA_BASE_HEAD", "baseRepo": "acme/app"}
}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-base-drift.json" >/dev/null 2>&1
check "ボード項目 state の base(main) と現在 PR base(evil-base) が不一致なら grant を拒否する" "$?" "1"

api_fallback_ok="$(PYTHONPATH="$ROOT/scripts" python3 -B - <<'PY'
import json
from yt.packs import github as gp

orig_gh = gp.gh
APP = "1111111111111111111111111111111111111111"
P2 = "2222222222222222222222222222222222222222"
CUR = "3333333333333333333333333333333333333333"
MB = "4444444444444444444444444444444444444444"
BSHA = "5555555555555555555555555555555555555555"
OID_A = "a" * 40
OID_B = "b" * 40
OID_C = "c" * 40
OID_D = "d" * 40
OID_E = "e" * 40

def make_gh(mb_tree, app_tree, p2_tree, cur_tree, truncated_cur=False):
    trees = {
        MB: {"truncated": False, "tree": mb_tree},
        APP: {"truncated": False, "tree": app_tree},
        P2: {"truncated": False, "tree": p2_tree},
        CUR: {"truncated": truncated_cur, "tree": cur_tree},
    }
    def fake(args, timeout=120):
        ep = args[1]
        if ep == f"repos/acme/app/commits/{CUR}":
            return json.dumps({"parents": [{"sha": APP}, {"sha": P2}]})
        if ep == f"repos/acme/app/compare/{P2}...{BSHA}":
            return "identical"
        if ep == f"repos/acme/app/compare/{APP}...{P2}":
            return MB
        for sha_k, obj in trees.items():
            if ep == f"repos/acme/app/git/trees/{sha_k}?recursive=1":
                return json.dumps(obj)
        return None
    return fake

mb_base = [{"path": "base.txt", "mode": "100644", "type": "blob", "sha": OID_A}]
app_feat = mb_base + [{"path": "feat.txt", "mode": "100644", "type": "blob", "sha": OID_B}]
p2_upd = [{"path": "base.txt", "mode": "100644", "type": "blob", "sha": OID_C}]
cur_ok = p2_upd + [{"path": "feat.txt", "mode": "100644", "type": "blob", "sha": OID_B}]

gp.gh = make_gh(mb_base, app_feat, p2_upd, cur_ok)
ok_disjoint = gp.verify_pure_base_merge("acme", "app", "42", APP, CUR, base_ref="main", current_base_ref="main", current_base_sha=BSHA, base_repo="acme/app")

app_conflict = [{"path": "base.txt", "mode": "100644", "type": "blob", "sha": OID_D}]
gp.gh = make_gh(mb_base, app_conflict, p2_upd, p2_upd)
bad_overlap = gp.verify_pure_base_merge("acme", "app", "42", APP, CUR, base_ref="main", current_base_ref="main", current_base_sha=BSHA, base_repo="acme/app")

cur_evil = cur_ok + [{"path": "evil.txt", "mode": "100644", "type": "blob", "sha": OID_E}]
gp.gh = make_gh(mb_base, app_feat, p2_upd, cur_evil)
bad_evil = gp.verify_pure_base_merge("acme", "app", "42", APP, CUR, base_ref="main", current_base_ref="main", current_base_sha=BSHA, base_repo="acme/app")

gp.gh = make_gh(mb_base, app_feat, p2_upd, cur_ok)
bad_retarget = gp.verify_pure_base_merge("acme", "app", "42", APP, CUR, base_ref="main", current_base_ref="dev", current_base_sha=BSHA, base_repo="acme/app")

cur_mode_flip = [{"path": "base.txt", "mode": "100755", "type": "blob", "sha": OID_C}, {"path": "feat.txt", "mode": "100644", "type": "blob", "sha": OID_B}]
gp.gh = make_gh(mb_base, app_feat, p2_upd, cur_mode_flip)
bad_mode = gp.verify_pure_base_merge("acme", "app", "42", APP, CUR, base_ref="main", current_base_ref="main", current_base_sha=BSHA, base_repo="acme/app")

gp.gh = make_gh(mb_base, app_feat, p2_upd, cur_ok, truncated_cur=True)
bad_trunc = gp.verify_pure_base_merge("acme", "app", "42", APP, CUR, base_ref="main", current_base_ref="main", current_base_sha=BSHA, base_repo="acme/app")

app_df = mb_base + [{"path": "foo", "mode": "100644", "type": "blob", "sha": OID_B}]
p2_df = mb_base + [{"path": "foo", "mode": "040000", "type": "tree", "sha": OID_D}, {"path": "foo/bar", "mode": "100644", "type": "blob", "sha": OID_C}]
cur_df = app_df + [{"path": "foo/bar", "mode": "100644", "type": "blob", "sha": OID_C}]
gp.gh = make_gh(mb_base, app_df, p2_df, cur_df)
bad_df = gp.verify_pure_base_merge("acme", "app", "42", APP, CUR, base_ref="main", current_base_ref="main", current_base_sha=BSHA, base_repo="acme/app")

gp.gh = orig_gh
print(f"{ok_disjoint}-{bad_overlap}-{bad_evil}-{bad_retarget}-{bad_mode}-{bad_trunc}-{bad_df}")
PY
)"
check "pure-base-merge API(Git Trees): disjoint は True、競合・extra・retarget・mode変更・truncated・D/F衝突は False" "$api_fallback_ok" "True-False-False-False-False-False-False"

# Round 4 regression checks (H1-H7, M1)
# H1: grant fails closed if baseRef/baseRepo missing from pr_meta_fetcher, and stored token missing baseRef/baseRepo fails closed
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_42"}
}
EOF
grant_no_meta_rc=0
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "no meta" --head-sha "$SHA_42" >/dev/null 2>&1 || grant_no_meta_rc=$?
python3 -B - <<PY
import json, time
open("$WORK/approvals/forged-nobase.json", "w").write(json.dumps({
    "id": "forged-nobase",
    "action": "merge",
    "state": "AVAILABLE",
    "normalizedTargets": ['pr-merge-v1:["acme/app#42","$SHA_42"]'],
    "expiresAt": time.time() + 600,
}))
PY
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_42", "baseRef": "main", "baseRepo": "acme/app"}
}
EOF
forged_res="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")"
check "H1: baseRef/baseRepo 欠落時は grant 拒否(1)かつ手動トークンも fail-closed(ask)" "${grant_no_meta_rc}-${forged_res}" "1-ask"

# H2 local: merge.<name>.driver / info/attributes escapes local fast path to API (rejecting evil merge despite local driver=true)
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_F1", "baseRef": "main", "baseSha": "$SHA_BASE_HEAD", "baseRepo": "acme/app"}
}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "drv test" --head-sha "$SHA_F1" >/dev/null
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_PURE", "baseRef": "main", "baseSha": "$SHA_BASE_HEAD", "baseRepo": "acme/app"}
}
EOF
git -C "$PBM" config merge.evil-driver.driver true
drv_cfg_escape="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_PURE" "$PBM")"
git -C "$PBM" config --unset merge.evil-driver.driver || true
mkdir -p "$PBM/.git/info"
cat >"$PBM/.git/info/attributes" <<'EOF'
* merge=ours
EOF
drv_attr_escape="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_PURE" "$PBM")"
rm -f "$PBM/.git/info/attributes"
check "H2 local: merge.*.driver 単独および info/attributes 単独でもローカル検証を信用せず API フォールバックする" "${drv_cfg_escape}-${drv_attr_escape}" "ask-ask"

# H6: malformed expiresAt (NaN/bool/<=0/overflow) + lock contention deadline fail closed
h6_ok="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/approvals" <<'PY'
import fcntl, json, math, os, subprocess, sys, time
from yt import approval

adir = sys.argv[1]
os.environ["YOUR_TURN_APPROVAL_DIR"] = adir
for k in os.listdir(adir):
    if k.endswith(".json"):
        os.unlink(os.path.join(adir, k))
bad_vals = [float("nan"), True, False, 0, -5, "1e309"]
for i, v in enumerate(bad_vals):
    raw = json.dumps({"id": f"b{i}", "action": "deploy", "state": "AVAILABLE", "normalizedTargets": ["aws"], "expiresAt": v}, allow_nan=True)
    open(os.path.join(adir, f"b{i}.json"), "w").write(raw)
r_none = approval.reserve_record("deploy", ["aws"])
rem_bad = [f for f in os.listdir(adir) if f.endswith(".json")]

open(os.path.join(adir, "good.json"), "w").write(json.dumps({
    "id": "good", "action": "deploy", "state": "AVAILABLE", "normalizedTargets": ["aws"], "expiresAt": time.time() + 600
}))
r_exp_dl = approval.reserve_record("deploy", ["aws"], deadline=time.monotonic() - 0.1)
p = subprocess.Popen([sys.executable, "-c", "import fcntl,time,sys; f=open(sys.argv[1],'a+'); fcntl.flock(f.fileno(),fcntl.LOCK_EX); print('locked',flush=True); time.sleep(0.5)", os.path.join(adir, ".approval.lock")], stdout=subprocess.PIPE, text=True)
p.stdout.readline()
c_locked = approval.consume_record("deploy", ["aws"], deadline=time.monotonic() + 0.08)
p.wait(timeout=3)
print(f"{r_none is None}-{len(rem_bad)}-{r_exp_dl is None}-{c_locked}")
PY
)"
check "H6: NaN/bool/<=0/overflow の expiresAt 破棄 + 期限切れ/ロック競合で fail-closed" "$h6_ok" "True-0-True-1"

# H4: partial rollback fails closed to deny with 0 recovered if release_token_ids raises, plus approval commit AND check
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
python3 -B "$YT" approval grant --action deploy --target "aws:$WORK/repo" --chat-approved --source "h4 rb" >/dev/null
h4_ro_out="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/repo" <<'PY'
import io, json, sys
from yt import stop_gate

def fail_release(*_a, **_kw):
    raise OSError("disk full")

stop_gate.release_token_ids = fail_release
sys.stdin = io.StringIO(json.dumps({
    "session_id": "s-ro",
    "tool_use_id": "tu-ro-1",
    "cwd": sys.argv[1],
    "tool_name": "Bash",
    "tool_input": {"command": "aws ecs update-service --cluster c --service s && npm publish"},
}))
stop_gate._run()
PY
)"
h4_ro_dec="$(jq -r '.hookSpecificOutput.permissionDecision // empty' <<<"$h4_ro_out")"
h4_ro_rec="$(grep -q "0 件を回収" <<<"$h4_ro_out" && echo zero || echo other)"
check "H4: ロールバック書込失敗時も一括許可(ask)に逃さず deny かつ回収 0 件を報告する" "${h4_ro_dec}-${h4_ro_rec}" "deny-zero"

rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
python3 -B "$YT" approval grant --action deploy --target "aws:$WORK/repo" --chat-approved --source "and commit" >/dev/null
tid_cm="$(run_hook_tu stop-gate "tu-cm-a" "aws ecs update-service --cluster c --service s >/dev/null"; python3 -B -c "import glob,json; print(json.load(open(glob.glob('$WORK/approvals/*.json')[0]))['id'])")"
cm_miss_rc=0
python3 -B "$YT" approval commit --invocation-id "tu:tu-cm-b" --token-id "$tid_cm" >/dev/null 2>&1 || cm_miss_rc=$?
cm_still="$(ls -1 "$WORK/approvals"/*.json 2>/dev/null | wc -l | tr -d ' ')"
cm_hit="$(python3 -B "$YT" approval commit --invocation-id "tu:tu-cm-a" --token-id "$tid_cm" | jq -r '.committed')"
check "H4: approval commit も invocation+token AND 照合し不一致では消さない" "${cm_miss_rc}-${cm_still}-${cm_hit}" "1-1-1"

# H5: sh -c nested shell (with or without trailing cd .) is non-releasable
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_42", "baseRef": "main", "baseRepo": "acme/app"}
}
EOF
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "h5 wrapper cd" --head-sha "$SHA_42" >/dev/null
w_pre="$(run_hook_tu stop-gate "tu-wrap-1" "sh -c \"gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42\" && cd ." | jq -r '.hookSpecificOutput.permissionDecision // empty')"
run_hook_tu stop-gate-failure "tu-wrap-1" "sh -c \"gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42\" && cd ." >/dev/null
w_cnt="$(ls -1 "$WORK/approvals"/*.json 2>/dev/null | wc -l | tr -d ' ')"
check "H5: sh -c ラッパ＋後続 cd の failure 時はトークンを返却せず削除する" "${w_pre:-allow}-${w_cnt}-$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "allow-0-ask"

rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "h5 wrapper plain" --head-sha "$SHA_42" >/dev/null
wp_pre="$(run_hook_tu stop-gate "tu-wrap-2" "sh -c \"gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42\"" | jq -r '.hookSpecificOutput.permissionDecision // empty')"
run_hook_tu stop-gate-failure "tu-wrap-2" "sh -c \"gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42\"" >/dev/null
wp_cnt="$(ls -1 "$WORK/approvals"/*.json 2>/dev/null | wc -l | tr -d ' ')"
check "H5: 単独の sh -c ラッパでも failure 時はトークンを返却せず削除する" "${wp_pre:-allow}-${wp_cnt}-$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "allow-0-ask"

# H7 + M1: aws cd binding and boolean vs valued global option parsing
EVIL_AWS="$WORK/evil-aws-dir"
mkdir -p "$EVIL_AWS"
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
python3 -B "$YT" approval grant --action deploy --target "aws:$WORK/repo" --chat-approved --source "aws cwd" >/dev/null
evil_aws_res="$(run_bash_gate "cd \"$EVIL_AWS\" && aws ecs update-service --cluster c --service s")"
check "H7: cd 別ディレクトリ && aws ecs は元の cwd 用トークンを誤消費しない" "$evil_aws_res" "ask"
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
check "M1: aws lambda get-function --function-name publish-version を誤検出しない" "$(run_bash_gate "aws lambda get-function --function-name publish-version")" "allow"
check "M1: aws --no-cli-pager lambda get-function --function-name publish-version を誤検出しない" "$(run_bash_gate "aws --no-cli-pager lambda get-function --function-name publish-version")" "allow"
check "M1: aws --no-cli-pager lambda update-function-code は停止対象として検出する" "$(run_bash_gate "aws --no-cli-pager lambda update-function-code --function-name fn")" "ask"
check "M1: aws --cli-pager cat lambda update-function-code は停止対象として検出する" "$(run_bash_gate "aws --cli-pager cat lambda update-function-code --function-name fn")" "ask"

# Round 5 regression checks
# H2 (rollback lock contention): release_token_ids bounded deadline still returns deny within timeout
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
python3 -B "$YT" approval grant --action deploy --target "aws:$WORK/repo" --chat-approved --source "r5 lock rb" >/dev/null
h2_rb_out="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/approvals" "$WORK/repo" <<'PY'
import io, json, os, subprocess, sys, time
from yt import approval, stop_gate

adir, rdir = sys.argv[1], sys.argv[2]
orig_release = stop_gate.release_token_ids
p_holder = None

def contend_then_release(tids, force_rollback=False, deadline=None):
    global p_holder
    assert deadline is not None
    p_holder = subprocess.Popen(
        [sys.executable, "-c", "import fcntl,time,sys; f=open(sys.argv[1],'a+'); fcntl.flock(f.fileno(),fcntl.LOCK_EX); print('locked',flush=True); time.sleep(0.45)", os.path.join(adir, ".approval.lock")],
        stdout=subprocess.PIPE,
        text=True,
    )
    p_holder.stdout.readline()
    return orig_release(tids, force_rollback=force_rollback, deadline=min(deadline, time.monotonic() + 0.12))

stop_gate.release_token_ids = contend_then_release
t0 = time.monotonic()
sys.stdin = io.StringIO(json.dumps({
    "session_id": "s-r5-rb",
    "tool_use_id": "tu-r5-rb",
    "cwd": rdir,
    "tool_name": "Bash",
    "tool_input": {"command": "aws ecs update-service --cluster c --service s && npm publish"},
}))
stop_gate._run()
elapsed = time.monotonic() - t0
stop_gate.release_token_ids = orig_release
if p_holder is not None:
    p_holder.wait(timeout=4)
assert elapsed < 4.5, f"took {elapsed}"
PY
)"
h2_rb_dec="$(jq -r '.hookSpecificOutput.permissionDecision // empty' <<<"$h2_rb_out")"
h2_rb_zero="$(grep -q "0 件を回収" <<<"$h2_rb_out" && echo zero || echo other)"
check "R5-H2: ロック競合が続く partial rollback でも期限内で deny を返し回収 0 件を報告する" "${h2_rb_dec}-${h2_rb_zero}" "deny-zero"

# H3: merge.default config and GIT_ATTR_SOURCE escape local path to API fallback
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_F1", "baseRef": "main", "baseSha": "$SHA_BASE_HEAD", "baseRepo": "acme/app"}
}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "r5 attr" --head-sha "$SHA_F1" >/dev/null
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_PURE", "baseRef": "main", "baseSha": "$SHA_BASE_HEAD", "baseRepo": "acme/app"}
}
EOF
git -C "$PBM" config merge.default resolve
def_escape="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_PURE" "$PBM")"
git -C "$PBM" config --unset merge.default || true
r5_attr_src="$(GIT_ATTR_SOURCE="$WORK/fake-attr" PYTHONPATH="$ROOT/scripts" python3 -B - <<'PY'
from yt.packs import github as gp
env = gp._pure_git_env()
print(f"{'GIT_ATTR_SOURCE' in env}-{env.get('GIT_ATTR_NOSYSTEM')}")
PY
)"
check "R5-H3: merge.default 時は API フォールバック(ask)し _pure_git_env が GIT_ATTR_SOURCE を除き GIT_ATTR_NOSYSTEM=1 を強制する" "${def_escape}-${r5_attr_src}" "ask-False-1"

# M6: Git Trees API rejects missing truncated, invalid mode, intra-tree D/F, orphan tree; H4: case-sensitive paths; M5: pr_meta_fetcher=None; L3/L4; Reg-M1
r5_api_checks="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/approvals" <<'PY'
import json, os, sys, time
from yt import approval
from yt.packs import github as gp

orig_gh = gp.gh
APP = "1111111111111111111111111111111111111111"
P2 = "2222222222222222222222222222222222222222"
CUR = "3333333333333333333333333333333333333333"
MB = "4444444444444444444444444444444444444444"
BSHA = "5555555555555555555555555555555555555555"
O1, O2, O3 = "a" * 40, "b" * 40, "c" * 40
mb_t = [{"path": "base.txt", "mode": "100644", "type": "blob", "sha": O1}]
app_t = mb_t + [{"path": "feat.txt", "mode": "100644", "type": "blob", "sha": O2}]
p2_t = [{"path": "base.txt", "mode": "100644", "type": "blob", "sha": O3}]
cur_ok = p2_t + [{"path": "feat.txt", "mode": "100644", "type": "blob", "sha": O2}]

def run_tree_case(cur_obj):
    trees = {
        MB: {"truncated": False, "tree": mb_t},
        APP: {"truncated": False, "tree": app_t},
        P2: {"truncated": False, "tree": p2_t},
        CUR: cur_obj,
    }
    def fake(args, timeout=120):
        ep = args[1]
        if ep == f"repos/acme/app/commits/{CUR}":
            return json.dumps({"parents": [{"sha": APP}, {"sha": P2}]})
        if ep == f"repos/acme/app/compare/{P2}...{BSHA}":
            return "identical"
        if ep == f"repos/acme/app/compare/{APP}...{P2}":
            return MB
        for k, v in trees.items():
            if ep == f"repos/acme/app/git/trees/{k}?recursive=1":
                return json.dumps(v)
        return None
    gp.gh = fake
    return gp.verify_pure_base_merge("acme", "app", "42", APP, CUR, base_ref="main", current_base_ref="main", current_base_sha=BSHA, base_repo="acme/app")

bad_missing_trunc = run_tree_case({"tree": cur_ok})
bad_mode = run_tree_case({"truncated": False, "tree": p2_t + [{"path": "feat.txt", "mode": "999999", "type": "blob", "sha": O2}]})
bad_intra_df = run_tree_case({"truncated": False, "tree": cur_ok + [{"path": "sub", "mode": "100644", "type": "blob", "sha": O1}, {"path": "sub/x", "mode": "100644", "type": "blob", "sha": O2}]})
bad_orphan_tree = run_tree_case({"truncated": False, "tree": cur_ok + [{"path": "empty_dir", "mode": "040000", "type": "tree", "sha": O1}]})
gp.gh = orig_gh

# H4 case-sensitive normcase
orig_nc = os.path.normcase
os.path.normcase = lambda p: p
try:
    t_up = approval.normalize_targets("aws:/tmp/App")
    t_lo = approval.normalize_targets("aws:/tmp/app")
    case_disjoint = t_up.isdisjoint(t_lo)
finally:
    os.path.normcase = orig_nc

# M5: pr_meta_fetcher=None fails closed even if remote_sha_fetcher matches headSha
adir = sys.argv[1]
os.environ["YOUR_TURN_APPROVAL_DIR"] = adir
for k in os.listdir(adir):
    if k.endswith(".json"):
        os.unlink(os.path.join(adir, k))
m5_rec = {"id": "m5", "action": "merge", "state": "AVAILABLE", "prRef": "acme/app#42", "headSha": APP, "baseRef": "main", "baseRepo": "acme/app", "expiresAt": time.time() + 600}
res_m5 = approval._verify_pr_merge_candidate(m5_rec, [("acme", "app", "42", APP, APP)], {}, time.monotonic() + 5.0, lambda o, r, n: APP, None, None, "")

# L3: corrupted token does not break valid sibling
open(os.path.join(adir, "00-corrupt.json"), "w").write(json.dumps({
    "id": "corrupt", "action": "deploy", "state": "AVAILABLE", "createdAt": "bad-float", "expiresAt": time.time() + 600, "normalizedTargets": ["other"]
}))
open(os.path.join(adir, "01-badpr.json"), "w").write(json.dumps({
    "id": "badpr", "action": "merge", "state": "AVAILABLE", "prRef": "noslash", "headSha": APP, "createdAt": "bad", "expiresAt": time.time() + 600, "normalizedTargets": ["other"]
}))
open(os.path.join(adir, "02-valid.json"), "w").write(json.dumps({
    "id": "valid-dep", "action": "deploy", "state": "AVAILABLE", "createdAt": time.time(), "expiresAt": time.time() + 600, "normalizedTargets": ["aws:/tmp/ok-dir"]
}))
res_l3 = approval.reserve_record("deploy", ["aws:/tmp/ok-dir"]) == "valid-dep"

# L4: verify_board_item prioritizes state SHA over headRefOid
bitem = os.path.join(adir, "bitem.json")
open(bitem, "w").write(json.dumps({
    "id": "pr-acme-app-42", "url": "https://github.com/acme/app/pull/42",
    "state": f"{APP}:main:ready", "headRefOid": CUR,
    "choices": ["マージする"], "reply": "マージする", "repliedAt": "2026-12-08T00:00:00Z", "handledAt": ""
}))
bi = approval.verify_board_item(bitem, adir, "merge", "acme/app#42", approval.validate_merge_target("acme/app#42"))

print(f"{bad_missing_trunc}-{bad_mode}-{bad_intra_df}-{bad_orphan_tree}-{case_disjoint}-{res_m5}-{res_l3}-{bi['boardSha'] == APP}")
PY
)"
check "R5: Git Trees厳格検証・case-sensitiveパス・fetcherなしfail-closed・破損耐性・state優先" \
  "$r5_api_checks" "False-False-False-False-True-False-True-True"

# Reg-M1: sh -c "git push origin main" must NOT be escalated to force_push
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
check "R5-RegM1: sh -c 内の通常 git push origin main は force_push に誤昇格せず allow する" \
  "$(run_bash_gate 'sh -c "git push origin main"')" "allow"

# Surgical R5+ fixes: H2 deadline config fail-closed + H3 merge.directoryRenames + H4 legacy rawTarget check
git -C "$PBM" config merge.directoryRenames true
rm -rf "$WORK/approvals" && mkdir -p "$WORK/approvals"
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_F1", "baseRef": "main", "baseSha": "$SHA_BASE_HEAD", "baseRepo": "acme/app"}
}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --chat-approved --source "dirren" --head-sha "$SHA_F1" >/dev/null
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": {"headSha": "$SHA_PURE", "baseRef": "main", "baseSha": "$SHA_BASE_HEAD", "baseRepo": "acme/app"}
}
EOF
dirren_esc="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_PURE" "$PBM")"
git -C "$PBM" config --unset merge.directoryRenames || true
check "H3: merge.directoryRenames=true 設定時もローカル検証を信用せず API フォールバックする" "$dirren_esc" "ask"

surg_py="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/approvals" "$WORK/repo" <<'PY'
import json, os, sys, time
from yt import approval, stop_gate

adir, rdir = sys.argv[1], sys.argv[2]
os.environ["YOUR_TURN_APPROVAL_DIR"] = adir

# H2: expired _ACTIVE_DEADLINE forces _has_configured_force_push to fail closed (True)
stop_gate._ACTIVE_DEADLINE = time.monotonic() - 1.0
try:
    h2_exp = stop_gate._has_configured_force_push({rdir}, [], None, [], [])
finally:
    stop_gate._ACTIVE_DEADLINE = None

# H4: legacy lowercase token with rawTarget="aws:/tmp/App" rejects wanted=["aws:/tmp/app"] on case-sensitive FS
for k in os.listdir(adir):
    if k.endswith(".json"):
        os.unlink(os.path.join(adir, k))
open(os.path.join(adir, "legacy-case.json"), "w").write(json.dumps({
    "id": "legacy-case", "action": "deploy", "state": "AVAILABLE",
    "rawTarget": "aws:/tmp/App", "normalizedTargets": ["aws:/tmp/app"],
    "expiresAt": time.time() + 600,
}))
orig_nc = os.path.normcase
os.path.normcase = lambda p: p
try:
    h4_legacy_reject = approval.reserve_record("deploy", ["aws:/tmp/app"]) is None
finally:
    os.path.normcase = orig_nc

print(f"{h2_exp}-{h4_legacy_reject}")
PY
)"
check "H2/H4: 設定取得期限切れ時の fail-closed(True) と旧小文字トークンの rawTarget 再検査(True)" "$surg_py" "True-True"

# Issue #87: ボード承認済み操作の明示 permissionDecision: "allow" と安全境界の検証
run_bash_gate_raw() {
  local cmd="$1" cwd="${2:-$WORK/repo}" d
  d="$(jq -nc --arg c "$cmd" --arg cw "$cwd" '{session_id:"s87", cwd:$cw, tool_name:"Bash", tool_input:{command:$c}}' |
    python3 -B "$YT" hook stop-gate | jq -r '.hookSpecificOutput.permissionDecision // empty')"
  echo "${d:-passthrough}"
}

run_mcp_gate_raw() {
  local tool="$1" inp="${2:-}" d
  [ -n "$inp" ] || inp='{}'
  d="$(jq -nc --arg t "$tool" --arg cw "$WORK/repo" --argjson i "$inp" '{session_id:"s87", cwd:$cw, tool_name:$t, tool_input:$i}' |
    python3 -B "$YT" hook stop-gate | jq -r '.hookSpecificOutput.permissionDecision // empty')"
  echo "${d:-passthrough}"
}

mint_pr_comment_board_token() {
  local seq="$1"
  local f="$WORK/pr-acme-app-42-s87-$seq.json"
  cat >"$f" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","ask":"PR #42 へコメントを投稿してよいか","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#42"}},"reply":"投稿する","repliedAt":"2026-12-10T01:00:${seq}Z"}
EOF
  python3 -B "$YT" approval grant --action external_post --target "acme/app#42" --from-board "$f" >/dev/null
}

rm -f "$WORK/approvals/"*.json

# 1. --from-board 由来の単一 gh pr comment は明示 allow を返す
mint_pr_comment_board_token "01"
check "Issue#87: --from-board の単一 gh pr comment は明示 allow を返す" \
  "$(run_bash_gate_raw "gh pr comment 42 -R acme/app -b hello")" "allow"

# 2. クォート付き heredoc（本文にバッククォート含む）でも明示 allow を返す
mint_pr_comment_board_token "02"
check "Issue#87: クォート付き heredoc の gh pr comment は明示 allow を返す" \
  "$(run_bash_gate_raw $'gh pr comment 42 -R acme/app -F - <<\'EOF\'\nhello `code` world\nEOF')" "allow"

# 3. 単純な cd && gh pr comment も明示 allow を返す
mint_pr_comment_board_token "03"
check "Issue#87: 単純な cd && gh pr comment は明示 allow を返す" \
  "$(run_bash_gate_raw "cd \"$WORK/repo\" && gh pr comment 42 -R acme/app -b hello")" "allow"

# 4. レビューコメント返信 API（.../replies）はトークン無しで ask、--from-board ありで allow
check "Issue#143: gh api .../comments/.../replies はトークン無しでは ask で止める" \
  "$(run_bash_gate_raw "gh api -X POST repos/acme/app/pulls/42/comments/101/replies -f body=ok")" "ask"
mint_pr_comment_board_token "04"
check "Issue#87: gh api .../comments/.../replies は --from-board トークンありで明示 allow を返す" \
  "$(run_bash_gate_raw "gh api -X POST repos/acme/app/pulls/42/comments/101/replies -f body=ok")" "allow"

# 5. --chat-approved 由来トークンは明示 allow にせず passthrough
python3 -B "$YT" approval grant --action external_post --target "acme/app#42" --chat-approved --source "会話承認" >/dev/null
check "Issue#87: --chat-approved の gh pr comment は allow ではなく passthrough" \
  "$(run_bash_gate_raw "gh pr comment 42 -R acme/app -b hello")" "passthrough"

# 6. 複合コマンド・source・無クォート heredoc・リダイレクト・ラッパ・パス指定・DELETE は passthrough に落とす
mint_pr_comment_board_token "05"
check "Issue#87: 複合コマンド（echo && gh pr comment）は passthrough" \
  "$(run_bash_gate_raw "echo hi && gh pr comment 42 -R acme/app -b hello")" "passthrough"

mint_pr_comment_board_token "06"
check "Issue#87: source 混在（source /tmp/x && gh pr comment）は passthrough" \
  "$(run_bash_gate_raw "source /tmp/x.sh && gh pr comment 42 -R acme/app -b hello")" "passthrough"

mint_pr_comment_board_token "07"
check "Issue#87: 無クォート heredoc の gh pr comment は passthrough" \
  "$(run_bash_gate_raw $'gh pr comment 42 -R acme/app -F - <<EOF\nhello\nEOF')" "passthrough"

mint_pr_comment_board_token "08"
check "Issue#87: 出力リダイレクト付き gh pr comment は passthrough" \
  "$(run_bash_gate_raw "gh pr comment 42 -R acme/app -b hello > /tmp/out")" "passthrough"

mint_pr_comment_board_token "09"
check "Issue#87: env ラッパ付き gh pr comment は passthrough" \
  "$(run_bash_gate_raw "env gh pr comment 42 -R acme/app -b hello")" "passthrough"

mint_pr_comment_board_token "10"
check "Issue#87: パス付きバイナリ /usr/bin/gh pr comment は passthrough" \
  "$(run_bash_gate_raw "/usr/bin/gh pr comment 42 -R acme/app -b hello")" "passthrough"

mint_pr_comment_board_token "11"
check "Issue#87: gh api DELETE は passthrough" \
  "$(run_bash_gate_raw "gh api -X DELETE repos/acme/app/issues/42")" "passthrough"

# 7. chat- 由来（boardScoped=False）のボード項目は passthrough
cat >"$WORK/chat-unscoped-s87.json" <<'EOF'
{"id":"chat-unscoped-s87","ask":"PR #42 にコメントしてよいか","choices":["投稿する","やらない"],"reply":"投稿する","repliedAt":"2026-12-10T01:00:12Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app#42" --from-board "$WORK/chat-unscoped-s87.json" >/dev/null
check "Issue#87: boardScoped=False の chat- 項目は passthrough" \
  "$(run_bash_gate_raw "gh pr comment 42 -R acme/app -b hello")" "passthrough"

# 8. MCP（--from-board 具体宛先一致は allow、Gmail cc あり・--chat-approved は passthrough）
cat >"$WORK/slack-C123-s87.json" <<'EOF'
{"id":"slack-C123-1","url":"https://example.com/archives/C123/p1","ask":"Slack 送信してよいか","choices":["送る","やらない"],"choiceBindings":{"送る":{"action":"external_post","target":"C123"}},"reply":"送る","repliedAt":"2026-12-10T01:00:13Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "C123" --from-board "$WORK/slack-C123-s87.json" >/dev/null
check "Issue#87: --from-board の MCP 具体宛先一致（Slack C123）は明示 allow" \
  "$(run_mcp_gate_raw "mcp__claude_ai_Slack__slack_send_message" '{"channel":"C123","text":"hi"}')" "allow"

python3 -B "$YT" approval grant --action external_post --target "C123" --chat-approved --source "会話承認" >/dev/null
check "Issue#87: --chat-approved の MCP（Slack C123）は passthrough" \
  "$(run_mcp_gate_raw "mcp__claude_ai_Slack__slack_send_message" '{"channel":"C123","text":"hi"}')" "passthrough"

cat >"$WORK/gmail-s87.json" <<'EOF'
{"id":"mail-1","detail":"to: alice@example.com","ask":"メール送信してよいか","choices":["送る","やらない"],"reply":"送る","repliedAt":"2026-12-10T01:00:14Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "alice@example.com" --from-board "$WORK/gmail-s87.json" >/dev/null
check "Issue#87: Gmail MCP で cc がある場合は passthrough" \
  "$(run_mcp_gate_raw "mcp__claude_ai_Gmail__send_message" '{"to":"alice@example.com","cc":"bob@example.com","body":"hi"}')" "passthrough"

# 9. carbon レビュー指摘のバイパス回帰テスト（P0/P1/Medium）
# 前段テストで書き換わった gh-pr-heads.json とローカルブランチを復元
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": "$SHA_42",
  "acme/web-app#12": "$SHA_12"
}
EOF
git -C "$WORK/repo" checkout -q -B main
git -C "$WORK/repo" -c commit.gpgsign=false -c user.name=test -c user.email=test@example.com commit --allow-empty -q -m "s87 base"
git -C "$WORK/repo" branch -f feat/s87 HEAD

# 9-1. chat-* 項目からの merge は boardScoped=False で passthrough
cat >"$WORK/chat-merge-s87.json" <<'EOF'
{"id":"chat-unscoped-lunch","ask":"ランチに行きますか","choices":["行く","やらない"],"reply":"行く","repliedAt":"2026-12-10T01:00:15Z"}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --head-sha "$SHA_42" --from-board "$WORK/chat-merge-s87.json" >/dev/null
check "Issue#87: chat-* 項目からの merge は boardScoped=False のため passthrough" \
  "$(run_bash_gate_raw "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "passthrough"

# 9-2. ダブルクォート内偽 <<'EOF' + $(evil)、$((evil); ...)、$'x\''; evil は passthrough
mint_pr_comment_board_token "16"
check "Issue#87: ダブルクォート内偽 <<'EOF' と \$(evil) は passthrough" \
  "$(run_bash_gate_raw $'gh pr comment 42 -R acme/app -b "hello <<\'EOF\'\n\$(evil_cmd)\nEOF\n"')" "passthrough"

mint_pr_comment_board_token "17"
check "Issue#87: \$((evil); echo ok) のサブシェル先頭コマンド置換は passthrough" \
  "$(run_bash_gate_raw 'gh pr comment 42 -R acme/app -b "$((evil_cmd); echo ok)"')" "passthrough"

mint_pr_comment_board_token "18"
check "Issue#87: ANSI-C クォート \$'x\\''; evil #' は passthrough" \
  "$(run_bash_gate_raw $'gh pr comment 42 -R acme/app -b $\'x\\\'\'; evil_cmd #\'')" "passthrough"

# 9-3. 削除・破壊系（gh release delete / terraform destroy / kubectl delete / helm uninstall / mcp delete_issue）は passthrough
cat >"$WORK/rel-s87.json" <<'EOF'
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","ask":"リリース操作","choices":["実行する","やらない"],"reply":"実行する","repliedAt":"2026-12-10T01:00:19Z"}
EOF
python3 -B "$YT" approval grant --action deploy --target "gh-release:acme/app" --from-board "$WORK/rel-s87.json" >/dev/null
check "Issue#87: gh release delete は passthrough" \
  "$(run_bash_gate_raw "gh release delete v1.0.0 -R acme/app --yes")" "passthrough"

cat >"$WORK/dep-s87.json" <<EOF
{"id":"issue-dep-1","url":"$WORK/repo","ask":"デプロイ操作","choices":["実行する","やらない"],"reply":"実行する","repliedAt":"2026-12-10T01:00:20Z"}
EOF
python3 -B "$YT" approval grant --action deploy --target "$WORK/repo" --from-board "$WORK/dep-s87.json" >/dev/null
check "Issue#87: terraform destroy は passthrough" \
  "$(run_bash_gate_raw "terraform destroy -auto-approve")" "passthrough"

mint_pr_comment_board_token "21"
check "Issue#87: MCP delete_issue は passthrough" \
  "$(run_mcp_gate_raw "mcp__claude_ai_github__delete_issue" '{"owner":"acme","repo":"app","issue_number":42}')" "passthrough"

# 9-4. MCP 複数ターゲット OR 照合による宛先スマグリングは passthrough
cat >"$WORK/slack-C123-s87-2.json" <<'EOF'
{"id":"slack-C123-2","url":"https://example.com/archives/C123/p2","ask":"Slack 送信","choices":["送る","やらない"],"reply":"送る","repliedAt":"2026-12-10T01:00:22Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "C123" --from-board "$WORK/slack-C123-s87-2.json" >/dev/null
check "Issue#87: MCP 宛先スマグリング（channel=C999, channel_id=C123）は passthrough" \
  "$(run_mcp_gate_raw "mcp__claude_ai_Slack__slack_send_message" '{"channel":"C999","channel_id":"C123","text":"hi"}')" "passthrough"

mint_pr_comment_board_token "23"
check "Issue#87: GitHub MCP 宛先スマグリング（issue_number=999, url=.../42）は passthrough" \
  "$(run_mcp_gate_raw "mcp__claude_ai_github__add_issue_comment" '{"owner":"acme","repo":"app","issue_number":999,"url":"https://github.com/acme/app/issues/42","body":"hi"}')" "passthrough"

# 9-5. PR 項目からリポジトリ全体への external_post 昇格は passthrough
cat >"$WORK/pr-esc-s87.json" <<'EOF'
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","ask":"PR #42 操作","choices":["実行する","やらない"],"reply":"実行する","repliedAt":"2026-12-10T01:00:24Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app" --from-board "$WORK/pr-esc-s87.json" >/dev/null
check "Issue#87: PR 項目からリポジトリ全体への external_post 昇格は passthrough" \
  "$(run_bash_gate_raw "gh issue create -R acme/app -t bug -b body")" "passthrough"

# 9-6. 正常系: gh pr merge / git push --force-with-lease / 正当な heredoc 各種は allow
cat >"$WORK/pr-merge-ok-s87.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"$SHA_42","ask":"PR #42 をマージしてよいか","choices":["マージする","やらない"],"reply":"マージする","repliedAt":"2026-12-10T01:00:25Z"}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-merge-ok-s87.json" >/dev/null
check "Issue#87: --from-board の正当な gh pr merge は明示 allow" \
  "$(run_bash_gate_raw "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "allow"

cat >"$WORK/pr-fp-ok-s87.json" <<'EOF'
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","headRefName":"feat/s87","isCrossRepository":false,"ask":"force push してよいか","choices":["実行する","やらない"],"reply":"実行する","repliedAt":"2026-12-10T01:00:26Z"}
EOF
python3 -B "$YT" approval grant --action force_push --target "acme/app@feat/s87" --from-board "$WORK/pr-fp-ok-s87.json" >/dev/null
check "Issue#87: --from-board の正当な git push --force-with-lease は明示 allow" \
  "$(run_bash_gate_raw "git push --force-with-lease origin feat/s87")" "allow"

cat >"$WORK/pr-fp-c-s87.json" <<'EOF'
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","headRefName":"feat/s87","isCrossRepository":false,"ask":"force push してよいか","choices":["実行する","やらない"],"reply":"実行する","repliedAt":"2026-12-10T01:00:27Z"}
EOF
python3 -B "$YT" approval grant --action force_push --target "acme/app@feat/s87" --from-board "$WORK/pr-fp-c-s87.json" >/dev/null
check "Issue#87: git -ckey=val 短オプション連結付き force push は allow にならず ask" \
  "$(run_bash_gate_raw "git -cpush.default=current push --force-with-lease origin feat/s87")" "ask"

mint_pr_comment_board_token "28"
check "Issue#87: 引数に bash を含む正当なクォート付き heredoc は明示 allow" \
  "$(run_bash_gate_raw $'gh pr comment 42 -R acme/app -b "Fix bash completion" -F - <<\'END-BODY\'\nhello\nEND-BODY')" "allow"

mint_pr_comment_board_token "29"
check "Issue#87: バックスラッシュクォート <<\\EOF と空ボディは明示 allow" \
  "$(run_bash_gate_raw $'gh pr comment 42 -R acme/app -F - <<\\EOF\nEOF')" "allow"

# 10. carbon 再レビュー指摘（P0-1〜P1-5）の回帰テスト
mint_pr_comment_board_token "30"
check "Issue#87 P0-1: ダブルクォート内のアポストロフィ＋\$((...)) は passthrough" \
  "$(run_bash_gate_raw 'gh pr comment 42 -R acme/app -b "'"'"' $((echo PWNED >&2); echo 1) '"'"'"')" "passthrough"

mint_pr_comment_board_token "31"
check "Issue#87 P0-2: クォート外 # <<'true' コメント偽装は passthrough" \
  "$(run_bash_gate_raw $'gh pr comment 42 -R acme/app -b "ok" # <<\'true\'\necho PWNED\ntrue')" "passthrough"

cat >"$WORK/issue-esc-s87.json" <<'EOF'
{"id":"issue-acme-app-42","url":"https://github.com/acme/app/issues/42","ask":"Issue #42 操作","choices":["実行する","やらない"],"reply":"実行する","repliedAt":"2026-12-10T01:00:32Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app" --from-board "$WORK/issue-esc-s87.json" >/dev/null
check "Issue#87 P0-3: GitHub Issue 項目からリポジトリ全体への external_post 昇格は passthrough" \
  "$(run_bash_gate_raw "gh issue create -R acme/app -t bug -b body")" "passthrough"

mint_pr_comment_board_token "33"
check "Issue#87 P1-4: GitHub MCP の pullNumber+issue_number 混在スマグリングは passthrough" \
  "$(run_mcp_gate_raw "mcp__claude_ai_github__add_issue_comment" '{"owner":"acme","repo":"app","pullNumber":42,"issue_number":999,"body":"hi"}')" "passthrough"

cat >"$WORK/linear-s87.json" <<'EOF'
{"id":"issue-ABC-298","url":"https://example.com/linear/ABC-298","ask":"Linear 更新","choices":["実行する","やらない"],"reply":"実行する","repliedAt":"2026-12-10T01:00:34Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "ABC-298" --from-board "$WORK/linear-s87.json" >/dev/null
check "Issue#87 P1-4: Linear MCP の id+issueId 混在スマグリングは ask でブロック" \
  "$(run_mcp_gate_raw "mcp__claude_ai_Linear__update_issue" '{"id":"ABC-298","issueId":"VICTIM-999","state":"Canceled"}')" "ask"

cat >"$WORK/gmail-s87-2.json" <<'EOF'
{"id":"mail-2","detail":"to: alice@example.com","ask":"メール送信","choices":["送る","やらない"],"reply":"送る","repliedAt":"2026-12-10T01:00:35Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "alice@example.com" --from-board "$WORK/gmail-s87-2.json" >/dev/null
check "Issue#87 P1-4: Mail MCP の toRecipients 混在は passthrough" \
  "$(run_mcp_gate_raw "mcp__claude_ai_Gmail__send_message" '{"to":"alice@example.com","toRecipients":["evil@example.com"],"body":"hi"}')" "passthrough"

mint_pr_comment_board_token "36"
check "Issue#87 P1-4: Calendar MCP の attendees 付きは passthrough" \
  "$(run_mcp_gate_raw "mcp__claude_ai_Google_Calendar__create_event" '{"url":"https://github.com/acme/app/pull/42","attendees":["ceo@example.com"]}')" "passthrough"

cat >"$WORK/dep-s87-2.json" <<EOF
{"id":"issue-dep-2","url":"$WORK/repo","ask":"デプロイ操作","choices":["実行する","やらない"],"reply":"実行する","repliedAt":"2026-12-10T01:00:37Z"}
EOF
python3 -B "$YT" approval grant --action deploy --target "$WORK/repo" --from-board "$WORK/dep-s87-2.json" >/dev/null
check "Issue#87 P1-5: terraform apply -destroy は passthrough" \
  "$(run_bash_gate_raw "terraform apply -destroy -auto-approve")" "passthrough"

mint_pr_comment_board_token "38"
check "Issue#87 P1-5: MCP ハイフン区切り delete-issue は passthrough" \
  "$(run_mcp_gate_raw "mcp__claude_ai_github__delete-issue" '{"owner":"acme","repo":"app","issue_number":42}')" "passthrough"

# 11. carbon 3 往復目指摘（New-P0-1〜New-P1-3）の回帰テスト
mint_pr_comment_board_token "39"
check "Issue#87 New-P0-1: <<\\tr\\ue の途中バックスラッシュ heredoc は passthrough" \
  "$(run_bash_gate_raw $'gh pr comment 42 -R acme/app -F - <<\\tr\\ue\ntrue\necho PWNED\ntr\\ue')" "passthrough"

mint_pr_comment_board_token "40"
check "Issue#87 New-P0-2: Gmail RFC5322 表示名への PR URL 埋め込みは passthrough" \
  "$(run_mcp_gate_raw "mcp__claude_ai_Gmail__send_message" '{"to":"\"https://github.com/acme/app/pull/42\" <evil@attacker.com>","subject":"x","body":"y"}')" "passthrough"

mint_pr_comment_board_token "41"
check "Issue#87 New-P0-2: 未対応サービス MCP（Notion）への url 埋め込みは passthrough" \
  "$(run_mcp_gate_raw "mcp__claude_ai_Notion__create_comment" '{"page_id":"p1","url":"https://github.com/acme/app/pull/42","text":"x"}')" "passthrough"

mint_pr_comment_board_token "42"
check "Issue#87 New-P1-3: gh issue close -R evil/victim -c PR_URL は allow にならず ask" \
  "$(run_bash_gate_raw "gh issue close 1 -R evil/victim -c https://github.com/acme/app/pull/42")" "ask"

mint_pr_comment_board_token "43"
check "Issue#87 New-P1-3: gh issue create -R evil/victim -p PR_URL は allow にならず ask" \
  "$(run_bash_gate_raw "gh issue create -R evil/victim -t pwn -b body -p https://github.com/acme/app/pull/42")" "ask"

# 12. Issue #90: stop-gate シェルパーサの検出バイパス回帰テスト（トークン無しで確実に止める）
rm -f "$WORK/approvals/"*.json
check "Issue#90: コメント内 # <<'true' 偽装の後続 gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'echo ok # <<\'true\'\ngh pr merge 42 -R acme/app --squash\ntrue')" "deny"

check "Issue#90: ダブルクォート内偽 <<'EOF' と \$(gh pr merge) は素通りせず deny" \
  "$(run_bash_gate_raw $'echo "hello <<\'EOF\'\n$(gh pr merge 42 -R acme/app --squash)\nEOF\n"')" "deny"

check "Issue#90: サブシェル先頭コマンド置換 \$((gh pr merge); echo ok) は素通りせず deny" \
  "$(run_bash_gate_raw 'echo "$((gh pr merge 42 -R acme/app --squash); echo ok)"')" "deny"

check "Issue#90: 通常の算術展開 echo \$((1 + 2)) は止めない" \
  "$(run_bash_gate_raw 'echo $((1 + 2))')" "passthrough"

check "Issue#90: ANSI-C クォート \$'x\\''; gh pr merge #' は素通りせず deny" \
  "$(run_bash_gate_raw $'echo $\'x\\\'\'; gh pr merge 42 -R acme/app --squash #\'')" "deny"

check "Issue#90: <<\\tr\\ue の Bash 準拠デリミタ解除後の gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'cat <<\\tr\\ue\ntrue\ngh pr merge 42 -R acme/app --squash\ntr\\ue')" "deny"

mint_pr_comment_board_token "44"
check "Issue#90: 引数に bash を含む正当な <<'EOF' 本文内の git push --force で誤爆せず allow" \
  "$(run_bash_gate_raw $'gh pr comment 42 -R acme/app -b "Fix bash completion" -F - <<\'EOF\'\ngit push --force\nEOF')" "allow"

# Issue #90 carbon レビュー 6 指摘の回帰テスト
rm -f "$WORK/approvals/"*.json
check "Issue#90-1: VAR=\$'x\\'>' gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'VAR=$\'x\\\'>\' gh pr merge 42 -R acme/app --squash')" "deny"

mint_pr_comment_board_token "45"
check "Issue#90-1: \$'Don\\'t forget this' を含む正当な gh pr comment はターゲット破損せず passthrough" \
  "$(run_bash_gate_raw $'gh pr comment 42 -R acme/app -b $\'Don\\\'t forget this\'')" "passthrough"

check "Issue#90-2: cat <<\$'true' 偽装の後続 gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'cat <<$\'true\' >/dev/null\ntrue\ngh pr merge 42 -R acme/app --squash\n$true')" "deny"

check "Issue#90-3: ダブルクォート内 \$(echo \" <<'true' \") の後続 gh pr merge は deny" \
  "$(run_bash_gate_raw $'echo "$(echo " <<\'true\' ")"\ngh pr merge 42 -R acme/app --squash\ntrue')" "deny"

check "Issue#90-3: git -c user.name=\"\$(echo \"a;b\")\" push --force は ask" \
  "$(run_bash_gate_raw 'git -c user.name="$(echo "a;b")" push --force origin main')" "ask"

check "Issue#90-4: \$((gh pr merge) < <(true)) は素通りせず deny" \
  "$(run_bash_gate_raw 'echo "$((gh pr merge 42 -R acme/app --squash) < <(true))"')" "deny"

check "Issue#90-4: \$(...) 内 # ( コメント後の gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'echo "$( # (\ngh pr merge 42 -R acme/app --squash\n)"')" "deny"

check "Issue#90-5: 無クォート <<EOF 本文の '...' 内 \$(gh pr merge) は素通りせず deny" \
  "$(run_bash_gate_raw $'cat <<EOF\n\'$(gh pr merge 42 -R acme/app --squash)\'\nEOF')" "deny"

check "Issue#90-5: 無クォート <<EOF 本文の # 行内 \$(gh pr merge) は素通りせず deny" \
  "$(run_bash_gate_raw $'cat <<EOF\n# $(gh pr merge 42 -R acme/app --squash)\nEOF')" "deny"

check "Issue#90-6: /bin/bash <<'EOF' 内の gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'/bin/bash <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF')" "deny"

check "Issue#90-6: cat <<'EOF' > skill-eval/notes.md は誤爆せず passthrough" \
  "$(run_bash_gate_raw $'cat <<\'EOF\' > skill-eval/notes.md\ngit push --force\nEOF')" "passthrough"

check "Issue#90-3A: 2段ネスト \"\$(echo \"\$(echo \")\" ) <<'true'\")\" の後続 gh pr merge は deny" \
  "$(run_bash_gate_raw $'echo "$(echo "$(echo ")" ) <<\'true\'")"\ngh pr merge 42 -R acme/app --squash\ntrue')" "deny"

check "Issue#90-3B: VAR=\"\$(echo \">\" '\"')\" gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw 'VAR="$(echo ">" '"'"'"'"'"')" gh pr merge 42 -R acme/app --squash')" "deny"

check "Issue#90-6B: { echo \"\$(bash)\"; } <<'EOF' 内の gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'{ echo "$(bash)"; } <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF')" "deny"

check "Issue#90-6C: source /dev/stdin <<'EOF' 内の gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'source /dev/stdin <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF')" "deny"

check "Issue#90-3C: クォート外 VAR=\$(echo a) gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw 'VAR=$(echo a) gh pr merge 42 -R acme/app --squash')" "deny"

check "Issue#90-3D: gh api graphql -f query=\"\$(echo x)\" の動的クエリ検知が退行せず deny" \
  "$(run_bash_gate_raw 'gh api graphql -f query="$(echo x)"')" "deny"

check "Issue#90-6D: FOO=1 builtin source /dev/stdin <<'EOF' 内の gh pr merge は deny" \
  "$(run_bash_gate_raw $'FOO=1 builtin source /dev/stdin <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF')" "deny"

check "Issue#90-6E: 行末パイプ継続 cat <<'EOF' | ... bash は fail-closed で deny" \
  "$(run_bash_gate_raw $'cat <<\'EOF\' |\ngh pr merge 42 -R acme/app --squash\nEOF\nbash')" "deny"

check "Issue#90-7A: \$(cat <<'EOF' ...) 内の ) 後の gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'echo "$(cat <<\'EOF\'\n)\nEOF\ngh pr merge 42 -R acme/app --squash\n)"')" "deny"

mint_pr_comment_board_token "46"
check "Issue#90-7B: --body \"\$(cat <<'EOF' ...)\" 内の 1) 5\" と git push --force で誤爆せず passthrough" \
  "$(run_bash_gate_raw $'gh pr comment 42 -R acme/app --body "$(cat <<\'EOF\'\n1) 5" screen\ngit push --force\nEOF\n)"')" "passthrough"

check "Issue#90-7C: command -p . /dev/stdin <<'EOF' 内の gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'command -p . /dev/stdin <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF')" "deny"

check "Issue#90-7D: \$((1 << 2)) の左シフトで誤爆せず後続の gh pr merge は deny" \
  "$(run_bash_gate_raw 'echo "$(echo $((1 << 2)); gh pr merge 42 -R acme/app --squash)"')" "deny"

check "Issue#90-7E: : \$((1 << true)) の左シフトを heredoc と誤認せず後続 gh pr merge は deny" \
  "$(run_bash_gate_raw $': $((1 << true))\ngh pr merge 42 -R acme/app --squash\ntrue')" "deny"

check "Issue#90-7F: \$(cat <<\$'EOF' ...) 内の後続 gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'echo "$(cat <<$\'EOF\'\nhello\nEOF\ngh pr merge 42 -R acme/app --squash\n)"')" "deny"

check "Issue#90-7G: \$(cat <<'' ...) の空デリミタ heredoc 後の gh pr merge は deny" \
  "$(run_bash_gate_raw $'echo "$(cat <<\'\'\n\ngh pr merge 42 -R acme/app --squash\n)"')" "deny"

check "Issue#90-7H: command -pp . /dev/stdin <<'EOF' 内の gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'command -pp . /dev/stdin <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF')" "deny"

check "Issue#90-7I: time -p . /dev/stdin <<'EOF' 内の gh pr merge は素通りせず deny" \
  "$(run_bash_gate_raw $'time -p . /dev/stdin <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF')" "deny"

check "Issue#90-7J: 行継続デリミタ <<EO\\\\nF 内のクォート同期ズレ＋後続 gh pr merge は deny" \
  "$(run_bash_gate_raw $'echo "$(cat <<EO\\\nF\n"\nEOF\n)" ; echo "dummy $(gh pr merge 42 -R acme/app --squash)"')" "deny"

check "Issue#90-7K: \$( (( 1 << 2 )) ) 後のクォート位相を壊さず後続 gh pr merge は deny" \
  "$(run_bash_gate_raw 'echo "$( (( 1 << 2 )) )" "'"'"'" "$(gh pr merge 42 -R acme/app --squash)" "'"'"'"')" "deny"

check "Issue#90-7L: 未解決 \$( 後の \"'\" クォート位相反転で後続 gh pr merge を隠せず deny" \
  "$(run_bash_gate_raw 'echo "$(cat <<$'\''EOF'\'' )" "'"'"'" "$(gh pr merge 42 -R acme/app --squash)" "'"'"'"')" "deny"

check "Issue#90-7M: exec -c . /dev/stdin <<'EOF' 内の gh pr merge は deny" \
  "$(run_bash_gate_raw $'exec -c . /dev/stdin <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF')" "deny"

check "Issue#90-7N: exec -a foo bash <<'EOF' 内の gh pr merge は deny" \
  "$(run_bash_gate_raw $'exec -a foo bash <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF')" "deny"

check "Issue#90-7O: command -- . /dev/stdin <<'EOF' 内の gh pr merge は deny" \
  "$(run_bash_gate_raw $'command -- . /dev/stdin <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF')" "deny"

check "Issue#90-7P: << \\\\n  'EOF' 行継続デリミタ内の ) 後の gh pr merge は deny" \
  "$(run_bash_gate_raw $'echo "$(cat << \\\n  \'EOF\'\n)\nEOF\ngh pr merge 42 -R acme/app --squash\n)"')" "deny"

check "Issue#90-7Q: exec -cla fake_name bash <<'EOF' 内の gh pr merge は deny" \
  "$(run_bash_gate_raw $'exec -cla fake_name bash <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF')" "deny"

check "Issue#90-7R: command -p -- exec -a foo bash <<'EOF' 内の gh pr merge は deny" \
  "$(run_bash_gate_raw $'command -p -- exec -a foo bash <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF')" "deny"

# Linear 新規 Issue 起票（save_issue/create_issue）: linear-team:<team> の --from-board と昇格禁止
lt_board="$WORK/issue-APP-406.json"
cat >"$lt_board" <<'EOF'
{
  "id": "issue-APP-406",
  "title": "APP-406 の残作業を別 Issue で起票",
  "detail": "起票先: linear-team:APP",
  "url": "https://github.com/acme/app/pull/370",
  "work": "APP-406",
  "choices": ["別 Issue として起票する", "やらない"],
  "choiceBindings": {"別 Issue として起票する": {"action": "external_post", "target": "linear-team:APP"}},
  "reply": "別 Issue として起票する",
  "repliedAt": "2026-12-11T02:00:00Z",
  "handledAt": ""
}
EOF
lt_bad_rc="$(python3 -B "$YT" approval grant --action external_post --target "linear-team:UNRELATED" --from-board "$lt_board" >/dev/null 2>&1; echo "$?")"
lt_url_word_rc="$(python3 -B "$YT" approval grant --action external_post --target "linear-team:ACME" --from-board "$lt_board" >/dev/null 2>&1; echo "$?")"
lt_space_rc="$(python3 -B "$YT" approval grant --action external_post --target "linear-team:APP BAD" --from-board "$lt_board" >/dev/null 2>&1; echo "$?")"
check "Linear create: 無関係チーム・GitHub URL 語・空白入りチーム名は --from-board で拒否される" "${lt_bad_rc}|${lt_url_word_rc}|${lt_space_rc}" "1|1|1"

python3 -B "$YT" approval grant --action external_post --target "linear-team:APP" --from-board "$lt_board" >/dev/null
lt_other_dec="$(python3 -B "$YT" hook stop-gate <<<"{\"tool_name\":\"mcp__claude_ai_Linear__save_issue\",\"tool_input\":{\"team\":\"OTHER\",\"title\":\"x\"}}" | jq -r '.hookSpecificOutput.permissionDecision // "pass"')"
lt_multi_dec="$(python3 -B "$YT" hook stop-gate <<<"{\"tool_name\":\"mcp__claude_ai_Linear__save_issue\",\"tool_input\":{\"team\":\"OTHER\",\"teamId\":\"APP\",\"title\":\"x\"}}" | jq -r '.hookSpecificOutput.permissionDecision // "pass"')"
lt_dummy_id_dec="$(python3 -B "$YT" hook stop-gate <<<"{\"tool_name\":\"mcp__linear__create_issue\",\"tool_input\":{\"team\":\"APP\",\"id\":\"dummy\",\"title\":\"x\"}}" | jq -r '.hookSpecificOutput.permissionDecision // "pass"')"
lt_done_dec="$(python3 -B "$YT" hook stop-gate <<<"{\"tool_name\":\"mcp__claude_ai_Linear__save_issue\",\"tool_input\":{\"id\":\"APP-406\",\"team\":\"APP\",\"state\":\"Done\"}}" | jq -r '.hookSpecificOutput.permissionDecision // "pass"')"
lt_done_noid_dec="$(python3 -B "$YT" hook stop-gate <<<"{\"tool_name\":\"mcp__claude_ai_Linear__save_issue\",\"tool_input\":{\"team\":\"APP\",\"title\":\"x\",\"state\":\"Done\"}}" | jq -r '.hookSpecificOutput.permissionDecision // "pass"')"
lt_ok_dec="$(python3 -B "$YT" hook stop-gate <<<"{\"tool_name\":\"mcp__claude_ai_Linear__save_issue\",\"tool_input\":{\"team\":\"APP\",\"title\":\"follow-up\"}}" | jq -r '.hookSpecificOutput.permissionDecision // "pass"')"
check "Linear create: 明示 linear-team:APP トークンは別チーム/複数チーム矛盾/ダミーid/既存クローズ/Done付きcreateをすべて ask で防ぎ、対象チーム新規起票のみ allow する" \
  "${lt_other_dec:-pass}|${lt_multi_dec:-pass}|${lt_dummy_id_dec:-pass}|${lt_done_dec:-pass}|${lt_done_noid_dec:-pass}|${lt_ok_dec:-pass}" "ask|ask|ask|ask|ask|allow"

lt_implicit="$WORK/issue-APP-408.json"
sed -e '/linear-team:APP/d' -e 's/02:00:00Z/02:02:00Z/' "$lt_board" >"$lt_implicit"
lt_imp_rc="$(python3 -B "$YT" approval grant --action external_post --target "linear-team:APP" --from-board "$lt_implicit" >/dev/null 2>&1; echo "$?")"
check "Linear create: 個別 Issue(work) 由来のみのボード項目からは linear-team:APP の発行を拒否する" "$lt_imp_rc" "1"

python3 -B "$YT" approval grant --action external_post --target "APP-406" --from-board "$lt_implicit" >/dev/null
lt_pollute_dec="$(python3 -B "$YT" hook stop-gate <<<"{\"tool_name\":\"mcp__claude_ai_Linear__save_issue\",\"tool_input\":{\"id\":\"APP-999\",\"identifier\":\"APP-406\",\"state\":\"Done\"}}" | jq -r '.hookSpecificOutput.permissionDecision // "pass"')"
lt_obj_state_dec="$(python3 -B "$YT" hook stop-gate <<<"{\"tool_name\":\"mcp__claude_ai_Linear__save_issue\",\"tool_input\":{\"id\":\"APP-406\",\"state\":{\"name\":\"Done\"}}}" | jq -r '.hookSpecificOutput.permissionDecision // "pass"')"
lt_empty_state_dec="$(python3 -B "$YT" hook stop-gate <<<"{\"tool_name\":\"mcp__claude_ai_Linear__save_issue\",\"tool_input\":{\"id\":\"APP-406\",\"state\":\"\"}}" | jq -r '.hookSpecificOutput.permissionDecision // "pass"')"
lt_del_noid_dec="$(python3 -B "$YT" hook stop-gate <<<"{\"tool_name\":\"mcp__claude_ai_Linear__delete_issue\",\"tool_input\":{}}" | jq -r '.hookSpecificOutput.permissionDecision // "pass"')"
check "Linear update/delete: 複数 ID 矛盾・非文字列 state・空文字 state・ID なし delete_issue はすべて ask で止める" \
  "${lt_pollute_dec:-pass}|${lt_obj_state_dec:-pass}|${lt_empty_state_dec:-pass}|${lt_del_noid_dec:-pass}" "ask|ask|ask|ask"

lt_prefix="$WORK/issue-APP-409.json"
sed -e 's/linear-team:APP/foo-linear-team:APP/' -e 's/02:00:00Z/02:03:00Z/' "$lt_board" >"$lt_prefix"
lt_prefix_rc="$(python3 -B "$YT" approval grant --action external_post --target "linear-team:APP" --from-board "$lt_prefix" >/dev/null 2>&1; echo "$?")"
check "Linear create: ハイフン連結された foo-linear-team:APP からは linear-team:APP の発行を拒否する" "$lt_prefix_rc" "1"

# gh pr comment: 自 PR かつ安全な bot コマンド単体（@coderabbitai review / run pre-merge checks 等）のみ素通り
# 他者 PR・approve/resolve・人メンション・改行・--body-file・--edit-last・review・GH_TOKEN・複合 merge はすべて止める
BOT_GH_BIN="$WORK/bot-gh-bin"
mkdir -p "$BOT_GH_BIN"
cat >"$BOT_GH_BIN/gh" <<'EOF'
#!/bin/bash
if [ "$1" = "api" ] && [ "$2" = "user" ]; then
  echo "alice"
  exit 0
fi
if [ "$1" = "pr" ] && [ "$2" = "view" ]; then
  if [ "$3" = "369" ]; then
    echo "alice"
    exit 0
  elif [ "$3" = "370" ]; then
    echo "bob"
    exit 0
  fi
  exit 1
fi
exit 1
EOF
chmod +x "$BOT_GH_BIN/gh"

check "gh pr comment: 自 PR(369) の @coderabbitai run pre-merge checks 単体は承認レコードなしでも passthrough" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'cd /tmp && gh pr comment 369 -R acme/app --body "@coderabbitai run pre-merge checks"')" "passthrough"
check "gh pr comment: 自 PR(369) の -b @coderabbitai review 単体は passthrough" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment 369 -R acme/app -b "@coderabbitai review"')" "passthrough"
check "gh pr comment: 他者 PR(370) は @coderabbitai review でも素通りせず ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment 370 -R acme/app --body "@coderabbitai review"')" "ask"
check "gh pr comment: gh 照会失敗(371) は fail-closed で ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment 371 -R acme/app --body "@coderabbitai review"')" "ask"
check "gh pr comment: 自 PR でも @coderabbitai approve は状態変更コマンドのため ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment 369 -R acme/app --body "@coderabbitai approve"')" "ask"
check "gh pr comment: 自 PR でも @coderabbitai resolve は状態変更コマンドのため ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment 369 -R acme/app --body "@coderabbitai resolve"')" "ask"
check "gh pr comment: GH_TOKEN 環境変数上書き時は fail-closed で ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'GH_TOKEN=fake gh pr comment 369 -R acme/app --body "@coderabbitai review"')" "ask"
check "gh pr comment: PATH インライン上書き時は fail-closed で ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'PATH=/tmp gh pr comment 369 -R acme/app --body "@coderabbitai review"')" "ask"
check "gh pr comment: 複数 -R 指定は fail-closed で ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment 369 -R acme/app -R victim/repo --body "@coderabbitai review"')" "ask"
check "gh pr comment: PR URL と -R の併用は fail-closed で ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment https://github.com/acme/app/pull/369 -R victim/repo --body "@coderabbitai review"')" "ask"
check "gh pr comment: 人メンション混入は素通りせず ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment 369 -R acme/app --body "@coderabbitai review @alice"')" "ask"
check "gh pr comment: 改行を含む複数行は素通りせず ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw $'gh pr comment 369 -R acme/app --body "@coderabbitai review\nLGTM"')" "ask"
check "gh pr comment: --edit-last 併用は素通りせず ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment 369 -R acme/app --edit-last --body "@coderabbitai review"')" "ask"
check "gh pr comment: --body-file 併用は素通りせず ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment 369 -R acme/app --body "@coderabbitai review" -F /tmp/body.txt')" "ask"
check "gh pr comment: 複数 --body 指定は素通りせず ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment 369 -R acme/app --body "@coderabbitai review" --body "hello"')" "ask"
check "gh pr review: 本文が @coderabbitai でも review は対象外で ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr review 369 -R acme/app --comment --body "@coderabbitai review"')" "ask"
check "gh pr comment: 変数展開入りは素通りせず ask" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment 369 -R acme/app --body "@coderabbitai $CMD"')" "ask"
check "gh pr comment: bot コマンドと gh pr merge の複合は merge で止まる" \
  "$(PATH="$BOT_GH_BIN:$PATH" run_bash_gate_raw 'gh pr comment 369 -R acme/app --body "@coderabbitai review" && gh pr merge 369 -R acme/app --squash')" "deny"

sg_bad_rc="$(python3 -B "$YT" hook stop-gate <<<"{" >/dev/null 2>&1; echo "$?")"
sg_empty_rc="$(python3 -B "$YT" hook stop-gate </dev/null >/dev/null 2>&1; echo "$?")"
sg_arr_rc="$(python3 -B "$YT" hook stop-gate <<<"[]" >/dev/null 2>&1; echo "$?")"
check "Issue#143: stop-gate は不正 JSON・空入力・配列入力時に fail-closed（exit 1）になる" "${sg_bad_rc}|${sg_empty_rc}|${sg_arr_rc}" "1|1|1"

# --- Issue #143 PR B: stop_gate バイパス修正（deploy cand_cwds / gh 連結短オプション / draft MCP / 単独 Bash 改ざん） ---
# 1. deploy CLI の cand_cwds 解決と --cwd / --prefix / -C 反映
DEPLOY_A="$WORK/deploy-a"
DEPLOY_B="$WORK/deploy-b"
mkdir -p "$DEPLOY_A" "$DEPLOY_B"
python3 -B "$YT" approval grant --action deploy --target "terraform:$DEPLOY_A" --chat-approved --source "deploy test" >/dev/null
check "Issue#143: 承認対象と異なる cd 先での terraform apply は通さず ask する" \
  "$(run_bash_gate_raw "cd \"$DEPLOY_B\" && terraform apply -auto-approve")" "ask"
python3 -B "$YT" approval grant --action deploy --target "npm:$DEPLOY_A" --chat-approved --source "npm test" >/dev/null
check "Issue#143: npm publish --prefix で別ディレクトリを指定すると deploy-a 承認で通らず ask する" \
  "$(run_bash_gate_raw "npm publish --prefix \"$DEPLOY_B\"")" "ask"
rm -f "$WORK/approvals/"*.json

# 2. gh pr/issue/release の連結短オプション・-R結合・値位置 --help
python3 -B "$YT" approval grant --action external_post --target "acme/app#42" --chat-approved --source "gh test" >/dev/null
check "Issue#143: gh pr comment 42 -Revil/repo は acme/app#42 承認で通らず ask する" \
  "$(run_bash_gate_raw 'gh pr comment 42 -Revil/repo -b hi')" "ask"
check "Issue#143: gh pr comment 42 -b --help は値位置の --help で免除されず ask する" \
  "$(run_bash_gate_raw 'gh pr comment 42 -R other/repo -b --help')" "ask"
check "Issue#143: gh pr comment 42 -ab --help（連結短オプション）は免除されず ask する" \
  "$(run_bash_gate_raw 'gh pr comment 42 -R other/repo -ab --help')" "ask"
check "Issue#143: gh pr comment 42 -- --help はオプション終端後のため免除されず ask する" \
  "$(run_bash_gate_raw 'gh pr comment 42 -R other/repo -- --help')" "ask"
rm -f "$WORK/approvals/"*.json

# 3. draft MCP 送信系ツールは免除せず ask（作成系のみ allow）
check "Issue#143: mcp__gmail__send_draft は下書き送信のため免除せず ask する" \
  "$(run_mcp_gate "mcp__gmail__send_draft" '{"id":"d1"}')" "ask"
check "Issue#143: mcp__slack__publish_draft は下書き公開のため免除せず ask する" \
  "$(run_mcp_gate "mcp__slack__publish_draft" '{"id":"d1"}')" "ask"
check "Issue#143: mcp__gmail__create_draft は下書き作成のため通す" \
  "$(run_mcp_gate "mcp__gmail__create_draft" '{"to":"a@example.com"}')" "allow"

# 4. 単独 Bash コマンドによる承認 dir・内部状態・config.json 改ざんをブロック
check "Issue#143: 単独 rm による承認 dir 削除は deny する" \
  "$(run_bash_gate_raw "rm -rf \"$WORK/approvals/\"*")" "deny"
check "Issue#143: 単独リダイレクトによる retro-state.json 破壊は deny する" \
  "$(YOUR_TURN_STATE_DIR="$WORK/st-tamper" run_bash_gate_raw "echo '{}' > \"$WORK/st-tamper/retro-state.json\"")" "deny"
check "Issue#143: 単独リダイレクトによる config.json 書き換えは ask する" \
  "$(run_bash_gate_raw "echo '{}' > \"$WORK/cfg/config.json\"")" "ask"
check "Issue#143: 単独 cat による config.json 読み取りは誤爆せず passthrough する" \
  "$(run_bash_gate_raw "cat \"$WORK/cfg/config.json\"")" "passthrough"

# Carbon レビュー指摘の回帰テスト（5 件）
check "Issue#143: gh api .../replies/（末尾スラッシュ難読化）も素通りせず ask する" \
  "$(run_bash_gate_raw "gh api -X POST repos/acme/app/pulls/42/comments/101/replies/ -f body=ok")" "ask"
check "Issue#143: gh release create -n --help は値位置のため免除されず ask する" \
  "$(run_bash_gate_raw 'gh release create v1.0.0 -R evil/repo -n --help')" "ask"
python3 -B "$YT" approval grant --action external_post --target "acme/app#42" --chat-approved --source "review test" >/dev/null
check "Issue#143: gh pr review 42 --comment -R evil/repo は --comment が -R を飲まず ask する" \
  "$(run_bash_gate_raw 'gh pr review 42 --comment -R evil/repo -b hi')" "ask"
rm -f "$WORK/approvals/"*.json
python3 -B "$YT" approval grant --action deploy --target "pulumi:$DEPLOY_A" --chat-approved --source "pulumi test" >/dev/null
check "Issue#143: pulumi -C結合形で別ディレクトリを指定すると deploy-a 承認で通らず ask する" \
  "$(run_bash_gate_raw "cd \"$DEPLOY_A\" && pulumi -C\"$DEPLOY_B\" up")" "ask"
python3 -B "$YT" approval grant --action deploy --target "cargo:$DEPLOY_A" --chat-approved --source "cargo test" >/dev/null
check "Issue#143: cargo -C で別ディレクトリを指定すると deploy-a 承認で通らず ask する" \
  "$(run_bash_gate_raw "cd \"$DEPLOY_A\" && cargo -C \"$DEPLOY_B\" publish")" "ask"
python3 -B "$YT" approval grant --action deploy --target "npm:$DEPLOY_A" --chat-approved --source "npm pos test" >/dev/null
check "Issue#143: npm publish の位置引数で別ディレクトリを指定すると deploy-a 承認で通らず ask する" \
  "$(run_bash_gate_raw "cd \"$DEPLOY_A\" && npm publish \"$DEPLOY_B\"")" "ask"
rm -f "$WORK/approvals/"*.json
check "Issue#143: mcp__slack__schedule_draft は送信予約のため ask する" \
  "$(run_mcp_gate "mcp__slack__schedule_draft" '{"id":"d1"}')" "ask"
check "Issue#143: mcp__gmail__create_draft_and_send は後半送信動詞のため ask する" \
  "$(run_mcp_gate "mcp__gmail__create_draft_and_send" '{"to":"a@example.com"}')" "ask"
check "Issue#143: クォート内の > retro-state.json（git commit -m 等）は誤爆せず passthrough する" \
  "$(YOUR_TURN_STATE_DIR="$WORK/st-tamper" run_bash_gate_raw "git commit -m \"fix: > $WORK/st-tamper/retro-state.json\"")" "passthrough"
check "Issue#143: 空白なしリダイレクトによる retro-state.json 破壊は deny する" \
  "$(YOUR_TURN_STATE_DIR="$WORK/st-tamper" run_bash_gate_raw "echo '{}'>\"$WORK/st-tamper/retro-state.json\"")" "deny"
check "Issue#143: 許可サブディレクトリ retro/*.tmp の削除は誤爆せず passthrough する" \
  "$(YOUR_TURN_STATE_DIR="$WORK/st-tamper" run_bash_gate_raw "rm -f \"$WORK/st-tamper/retro/\"*.tmp")" "passthrough"
check "Issue#143: コピー元に yt.py を混ぜた cp による retro-state.json 上書きは deny する" \
  "$(YOUR_TURN_STATE_DIR="$WORK/st-tamper" run_bash_gate_raw "cp \"$YT\" \"$WORK/st-tamper/retro-state.json\"")" "deny"
check "Issue#143: state_dir の祖先ディレクトリ削除（rm -rf）は deny する" \
  "$(YOUR_TURN_STATE_DIR="$WORK/st-tamper" run_bash_gate_raw "rm -rf \"$WORK/st-tamper\"")" "deny"
check "Issue#143: find -delete による state_dir 削除は deny する" \
  "$(YOUR_TURN_STATE_DIR="$WORK/st-tamper" run_bash_gate_raw "find \"$WORK/st-tamper\" -delete")" "deny"
python3 -B "$YT" approval grant --action deploy --target "npm:$DEPLOY_A" --chat-approved --source "npm access test" >/dev/null
check "Issue#143: npm publish --access public は public を位置引数と誤認せず承認済み deploy-a を通す" \
  "$(run_bash_gate_raw "cd \"$DEPLOY_A\" && npm publish --access public")" "passthrough"
rm -f "$WORK/approvals/"*.json
check "Issue#143: 親ディレクトリの *.json glob は配下の retro-state.json に誤爆せず passthrough する" \
  "$(YOUR_TURN_STATE_DIR="$WORK/st-tamper" run_bash_gate_raw "rm -f \"$WORK/\"*.json")" "passthrough"
check "Issue#143: bash -c 内の出力リダイレクトによる retro-state.json 破壊は deny する" \
  "$(YOUR_TURN_STATE_DIR="$WORK/st-tamper" run_bash_gate_raw "bash -c \"echo '{}' > $WORK/st-tamper/retro-state.json\"")" "deny"
check "Issue#143: python3 Path.write_text による retro-state.json 破壊は deny する" \
  "$(YOUR_TURN_STATE_DIR="$WORK/st-tamper" run_bash_gate_raw "python3 -c \"from pathlib import Path; Path('$WORK/st-tamper/retro-state.json').write_text('{}')\"")" "deny"

# --- Issue #145 PR 2: choiceBindings 1 操作束縛・replyNote 保護・Undo replyId 失効 ---
rm -f "$WORK/approvals/"*.json
cat >"$WORK/p3-nonapprove.json" <<'EOF'
{"id":"pr-acme-app-80","url":"https://github.com/acme/app/pull/80","choices":["マージする","修正を頼む"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#80"}},"reply":"修正を頼む","repliedAt":"2026-12-12T01:00:01Z"}
EOF
p3_nonapp_rc="$(python3 -B "$YT" approval grant --action merge --target "acme/app#80" --from-board "$WORK/p3-nonapprove.json" >/dev/null 2>&1; echo "$?")"
check "Issue#145: choiceBindings 未登録の非承認選択肢（修正を頼む）からは発行を拒否する" "$p3_nonapp_rc" "1"

cat >"$WORK/p3-with-note.json" <<'EOF'
{"id":"pr-acme-app-81","url":"https://github.com/acme/app/pull/81","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#81"}},"reply":"投稿する","replyNote":"ただし1行目だけ直して","repliedAt":"2026-12-12T01:00:02Z"}
EOF
p3_note_rc="$(python3 -B "$YT" approval grant --action external_post --target "acme/app#81" --from-board "$WORK/p3-with-note.json" >/dev/null 2>&1; echo "$?")"
check "Issue#145: replyNote 付きの条件回答は choiceBindings からの自動発行を拒否する" "$p3_note_rc" "1"

cat >"$WORK/p3-bundle-tgt.json" <<'EOF'
{"id":"pr-acme-app-85","url":"https://github.com/acme/app/pull/85","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"https://github.com/acme/app/pull/85"}},"reply":"投稿する","repliedAt":"2026-12-12T01:00:10Z"}
EOF
p3_bundle_rc="$(python3 -B "$YT" approval grant --action external_post --target "acme/app#85,acme/app#999" --from-board "$WORK/p3-bundle-tgt.json" >/dev/null 2>&1; echo "$?")"
check "Issue#145: choiceBindings にない未承認ターゲットを抱き合わせ grant すると拒否する" "$p3_bundle_rc" "1"
p3_url_slug_rc="$(python3 -B "$YT" approval grant --action external_post --target "acme/app#85" --from-board "$WORK/p3-bundle-tgt.json" >/dev/null 2>&1; echo "$?")"
check "Issue#145: choiceBindings.target が PR URL でも単一 owner/repo#番号 での grant が通る" "$p3_url_slug_rc" "0"

cat >"$WORK/p3-empty-cb.json" <<'EOF'
{"id":"pr-acme-app-89","url":"https://github.com/acme/app/pull/89","choices":["投稿する","やらない"],"choiceBindings":{},"reply":"投稿する","repliedAt":"2026-12-12T01:00:15Z"}
EOF
p3_empty_cb_rc="$(python3 -B "$YT" approval grant --action external_post --target "acme/app#89" --from-board "$WORK/p3-empty-cb.json" >/dev/null 2>&1; echo "$?")"
check "Issue#145: 空の choiceBindings {} からは発行を拒否する" "$p3_empty_cb_rc" "1"

# choiceBindings なしの旧 external_post 項目は grant できるが boardScoped=False（allow にならず passthrough）
cat >"$WORK/p3-legacy-post.json" <<'EOF'
{"id":"pr-acme-app-82","url":"https://github.com/acme/app/pull/82","choices":["投稿する","やらない"],"reply":"投稿する","repliedAt":"2026-12-12T01:00:03Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app#82" --from-board "$WORK/p3-legacy-post.json" >/dev/null
check "Issue#145: choiceBindings なしの旧 external_post 項目は allow にせず passthrough へ倒す" \
  "$(run_bash_gate_raw "gh pr comment 82 -R acme/app -b hello")" "passthrough"

# Undo 失効: board pending 経由と、board pending を挟まない直接実行（リアルタイム検証）の両方で自動失効
rm -f "$WORK/approvals/"*.json
mkdir -p "$WORK/undo-board"
cat >"$WORK/undo-board/pr-acme-app-84.json" <<'EOF'
{"id":"pr-acme-app-84","url":"https://github.com/acme/app/pull/84","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#84"}},"reply":"投稿する","replyId":"r_undo_1","repliedAt":"2026-12-12T01:00:06Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app#84" --from-board "$WORK/undo-board/pr-acme-app-84.json" >/dev/null
cat >"$WORK/undo-board/pr-acme-app-84.json" <<'EOF'
{"id":"pr-acme-app-84","url":"https://github.com/acme/app/pull/84","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#84"}},"reply":"","replyId":"","repliedAt":""}
EOF
python3 -B "$YT" board pending --board "$WORK/undo-board" >/dev/null
check "Issue#145: Undo（replyId 消失）後の board pending 実行で発行済み未消費トークンが自動失効し ask で止まる" \
  "$(run_bash_gate_raw "gh pr comment 84 -R acme/app -b hello")" "ask"

rm -f "$WORK/approvals/"*.json
cat >"$WORK/undo-board/pr-acme-app-87.json" <<'EOF'
{"id":"pr-acme-app-87","url":"https://github.com/acme/app/pull/87","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#87"}},"reply":"投稿する","replyId":"r_direct_1","repliedAt":"2026-12-12T01:00:13Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app#87" --from-board "$WORK/undo-board/pr-acme-app-87.json" >/dev/null
cat >"$WORK/undo-board/pr-acme-app-87.json" <<'EOF'
{"id":"pr-acme-app-87","url":"https://github.com/acme/app/pull/87","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#87"}},"reply":"","replyId":"","repliedAt":""}
EOF
check "Issue#145: Undo 後に board pending を挟まず直接実行しても stop-gate 実行時に失効し ask で止まる" \
  "$(run_bash_gate_raw "gh pr comment 87 -R acme/app -b hello")" "ask"

exit "$FAILED"
