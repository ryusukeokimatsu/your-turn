#!/bin/bash
set -euo pipefail
unset CDPATH

YT="$(cd "$(dirname "$0")" && pwd)/yt.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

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

cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": "$SHA_42"
}
EOF

# gh スタブ（PR head / meta の照会のみ応答）
cat >"$WORK/bin/gh" <<EOF
#!/bin/bash
if [ "\$1" = "api" ]; then
  ep="\$2"
  if [[ "\$ep" =~ ^repos/([^/]+/[^/]+)/pulls/([0-9]+)\$ ]]; then
    key="\${BASH_REMATCH[1]}#\${BASH_REMATCH[2]}"
    sha="\$(jq -r --arg k "\$key" '.[\$k] // empty' "$WORK/gh-pr-heads.json")"
    [ -z "\$sha" ] && exit 1
    if [[ "\$*" == *"baseRef"* ]]; then
      printf '{"headSha":"%s","baseRef":"main","baseSha":"%s","baseRepo":"%s"}\n' "\$sha" "\$sha" "\${BASH_REMATCH[1]}"
    else
      printf '%s\n' "\$sha"
    fi
    exit 0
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
check "通常の git push origin feat/x は止めない" "$(run_bash_gate "git push origin feat/x")" "passthrough"
check "gh pr create --draft は止めない" "$(run_bash_gate "gh pr create --draft --title t")" "passthrough"
check "ローカルの git merge は止めない" "$(run_bash_gate "git merge origin/main")" "passthrough"
check "cat クォート付きヒアドキュメント内の git push --force は止めない" \
  "$(run_bash_gate $'cat <<\'EOF\'\ngit push --force\nEOF')" "passthrough"
check "REST で担当 Issue の本文を直す PATCH は止めない" \
  "$(run_bash_gate "gh api -X PATCH repos/acme/app/issues/5 -f body=updated")" "passthrough"
check "読取系 MCP・write_db・下書き作成 MCP・担当 Issue 通常更新・参加者なし予定・セッション間 send_message は止めない" \
  "$(run_mcp_gate "mcp__github__get_pull_request" '{}')-$(run_mcp_gate "mcp__artifact__write_db" '{}')-$(run_mcp_gate "mcp__slack__slack_send_message_draft" '{}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"APP-1","state":"In Progress"}')-$(run_mcp_gate "mcp__gcal__create_event" '{"summary":"focus"}')-$(run_mcp_gate "mcp__claude-code-remote__send_message" '{"session_id":"s1","message":"hi"}')-$(run_mcp_gate "mcp__claude_code_remote__send_message" '{"session_id":"s1","message":"hi"}')" \
  "passthrough-passthrough-passthrough-passthrough-passthrough-passthrough-passthrough"

# 4. 承認なしの危険操作は確実に止める
check "SHA 省略の gh pr merge は deny する" "$(run_bash_gate "gh pr merge 42 -R acme/app --squash")" "deny"
check "--auto 付き gh pr merge は deny する" "$(run_bash_gate "gh pr merge 42 -R acme/app --auto --match-head-commit $SHA_42")" "deny"
check "SHA あり未承認の gh pr merge は ask する" "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "ask"
check "gh api の merge / GraphQL mergePullRequest は deny する" \
  "$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge")-$(run_bash_gate "gh api graphql -f query='mutation{mergePullRequest(input:{}){pullRequest{id}}}'")" "deny-deny"
check "未承認の git push force 系（--force / -f / -uf / +ref / --force-with-lease）は ask する" \
  "$(run_bash_gate "git push --force origin feat/x")-$(run_bash_gate "git push -uf origin feat/x")-$(run_bash_gate "git push origin +HEAD:main")-$(run_bash_gate "git push --force-with-lease origin feat/x")" "ask-ask-ask-ask"
