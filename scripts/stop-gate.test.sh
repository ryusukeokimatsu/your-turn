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
  if [[ "\$ep" =~ ^repos/([^/]+/[^/]+)/pulls/([0-9]+)\$ ]]; then
    key="\${BASH_REMATCH[1]}#\${BASH_REMATCH[2]}"
    sha="\$(jq -r --arg k "\$key" '.[\$k] // empty' "$WORK/gh-pr-heads.json")"
    [ -z "\$sha" ] && exit 1
    if [[ "\$*" == *"baseRef"* ]]; then
      printf '{"headSha":"%s","baseRef":"main","baseSha":"%s","baseRepo":"%s"}\n' "\$sha" "$BASE_42" "\${BASH_REMATCH[1]}"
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

# 4. 承認なしの危険操作はシステム確認（ask）を出さず確実に deny で差し止める
check "SHA 省略の gh pr merge は deny する" "$(run_bash_gate "gh pr merge 42 -R acme/app --squash")" "deny"
check "--auto 付き gh pr merge は deny する" "$(run_bash_gate "gh pr merge 42 -R acme/app --auto --match-head-commit $SHA_42")" "deny"
check "SHA あり未承認の gh pr merge も deny する" "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "deny"
check "gh api の merge / GraphQL mergePullRequest は deny する" \
  "$(run_bash_gate "gh api -X PUT repos/acme/app/pulls/42/merge")-$(run_bash_gate "gh api graphql -f query='mutation{mergePullRequest(input:{}){pullRequest{id}}}'")" "deny-deny"
check "未承認の git push force 系（--force / -f / -uf / +ref / --force-with-lease）は deny する" \
  "$(run_bash_gate "git push --force origin feat/x")-$(run_bash_gate "git push -uf origin feat/x")-$(run_bash_gate "git push origin +HEAD:main")-$(run_bash_gate "git push --force-with-lease origin feat/x")" "deny-deny-deny-deny"
check "未承認の外部投稿（gh pr comment / gh issue create / gh api POST）は deny する" \
  "$(run_bash_gate "gh pr comment 42 -R acme/app -b hi")-$(run_bash_gate "gh issue create -R acme/app -t x")-$(run_bash_gate "gh api -X POST repos/acme/app/issues/5/comments -f body=hi")" "deny-deny-deny"
check "未承認のデプロイ系（gh release / terraform / kubectl / helm / aws / vercel / npm publish）は deny する" \
  "$(run_bash_gate "gh release create v1")-$(run_bash_gate "terraform apply")-$(run_bash_gate "kubectl apply -f k8s.yaml")-$(run_bash_gate "helm upgrade app ./c")-$(run_bash_gate "aws cloudformation deploy --stack-name s")-$(run_bash_gate "vercel deploy --prod")-$(run_bash_gate "npm publish")" \
  "deny-deny-deny-deny-deny-deny-deny"
check "未承認の書き込み系 MCP（Slack / Gmail / Linear 新規・Done / 参加者付き Calendar / send_draft / 紛らわしい別サーバ名・表記揺れ）は deny する" \
  "$(run_mcp_gate "mcp__slack__slack_send_message" '{"channel":"C1","text":"hi"}')-$(run_mcp_gate "mcp__gmail__send_message" '{"to":"a@example.com"}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"team":"APP","title":"new"}')-$(run_mcp_gate "mcp__claude_ai_Linear__save_issue" '{"id":"APP-1","state":"Done"}')-$(run_mcp_gate "mcp__gcal__create_event" '{"attendees":["a@example.com"]}')-$(run_mcp_gate "mcp__gmail__send_draft" '{}')-$(run_mcp_gate "mcp__slack__claude-code-remote__send_message" '{"channel":"C1","text":"hi"}')-$(run_mcp_gate "mcp__claude-code_remote__send_message" '{"session_id":"s1","message":"hi"}')-$(run_mcp_gate "mcp__Claude-Code-Remote__send_message" '{"session_id":"s1","message":"hi"}')" \
  "deny-deny-deny-deny-deny-deny-deny-deny-deny"
check "approval grant と本体コマンドを同じ Bash に混ぜた chainedGrant は deny する" \
  "$(run_bash_gate "python3 -B $YT approval grant --action merge --target acme/app#42 --chat-approved --source ok && gh pr merge 42 -R acme/app --match-head-commit $SHA_42")" "deny"

# 5. 単一実行エンベロープ + 信頼済みトークン（--from-board / 人間発言検証済み --chat-approved）で一発 allow、複合相乗りはトークン保持のまま deny
cat >"$WORK/pr-acme-app-42.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"$SHA_42","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","repliedAt":"2026-12-12T00:00:01Z"}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42.json" >/dev/null
check "標準 gh pr merge（先頭 cd && 付き含む）は --from-board トークンと SHA 一致で 1 回だけ allow になる" \
  "$(run_bash_gate "cd \"$WORK/repo\" && gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42" "/tmp")" "allow"
check "予約消費後の 2 回目の gh pr merge は再び deny になる" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")" "deny"

# 同じボード返事からの二重発行（リプレイ）拒否
replay_rc="$(run_rc python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42.json")"
check "同じボード返事からの二重発行（リプレイ）は拒否する" "$replay_rc" "1"

# PR head が変わったら厳密 SHA 不一致で deny
cat >"$WORK/pr-acme-app-42-2.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"$SHA_42","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","repliedAt":"2026-12-12T00:00:02Z"}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42-2.json" >/dev/null
printf '{"acme/app#42":"%s"}\n' "$SHA_42_NEW" >"$WORK/gh-pr-heads.json"
check "トークン発行後に PR head が変化したら旧 SHA・新 SHA いずれも deny で止まる" \
  "$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")-$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42_NEW")" "deny-deny"
printf '{"acme/app#42":"%s"}\n' "$SHA_42" >"$WORK/gh-pr-heads.json"

