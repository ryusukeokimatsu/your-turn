#!/bin/bash
#
# setup の初期段階・完了時、および /your-turn:help で実行する自己点検スクリプト。
# 必須ツール（jq / perl / shasum / python3 / gh と認証状態）・使う連携ごとの前提・設定ファイル・フック配線・
# チーム初期値・ボード URL を検査し、[OK] / [WARN] / [NG] を一覧表示する。[NG] が 1 件でもあれば終了コード 1 を返す。
#   bash skills/setup/scripts/self-check.sh [--project <ディレクトリ>] [--prereq-only]
#                                           [--active-mcp <カンマ区切り|none>] [--connectors <カンマ区切り>]
set -u
unset CDPATH

# 前提条件の正本定義（docs/configuration.md・docs/configuration.en.md の「前提環境」節と self-check.test.sh で双方向照合）
PREREQ_REQUIRED_CMDS="jq perl shasum python3"
PREREQ_REQUIRED_AUTH_CMDS="gh"
PREREQ_MCP_CONNECTORS="Linear Jira Notion Slack Chatwork Discord Teams Google__Calendar Outlook"
PREREQ_PAIR_CLIS="codex agy"
PREREQ_LOCAL_SCOPES_JA="メモの置き場 振り返りの置き場"
PREREQ_LOCAL_SCOPES_EN="Notes__folder Retrospectives__folder"

PROJECT_DIR=""
PREREQ_ONLY=0
ACTIVE_MCP_SPEC=""
EXTRA_CONNECTORS=""

usage() {
  echo "使い方: bash $0 [--project <ディレクトリ>] [--prereq-only] [--active-mcp <一覧|none>] [--connectors <一覧>]" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --project)
      [ "$#" -ge 2 ] && [ -n "${2:-}" ] || usage
      PROJECT_DIR="$2"
      shift 2
      ;;
    --project=*)
      PROJECT_DIR="${1#--project=}"
      [ -n "$PROJECT_DIR" ] || usage
      shift
      ;;
    --prereq-only)
      PREREQ_ONLY=1
      shift
      ;;
    --active-mcp)
      [ "$#" -ge 2 ] && [ -n "${2:-}" ] || usage
      ACTIVE_MCP_SPEC="$2"
      shift 2
      ;;
    --active-mcp=*)
      ACTIVE_MCP_SPEC="${1#--active-mcp=}"
      [ -n "$ACTIVE_MCP_SPEC" ] || usage
      shift
      ;;
    --connectors)
      [ "$#" -ge 2 ] && [ -n "${2:-}" ] || usage
      EXTRA_CONNECTORS="$2"
      shift 2
      ;;
    --connectors=*)
      EXTRA_CONNECTORS="${1#--connectors=}"
      [ -n "$EXTRA_CONNECTORS" ] || usage
      shift
      ;;
    *)
      usage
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

pkg_install_hint() {
  local cmd="$1"
  local brew_pkg="$cmd"
  local apt_pkg="$cmd"
  case "$cmd" in
    python3) brew_pkg="python"; apt_pkg="python3" ;;
    shasum)  brew_pkg="perl";   apt_pkg="libdigest-sha-perl" ;;
  esac
  if command -v brew >/dev/null 2>&1; then
    printf 'brew install %s' "$brew_pkg"
  elif command -v apt-get >/dev/null 2>&1; then
    printf 'sudo apt-get update && sudo apt-get install -y %s' "$apt_pkg"
  else
    printf 'OS のパッケージマネージャで %s を install' "$cmd"
  fi
}

cmd_why() {
  case "$1" in
    jq)      printf '全フック（session-start / stop-gate / board-guard / skill-nudge）と設定検証の JSON 解析に必要です' ;;
    perl)    printf '停止ゲートとフックでの正規表現・タイムアウト処理に必要です' ;;
    shasum)  printf 'チーム初期値やルール束スナップショットの SHA-256 整合検証に必要です' ;;
    python3) printf 'ボード整形（board.py）・承認トークン検証（approval.py）・設定移行・集計スクリプトに必要です' ;;
    *)       printf 'YOUR TURN!!! の基本動作に必要です' ;;
  esac
}

repo_root="$(find_repo_root "$PROJECT_DIR" || true)"

