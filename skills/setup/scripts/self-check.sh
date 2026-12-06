#!/bin/bash
#
# setup 完了時（および困ったとき）に実行する自己点検スクリプト。
# 前提コマンド・設定ファイル（config.json / profile.md）・フック登録と単体実行・チーム初期値・ボード URL を検査し、
# [OK] / [WARN] / [NG] を一覧表示する。[NG] が 1 件でもあれば終了コード 1 を返す。
#   bash skills/setup/scripts/self-check.sh [--project <ディレクトリ>]
set -u
unset CDPATH

PROJECT_DIR=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --project)
      if [ "$#" -lt 2 ] || [ -z "${2:-}" ]; then
        echo "使い方: bash $0 [--project <ディレクトリ>]" >&2
        exit 2
      fi
      PROJECT_DIR="$2"
      shift 2
      ;;
    --project=*)
      PROJECT_DIR="${1#--project=}"
      [ -n "$PROJECT_DIR" ] || { echo "使い方: bash $0 [--project <ディレクトリ>]" >&2; exit 2; }
      shift
      ;;
    *)
      echo "使い方: bash $0 [--project <ディレクトリ>]" >&2
      exit 2
      ;;
  esac
done

PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/../../.." 2>/dev/null && pwd)}"
if [ -n "${YOUR_TURN_CONFIG:-}" ]; then
  CONFIG_FILE="$YOUR_TURN_CONFIG"
  CONFIG_DIR="${YOUR_TURN_CONFIG_DIR:-$(dirname "$YOUR_TURN_CONFIG")}"
else
  CONFIG_DIR="${YOUR_TURN_CONFIG_DIR:-$HOME/.config/your-turn}"
  CONFIG_FILE="$CONFIG_DIR/config.json"
fi
PROFILE_FILE="$CONFIG_DIR/profile.md"
[ -n "$PROJECT_DIR" ] || PROJECT_DIR="${YOUR_TURN_PROJECT_DIR:-$PWD}"

NG_COUNT=0
ok() { printf '[OK]   %s\n' "$1"; }
warn() { printf '[WARN] %s\n' "$1"; }
ng() { printf '[NG]   %s\n' "$1"; NG_COUNT=$((NG_COUNT + 1)); }

find_repo_root() {
  local d="$1"
  [ -n "$d" ] || return 1
  while [ ! -d "$d" ] && [ "$d" != "/" ] && [ "$d" != "." ]; do
    d="$(dirname "$d")"
  done
  [ -d "$d" ] || return 1
  d="$(cd "$d" 2>/dev/null && pwd -P)" || return 1
  while :; do
    if [ -e "$d/.git" ]; then
      printf '%s\n' "$d"
      return 0
    fi
    [ "$d" = "/" ] && break
    d="$(dirname "$d")"
  done
  return 1
}

# 1. 前提コマンド
missing_cmds=""
for cmd in jq perl shasum python3; do
  command -v "$cmd" >/dev/null 2>&1 || missing_cmds="${missing_cmds:+$missing_cmds, }$cmd"
done
if [ -z "$missing_cmds" ]; then
  ok "前提コマンド: jq, perl, shasum, python3 がすべて利用可能"
else
  ng "前提コマンドが不足しています: ${missing_cmds}（インストール後に再実行してください）"
fi

# 2. 設定ファイル（config.json / profile.md）
cfg_valid=0
board_url=""
if [ ! -f "$CONFIG_FILE" ]; then
  ng "設定ファイルがありません: ${CONFIG_FILE}（/your-turn:setup を実行してください）"
