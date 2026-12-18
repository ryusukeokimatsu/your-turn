#!/bin/bash
# your-turn 単体 1 ループ E2E 検証（AC 4-1）:
#   出題（board writes + hook board-guard）→ Artifact DB 反映（set / update + __delete__）→
#   選択肢変更（古い choiceBindings 残骸ゼロ & 返事欄保全）→ ユーザー回答（links + 証跡 URL replyNote）→
#   pending --plan → セッション間 send_message 通過 → update-branch 差分不変での approval grant →
#   stop-gate（禁止マージ方式 deny → 別 PreToolUse deny 回復 → 正当コマンド allow → PostToolUse 消費 → 再送 ask）→
#   handled 反映 → decisions-YYYY-MM.jsonl / retro insights --strict / retro reversals 計器精度までを一気通貫検証する。
set -euo pipefail
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export STOP_LOG_FILE="$WORK/stop-log.jsonl"  # フックが止めた記録を実際の置き場へ書かない

BOARD_URL="https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000099"
export YOUR_TURN_CONFIG_DIR="$WORK/cfg"
export YOUR_TURN_CONFIG="$WORK/cfg/config.json"
export YOUR_TURN_STATE_DIR="$WORK/state"
export YOUR_TURN_APPROVAL_DIR="$WORK/state/approvals"
export BOARD_GUARD_STATE_DIR="$WORK/bg-state"
mkdir -p "$WORK/cfg" "$WORK/state/approvals" "$WORK/bg-state" "$WORK/board/items" "$WORK/repo" "$WORK/bin"

cat >"$YOUR_TURN_CONFIG" <<EOF
{
  "boardUrl": "$BOARD_URL",
  "personalRepos": ["me/private-notes"],
  "approvalEvidenceUrlPrefixes": ["https://chat.example.com/archives/C01/p"]
}
EOF
printf '# profile\n- 課題の置き場: GitHub Issues\n' >"$WORK/cfg/profile.md"

git -C "$WORK/repo" init -q
git -C "$WORK/repo" config user.email "e2e@example.com"
git -C "$WORK/repo" config user.name "E2E"
git -C "$WORK/repo" remote add origin "https://github.com/acme/service.git"
echo "v1" >"$WORK/repo/app.txt"
git -C "$WORK/repo" add app.txt
GIT_AUTHOR_DATE="2026-12-01T00:00:00Z" GIT_COMMITTER_DATE="2026-12-01T00:00:00Z" git -C "$WORK/repo" -c commit.gpgsign=false commit -q -m "feat: initial (#10)"

SHA_BASE="0101010101010101010101010101010101010101"
SHA_INIT="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SHA_UPDATED="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
SHA_TAMPER="cccccccccccccccccccccccccccccccccccccccc"

cat >"$WORK/gh-state.json" <<EOF
{
  "head": "$SHA_INIT",
  "allowMerge": false,
  "allowSquash": true,
  "allowRebase": false
}
EOF

cat >"$WORK/bin/gh" <<EOF
#!/bin/bash
if [ "\$1" = "pr" ] && [ "\$2" = "checks" ]; then
  printf '[{"bucket":"pass","state":"SUCCESS"}]\n'
  exit 0
