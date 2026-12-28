#!/bin/bash
# yt hook stop-check のテスト（Stop 単独・transcript_path 増分走査による未 push 検出、無限ループ防止、subagents 対応）。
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
mkdir -p "$WORK/state" "$WORK/cfg" "$WORK/transcripts"
printf '{"boardUrl":"https://claude.ai/code/artifact/test"}\n' >"$WORK/cfg/config.json"

FAILED=0
TOOL_SEQ=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

transcript_for() {
  printf '%s/transcripts/%s.jsonl' "$WORK" "$1"
}

record_bash_turn() {
  local mode="$1" sid="$2" cwd="$3" cmd="$4" target_tp="${5:-}"
  local tp is_err="false" ts tid
  tp="${target_tp:-$(transcript_for "$sid")}"
  mkdir -p "$(dirname "$tp")"
  if [ "$mode" = "failure" ]; then
    is_err="true"
  fi
  TOOL_SEQ=$((TOOL_SEQ + 1))
  tid="toolu_sc_${TOOL_SEQ}"
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  jq -nc --arg cw "$cwd" --arg t "$ts" --arg id "$tid" --arg c "$cmd" \
    '{type:"assistant",timestamp:$t,cwd:$cw,message:{role:"assistant",content:[{type:"tool_use",id:$id,name:"Bash",input:{command:$c}}]}}' >>"$tp"
  jq -nc --arg cw "$cwd" --arg t "$ts" --arg id "$tid" --argjson err "$is_err" \
    '{type:"user",timestamp:$t,cwd:$cw,message:{role:"user",content:[{type:"tool_result",tool_use_id:$id,is_error:$err,content:"done"}]}}' >>"$tp"
}

