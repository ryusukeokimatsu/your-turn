"""手元に置いたボードの正本を、同梱の board.html で開けるように、このマシンの中だけに配る。

使い方:
  yt board serve --store <置き場> [--port <番号>] [--allow-host <ホスト名>]...
      http://127.0.0.1:<番号>/ でボードのページを配る。止めるまで動き続ける（Ctrl+C で止める）。
      ページが使うのは、項目の一覧の取得と、人が書く欄（返事・取り消し・保留・並べ替え）の保存だけである。
      ほかの欄は、ここからは書けない（AI の書き込みは board apply を通す）。
      ほかの端末から開くときは、自分の端末だけに届く経路（VPN など）でこのポートへ転送し、
      その経路でのホスト名を --allow-host に渡す。

board.html は変えずに、保存先の口（window.claude.use("db")）だけを、このサーバーへの HTTP に差し替えて返す。
合図を送る口（room）は無いので、ページは「答えた」とチャットで伝える案内を出す。
"""
import hmac
import http.server
import json
import os
import secrets
import sys
import urllib.parse
from typing import Any, Dict, Optional, Tuple

from yt.board_guard import apply_update_patch
from yt.board_store import read_collection, store_lock
from yt.util import iso_ge, iso_gt, save_json_atomic

# ページから書ける欄。人がページで保存する欄だけで、AI が書く欄（ask・column・detail・handledAt など）は含めない。
HUMAN_FIELDS = frozenset({
    "reply", "replyNote", "repliedAt", "replyId", "replies", "undoneReplies",
    "hold", "holdAt", "userAfter", "userMovedAt",
})
REPLY_FIELDS = frozenset({"reply", "replyNote", "repliedAt", "replyId", "replies", "undoneReplies"})
TOKEN_HEADER = "X-Your-Turn-Token"
MAX_BODY_BYTES = 2 * 1024 * 1024

# board.html が呼ぶ window.claude.use("db") を、このサーバーへの HTTP に載せ替える。room は無い（null）。
SHIM_JS = """
(function(){
  var TOKEN = %(token)s;
  function call(method, path, body){
    var init = {method: method, headers: {"X-Your-Turn-Token": TOKEN}, cache: "no-store"};
    if(body !== undefined){ init.headers["Content-Type"] = "application/json"; init.body = JSON.stringify(body); }
    return fetch(path, init).then(function(r){
      if(!r.ok) throw {code: "http-" + r.status};
      return r.json();
    });
  }
  function snapOf(e){ return {id: e.id, data: function(){ return e.data; }}; }
  var items = {
    get: function(){ return call("GET", "/api/items").then(function(list){ return {docs: list.map(snapOf)}; }); },
    doc: function(id){
      var path = "/api/items/" + encodeURIComponent(id);
      return {
        get: function(){ return call("GET", path).then(snapOf); },
        update: function(patch){ return call("POST", path, patch); }
      };
    }
  };
  window.claude = {use: function(name){
    return Promise.resolve(name === "db" ? {collection: function(){ return items; }} : null);
  }};
})();
"""

PAGE_HEAD = (
    '<!doctype html><html><head><meta charset="utf-8">'
    '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">'
    "<style>[hidden]{display:none!important}img{max-width:100%%}</style>"
    "<script>%s</script></head><body>"
)


def _board_html() -> str:
    path = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))),
                        "skills", "board", "assets", "board.html")
    with open(path, encoding="utf-8") as f:
        return f.read()


def render_page(token: str) -> str:
    shim = SHIM_JS % {"token": json.dumps(token)}
    return PAGE_HEAD % shim + _board_html() + "</body></html>"


def _reply_locked(old: Dict[str, Any], patch: Dict[str, Any]) -> str:
    """窓口が進め始めた返事を、ページの古い表示から書き換え・取り消しさせない。止める理由を返す（止めなければ空文字）。

    ページも同じ条件で止めるが、ページが見ているのは最後に読み直したときの項目である。
    """
    if not REPLY_FIELDS & set(patch):
        return ""
    rep, hnd, fwd = (str(old.get(k) or "").strip() for k in ("repliedAt", "handledAt", "forwardedAt"))
    sent = str(old.get("sentRepliedAt") or "").strip()
    unhandled = bool(rep) and (not hnd or iso_gt(rep, hnd))
    dispatched = bool(fwd) and bool(rep) and iso_ge(fwd, rep)
    if unhandled and not dispatched and old.get("sentAt") and sent and iso_ge(sent, rep):
        return "Claude is processing this reply"
    if "undoneReplies" in patch and fwd and (not hnd or iso_gt(fwd, hnd)):
        return "this reply was dispatched to a work session"
    return ""


