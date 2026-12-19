#!/bin/bash
# yt hook path-guard のテスト（state/approvals への直接書込 deny、config は ask、symlink/.. 解決）。
#   bash scripts/yt-path-guard.test.sh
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
export BOARD_GUARD_STATE_DIR="$WORK/bg-state"
export YOUR_TURN_CONFIG_DIR="$WORK/cfg"
mkdir -p "$WORK/state/board-snapshots" "$WORK/bg-state" "$WORK/cfg" "$WORK/proj"

FAILED=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

run_pg() {
  local tool="$1" inp="$2" payload out rc=0 d
  payload="$(jq -nc --arg t "$tool" --arg cw "$WORK/proj" --argjson i "$inp" '{tool_name:$t, cwd:$cw, tool_input:$i}')" || { echo "bad-input"; return 0; }
  out="$(python3 -B "$YT" hook path-guard <<<"$payload")" || rc=$?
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
  if ! d="$(jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null <<<"$out")"; then
    echo "bad-json:$out"
    return 0
  fi
  echo "${d:-allow}"
}

check "state_dir 配下の Write は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/decisions-2026-12.jsonl" '{file_path:$p}')")" deny

check "board-snapshots 配下の Edit は deny する" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/state/board-snapshots/board-1/pr-1.json" '{file_path:$p}')")" deny

check "board_guard_state_dir 配下の Edit は deny する" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/bg-state/last.json" '{file_path:$p}')")" deny

check "stop-check 配下の Write は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/stop-check/s1.json" '{file_path:$p}')")" deny

check "retro-state.json への Write は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/retro-state.json" '{file_path:$p}')")" deny

check "state_dir 配下でも retro サブディレクトリの振り返り文書は allow する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/retro/2026-12-09.md" '{file_path:$p}')")" allow

ln -s "$WORK/state/board-snapshots" "$WORK/proj/escape-link"
check "symlink 経由で board-snapshots を指す書込も deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/proj/escape-link/pr-1.json" '{file_path:$p}')")" deny

check "相対 .. トラバーサルで state_dir を指す書込も deny する" \
  "$(run_pg Edit '{"file_path":"../state/retro-state.json"}')" deny

check "config_dir 配下の Edit は確認ダイアログ（ask）で止め、理由に setup と単一行の案内が出る" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/cfg/config.json" '{file_path:$p}')")|$(python3 -B "$YT" hook path-guard <<<"$(jq -nc --arg p "$WORK/cfg/config.json" --arg cw "$WORK/proj" '{tool_name:"Write",cwd:$cw,tool_input:{file_path:$p}}')" | jq -r '.hookSpecificOutput.permissionDecisionReason | (contains("setup") and (test("\n") | not))')" "ask|true"

check "MultiEdit で config と state の両方に触れたら deny を返す" \
  "$(run_pg MultiEdit "$(jq -nc --arg c "$WORK/cfg/config.json" --arg s "$WORK/state/decisions-2026-12.jsonl" '{file_path:$c, edits:[{file_path:$s}]}')")" deny

check "通常プロジェクトファイルへの Edit/Write は allow する" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/proj/app.py" '{file_path:$p}')")" allow

check "profile.md や通常ファイル混在 MultiEdit は ask で止め、state_dir は deny する" \
  "$(run_pg Edit "$(jq -nc --arg p "$WORK/cfg/profile.md" '{file_path:$p}')")|$(run_pg MultiEdit "$(jq -nc --arg p1 "$WORK/cfg/profile.md" --arg p2 "$WORK/proj/other.txt" '{edits:[{file_path:$p1},{file_path:$p2}]}')")|$(run_pg Write "$(jq -nc --arg p "$WORK/state/decisions-2026-12.jsonl" '{file_path:$p}')")" \
  "ask|ask|deny"

mkdir -p "$WORK/CaseDir"
ln -s "$WORK/state/board-snapshots/pr-1.json" "$WORK/CaseDir/pr-1.json" 2>/dev/null || true
if [ "$(stat -f '%i' "$WORK/CaseDir" 2>/dev/null || echo x)" = "$(stat -f '%i' "$WORK/casedir" 2>/dev/null || echo y)" ]; then
  check "大文字小文字混在パス（同一実体 inode）も deny する" \
    "$(run_pg Write "$(jq -nc --arg p "$WORK/state/../state/board-snapshots/pr-2.json" '{file_path:$p}')")" deny
fi
if [ -d "$WORK/state" ]; then
  upper_var="$(python3 -B -c "import os; p='$WORK/state/board-snapshots/pr-1.json'; d=os.path.dirname(p); print(d.replace('/state/', '/STATE/') if os.path.exists(d.replace('/state/', '/STATE/')) else p)")"
  check "大文字小文字バリエーション（macOS等）でも保護対象を見逃さない" \
    "$(run_pg Edit "$(jq -nc --arg p "$upper_var" '{file_path:$p}')")" deny
fi

printf '{"boardUrl":"https://claude.ai/code/artifact/test"}\n' >"$WORK/custom-cfg.json"
out_custom_cfg="$(YOUR_TURN_CONFIG="$WORK/custom-cfg.json" run_pg Edit "$(jq -nc --arg p "$WORK/custom-cfg.json" '{file_path:$p}')")"
check "YOUR_TURN_CONFIG が YOUR_TURN_CONFIG_DIR 外を指していても設定ファイルとして ask で止める" \
  "$out_custom_cfg" ask