# トランスクリプト未検証の --chat-approved は allow せず deny、実人間発言検証済み --chat-approved は allow
rm -f "$WORK/approvals/"*.json
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --head-sha "$SHA_42" --chat-approved --source "unverified chat" >/dev/null
unver_chat_dec="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")"
rm -f "$WORK/approvals/"*.json
TP_CHAT="$WORK/chat-human.jsonl"
NOW_ISO="$(python3 -B -c 'import datetime; print(datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
printf '{"type":"user","uuid":"u-chat-1","timestamp":"%s","origin":{"kind":"human"},"message":{"role":"user","content":"そのままマージしていいよ"}}\n' "$NOW_ISO" >"$TP_CHAT"
CLAUDE_TRANSCRIPT_PATH="$TP_CHAT" python3 -B "$YT" approval grant --action merge --target "acme/app#42" --head-sha "$SHA_42" --chat-approved --source "verified human chat" >/dev/null
ver_chat_dec="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")"
check "未検証 --chat-approved は deny し、実人間発言トランスクリプト検証済み --chat-approved は一発 allow になる" \
  "${unver_chat_dec}-${ver_chat_dec}" "deny-allow"

# 複合コマンド相乗りはトークン未消費のまま deny し、直後の単一コマンドがそのまま allow になる
rm -f "$WORK/approvals/"*.json
cat >"$WORK/pr-acme-app-42-3.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"$SHA_42","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","repliedAt":"2026-12-12T00:00:03Z"}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42-3.json" >/dev/null
cmp_dec="$(run_bash_gate "echo hi && gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")"
single_retry_dec="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")"
check "複合コマンド（echo hi && gh pr merge）はトークンを消費せず deny し、分割した単一コマンド再実行で allow になる" \
  "${cmp_dec}-${single_retry_dec}" "deny-allow"

# 標準 git push --force-with-lease origin <branch>
rm -f "$WORK/approvals/"*.json
cat >"$WORK/pr-fp-42.json" <<'EOF'
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","headRefName":"feat/x","isCrossRepository":false,"choices":["force push する","やらない"],"choiceBindings":{"force push する":{"action":"force_push","target":"acme/app@feat/x"}},"reply":"force push する","repliedAt":"2026-12-12T00:00:04Z"}
EOF
python3 -B "$YT" approval grant --action force_push --target "acme/app@feat/x" --from-board "$WORK/pr-fp-42.json" >/dev/null
check "標準 git push --force-with-lease origin feat/x は --from-board トークンで 1 回 allow になる" \
  "$(run_bash_gate "git push --force-with-lease origin feat/x")" "allow"
check "消費後の 2 回目の force-with-lease は deny になる" \
  "$(run_bash_gate "git push --force-with-lease origin feat/x")" "deny"

# 6. 外部投稿（単一引用 heredoc 付き含む）・デプロイ・具体対象 MCP も信頼済みトークン一致時は一発 allow になる
rm -f "$WORK/approvals/"*.json
cat >"$WORK/pr-comment-42.json" <<'EOF'
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","detail":"おすすめ: 投稿する\n根拠: `a.py:1`\n読んだもの: https://github.com/acme/app/pull/42\n\nLGTM!","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#42"}},"reply":"投稿する","repliedAt":"2026-12-12T00:00:05Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app#42" --from-board "$WORK/pr-comment-42.json" >/dev/null
check "ボード承認済みの外部投稿（gh pr review 単一引用 heredoc 付き・承認文面一致）が一発 allow になる" \
  "$(run_bash_gate $'gh pr review 42 -R acme/app --comment -F - <<\'EOF\'\nLGTM!\nEOF')" "allow"

rm -f "$WORK/approvals/"*.json
cat >"$WORK/chat-deploy-1.json" <<EOF
{"id":"chat-deploy-k8s","choices":["apply する","やらない"],"choiceBindings":{"apply する":{"action":"deploy","target":"acme/app"}},"reply":"apply する","repliedAt":"2026-12-12T00:00:05.500Z"}
EOF
python3 -B "$YT" approval grant --action deploy --target "acme/app" --from-board "$WORK/chat-deploy-1.json" >/dev/null
check "ボード承認済みのデプロイ（kubectl apply）が一発 allow になる" \
  "$(run_bash_gate "kubectl apply -f k8s.yaml")" "allow"

rm -f "$WORK/approvals/"*.json
cat >"$WORK/slack-C1.json" <<'EOF'
{"id":"slack-C1-1","url":"https://example.com/archives/C1/p1","detail":"おすすめ: 送る\n根拠: 確認済み #1\n読んだもの: https://example.com/archives/C1/p1\n\nhi","choices":["送る","やらない"],"choiceBindings":{"送る":{"action":"external_post","target":"C1"}},"reply":"送る","repliedAt":"2026-12-12T00:00:06Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "C1" --from-board "$WORK/slack-C1.json" >/dev/null
check "ボード承認済みの具体対象 MCP（Slack C1）が一発 allow になる" \
  "$(run_mcp_gate "mcp__slack__slack_send_message" '{"channel":"C1","text":"hi"}')" "allow"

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
check "Undo 後の board pending 実行で発行済み未消費トークンが自動失効し deny で止まる" \
  "$(run_bash_gate "gh pr comment 84 -R acme/app -b hello")" "deny"

rm -f "$WORK/approvals/"*.json
cat >"$WORK/undo-board/pr-acme-app-87.json" <<'EOF'
{"id":"pr-acme-app-87","url":"https://github.com/acme/app/pull/87","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#87"}},"reply":"投稿する","replyId":"r_direct_1","repliedAt":"2026-12-12T01:00:13Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app#87" --from-board "$WORK/undo-board/pr-acme-app-87.json" >/dev/null
cat >"$WORK/undo-board/pr-acme-app-87.json" <<'EOF'
{"id":"pr-acme-app-87","url":"https://github.com/acme/app/pull/87","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#87"}},"reply":"","replyId":"","repliedAt":""}
EOF
check "Undo 後に board pending を挟まず直接実行しても stop-gate 実行時に失効し deny で止まる" \
  "$(run_bash_gate "gh pr comment 87 -R acme/app -b hello")" "deny"