# 1A. 必須コマンド（jq / perl / shasum / python3）
missing_core=0
for cmd in $PREREQ_REQUIRED_CMDS; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    missing_core=1
    ng "必須コマンド (${cmd}): 未導入 — $(cmd_why "$cmd")。直し方: [承認後実行可] $(pkg_install_hint "$cmd")"
  fi
done
if [ "$missing_core" -eq 0 ]; then
  ok "必須コマンド: jq, perl, shasum, python3 がすべて利用可能"
fi

# 1B. 必須ツール gh とそのログイン状態（gh auth status）
gh_strict=1
if [ -s "$PROFILE_FILE" ] || [ -n "$EXTRA_CONNECTORS" ]; then
  has_gh_issue=""
  if [ -s "$PROFILE_FILE" ]; then
    has_gh_issue="$(awk '
      /^ {0,3}(\140\140\140|~~~)/ { fence = !fence; next }
      !fence && tolower($0) ~ /^[ \t]*-[ \t]*(\*\*)?(課題の置き場|issue tracker)(\*\*)?[ \t]*[:：].*github/ { print "yes"; exit }
    ' "$PROFILE_FILE" 2>/dev/null || true)"
  fi
  has_gh_extra=""
  case "$(printf '%s' "$EXTRA_CONNECTORS" | tr '[:upper:]' '[:lower:]')" in
    *gh*|*github*) has_gh_extra="yes" ;;
  esac
  has_gh_remote=""
  if [ -n "$repo_root" ] && command -v git >/dev/null 2>&1; then
    origin_url="$(git -C "$repo_root" config --get remote.origin.url 2>/dev/null || true)"
    case "$origin_url" in *github.com*) has_gh_remote="yes" ;; esac
  fi
  if [ -z "$has_gh_issue" ] && [ -z "$has_gh_extra" ] && [ -z "$has_gh_remote" ]; then
    gh_strict=0
  fi
fi

for auth_cmd in $PREREQ_REQUIRED_AUTH_CMDS; do
  if ! command -v "$auth_cmd" >/dev/null 2>&1; then
    gh_msg="必須ツール (${auth_cmd}): GitHub CLI が未導入 — PR・レビュー依頼・GitHub Issues の取得と PR マージ時の head SHA 検証に必要です。直し方: [承認後実行可] $(pkg_install_hint "$auth_cmd") で導入したあと、[本人操作・完了待ち] ターミナルで gh auth login を実行して本人がログインしてください"
    if [ "$gh_strict" -eq 1 ]; then ng "$gh_msg"; else warn "$gh_msg"; fi
  elif ! "$auth_cmd" auth status >/dev/null 2>&1; then
    gh_msg="必須ツール (${auth_cmd}): GitHub CLI が未ログイン — PR・レビュー依頼・GitHub Issues の取得と PR マージ時の head SHA 検証に本人の認証が必要です。直し方: [本人操作・完了待ち] ターミナルで gh auth login を実行し、ブラウザまたはトークンで本人がログインを完了してください"
    if [ "$gh_strict" -eq 1 ]; then ng "$gh_msg"; else warn "$gh_msg"; fi
  else
    ok "必須ツール (${auth_cmd}): 導入・ログイン済み（gh auth status 確認済み）"
  fi
done

# 1C. 使う連携ごとの前提確認（profile.md または --connectors で選択された連携だけを確認し、未使用連携は必須にしない）
if command -v python3 >/dev/null 2>&1 && { [ -s "$PROFILE_FILE" ] || [ -n "$EXTRA_CONNECTORS" ] || [ "$PREREQ_ONLY" -eq 1 ]; }; then
  conn_lines="$(PREREQ_MCP_CONNECTORS="$PREREQ_MCP_CONNECTORS" PREREQ_PAIR_CLIS="$PREREQ_PAIR_CLIS" PREREQ_LOCAL_SCOPES_JA="$PREREQ_LOCAL_SCOPES_JA" \
    python3 - "$PROFILE_FILE" "$EXTRA_CONNECTORS" "$ACTIVE_MCP_SPEC" "${repo_root:-}" "${YOUR_TURN_MCP_CONFIG:-}" "${YOUR_TURN_CLAUDE_SETTINGS:-}" <<'PY' 2>/dev/null || true
