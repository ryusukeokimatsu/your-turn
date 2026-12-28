#!/bin/bash
#
# board.html のスキーマ整合・XSS 防止契約の静的検査と、インライン JS の状態遷移テスト。
#   bash skills/board/scripts/board-html.test.sh
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../../.." && pwd)"
HTML="$DIR/../assets/board.html"
BOARD_PY="$ROOT/scripts/yt/board.py"
DECISIONS_PY="$ROOT/scripts/yt/decisions.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
FAILED=0

check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

# --- 1. スキーマ・DOM ID・XSS 防止契約の静的検査
static_out="$(python3 - "$HTML" "$BOARD_PY" "$DECISIONS_PY" "$WORK/script.js" <<'PY'
import ast
import re
import sys

html_path, board_py_path, decisions_py_path, out_js = sys.argv[1:5]
with open(html_path, encoding="utf-8") as f:
    html = f.read()
with open(board_py_path, encoding="utf-8") as f:
    board_py = f.read()
with open(decisions_py_path, encoding="utf-8") as f:
    decisions_py = f.read()

scripts = re.findall(r"<script>([\s\S]*?)</script>", html)
if len(scripts) != 1:
    print(f"script_count={len(scripts)}")
    sys.exit(0)
js = scripts[0]
with open(out_js, "w", encoding="utf-8") as f:
    f.write(js)

html_without_script = re.sub(r"<script>[\s\S]*?</script>", "", html)
dom_ids = set(re.findall(r'\bid="([^"]+)"', html_without_script))
queried_ids = set(re.findall(r'getElementById\("([^"]+)"\)', js))
cols_m = re.search(r"var\s+COLS\s*=\s*\[([^\]]+)\]", js)
cols = [x.strip().strip('"') for x in cols_m.group(1).split(",")] if cols_m else []
for c in cols:
    queried_ids.add(f"col-{c}")
    queried_ids.add(f"n-{c}")
missing_ids = sorted(queried_ids - dom_ids)

unsafe = re.findall(r"\b(?:innerHTML|outerHTML|insertAdjacentHTML|eval)\b|document\.write\s*\(", js)

tree = ast.parse(board_py)
forbidden = set()
clear_keys = set()
for node in tree.body:
    if isinstance(node, ast.Assign):
        for t in node.targets:
            if isinstance(t, ast.Name) and t.id == "FORBIDDEN":
                forbidden = set(ast.literal_eval(node.value))
            elif isinstance(t, ast.Name) and t.id == "CLEAR":
                clear_keys = set(ast.literal_eval(node.value).keys())

reply_fields = {"reply", "replyNote", "repliedAt", "replies"}
reply_contract_ok = reply_fields.issubset(forbidden) and all(
    re.search(r"\b" + re.escape(k) + r"\b", js) for k in reply_fields
)
clear_contract_ok = {"choices", "links", "detail", "hold", "doneBy"}.issubset(clear_keys)
# 並べ順: ページが読む rank・rankReason は Claude が書き、聞き方が変われば空にする。userRank はユーザーが書く欄なので Claude は書かない
rank_contract_ok = ({"rank", "rankReason"}.issubset(clear_keys) and {"userAfter", "userMovedAt"}.issubset(forbidden)
                    and all(re.search(r"\b" + k + r"\b", js) for k in ("rank", "rankReason", "userAfter", "userMovedAt")))

tags_m = re.search(r"var\s+TAGS\s*=\s*\{([\s\S]*?)\};", js)
tag_keys = set(re.findall(r'"([^"]+)"\s*:', tags_m.group(1))) if tags_m else set()
rec_words = {"おすすめ", "推奨", "recommended", "recommendation"}
rec_in_decisions = all(w in decisions_py.lower() for w in rec_words)
rec_contract_ok = rec_words.issubset({k.lower() for k in tag_keys}) and rec_in_decisions

help_aside = re.search(r'<aside\b[^>]*id="help-drawer"[^>]*>', html_without_script)
help_html_ok = bool(
    re.search(r'<button\b[^>]*id="help-toggle"[^>]*aria-expanded="false"[^>]*aria-controls="help-drawer"', html_without_script)
    and help_aside and re.search(r'(?:^|\s)hidden(?:$|\s|=|>)', help_aside.group(0))
    and 'id="help-close"' in html_without_script
)

print("script_count=1")
print("missing_ids=" + (",".join(missing_ids) if missing_ids else "none"))
print("cols=" + ",".join(cols))
print("unsafe=" + (",".join(unsafe) if unsafe else "none"))
print("reply_contract=" + ("ok" if reply_contract_ok else "ng"))
print("clear_contract=" + ("ok" if clear_contract_ok else "ng"))
print("rank_contract=" + ("ok" if rank_contract_ok else "ng"))
print("rec_contract=" + ("ok" if rec_contract_ok else "ng"))
print("help_html=" + ("ok" if help_html_ok else "ng"))
# PROCESSING の欄（sentAt・sentRepliedAt）は窓口の board mark-sent だけが書く。ページのコードでは読むだけにする（キーとして書く・代入する行を置かない）
js_code = "\n".join(l for l in js.splitlines() if not l.strip().startswith("//"))
hub_writes = re.findall(r"""(?:["']?\b(?:sentAt|sentRepliedAt)\b["']?\s*:(?!:)|\.(?:sentAt|sentRepliedAt)\s*=(?!=)|\[\s*["'](?:sentAt|sentRepliedAt)["']\s*\]\s*=(?!=))""", js_code)
print("hub_field_writes=" + str(len(hub_writes)))
PY
)"

val_of() { sed -n "s/^$1=//p" <<<"$static_out"; }
check "board.html にインライン script が 1 つある" "$(val_of script_count)" "1"
check "JS が参照する DOM ID がすべて HTML に存在する" "$(val_of missing_ids)" "none"
check "COLS が you,waiting,done の 3 列である" "$(val_of cols)" "you,waiting,done"
check "innerHTML 等の危険な DOM 挿入を使わない" "$(val_of unsafe)" "none"
check "返事欄 4 キーが board.py の FORBIDDEN に含まれ JS 側でも使われている" "$(val_of reply_contract)" "ok"
check "聞き方のクリア対象欄が board.py の CLEAR と整合する" "$(val_of clear_contract)" "ok"
check "rank・rankReason が board.py の CLEAR に、userAfter・userMovedAt が FORBIDDEN にあり、JS 側でも使われている" "$(val_of rank_contract)" "ok"
check "おすすめ見出し語が decisions.py と一致する" "$(val_of rec_contract)" "ok"
check "実 HTML の Help ドロワー初期属性（hidden・aria-expanded・aria-controls）が正しい" "$(val_of help_html)" "ok"
check "ページのコードは PROCESSING の欄（sentAt・sentRepliedAt）を書かない（窓口の board mark-sent だけが書く）" "$(val_of hub_field_writes)" "0"

# --- 2. ミニ DOM ハーネスによるデータ変換・状態遷移の実働検証
cat >"$WORK/harness.js" <<'JS'
var __GLOBAL = (function(){ return this; })();
var __OUT = [];
var __TIMERS = [];
__GLOBAL.setTimeout = function(fn){ __TIMERS.push(fn); return __TIMERS.length; };
__GLOBAL.clearTimeout = function(){};
__GLOBAL.setInterval = function(){ return 1; };

function __El(tag){
  this.tagName = String(tag).toUpperCase();
  this.className = "";
  this.id = "";
  this.style = {};
  this.attrs = {};
  this.children = [];
  this.listeners = {};
  this.open = false;
  this.disabled = false;
  this.draggable = false;
  this.value = "";
  this.placeholder = "";
  this.href = "";
  this.target = "";
  this.rel = "";
  this.title = "";
  this._text = "";
  this._focusCount = 0;
  this.focus = function(){ this._focusCount++; };
  this._scrolled = 0;
  this.scrollIntoView = function(){ this._scrolled++; };
  var self = this;
  this.classList = {
    add: function(c){
      var parts = self.className ? self.className.split(/\s+/) : [];
      if(parts.indexOf(c) < 0) parts.push(c);
      self.className = parts.join(" ");
    },
    remove: function(c){
      var parts = self.className ? self.className.split(/\s+/) : [];
      self.className = parts.filter(function(x){ return x && x !== c; }).join(" ");
    }
  };
}
Object.defineProperty(__El.prototype, "textContent", {
  get: function(){
    if(this.tagName === "#TEXT") return this._text;
    return this.children.map(function(c){ return c.textContent; }).join("");
  },
  set: function(v){
    this._text = String(v === undefined || v === null ? "" : v);
    this.children = [];
    if(this.tagName !== "#TEXT" && this._text !== ""){
      var tn = new __El("#text");
      tn._text = this._text;
      this.children.push(tn);
    }
  }
});
__El.prototype.appendChild = function(c){ this.children.push(c); return c; };
__El.prototype.setAttribute = function(k, v){ this.attrs[k] = String(v); if(k === "hidden") this.hidden = true; };
__El.prototype.removeAttribute = function(k){ delete this.attrs[k]; if(k === "hidden") this.hidden = false; };
__El.prototype.getAttribute = function(k){ return Object.prototype.hasOwnProperty.call(this.attrs, k) ? this.attrs[k] : null; };
__El.prototype.addEventListener = function(ev, fn){ (this.listeners[ev] = this.listeners[ev] || []).push(fn); };
__El.prototype.trigger = function(ev, arg){
  (this.listeners[ev] || []).slice().forEach(function(fn){ fn(arg || {preventDefault: function(){}, dataTransfer: {setData: function(){}}}); });
};
__El.prototype.contains = function(other){
  if(this === other) return true;
  return this.children.some(function(c){ return c.contains && c.contains(other); });
};

function __walk(root, pred, acc){
  acc = acc || [];
  if(pred(root)) acc.push(root);
  (root.children || []).forEach(function(c){ __walk(c, pred, acc); });
  return acc;
}

var __BY_ID = {};
function __mk(tag, id, attrs){
  var e = new __El(tag);
  if(id){ e.id = id; __BY_ID[id] = e; }
  if(attrs){ Object.keys(attrs).forEach(function(k){
    if(k === "className") e.className = attrs[k];
    else if(k === "open") e.open = attrs[k];
    else e.setAttribute(k, attrs[k]);
  }); }
  return e;
}

var __BODY = __mk("body", "");
var __FOLDS = [
  __mk("details", "", {className: "fold", "data-key": "you", open: true}),
  __mk("details", "", {className: "fold", "data-key": "waiting", open: true}),
  __mk("details", "", {className: "fold", "data-key": "done", open: false})
];
var __DROPS = [
  __mk("ul", "col-you", {className: "drop", "data-hold": "0"}),
  __mk("ul", "col-hold", {className: "drop", "data-hold": "1"})
];
__mk("span", "status");
__mk("button", "help-toggle", {"aria-expanded": "false", "aria-controls": "help-drawer"});
__mk("aside", "help-drawer", {"hidden": ""});
__mk("button", "help-close");
__BY_ID["help-drawer"].appendChild(__BY_ID["help-close"]);
__mk("div", "receipt", {"hidden": ""});
__mk("span", "n-you");
__mk("div", "order-bar", {"hidden": ""});
__mk("button", "order-reset");
__mk("span", "n-hold");
__mk("div", "hold-sep");
__mk("span", "n-waiting");
__mk("ul", "col-waiting");
__mk("span", "n-done");
__mk("ul", "col-done");
__FOLDS.concat(__DROPS).forEach(function(e){ __BODY.appendChild(e); });

var __STORE = {};
__GLOBAL.localStorage = {
  getItem: function(k){ return Object.prototype.hasOwnProperty.call(__STORE, k) ? __STORE[k] : null; },
  setItem: function(k, v){ __STORE[k] = String(v); }
};

__GLOBAL.document = {
  body: __BODY,
  hidden: false,
  activeElement: null,
  listeners: {},
  getElementById: function(id){ return __BY_ID[id] || null; },
  createElement: function(tag){ return new __El(tag); },
  createTextNode: function(s){ var t = new __El("#text"); t._text = String(s); return t; },
  addEventListener: function(ev, fn){ (this.listeners[ev] = this.listeners[ev] || []).push(fn); },
  trigger: function(ev, arg){ (this.listeners[ev] || []).slice().forEach(function(fn){ fn(arg); }); },
  querySelectorAll: function(sel){
    if(sel === ".drop") return __DROPS.slice();
    if(sel === ".fold[data-key]") return __FOLDS.slice();
    if(sel === ".drop.over") return __DROPS.filter(function(d){ return /\bover\b/.test(d.className); });
    return [];
  }
};

function __SyncThen(val, err, isErr){
  this._v = val; this._e = err; this._isErr = !!isErr;
}
__SyncThen.prototype.then = function(onOk, onErr){
  try {
    if(this._isErr){ return onErr ? new __SyncThen(onErr(this._e)) : this; }
    return onOk ? new __SyncThen(onOk(this._v)) : this;
  } catch(ex){ return new __SyncThen(null, ex, true); }
};
__SyncThen.prototype.catch = function(onErr){ return this.then(null, onErr); };