fi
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
  case "\$ep" in
    repos/acme/service/pulls/10)
      h="\$(jq -r '.head' "$WORK/gh-state.json")"
      if [[ "\$*" == *"baseRef"* ]]; then
        printf '{"headSha":"%s","baseRef":"main","baseSha":"%s","baseRepo":"acme/service"}\n' "\$h" "$SHA_BASE"
      else
        printf '%s\n' "\$h"
      fi
      exit 0
      ;;
    repos/acme/service)
      jq -c '{allowMerge, allowSquash, allowRebase}' "$WORK/gh-state.json"
      exit 0
      ;;
    "repos/acme/service/compare/${SHA_INIT}...${SHA_UPDATED}"|"repos/acme/service/compare/${SHA_BASE}...${SHA_UPDATED}"|"repos/acme/service/compare/${SHA_INIT}...${SHA_TAMPER}"|"repos/acme/service/compare/${SHA_BASE}...${SHA_TAMPER}")
      if [ "\$accept_diff" = "1" ]; then
        if [[ "\$ep" == *"${SHA_TAMPER}"* ]]; then
          printf 'diff --git a/app.txt b/app.txt\nindex 111..999 100644\n--- a/app.txt\n+++ b/app.txt\n@@ -1 +1 @@\n-v1\n+tampered\n'
        else
          printf 'diff --git a/app.txt b/app.txt\nindex 222..333 100644\n--- a/app.txt\n+++ b/app.txt\n@@ -5 +7 @@\n-v1\n+v2\n'
        fi
      else
        printf '{"status":"ahead","behind_by":0}\n'
      fi
      exit 0
      ;;
    "repos/acme/service/compare/${SHA_BASE}...${SHA_INIT}"|"repos/acme/service/compare/main...${SHA_INIT}"|"repos/acme/service/compare/main...${SHA_UPDATED}")
      if [ "\$accept_diff" = "1" ]; then
        printf 'diff --git a/app.txt b/app.txt\nindex 111..222 100644\n--- a/app.txt\n+++ b/app.txt\n@@ -1 +1 @@\n-v1\n+v2\n'
      else
        printf '{"status":"ahead","behind_by":0}\n'
      fi
      exit 0
      ;;
    repos/acme/service/commits*)
      printf '[]\n'
      exit 0
      ;;
  esac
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

# 検査対象（yt.board_guard）の内部関数を一切 import しない独立した Artifact write_db エミュレータ
apply_write_db_batch() {
  local writes_json="$1"
  local guard_payload out rc=0 dec py_rc=0
  guard_payload="$(jq -nc --arg u "$BOARD_URL" --argjson w "$writes_json" \
    '{session_id:"sess_e2e",tool_name:"Artifact",tool_input:{action:"write_db",url:$u,db_op:"batch",writes:$w}}')"
  out="$(python3 -B "$YT" hook board-guard <<<"$guard_payload")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "guard-exit-$rc"
    return 1
  fi
  if [ -n "$out" ]; then
    dec="$(jq -r '.hookSpecificOutput.permissionDecision // "none"' <<<"$out")"
    if [ "$dec" != "none" ] && [ "$dec" != "allow" ]; then
      echo "guard-$dec"
      return 1
    fi
  fi
  python3 -B - "$WORK/board/items" "$writes_json" <<'PY' || py_rc=$?
import json, os, sys

def has_del_marker(v):
    if isinstance(v, dict):
        return ("__delete__" in v) or any(has_del_marker(x) for x in v.values())
    if isinstance(v, list):
        return any(has_del_marker(x) for x in v)
    return False

def merge_update(old_d, patch_d):
    res = dict(old_d) if isinstance(old_d, dict) else {}
    for k, v in patch_d.items():
        if isinstance(v, dict) and v == {"__delete__": True}:
            res.pop(k, None)
        elif isinstance(v, dict) and "__delete__" in v:
            raise SystemExit(f"invalid __delete__ object: {v}")
        elif isinstance(v, dict):
            res[k] = merge_update(res.get(k) if isinstance(res.get(k), dict) else {}, v)
        else:
            res[k] = v
    return res

items_dir, writes = sys.argv[1], json.loads(sys.argv[2])
for w in writes:
    if w.get("collection") != "items":
        continue
    fp = os.path.join(items_dir, f"{w['doc_id']}.json")
    op, data = w["op"], w["data"]
    if op == "set":
        if has_del_marker(data):
            raise SystemExit("__delete__ rejected on op=set")
        cur = dict(data)
    elif op == "update":
        old = json.load(open(fp, encoding="utf-8")) if os.path.isfile(fp) else {}
        cur = merge_update(old, data)
    else:
        continue
    with open(fp, "w", encoding="utf-8") as f:
        json.dump(cur, f, ensure_ascii=False, indent=2)
PY
  if [ "$py_rc" -ne 0 ]; then
    echo "db-error-$py_rc"
    return 1
  fi
  echo "applied"
}

run_stop_gate() {
  local payload="$1"
  local out rc=0
  out="$(python3 -B "$YT" hook stop-gate <<<"$payload")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "exit:$rc"
    return 0
  fi
  if [ -z "$out" ]; then
    echo "passthrough"
    return 0
  fi
  jq -r '.hookSpecificOutput.permissionDecision // "passthrough"' <<<"$out"
}