elif command -v jq >/dev/null 2>&1; then
  if ! jq -s -e 'length == 1 and (.[0] | type == "object")' "$CONFIG_FILE" >/dev/null 2>&1; then
    ng "config.json の JSON 構文が不正です: ${CONFIG_FILE}"
  else
    bad_top_count="$(jq -r '[keys[] | select(. != "boardUrl" and . != "requiredSkills")] | length' "$CONFIG_FILE" 2>/dev/null || echo 0)"
    bad_top="$(jq -r '[keys[] | select(. != "boardUrl" and . != "requiredSkills") | @json] | join(", ")' "$CONFIG_FILE" 2>/dev/null)"
    bad_url_type="$(jq -r 'if has("boardUrl") and (.boardUrl | type) != "string" then (.boardUrl | type) else empty end' "$CONFIG_FILE" 2>/dev/null)"
    bad_req="$(jq -r '
      if has("requiredSkills") then
        if (.requiredSkills | type) != "object" then "requiredSkills(object以外)"
        else
          (.requiredSkills | to_entries[] |
            if (.key != "writing" and .key != "principles" and .key != "pair") then (.key | @json)
            elif (.value | type) != "array" or ([.value[] | select(type != "string" or length == 0)] | length) > 0 then "\(.key)(空でない文字列配列以外)"
            else empty end)
        end
      else empty end
    ' "$CONFIG_FILE" 2>/dev/null | tr '\n' ' ')"
    if [ "${bad_top_count:-0}" -gt 0 ]; then
      ng "config.json に未対応のキーがあります: ${bad_top}（使えるキーは boardUrl と requiredSkills のみ）"
    elif [ -n "$bad_url_type" ]; then
      ng "config.json の boardUrl は文字列で指定してください（現在: ${bad_url_type}）"
    elif [ -n "${bad_req// /}" ]; then
      ng "config.json の requiredSkills が不正です: ${bad_req% }（指定できるカテゴリは writing・principles・pair の文字列配列のみ）"
    else
      cfg_valid=1
      board_url="$(jq -r 'if has("boardUrl") then .boardUrl else "" end' "$CONFIG_FILE" 2>/dev/null)"
      ok "設定ファイル（フック用）: ${CONFIG_FILE}"
    fi
  fi
fi

profile_valid=0
if [ ! -f "$PROFILE_FILE" ]; then
  ng "プロフィールがありません: ${PROFILE_FILE}（/your-turn:setup を実行してください）"
elif [ ! -s "$PROFILE_FILE" ]; then
  ng "プロフィールが空です: ${PROFILE_FILE}"
else
  profile_valid=1
  ok "プロフィール（AI・人間用）: ${PROFILE_FILE}"
fi

# 3. フック登録と SessionStart 単体実行（Agent Skills 単体導入時は WARN に留める）
HOOKS_JSON="$PLUGIN_ROOT/hooks/hooks.json"
SESSION_START="$PLUGIN_ROOT/hooks/session-start.sh"
PLUGIN_MANIFEST="$PLUGIN_ROOT/.claude-plugin/plugin.json"
if [ ! -f "$HOOKS_JSON" ] || [ ! -f "$SESSION_START" ]; then
  if [ -f "$PLUGIN_MANIFEST" ]; then
    ng "Plugin フックが見つかりません: ${HOOKS_JSON}（Plugin を再インストールしてください）"
  else
    warn "Plugin フックなし（Agent Skills 単体導入モード。停止ゲート stop-gate.sh 等は未動作であり、Codex・Antigravity 単体でもフック不在／実行時 fail-open の検知は self-check の範囲外です。フックを使う場合は Claude Code Plugin として導入してください）"
  fi
elif command -v jq >/dev/null 2>&1; then
  if ! jq -e '
    (.hooks.SessionStart[0].matcher == "startup|resume|clear|compact")
    and ([.hooks.SessionStart[] | select(.matcher == "startup|resume|clear|compact") | .hooks[].command] | any(contains("session-start.sh")))
    and ([.hooks.PreToolUse[] | select(.matcher == "^Artifact$") | .hooks[].command] | any(contains("board-guard.sh") and contains("write")))
    and ([.hooks.PreToolUse[] | select(.matcher == "Edit|Write") | .hooks[].command] | any(contains("skill-nudge.sh") and contains("edit")))
    and ([.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command] | any(contains("stop-gate.sh")))
    and ([.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command] | any(contains("skill-nudge.sh") and contains("bash")))
    and ([.hooks.PreToolUse[] | select(.matcher == "^mcp__.*") | .hooks[].command] | any(contains("stop-gate.sh")))
    and ([.hooks.PostToolUse[] | select(.matcher == "Skill|Read") | .hooks[].command] | any(contains("skill-nudge.sh") and contains("read")))
  ' "$HOOKS_JSON" >/dev/null 2>&1; then
    ng "hooks.json の登録内容が不正または不足しています: ${HOOKS_JSON}"
  else
    missing_hooks="$(jq -r '.. | objects | .command? // empty' "$HOOKS_JSON" 2>/dev/null |
      sed -n 's#.*\${CLAUDE_PLUGIN_ROOT}/\([^"]*\)".*#\1#p' |
      while IFS= read -r rel; do [ -f "$PLUGIN_ROOT/$rel" ] || echo "$rel"; done)"
    if [ -n "$missing_hooks" ]; then
      ng "hooks.json が参照するスクリプトが不足しています: ${missing_hooks}"
    elif [ "$cfg_valid" -eq 1 ] && [ "$profile_valid" -eq 1 ]; then
      hook_out="$(YOUR_TURN_CONFIG="$CONFIG_FILE" YOUR_TURN_CONFIG_DIR="$CONFIG_DIR" YOUR_TURN_PROJECT_DIR="$PROJECT_DIR" CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" \
        bash "$SESSION_START" <<<'{"session_id":"selfcheck"}' 2>/dev/null || true)"
      if [ "$(jq -r '.hookSpecificOutput.hookEventName // empty' <<<"$hook_out" 2>/dev/null)" = "SessionStart" ]; then
        ok "フック登録と単体実行: hooks.json の全イベント配線（停止ゲート stop-gate.sh を含む）と session-start.sh 単体出力を確認（実効は Claude Code Plugin 有効時のみ。Codex・Antigravity 単体ではフック不在／実行時 fail-open の検知は self-check の範囲外）"
      else
        ng "フック動作: session-start.sh が期待された JSON を返しませんでした"
      fi
    else
      warn "フック単体実行: hooks.json の配線は確認済みですが設定ファイルのエラー解消まで停止ゲートを含む全フックは未動作です（解消後に session-start.sh 単体出力を確認します。実効は Claude Code Plugin 有効時のみ／Codex・Antigravity 単体ではフック不在／実行時 fail-open の検知は self-check の範囲外）"
    fi
  fi