var __DOCS = {};
var __PATCHES = [];
var __COLLECTIONS = [];
var __SNAP_CB = null;
var __FAIL_NEXT_UPDATE = false; // true にすると、次の 1 回の update を失敗させる
var __DEFER_NEXT_UPDATE = false; // true にすると、次の 1 回の update の反映（snapshot）を __DEFERRED() まで遅らせる
var __DEFERRED = null;
function __emitSnap(){
  if(!__SNAP_CB) return;
  var docs = Object.keys(__DOCS).map(function(id){
    var copy = JSON.parse(JSON.stringify(__DOCS[id]));
    return {id: id, data: function(){ return copy; }};
  });
  __SNAP_CB({docs: docs});
}
var __DB = {
  collection: function(name){
    __COLLECTIONS.push(name);
    var isItems = name === "items";
    return {
      onSnapshot: function(cb){ if(isItems) __SNAP_CB = cb; else cb({docs: []}); },
      doc: function(id){
        return {
          update: function(patch){
            if(!isItems) return new __SyncThen(null, {code: "wrong-collection"}, true);
            if(__FAIL_NEXT_UPDATE){ __FAIL_NEXT_UPDATE = false; return new __SyncThen(null, {code: "unavailable"}, true); }
            if(__DEFER_NEXT_UPDATE){
              __DEFER_NEXT_UPDATE = false;
              __PATCHES.push({id: id, patch: JSON.parse(JSON.stringify(patch))});
              __DEFERRED = function(){ var c = __DOCS[id] || (__DOCS[id] = {}); Object.keys(patch).forEach(function(k){ c[k] = patch[k]; }); __emitSnap(); };
              return new __SyncThen(true);
            }
            __PATCHES.push({id: id, patch: JSON.parse(JSON.stringify(patch))});
            var cur = __DOCS[id] || (__DOCS[id] = {});
            Object.keys(patch).forEach(function(k){ cur[k] = patch[k]; });
            __emitSnap();
            return new __SyncThen(true);
          }
        };
      }
    };
  }
};
var __ROOM_SENT = [];
var __ROOM = {
  canSendToClaudeSession: function(){ return new __SyncThen(typeof __ROOM_CAN !== "undefined" ? __ROOM_CAN : "available"); },
  sendToClaudeSession: function(data, opts){ __ROOM_SENT.push({data: JSON.parse(JSON.stringify(data)), opts: JSON.parse(JSON.stringify(opts))}); return new __SyncThen(true); }
};
__GLOBAL.window = {
  claude: { use: function(cap){ return new __SyncThen(cap === "db" ? __DB : (cap === "room" ? __ROOM : null)); } },
  location: {hash: typeof __HASH !== "undefined" ? __HASH : ""},
  listeners: {},
  addEventListener: function(ev, fn){ (this.listeners[ev] = this.listeners[ev] || []).push(fn); },
  trigger: function(ev){ (this.listeners[ev] || []).slice().forEach(function(fn){ fn({}); }); }
};
JS

cat "$WORK/harness.js" "$WORK/script.js" >"$WORK/runner.js"
cat >>"$WORK/runner.js" <<'JS'
function __assert(name, actual, expected){
  var a = String(actual), e = String(expected);
  __OUT.push((a === e ? "OK\t" : "NG\t") + name + "\t" + a + "\t" + e);
}
function __buttons(root, label){
  return __walk(root, function(x){ return x.tagName === "BUTTON" && x.textContent === label; });
}

var origTodoDetail = "おすすめ: **マージする**\n根拠: `CI` 通過 <img src=x onerror=alert(1)>";
var origTodoState = "abc1234:main:ready";
var nowIso = new Date().toISOString();
__DOCS = {
  "todo-1": {
    title: "PR #1",
    url: "https://github.com/o/r/pull/1",
    links: ["javascript:alert(1)", {label: "Spec", url: "https://example.com/spec"}],
    ask: "マージするか",
    detail: origTodoDetail,
    choices: ["マージする", "待つ"],
    state: origTodoState,
    updatedAt: nowIso
  },
  "hold-1": {
    title: "保留案件",
    column: "you",
    hold: true,
    ask: "来週決める",
    updatedAt: nowIso
  },
  "replied-1": {
    title: "回答済み案件",
    column: "you",
    ask: "確認",
    reply: "進める",
    replyNote: "",
    repliedAt: "2026-12-06T02:00:00Z",
    handledAt: "2026-12-06T01:00:00Z",
    replies: [
      {repliedAt: "2026-12-06T01:00:00Z", reply: "前", replyNote: "", state: "s0"},
      {repliedAt: "2026-12-06T02:00:00Z", reply: "進める", replyNote: "", state: "s1"}
    ],
    updatedAt: nowIso
  },
  "wait-1": {
    title: "CI 待ち",
    column: "waiting",
    ask: "bot レビュー待ち",
    waitFor: "https://github.com/o/r/pull/2",
    choices: ["マージする", "待つ"],
    domain: "pr_merge",
    stopReason: "irreversible",
    reply: "マージする",
    repliedAt: "2026-12-01T00:00:00Z",
    handledAt: "2026-12-01T00:00:00Z",
    replies: [{repliedAt: "2026-12-01T00:00:00Z", reply: "マージする", replyNote: ""}],
    updatedAt: nowIso
  },
  "done-today": {
    title: "今日完了",
    column: "done",
    doneBy: "user",
    repliedAt: nowIso,
    handledAt: nowIso,
    updatedAt: nowIso
  },
  "done-old": {
    title: "過去完了",
    column: "done",
    updatedAt: "2020-01-01T00:00:00Z"
  },
  "_receipt": {
    sources: [
      {name: "GitHub PRs", status: "ok", found: 3, placed: 3},
      {name: "Slack", status: "unverified", found: 0, placed: 0, reason: "token expired"}
    ],
    updatedAt: nowIso
  }
};
__emitSnap();

__assert("収集レシート _receipt は TODO 件数に混ざらずヘッダ下に表示され未確認ソースを強調する",
  __BY_ID["n-you"].textContent + "|" + (__BY_ID["receipt"].textContent.indexOf("GitHub PRs 3 \u2192 3") >= 0) + "|" + (__BY_ID["receipt"].textContent.indexOf("Slack: unverified (token expired)") >= 0),
  "1|true|true");
__assert("収集レシートは 1 行目に見つけた数と載せた数の説明、2 行目に発生源ごとの数を出す",
  __BY_ID["receipt"].children.length + "|" + __BY_ID["receipt"].children[0].textContent + "|" + __BY_ID["receipt"].children[1].textContent,
  "2|Synced just now \u2014 found \u2192 on board:|GitHub PRs 3 \u2192 3 \u00b7 Slack: unverified (token expired)");

__assert("TODO 件数は未回答かつ非保留のみ数える", __BY_ID["n-you"].textContent, "1");
__assert("ON HOLD 件数を分離して数える", __BY_ID["n-hold"].textContent, "1");
__assert("WAITING 件数を数える", __BY_ID["n-waiting"].textContent, "1");
__assert("DONE 件数は今日更新分のみ数える", __BY_ID["n-done"].textContent, "1");

var todoRow = __BY_ID["col-you"].children[0];
var tags = __walk(todoRow, function(x){ return /\bt-ok\b/.test(x.className || ""); });
__assert("おすすめ行の先頭に t-ok タグ装飾が付く", tags.length, "1");
var imgs = __walk(todoRow, function(x){ return x.tagName === "IMG"; });
__assert("detail 内の HTML タグは要素化せずテキストのまま出す", imgs.length + ":" + (todoRow.textContent.indexOf("<img") >= 0), "0:true");
var anchors = __walk(todoRow, function(x){ return x.tagName === "A"; });
__assert("javascript: スキームを除外し https:// リンクだけ描画する", anchors.map(function(a){ return a.href; }).join(","), "https://github.com/o/r/pull/1,https://example.com/spec");

var mergeBtn = __buttons(todoRow, "マージする")[0];
mergeBtn.trigger("click");
var ta = __walk(todoRow, function(x){ return x.tagName === "TEXTAREA"; })[0];
ta.value = "よろしく";
ta.trigger("input");
__buttons(todoRow, "Save reply")[0].trigger("click");
var p1 = __PATCHES[__PATCHES.length - 1];
__assert("購読・更新対象のコレクションが items である", __COLLECTIONS.join(","), "items");
__assert("Save reply が選択肢・補足・当時の state/detail/choices/links 履歴を保存し updatedAt を変えない",
  [
    p1.id,
    p1.patch.reply,
    p1.patch.replyNote,
    p1.patch.replies.length,
    p1.patch.replies[0].state === origTodoState,
    p1.patch.replies[0].detail === origTodoDetail,
    p1.patch.replies[0].choices.join("/"),
    Array.isArray(p1.patch.replies[0].links) && p1.patch.replies[0].links[1].url === "https://example.com/spec",
    p1.patch.updatedAt === undefined
  ].join("|"),
  "todo-1|マージする|よろしく|1|true|true|マージする/待つ|true|true");
__assert("返信保存後は REPLIED に移り TODO 件数が 0 になる", __BY_ID["n-you"].textContent, "0");
var repliedRows = __walk(__BY_ID["col-you"], function(x){ return x.tagName === "LI" && x.textContent.indexOf("回答済み案件") >= 0; });
__buttons(repliedRows[0], "Undo reply")[0].trigger("click");
var pUndo = __PATCHES[__PATCHES.length - 1];
__assert("Undo reply で処理済みの handledAt まで巻き戻り未処理返信が消える",
  [pUndo.id, pUndo.patch.reply, pUndo.patch.repliedAt, pUndo.patch.replies.length].join("|"),
  "replied-1||2026-12-06T01:00:00Z|1");

var sendBtns = __walk(__BY_ID["col-you"], function(x){ return x.tagName === "BUTTON" && /^Send to Claude \(\d+\)$/.test(x.textContent); });
__assert("room で送れる表示では REPLIED に「Send to Claude (N)」を出す", sendBtns.length, "1");
sendBtns[0].trigger("click");
var sent = __ROOM_SENT[__ROOM_SENT.length - 1] || {data: {}, opts: {}};
__assert("「Send to Claude」は返事の中身を運ばず、項目 ID の一覧だけを deliver: send・attachPresence: false で送る",
  [sent.data.kind, Array.isArray(sent.data.items) && sent.data.items.indexOf("todo-1") >= 0, Object.keys(sent.data).sort().join(","), sent.opts.deliver, sent.opts.attachPresence].join("|"),
  "your-turn-replied|true|items,kind|send|false");

var holdRow = __BY_ID["col-hold"].children[0];
__buttons(holdRow, "Back to TODO")[0].trigger("click");
var pHold = __PATCHES[__PATCHES.length - 1];
__assert("保留解除で updatedAt を変えず hold=false と holdAt クリアのみを書き込む", pHold.id + ":" + pHold.patch.hold + ":" + pHold.patch.holdAt + ":" + Object.keys(pHold.patch).join(","), "hold-1:false::hold,holdAt");

var unheldRow = __BY_ID["col-you"].children[0];
var nBeforeWont = __PATCHES.length;
__buttons(unheldRow, "Won't do")[0].trigger("click");
__assert("Won't do は選択肢の 1 つで、押しただけでは保存しない", __PATCHES.length - nBeforeWont, "0");
__buttons(unheldRow, "Save reply")[0].trigger("click");
var pClose = __PATCHES[__PATCHES.length - 1];
__assert("Won't do を選んで Save reply すると、DONE に移さず「やらない」の返事として窓口に渡す（元の置き場を窓口が確かめる）",
  [pClose.id, pClose.patch.reply, pClose.patch.column === undefined, pClose.patch.doneBy === undefined, pClose.patch.handledAt === undefined].join("|"),
  "hold-1|やらない|true|true|true");
// --- 送る前の返事を Undo reply で TODO に戻しても、書いたメモは入力欄に残る（選択は外れる）
__DOCS["undo-note"] = {title: "メモを残す案件", column: "you", ask: "u", choices: ["A", "B"], updatedAt: nowIso};
__emitSnap();
function __undoNoteRow(){ return __walk(__BY_ID["col-you"], function(x){ return x.tagName === "LI" && x.textContent.indexOf("メモを残す案件") >= 0; })[0]; }
function __undoNoteTa(){ return __walk(__undoNoteRow(), function(x){ return x.tagName === "TEXTAREA"; })[0]; }
__buttons(__undoNoteRow(), "A")[0].trigger("click");
__undoNoteTa().value = "長いメモの文章";
__undoNoteTa().trigger("input");
__buttons(__undoNoteRow(), "Save reply")[0].trigger("click");
__buttons(__undoNoteRow(), "Undo reply")[0].trigger("click");
var pUndoNote = __PATCHES[__PATCHES.length - 1];
__assert("Undo reply で TODO に戻すと、返事の欄（reply・replyNote）は空に戻る",
  [pUndoNote.id, pUndoNote.patch.reply, pUndoNote.patch.replyNote, pUndoNote.patch.replies.length].join("|"), "undo-note|||0");
__assert("Undo reply で TODO に戻したあとも、直前のメモの文章が入力欄に残り、選んだ選択肢は外れる",
  [__undoNoteTa().value, __walk(__undoNoteRow(), function(x){ return x.tagName === "BUTTON" && x.className === "on"; }).length].join("|"),
  "長いメモの文章|0");