# Step 1: 初回出題（set）→ Artifact DB 保存
w1="$(python3 -B "$YT" board writes --board "$WORK/board" --now "2026-12-14T10:00:00Z" --changes - <<EOF
{
  "pr-acme-service-10": {
    "column": "you",
    "title": "acme/service#10 リリース判定",
    "url": "https://github.com/acme/service/pull/10",
    "session": "session_worker_10",
    "state": "${SHA_INIT}:main:ready",
    "ask": "マージ方式を選んで進めてよいか",
    "choices": ["旧案でマージする", "保留する"],
    "recommendedChoice": "旧案でマージする",
    "stopReason": "irreversible",
    "choiceBindings": {
      "旧案でマージする": {"action": "merge", "target": "acme/service#10"}
    },
    "links": [{"label": "PR #10", "url": "https://github.com/acme/service/pull/10"}],
    "detail": "おすすめ: 旧案でマージする\n根拠: CI 全緑・PR #10 diff 確認済み\n読んだもの: https://github.com/acme/service/pull/10",
    "rank": 1,
    "rankReason": "リリース待ち"
  }
}
EOF
)"
check "E2E Step1: 初回 board writes + board-guard + Artifact DB set が通る" \
  "$(apply_write_db_batch "$w1")" "applied"

# ユーザーが手で並べ替え（userAfter）を保存した状態で、窓口が選択肢を書き換える（update）
python3 -B - "$WORK/board/items/pr-acme-service-10.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
d["userAfter"] = ""
d["userMovedAt"] = "2026-12-14T10:01:00Z"
json.dump(d, open(sys.argv[1], "w", encoding="utf-8"), ensure_ascii=False, indent=2)
PY

w2="$(python3 -B "$YT" board writes --board "$WORK/board" --now "2026-12-14T10:02:00Z" --changes - <<'EOF'
{
  "pr-acme-service-10": {
    "choices": ["告知後にマージする", "今は見送る"],
    "recommendedChoice": "告知後にマージする",
    "choiceBindings": {
      "告知後にマージする": {"action": "merge", "target": "acme/service#10"}
    },
    "detail": "おすすめ: 告知後にマージする\n根拠: CI 全緑・PR #10 diff 確認済み\n読んだもの: https://github.com/acme/service/pull/10"
  }
}
EOF
)"
check "E2E Step2: 選択肢書き換え（update）が通り、古い choiceBindings キーが消え userMovedAt が保全される" \
  "$(apply_write_db_batch "$w2")|$(jq -r '[(.choiceBindings | keys | join(",")), .userMovedAt] | join("|")' "$WORK/board/items/pr-acme-service-10.json")" \
  "applied|告知後にマージする|2026-12-14T10:01:00Z"

# Step 3: ユーザーが実 board.html の saveReply JS ロジックを通して回答（証跡 URL を replyNote に添付）
if command -v node >/dev/null 2>&1; then
  python3 -B - "$ROOT/skills/board/assets/board.html" "$WORK/board-script.js" <<'PY'
import re, sys
html = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"<script>\n(.*)\n</script>", html, re.S)
assert m, "script tag not found in board.html"
open(sys.argv[2], "w", encoding="utf-8").write(m.group(1))
PY
  node - "$WORK/board-script.js" "$WORK/board/items/pr-acme-service-10.json" <<'NODE'
const fs = require("fs");
const vm = require("vm");
const scriptCode = fs.readFileSync(process.argv[2], "utf8");
const itemPath = process.argv[3];
const docData = JSON.parse(fs.readFileSync(itemPath, "utf8"));

