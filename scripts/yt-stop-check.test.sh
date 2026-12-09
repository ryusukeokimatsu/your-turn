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

jq -nc --arg cw "$WORK/repo" '{session_id:"s-echo", tool_name:"Bash", cwd:$cw, tool_input:{command:"echo \"git commit -m fake\""}}' |
  python3 -B "$YT" hook stop-gate-post >/dev/null
res_echo="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s-echo", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "未 push コミット存在下でも echo 内の文字列 git commit は記録しない" "${res_echo:-allow}" "allow"

jq -nc --arg cw "$WORK/repo" '{session_id:"s-dry", tool_name:"Bash", cwd:$cw, tool_input:{command:"git commit --dry-run -m test"}}' |
  python3 -B "$YT" hook stop-gate-post >/dev/null
res_dry="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s-dry", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "未 push コミット存在下でも git commit --dry-run は記録しない" "${res_dry:-allow}" "allow"

# 空行を含む複数行（git status\n\ngit commit）と --status / -m "--dry-run" 検出 + 別ブランチ切替後もコミット元ブランチを追跡（main 側は push 済み 0 件）
git -C "$WORK/repo" push -q origin main
git -C "$WORK/repo" checkout -q -b feat/x
git -C "$WORK/repo" push -q -u origin feat/x
printf 'feat-change\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -a --status -m "--dry-run"
jq -nc --arg cw "$WORK/repo" '{session_id:"s-multi", tool_name:"Bash", cwd:$cw, tool_input:{command:"git status\n\ngit commit --status -m \"--dry-run\" && git checkout main"}}' |
  python3 -B "$YT" hook stop-gate-post >/dev/null
git -C "$WORK/repo" checkout -q main
res_branch_sw="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s-multi", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "空行含む複数行・--status・-m \"--dry-run\" と別ブランチ切替後の未 push 検出" "$res_branch_sw" "block"
git -C "$WORK/repo" push -q origin feat/x
res_after_feat_push="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s-multi", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "コミット元ブランチ feat/x の push 後は main 在席のまま allow する" "${res_after_feat_push:-allow}" "allow"

# 本番ルート s1: 未 push コミットを作る + PostToolUse 記録
printf 'change1\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "unpushed 1"
jq -nc --arg cw "$WORK/repo" '{session_id:"s1", tool_name:"Bash", cwd:$cw, tool_input:{command:"git commit -am \"unpushed 1\""}}' |
  python3 -B "$YT" hook stop-gate-post >/dev/null
jq -nc --arg cw "$WORK/local-only" '{session_id:"s1", tool_name:"Bash", cwd:$cw, tool_input:{command:"git commit -am \"loc\""}}' |
  python3 -B "$YT" hook stop-gate-post >/dev/null

res_block="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s1", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "上流追跡付きリポの未 push コミットがあれば block する" "$res_block" "block"

res_asked="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s1", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "同じ状態の 2 回目 Stop はループ防止のため allow する" "${res_asked:-allow}" "allow"

# 新しいコミットが増えたら再度 block し、stop_hook_active:true なら必ず allow する
printf 'change2\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "unpushed 2"
res_active="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s1", stop_hook_active:true, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "stop_hook_active=true のときは必ず allow する" "${res_active:-allow}" "allow"

res_reblock="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s1", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "追加コミットで HEAD が進んだら再び block する" "$res_reblock" "block"

# push 完了後は allow
git -C "$WORK/repo" push -q origin main
res_pushed="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s1", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "push 後は上流なしローカル専用リポがあっても allow する" "${res_pushed:-allow}" "allow"

# M4: -o --dry-run / --long --dry-run は非記録、-am "--dry-run" は記録、別 worktree ブランチを混同しない
git -C "$WORK/repo" push -q origin main
printf 'm4a\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "unpushed-o-check"
jq -nc --arg cw "$WORK/repo" '{session_id:"s-o", tool_name:"Bash", cwd:$cw, tool_input:{command:"git commit -o a.txt --dry-run; git commit --long --dry-run"}}' |
  python3 -B "$YT" hook stop-gate-post >/dev/null
res_o_dry="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s-o", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "M4: git commit -o --dry-run / --long --dry-run は非コミット扱い" "${res_o_dry:-allow}" "allow"

jq -nc --arg cw "$WORK/repo" '{session_id:"s-am", tool_name:"Bash", cwd:$cw, tool_input:{command:"git commit -am \"--dry-run\""}}' |
  python3 -B "$YT" hook stop-gate-post >/dev/null
res_am_drymsg="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s-am", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "M4: 連結短オプション -am \"--dry-run\" の引数を --dry-run と誤認せず記録・block する" "$res_am_drymsg" "block"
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
jq -nc --arg cw "$WORK/repo" '{session_id:"s-wt", tool_name:"Bash", cwd:$cw, tool_input:{command:"git commit -am \"main commit\""}}' |
  python3 -B "$YT" hook stop-gate-post >/dev/null
git -C "$WORK/repo" push -q origin main
res_wt_iso="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s-wt", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "M4: 別 worktree の未 push コミットは現 worktree の HEAD 追跡に含めない" "${res_wt_iso:-allow}" "allow"

# R5: -u --dry-run / --long 単独は非記録 + checkout 後でも %gd(unix reflog 時刻)で古い main に惑わされず block する
jq -nc --arg cw "$WORK/repo" '{session_id:"s-u-dry", tool_name:"Bash", cwd:$cw, tool_input:{command:"git commit -u --dry-run; git commit --long"}}' |
  python3 -B "$YT" hook stop-gate-post >/dev/null
res_u_dry="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s-u-dry", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "R5: git commit -u --dry-run と --long 単独は非記録で allow する" "${res_u_dry:-allow}" "allow"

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
jq -nc --arg cw "$WORK/repo" '{session_id:"s-reflog-gd", tool_name:"Bash", cwd:$cw, tool_input:{command:"git commit -am \"feat\" && git checkout old-main"}}' |
  python3 -B "$YT" hook stop-gate-post >/dev/null
res_old_co="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s-reflog-gd", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "R5: feat コミット直後に2020年の古い別ブランチへ checkout してから Post フックが走っても未 push を block する" "$res_old_co" "block"

git -C "$WORK/repo" checkout -q main
printf 'fail-chain\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "commit before failed cmd"
jq -nc --arg cw "$WORK/repo" '{session_id:"s-fail-post", tool_name:"Bash", cwd:$cw, tool_input:{command:"git commit -am \"commit before failed cmd\" && false"}}' |
  python3 -B "$YT" hook stop-gate-failure >/dev/null
res_fail_post="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s-fail-post", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "PostToolUseFailure 経由の git commit && false でも未 push コミットを検出し block する" "$res_fail_post" "block"
git -C "$WORK/repo" reflog expire --expire=now --all
jq -nc --arg cw "$WORK/repo" '{session_id:"s-fail-never", tool_name:"Bash", cwd:$cw, tool_input:{command:"false && git commit -am \"never committed\""}}' |
  python3 -B "$YT" hook stop-gate-failure >/dev/null
res_fail_never="$(jq -nc --arg cw "$WORK/repo" '{session_id:"s-fail-never", stop_hook_active:false, cwd:$cw}' | python3 -B "$YT" hook stop-check | jq -r '.decision // "allow"')"
check "PostToolUseFailure で git commit 未実行（直近 reflog 無し）なら既存未 push があっても誤記録しない" "${res_fail_never:-allow}" "allow"
git -C "$WORK/repo" push -q origin main

exit "$FAILED"