def save_human_patch(store: str, doc_id: str, patch: Any) -> Tuple[int, str]:
    """ページからの保存を正本に書く。(HTTP の状態, 理由) を返す。人が書く欄だけを、今ある項目にだけ書く。"""
    if not isinstance(patch, dict) or not patch:
        return 400, "patch must be a JSON object"
    extra = sorted(k for k in patch if k not in HUMAN_FIELDS)
    if extra:
        return 403, "fields not writable from the page: " + ", ".join(extra)
    if not doc_id or doc_id.startswith(("_", ".")) or os.path.basename(doc_id) != doc_id:
        return 404, "no such item"
    with store_lock(store):
        old = read_collection(store, "items").get(doc_id)
        if old is None:
            return 404, "no such item"
        locked = _reply_locked(old, patch)
        if locked:
            return 409, locked
        save_json_atomic(os.path.join(store, "items", doc_id + ".json"), apply_update_patch(old, patch), indent=1, newline=True)
    return 200, ""


class _Handler(http.server.BaseHTTPRequestHandler):
    server_version = "your-turn-board"
    store = ""
    token = ""
    hosts: frozenset = frozenset()
    allow_hosts: frozenset = frozenset()

    def log_message(self, fmt: str, *args: Any) -> None:  # 返事の中身を端末やログに流さない
        return

    def _send(self, status: int, body: bytes, ctype: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        # ほかのサイトのページの中に、このページを埋め込ませない（埋め込んだページ越しに返事を押させない）
        self.send_header("Content-Security-Policy", "frame-ancestors 'none'")
        self.send_header("X-Frame-Options", "DENY")
        self.end_headers()
        self.wfile.write(body)

    def _json(self, status: int, obj: Any) -> None:
        self._send(status, json.dumps(obj, ensure_ascii=False).encode("utf-8"), "application/json; charset=utf-8")

    def _host_ok(self) -> bool:
        # ほかのサイトが名前の付け替えでこのポートへ届いても、ホスト名が違うので受け付けない
        host = (self.headers.get("Host") or "").strip().lower()
        return host in self.hosts or host.rsplit(":", 1)[0] in self.allow_hosts

    def _token_ok(self) -> bool:
        return hmac.compare_digest((self.headers.get(TOKEN_HEADER) or "").encode("utf-8"), self.token.encode("utf-8"))

    def _item_id(self) -> Optional[str]:
        path = urllib.parse.urlsplit(self.path).path
        if not path.startswith("/api/items/"):
            return None
        return urllib.parse.unquote(path[len("/api/items/"):])

    def do_GET(self) -> None:  # noqa: N802 - http.server の決まった名前
        if not self._host_ok():
            return self._json(403, {"error": "host not allowed"})
        path = urllib.parse.urlsplit(self.path).path
        if path == "/":
            return self._send(200, render_page(self.token).encode("utf-8"), "text/html; charset=utf-8")
        if not self._token_ok():
            return self._json(403, {"error": "token required"})
        if path == "/api/items":
            with store_lock(self.store):
                docs = read_collection(self.store, "items")
            return self._json(200, [{"id": k, "data": v} for k, v in docs.items()])
        doc_id = self._item_id()
        if doc_id is not None:
            with store_lock(self.store):
                doc = read_collection(self.store, "items").get(doc_id)
            if doc is not None:
                return self._json(200, {"id": doc_id, "data": doc})
        self._json(404, {"error": "not found"})

    def do_POST(self) -> None:  # noqa: N802
        # 別のサイトのページからは、この独自ヘッダーと JSON の型を付けた送信ができない
        if not self._host_ok() or not self._token_ok():
            return self._json(403, {"error": "not allowed"})
        if (self.headers.get("Content-Type") or "").split(";")[0].strip().lower() != "application/json":
            return self._json(415, {"error": "application/json required"})
        doc_id = self._item_id()
        if doc_id is None:
            return self._json(404, {"error": "not found"})
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except ValueError:
            length = -1
        if length < 0 or length > MAX_BODY_BYTES:
            return self._json(413, {"error": "body too large"})
        try:
            patch = json.loads(self.rfile.read(length).decode("utf-8"))
        except ValueError:
            return self._json(400, {"error": "invalid JSON"})
        status, reason = save_human_patch(self.store, doc_id, patch)
        self._json(status, {"ok": True} if status == 200 else {"error": reason})


def serve(args: Any) -> None:
    store = os.path.abspath(os.path.expanduser(args.store))
    try:
        httpd = http.server.ThreadingHTTPServer(("127.0.0.1", args.port), _Handler)
    except OSError as e:
        sys.exit(f"127.0.0.1:{args.port} で待ち受けられない（{e}）。すでに動いていないか確かめるか、--port で別の番号を指定する")
    port = httpd.server_address[1]
    _Handler.store, _Handler.token = store, secrets.token_urlsafe(32)
    _Handler.hosts = frozenset({f"127.0.0.1:{port}", f"localhost:{port}"})
    # --allow-host の名前は、ポートの有無と番号を問わずに受け付ける（転送の経路でポートが変わるため）
    _Handler.allow_hosts = frozenset(h.strip().lower() for h in (args.allow_host or []) if h.strip())
    httpd.daemon_threads = True
    print(f"http://127.0.0.1:{port}/", flush=True)
    print("ボードを配っています（Ctrl+C で止める）", file=sys.stderr, flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        httpd.server_close()