import json, os, re, shlex, shutil, sys

profile_path, extra_conns, active_mcp_spec, repo_root, mcp_cfg_override, settings_override = sys.argv[1:7]

MCP_DEFS = [
    ("Linear", ("linear",), "Linear の担当 Issue・コメント・依存関係を取得・更新するために必要です", "Claude Code デスクトップの Connectors または /mcp から Linear を追加・接続し、ブラウザの OAuth 画面で本人がログインしてください"),
    ("Jira", ("jira", "atlassian"), "Jira の担当課題を読むために必要です", "Claude Code の Connectors または claude mcp add で Atlassian MCP を追加し、/mcp またはブラウザで本人がログインしてください"),
    ("Notion", ("notion",), "Notion の課題データベースを読むために必要です", "Claude Code の Connectors または claude mcp add で Notion MCP を追加し、/mcp またはブラウザで本人がログインしてください"),
    ("Slack", ("slack",), "Slack の自分宛てメンション・DM・関連スレッドを読むために必要です", "Claude Code デスクトップの Connectors または /mcp から Slack を接続し、ブラウザで本人が対象ワークスペースを認可してください"),
    ("Chatwork", ("chatwork",), "Chatwork の自分宛て連絡を読むために必要です", "Chatwork MCP サーバーを登録し、本人の API トークンまたは OAuth 認証を設定して /mcp で接続を確認してください"),
    ("Discord", ("discord",), "Discord の自分宛て連絡を読むために必要です", "Discord MCP サーバーを登録し、本人の認証設定を完了して /mcp で接続を確認してください"),
    ("Teams", ("teams", "m365", "microsoft"), "Teams の自分宛て連絡を読むために必要です", "Microsoft 365 / Teams MCP を追加し、/mcp またはブラウザで本人がサインインしてください"),
    ("Google Calendar", ("google_calendar", "google-calendar", "google calendar", "gcal"), "当日以降の予定をボード収集で読むために必要です", "Claude Code デスクトップの Connectors または /mcp から Google Calendar を接続し、ブラウザで本人が Google アカウントを認可してください"),
    ("Outlook", ("outlook", "m365", "microsoft"), "Outlook の予定を読むために必要です", "Microsoft 365 / Outlook MCP を追加し、/mcp またはブラウザで本人がサインインしてください"),
]

PAIR_CLIS = tuple(os.environ.get("PREREQ_PAIR_CLIS", "codex agy").split())
expected_mcp = [t.replace("__", " ") for t in os.environ.get("PREREQ_MCP_CONNECTORS", "").split() if t]
if expected_mcp and [n for n, _, _, _ in MCP_DEFS] != expected_mcp:
    raise RuntimeError("PREREQ_MCP_CONNECTORS and MCP_DEFS out of sync")

selected_mcp = []
pair_enabled = False
pair_raw = ""
local_dirs = []  # [(label, path, why)]

def ascii_has(word: str, text: str) -> bool:
    return bool(re.search(rf"(?<![A-Za-z0-9_]){re.escape(word)}(?![A-Za-z0-9_])", text, re.I))

def strip_parens(text: str) -> str:
    prev = None
    cur = text
    while prev != cur:
        prev = cur
        cur = re.sub(r"（[^（）]*）|\([^()]*\)", "", cur)
    return cur

def is_none_val(val: str) -> bool:
    v = val.strip().lower()
    return (not v) or v in ("なし", "none", "未設定", "-") or v.startswith(("<", "なし（", "none ("))

def extract_local_paths(val: str):
    cleaned = re.sub(r"[\t\r\n]+", " ", strip_parens(val)).strip()
    if is_none_val(cleaned):
        return []
    ticked = [m.strip() for m in re.findall(r"\x60([^\x60]+)\x60", cleaned) if m.strip()]
    raw_parts = ticked if ticked else [p.strip().strip("\x60\"'") for p in re.split(r"[、,]", cleaned)]
    return [os.path.expanduser(p) for p in raw_parts if p and not is_none_val(p)]