function El(tag){
  this.tagName = String(tag).toUpperCase();
  this.className = ""; this.id = ""; this.style = {}; this.attrs = {};
  this.children = []; this.listeners = {}; this.open = false; this.disabled = false;
  this.draggable = false; this.value = ""; this.placeholder = ""; this._text = "";
  const self = this;
  this.classList = {
    add(c){ const p = self.className ? self.className.split(/\s+/) : []; if(!p.includes(c)) p.push(c); self.className = p.join(" "); },
    remove(c){ self.className = (self.className ? self.className.split(/\s+/) : []).filter(x => x && x !== c).join(" "); }
  };
  this.focus = function(){};
}
Object.defineProperty(El.prototype, "textContent", {
  get(){ return this.tagName === "#TEXT" ? this._text : this.children.map(c => c.textContent).join(""); },
  set(v){ this._text = String(v == null ? "" : v); this.children = []; if(this.tagName !== "#TEXT" && this._text !== ""){ const t = new El("#text"); t._text = this._text; this.children.push(t); } }
});
El.prototype.appendChild = function(c){ this.children.push(c); return c; };
El.prototype.setAttribute = function(k, v){ this.attrs[k] = String(v); if(k === "hidden") this.hidden = true; };
El.prototype.removeAttribute = function(k){ delete this.attrs[k]; if(k === "hidden") this.hidden = false; };
El.prototype.getAttribute = function(k){ return Object.prototype.hasOwnProperty.call(this.attrs, k) ? this.attrs[k] : null; };
El.prototype.addEventListener = function(ev, fn){ (this.listeners[ev] = this.listeners[ev] || []).push(fn); };
El.prototype.trigger = function(ev, arg){ (this.listeners[ev] || []).slice().forEach(fn => fn(arg || {preventDefault(){}, dataTransfer:{setData(){}}})); };
El.prototype.contains = function(o){ return this === o || this.children.some(c => c.contains && c.contains(o)); };
function walk(r, p, a){ a = a || []; if(p(r)) a.push(r); (r.children || []).forEach(c => walk(c, p, a)); return a; }

const byId = {};
function mk(tag, id, attrs){
  const e = new El(tag);
  if(id){ e.id = id; byId[id] = e; }
  if(attrs) Object.keys(attrs).forEach(k => k === "className" ? (e.className = attrs[k]) : k === "open" ? (e.open = attrs[k]) : e.setAttribute(k, attrs[k]));
  return e;
}
const body = mk("body", "");
const folds = [mk("details", "", {className:"fold","data-key":"you",open:true}), mk("details", "", {className:"fold","data-key":"waiting",open:true}), mk("details", "", {className:"fold","data-key":"done",open:false})];
const drops = [mk("ul", "col-you", {className:"drop","data-hold":"0"}), mk("ul", "col-hold", {className:"drop","data-hold":"1"})];
mk("span", "status"); mk("button", "help-toggle", {"aria-expanded":"false","aria-controls":"help-drawer"});
mk("aside", "help-drawer", {hidden:""}); mk("button", "help-close"); byId["help-drawer"].appendChild(byId["help-close"]);
mk("div", "receipt", {hidden:""}); mk("span", "n-you"); mk("div", "order-bar", {hidden:""}); mk("button", "order-reset");
mk("span", "n-hold"); mk("div", "hold-sep"); mk("span", "n-waiting"); mk("ul", "col-waiting"); mk("span", "n-done"); mk("ul", "col-done");
folds.concat(drops).forEach(e => body.appendChild(e));

function SyncThen(v, e, isErr){ this._v = v; this._e = e; this._isErr = !!isErr; }
SyncThen.prototype.then = function(ok, err){ try { return this._isErr ? (err ? new SyncThen(err(this._e)) : this) : (ok ? new SyncThen(ok(this._v)) : this); } catch(ex){ return new SyncThen(null, ex, true); } };
SyncThen.prototype.catch = function(err){ return this.then(null, err); };

let snapCb = null;
const docs = {"pr-acme-service-10": docData};
function emit(){ if(snapCb) snapCb({docs: Object.keys(docs).map(id => ({id, data: () => JSON.parse(JSON.stringify(docs[id]))}))}); }
const db = {
  collection(name){
    return {
      onSnapshot(cb){ if(name === "items"){ snapCb = cb; emit(); } else cb({docs: []}); },
      doc(id){
        return {
          update(patch){
            Object.assign(docs[id], JSON.parse(JSON.stringify(patch)));
            docs[id].repliedAt = "2026-12-14T10:05:00Z";
            if(Array.isArray(docs[id].replies) && docs[id].replies.length > 0){
              docs[id].replies[docs[id].replies.length - 1].repliedAt = "2026-12-14T10:05:00Z";
            }
            emit();
            return new SyncThen(true);
          }
        };
      }
    };
  }
};
const ctx = {
  setTimeout: () => 1, clearTimeout: () => {}, setInterval: () => 1,
  localStorage: {getItem: () => null, setItem: () => {}},
  document: {
    body, hidden: false, activeElement: null, listeners: {},
    getElementById: id => byId[id] || null,
    createElement: tag => new El(tag),
    createTextNode: s => { const t = new El("#text"); t._text = String(s); return t; },
    addEventListener(ev, fn){ (this.listeners[ev] = this.listeners[ev] || []).push(fn); },
    querySelectorAll: sel => sel === ".drop" ? drops.slice() : sel === ".fold[data-key]" ? folds.slice() : []
  },
  window: {claude: {use: cap => new SyncThen(cap === "db" ? db : null)}}
};
vm.runInNewContext(scriptCode, ctx);
const row = byId["col-you"].children[0];
walk(row, x => x.tagName === "BUTTON" && x.textContent === "告知後にマージする")[0].trigger("click");
const ta = walk(row, x => x.tagName === "TEXTAREA")[0];
ta.value = "https://chat.example.com/archives/C01/p1797247847662489";
ta.trigger("input");
walk(row, x => x.tagName === "BUTTON" && x.textContent === "Save reply")[0].trigger("click");
fs.writeFileSync(itemPath, JSON.stringify(docs["pr-acme-service-10"], null, 2));
NODE
else
  python3 -B - "$WORK/board/items/pr-acme-service-10.json" <<'PY'