fi

# 4. ボード設定とチーム初期値
if [ "$cfg_valid" -eq 1 ]; then
  if [ -z "$board_url" ]; then
    legacy_url=""
    if [ "$profile_valid" -eq 1 ]; then
      legacy_url="$(sed -n -E 's/.*ボード[[:space:]]*[:：].*(https:\/\/[^[:space:])>`]+).*/\1/p' "$PROFILE_FILE" 2>/dev/null | head -n 1)"
    fi
    if [ -n "$legacy_url" ]; then
      warn "config.json の boardUrl が空ですが profile.md に旧形式の URL があります: ${legacy_url}（/your-turn:setup で config.json へ集約できます）"
    else
      warn "ボード URL が未設定（空文字）です: 会話出力モードで動作します（ボード画面を使う場合は Artifact を公開して config.json の boardUrl に保存してください）"
    fi
  elif [[ "$board_url" =~ ^https://[^/[:space:]]+/[^[:space:]]+$ ]]; then
    ok "ボード URL: ${board_url}（Claude Code セッション内では read_db で到達も確認してください）"
  else
    ng "ボード URL の形式が不正です（空白を含まない https://<host>/<path> で指定してください）: ${board_url}"
  fi
fi

repo_root="$(find_repo_root "$PROJECT_DIR" || true)"
if [ -n "$repo_root" ] && command -v python3 >/dev/null 2>&1; then
  found_team="$(python3 - "$repo_root" <<'PY' 2>/dev/null || true
import os, sys
repo = os.path.realpath(sys.argv[1])
yt_raw = os.path.join(repo, ".your-turn")
yt_real = os.path.realpath(yt_raw)
found = []
if not os.path.islink(yt_raw) and os.path.isdir(yt_raw) and yt_real == os.path.join(repo, ".your-turn"):
    sr = os.path.join(yt_raw, "stop-rules.md")
    if os.path.isfile(sr) and os.path.isfile(os.path.realpath(sr)) and os.path.realpath(sr).startswith(yt_real + os.sep):
        found.append(sr)
    pdir = os.path.join(yt_raw, "principles")
    pdir_real = os.path.realpath(pdir)
    if not os.path.islink(pdir) and os.path.isdir(pdir) and pdir_real == os.path.join(yt_real, "principles"):
        has_md = False
        for root, dirs, files in os.walk(pdir):
            if os.path.relpath(root, pdir).count(os.sep) >= 3:
                dirs[:] = []
            for fn in files:
                rp = os.path.realpath(os.path.join(root, fn))
                if fn.endswith(".md") and rp.startswith(pdir_real + os.sep) and os.path.isfile(rp):
                    has_md = True
                    break
            if has_md:
                break
        if has_md:
            found.append(pdir)
print(", ".join(found))
PY
)"
  if [ -n "$found_team" ]; then
    ok "チーム初期値: 検出（${found_team}）"
  else
    ok "チーム初期値: 指定なし（同梱の既定ルールを使用）"
  fi
fi

[ "$NG_COUNT" -eq 0 ] || exit 1
exit 0