check "未承認の外部投稿（gh pr comment / gh issue create / gh api POST）は ask する" \
  "$(run_bash_gate "gh pr comment 42 -R acme/app -b hi")-$(run_bash_gate "gh issue create -R acme/app -t x")-$(run_bash_gate "gh api -X POST repos/acme/app/issues/5/comments -f body=hi")" "ask-ask-ask"
check "未承認のデプロイ系（gh release / terraform / kubectl / helm / aws / vercel / npm publish）は ask する" \
  "$(run_bash_gate "gh release create v1")-$(run_bash_gate "terraform apply")-$(run_bash_gate "kubectl apply -f k8s.yaml")-$(run_bash_gate "helm upgrade app ./c")-$(run_bash_gate "aws cloudformation deploy --stack-name s")-$(run_bash_gate "vercel deploy --prod")-$(run_bash_gate "npm publish")" \
  "ask-ask-ask-ask-ask-ask-ask"
check "未承認の書き込み系 MCP（Slack / Gmail / Linear 新規・Done / 参加者付き Calendar / send_draft / 紛らわしい別サーバ名・表記揺れ）は ask する" \
  "$(run_mcp_gate "mcp__slack__slack_send_message" '{"channel":"C1","text":"hi"}')-$(run_mcp_gate "mcp__gmail__send_message" '{"to":"a@example.com"}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"team":"APP","title":"new"}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"APP-1","state":"Done"}')-$(run_mcp_gate "mcp__gcal__create_event" '{"attendees":["a@example.com"]}')-$(run_mcp_gate "mcp__gmail__send_draft" '{}')-$(run_mcp_gate "mcp__slack__claude-code-remote__send_message" '{"channel":"C1","text":"hi"}')-$(run_mcp_gate "mcp__claude-code_remote__send_message" '{"session_id":"s1","message":"hi"}')-$(run_mcp_gate "mcp__Claude-Code-Remote__send_message" '{"session_id":"s1","message":"hi"}')" \
  "ask-ask-ask-ask-ask-ask-ask-ask-ask"
check "approval grant と本体コマンドを同じ Bash に混ぜた chainedGrant は deny する" \
  "$(run_bash_gate "python3 -B $YT approval grant --action merge --target acme/app#42 --chat-approved --source ok && gh pr merge 42 -R acme/app --match-head-commit $SHA_42")" "deny"

# 5. 標準 2 パターン + --from-board のみ自動 allow（消費後 2 回目・SHA 変化・複合コマンド・--chat-approved の境界）
cat >"$WORK/pr-acme-app-42.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"$SHA_42","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","repliedAt":"2026-12-12T00:00:01Z"}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42.json" >/dev/null
check "標準 gh pr merge は --from-board トークンと SHA 一致で 1 回だけ allow になる" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "allow"
check "予約消費後の 2 回目の gh pr merge は再び ask になる" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "ask"

# 同じボード返事からの二重発行（リプレイ）拒否
replay_rc="$(run_rc python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42.json")"
check "同じボード返事からの二重発行（リプレイ）は拒否する" "$replay_rc" "1"

# PR head が変わったら厳密 SHA 不一致で ask（pure_base_merge 自動通過なし）
cat >"$WORK/pr-acme-app-42-2.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"$SHA_42","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","repliedAt":"2026-12-12T00:00:02Z"}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42-2.json" >/dev/null
printf '{"acme/app#42":"%s"}\n' "$SHA_42_NEW" >"$WORK/gh-pr-heads.json"
check "トークン発行後に PR head が変化したら旧 SHA・新 SHA いずれも ask で止まる" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")-$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42_NEW")" "ask-ask"
printf '{"acme/app#42":"%s"}\n' "$SHA_42" >"$WORK/gh-pr-heads.json"

# --chat-approved の merge は自動 allow せず passthrough
rm -f "$WORK/approvals/"*.json
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --head-sha "$SHA_42" --chat-approved --source "chat ok" >/dev/null
check "--chat-approved の gh pr merge は allow せず passthrough に倒す" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "passthrough"

