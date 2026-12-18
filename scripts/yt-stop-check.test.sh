#!/bin/bash
# yt hook stop-check のテスト（セッション内コミットの未 push 検出、無限ループ防止、非追跡/非git無視）。
#   bash scripts/yt-stop-check.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export STOP_LOG_FILE="$WORK/stop-log.jsonl"  # フックが止めた記録を実際の置き場へ書かない

export YOUR_TURN_STATE_DIR="$WORK/state"
export YOUR_TURN_CONFIG_DIR="$WORK/cfg"
mkdir -p "$WORK/state" "$WORK/cfg"
printf '{"boardUrl":"https://claude.ai/code/artifact/test"}\n' >"$WORK/cfg/config.json"

FAILED=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

run_stop_hook() {
  local sub="$1" sid="$2" cwd="$3" cmd="$4"
  local payload rc=0
  payload="$(jq -nc --arg s "$sid" --arg cw "$cwd" --arg c "$cmd" '{session_id:$s, tool_name:"Bash", cwd:$cw, tool_input:{command:$c}}')" || {
    printf 'FAIL 前段入力生成 (%s %s)\n' "$sub" "$sid"
    FAILED=1
    return 0
  }
  python3 -B "$YT" hook "$sub" <<<"$payload" >/dev/null || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'FAIL 前段フック異常終了 (%s %s): exit %s\n' "$sub" "$sid" "$rc"
    FAILED=1
  fi
}

run_stop_check() {
  local sid="$1" active="$2" cwd="$3"
  local payload out rc=0 d
  payload="$(jq -nc --arg s "$sid" --argjson a "$active" --arg cw "$cwd" '{session_id:$s, stop_hook_active:$a, cwd:$cw}')" || { echo "bad-input"; return 0; }
  out="$(python3 -B "$YT" hook stop-check <<<"$payload")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "exit:$rc"
    return 0
  fi
  if [ -z "$out" ]; then
    echo "allow"
    return 0
  fi
  if ! jq -se 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1 <<<"$out"; then
    echo "bad-json:$out"
    return 0
  fi
  if ! d="$(jq -r '.decision // "allow"' 2>/dev/null <<<"$out")"; then
    echo "bad-json:$out"
    return 0
  fi
  echo "${d:-allow}"
}

git init --bare -q --template="" "$WORK/remote.git"
git clone -q "$WORK/remote.git" "$WORK/repo"
git -C "$WORK/repo" config user.name "Test"
git -C "$WORK/repo" config user.email "test@example.com"
git -C "$WORK/repo" config commit.gpgsign false
printf 'init\n' >"$WORK/repo/a.txt"
git -C "$WORK/repo" add a.txt && git -C "$WORK/repo" commit -q -m "init"
git -C "$WORK/repo" branch -M main
git -C "$WORK/repo" push -q -u origin main

# 上流なしローカル専用リポ
mkdir -p "$WORK/local-only"
git -C "$WORK/local-only" init -q --template=""
git -C "$WORK/local-only" config user.name "Test"
git -C "$WORK/local-only" config user.email "test@example.com"
git -C "$WORK/local-only" config commit.gpgsign false
printf 'loc\n' >"$WORK/local-only/x.txt"
git -C "$WORK/local-only" add x.txt && git -C "$WORK/local-only" commit -q -m "loc"

# 先に未 push コミットがある状態でも echo / git commit --dry-run では監視登録されないことを検証
printf 'pre\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "pre unpushed"

run_stop_hook post-bash "s-echo" "$WORK/repo" 'echo "git commit -m fake"'
check "未 push コミット存在下でも echo 内の文字列 git commit は記録しない" "$(run_stop_check "s-echo" false "$WORK/repo")" "allow"

run_stop_hook post-bash "s-dry" "$WORK/repo" 'git commit --dry-run -m test'
check "未 push コミット存在下でも git commit --dry-run は記録しない" "$(run_stop_check "s-dry" false "$WORK/repo")" "allow"

# 空行を含む複数行（git status\n\ngit commit）と --status / -m "--dry-run" 検出 + 別ブランチ切替後もコミット元ブランチを追跡（main 側は push 済み 0 件）
git -C "$WORK/repo" push -q origin main
git -C "$WORK/repo" checkout -q -b feat/x
git -C "$WORK/repo" push -q -u origin feat/x
printf 'feat-change\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -a --status -m "--dry-run"
run_stop_hook post-bash "s-multi" "$WORK/repo" $'git status\n\ngit commit --status -m "--dry-run" && git checkout main'
git -C "$WORK/repo" checkout -q main
check "空行含む複数行・--status・-m \"--dry-run\" と別ブランチ切替後の未 push 検出" "$(run_stop_check "s-multi" false "$WORK/repo")" "block"
git -C "$WORK/repo" push -q origin feat/x
check "コミット元ブランチ feat/x の push 後は main 在席のまま allow する" "$(run_stop_check "s-multi" false "$WORK/repo")" "allow"

# 本番ルート s1: 未 push コミットを作る + PostToolUse 記録
printf 'change1\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "unpushed 1"
run_stop_hook post-bash "s1" "$WORK/repo" 'git commit -am "unpushed 1"'
run_stop_hook post-bash "s1" "$WORK/local-only" 'git commit -am "loc"'

check "上流追跡付きリポの未 push コミットがあれば block する" "$(run_stop_check "s1" false "$WORK/repo")" "block"

check "同じ状態の 2 回目 Stop はループ防止のため allow する" "$(run_stop_check "s1" false "$WORK/repo")" "allow"

