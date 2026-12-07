#!/bin/bash
#
# board.html のスキーマ整合・XSS 防止契約の静的検査と、インライン JS の状態遷移テスト。
#   bash skills/flow-board/scripts/board-html.test.sh
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
HTML="$DIR/../assets/board.html"
BOARD_PY="$DIR/board.py"
COLLECT_PY="$DIR/../../flow-retro/scripts/collect.py"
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
static_out="$(python3 - "$HTML" "$BOARD_PY" "$COLLECT_PY" "$WORK/script.js" <<'PY'
import ast
import re
import sys

html_path, board_py_path, collect_py_path, out_js = sys.argv[1:5]
with open(html_path, encoding="utf-8") as f:
    html = f.read()
with open(board_py_path, encoding="utf-8") as f:
    board_py = f.read()
with open(collect_py_path, encoding="utf-8") as f:
    collect_py = f.read()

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
clear_contract_ok = {"choices", "links", "detail", "hold", "remindAt", "doneBy"}.issubset(clear_keys)

tags_m = re.search(r"var\s+TAGS\s*=\s*\{([\s\S]*?)\};", js)
tag_keys = set(re.findall(r'"([^"]+)"\s*:', tags_m.group(1))) if tags_m else set()
rec_words = {"おすすめ", "推奨", "recommended", "recommendation"}
rec_in_collect = all(w in collect_py.lower() for w in rec_words)
rec_contract_ok = rec_words.issubset({k.lower() for k in tag_keys}) and rec_in_collect

print("script_count=1")
print("missing_ids=" + (",".join(missing_ids) if missing_ids else "none"))
print("cols=" + ",".join(cols))
print("unsafe=" + (",".join(unsafe) if unsafe else "none"))
print("reply_contract=" + ("ok" if reply_contract_ok else "ng"))
print("clear_contract=" + ("ok" if clear_contract_ok else "ng"))
print("rec_contract=" + ("ok" if rec_contract_ok else "ng"))
PY
)"

val_of() { sed -n "s/^$1=//p" <<<"$static_out"; }
check "board.html にインライン script が 1 つある" "$(val_of script_count)" "1"
check "JS が参照する DOM ID がすべて HTML に存在する" "$(val_of missing_ids)" "none"
check "COLS が you,waiting,done の 3 列である" "$(val_of cols)" "you,waiting,done"
check "innerHTML 等の危険な DOM 挿入を使わない" "$(val_of unsafe)" "none"
check "返事欄 4 キーが board.py の FORBIDDEN に含まれ JS 側でも使われている" "$(val_of reply_contract)" "ok"
check "聞き方のクリア対象欄が board.py の CLEAR と整合する" "$(val_of clear_contract)" "ok"
check "おすすめ見出し語が collect.py と一致する" "$(val_of rec_contract)" "ok"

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
__El.prototype.setAttribute = function(k, v){ this.attrs[k] = String(v); };
__El.prototype.removeAttribute = function(k){ delete this.attrs[k]; };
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
__mk("div", "receipt", {"hidden": ""});
__mk("span", "n-you");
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
__GLOBAL.window = {
  claude: { use: function(cap){ return new __SyncThen(cap === "db" ? __DB : null); } }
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
    remindAt: "2026-12-10",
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
__assert("Save reply が選択肢・補足・当時の state/detail/choices 履歴を保存し updatedAt を変えない",
  [
    p1.id,
    p1.patch.reply,
    p1.patch.replyNote,
    p1.patch.replies.length,
    p1.patch.replies[0].state === origTodoState,
    p1.patch.replies[0].detail === origTodoDetail,
    p1.patch.replies[0].choices.join("/"),
    p1.patch.updatedAt === undefined
  ].join("|"),
  "todo-1|マージする|よろしく|1|true|true|マージする/待つ|true");
__assert("返信保存後は REPLIED に移り TODO 件数が 0 になる", __BY_ID["n-you"].textContent, "0");

var holdRow = __BY_ID["col-hold"].children[0];
__buttons(holdRow, "Back to TODO")[0].trigger("click");
var pHold = __PATCHES[__PATCHES.length - 1];
__assert("保留解除で hold=false かつ古い remindAt を空に戻す", pHold.id + ":" + pHold.patch.hold + ":" + pHold.patch.remindAt, "hold-1:false:");

var unheldRow = __BY_ID["col-you"].children[0];
__buttons(unheldRow, "Won't do")[0].trigger("click");
var pClose = __PATCHES[__PATCHES.length - 1];
__assert("補足なしの Won't do は即 DONE に移し doneBy=user と handledAt を入れる",
  [pClose.id, pClose.patch.reply, pClose.patch.column, pClose.patch.doneBy, pClose.patch.hold, pClose.patch.remindAt, !!pClose.patch.handledAt].join("|"),
  "hold-1|やらない|done|user|false||true");

var repliedRows = __walk(__BY_ID["col-you"], function(x){ return x.tagName === "LI" && x.textContent.indexOf("回答済み案件") >= 0; });
__buttons(repliedRows[0], "Undo reply")[0].trigger("click");
var pUndo = __PATCHES[__PATCHES.length - 1];
__assert("Undo reply で処理済みの handledAt まで巻き戻り未処理返信が消える",
  [pUndo.id, pUndo.patch.reply, pUndo.patch.repliedAt, pUndo.patch.replies.length].join("|"),
  "replied-1||2026-12-06T01:00:00Z|1");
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

ran_any=0
if command -v node >/dev/null 2>&1; then
  ran_any=1
  node_out="$(node "$WORK/runner.js")" || FAILED=1
  run_js_suite "node" "${node_out:-}"
fi
if command -v osascript >/dev/null 2>&1; then
  ran_any=1
  jxa_out="$(osascript -l JavaScript "$WORK/runner.js")" || FAILED=1
  run_js_suite "osascript" "${jxa_out:-}"
fi
if [ "$ran_any" -eq 0 ]; then
  if [ "${CI:-}" = "true" ]; then
    echo "FAIL CI 環境で JS ランタイム（node または osascript）が見つからない"
    exit 1
  fi
  echo "skip JS ランタイム（node / osascript）が無いため静的検査のみ実行"
fi

exit "$FAILED"