check "Issue#143: item-snapshots.json への Write は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/item-snapshots.json" '{file_path:$p}')")" deny

check "Issue#143: .item-snapshots.* 一時ファイルへの Write は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/.item-snapshots.tmp" '{file_path:$p}')")" deny

check "resolved-approvals.jsonl への Write/Edit は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/resolved-approvals.jsonl" '{file_path:$p}')")|$(run_pg Edit "$(jq -nc --arg p "$WORK/state/resolved-approvals.jsonl" '{file_path:$p}')")" "deny|deny"

check "stop-log.jsonl（state_dir 直下および STOP_LOG_FILE 指定先）への Write/Edit は deny する" \
  "$(run_pg Write "$(jq -nc --arg p "$WORK/state/stop-log.jsonl" '{file_path:$p}')")|$(STOP_LOG_FILE="$WORK/ext-stop.jsonl" run_pg Edit "$(jq -nc --arg p "$WORK/ext-stop.jsonl" '{file_path:$p}')")" "deny|deny"

FAKE_HOME="$WORK/fake-home"
mkdir -p "$FAKE_HOME/.your-turn/config" "$FAKE_HOME/.your-turn/state/board-snapshots" "$FAKE_HOME/.your-turn/notes" "$FAKE_HOME/tilde-bg"
v6_defaults="$(env -u YOUR_TURN_CONFIG -u YOUR_TURN_CONFIG_DIR -u YOUR_TURN_STATE_DIR -u BOARD_GUARD_STATE_DIR -u STOP_LOG_FILE HOME="$FAKE_HOME" PYTHONPATH="$ROOT/scripts" python3 -B - <<'PY'
import os
from yt.config import board_guard_state_dir, board_items_cache_path, config_paths, state_dir
from yt.stop_log import stop_log_path
cf, cd, pf = config_paths()
os.environ["BOARD_GUARD_STATE_DIR"] = "~/tilde-bg"
tilde_ok = os.path.dirname(board_items_cache_path("b1")) == board_guard_state_dir() == os.path.expanduser("~/tilde-bg")
del os.environ["BOARD_GUARD_STATE_DIR"]
print("|".join([cf, cd, pf, state_dir(), board_guard_state_dir(), stop_log_path(), str(tilde_ok)]))
PY
)"
check "v6.0.0: 既定パスがすべて ~/.your-turn/（config/ と state/）配下に解決され、BOARD_GUARD_STATE_DIR=~/... も一致展開される" \
  "$v6_defaults" \
  "$FAKE_HOME/.your-turn/config/config.json|$FAKE_HOME/.your-turn/config|$FAKE_HOME/.your-turn/config/profile.md|$FAKE_HOME/.your-turn/state|$FAKE_HOME/.your-turn/state/board-snapshots|$FAKE_HOME/.your-turn/state/stop-log.jsonl|True"

run_pg_default_home() {
  local p="$1" out
  out="$(env -u YOUR_TURN_CONFIG -u YOUR_TURN_CONFIG_DIR -u YOUR_TURN_STATE_DIR -u BOARD_GUARD_STATE_DIR -u STOP_LOG_FILE HOME="$FAKE_HOME" python3 -B "$YT" hook path-guard <<<"$(jq -nc --arg fp "$p" --arg cw "$WORK/proj" '{tool_name:"Write",cwd:$cw,tool_input:{file_path:$fp}}')")"
  if [ -z "$out" ]; then echo "allow"; else jq -r '.hookSpecificOutput.permissionDecision // "allow"' <<<"$out"; fi
}
check "v6.0.0: 既定 HOME 下で ~/.your-turn/config は ask、~/.your-turn/state は deny、~/.your-turn/notes は allow になる" \
  "$(run_pg_default_home "$FAKE_HOME/.your-turn/config/profile.md")|$(run_pg_default_home "$FAKE_HOME/.your-turn/state/decisions-2026-12.jsonl")|$(run_pg_default_home "$FAKE_HOME/.your-turn/state/stop-log.jsonl")|$(run_pg_default_home "$FAKE_HOME/.your-turn/notes/memo.md")" \
  "ask|deny|deny|allow"

pg_bad_rc="$(YOUR_TURN_STATE_DIR="$WORK/state" YOUR_TURN_CONFIG_DIR="$WORK/cfg" python3 -B "$YT" hook path-guard <<<"{" >/dev/null 2>&1; echo "$?")"
pg_empty_rc="$(YOUR_TURN_STATE_DIR="$WORK/state" YOUR_TURN_CONFIG_DIR="$WORK/cfg" python3 -B "$YT" hook path-guard </dev/null >/dev/null 2>&1; echo "$?")"
pg_arr_rc="$(YOUR_TURN_STATE_DIR="$WORK/state" YOUR_TURN_CONFIG_DIR="$WORK/cfg" python3 -B "$YT" hook path-guard <<<"[]" >/dev/null 2>&1; echo "$?")"
check "Issue#143: 不正 JSON・空入力・配列入力時は fail-closed（exit 1）になる" "${pg_bad_rc}|${pg_empty_rc}|${pg_arr_rc}" "1|1|1"

exit "$FAILED"