__DOCS["other-undo"] = {title: "別の更新", column: "you", ask: "x", updatedAt: nowIso};
__emitSnap();
__assert("Undo reply で残したメモは、別の項目の更新で描き直しても消えない", __undoNoteTa().value, "長いメモの文章");
__undoNoteTa().value = "長いメモの文章（直した）";
__undoNoteTa().trigger("input");
__buttons(__undoNoteRow(), "B")[0].trigger("click");
__buttons(__undoNoteRow(), "Save reply")[0].trigger("click");
var pResave = __PATCHES[__PATCHES.length - 1];
__assert("Undo reply のあとに保存し直すと、直したメモで返事が保存される",
  [pResave.id, pResave.patch.reply, pResave.patch.replyNote, pResave.patch.replies.length].join("|"), "undo-note|B|長いメモの文章（直した）|1");
// Undo reply が残したメモは、戻した状態のままの間だけ使う
__DOCS["undo-other-tab"] = {title: "別タブで答え直す案件", column: "you", ask: "u", choices: ["A"], updatedAt: nowIso};
__emitSnap();
function __otRow(){ return __walk(__BY_ID["col-you"], function(x){ return x.tagName === "LI" && x.textContent.indexOf("別タブで答え直す案件") >= 0; })[0]; }
function __otTa(){ return __walk(__otRow(), function(x){ return x.tagName === "TEXTAREA"; })[0]; }
__otTa().value = "前のメモ";
__otTa().trigger("input");
__buttons(__otRow(), "Save reply")[0].trigger("click");
__buttons(__otRow(), "Undo reply")[0].trigger("click");
var __otHist = __DOCS["undo-other-tab"].replies || [];
__DOCS["undo-other-tab"].reply = "";
__DOCS["undo-other-tab"].replyNote = "別タブのメモ";
__DOCS["undo-other-tab"].repliedAt = "2099-01-01T00:00:00.000Z";
__DOCS["undo-other-tab"].replyId = "r_other_tab";
__DOCS["undo-other-tab"].replies = __otHist.concat([{replyId: "r_other_tab", repliedAt: "2099-01-01T00:00:00.000Z", reply: "", replyNote: "別タブのメモ"}]);
__emitSnap();
__assert("Undo reply のあとに別の画面で同じ項目へ返事が保存されたら、取り消したメモより保存された返事を出す", __otTa().value, "別タブのメモ");
__DOCS["undo-fail"] = {title: "取り消しに失敗する案件", column: "you", ask: "u", choices: ["A"], updatedAt: nowIso};
__emitSnap();
function __ufRow(){ return __walk(__BY_ID["col-you"], function(x){ return x.tagName === "LI" && x.textContent.indexOf("取り消しに失敗する案件") >= 0; })[0]; }
function __ufTa(){ return __walk(__ufRow(), function(x){ return x.tagName === "TEXTAREA"; })[0]; }
__ufTa().value = "処理されるメモ";
__ufTa().trigger("input");
__buttons(__ufRow(), "Save reply")[0].trigger("click");
__FAIL_NEXT_UPDATE = true;
__buttons(__ufRow(), "Undo reply")[0].trigger("click");
__DOCS["undo-fail"].handledAt = __DOCS["undo-fail"].repliedAt;
__emitSnap();
__assert("Undo reply の書き込みに失敗したあと窓口が返事を処理したら、処理済みのメモを入力欄に残さない", __ufTa().value === "" ? "empty" : __ufTa().value, "empty");
__DOCS["undo-late"] = {title: "反映が遅れる案件", column: "you", ask: "u", choices: ["A"], updatedAt: nowIso};
__emitSnap();
function __ulRow(){ return __walk(__BY_ID["col-you"], function(x){ return x.tagName === "LI" && x.textContent.indexOf("反映が遅れる案件") >= 0; })[0]; }
function __ulTa(){ return __walk(__ulRow(), function(x){ return x.tagName === "TEXTAREA"; })[0]; }
__ulTa().value = "遅れても残るメモ";
__ulTa().trigger("input");
__buttons(__ulRow(), "Save reply")[0].trigger("click");
__DEFER_NEXT_UPDATE = true;
__buttons(__ulRow(), "Undo reply")[0].trigger("click");
__DOCS["other-late"] = {title: "先に届く別の更新", column: "you", ask: "x", updatedAt: nowIso};
__emitSnap();
__DEFERRED();
__assert("Undo reply の反映より先に別の項目の更新が届いても、TODO に戻った入力欄にメモが残る", __ulTa().value, "遅れても残るメモ");
// --- WAITING の項目への補足: 保存でき、REPLIED にまとまり、Send to Claude で窓口に届く
var waitRow = __BY_ID["col-waiting"].children.filter(function(li){ return li.textContent.indexOf("CI 待ち") >= 0; })[0];
var wta = __walk(waitRow, function(x){ return x.tagName === "TEXTAREA"; })[0];
__assert("WAITING の項目は選択肢のボタンを出さない（前の選択で同じ操作をもう一度承認させない）", __buttons(waitRow, "マージする").length, "0");
// 開いたあとに待ち先が変わった項目は、古い画面から保存しない
var staleSave = __buttons(waitRow, "Save reply")[0];
wta.value = "古い待ち先への言づて";
wta.trigger("input");
var nPatchBefore = __PATCHES.length;
__DOCS["wait-1"].waitFor = "https://github.com/o/r/pull/3";
__emitSnap();
staleSave.trigger("click");
__assert("開いたあとに WAITING の待ち先が変わったら、古い画面からの補足を保存しない", __PATCHES.length - nPatchBefore, "0");
waitRow = __BY_ID["col-waiting"].children.filter(function(li){ return li.textContent.indexOf("CI 待ち") >= 0; })[0];
wta = __walk(waitRow, function(x){ return x.tagName === "TEXTAREA"; })[0];
__assert("WAITING の補足欄は窓口への言づてと分かる案内を出す", /^Note for Claude/.test(wta.placeholder), "true");
var nPatchRedraw = __PATCHES.length;
__buttons(waitRow, "Save reply")[0].trigger("click");
__assert("待ち先が変わる前に書いた下書きは、再描画後の新しい画面でも 1 回目は保存せずに読み直しを促す", __PATCHES.length - nPatchRedraw, "0");
wta.value = "先方に催促して";
wta.trigger("input");
__buttons(waitRow, "Save reply")[0].trigger("click");
var pWait = __PATCHES[__PATCHES.length - 1];
__assert("WAITING の項目で Save reply が補足だけを保存する（選択は空、列は WAITING のまま）",
  [pWait.id, pWait.patch.reply, pWait.patch.replyNote, pWait.patch.column === undefined].join("|"), "wait-1||先方に催促して|true");
var waitReplied = __walk(__BY_ID["col-you"], function(x){ return x.tagName === "LI" && x.textContent.indexOf("CI 待ち") >= 0; });
var waitSend = __walk(__BY_ID["col-you"], function(x){ return x.tagName === "BUTTON" && /^Send to Claude \(\d+\)$/.test(x.textContent); });
__assert("補足を保存した WAITING の項目は REPLIED にまとまり、WAITING 件数から外れる",
  [waitReplied.length, __BY_ID["n-waiting"].textContent, waitSend.length].join("|"), "1|0|1");
waitSend[0].trigger("click");
var sentW = __ROOM_SENT[__ROOM_SENT.length - 1] || {data: {}};
__assert("Send to Claude が WAITING の項目の ID も運ぶ", Array.isArray(sentW.data.items) && sentW.data.items.indexOf("wait-1") >= 0, "true");
// --- 終わりの答え: 再描画で消えない・補足だけの「済んだ」も同じ扱い・窓口が DONE にした項目は Back to TODO を出さない
__DOCS["wait-2"] = {title: "相手の返事待ち", column: "waiting", ask: "返事待ち", waitFor: "2026-12-20", updatedAt: nowIso};
__emitSnap();
function __waitRow2(){ return __BY_ID["col-waiting"].children.filter(function(li){ return li.textContent.indexOf("相手の返事待ち") >= 0; })[0]; }
__buttons(__waitRow2(), "Already done")[0].trigger("click");
__DOCS["other-x"] = {title: "別の項目", column: "you", ask: "x", updatedAt: nowIso};
__emitSnap();
__buttons(__waitRow2(), "Save reply")[0].trigger("click");
var pW2 = __PATCHES[__PATCHES.length - 1];
__assert("WAITING で選んだ Already done は、別の項目の更新で再描画されても消えずに保存される", [pW2.id, pW2.patch.reply].join("|"), "wait-2|済んだ");
__DOCS["note-only"] = {title: "メモだけ", column: "you", ask: "n", choices: ["A"], updatedAt: nowIso};
__emitSnap();
var noRow = __BY_ID["col-you"].children.filter(function(li){ return li.textContent.indexOf("メモだけ") >= 0; })[0];
var nta = __walk(noRow, function(x){ return x.tagName === "TEXTAREA"; })[0];
nta.value = "済んだ。";
nta.trigger("input");
__buttons(noRow, "Save reply")[0].trigger("click");
var pNo = __PATCHES[__PATCHES.length - 1];
__assert("補足に「済んだ。」だけを書いた返事は、Already done を選んだのと同じ reply で保存する", [pNo.id, pNo.patch.reply, pNo.patch.replyNote].join("|"), "note-only|済んだ|");
__DOCS["hub-done"] = {title: "窓口が閉じた", column: "done", ask: "d", doneBy: "user", reply: "やらない", repliedAt: "2026-12-01T00:00:00Z", handledAt: "2026-12-01T00:00:00Z", updatedAt: nowIso,
  replies: [{repliedAt: "2026-12-01T00:00:00Z", reply: "やらない", replyNote: ""}]};