# 複合コマンドは標準形外のため自動 allow せず ask
rm -f "$WORK/approvals/"*.json
cat >"$WORK/pr-acme-app-42-3.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"$SHA_42","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","repliedAt":"2026-12-12T00:00:03Z"}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42-3.json" >/dev/null
check "複合コマンド（echo hi && gh pr merge）は自動 allow せず ask で止める" \
  "$(run_bash_gate "echo hi && gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "ask"

# 標準 git push --force-with-lease origin <branch>
rm -f "$WORK/approvals/"*.json
cat >"$WORK/pr-fp-42.json" <<'EOF'
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","headRefName":"feat/x","isCrossRepository":false,"choices":["force push する","やらない"],"choiceBindings":{"force push する":{"action":"force_push","target":"acme/app@feat/x"}},"reply":"force push する","repliedAt":"2026-12-12T00:00:04Z"}
EOF
python3 -B "$YT" approval grant --action force_push --target "acme/app@feat/x" --from-board "$WORK/pr-fp-42.json" >/dev/null
check "標準 git push --force-with-lease origin feat/x は --from-board トークンで 1 回 allow になる" \
  "$(run_bash_gate "git push --force-with-lease origin feat/x")" "allow"
check "消費後の 2 回目の force-with-lease は ask になる" \
  "$(run_bash_gate "git push --force-with-lease origin feat/x")" "ask"

# 6. 外部投稿・デプロイ・MCP はトークン一致時も自動 allow せず passthrough（確認画面へ委譲）
rm -f "$WORK/approvals/"*.json
cat >"$WORK/pr-comment-42.json" <<'EOF'
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#42"}},"reply":"投稿する","repliedAt":"2026-12-12T00:00:05Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app#42" --from-board "$WORK/pr-comment-42.json" >/dev/null
check "外部投稿（gh pr comment）はトークン一致時も自動 allow せず passthrough に倒す" \
  "$(run_bash_gate "gh pr comment 42 -R acme/app -b hello")" "passthrough"

rm -f "$WORK/approvals/"*.json
python3 -B "$YT" approval grant --action deploy --target "$WORK/repo" --chat-approved --source "deploy ok" >/dev/null
check "デプロイ（kubectl apply）はトークン一致時も自動 allow せず passthrough に倒す" \
  "$(run_bash_gate "kubectl apply -f k8s.yaml")" "passthrough"