run_stop_check() {
  local sid="$1" active="$2" cwd="$3"
  local tp payload out rc=0 d
  tp="$(transcript_for "$sid")"
  payload="$(jq -nc --arg s "$sid" --argjson a "$active" --arg cw "$cwd" --arg tp "$tp" '{session_id:$s, stop_hook_active:$a, cwd:$cw, transcript_path:$tp}')" || { echo "bad-input"; return 0; }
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

# post-bash / post-bash-failure が廃止されていることを確認
post_rc=0
post_fail_rc=0
python3 -B "$YT" hook post-bash </dev/null >/dev/null 2>&1 || post_rc=$?
python3 -B "$YT" hook post-bash-failure </dev/null >/dev/null 2>&1 || post_fail_rc=$?
check "廃止された post-bash / post-bash-failure フックは非ゼロ終了する" "$([ "$post_rc" -ne 0 ] && [ "$post_fail_rc" -ne 0 ] && echo ok || echo ng)" "ok"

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

record_bash_turn ok "s-echo" "$WORK/repo" 'echo "git commit -m fake"'
check "未 push コミット存在下でも echo 内の文字列 git commit は記録しない" "$(run_stop_check "s-echo" false "$WORK/repo")" "allow"

record_bash_turn ok "s-dry" "$WORK/repo" 'git commit --dry-run -m test'
check "未 push コミット存在下でも git commit --dry-run は記録しない" "$(run_stop_check "s-dry" false "$WORK/repo")" "allow"

# 空行を含む複数行（git status\n\ngit commit）と --status / -m "--dry-run" 検出 + 別ブランチ切替後もコミット元ブランチを追跡（main 側は push 済み 0 件）
git -C "$WORK/repo" push -q origin main
git -C "$WORK/repo" checkout -q -b feat/x
git -C "$WORK/repo" push -q -u origin feat/x
printf 'feat-change\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -a --status -m "--dry-run"
record_bash_turn ok "s-multi" "$WORK/repo" $'git status\n\ngit commit --status -m "--dry-run" && git checkout main'
git -C "$WORK/repo" checkout -q main
check "空行含む複数行・--status・-m \"--dry-run\" と別ブランチ切替後の未 push 検出" "$(run_stop_check "s-multi" false "$WORK/repo")" "block"
git -C "$WORK/repo" push -q origin feat/x
check "コミット元ブランチ feat/x の push 後は main 在席のまま allow する" "$(run_stop_check "s-multi" false "$WORK/repo")" "allow"

# 本番ルート s1: 未 push コミットを作る + Stop 増分記録
printf 'change1\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "unpushed 1"
record_bash_turn ok "s1" "$WORK/repo" 'git commit -am "unpushed 1"'
record_bash_turn ok "s1" "$WORK/local-only" 'git commit -am "loc"'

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

# 増分走査 + subagents/*.jsonl でコミットされた新ブランチも検知できることを検証
git -C "$WORK/repo" checkout -q -b feat/subagent-commit
printf 'sub-change\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "subagent commit"
record_bash_turn ok "s1" "$WORK/repo" 'git commit -am "subagent commit"' "$WORK/transcripts/s1/subagents/agent-1.jsonl"
git -C "$WORK/repo" checkout -q main
check "subagents/*.jsonl 内のコミットも増分走査で検知し block する" "$(run_stop_check "s1" false "$WORK/repo")" "block"
git -C "$WORK/repo" push -q -u origin feat/subagent-commit
check "subagent ブランチ push 後は allow する" "$(run_stop_check "s1" false "$WORK/repo")" "allow"

# M4: -o --dry-run / --long --dry-run は非記録、-am "--dry-run" は記録、別 worktree ブランチを混同しない
printf 'm4a\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "unpushed-o-check"
record_bash_turn ok "s-o" "$WORK/repo" 'git commit -o a.txt --dry-run; git commit --long --dry-run'
check "M4: git commit -o --dry-run / --long --dry-run は非コミット扱い" "$(run_stop_check "s-o" false "$WORK/repo")" "allow"

record_bash_turn ok "s-am" "$WORK/repo" 'git commit -am "--dry-run"'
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
record_bash_turn ok "s-wt" "$WORK/repo" 'git commit -am "main commit"'
git -C "$WORK/repo" push -q origin main
check "M4: 別 worktree の未 push コミットは現 worktree の HEAD 追跡に含めない" "$(run_stop_check "s-wt" false "$WORK/repo")" "allow"

# R5: -u --dry-run / --long 単独は非記録 + checkout 後でも %gd(unix reflog 時刻)で古い main に惑わされず block する
record_bash_turn ok "s-u-dry" "$WORK/repo" 'git commit -u --dry-run; git commit --long'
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
record_bash_turn ok "s-reflog-gd" "$WORK/repo" 'git commit -am "feat" && git checkout old-main'
check "R5: feat コミット直後に2020年の古い別ブランチへ checkout してから Stop フックが走っても未 push を block する" "$(run_stop_check "s-reflog-gd" false "$WORK/repo")" "block"

git -C "$WORK/repo" checkout -q main
printf 'fail-chain\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "commit before failed cmd"
record_bash_turn failure "s-fail-post" "$WORK/repo" 'git commit -am "commit before failed cmd" && false'
check "tool_result is_error=true の git commit && false でも直近 reflog から未 push コミットを検出し block する" "$(run_stop_check "s-fail-post" false "$WORK/repo")" "block"
git -C "$WORK/repo" reflog expire --expire=now --all
record_bash_turn failure "s-fail-never" "$WORK/repo" 'false && git commit -am "never committed"'
check "tool_result is_error=true で git commit 未実行（直近 reflog 無し）なら既存未 push があっても誤記録しない" "$(run_stop_check "s-fail-never" false "$WORK/repo")" "allow"

# tool_result is_error=true の失敗時刻より後（例: 10 秒後）に別作業が同じ worktree でコミットしても、失敗呼び出しへ誤帰属しない
past_fail_ts="$(python3 -B -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(seconds=10)).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
tp_later="$(transcript_for "s-fail-later-ext")"
jq -nc --arg cw "$WORK/repo" --arg t "$past_fail_ts" \
  '{type:"assistant",timestamp:$t,cwd:$cw,message:{role:"assistant",content:[{type:"tool_use",id:"toolu_ext_1",name:"Bash",input:{command:"false && git commit -am \"never\""}}]}}' >>"$tp_later"
jq -nc --arg cw "$WORK/repo" --arg t "$past_fail_ts" \
  '{type:"user",timestamp:$t,cwd:$cw,message:{role:"user",content:[{type:"tool_result",tool_use_id:"toolu_ext_1",is_error:true,content:"failed"}]}}' >>"$tp_later"
printf 'external-work\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "external commit after failed bash"
check "失敗した false && git commit の完了時刻より後に別作業がコミットしても誤通知しない" "$(run_stop_check "s-fail-later-ext" false "$WORK/repo")" "allow"
git -C "$WORK/repo" push -q origin main

# upstream (@{u}) 未設定の新規ブランチでも、remote があるリポなら初回未 push コミットを検出し block する
git -C "$WORK/repo" checkout -q -b feat/first-push-missing
printf 'first-branch\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "first commit on new branch"
record_bash_turn ok "s-new-branch" "$WORK/repo" 'git commit -am "first commit on new branch"'
check "upstream 未設定の新規ブランチの初回 push 忘れも block する" "$(run_stop_check "s-new-branch" false "$WORK/repo")" "block"
git -C "$WORK/repo" push -q -u origin feat/first-push-missing
check "新規ブランチの初回 push 完了後は allow する" "$(run_stop_check "s-new-branch" false "$WORK/repo")" "allow"

# 7 日超経過したセッションを再開しても自セッションの .json / .lock を自己削除しない + ナノ秒・2桁小数秒 ISO 時刻の互換性
iso_compat="$(PYTHONPATH="$ROOT/scripts" python3 -B - <<'PY'
from yt.stop_check import _parse_iso_epoch
from yt.decisions import _parse_iso_utc
ok1 = _parse_iso_epoch("2026-12-19T15:00:01.12Z") is not None and _parse_iso_epoch("2026-12-19T15:00:01.123456789Z") is not None
ok2 = _parse_iso_utc("2026-12-19T15:00:01.12Z") is not None and _parse_iso_utc("2026-12-19T15:00:01.123456789Z") is not None
print("ok" if (ok1 and ok2) else "ng")
PY
)"
check "2桁・9桁小数秒の ISO8601 時刻を Python 3.9 互換でパースできる" "$iso_compat" "ok"