# 新しいコミットが増えたら再度 block し、stop_hook_active:true なら必ず allow する
printf 'change2\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "unpushed 2"
check "stop_hook_active=true のときは必ず allow する" "$(run_stop_check "s1" true "$WORK/repo")" "allow"

check "追加コミットで HEAD が進んだら再び block する" "$(run_stop_check "s1" false "$WORK/repo")" "block"

# push 完了後は allow
git -C "$WORK/repo" push -q origin main
check "push 後は上流なしローカル専用リポがあっても allow する" "$(run_stop_check "s1" false "$WORK/repo")" "allow"

# M4: -o --dry-run / --long --dry-run は非記録、-am "--dry-run" は記録、別 worktree ブランチを混同しない
git -C "$WORK/repo" push -q origin main
printf 'm4a\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "unpushed-o-check"
run_stop_hook post-bash "s-o" "$WORK/repo" 'git commit -o a.txt --dry-run; git commit --long --dry-run'
check "M4: git commit -o --dry-run / --long --dry-run は非コミット扱い" "$(run_stop_check "s-o" false "$WORK/repo")" "allow"

run_stop_hook post-bash "s-am" "$WORK/repo" 'git commit -am "--dry-run"'
check "M4: 連結短オプション -am \"--dry-run\" の引数を --dry-run と誤認せず記録・block する" "$(run_stop_check "s-am" false "$WORK/repo")" "block"
git -C "$WORK/repo" push -q origin main

# 別 worktree に未 push コミットがあっても現 worktree (HEAD) のみにスコープする
git -C "$WORK/repo" worktree add -q -b wt-branch "$WORK/wt-other" HEAD
git -C "$WORK/wt-other" config commit.gpgsign false
printf 'wt1\n' >>"$WORK/wt-other/a.txt"
git -C "$WORK/wt-other" commit -q -am "wt unpushed"
git -C "$WORK/wt-other" push -q -u origin wt-branch
printf 'wt2\n' >>"$WORK/wt-other/a.txt"
git -C "$WORK/wt-other" commit -q -am "wt unpushed 2"

printf 'm4b\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "main commit"
run_stop_hook post-bash "s-wt" "$WORK/repo" 'git commit -am "main commit"'
git -C "$WORK/repo" push -q origin main
check "M4: 別 worktree の未 push コミットは現 worktree の HEAD 追跡に含めない" "$(run_stop_check "s-wt" false "$WORK/repo")" "allow"

# R5: -u --dry-run / --long 単独は非記録 + checkout 後でも %gd(unix reflog 時刻)で古い main に惑わされず block する
run_stop_hook post-bash "s-u-dry" "$WORK/repo" 'git commit -u --dry-run; git commit --long'
check "R5: git commit -u --dry-run と --long 単独は非記録で allow する" "$(run_stop_check "s-u-dry" false "$WORK/repo")" "allow"

git -C "$WORK/repo" checkout -q --orphan old-main
git -C "$WORK/repo" rm -rfq . >/dev/null 2>&1 || true
printf 'old\n' >"$WORK/repo/old.txt"
git -C "$WORK/repo" add old.txt
GIT_AUTHOR_DATE="2020-01-01T00:00:00Z" GIT_COMMITTER_DATE="2020-01-01T00:00:00Z" git -C "$WORK/repo" commit -q -m "ancient main"
git -C "$WORK/repo" checkout -q main
git -C "$WORK/repo" checkout -q -b feat/old-main-check
git -C "$WORK/repo" push -q -u origin feat/old-main-check
printf 'feat-old-check\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "feat commit before checkout old-main"
git -C "$WORK/repo" checkout -q old-main
run_stop_hook post-bash "s-reflog-gd" "$WORK/repo" 'git commit -am "feat" && git checkout old-main'
check "R5: feat コミット直後に2020年の古い別ブランチへ checkout してから Post フックが走っても未 push を block する" "$(run_stop_check "s-reflog-gd" false "$WORK/repo")" "block"

git -C "$WORK/repo" checkout -q main
printf 'fail-chain\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "commit before failed cmd"
run_stop_hook post-bash-failure "s-fail-post" "$WORK/repo" 'git commit -am "commit before failed cmd" && false'
check "PostToolUseFailure 経由の git commit && false でも未 push コミットを検出し block する" "$(run_stop_check "s-fail-post" false "$WORK/repo")" "block"
git -C "$WORK/repo" reflog expire --expire=now --all
run_stop_hook post-bash-failure "s-fail-never" "$WORK/repo" 'false && git commit -am "never committed"'
check "PostToolUseFailure で git commit 未実行（直近 reflog 無し）なら既存未 push があっても誤記録しない" "$(run_stop_check "s-fail-never" false "$WORK/repo")" "allow"
git -C "$WORK/repo" push -q origin main

# v5.0.2: upstream (@{u}) 未設定の新規ブランチでも、remote があるリポなら初回未 push コミットを検出し block する
git -C "$WORK/repo" checkout -q -b feat/first-push-missing
printf 'first-branch\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "first commit on new branch"
run_stop_hook post-bash "s-new-branch" "$WORK/repo" 'git commit -am "first commit on new branch"'
check "v5.0.2: upstream 未設定の新規ブランチの初回 push 忘れも block する" "$(run_stop_check "s-new-branch" false "$WORK/repo")" "block"
git -C "$WORK/repo" push -q -u origin feat/first-push-missing
check "v5.0.2: 新規ブランチの初回 push 完了後は allow する" "$(run_stop_check "s-new-branch" false "$WORK/repo")" "allow"

exit "$FAILED"