import json, sys
cur = json.load(open(sys.argv[1], encoding="utf-8"))
at, rid, reply = "2026-12-14T10:05:00Z", "r_e2e_1", "告知後にマージする"
note = "https://chat.example.com/archives/C01/p1797247847662489"
entry = {"replyId": rid, "askVersion": cur.get("askVersion", ""), "repliedAt": at, "reply": reply, "replyNote": note, "state": cur.get("state", ""), "detail": cur.get("detail", ""), "choices": cur.get("choices", []), "links": cur.get("links", []), "recommendedChoice": cur.get("recommendedChoice", ""), "stopReason": cur.get("stopReason", "")}
cur.update({"reply": reply, "replyNote": note, "repliedAt": at, "replyId": rid, "replies": [entry]})
json.dump(cur, open(sys.argv[1], "w", encoding="utf-8"), ensure_ascii=False, indent=2)
PY
fi

# Step 4: 窓口が board pending --plan → セッション間 send_message & 個人メモ gh issue comment が無停止で通る
plan_json="$(python3 -B "$YT" board pending --board "$WORK/board" --plan)"
msg_dec="$(run_stop_gate '{"tool_name":"mcp__claude-code-remote__send_message","tool_input":{"session_id":"session_worker_10","message":"YOUR TURN!!! の pr-acme-service-10 に返事がある"},"cwd":"/tmp"}')"
memo_dec="$(run_stop_gate "$(jq -nc --arg cwd "$WORK/repo" '{tool_name:"Bash",cwd:$cwd,tool_input:{command:"gh issue comment 23 -R me/private-notes --body \"progress memo\""}}')")"
check "E2E Step4: pending --plan が forward_session を返し、send_message と personalRepos メモが 0 停止で通る" \
  "$(jq -r '.items[0].route' <<<"$plan_json")|${msg_dec}|${memo_dec}" \
  "forward_session|passthrough|passthrough"

# Step 5: 差分が変わった head（SHA_TAMPER）では古い state からの grant が止まり、Update branch で 3-dot 正規化 diff 不変の新 head（SHA_UPDATED）では通る
jq --arg h "$SHA_TAMPER" '.head = $h' "$WORK/gh-state.json" >"$WORK/gh-state.tmp" && mv "$WORK/gh-state.tmp" "$WORK/gh-state.json"
tamper_grant_rc=0
python3 -B "$YT" approval grant --from-board "$WORK/board/items/pr-acme-service-10.json" >/dev/null 2>&1 || tamper_grant_rc=$?
jq --arg h "$SHA_UPDATED" '.head = $h' "$WORK/gh-state.json" >"$WORK/gh-state.tmp" && mv "$WORK/gh-state.tmp" "$WORK/gh-state.json"
grant_json="$(python3 -B "$YT" approval grant --from-board "$WORK/board/items/pr-acme-service-10.json")"
rec_cmd="$(jq -r '.ops[0].command' <<<"$grant_json")"
check "E2E Step5: 差分改変 head は grant が止まり、Update branch（3-dot 正規化 diff 不変）の新 head では squash コマンドを返す" \
  "$([ "$tamper_grant_rc" -ne 0 ] && echo blocked || echo leaked)|$(jq -r '[.granted != "", (.ops[0].command | endswith("--squash --match-head-commit '"$SHA_UPDATED"'"))] | join("|")' <<<"$grant_json")" \
  "blocked|true|true"