# 8. PostToolUse / PostToolUseFailure で予約トークンが fail-closed に確定削除されること
rm -f "$WORK/approvals/"*.json
printf '{"type":"user","uuid":"u-chat-post","timestamp":"%s","origin":{"kind":"human"},"message":{"role":"user","content":"apply して"}}\n' "$NOW_ISO" >"$TP_CHAT"
CLAUDE_TRANSCRIPT_PATH="$TP_CHAT" python3 -B "$YT" approval grant --action deploy --target "$WORK/repo" --chat-approved --source "post ok" >/dev/null
printf '{"tool_use_id":"tu-1","tool_name":"Bash","tool_input":{"command":"kubectl apply -f k8s.yaml"},"cwd":"%s"}\n' "$WORK/repo" | python3 -B "$YT" hook stop-gate >/dev/null
before_cnt="$(find "$WORK/approvals" -name '*.json' | wc -l | tr -d ' ')"
printf '{"tool_use_id":"tu-1","tool_name":"Bash","tool_input":{"command":"kubectl apply -f k8s.yaml"},"cwd":"%s"}\n' "$WORK/repo" | python3 -B "$YT" hook stop-gate-failure >/dev/null
after_cnt="$(find "$WORK/approvals" -name '*.json' | wc -l | tr -d ' ')"
check "PreToolUse 予約後に PostToolUseFailure が届くと予約トークンが fail-closed に確定削除される" "${before_cnt}|${after_cnt}" "1|0"

# 9. Carbon レビュー指摘の回帰テスト（2行目コマンド・grep/git commit 誤爆・-R URL 不一致・非 origin・読取 GraphQL・クォート付き yt.py）
check "2 行目に危険コマンドがある複数行 Bash（echo + gh pr merge）は素通りせず deny する" \
  "$(run_bash_gate $'echo start\ngh pr merge 42 -R acme/app --squash')" "deny"
check "grep や git commit -m のクォート付き heredoc 本文内の gh pr merge では誤爆せず passthrough し、\$() 内 bash heredoc は deny する" \
  "$(run_bash_gate 'grep "gh pr merge" scripts/yt/stop_gate.py')-$(run_bash_gate $'git commit -m "$(cat <<\'EOF\'\ngh pr merge のテスト\nEOF\n)"')-$(run_bash_gate $'git commit -m "$(bash <<\'EOF\'\ngh pr merge 42 -R acme/app --squash\nEOF\n)"')" "passthrough-passthrough-deny"
check "読取専用の gh api graphql query と gh api -X GET は誤爆せず passthrough する" \
  "$(run_bash_gate "gh api graphql -f query='query { viewer { login } }'")-$(run_bash_gate "gh api -X GET repos/acme/app/issues -F per_page=10")" "passthrough-passthrough"
check "クォート付き yt.py approval grant との chainedGrant も deny する" \
  "$(run_bash_gate "python3 -B \"$YT\" approval grant --action merge --target acme/app#42 --chat-approved --source ok && gh pr merge 42 -R acme/app --match-head-commit $SHA_42")" "deny"

rm -f "$WORK/approvals/"*.json
cat >"$WORK/pr-acme-app-42-r2.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"$SHA_42","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","repliedAt":"2026-12-12T00:00:10Z"}
EOF
python3 -B "$YT" approval grant --action merge --target "acme/app#42" --from-board "$WORK/pr-acme-app-42-r2.json" >/dev/null
check "PR URL と -R のリポジトリが食い違う gh pr merge は自動 allow せず deny する" \
  "$(run_bash_gate "gh pr merge https://github.com/other/repo/pull/42 -R acme/app --match-head-commit $SHA_42")" "deny"

rm -f "$WORK/approvals/"*.json
cat >"$WORK/pr-fp-42-r2.json" <<'EOF'
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","headRefName":"feat/x","isCrossRepository":false,"choices":["force push する","やらない"],"choiceBindings":{"force push する":{"action":"force_push","target":"acme/app@feat/x"}},"reply":"force push する","repliedAt":"2026-12-12T00:00:11Z"}
EOF
python3 -B "$YT" approval grant --action force_push --target "acme/app@feat/x" --from-board "$WORK/pr-fp-42-r2.json" >/dev/null
check "origin 以外のリモートへの force-with-lease は自動 allow せず deny する" \
  "$(run_bash_gate "git push --force-with-lease upstream feat/x")" "deny"

# 10. v3.3.18 回帰: バックスラッシュ改行継続による素通り防止 & git -C <dir> commit の誤遮断防止
check "バックスラッシュ改行（gh\\\n pr merge / gh \\\n pr merge）は素通りせず deny する" \
  "$(run_bash_gate $'gh\\\n pr merge 42 -R acme/app --squash')-$(run_bash_gate $'gh \\\n  pr merge 42 -R acme/app --squash')" "deny-deny"
check "先頭オプション付き git -C <dir> commit -m '... gh pr merge ...' は誤爆せず passthrough する" \
  "$(run_bash_gate 'git -C /tmp/repo commit -m "docs: mention gh pr merge"')" "passthrough"

# 11. v3.3.21 回帰: 環境変数プレフィックス（FOO=bar <cmd>）素通り防止 & gh pr edit --add-reviewer 検出
check "環境変数プレフィックス付き FOO=bar gh pr merge / git push --force は素通りせず deny する" \
  "$(run_bash_gate 'FOO=bar gh pr merge 42 -R acme/app --squash')-$(run_bash_gate 'GIT_SSH=x git push --force origin feat/x')" "deny-deny"
check "gh pr edit --add-reviewer は read-only 短絡せず deny する" \
  "$(run_bash_gate 'gh pr edit 42 -R acme/app --add-reviewer someone')" "deny"