__emitSnap();
var hdRow = __BY_ID["col-done"].children.filter(function(li){ return li.textContent.indexOf("窓口が閉じた") >= 0; })[0];
__assert("DONE の項目には旧画面即時完了用の Back to TODO を出さない", __buttons(hdRow, "Back to TODO").length, "0");
// --- 進めた返事: WAITING・DONE の行の見出しに、何と答えて進んだかを出す
function __lastLine(li){ var xs = __walk(li, function(x){ return /\blast\b/.test(x.className || ""); }); return xs.length ? xs[0].textContent : ""; }
__assert("DONE の行の見出しに、進めた返事（閉じる答えは英語のラベル）を出す", /^You replied .*: Won't do$/.test(__lastLine(hdRow)), "true");
var __longNote = "急ぎで。" + new Array(41).join("長い");
__DOCS["last-wait"] = {title: "進めた待ち", column: "waiting", waitFor: "owner/repo#1", ask: "CI 待ち", updatedAt: nowIso, handledAt: "2026-12-02T00:00:00Z",
  reply: "マージする", replyNote: __longNote, repliedAt: "2026-12-02T00:00:00Z",
  replies: [{repliedAt: "2026-12-01T00:00:00Z", reply: "見送る", replyNote: ""}, {repliedAt: "2026-12-02T00:00:00Z", reply: "マージする", replyNote: __longNote}]};
__DOCS["last-todo"] = {title: "聞き直した", column: "you", ask: "次はどうする", updatedAt: nowIso, handledAt: "2026-12-02T00:00:00Z", reply: "進める", repliedAt: "2026-12-02T00:00:00Z"};
__DOCS["last-unhandled"] = {title: "言づて待ち", column: "waiting", waitFor: "owner/repo#2", ask: "レビュー待ち", updatedAt: nowIso, handledAt: "2026-12-01T00:00:00Z",
  reply: "", replyNote: "追加の情報", repliedAt: "2026-12-03T00:00:00Z",
  replies: [{repliedAt: "2026-12-01T00:00:00Z", reply: "頼む", replyNote: ""}, {repliedAt: "2026-12-03T00:00:00Z", reply: "", replyNote: "追加の情報"}]};
__emitSnap();
var __lw = __lastLine(__BY_ID["col-waiting"].children.filter(function(li){ return li.textContent.indexOf("進めた待ち") >= 0; })[0]);
__assert("WAITING の行の見出しに、進めた返事のうち最新の答えと補足（先頭 80 字）を出す",
  [/^You replied .*: マージする \u2014 急ぎで。/.test(__lw), __lw.indexOf("見送る") < 0, /\u2026$/.test(__lw), __lw.split(" \u2014 ")[1].length].join("|"), "true|true|true|81");
__assert("TODO の行には、進めた返事を出さない（新しい問いに前の答えを並べない）",
  __lastLine(__BY_ID["col-you"].children.filter(function(li){ return li.textContent.indexOf("聞き直した") >= 0; })[0] || {children: []}), "");
var __luRows = __walk(__BY_ID["col-you"], function(x){ return x.tagName === "LI" && x.textContent.indexOf("言づて待ち") >= 0; });
__assert("まだ進めていない返事がある行には、前に進めた返事を出さない（返事の欄が今の返事を出す）", __luRows.length ? __lastLine(__luRows[0]) : "no-row", "");
delete __DOCS["last-wait"]; delete __DOCS["last-todo"]; delete __DOCS["last-unhandled"];
__emitSnap();
// --- 並べ順: userRank か rank の小さい順、どちらも無い項目はそのあとに updatedAt の新しい順
function __todoTitles(){
  return __BY_ID["col-you"].children.filter(function(li){ return /\bitem\b/.test(li.className); })
    .map(function(li){ return __walk(li, function(x){ return /\bwhat\b/.test(x.className || ""); })[0].textContent; });
}
function __todoRow(title){
  return __BY_ID["col-you"].children.filter(function(li){ return /\bitem\b/.test(li.className) && li.textContent.indexOf(title) === 0; })[0];
}
function __why(title){
  var w = __walk(__todoRow(title), function(x){ return /\bwhy\b/.test(x.className || ""); });
  return w.length ? w[0].textContent : "(none)";
}
function __drag(title, ontoTitle, after){
  var src = __todoRow(title), dst = __todoRow(ontoTitle);
  __walk(src, function(x){ return x.tagName === "SUMMARY"; })[0].trigger("dragstart");
  if(after) dst.getBoundingClientRect = function(){ return {top: 0, height: 10}; };
  dst.trigger("dragover", {clientY: after ? 9 : 0, preventDefault: function(){}});
  __BY_ID["col-you"].trigger("drop");
  __walk(src, function(x){ return x.tagName === "SUMMARY"; })[0].trigger("dragend");
}
var T0 = "2026-12-07T00:00:00Z";
__DOCS = {
  "r-a": {title: "A", column: "you", ask: "a", rank: 2, rankReason: "#297 のマージ待ちで、prod への反映が止まっている", updatedAt: "2026-12-01T00:00:00Z"},
  "r-b": {title: "B", column: "you", ask: "b", rank: 1, rankReason: "今日 15 時の会議で決める", updatedAt: "2026-11-01T00:00:00Z"},
  "r-c": {title: "C", column: "you", ask: "c", updatedAt: "2026-12-05T00:00:00Z"},
  "r-d": {title: "D", column: "you", ask: "d", updatedAt: "2026-12-04T00:00:00Z"},
  "r-e": {title: "E", column: "you", ask: "e", rank: 3, rankReason: "待って 10 日", userAfter: "r-b", userMovedAt: T0, updatedAt: "2026-10-01T00:00:00Z"},
  "r-w": {title: "W", column: "waiting", ask: "w", rank: 1, updatedAt: "2026-12-01T00:00:00Z"},
  "r-x": {title: "X", column: "waiting", ask: "x", updatedAt: "2026-12-06T00:00:00Z"}
};
__emitSnap();
__assert("TODO は rank の小さい順、無い項目はあとに updatedAt の新しい順。手で動かした項目は、すぐ上に置いた項目の直後に出す", __todoTitles().join(","), "B,E,A,C,D");
__assert("WAITING は rank に関係なく updatedAt の新しい順のまま",
  __BY_ID["col-waiting"].children.map(function(li){ return li.textContent.charAt(0); }).join(","), "X,W");
__assert("順番の理由を、することの下に 1 行で出す", __why("A"), "Why here: #297 のマージ待ちで、prod への反映が止まっている");
__assert("手で動かした項目は、そうと分かるようにし、Claude の理由も添える", __why("E"), "Moved by you \u00b7 Claude: 待って 10 日");
__assert("理由の無い項目には理由の行を出さない", __why("C"), "(none)");
__assert("手で動かした項目があると、Claude の順に戻すボタンを出す", __BY_ID["order-bar"].hidden, "false");

var before = __PATCHES.length;
__drag("D", "A", false);
var pd = __PATCHES.slice(before);
__assert("落とすと、動かした項目だけに、すぐ上の項目と動かした日時を書き、updatedAt は変えない",
  pd.map(function(x){ return x.id + ">" + x.patch.userAfter + ":" + !!x.patch.userMovedAt + ":" + (x.patch.updatedAt === undefined); }).join(","), "r-d>r-e:true:true");
__assert("落としたあとの並びに、手で動かした位置が出る", __todoTitles().join(","), "B,E,D,A,C");
__assert("落とした位置のまわりの項目は「Moved by you」にならない", __why("A"), "Why here: #297 のマージ待ちで、prod への反映が止まっている");

before = __PATCHES.length;
__drag("B", "C", true);
var pb = __PATCHES.slice(before);
__assert("順番の無い項目の下に落としても、ほかの項目に書かない。動かした項目をすぐ上に置いていた項目は、動かす前のすぐ上に付け直す",
  pb.map(function(x){ return x.id + ">" + x.patch.userAfter; }).sort().join(","), "r-b>r-c,r-e>");
__assert("順番の無い項目の下に落としたあとの並び", __todoTitles().join(","), "E,D,A,C,B");
__assert("順番の無い項目は「Moved by you」にならない", __why("C"), "(none)");

before = __PATCHES.length;
__drag("A", "E", false);
__assert("いちばん上に落とすと、すぐ上の項目を空の文字列にする",
  __PATCHES.slice(before).map(function(x){ return x.id + ">" + x.patch.userAfter; }).join(","), "r-a>");
__assert("いちばん上に落としたあとの並び", __todoTitles().join(","), "A,E,D,C,B");

before = __PATCHES.length;
__drag("A", "E", false);
__assert("同じ位置に落としても書かない", __PATCHES.length - before, "0");

// 同じ rank の 2 件の間に落としても、動かした項目だけに書く
__DOCS["r-f"] = {title: "F", column: "you", ask: "f", rank: 5, updatedAt: "2026-12-01T00:00:00Z"};
__DOCS["r-g"] = {title: "G", column: "you", ask: "g", rank: 5, updatedAt: "2026-11-01T00:00:00Z"};
__DOCS["r-z"] = {title: "Z", column: "you", ask: "z", rank: 6, updatedAt: "2026-11-01T00:00:00Z"};
__emitSnap();
__assert("同じ rank の項目を足したあとの並び", __todoTitles().join(","), "A,E,D,F,G,Z,C,B");
before = __PATCHES.length;
__drag("Z", "G", false);
var pt = __PATCHES.slice(before);
__assert("同じ rank の 2 件の間に落としても、動かした項目だけに書く",
  pt.map(function(x){ return x.id + ">" + x.patch.userAfter; }).join(",") + "|" + __todoTitles().join(","), "r-z>r-f|A,E,D,F,Z,G,C,B");

// Claude が項目を書き換えたあと（updatedAt が新しい）は、手の位置を使わず rank の位置に出す
__DOCS["r-z"].updatedAt = "2099-01-01T00:00:00Z";
__emitSnap();
__assert("Claude が書き換えた項目は、手の位置を使わず rank の位置に戻り「Moved by you」も出さない",
  __todoTitles().join(",") + "|" + __why("Z"), "A,E,D,F,G,Z,C,B|(none)");

// すぐ上に置いた項目が TODO に出ていなければ、rank の位置に出す
__DOCS["r-f"].column = "waiting";
__emitSnap();
__assert("すぐ上に置いた項目が TODO から外れると、rank の位置に出す", __todoTitles().join(","), "A,E,D,G,Z,C,B");
__DOCS["r-f"].column = "you";
__emitSnap();

// 保留から TODO の行の上に落とすと、保留を外し、その位置に戻す
__DOCS["r-h"] = {title: "H", column: "you", ask: "h", hold: true, rank: 9, rankReason: "保留", updatedAt: "2026-12-01T00:00:00Z"};
__emitSnap();
var hRow = __BY_ID["col-hold"].children.filter(function(li){ return /\bitem\b/.test(li.className); })[0];
__walk(hRow, function(x){ return x.tagName === "SUMMARY"; })[0].trigger("dragstart");
__todoRow("E").trigger("dragover", {clientY: 0, preventDefault: function(){}});
before = __PATCHES.length;
__BY_ID["col-you"].trigger("drop");
var ph = __PATCHES.slice(before);
__assert("保留から TODO の行の上に落とすと、保留を外し、その位置を同じ書き込みに入れる",
  ph.map(function(x){ return x.id + ":" + x.patch.hold + ":" + x.patch.userAfter; }).join(",") + "|" + __todoTitles().slice(0, 3).join(","), "r-h:false:r-a|A,H,E");

// ドラッグを取り消したあと、行の上を通らずに落としても、前の落とす先を使わない
__walk(__todoRow("C"), function(x){ return x.tagName === "SUMMARY"; })[0].trigger("dragstart");
__todoRow("A").trigger("dragover", {clientY: 0, preventDefault: function(){}});
__walk(__todoRow("C"), function(x){ return x.tagName === "SUMMARY"; })[0].trigger("dragend");
__walk(__todoRow("C"), function(x){ return x.tagName === "SUMMARY"; })[0].trigger("dragstart");
before = __PATCHES.length;
__BY_ID["col-you"].trigger("drop");
__assert("ドラッグを取り消すと、前の落とす先を忘れる", __PATCHES.length - before, "0");
__walk(__todoRow("C"), function(x){ return x.tagName === "SUMMARY"; })[0].trigger("dragend");

before = __PATCHES.length;
__BY_ID["order-reset"].trigger("click");
var pr = __PATCHES.slice(before);
__assert("Claude の順に戻すと、手の位置のある項目の userAfter と userMovedAt をすべて null にする",
  pr.length + "|" + pr.every(function(x){ return x.patch.userAfter === null && x.patch.userMovedAt === null && Object.keys(x.patch).length === 2; }), "6|true");
__assert("Claude の順に戻したあとの並びと、戻すボタンを隠す", __todoTitles().join(",") + "|" + __BY_ID["order-bar"].hidden, "B,A,E,F,G,Z,H,C,D|true");

// WAITING の項目だけに手の位置が残っていても、Claude の順に戻すボタンを出す
__DOCS["r-w"].userAfter = "r-a"; __DOCS["r-w"].userMovedAt = T0;
__emitSnap();
__assert("TODO 以外の項目だけに手の位置があっても、Claude の順に戻すボタンを出す", __BY_ID["order-bar"].hidden, "false");
// 落とす先の行を通ってから自分の行に戻して落としても、何も変えない
__DOCS = {
  "s-a": {title: "A", column: "you", ask: "a", rank: 1, updatedAt: "2026-12-01T00:00:00Z"},
  "s-b": {title: "B", column: "you", ask: "b", rank: 2, updatedAt: "2026-12-01T00:00:00Z"},
  "s-c": {title: "C", column: "you", ask: "c", rank: 3, userAfter: "s-a", userMovedAt: T0, updatedAt: "2026-12-01T00:00:00Z"},
  "s-d": {title: "D", column: "you", ask: "d", rank: 4, updatedAt: "2026-12-01T00:00:00Z"}
};
__emitSnap();
__assert("自分の行に戻す試しの前の並び", __todoTitles().join(","), "A,C,B,D");
var dSum = __walk(__todoRow("D"), function(x){ return x.tagName === "SUMMARY"; })[0];
dSum.trigger("dragstart");
__todoRow("A").trigger("dragover", {clientY: 0, preventDefault: function(){}});
__todoRow("D").trigger("dragover", {clientY: 0, preventDefault: function(){}});
before = __PATCHES.length;
__BY_ID["col-you"].trigger("drop");
dSum.trigger("dragend");
__assert("ほかの行を通ってから自分の行に戻して落とすと、何も書かない", __PATCHES.length - before, "0");

// 保留にした項目のすぐ後ろに置いていた項目は、保留にした項目といっしょに動かない
before = __PATCHES.length;
__buttons(__todoRow("A"), "Put on hold")[0].trigger("click");
var pa = __PATCHES.slice(before);
__assert("保留にすると、その項目をすぐ上に置いていた項目に保留にした項目のすぐ上を書き、本体には updatedAt を変えず hold=true と holdAt 時刻を書く",
  pa.map(function(x){ return x.id + ":" + (x.id === "s-a" ? (x.patch.hold + ":" + (/^\d{4}-\d{2}-\d{2}T/.test(x.patch.holdAt || "")) + ":" + Object.keys(x.patch).join(",")) : JSON.stringify(x.patch)); }).join(","), 's-c:{"userAfter":""},s-a:true:true:hold,holdAt');
__assert("保留にしたあとの並びで、すぐ後ろに置いていた項目は元の位置に残る", __todoTitles().join(","), "C,B,D");
__buttons(__BY_ID["col-hold"].children.filter(function(li){ return /\bitem\b/.test(li.className); })[0], "Back to TODO")[0].trigger("click");
__assert("保留を外しても、すぐ後ろに置いていた項目は付いてこない", __todoTitles().join(","), "C,A,B,D");

// --- Help ドロワー（静的ヘルプ開閉・キーボード操作・再描画保持・テキスト入力中の ? 無視）
__assert("Help ドロワーは初期状態で閉じている",
  String(__BY_ID["help-drawer"].hidden) + "|" + __BY_ID["help-toggle"].getAttribute("aria-expanded"), "true|false");
__BY_ID["help-toggle"].trigger("click");
__assert("Help ボタンでドロワーが開き aria-expanded が true になる",
  String(__BY_ID["help-drawer"].hidden) + "|" + __BY_ID["help-toggle"].getAttribute("aria-expanded"), "false|true");
__emitSnap();
__assert("onSnapshot 再描画後も Help ドロワーの開閉状態を維持する",
  String(__BY_ID["help-drawer"].hidden), "false");
__BY_ID["help-close"].trigger("click");
__assert("Close ボタンで Help ドロワーが閉じる",
  String(__BY_ID["help-drawer"].hidden) + "|" + __BY_ID["help-toggle"].getAttribute("aria-expanded"), "true|false");
__GLOBAL.document.activeElement = new __El("textarea");
__GLOBAL.document.trigger("keydown", {key: "?"});
__assert("textarea 入力中の ? キーでは Help ドロワーを開かない",
  String(__BY_ID["help-drawer"].hidden), "true");
__GLOBAL.document.activeElement = null;
__GLOBAL.document.trigger("keydown", {key: "?"});
__assert("非入力中の ? キーで Help ドロワーが開く",
  String(__BY_ID["help-drawer"].hidden), "false");
__GLOBAL.document.activeElement = new __El("textarea");
__GLOBAL.document.trigger("keydown", {key: "Escape"});
__assert("textarea 入力中の Escape キーでは Help ドロワーを閉じない",
  String(__BY_ID["help-drawer"].hidden), "false");
__GLOBAL.document.activeElement = __BY_ID["help-close"];
var focusBeforeClose = __BY_ID["help-toggle"]._focusCount;
__GLOBAL.document.trigger("keydown", {key: "Escape"});
__assert("非入力中の Escape キーで Help が閉じ内部フォーカス時のみ Help ボタンへ戻す",
  String(__BY_ID["help-drawer"].hidden) + "|" + __BY_ID["help-toggle"].getAttribute("aria-expanded") + "|" + (__BY_ID["help-toggle"]._focusCount - focusBeforeClose), "true|false|1");

// --- おすすめ一致・非おすすめ選択時の理由チップと placeholder 補助（focus 強制なし・decisions.py 境界一致）
__DOCS = {
  "ov-1": {
    title: "PR #99",
    column: "you",
    ask: "どうする？",
    detail: "おすすめ: **マージする**\n根拠: CI green",
    choices: ["マージする", "修正を頼む", "待つ"],
    updatedAt: nowIso
  },
  "ov-en": {
    title: "PR #100",
    column: "you",
    ask: "Ship?",
    detail: "Recommended: Approve and merge",
    choices: ["Approve", "Approve and merge"],
    updatedAt: nowIso
  },
  "ov-edges": {
    title: "PR #101",
    column: "you",
    ask: "どれにする？",
    detail: "おすすめ: 1 / B",
    choices: [1, "B"],
    updatedAt: nowIso
  },
  "ov-linesep": {
    title: "PR #102",
    column: "you",
    ask: "どれにする？",
    detail: "おすすめ: 未定\u2029根拠: B",
    choices: ["B"],
    updatedAt: nowIso
  },
  "ov-bom": {
    title: "PR #103",
    column: "you",
    ask: "どれにする？",
    detail: "\uFEFFおすすめ: B\n背景\u2028おすすめ: C",
    choices: ["B", "C"],
    updatedAt: nowIso
  },
  "ov-numstr": {
    title: "PR #105",
    column: "you",
    ask: "1と文字列1",
    detail: "\x1fおすすめ: 1",
    choices: [1, "1"],
    updatedAt: nowIso
  },
  "ov-arr": {
    title: "PR #104",
    column: "you",
    ask: "配列 detail",
    detail: ["おすすめ: B"],
    choices: ["B"],
    updatedAt: nowIso
  },
  "ov-norec": {
    title: "Slack #1",
    column: "you",
    ask: "どう返す？",
    detail: "事実のみ記載",
    choices: ["OK", "後で確認"],
    updatedAt: nowIso
  }
};
__emitSnap();
var ovRow = __todoRow("PR #99");
var recBtns = __walk(ovRow, function(x){ return x.tagName === "BUTTON" && x.getAttribute("data-rec") === "1"; });
__assert("おすすめ選択肢に data-rec=1 が付き文言は変わらない",
  recBtns.length + "|" + (recBtns[0] ? recBtns[0].textContent : ""), "1|マージする");
var enRecBtns = __walk(__todoRow("PR #100"), function(x){ return x.tagName === "BUTTON" && x.getAttribute("data-rec") === "1"; });
__assert("英語版でも最長一致（Approve and merge）を優先して識別する",
  enRecBtns.length + "|" + (enRecBtns[0] ? enRecBtns[0].textContent : ""), "1|Approve and merge");
var edgeRecBtns = __walk(__todoRow("PR #101"), function(x){ return x.tagName === "BUTTON" && x.getAttribute("data-rec") === "1"; });
var lsRecBtns = __walk(__todoRow("PR #102"), function(x){ return x.tagName === "BUTTON" && x.getAttribute("data-rec") === "1"; });
var bomRecBtns = __walk(__todoRow("PR #103"), function(x){ return x.tagName === "BUTTON" && x.getAttribute("data-rec") === "1"; });
var numStrRecBtns = __walk(__todoRow("PR #105"), function(x){ return x.tagName === "BUTTON" && x.getAttribute("data-rec") === "1"; });
var arrRecBtns = __walk(__todoRow("PR #104"), function(x){ return x.tagName === "BUTTON" && x.getAttribute("data-rec") === "1"; });
__assert("decisions.py と境界一致（非文字列除外・U+2029/U+2028 行分割・U+FEFF 非空白・U+001F 空白・配列 detail 無効）",
  [
    edgeRecBtns[0] ? edgeRecBtns[0].textContent : "",
    lsRecBtns.length,
    bomRecBtns[0] ? bomRecBtns[0].textContent : "",
    numStrRecBtns.length,
    arrRecBtns.length
  ].join("|"),
  "B|0|C|1|0");

var ovTa = __walk(ovRow, function(x){ return x.tagName === "TEXTAREA"; })[0];
var ovChips = __walk(ovRow, function(x){ return /\breason-chips\b/.test(x.className || ""); })[0];
__buttons(ovRow, "マージする")[0].trigger("click");
__assert("おすすめ選択肢を選んだときは理由チップを出さず既定 placeholder を保つ",
  String(ovChips.hidden) + "|" + (ovTa.placeholder.indexOf("different choice") >= 0), "true|false");

__buttons(ovRow, "修正を頼む")[0].trigger("click");
__assert("おすすめ以外を選んだときは理由チップを表示し placeholder を補助文に変え focus() を呼ばない",
  String(ovChips.hidden) + "|" + (ovTa.placeholder.indexOf("different choice") >= 0) + "|" + ovTa._focusCount, "false|true|0");

__emitSnap();
var ovRowAfter = __todoRow("PR #99");
var ovChipsAfter = __walk(ovRowAfter, function(x){ return /\breason-chips\b/.test(x.className || ""); })[0];
__assert("onSnapshot 再描画後も非おすすめ選択時の理由チップ表示が維持される",
  String(ovChipsAfter.hidden), "false");

var ovTaAfter = __walk(ovRowAfter, function(x){ return x.tagName === "TEXTAREA"; })[0];
ovTaAfter.value = "Preferences are undecided";
ovTaAfter.trigger("input");
var prefChip = __buttons(ovRowAfter, "Preference")[0];
var prefPartClass = prefChip.className;
prefChip.trigger("click");
var afterPrefNote = ovTaAfter.value;
ovTaAfter.value = "";
ovTaAfter.trigger("input");
var scopeChip = __buttons(ovRowAfter, "Scope or timing")[0];
var riskChip = __buttons(ovRowAfter, "Risk too high")[0];
// もう一度押すと、そのチップの理由だけを補足から外す（先頭・途中・末尾、手で書いた文は残す）。
function __toggleCase(start, chip){
  ovTaAfter.value = start;
  ovTaAfter.trigger("input");
  chip.trigger("click");
  return JSON.stringify(ovTaAfter.value) + "/" + chip.className;
}
__assert("理由チップをもう一度押すと補足から外れる（単独・先頭・途中・末尾・手書きの区切りは保つ）",
  [
    __toggleCase("Preferences are undecided; Preference", prefChip),
    __toggleCase("Scope or timing", scopeChip),
    __toggleCase("Scope or timing; Risk too high", scopeChip),
    __toggleCase("Risk too high; Scope or timing; Preference", scopeChip),
    __toggleCase("Too late;see thread; Risk too high", riskChip),
    __toggleCase("Risk too high; Missing context; Risk too high", riskChip),
    __toggleCase("    Step A\n    Step B; Preference", prefChip),
    __toggleCase("Step A\n; Risk too high; Step B\n", riskChip)
  ].join("|"),
  '"Preferences are undecided"/chip|""/chip|"Risk too high"/chip|"Risk too high; Preference"/chip|"Too late;see thread"/chip|"Missing context"/chip|"    Step A\\n    Step B"/chip|"Step A\\n; Step B\\n"/chip');
var draftAfterToggle = JSON.stringify(ovTaAfter.value);
ovTaAfter.value = "";
ovTaAfter.trigger("input");
scopeChip.trigger("click");
scopeChip.trigger("click");
var afterToggleTwice = ovTaAfter.value + "/" + scopeChip.className;
scopeChip.trigger("click");
var focusOnChipClick = ovTaAfter._focusCount;
__emitSnap();
var ovRowSnap2 = __todoRow("PR #99");
var ovTaSnap2 = __walk(ovRowSnap2, function(x){ return x.tagName === "TEXTAREA"; })[0];
__assert("自由記述の部分一致を誤認せず、チップは押すたびに付け外し＋再描画後も drafts 保持＋focus() なし",
  [prefPartClass, afterPrefNote, draftAfterToggle, afterToggleTwice, ovTaSnap2.value, focusOnChipClick, ovTaSnap2._focusCount].join("|"),
  'chip|Preferences are undecided; Preference|"Step A\\n; Step B\\n"|/chip|Scope or timing|0|0');

__buttons(ovRowSnap2, "マージする")[0].trigger("click");
var ovChipsSnap2 = __walk(ovRowSnap2, function(x){ return /\breason-chips\b/.test(x.className || ""); })[0];
__assert("おすすめ選択肢へ戻すと理由チップを隠し既定 placeholder に戻る",
  String(ovChipsSnap2.hidden) + "|" + (ovTaSnap2.placeholder.indexOf("different choice") >= 0), "true|false");

__buttons(ovRowSnap2, "修正を頼む")[0].trigger("click");
before = __PATCHES.length;
__buttons(ovRowSnap2, "Save reply")[0].trigger("click");
var pOv = __PATCHES[__PATCHES.length - 1];
__assert("チップで入力した補足が再描画をまたいで Save reply で replyNote と履歴に保存される",
  pOv.id + "|" + pOv.patch.reply + "|" + pOv.patch.replyNote + "|" + pOv.patch.replies[0].replyNote,
  "ov-1|修正を頼む|Scope or timing|Scope or timing");

var noRecRow = __todoRow("Slack #1");
__buttons(noRecRow, "OK")[0].trigger("click");
var noRecChips = __walk(noRecRow, function(x){ return /\breason-chips\b/.test(x.className || ""); });
__assert("おすすめが無い項目では選択肢押下後も理由チップを作らない", noRecChips.length, "0");

// --- #291: Send to Claude は合図だけで状態を変えない。PROCESSING は窓口の mark-sent（sentAt・sentRepliedAt）だけで出る ---
function __sepsOf(label){ return __walk(__BY_ID["col-you"], function(x){ return /\bsep\b/.test(x.className || "") && x.textContent.indexOf(label) >= 0; }); }
function __sendBtns(re){ return __walk(__BY_ID["col-you"], function(x){ return x.tagName === "BUTTON" && (re || /^Send to Claude/).test(x.textContent); }); }
function __rowWith(label){ return __walk(__BY_ID["col-you"], function(x){ return x.tagName === "LI" && x.textContent.indexOf(label) >= 0; })[0]; }
var pNow = new Date().toISOString();
var pRep1 = "2026-12-10T01:00:00Z";
var pRep2 = "2026-12-10T01:05:00Z";
__DOCS = {
  "p-1": {title: "送る項目 1", column: "you", rank: 1, rankReason: "r", ask: "?", choices: ["A", "B"], reply: "A", repliedAt: pRep1, handledAt: "", updatedAt: pNow, replies: [{repliedAt: pRep1, reply: "A", replyNote: ""}]},
  "p-2": {title: "送る項目 2", column: "you", rank: 2, rankReason: "r", ask: "?", choices: ["X"], reply: "X", repliedAt: pRep2, handledAt: "", updatedAt: pNow, replies: [{repliedAt: pRep2, reply: "X", replyNote: ""}]}
};
__emitSnap();
var patchesBeforeSend = __PATCHES.length;
var sentBefore = __ROOM_SENT.length;
__sendBtns()[0].trigger("click");
var sendSay = __BY_ID["status"].textContent;
__emitSnap();
var sendMsg = __ROOM_SENT[__ROOM_SENT.length - 1];
__assert("send_only_signals: Send to Claude は合図（items に REPLIED の ID）を送るだけで db に書かず、REPLIED のまま、ボタンもまた押せる",
  [__ROOM_SENT.length - sentBefore, sendMsg.data.kind, sendMsg.data.items.join(","), __PATCHES.length - patchesBeforeSend, __sepsOf("REPLIED").length, __sepsOf("PROCESSING").length, __sendBtns()[0].disabled, !!__DOCS["p-1"].sentAt].join("|"),
  "1|your-turn-replied|p-1,p-2|0|1|0|false|false");
__assert("send_message_says_claude_moves_to_processing: 送ったあとの表示は、窓口が始めたら PROCESSING に移ると案内する",
  /PROCESSING when it starts/.test(sendSay), "true");

// 窓口が mark-sent で p-1 をロックした。
__DOCS["p-1"].sentAt = pNow;
__DOCS["p-1"].sentRepliedAt = pRep1;
__emitSnap();
var p1Row = __rowWith("送る項目 1");
var p1Ta = __walk(p1Row, function(x){ return x.tagName === "TEXTAREA"; })[0];
__assert("hub_lock_shows_processing_and_locks_editing: 窓口の印で PROCESSING に出て、選択肢・補足・Save reply が無効、Undo reply も Release も出ない",
  [__sepsOf("PROCESSING").length, __buttons(p1Row, "A")[0].disabled, p1Ta.disabled, __buttons(p1Row, "Save reply")[0].disabled, __buttons(p1Row, "Undo reply").length, __sendBtns(/^Release/).length].join("|"),
  "1|true|true|true|0|0");
__assert("send_count_excludes_processing_items: Send to Claude (N) の件数に処理中の項目を含めない", __sendBtns()[0].textContent, "Send to Claude (1)");
var patchesBeforeResend = __PATCHES.length;
__sendBtns()[0].trigger("click");
__assert("processing_has_no_resend_button_and_send_skips_it: PROCESSING の区切りに送り直しのボタンは無く、Send to Claude の合図は REPLIED の項目だけを運び db に書かない",
  [__sendBtns(/^Send again/).length, __ROOM_SENT[__ROOM_SENT.length - 1].data.items.join(","), __PATCHES.length - patchesBeforeResend].join("|"),
  "0|p-2|0");

__DOCS["p-1"].handledAt = pRep1;
__emitSnap();
__assert("handled_releases_processing: 窓口が handledAt を進めると PROCESSING から抜けて操作できる",
  [__sepsOf("PROCESSING").length, __buttons(__rowWith("送る項目 1"), "Save reply")[0].disabled].join("|"), "0|false");

// 送信の確認ダイアログで Cancel（resolve するが送られない）・reject・onStatus failed: どれも状態は変わらず、もう一度送れる。
var origSend2 = __ROOM.sendToClaudeSession;
function __cState(id){ return [__DOCS[id].sentAt ? "locked" : "free", __sepsOf("PROCESSING").length, __sepsOf("REPLIED").length, __sendBtns().length, __sendBtns().length ? __sendBtns()[0].disabled : "-"].join("|"); }
__ROOM.sendToClaudeSession = function(data, opts){ __ROOM_SENT.push({data: data}); return new __SyncThen({to: "pane"}); };
__DOCS = {"c-1": {title: "取り消し送信", column: "you", rank: 1, rankReason: "r", ask: "?", choices: ["A"], reply: "A", repliedAt: "2026-12-10T05:00:00Z", handledAt: "", updatedAt: pNow}};
__emitSnap();
__sendBtns()[0].trigger("click");
__emitSnap();
__assert("cancel_keeps_replied: Cancel 相当で resolve しても REPLIED のままで、送信ボタンをまた押せる", __cState("c-1"), "free|0|1|1|false");

__ROOM.sendToClaudeSession = function(data, opts){ return new __SyncThen(null, {code: "claude_unavailable"}, true); };
__DOCS = {"r-1": {title: "失敗送信", column: "you", rank: 1, rankReason: "r", ask: "?", choices: ["A"], reply: "A", repliedAt: "2026-12-10T06:00:00Z", handledAt: "", updatedAt: pNow}};
__emitSnap();
__sendBtns()[0].trigger("click");
__assert("reject_keeps_replied: reject したら理由を出し、REPLIED のまま送信ボタンを戻す",
  __cState("r-1") + "|" + /claude_unavailable/.test(__BY_ID["status"].textContent), "free|0|1|1|false|true");

var statusCb = null;
__ROOM.sendToClaudeSession = function(data, opts){ statusCb = opts && opts.onStatus; return new __SyncThen({to: "session", id: "s1"}); };
__DOCS = {"s-1": {title: "状態失敗送信", column: "you", rank: 1, rankReason: "r", ask: "?", choices: ["A"], reply: "A", repliedAt: "2026-12-10T07:00:00Z", handledAt: "", updatedAt: pNow}};
__emitSnap();
__sendBtns()[0].trigger("click");
statusCb({state: "sent"});
statusCb({state: "failed", reason: "refused"});
__assert("onstatus_failed_keeps_replied: onStatus の failed で理由を出し、REPLIED のまま送信ボタンを戻す",
  [typeof statusCb, __cState("s-1"), /refused/.test(__BY_ID["status"].textContent)].join("|"), "function|free|0|1|1|false|true");
__ROOM.sendToClaudeSession = origSend2;

// 途中で止まった回の印（handled の前に残った sentAt）: PROCESSING に出たまま。窓口の次の回（合図か「答えた」）の pending が読む。
__DOCS = {"m-1": {title: "残った印", column: "you", rank: 1, rankReason: "r", ask: "?", choices: ["A"], reply: "A", repliedAt: "2026-12-10T09:00:00Z", handledAt: "", sentAt: "2026-12-10T09:01:00Z", sentRepliedAt: "2026-12-10T09:00:00Z", updatedAt: pNow}};
__emitSnap();
__assert("stale_lock_shows_processing: 途中で止まった回の印が残った項目は PROCESSING に出て、ページは印を消さない",
  __sepsOf("PROCESSING").length + "|" + __DOCS["m-1"].sentAt, "1|2026-12-10T09:01:00Z");

// Undo reply と Save reply も sentAt・sentRepliedAt を書かない（古い印が残っていても消さず、窓口の mark-sent に任せる）。
__DOCS = {"w-1": {title: "古い印つき", column: "you", rank: 1, rankReason: "r", ask: "?", choices: ["A", "B"], reply: "B", replyId: "rb", repliedAt: "2026-12-10T10:05:00Z", handledAt: "2026-12-10T10:00:00Z", sentAt: "2026-12-10T10:00:30Z", sentRepliedAt: "2026-12-10T10:00:00Z", updatedAt: pNow,
  replies: [{replyId: "ra", repliedAt: "2026-12-10T10:00:00Z", reply: "A", replyNote: ""}, {replyId: "rb", repliedAt: "2026-12-10T10:05:00Z", reply: "B", replyNote: ""}]}};
__emitSnap();
__buttons(__rowWith("古い印つき"), "Undo reply")[0].trigger("click");
var w1Row = __rowWith("古い印つき");
__buttons(w1Row, "A")[0].trigger("click");
__buttons(w1Row, "Save reply")[0].trigger("click");
__assert("undo_and_save_keep_hub_fields: Undo reply と Save reply のあとも古い印はそのままで、新しい返事は PROCESSING にならない",
  [__DOCS["w-1"].sentAt, __sepsOf("PROCESSING").length, __sepsOf("REPLIED").length].join("|"), "2026-12-10T10:00:30Z|0|1");

// 正本の決まり: ページはどの操作でも sentAt・sentRepliedAt を書かない（このスイートで出た全部の書き込みを見る）。
var pageWroteHubFields = __PATCHES.filter(function(p){ return "sentAt" in p.patch || "sentRepliedAt" in p.patch; }).map(function(p){ return p.id; });
__assert("page_never_writes_processing_fields: ページの書き込みに sentAt・sentRepliedAt が 1 件も無い",
  pageWroteHubFields.length + ":" + pageWroteHubFields.join(","), "0:");

__OUT.push("DONE\tcompleted\tyes\tyes");

if(typeof process !== "undefined" && process.stdout){
  process.stdout.write(__OUT.join("\n") + "\n");
} else {
  __OUT.join("\n");
}
JS

run_js_suite() {
  local label="$1" out="$2" ran_done=0 st name got want
  while IFS=$'\t' read -r st name got want; do
    [ -n "$st" ] || continue
    if [ "$st" = "DONE" ]; then
      ran_done=1
      continue
    fi
    check "${label}: ${name}" "$got" "$want"
  done <<<"$out"
  check "${label}: JS テストスイートが最後まで完走した" "$ran_done" "1"
}

# room で送れない表示（canSendToClaudeSession が available でない）では「Send to Claude」の代わりにチャット送信の案内を出す
{ echo 'var __ROOM_CAN = "unavailable";'; cat "$WORK/harness.js" "$WORK/script.js"; cat <<'JS'
__DOCS = {"r-1": {title: "返事済み", ask: "?", choices: ["A"], reply: "A", repliedAt: new Date(Date.now() - 1000).toISOString(), handledAt: "", updatedAt: new Date().toISOString()}};
__emitSnap();
var hiddenSend = __walk(__BY_ID["col-you"], function(x){ return x.tagName === "BUTTON" && /^Send to Claude/.test(x.textContent); }).length;
var hintSpans = __walk(__BY_ID["col-you"], function(x){ return x.tagName === "SPAN" && /\bsend-hint\b/.test(x.className || ""); });
var hintOk = hintSpans.length === 1 && hintSpans[0].textContent.indexOf("答えた") >= 0 && hintSpans[0].getAttribute("data-room-state") === "unavailable";
var gotVal = hiddenSend + "|" + (hintOk ? "hint-ok" : "hint-ng");
var hiddenOut = (gotVal === "0|hint-ok" ? "OK" : "NG") + "\troom で送れない表示では「Send to Claude」を出さずチャットで「答えた」と送る案内を出す\t" + gotVal + "\t0|hint-ok";
if(typeof process !== "undefined" && process.stdout){ process.stdout.write(hiddenOut + "\nDONE\tcompleted\tyes\tyes\n"); } else { hiddenOut + "\nDONE\tcompleted\tyes\tyes"; }
JS
} >"$WORK/runner-noroom.js"

# detail の ```mermaid の囲み: 図の要素に変わる・描き直しでも消えない・構文の誤りはコードのまま残りほかの項目に響かない・明暗で描き分ける
{ cat "$WORK/harness.js" "$WORK/script.js"; cat <<'JS'
var __R = [];
// 結果は 1 行 1 件のタブ区切りで渡すので、値の改行は \n と書いて比べる。
function __a(name, actual, expected){ var a = String(actual).replace(/\n/g, "\\n"), e = String(expected).replace(/\n/g, "\\n"); __R.push((a === e ? "OK\t" : "NG\t") + name + "\t" + a + "\t" + e); }
// mermaid の代役。"BROKEN" を含むと構文の誤り、"THROWS" を含むと描く途中で失敗する。
var __MM = {inits: [], renders: [], parses: 0};
var __FAKE_MERMAID = {
  initialize: function(cfg){ __MM.inits.push(cfg); },
  parse: function(code){ __MM.parses++; return new __SyncThen(code.indexOf("BROKEN") < 0); },
  render: function(id, code){
    __MM.renders.push(code);
    if(code.indexOf("THROWS") >= 0) return new __SyncThen(null, new Error("render failed"), true);
    return new __SyncThen({svg: "<svg id=\"" + id + "\">" + code + "</svg>"});
  }
};
__GLOBAL.DOMParser = function(){
  this.parseFromString = function(s){ var el = new __El("svg"); el.nodeName = "svg"; el._src = s; el.setAttribute("viewBox", "0 0 1000 50"); return {documentElement: el, getElementsByTagName: function(){ return []; }}; };
};
document.importNode = function(n){ return n; };
// 読み込めなかった script を外すのを確かめるため、この実行だけ親子の付け外しを持たせる。
var __append = __El.prototype.appendChild;
__El.prototype.appendChild = function(c){ c.parentNode = this; return __append.call(this, c); };
__El.prototype.removeChild = function(c){ this.children = this.children.filter(function(x){ return x !== c; }); c.parentNode = null; return c; };
var __ROOT_EL = __mk("html", "");
document.documentElement = __ROOT_EL;

function __rowWith(label){
  return __walk(__BY_ID["col-you"], function(x){ return x.tagName === "LI" && /\bitem\b/.test(x.className || "") && x.textContent.indexOf(label) >= 0; })[0];
}
function __diagramsIn(row){ return __walk(row, function(x){ return /\bmd-diagram\b/.test(x.className || ""); }); }
function __svgsIn(row){ return __walk(row, function(x){ return x.tagName === "SVG"; }); }
function __codesIn(row){ return __walk(row, function(x){ return x.tagName === "PRE" && /\bmd-code\b/.test(x.className || ""); }).map(function(x){ return x.textContent; }); }
function __scripts(){ return __walk(__BODY, function(x){ return x.tagName === "SCRIPT"; }); }

var now = new Date().toISOString();
var flow = "flowchart LR\n  A[窓口] -->|依頼| B[作業]\n  B --> C{CI}";
__DOCS = {
  "mm-ok": {title: "図あり", column: "you", ask: "?", detail: "おすすめ: A\n```mermaid\n" + flow + "\n```\n根拠: 図の下の文", choices: ["A"], rank: 1, updatedAt: now},
  "mm-bad": {title: "誤った図", column: "you", ask: "?", detail: "```mermaid\nflowchart LR\n  A -->BROKEN\n```", choices: ["A"], rank: 2, updatedAt: now},
  "mm-throw": {title: "描けない図", column: "you", ask: "?", detail: "```mermaid\nTHROWS\n```", choices: ["A"], rank: 3, updatedAt: now},
  "mm-open": {title: "閉じない囲み", column: "you", ask: "?", detail: "```mermaid\nflowchart LR", choices: ["A"], rank: 4, updatedAt: now},
  "mm-none": {title: "図なし", column: "you", ask: "?", detail: "- 箇条書き\n- `code`", choices: ["A"], rank: 5, updatedAt: now}
};
__emitSnap();

// 1. ライブラリを読む前は、どの囲みもコードのまま出し、固定の版の mermaid を 1 回だけ読みに行く。
var sc = __scripts();
__a("mermaid_loads_pinned_once: 図が要るときに、版を固定し integrity 付きの cdnjs の mermaid を 1 回だけ読む",
  sc.length + "|" + (sc[0] && sc[0].src) + "|" + (sc[0] && /^sha512-/.test(sc[0].integrity)) + "|" + (sc[0] && sc[0].crossOrigin),
  "1|https://cdnjs.cloudflare.com/ajax/libs/mermaid/13.0.0/mermaid.min.js|true|anonymous");
__a("mermaid_code_until_loaded: 読み込みの前は、図の囲みを元のコードのまま出す",
  __codesIn(__rowWith("図あり")).join("") === flow && __svgsIn(__rowWith("図あり")).length === 0, "true");

// 読み込めなかったら、その場はコードのまま。1 分たつまでは読み直さず、たったら次に描くときに読み直す。
var __realNow = Date.now, __clock = __realNow();
Date.now = function(){ return __clock; };
sc[0].onerror();
__emitSnap();
var retryEarly = __scripts().length;
var unavailNotes = __walk(__rowWith("図あり"), function(x){ return /\bmd-note\b/.test(x.className || ""); });
__a("mermaid_load_failure_note: 読み込めなかったときは、コードの下に読み込めなかった理由を出し、data-diagram を unavailable にする",
  unavailNotes.length + "|" + (unavailNotes[0] && unavailNotes[0].textContent.indexOf("could not load") >= 0) + "|" + __diagramsIn(__rowWith("図あり"))[0].getAttribute("data-diagram"), "1|true|unavailable");
__clock += 61000;
__emitSnap();
var scRetry = __scripts();
__a("mermaid_retries_after_load_failure: 読み込めなかったら、コードのまま出し、1 分たってから次に描くときに読み直す",
  retryEarly + "|" + scRetry.length + "|" + __codesIn(__rowWith("図あり")).join("") + "|" + __svgsIn(__rowWith("図あり")).length, "0|1|" + flow + "|0");
Date.now = __realNow;
sc = scRetry;

window.mermaid = __FAKE_MERMAID;
sc[0].onload();

// 2. 図の要素に変わる。誤り・失敗・閉じない囲みは、その囲みだけ元のまま。
var okRow = __rowWith("図あり");
__a("mermaid_block_becomes_svg: ```mermaid の囲みが図（svg）の要素に変わり、前後の文はそのまま出す",
  [__svgsIn(okRow).length, /\bdrawn\b/.test(__diagramsIn(okRow)[0].className), __svgsIn(okRow)[0] && __svgsIn(okRow)[0]._src.indexOf(flow) >= 0, okRow.textContent.indexOf("根拠: 図の下の文") >= 0].join("|"),
  "1|true|true|true");
var okSvg = __svgsIn(okRow)[0];
__a("mermaid_wide_diagram_scrolls: 横長の図は、元の幅を上限・字が 7 割を下回らない幅を下限にし、はみ出す分は横にスクロールさせる",
  okSvg.style.width + "|" + okSvg.style.maxWidth + "|" + okSvg.style.minWidth, "100%|1000px|700px");
__a("mermaid_strict_and_light: 図は securityLevel strict・明るいテーマで描く",
  __MM.inits.length + "|" + __MM.inits[0].securityLevel + "|" + __MM.inits[0].theme + "|" + __MM.inits[0].startOnLoad, "1|strict|default|false");
var badRow = __rowWith("誤った図");
__a("mermaid_syntax_error_keeps_code: 構文が誤った囲みは図にせず、元のコードのまま残す",
  [__svgsIn(badRow).length, /\bdrawn\b/.test(__diagramsIn(badRow)[0].className), __codesIn(badRow).join("")].join("|"),
  "0|false|flowchart LR\n  A -->BROKEN");
__a("mermaid_error_note: 構文の誤りの囲みには理由を出し、data-diagram を error にする。描けた図には理由を出さず drawn にする",
  __walk(badRow, function(x){ return /\bmd-note\b/.test(x.className || ""); }).map(function(x){ return x.textContent; }).join("") + "|" + __diagramsIn(badRow)[0].getAttribute("data-diagram") + "|" + __walk(okRow, function(x){ return /\bmd-note\b/.test(x.className || ""); }).length + "|" + __diagramsIn(okRow)[0].getAttribute("data-diagram"),
  "Diagram not drawn: mermaid could not parse or render this block.|error|0|drawn");
var thRow = __rowWith("描けない図");
__a("mermaid_render_failure_keeps_code: 描く途中で失敗した囲みも、元のコードのまま残す",
  __svgsIn(thRow).length + "|" + __codesIn(thRow).join(""), "0|THROWS");
var opRow = __rowWith("閉じない囲み");
__a("mermaid_unclosed_fence_is_text: 閉じていない囲みは図にせず、今までどおり文として出す",
  __diagramsIn(opRow).length + "|" + (opRow.textContent.indexOf("```mermaid") >= 0), "0|true");
__a("mermaid_errors_do_not_break_others: 誤りや失敗があっても、ほかの項目は出る",
  __BY_ID["n-you"].textContent + "|" + (__rowWith("図なし").textContent.indexOf("箇条書き") >= 0), "5|true");

// 3. データが更新されて作り直しても、図は覚えたものをすぐ置き直す（描き直さない）。誤りは何度でもコードのまま。
var rendersBefore = __MM.renders.length;
__DOCS["mm-none"].ask = "更新した";
__DOCS["mm-none"].updatedAt = new Date().toISOString();
__emitSnap();
var okRow2 = __rowWith("図あり");
__a("mermaid_survives_rerender: データの更新で行を作り直しても、新しい行に図がすぐ出る（同じ図は描き直さない）",
  [okRow2 !== okRow, __svgsIn(okRow2).length, __MM.renders.length - rendersBefore, __svgsIn(__rowWith("誤った図")).length, __scripts().length].join("|"),
  "true|1|0|0|1");

// 4. 図の中身が変わったら、その図だけ描き直す。
__DOCS["mm-ok"].detail = "```mermaid\nflowchart TD\n  X --> Y\n```";
__emitSnap();
__a("mermaid_redraws_changed_code: 図の中身が変わったら、新しい中身で描く",
  __MM.renders[__MM.renders.length - 1] + "|" + __svgsIn(__rowWith("図あり")).length, "flowchart TD\n  X --> Y|1");

// 5. 暗いテーマに切り替えると、暗い色で描き直す。
__ROOT_EL.setAttribute("data-theme", "dark");
var rendersDark = __MM.renders.length;
__emitSnap();
__a("mermaid_dark_theme: 暗いテーマでは theme dark で描き直し、図を出す",
  __MM.inits[__MM.inits.length - 1].theme + "|" + (__MM.renders.length - rendersDark) + "|" + __svgsIn(__rowWith("図あり")).length, "dark|2|1");

__R.push("DONE\tcompleted\tyes\tyes");
if(typeof process !== "undefined" && process.stdout){ process.stdout.write(__R.join("\n") + "\n"); } else { __R.join("\n"); }
JS
} >"$WORK/runner-mermaid.js"

# detail の ``` の囲み: 中身を書かれたまま 1 つの <pre> で出す・HTML は要素にしない・閉じていない囲みは文のまま・mermaid の囲みも図にできるまではコードとして出す
{ cat "$WORK/harness.js" "$WORK/script.js"; cat <<'JS'
var __R = [];
// 結果は 1 行 1 件のタブ区切りで渡すので、値の改行は \n と書いて比べる。
function __a(name, actual, expected){ var a = String(actual).replace(/\n/g, "\\n"), e = String(expected).replace(/\n/g, "\\n"); __R.push((a === e ? "OK\t" : "NG\t") + name + "\t" + a + "\t" + e); }
function __rowWith(label){
  return __walk(__BY_ID["col-you"], function(x){ return x.tagName === "LI" && /\bitem\b/.test(x.className || "") && x.textContent.indexOf(label) >= 0; })[0];
}
function __pres(row){ return __walk(row, function(x){ return x.tagName === "PRE"; }); }
var now = new Date().toISOString();
__DOCS = {
  "f-js": {title: "囲みあり", column: "you", ask: "?", choices: ["A"], rank: 1, updatedAt: now,
    detail: "おすすめ: A\n```js\nif(x){\n  - not a list\n  **not bold** <img src=x onerror=alert(1)>\n}\n```\n根拠: 囲みの下の文"},
  "f-plain": {title: "言語なし", column: "you", ask: "?", choices: ["A"], rank: 2, updatedAt: now, detail: "```\n$ bash scripts/test.sh\n\nok all\n```"},
  "f-mm": {title: "図の囲み", column: "you", ask: "?", choices: ["A"], rank: 3, updatedAt: now, detail: "```mermaid\nflowchart LR\n  A --> B\n```"},
  "f-open": {title: "閉じない囲み", column: "you", ask: "?", choices: ["A"], rank: 4, updatedAt: now, detail: "```js\n- item"}
};
__emitSnap();
var jsRow = __rowWith("囲みあり"), jsPre = __pres(jsRow);
__a("code_fence_becomes_pre: ``` の囲みは中身を書かれたまま（字下げ・記号を保って）1 つの <pre class=\"md-code\"> で出し、前後の文はそのまま出す",
  [jsPre.length, jsPre[0] && jsPre[0].className, jsPre[0] && jsPre[0].textContent, jsRow.textContent.indexOf("根拠: 囲みの下の文") >= 0].join("|"),
  "1|md-code|if(x){\n  - not a list\n  **not bold** <img src=x onerror=alert(1)>\n}|true");
__a("code_fence_no_markup: 囲みの中は箇条書き・太字・HTML として解かない（要素を作らない）",
  __walk(jsPre[0], function(x){ return x.tagName !== "#TEXT" && x !== jsPre[0]; }).length, "0");
__a("code_fence_keeps_blank_lines: 言語を書かない囲みも <pre> で出し、空行も中身として残す",
  __pres(__rowWith("言語なし")).map(function(x){ return x.textContent; }).join(""), "$ bash scripts/test.sh\n\nok all");
__a("code_fence_mermaid_as_code: mermaid の囲みも、図に描けるまでは同じ <pre> のコードとして出す",
  __pres(__rowWith("図の囲み")).map(function(x){ return x.textContent; }).join(""), "flowchart LR\n  A --> B");
var opRow = __rowWith("閉じない囲み");
__a("code_fence_unclosed_is_text: 閉じていない囲みは <pre> にせず、今までどおり文と箇条書きで出す",
  __pres(opRow).length + "|" + (opRow.textContent.indexOf("```js") >= 0) + "|" + __walk(opRow, function(x){ return x.tagName === "LI" && x.textContent === "item"; }).length, "0|true|1");
__R.push("DONE\tcompleted\tyes\tyes");
if(typeof process !== "undefined" && process.stdout){ process.stdout.write(__R.join("\n") + "\n"); } else { __R.join("\n"); }
JS
} >"$WORK/runner-fence.js"

# detail の markdown: 表・引用・取り消し線・チェックの印を要素にし、HTML は要素にしない。区切りの「---」や列のそろわない表は今までどおり文
{ cat "$WORK/harness.js" "$WORK/script.js"; cat <<'JS'
var __R = [];
function __a(name, actual, expected){ var a = String(actual).replace(/\n/g, "\\n"), e = String(expected).replace(/\n/g, "\\n"); __R.push((a === e ? "OK\t" : "NG\t") + name + "\t" + a + "\t" + e); }
function __rowWith(label){
  return __walk(__BY_ID["col-you"], function(x){ return x.tagName === "LI" && /\bitem\b/.test(x.className || "") && x.textContent.indexOf(label) >= 0; })[0];
}
function __tags(row, tag){ return __walk(row, function(x){ return x.tagName === tag; }); }
var now = new Date().toISOString();
__DOCS = {
  "m-table": {title: "表あり", column: "you", ask: "?", choices: ["A"], rank: 1, updatedAt: now,
    detail: "おすすめ: A\n| 案 | 費用 | 備考 |\n|:---|---:|:---:|\n| A | 10 | `a|b` と **太字** |\n| B | 20 | x \\| y <img src=x onerror=alert(1)> |\n根拠: 表の下の文"},
  "m-ragged": {title: "列ずれ", column: "you", ask: "?", choices: ["A"], rank: 2, updatedAt: now, detail: "a | b\n|---|---|---|"},
  "m-draft": {title: "下書き", column: "you", ask: "?", choices: ["A"], rank: 3, updatedAt: now, detail: "--- 投稿する文面 ---\nA | B の比較です\n---"},
  "m-quote": {title: "引用あり", column: "you", ask: "?", choices: ["A"], rank: 4, updatedAt: now, detail: "> 1 行目 **強調**\n> 2 行目\n>\n> 別の段落\n引用の外"},
  "m-misc": {title: "その他", column: "you", ask: "?", choices: ["A"], rank: 5, updatedAt: now, detail: "- [ ] まだ\n- [x] 済み ~~古い案~~\n  1. 入れ子の番号"}
};
__emitSnap();

var tRow = __rowWith("表あり"), tables = __tags(tRow, "TABLE");
var ths = __tags(tRow, "TH").map(function(x){ return x.textContent + ":" + (x.style.textAlign || ""); }).join(",");
var tds = __tags(tRow, "TD").map(function(x){ return x.textContent; });
__a("md_table: 区切りの行がある表は <table> になり、見出し・揃え・セルの中身を出す",
  [tables.length, ths, tds.length, tds[0], tds[1], tds[3]].join("|"), "1|案:left,費用:right,備考:center|6|A|10|B");
var cell3 = __tags(tRow, "TD")[2];
__a("md_table_inline: セルの中の行内コードの | はセルを分けず、太字・コードは要素にする",
  cell3.textContent + "|" + __tags(cell3, "CODE").length + "|" + __tags(cell3, "STRONG").length, "a|b と 太字|1|1");
__a("md_table_escape_and_no_html: 「\\|」はセルの中の | として出し、HTML のタグは要素にしない",
  tds[5] + "|" + __tags(tRow, "IMG").length, "x | y <img src=x onerror=alert(1)>|0");
__a("md_table_keeps_text_around: 表の前後の行と、行頭の「おすすめ:」「根拠:」の色付けはそのまま",
  __walk(tRow, function(x){ return /\bt-ok\b/.test(x.className || "") || /\bt-src\b/.test(x.className || ""); }).length + "|" + (tRow.textContent.indexOf("表の下の文") >= 0), "2|true");
__a("md_table_ragged_is_text: 見出しと区切りの列の数がそろわないときは表にせず、文のまま出す",
  __tags(__rowWith("列ずれ"), "TABLE").length + "|" + (__rowWith("列ずれ").textContent.indexOf("|---|---|---|") >= 0), "0|true");
__a("md_draft_delimiters_stay_text: 投稿の下書きを囲む「---」の行は、表にも線にもせず文のまま出す",
  __tags(__rowWith("下書き"), "TABLE").length + "|" + __tags(__rowWith("下書き"), "HR").length + "|" + (__rowWith("下書き").textContent.indexOf("--- 投稿する文面 ---A | B の比較です---") >= 0), "0|0|true");
var qRow = __rowWith("引用あり"), bq = __tags(qRow, "BLOCKQUOTE");
__a("md_blockquote: 「>」の行は 1 つの引用にまとめ、空の「>」で段落を分け、引用の外の行は外に出す",
  [bq.length, bq[0] && __tags(bq[0], "P").length, bq[0] && __tags(bq[0], "STRONG").length, bq[0] && bq[0].textContent.indexOf("引用の外") < 0, qRow.textContent.indexOf("引用の外") >= 0].join("|"), "1|2|1|true|true");
var mRow = __rowWith("その他");
__a("md_checkbox_and_strike: 「- [ ]」「- [x]」は押せない印で出し、~~ ~~ は取り消し線にする",
  __walk(mRow, function(x){ return /\bmd-check\b/.test(x.className || ""); }).map(function(x){ return x.textContent; }).join("") + "|" + __tags(mRow, "INPUT").length + "|" + __tags(mRow, "DEL").map(function(x){ return x.textContent; }).join(""),
  "\u2610 \u2611 |0|古い案");
__a("md_nested_ordered: 字下げした番号付きの項目は、番号付きの一覧として右にずらして出す",
  __tags(mRow, "OL").length + "|" + (__tags(__tags(mRow, "OL")[0], "LI")[0].style.marginLeft || ""), "1|2ch");
__R.push("DONE\tcompleted\tyes\tyes");
if(typeof process !== "undefined" && process.stdout){ process.stdout.write(__R.join("\n") + "\n"); } else { __R.join("\n"); }
JS
} >"$WORK/runner-markdown.js"

# URL の #<項番> で開くと、その項目の区分と行を開いて送る（前の日の DONE でも出す）
{ echo 'var __HASH = "#3";'; cat "$WORK/harness.js" "$WORK/script.js"; cat <<'JS'
var __R = [];
function __a(name, actual, expected){ __R.push((String(actual) === String(expected) ? "OK\t" : "NG\t") + name + "\t" + actual + "\t" + expected); }
function __rowOf(ulId, label){
  return __BY_ID[ulId].children.filter(function(li){ return li.tagName === "LI" && li.textContent.indexOf(label) >= 0; })[0];
}
var now = new Date().toISOString();
__DOCS = {};
__emitSnap();
__DOCS = {
  "todo-a": {no: 1, title: "TODO A", column: "you", ask: "?", choices: ["A"], updatedAt: now},
  "wait-b": {no: 2, title: "待ち B", column: "waiting", ask: "待つ", waitFor: "https://github.com/o/r/pull/2", updatedAt: now},
  "done-c": {no: 3, title: "前の日に済んだ C", column: "done", ask: "済み", doneBy: "user", choices: ["A"], reply: "やらない", repliedAt: "2020-01-01T00:00:00Z", handledAt: "2020-01-01T00:00:00Z", updatedAt: "2020-01-01T00:00:00Z"},
  "_seq": {lastNo: 3}
};
__emitSnap();
var doneRow = __rowOf("col-done", "前の日に済んだ C");
__a("hash_link_opens_and_scrolls_to_item: 最初の空の通知のあとに届いた #3 の、前の日の DONE の項目を出し、DONE の区分と行を開いて送り、枠を付ける",
  [!!doneRow, __FOLDS[2].open, doneRow && doneRow.children[0].open, doneRow && /\btarget\b/.test(doneRow.className), doneRow && doneRow._scrolled].join("|"),
  "true|true|true|true|1");
var noLinks = __walk(__BY_ID["col-you"], function(x){ return x.tagName === "A" && /\bno\b/.test(x.className); });
__a("各カードの行の頭に #<項番> のリンクを出す（_seq は項目として出さない）",
  noLinks.map(function(x){ return x.textContent + ">" + x.href; }).join(",") + "|" + __BY_ID["n-you"].textContent + "|" + __rowOf("col-you", "TODO A").textContent.indexOf("#1TODO A"),
  "#1>#1|1|0");
window.location.hash = "#2";
window.trigger("hashchange");
var waitRow = __rowOf("col-waiting", "待ち B");
__a("hash_link_opens_and_scrolls_to_item: # が変わると、その項目を開いて送り、前の日の DONE はもう出さない",
  [waitRow.children[0].open, waitRow._scrolled, /\btarget\b/.test(waitRow.className), !!__rowOf("col-done", "前の日に済んだ C")].join("|"),
  "true|1|true|false");
__emitSnap();
var waitRow2 = __rowOf("col-waiting", "待ち B");
__a("hash_link_opens_and_scrolls_to_item: 開いたあとの更新では送り直さず、開いたままにする",
  [waitRow2.children[0].open, waitRow2._scrolled].join("|"), "true|0");
window.location.hash = "#todo-a";
window.trigger("hashchange");
__a("hash_link_opens_and_scrolls_to_item: #<項目の ID> でも開く", __rowOf("col-you", "TODO A")._scrolled, "1");
window.location.hash = "#99";
window.trigger("hashchange");
__a("hash_link_opens_and_scrolls_to_item: ボードに無い項番は、まだ無いと出す", __BY_ID["status"].textContent, "Item #99 is not on the board yet.");
__DOCS["late-d"] = {title: "あとから番号が付いた D", column: "you", ask: "?", choices: ["A"], updatedAt: now};
__emitSnap();
__DOCS["late-d"].no = 99;
__emitSnap();
var lateRow = __rowOf("col-you", "あとから番号が付いた D");
__a("hash_link_opens_and_scrolls_to_item: ほかのカードがある通知のあとに項番が付いて届いた行き先も開いて送る",
  [lateRow.children[0].open, lateRow._scrolled].join("|"), "true|1");
__R.push("DONE\tcompleted\tyes\tyes");
if(typeof process !== "undefined" && process.stdout){ process.stdout.write(__R.join("\n") + "\n"); } else { __R.join("\n"); }
JS
} >"$WORK/runner-hash.js"

# #47-1: onSnapshot の無いポーリング表示で、送信前に始まった古い col.get() が遅れて返っても PROCESSING を解除しない
{ cat "$WORK/harness.js"; cat <<'JS'
var __POLL_INT = null;
var __PENDING_GET = null;
__GLOBAL.setInterval = function(fn, ms){ if(ms === 30000 && !__POLL_INT) __POLL_INT = fn; return 1; };
__DB.collection = function(name){
  return {
    get: function(){
      var snapDocs = Object.keys(__DOCS).map(function(id){
        var copy = JSON.parse(JSON.stringify(__DOCS[id]));
        return {id: id, data: function(){ return copy; }};
      });
      if(__PENDING_GET === "defer"){
        return {then: function(ok){ __PENDING_GET = function(){ ok({docs: snapDocs}); }; }};
      }
      return new __SyncThen({docs: snapDocs});
    },
    doc: function(id){
      return {
        update: function(patch){
          var cur = __DOCS[id] || (__DOCS[id] = {});
          Object.keys(patch).forEach(function(k){ cur[k] = patch[k]; });
          return new __SyncThen(true);
        }
      };
    }
  };
};
__DOCS = {"poll-1": {title: "ポーリング案件", column: "you", rank: 1, rankReason: "r", ask: "?", choices: ["A"], reply: "A", repliedAt: "2026-12-10T05:00:00Z", handledAt: "", updatedAt: new Date().toISOString()}};
JS
cat "$WORK/script.js"; cat <<'JS'
__PENDING_GET = "defer";
if(__POLL_INT) __POLL_INT();
var resolveStaleGet = __PENDING_GET;
__PENDING_GET = null;
__walk(__BY_ID["col-you"], function(x){ return x.tagName === "BUTTON" && /^Send to Claude/.test(x.textContent); })[0].trigger("click");
if(typeof resolveStaleGet === "function") resolveStaleGet();
var pollProc = __walk(__BY_ID["col-you"], function(x){ return /\bsep\b/.test(x.className || "") && x.textContent.indexOf("PROCESSING") >= 0; }).length;
var pollRep = __walk(__BY_ID["col-you"], function(x){ return /\bsep\b/.test(x.className || "") && x.textContent.indexOf("REPLIED") >= 0; }).length;
var pollGot = pollProc + "|" + pollRep + "|" + !!__DOCS["poll-1"].sentAt;
var pollOut = (pollGot === "0|1|false" ? "OK" : "NG") + "\tpolling_send_keeps_replied: ポーリング表示でも Send to Claude は db に書かず、古い読み直しが遅れて返っても REPLIED のまま\t" + pollGot + "\t0|1|false";
if(typeof process !== "undefined" && process.stdout){ process.stdout.write(pollOut + "\nDONE\tcompleted\tyes\tyes\n"); } else { pollOut + "\nDONE\tcompleted\tyes\tyes"; }
JS
} >"$WORK/runner-poll.js"

ran_any=0
if command -v node >/dev/null 2>&1; then
  ran_any=1
  node_out="$(node "$WORK/runner.js")" || FAILED=1
  run_js_suite "node" "${node_out:-}"
  noroom_out="$(node "$WORK/runner-noroom.js")" || FAILED=1
  run_js_suite "node(room なし)" "${noroom_out:-}"
  hash_out="$(node "$WORK/runner-hash.js")" || FAILED=1
  run_js_suite "node(#項番)" "${hash_out:-}"
  poll_out="$(node "$WORK/runner-poll.js")" || FAILED=1
  run_js_suite "node(polling)" "${poll_out:-}"
  mermaid_out="$(node "$WORK/runner-mermaid.js")" || FAILED=1
  run_js_suite "node(mermaid)" "${mermaid_out:-}"
  fence_out="$(node "$WORK/runner-fence.js")" || FAILED=1
  run_js_suite "node(囲み)" "${fence_out:-}"
  md_out="$(node "$WORK/runner-markdown.js")" || FAILED=1
  run_js_suite "node(markdown)" "${md_out:-}"
fi
if command -v osascript >/dev/null 2>&1; then
  ran_any=1
  jxa_out="$(osascript -l JavaScript "$WORK/runner.js")" || FAILED=1
  run_js_suite "osascript" "${jxa_out:-}"
  jxa_noroom="$(osascript -l JavaScript "$WORK/runner-noroom.js")" || FAILED=1
  run_js_suite "osascript(room なし)" "${jxa_noroom:-}"
  jxa_hash="$(osascript -l JavaScript "$WORK/runner-hash.js")" || FAILED=1
  run_js_suite "osascript(#項番)" "${jxa_hash:-}"
  jxa_poll="$(osascript -l JavaScript "$WORK/runner-poll.js")" || FAILED=1
  run_js_suite "osascript(polling)" "${jxa_poll:-}"
  jxa_mermaid="$(osascript -l JavaScript "$WORK/runner-mermaid.js")" || FAILED=1
  run_js_suite "osascript(mermaid)" "${jxa_mermaid:-}"
  jxa_fence="$(osascript -l JavaScript "$WORK/runner-fence.js")" || FAILED=1
  run_js_suite "osascript(囲み)" "${jxa_fence:-}"
  jxa_md="$(osascript -l JavaScript "$WORK/runner-markdown.js")" || FAILED=1
  run_js_suite "osascript(markdown)" "${jxa_md:-}"
fi
if [ "$ran_any" -eq 0 ]; then
  if [ "${CI:-}" = "true" ]; then
    echo "FAIL CI 環境で JS ランタイム（node または osascript）が見つからない"
    exit 1
  fi
  echo "skip JS ランタイム（node / osascript）が無いため静的検査のみ実行"
fi

exit "$FAILED"