# Step 6: update-branch 後の head（3-dot diff 不変）で allow、別 PreToolUse フックの deny では未実行に戻って再実行でき、PostToolUse で実行済みになり再送は止まる
TP="$WORK/worker-transcript.jsonl"
: >"$TP"
p_pre_deny="$(jq -nc --arg cwd "$WORK/repo" --arg tp "$TP" --arg cmd "$rec_cmd" \
  '{tool_name:"Bash",tool_use_id:"toolu_e2e_predeny",transcript_path:$tp,cwd:$cwd,tool_input:{command:$cmd}}')"
first_allow_dec="$(run_stop_gate "$p_pre_deny")"
cat >>"$TP" <<'EOF'
{"type":"user","toolUseResult":"Error: PreToolUse:Bash hook error: downstream precondition check","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_e2e_predeny","is_error":true,"content":"PreToolUse:Bash hook error: downstream precondition check"}]}}
EOF
p_exec="$(jq -nc --arg cwd "$WORK/repo" --arg tp "$TP" --arg cmd "$rec_cmd" \
  '{tool_name:"Bash",tool_use_id:"toolu_e2e_ok",transcript_path:$tp,cwd:$cwd,tool_input:{command:$cmd}}')"
retry_allow_dec="$(run_stop_gate "$p_exec")"
python3 -B "$YT" hook stop-gate-post <<<"$p_exec" >/dev/null
op_state="$(jq -r '.ops[0].state' "$YOUR_TURN_APPROVAL_DIR"/*.json)"
replay_dec="$(run_stop_gate "$(jq -c '.tool_use_id = "toolu_e2e_replay"' <<<"$p_exec")")"
check "E2E Step6: diff 不変の新 head で allow・別 PreToolUse deny 後の再実行 allow・hook stop-gate-post で実行済み・再送 deny が成立する" \
  "${first_allow_dec}|${retry_allow_dec}|${op_state}|${replay_dec}" \
  "allow|allow|done|deny"

# Step 7: 完了後に handled: true & column: done を反映し、DB 状態と decisions-*.jsonl / retro insights --strict / retro reversals の計器精度を検証
w3="$(python3 -B "$YT" board writes --board "$WORK/board" --now "2026-12-14T10:10:00Z" --changes - <<'EOF'
{
  "pr-acme-service-10": {
    "column": "done",
    "ask": "マージ完了",
    "handled": true
  }
}
EOF
)"
check "E2E Step7a: 完了反映の board writes + board-guard が通り DB 上で column=done かつ handledAt=repliedAt になる" \
  "$(apply_write_db_batch "$w3")|$(jq -r '[.column, (.handledAt == .repliedAt and .handledAt != "")] | join("|")' "$WORK/board/items/pr-acme-service-10.json")" \
  "applied|done|true"

python3 -B "$YT" retro sync-decisions --board "$WORK/board" --state-dir "$YOUR_TURN_STATE_DIR" >/dev/null
ins_e2e="$(python3 -B "$YT" retro insights --state-dir "$YOUR_TURN_STATE_DIR" --since 2026-12-14 --now 2026-12-14T12:00:00Z --strict --json -)"
python3 -B "$YT" retro reversals --state-dir "$YOUR_TURN_STATE_DIR" --repo "$WORK/repo" --since 2026-12-14 --today 2026-12-14 --json "$WORK/rev.json" >/dev/null
check "E2E Step7b: decisions が 1 件のみ clean 採用（adopted_modified=0・未解決=0）で記録され links と since が保全される" \
  "$(jq -r '[.total, .health.ok, .overall.counts.adopted_clean, .overall.counts.adopted_modified, (.steeringExamples|length)] | join("|")' <<<"$ins_e2e")|$(jq -r '[.since, .overall.adopted, .health.adoptedClean, .health.adoptedModified] | join("|")' "$WORK/rev.json")|$(jq -r '.links[0]' "$YOUR_TURN_STATE_DIR/decisions-2026-12.jsonl")" \
  "1|true|1|0|0|2026-12-14|1|1|0|https://github.com/acme/service/pull/10"

exit "$FAILED"