# 12. v3.4.0: claude-code-remote 内部ツール許可と delete_session 停止・personalRepos メモ許可・PreToolUse 未実行回復・update-branch 差分不変継続・マージ方式不一致事前 deny・証跡 URL replyNote
check "claude-code-remote の内部操作（send_later/archive_session/watch_url 等）は passthrough し delete_session（混在区切り含む）は deny する" \
  "$(run_mcp_gate "mcp__claude-code-remote__send_later" '{"session_id":"s1","message":"hi"}')-$(run_mcp_gate "mcp__claude-code-remote__archive_session" '{"session_id":"s1"}')-$(run_mcp_gate "mcp__claude_code_remote__watch_url" '{"url":"https://github.com/acme/app/pull/42"}')-$(run_mcp_gate "mcp__claude-code-remote__delete_session" '{"session_id":"s1"}')-$(run_mcp_gate "mcp__claude_code-remote__delete_session" '{"session_id":"s1"}')" \
  "passthrough-passthrough-passthrough-deny-deny"

cat >"$YOUR_TURN_CONFIG" <<'EOF'
{
  "boardUrl": "https://example.com/artifacts/b-sg",
  "personalRepos": ["me/private-notes"],
  "approvalEvidenceUrlPrefixes": ["https://chat.example.com/archives/C01/p"]
}
EOF
check "personalRepos 明示指定の単発 gh issue create/comment/edit のみ止めず、引数偽装（--title -R）・他リポ issue edit・宛先省略・PR コメント・複合コマンドは deny する" \
  "$(run_bash_gate 'gh issue comment 23 -R me/private-notes --body "memo https://github.com/acme/app/issues/1"')-$(run_bash_gate 'gh issue create --repo https://github.com/ME/Private-Notes -t "todo" -b "body"')-$(run_bash_gate 'gh issue edit https://github.com/me/private-notes/issues/5 --body "upd"')-$(run_bash_gate 'gh issue create --title -R --body me/private-notes')-$(run_bash_gate 'gh issue edit 23 -R acme/app --body "ext"')-$(run_bash_gate 'gh issue edit 23 --body "no-repo"')-$(run_bash_gate 'gh pr comment 1 -R me/private-notes --body "pr"')-$(run_bash_gate 'gh issue comment 23 -R me/private-notes --body "a" && gh pr merge 42 -R acme/app --squash')" \
  "passthrough-passthrough-passthrough-deny-deny-deny-deny-deny"

# 証跡 URL のみの replyNote は choiceBindings からの自動発行を通し、条件文混在・非 ASCII 連接・別ホスト前方一致は拒否する
rm -f "$WORK/approvals/"*.json
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": "$SHA_42"
}
EOF
cat >"$WORK/gh-repo-settings.json" <<'EOF'
{
  "acme/app": {"allowMerge": false, "allowSquash": true, "allowRebase": false}
}
EOF
cat >"$WORK/item-ev-ok.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"${SHA_42}:main:ready","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","replyNote":"https://chat.example.com/archives/C01/p1797247847662489","repliedAt":"2026-12-14T10:00:01Z"}
EOF
cat >"$WORK/item-ev-mixed.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"${SHA_42}:main:ready","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","replyNote":"https://chat.example.com/archives/C01/p1797247847662489 ただし1行直して","repliedAt":"2026-12-14T10:00:02Z"}
EOF
cat >"$WORK/item-ev-glued.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"${SHA_42}:main:ready","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","replyNote":"https://chat.example.com/archives/C01/p1797247847662489ただし直して","repliedAt":"2026-12-14T10:00:03Z"}
EOF
ev_mixed_rc="$(run_rc python3 -B "$YT" approval grant --action merge --target acme/app#42 --from-board "$WORK/item-ev-mixed.json")"
ev_glued_rc="$(run_rc python3 -B "$YT" approval grant --action merge --target acme/app#42 --from-board "$WORK/item-ev-glued.json")"
ev_grant_out="$(python3 -B "$YT" approval grant --action merge --target acme/app#42 --from-board "$WORK/item-ev-ok.json")"
check "証跡 URL のみの replyNote は発行を通し allowedMergeFlags/recommendedCommand を返し、条件混在・非 ASCII 連接は拒否する" \
  "${ev_mixed_rc}|${ev_glued_rc}|$(jq -r '[(.allowedMergeFlags|join(",")), (.recommendedCommand|contains("--squash"))] | join("|")' <<<"$ev_grant_out")" \
  "1|1|--squash|true"

# リポジトリで禁止された --merge および設定取得失敗時はトークンを消費せず事前 deny し、続く --squash が allow になる
cat >"$WORK/gh-repo-settings.json" <<'EOF'
{}
EOF
deny_fetch_fail="$(run_bash_gate "gh pr merge 42 -R acme/app --merge --match-head-commit $SHA_42")"
cat >"$WORK/gh-repo-settings.json" <<'EOF'
{
  "acme/app": {"allowMerge": false, "allowSquash": true, "allowRebase": false}
}
EOF
deny_disallowed="$(run_bash_gate "gh pr merge 42 -R acme/app --merge --match-head-commit $SHA_42")"
check "リポジトリ設定取得失敗時・不許可マージ方式指定時はいずれもトークン未消費のまま事前 deny する" \
  "${deny_fetch_fail}|${deny_disallowed}|$(find "$WORK/approvals" -name '*.json' | wc -l | tr -d ' ')" "deny|deny|1"

# 別 PreToolUse フックが実行前に deny したケース（transcript_path に PreToolUse hook error が記録される）ではトークンが即時回復し、
# 手動 approval release は拒否・消費され、hook stop-gate-post 消費後はファイル削除され ask に戻る
TP_PRE="$WORK/pretool-deny-transcript.jsonl"
: >"$TP_PRE"
pre_p1="$(jq -nc --arg cmd "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42" --arg cwd "$WORK/repo" --arg tp "$TP_PRE" \
  '{tool_name:"Bash", tool_use_id:"toolu_pre_1", transcript_path:$tp, tool_input:{command:$cmd}, cwd:$cwd}')"