if profile_path and os.path.isfile(profile_path):
    fence = False
    for raw_ln in open(profile_path, encoding="utf-8", errors="ignore"):
        s = raw_ln.rstrip("\r\n")
        if re.match(r"^ {0,3}(\x60{3}|~~~)", s):
            fence = not fence
            continue
        if fence:
            continue
        m = re.match(r"^[ \t]*-[ \t]*(?:\*\*)?([^:：*]+)(?:\*\*)?[ \t]*[:：][ \t]*(.*)$", s)
        if not m:
            continue
        key, val = m.group(1).strip(), m.group(2).strip()
        kl = key.lower()
        val_head = strip_parens(val)
        if key in ("課題の置き場",) or kl == "issue tracker":
            if not is_none_val(val_head):
                for name in ("Linear", "Jira", "Notion"):
                    if ascii_has(name, val_head) and name not in selected_mcp:
                        selected_mcp.append(name)
        elif key in ("連絡ツール",) or kl == "chat tool":
            if not is_none_val(val_head):
                for name in ("Slack", "Chatwork", "Discord", "Teams"):
                    if ascii_has(name, val_head) and name not in selected_mcp:
                        selected_mcp.append(name)
        elif key in ("予定ツール",) or kl == "calendar":
            if not is_none_val(val_head):
                if (re.search(r"google\s*calendar", val_head, re.I) or ascii_has("gcal", val_head)) and "Google Calendar" not in selected_mcp:
                    selected_mcp.append("Google Calendar")
                if ascii_has("outlook", val_head) and "Outlook" not in selected_mcp:
                    selected_mcp.append("Outlook")
        elif "外部モデル" in key or "external model" in kl or kl == "pair":
            vl = val_head.strip().lower()
            if not is_none_val(val_head) and not vl.startswith(("使わない", "無効", "disabled", "do not use", "off", "false", "no")):
                if ("使う" in val_head) or any(ascii_has(w, val_head) for w in ("enabled", "use", "codex", "agy", "gemini")):
                    pair_enabled = True
                    pair_raw = val_head
        elif key in ("メモの置き場",) or kl == "notes folder":
            for p in extract_local_paths(val):
                local_dirs.append(("メモの置き場", p, "メモの「次にすること」をボードに集めるために必要です"))
        elif key in ("振り返りの置き場",) or kl == "retrospectives folder":
            for p in extract_local_paths(val):
                local_dirs.append(("振り返りの置き場", p, "flow-retro の振り返り記録・較正ダイジェスト・成果表を保存するために必要です"))

if extra_conns:
    for tok in re.split(r"[、,]", extra_conns):
        t = tok.strip()
        if not t:
            continue
        tl = t.lower()
        if tl in ("pair", "codex", "agy") or tl.startswith("pair:"):
            pair_enabled = True
            pair_raw = f"{pair_raw} {t}".strip()
            continue
        for name, _, _, _ in MCP_DEFS:
            if tl == name.lower() or tl == name.lower().replace(" ", "-"):
                if name not in selected_mcp:
                    selected_mcp.append(name)

def load_local_mcp_names():
    found = set()
    paths = [mcp_cfg_override] if mcp_cfg_override else [
        os.path.expanduser("~/.claude.json"),
        os.path.join(repo_root, ".mcp.json") if repo_root else "",
    ]
    for p in paths:
        if not p or not os.path.isfile(p):
            continue
        try:
            data = json.load(open(p, encoding="utf-8"))
        except Exception:
            continue
        if not isinstance(data, dict):
            continue
        srv = data.get("mcpServers")
        if isinstance(srv, dict):
            found.update(k.lower() for k in srv.keys())
        projs = data.get("projects")
        if isinstance(projs, dict):
            for pv in projs.values():
                if isinstance(pv, dict) and isinstance(pv.get("mcpServers"), dict):
                    found.update(k.lower() for k in pv["mcpServers"].keys())
    return found

session_mcp_given = bool(active_mcp_spec.strip())
if session_mcp_given:
    active_set = set() if active_mcp_spec.strip().lower() == "none" else {
        x.strip().lower() for x in active_mcp_spec.split(",") if x.strip()
    }
else:
    active_set = load_local_mcp_names()

def mcp_matches(keywords):
    for a in active_set:
        norm_a = a.replace("-", "_")
        for kw in keywords:
            norm_kw = kw.replace("-", "_").replace(" ", "_")
            if norm_kw in norm_a:
                return True
    return False