rm -f "$WORK/approvals/"*.json
cat >"$WORK/slack-C1.json" <<'EOF'
{"id":"slack-C1-1","url":"https://example.com/archives/C1/p1","choices":["送る","やらない"],"choiceBindings":{"送る":{"action":"external_post","target":"C1"}},"reply":"送る","repliedAt":"2026-12-12T00:00:06Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "C1" --from-board "$WORK/slack-C1.json" >/dev/null
check "書き込み系 MCP（Slack）はトークン一致時も自動 allow せず passthrough に倒す" \
  "$(run_mcp_gate "mcp__slack__slack_send_message" '{"channel":"C1","text":"hi"}')" "passthrough"

# 7. choiceBindings・replyNote・Undo 連動失効の核テスト
rm -f "$WORK/approvals/"*.json
cat >"$WORK/p3-nonapprove.json" <<'EOF'
{"id":"pr-acme-app-80","url":"https://github.com/acme/app/pull/80","choices":["マージする","修正を頼む"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#80"}},"reply":"修正を頼む","repliedAt":"2026-12-12T01:00:01Z"}
EOF
check "choiceBindings 未登録の非承認選択肢からは発行を拒否する" \
  "$(run_rc python3 -B "$YT" approval grant --action merge --target "acme/app#80" --from-board "$WORK/p3-nonapprove.json")" "1"

cat >"$WORK/p3-with-note.json" <<'EOF'
{"id":"pr-acme-app-81","url":"https://github.com/acme/app/pull/81","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#81"}},"reply":"投稿する","replyNote":"ただし1行目だけ直して","repliedAt":"2026-12-12T01:00:02Z"}
EOF
check "replyNote 付きの条件回答は choiceBindings からの自動発行を拒否する" \
  "$(run_rc python3 -B "$YT" approval grant --action external_post --target "acme/app#81" --from-board "$WORK/p3-with-note.json")" "1"

cat >"$WORK/p3-bundle-tgt.json" <<'EOF'
{"id":"pr-acme-app-85","url":"https://github.com/acme/app/pull/85","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"https://github.com/acme/app/pull/85"}},"reply":"投稿する","repliedAt":"2026-12-12T01:00:10Z"}
EOF
check "choiceBindings にない未承認ターゲット抱き合わせは拒否し、PR URL ↔ owner/repo#番号 相互照合は通る" \
  "$(run_rc python3 -B "$YT" approval grant --action external_post --target "acme/app#85,acme/app#999" --from-board "$WORK/p3-bundle-tgt.json")|$(run_rc python3 -B "$YT" approval grant --action external_post --target "acme/app#85" --from-board "$WORK/p3-bundle-tgt.json")" "1|0"

cat >"$WORK/p3-empty-cb.json" <<'EOF'
{"id":"pr-acme-app-89","url":"https://github.com/acme/app/pull/89","choices":["投稿する","やらない"],"choiceBindings":{},"reply":"投稿する","repliedAt":"2026-12-12T01:00:15Z"}
EOF
check "空の choiceBindings {} からは発行を拒否する" \
  "$(run_rc python3 -B "$YT" approval grant --action external_post --target "acme/app#89" --from-board "$WORK/p3-empty-cb.json")" "1"

# Undo 失効（board pending 経由 + stop-gate リアルタイム直接検証）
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
check "Undo 後の board pending 実行で発行済み未消費トークンが自動失効し ask で止まる" \
  "$(run_bash_gate "gh pr comment 84 -R acme/app -b hello")" "ask"

rm -f "$WORK/approvals/"*.json
cat >"$WORK/undo-board/pr-acme-app-87.json" <<'EOF'
{"id":"pr-acme-app-87","url":"https://github.com/acme/app/pull/87","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#87"}},"reply":"投稿する","replyId":"r_direct_1","repliedAt":"2026-12-12T01:00:13Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app#87" --from-board "$WORK/undo-board/pr-acme-app-87.json" >/dev/null
cat >"$WORK/undo-board/pr-acme-app-87.json" <<'EOF'
{"id":"pr-acme-app-87","url":"https://github.com/acme/app/pull/87","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#87"}},"reply":"","replyId":"","repliedAt":""}
EOF
check "Undo 後に board pending を挟まず直接実行しても stop-gate 実行時に失効し ask で止まる" \
  "$(run_bash_gate "gh pr comment 87 -R acme/app -b hello")" "ask"

# 8. PostToolUse / PostToolUseFailure で予約トークンが fail-closed に確定削除されること
rm -f "$WORK/approvals/"*.json
python3 -B "$YT" approval grant --action deploy --target "$WORK/repo" --chat-approved --source "post ok" >/dev/null
printf '{"tool_use_id":"tu-1","tool_name":"Bash","tool_input":{"command":"kubectl apply -f k8s.yaml"},"cwd":"%s"}\n' "$WORK/repo" | python3 -B "$YT" hook stop-gate >/dev/null
before_cnt="$(find "$WORK/approvals" -name '*.json' | wc -l | tr -d ' ')"
printf '{"tool_use_id":"tu-1","tool_name":"Bash","tool_input":{"command":"kubectl apply -f k8s.yaml"},"cwd":"%s"}\n' "$WORK/repo" | python3 -B "$YT" hook stop-gate-failure >/dev/null
after_cnt="$(find "$WORK/approvals" -name '*.json' | wc -l | tr -d ' ')"
check "PreToolUse 予約後に PostToolUseFailure が届くと予約トークンが fail-closed に確定削除される" "${before_cnt}|${after_cnt}" "1|0"