d_try1="$(run_gate_payload "$pre_p1")"
cat >>"$TP_PRE" <<'EOF'
{"type":"user","toolUseResult":"Error: PreToolUse:Bash hook error: blocked by downstream release guard","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_pre_1","is_error":true,"content":"PreToolUse:Bash hook error: blocked by downstream release guard"}]}}
EOF
pre_p2="$(jq -nc --arg cmd "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42" --arg cwd "$WORK/repo" --arg tp "$TP_PRE" \
  '{tool_name:"Bash", tool_use_id:"toolu_pre_2", transcript_path:$tp, tool_input:{command:$cmd}, cwd:$cwd}')"
d_try2="$(run_gate_payload "$pre_p2")"
python3 -B "$YT" hook stop-gate-post <<<"$pre_p2" >/dev/null
cnt_after_post="$(find "$WORK/approvals" -name '*.json' | wc -l | tr -d ' ')"
d_try3="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")"

cat >"$WORK/item-rel-block.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"${SHA_42}:main:ready","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","repliedAt":"2026-12-14T10:00:04Z"}
EOF
python3 -B "$YT" approval grant --action merge --target acme/app#42 --from-board "$WORK/item-rel-block.json" >/dev/null
rel_p="$(jq -nc --arg cmd "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42" --arg cwd "$WORK/repo" \
  '{tool_name:"Bash", tool_use_id:"toolu_rel_1", tool_input:{command:$cmd}, cwd:$cwd}')"
rel_d1="$(run_gate_payload "$rel_p")"
rel_rc="$(run_rc python3 -B "$YT" approval release --invocation-id "tu:toolu_rel_1")"
rel_d2="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")"
check "真の PreToolUse 拒否時は回復し hook stop-gate-post で完全削除され、手動 approval release は fail-closed で拒否される" \
  "${d_try1}-${d_try2}-${cnt_after_post}-${d_try3}-${rel_d1}-${rel_rc}-${rel_d2}" "allow-allow-0-deny-allow-1-deny"

# PostToolUseFailure（コマンド起動後の失敗）は hook stop-gate-failure で fail-closed 恒久削除される
cat >"$WORK/item-postfail.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"${SHA_42}:main:ready","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","repliedAt":"2026-12-14T10:00:05Z"}
EOF
python3 -B "$YT" approval grant --action merge --target acme/app#42 --from-board "$WORK/item-postfail.json" >/dev/null
pf_payload="$(jq -nc --arg cmd "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42" --arg cwd "$WORK/repo" \
  '{tool_name:"Bash", tool_use_id:"toolu_pf_1", tool_input:{command:$cmd}, cwd:$cwd}')"
pf_d1="$(run_gate_payload "$pf_payload")"
python3 -B "$YT" hook stop-gate-failure <<<"$pf_payload" >/dev/null
cnt_after_fail="$(find "$WORK/approvals" -name '*.json' | wc -l | tr -d ' ')"
pf_d2="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")"
check "PostToolUseFailure（hook stop-gate-failure）時は承認トークンを完全削除し再実行を deny で止める" \
  "${pf_d1}-${cnt_after_fail}-${pf_d2}" "allow-0-deny"

# PreToolUse 予約中に別ディレクトリ書き出しの board pending が Undo を観測した場合、PreToolUse 拒否後でも復活しない
mkdir -p "$WORK/b-exp1/items" "$WORK/b-exp2/items"
cat >"$WORK/b-exp1/items/pr-acme-app-42.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"${SHA_42}:main:ready","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","replyId":"rid_undo_1","repliedAt":"2026-12-14T10:00:08Z"}
EOF
python3 -B "$YT" approval grant --action merge --target acme/app#42 --from-board "$WORK/b-exp1/items/pr-acme-app-42.json" >/dev/null
undo_p1="$(jq -nc --arg cmd "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42" --arg cwd "$WORK/repo" --arg tp "$TP_PRE" \
  '{tool_name:"Bash", tool_use_id:"toolu_undo_1", transcript_path:$tp, tool_input:{command:$cmd}, cwd:$cwd}')"
undo_d1="$(run_gate_payload "$undo_p1")"
cat >"$WORK/b-exp2/items/pr-acme-app-42.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"${SHA_42}:main:ready","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"","replyId":"","repliedAt":""}
EOF
python3 -B "$YT" board pending --board "$WORK/b-exp2" >/dev/null
cat >>"$TP_PRE" <<'EOF'
{"type":"user","toolUseResult":"Error: PreToolUse:Bash hook error: downstream guard","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_undo_1","is_error":true,"content":"PreToolUse:Bash hook error: downstream guard"}]}}
EOF
undo_d2="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42")"
# 同様に Undo を board pending が先に観測したあとで古い書き出しファイルから grant しようとしても拒否される
cat >"$WORK/b-exp1/items/pr-acme-app-42.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"${SHA_42}:main:ready","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","replyId":"rid_undo_2","repliedAt":"2026-12-14T10:00:08.500Z"}
EOF
touch -t 202612141000 "$WORK/b-exp1/items/pr-acme-app-42.json"
python3 -B "$YT" board pending --board "$WORK/b-exp2" >/dev/null
undo_pregrant_rc="$(run_rc python3 -B "$YT" approval grant --action merge --target acme/app#42 --from-board "$WORK/b-exp1/items/pr-acme-app-42.json")"
check "別書き出しの board pending で Undo された承認は予約後の復活も古い書き出しからの新規 grant も拒否される" \
  "${undo_d1}-${undo_d2}-${undo_pregrant_rc}" "allow-deny-1"

# 回答時の askVersion から detail / choiceBindings が書き換わっていたら approval grant を拒否する
cat >"$WORK/item-ver-mismatch.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"${SHA_42}:main:ready","askVersion":"deadbeef1234","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#42"}},"detail":"承認後に差し替えられた別本文","reply":"投稿する","replyId":"r_ver_1","repliedAt":"2026-12-14T10:00:09Z","replies":[{"replyId":"r_ver_1","askVersion":"001122334455","repliedAt":"2026-12-14T10:00:09Z","reply":"投稿する","state":"${SHA_42}:main:ready"}]}
EOF
ver_mis_rc="$(run_rc python3 -B "$YT" approval grant --action external_post --target acme/app#42 --from-board "$WORK/item-ver-mismatch.json")"
check "回答時点の askVersion と現在の内容が食い違う項目からの approval grant を拒否する" "$ver_mis_rc" "1"