def_map = {name: (kws, why, how) for name, kws, why, how in MCP_DEFS}
out = []

for name in selected_mcp:
    kws, why, how = def_map[name]
    if mcp_matches(kws):
        if session_mcp_given:
            out.append(f"OK\t連携 ({name}): セッション内で MCP 接続を確認済み")
        else:
            out.append(f"OK\t連携 ({name}): MCP 設定を確認済み（OAuth ログイン状態は Claude Code の /mcp で確認）")
    else:
        if session_mcp_given:
            out.append(f"NG\t連携 ({name}): MCP が未接続または未ログイン — {why}。直し方: [本人操作・完了待ち] {how}")
        else:
            out.append(f"WARN\t連携 ({name}): ローカル設定（~/.claude.json / .mcp.json）に未記載 — {why}。claude.ai コネクタ接続済みならそのまま動作します。未接続の場合は [本人操作・完了待ち] {how}")

if pair_enabled:
    only_codex = ascii_has("codex", pair_raw) and not (ascii_has("agy", pair_raw) or ascii_has("gemini", pair_raw))
    only_agy = (ascii_has("agy", pair_raw) or ascii_has("gemini", pair_raw)) and not ascii_has("codex", pair_raw)
    found_clis = [c for c in PAIR_CLIS if shutil.which(c) is not None]
    missing_req = []
    if only_codex and "codex" not in found_clis:
        missing_req.append("codex")
    elif only_agy and "agy" not in found_clis:
        missing_req.append("agy")
    elif not only_codex and not only_agy and not found_clis:
        missing_req.append(" / ".join(PAIR_CLIS))
    if missing_req:
        out.append(
            f"NG\t連携 (pair): 外部モデル（pair）が「使う」ですが CLI（{', '.join(missing_req)}）が未導入 — "
            "pair スキルで外部モデルに設計・実装・レビューを依頼するために必要です。直し方: "
            "[承認後実行可] Codex CLI（npm install -g @openai/codex）または Antigravity CLI（agy）を導入したあと、"
            "[本人操作・完了待ち] 各 CLI で本人がログインしてください（使わない場合は profile.md の「外部モデル（pair）: 使わない」に変更）"
        )
    else:
        out.append(f"OK\t連携 (pair): 外部モデル CLI（{', '.join(found_clis)}）を確認済み（認証状態は各 CLI の本人ログインに従う）")
        sp = settings_override or os.path.expanduser("~/.claude/settings.json")
        if os.path.isfile(sp):
            try:
                st = json.load(open(sp, encoding="utf-8"))
                denies = ((st.get("permissions") or {}).get("deny") or []) if isinstance(st, dict) else []
                if any(isinstance(d, str) and any(ascii_has(c, d) for c in PAIR_CLIS) for d in denies):
                    out.append("WARN\t連携 (pair): ~/.claude/settings.json の permissions.deny に外部モデル CLI の遮断設定があります — pair で呼ぶ場合は本人判断で設定を見直すか、profile.md を「使わない」にしてください")
            except Exception:
                pass

for scope_label, dpath, why in local_dirs:
    if os.path.isdir(dpath):
        out.append(f"OK\t連携 ({scope_label}): フォルダ確認済み（{dpath}）")
    else:
        out.append(f"WARN\t連携 ({scope_label}): 指定フォルダが未作成です（{dpath}） — {why}。直し方: [承認後実行可] mkdir -p {shlex.quote(dpath)} で作成できます")

if not out:
    out.append("OK\t使う連携の前提: 追加の外部連携指定なし（使う連携のみ確認）")

print("\n".join(out))
PY
)"
  if [ -n "$conn_lines" ]; then
    while IFS=$'\t' read -r sev msg; do
      [ -n "${sev:-}" ] || continue
      case "$sev" in
        OK)   ok "$msg" ;;
        WARN) warn "$msg" ;;
        NG)   ng "$msg" ;;
      esac
    done <<<"$conn_lines"
  fi
fi

if [ "$PREREQ_ONLY" -eq 1 ]; then
  [ "$NG_COUNT" -eq 0 ] || exit 1
  exit 0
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