printf 'resume-7d\n' >>"$WORK/repo/a.txt"
git -C "$WORK/repo" commit -q -am "commit before 7d sleep"
record_bash_turn ok "s-resume-7d" "$WORK/repo" 'git commit -am "commit before 7d sleep"'
first_7d="$(run_stop_check "s-resume-7d" false "$WORK/repo")"
python3 -B - "$WORK/state/stop-check" <<'PY'
import os, sys, time
d = sys.argv[1]
old_t = time.time() - 8 * 86400
for fn in os.listdir(d):
    p = os.path.join(d, fn)
    os.utime(p, (old_t, old_t))
PY
second_7d="$(run_stop_check "s-resume-7d" false "$WORK/repo")"
check "7日超経過後に再開しても自セッション状態を自己削除せず他セッションのみ掃除し重複通知しない" "${first_7d}|${second_7d}" "block|allow"
git -C "$WORK/repo" push -q origin feat/first-push-missing

# --- 窓口が会話でだけ人に問いを出したターンを 1 回止める ---
HUB_ID="session_hubtest0001"
user_prompt() {  # user_prompt <sid> <文>
  jq -nc --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg c "$2" \
    '{type:"user",timestamp:$t,message:{role:"user",content:$c}}' >>"$(transcript_for "$1")"
}
board_write_turn() {  # board_write_turn <sid>
  TOOL_SEQ=$((TOOL_SEQ + 1))
  jq -nc --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg id "toolu_bw_${TOOL_SEQ}" \
    '{type:"assistant",timestamp:$t,message:{role:"assistant",content:[{type:"tool_use",id:$id,name:"Artifact",input:{action:"write_db",db_op:"batch"}}]}}' >>"$(transcript_for "$1")"
  jq -nc --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg id "toolu_bw_${TOOL_SEQ}" \
    '{type:"user",timestamp:$t,message:{role:"user",content:[{type:"tool_result",tool_use_id:$id,content:"ok"}]}}' >>"$(transcript_for "$1")"
}
run_hub_stop() {  # run_hub_stop <sid> <active> <最後の応答> → block / allow と理由の 1 行目
  local sid="$1" active="$2" last="$3" payload out
  payload="$(jq -nc --arg s "$sid" --argjson a "$active" --arg cw "$WORK" --arg tp "$(transcript_for "$sid")" --arg m "$last" \
    '{session_id:$s, stop_hook_active:$a, cwd:$cw, transcript_path:$tp, last_assistant_message:$m}')"
  out="$(python3 -B "$YT" hook stop-check <<<"$payload")" || { echo "exit:$?"; return 0; }
  [ -z "$out" ] && { echo "allow"; return 0; }
  jq -r '"\(.decision)|\(.reason | split("\n")[0])"' <<<"$out"
}
HUB_BLOCK="block|この応答は人への問いを含みますが、このターンでボードに書き込んでいません:"
Q_TEXT=$'調べたよ。\n\n- A 案: すぐ直す\n- B 案: 次の版で直す\n\nどっちで進める？✨'