# update-branch で headRefOid が進んでも同一 base 上で 3-dot unified diff が不変かつ base 取り込み済みなら承認が継続し、diff が変われば止める
SHA_42_UPD="3333333333333333333333333333333333333333"
SHA_42_DIFF="4444444444444444444444444444444444444444"
cat >"$WORK/gh-compares.json" <<EOF
{
  "acme/app:${SHA_42}...${SHA_42_UPD}": {"behind_by": 0},
  "acme/app:${BASE_42}...${SHA_42}": {"behind_by": 0, "diff": "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-hi\n+hello"},
  "acme/app:${BASE_42}...${SHA_42_UPD}": {"behind_by": 0, "diff": "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-hi\n+hello"},
  "acme/app:${SHA_42}...${SHA_42_DIFF}": {"behind_by": 0},
  "acme/app:${BASE_42}...${SHA_42_DIFF}": {"behind_by": 0, "diff": "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-hi\n+tampered"}
}
EOF
cat >"$WORK/item-upd.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"${SHA_42}:main:ready","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","repliedAt":"2026-12-14T10:00:10Z"}
EOF
python3 -B "$YT" approval grant --action merge --target acme/app#42 --from-board "$WORK/item-upd.json" >/dev/null
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": "$SHA_42_DIFF"
}
EOF
upd_tampered="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42_DIFF")"
cat >"$WORK/gh-pr-heads.json" <<EOF
{
  "acme/app#42": "$SHA_42_UPD"
}
EOF
upd_same_diff="$(run_bash_gate "gh pr merge 42 -R acme/app --squash --match-head-commit $SHA_42_UPD")"
# base 未記録（生 SHA のみ）の旧項目で承認後に head が変わった場合は grant が fail-closed で拒否する
cat >"$WORK/item-no-base.json" <<EOF
{"id":"pr-acme-app-42","url":"https://github.com/acme/app/pull/42","state":"$SHA_42","choices":["マージする","やらない"],"choiceBindings":{"マージする":{"action":"merge","target":"acme/app#42"}},"reply":"マージする","repliedAt":"2026-12-14T10:00:12Z"}
EOF
nobase_rc="$(run_rc python3 -B "$YT" approval grant --action merge --target acme/app#42 --from-board "$WORK/item-no-base.json")"
check "update-branch 後に diff 変化または承認時 base 不明なら止め、同一 base 取り込み済みかつ生 diff 不変なら allow で通す" \
  "${upd_tampered}-${upd_same_diff}-${nobase_rc}" "deny-allow-1"

# 13. v3.4.2: 先頭 argv 検知（非シェル heredoc 除外・2>&1・引用内 ;・密着 -f・サブシェル・deploy スクリプト/タスクランナー）とサブセッション窓口報告 deny・スナップショット ID からの grant
py_data_cmd=$'cd /tmp; python3 - <<\'PY\'\nimport json\nd={"pr-terraform-security-131":"マージで prod に apply される。terraform apply と gh pr merge"}\nprint(json.dumps(d))\nPY'
sh_hd_cmd=$'bash <<\'EOF\'\nterraform apply\nEOF'
check "非シェル heredoc・パス断片・&&跨ぎは誤爆せず、2>&1・引用内;・密着-f・サブシェル・bash heredoc・deploy スクリプト/make deploy はすべて deny する" \
  "$(run_bash_gate "$py_data_cmd")-$(run_bash_gate 'grep "/aws/rds" deploy/db/README.md 2>/dev/null')-$(run_bash_gate 'git push origin feat/x && gh api -X PATCH repos/acme/app/issues/5 -f body=ok')-$(run_bash_gate 'git push 2>&1 --force origin feat/x')-$(run_bash_gate 'gh pr edit 42 -R acme/app -b "a;b" --add-reviewer someone')-$(run_bash_gate 'gh api repos/acme/app/issues/5/comments -f.body=x')-$(run_bash_gate '(terraform apply)')-$(run_bash_gate "$sh_hd_cmd")-$(run_bash_gate './scripts/deploy.sh prod')-$(run_bash_gate 'make deploy')" \
  "passthrough-passthrough-passthrough-deny-deny-deny-deny-deny-deny-deny"

# サブセッション（claude_code_mcp_seed）の未承認操作は窓口 send_message 案内付き deny を返し、ボードスナップショットの項目 ID 指定でも grant→allow が通る
TP_WORKER="$WORK/worker-sub.jsonl"
printf '{"type":"user","uuid":"u-w-1","timestamp":"%s","origin":{"kind":"task-notification"},"clientPlatform":"claude_code_mcp_seed","message":{"role":"user","content":"worker task"}}\n' "$NOW_ISO" >"$TP_WORKER"
w_deny_raw="$(python3 -B "$YT" hook stop-gate <<<"$(jq -nc --arg cwd "$WORK/repo" --arg tp "$TP_WORKER" '{tool_name:"Bash",cwd:$cwd,transcript_path:$tp,tool_input:{command:"terraform apply"}}')")"
mkdir -p "$WORK/snap-board/items"
cat >"$WORK/snap-board/items/chat-tf-apply.json" <<'EOF'
{"id":"chat-tf-apply","choices":["apply する","見送る"],"choiceBindings":{"apply する":{"action":"deploy","target":"acme/app"}},"reply":"apply する","replyId":"r_snap_1","repliedAt":"2026-12-15T01:00:00Z"}
EOF
python3 -B "$YT" board pending --board "$WORK/snap-board" >/dev/null
rm -f "$WORK/snap-board/items/chat-tf-apply.json"
python3 -B "$YT" approval grant --action deploy --target "acme/app" --from-board "chat-tf-apply" >/dev/null
snap_allow_dec="$(run_bash_gate "terraform apply")"
check "サブセッション未承認操作は窓口 send_message 案内付き deny になり、スナップショット項目 ID からの grant で一発 allow になる" \
  "$(jq -r '[.hookSpecificOutput.permissionDecision, (.hookSpecificOutput.permissionDecisionReason | contains("send_message"))] | join("|")' <<<"$w_deny_raw")|${snap_allow_dec}" \
  "deny|true|allow"