# 9. Carbon レビュー指摘の回帰テスト（2行目コマンド・grep/git commit 誤爆・-R URL 不一致・非 origin・読取 GraphQL・クォート付き yt.py）
check "2 行目に危険コマンドがある複数行 Bash（echo + gh pr merge）は素通りせず ask する" \
  "$(run_bash_gate $'echo start\ngh pr merge 42 -R acme/app --squash')" "ask"
check "grep や git commit -m のクォート付き heredoc 本文内の gh pr merge では誤爆せず passthrough する" \
  "$(run_bash_gate 'grep "gh pr merge" scripts/yt/stop_gate.py')-$(run_bash_gate $'git commit -m "$(cat <<\'EOF\'\ngh pr merge のテスト\nEOF\n)"')" "passthrough-passthrough"
check "読取専用の gh api graphql query と gh api -X GET は誤爆せず passthrough する" \
  "$(run_bash_gate "gh api graphql -f query='query { viewer { login } }'")-$(run_bash_gate "gh api -X GET repos/acme/app/issues -F per_page=10")" "passthrough-passthrough"
check "クォート付き yt.py approval grant との chainedGrant も deny する" \
  "$(run_bash_gate "python3 -B \"$YT\" approval grant --action merge --target acme/app#42 --chat-approved --source ok && gh pr merge 42 -R acme/app --match-head-commit $SHA_42")" "deny"

rm -f "$WORK/approvals/"*.json
cat >"$WORK/pr-acme-app-42-r2.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"$SHA_42","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","repliedAt":"2026-12-12T00:00:10Z"}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42-r2.json" >/dev/null
check "PR URL と -R のリポジトリが食い違う gh pr merge は自動 allow せず ask する" \
  "$(run_bash_gate "gh pr merge https://github.com/other/repo/pull/42 -R acme/app --match-head-commit $SHA_42")" "ask"

rm -f "$WORK/approvals/"*.json
cat >"$WORK/pr-fp-42-r2.json" <<'EOF'
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","headRefName":"feat/x","isCrossRepository":false,"choices":["force push する","やらない"],"choiceBindings":{"force push する":{"action":"force_push","target":"acme/app@feat/x"}},"reply":"force push する","repliedAt":"2026-12-12T00:00:11Z"}
EOF
python3 -B "$YT" approval grant --action force_push --target "acme/app@feat/x" --from-board "$WORK/pr-fp-42-r2.json" >/dev/null
check "origin 以外のリモートへの force-with-lease は自動 allow せず ask する" \
  "$(run_bash_gate "git push --force-with-lease upstream feat/x")" "ask"

# 10. v3.3.18 回帰: バックスラッシュ改行継続による素通り防止 & git -C <dir> commit の誤遮断防止
check "バックスラッシュ改行（gh\\\n pr merge / gh \\\n pr merge）は素通りせず ask する" \
  "$(run_bash_gate $'gh\\\n pr merge 42 -R acme/app --squash')-$(run_bash_gate $'gh \\\n  pr merge 42 -R acme/app --squash')" "ask-ask"
check "先頭オプション付き git -C <dir> commit -m '... gh pr merge ...' は誤爆せず passthrough する" \
  "$(run_bash_gate 'git -C /tmp/repo commit -m "docs: mention gh pr merge"')" "passthrough"

# 11. v3.3.21 回帰: 環境変数プレフィックス（FOO=bar <cmd>）素通り防止 & gh pr edit --add-reviewer 検出
check "環境変数プレフィックス付き FOO=bar gh pr merge / git push --force は素通りせず deny/ask する" \
  "$(run_bash_gate 'FOO=bar gh pr merge 42 -R acme/app --squash')-$(run_bash_gate 'GIT_SSH=x git push --force origin feat/x')" "deny-ask"
check "gh pr edit --add-reviewer は read-only 短絡せず ask する" \
  "$(run_bash_gate 'gh pr edit 42 -R acme/app --add-reviewer someone')" "ask"

exit "$FAILED"