python3 -B "$YT" board hub set "$HUB_ID" >/dev/null
user_prompt "s-hub" "窓口をお願い"
record_bash_turn success "s-hub" "$WORK" "python3 -B yt.py board hub set $HUB_ID"
check "窓口: 問いが無い応答は止めない" "$(run_hub_stop "s-hub" false "ボードを更新したよ。TODO 3 件。")" "allow"
check "窓口: 問いがあり、同じターンにボードへの書き込みが無ければ止める" "$(run_hub_stop "s-hub" false "$Q_TEXT")" "$HUB_BLOCK"
check "窓口: 止めたあとの再停止（stop_hook_active）は通す" "$(run_hub_stop "s-hub" true "$Q_TEXT")" "allow"
board_write_turn "s-hub"
check "窓口: 同じターンにボードへ書いていれば、問いがあっても止めない" "$(run_hub_stop "s-hub" false "$Q_TEXT")" "allow"
user_prompt "s-hub" "次をお願い"
check "窓口: 人の発言でターンが替わると、前のターンの書き込みは数えない" "$(run_hub_stop "s-hub" false "$Q_TEXT")" "$HUB_BLOCK"
check "窓口: 引用・表・見出し・ボードの項番の箇条書き・「」で閉じる行・コードブロックの中の ? は問いとして読まない" \
  "$(run_hub_stop "s-hub" false $'## どうする？\n> これでいい？\n| a | マージする？ |\n- **#12 PR**: マージしていい？\n- 聞いてること: 「どれにする？」\n```\nok?\n```\nボードに載せたよ。')" "allow"
check "窓口: 「〜しますか。」のように ? の無い丁寧な問いも止める" "$(run_hub_stop "s-hub" false "どちらにしますか。")" "$HUB_BLOCK"
check "窓口: last_assistant_message が無ければ止めない" "$(run_stop_check "s-hub" false "$WORK")" "allow"

user_prompt "s-worker" "実装して"
record_bash_turn success "s-worker" "$WORK" "git status"
check "窓口ではないセッションは、問いがあっても止めない" "$(run_hub_stop "s-worker" false "$Q_TEXT")" "allow"

python3 -B "$YT" board hub set "session_hubtest0002" >/dev/null
check "窓口を引き継いだあとの元の窓口は止めない" "$(run_hub_stop "s-hub" false "$Q_TEXT")" "allow"

exit "$FAILED"