# 14. Codex ペアレビュー指摘の回帰テスト:
# - id 無し書き出しファイルとスナップショット項目 ID の二重発行拒否
# - external_post の投稿文面・操作種別（comment vs close/approve/delete）束縛
# - cd <dir> ; の単一エンベロープ除外、kubectl get pod apply 非誤爆、引用リダイレクト内 $()・bash ./deploy.sh・深い入れ子の deny
# - --chat-approved の CLAUDE_TRANSCRIPT_PATH 固定・peer 割り込み後の無効化・別対象相乗り拒否
mkdir -p "$WORK/replay-parity/items"
cat >"$WORK/replay-parity/items/pr-acme-app-91.json" <<'EOF'
{"doc_id":"pr-acme-app-91","data":{"url":"https://github.com/acme/app/pull/91","ask":"レビューコメントを投稿してよいか","detail":"おすすめ: 投稿する\n根拠: `a.py:1`\n読んだもの: https://github.com/acme/app/pull/91\n\n確認しました。問題ありません。","choices":["投稿する","やらない"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#91"}},"reply":"投稿する","replyId":"r_par_91","repliedAt":"2026-12-15T02:00:00Z"}}
EOF
python3 -B "$YT" board pending --board "$WORK/replay-parity" >/dev/null
python3 -B "$YT" approval grant --action external_post --target "acme/app#91" --from-board "$WORK/replay-parity/items/pr-acme-app-91.json" >/dev/null
dup_snap_rc="$(run_rc python3 -B "$YT" approval grant --action external_post --target "acme/app#91" --from-board "pr-acme-app-91")"
d_wrong_close="$(run_bash_gate "gh pr close 91 -R acme/app")"
d_wrong_approve="$(run_bash_gate "gh pr review 91 -R acme/app --approve")"
d_wrong_body="$(run_bash_gate 'gh pr comment 91 -R acme/app -b "承認されていない別文面"')"
d_meta_body="$(run_bash_gate 'gh pr comment 91 -R acme/app -b "根拠: `a.py:1`"')"
d_redir_piggy="$(run_bash_gate "> \"$WORK/clobber\" ; gh pr comment 91 -R acme/app -b '確認しました。問題ありません。'")"
d_bg_amp="$(run_bash_gate "gh pr comment 91 -R acme/app -b '確認しました。問題ありません。' &")"
d_semi_cd="$(run_bash_gate "cd \"$WORK/repo\" ; gh pr comment 91 -R acme/app -b '確認しました。問題ありません。'")"
d_right_body="$(run_bash_gate "cd \"$WORK/repo\" && gh pr comment 91 -R acme/app -b '確認しました。問題ありません。'")"
check "dataラップ項目のリプレイ防止・close/approve/別文面/根拠欄流用/リダイレクト・&・セミコロン抱き合わせ拒否・承認文面一致の単発 allow" \
  "${dup_snap_rc}|${d_wrong_close}|${d_wrong_approve}|${d_wrong_body}|${d_meta_body}|${d_redir_piggy}|${d_bg_amp}|${d_semi_cd}|${d_right_body}" \
  "1|deny|deny|deny|deny|deny|deny|deny|allow"

check "kubectl get pod apply は誤爆せず passthrough し、if/then 分岐内・引用リダイレクト内\$()・bash ./deploy.sh・5段超ネストはすべて deny する" \
  "$(run_bash_gate 'kubectl get pod apply -n default')|$(run_bash_gate 'if true; then gh pr merge 42 -R acme/app --squash; fi')|$(run_bash_gate 'echo hi >"$(gh pr merge 42 -R acme/app --squash)"')|$(run_bash_gate 'bash ./scripts/deploy.sh')|$(run_bash_gate 'echo $(echo $(echo $(echo $(echo $(echo x)))))')" \
  "passthrough|deny|deny|deny|deny"

TP_PEER="$WORK/peer-after-human.jsonl"
printf '{"type":"user","uuid":"u-hp-1","timestamp":"%s","origin":{"kind":"human"},"message":{"role":"user","content":"apply して"}}\n' "$NOW_ISO" >"$TP_PEER"
rc_sub_tp="$(CLAUDE_TRANSCRIPT_PATH="$TP_WORKER" run_rc python3 -B "$YT" approval grant --action deploy --target "$WORK/repo" --chat-approved --source "sub tp")"
rc_first_chat="$(CLAUDE_TRANSCRIPT_PATH="$TP_PEER" run_rc python3 -B "$YT" approval grant --action deploy --target "$WORK/repo" --chat-approved --source "apply ok")"
d_approved_bash_deploy="$(run_bash_gate 'bash ./scripts/deploy.sh')"
rc_second_unrelated="$(CLAUDE_TRANSCRIPT_PATH="$TP_PEER" run_rc python3 -B "$YT" approval grant --action external_post --target "acme/app#42" --chat-approved --source "piggyback")"
printf '{"type":"user","uuid":"u-peer-2","timestamp":"%s","origin":{"kind":"peer"},"message":{"role":"user","content":"worker finished"}}\n' "$NOW_ISO" >>"$TP_PEER"
rc_after_peer="$(CLAUDE_TRANSCRIPT_PATH="$TP_PEER" run_rc python3 -B "$YT" approval grant --action deploy --target "acme/app" --chat-approved --source "stale human")"
check "--chat-approved の子セッション拒否・bash ./scripts/deploy.sh 単発 allow・同一発言別操作相乗り拒否・peer 後の流用拒否" \
  "${rc_sub_tp}|${rc_first_chat}|${d_approved_bash_deploy}|${rc_second_unrelated}|${rc_after_peer}" \
  "1|0|allow|1|1"

# 15. Codex Round 3 指摘の回帰テスト:
# - ask に「承認」を含んでもコメント投稿選択では approve 昇格しない
# - close 承認でも未承認コメント付き close (-c) は deny し、コメント無し close は allow
# - gh issue create の --body → --title 逆順でも allow
# - bash <<< here-string 経由の停止操作は deny
# - 旧版 boardScoped レコード（postPolicy/trustedOrigin 無し）は未予約のまま deny、旧版 doc_id 基準 minted-replies.log もリプレイ拒否
cat >"$WORK/replay-parity/items/pr-acme-app-92.json" <<'EOF'
{"doc_id":"pr-acme-app-92","data":{"url":"https://github.com/acme/app/pull/92","title":"新規Issue件名","ask":"コメントの投稿を承認しますか？","detail":"おすすめ: 投稿する\n根拠: `a.py:2`\n\n承認済みコメント本文です。","choices":["投稿する","見送る"],"choiceBindings":{"投稿する":{"action":"external_post","target":"acme/app#92"}},"reply":"投稿する","replyId":"r_92","repliedAt":"2026-12-15T03:00:00Z"}}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app#92" --from-board "$WORK/replay-parity/items/pr-acme-app-92.json" >/dev/null
d_r3_approve_leak="$(run_bash_gate 'gh pr review 92 -R acme/app --approve')"
d_r3_reqchg_leak="$(run_bash_gate 'gh pr review 92 -R acme/app --request-changes -b "承認済みコメント本文です。"')"
d_r3_comment_ok="$(run_bash_gate 'gh pr comment 92 -R acme/app -b "承認済みコメント本文です。"')"

cat >"$WORK/replay-parity/items/issue-close-93.json" <<'EOF'
{"url":"https://github.com/acme/app/issues/93","ask":"この Issue をクローズしますか？","detail":"おすすめ: クローズする\n根拠: 対応完了","choices":["クローズする","残す"],"choiceBindings":{"クローズする":{"action":"external_post","target":"acme/app#93"}},"reply":"クローズする","replyId":"r_93","repliedAt":"2026-12-15T03:01:00Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app#93" --from-board "$WORK/replay-parity/items/issue-close-93.json" >/dev/null
d_r3_close_sneak="$(run_bash_gate 'gh issue close 93 -R acme/app -c "未承認の追伸コメント"')"
d_r3_close_attached="$(run_bash_gate 'gh issue close 93 -R acme/app -c未承認密着')"
d_r3_close_ok="$(run_bash_gate 'gh issue close 93 -R acme/app')"

cat >"$WORK/replay-parity/items/chat-issue-create.json" <<'EOF'
{"url":"https://github.com/acme/app","title":"承認済み件名","ask":"Issue を起票しますか？","detail":"おすすめ: 起票する\n根拠: 再現確認済み\n\n承認済み起票本文です。","choices":["起票する","やめる"],"choiceBindings":{"起票する":{"action":"external_post","target":"acme/app"}},"reply":"起票する","replyId":"r_94","repliedAt":"2026-12-15T03:02:00Z"}
EOF
python3 -B "$YT" approval grant --action external_post --target "acme/app" --from-board "$WORK/replay-parity/items/chat-issue-create.json" >/dev/null
d_r3_rev_args="$(run_bash_gate 'gh issue create -R acme/app --body "承認済み起票本文です。" --title "承認済み件名"')"
d_r3_herestr="$(run_bash_gate 'bash <<< "kubectl apply -f k8s.yaml"')"

now_epoch="$(python3 -c 'import time; print(time.time() + 10)')"
cat >"$YOUR_TURN_APPROVAL_DIR/legacy_untrusted_post.json" <<EOF
{"id":"legacy_untrusted_post","action":"external_post","state":"AVAILABLE","rawTarget":"acme/app#95","normalizedTargets":["acme/app#95"],"source":"board:chat-tf-apply@2026-12-15T01:00:00Z","boardScoped":true,"createdAt":${now_epoch},"expiresAt":4102444800}
EOF
d_r3_legacy_post="$(run_bash_gate 'gh pr comment 95 -R acme/app -b "何でも通る旧トークン確認"')"
legacy_state="$(jq -r '.state' "$YOUR_TURN_APPROVAL_DIR/legacy_untrusted_post.json")"
rm -f "$YOUR_TURN_APPROVAL_DIR/legacy_untrusted_post.json"

legacy_doc_hash="$(python3 -c 'import hashlib; print(hashlib.sha256(b"pr-acme-app-96\x002026-12-15T03:05:00Z").hexdigest()[:24])')"
printf 'pr-acme-app-96@2026-12-15T03:05:00Z#%s\n' "$legacy_doc_hash" >>"$YOUR_TURN_APPROVAL_DIR/minted-replies.log"
cat >"$WORK/replay-parity/items/pr-acme-app-96.json" <<'EOF'
{"doc_id":"pr-acme-app-96","data":{"url":"https://github.com/acme/app/pull/96","ask":"確認","detail":"おすすめ: 投稿\n根拠: x\n\nhi","choices":["投稿","やめ"],"choiceBindings":{"投稿":{"action":"external_post","target":"acme/app#96"}},"reply":"投稿","replyId":"r_96","repliedAt":"2026-12-15T03:05:00Z"}}
EOF
rc_r3_legacy_replay="$(run_rc python3 -B "$YT" approval grant --action external_post --target "acme/app#96" --from-board "$WORK/replay-parity/items/pr-acme-app-96.json")"

check "Round3/4回帰: ask承認語/request-changes誤昇格防止・closeコメント(-c/-c密着)検証・--body/--title逆順allow・bash<<<検知・旧トークン未予約deny・旧リプレイ互換" \
  "${d_r3_approve_leak}|${d_r3_reqchg_leak}|${d_r3_comment_ok}|${d_r3_close_sneak}|${d_r3_close_attached}|${d_r3_close_ok}|${d_r3_rev_args}|${d_r3_herestr}|${d_r3_legacy_post}|${legacy_state}|${rc_r3_legacy_replay}" \
  "deny|deny|allow|deny|deny|allow|allow|deny|deny|AVAILABLE|1"

exit "$FAILED"
