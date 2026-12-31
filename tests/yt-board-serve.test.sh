#!/bin/bash
# 手元に置いたボードの正本を配るサーバー（scripts/yt/board_serve.py・board serve）のテスト。
#   bash tests/yt-board-serve.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
SRV=""
cleanup() { [ -n "$SRV" ] && kill "$SRV" 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT

export YOUR_TURN_STATE_DIR="$WORK/state"
export BOARD_GUARD_STATE_DIR="$WORK/bg-state"
export YOUR_TURN_CONFIG_DIR="$WORK/cfg"
export STOP_LOG_FILE="$WORK/log/stop-log.jsonl"
mkdir -p "$WORK/state" "$WORK/bg-state" "$WORK/cfg"

FAILED=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

STORE="$WORK/store"
mkdir -p "$STORE/items"
printf '%s' '{"column":"you","ask":"A を進める？","choices":["はい","いいえ"],"detail":"本文 A","handledAt":"","updatedAt":"2026-01-01T00:00:00Z","no":1}' >"$STORE/items/note-a.json"
printf '%s' '{"lastNo":1}' >"$STORE/items/_seq.json"

python3 -B "$YT" board serve --store "$STORE" --port 0 --allow-host board.example.test >"$WORK/url.txt" 2>"$WORK/srv.err" &
SRV=$!
for _ in $(seq 1 50); do [ -s "$WORK/url.txt" ] && break; sleep 0.1; done
BASE="$(head -1 "$WORK/url.txt")"
BASE="${BASE%/}"
check "待ち受けた URL を 1 行で出す（127.0.0.1 だけで待ち受ける）" "$(printf '%s' "$BASE" | sed 's/:[0-9]*$//')" "http://127.0.0.1"

# req <メソッド> <パス> [本文] [ヘッダー名=値 ...] → "<状態> <本文>" を出す。TOKEN があれば付ける（NOTOKEN=1 で外す）
cat >"$WORK/req.py" <<'PY'
import http.client, os, sys, urllib.parse
base, method, path = sys.argv[1], sys.argv[2], sys.argv[3]
body = sys.argv[4].encode("utf-8") if len(sys.argv) > 4 and sys.argv[4] else None
u = urllib.parse.urlsplit(base)
headers = {}
if os.environ.get("TOKEN") and not os.environ.get("NOTOKEN"):
    headers["X-Your-Turn-Token"] = os.environ["TOKEN"]
if body is not None:
    headers["Content-Type"] = "application/json"
for kv in sys.argv[5:]:
    k, _, v = kv.partition("=")
    headers[k] = v
c = http.client.HTTPConnection(u.hostname, u.port, timeout=5)
c.request(method, path, body=body, headers=headers)
r = c.getresponse()
sys.stdout.write(f"{r.status} {r.read().decode('utf-8')}")
PY
req() { python3 -B "$WORK/req.py" "$BASE" "$@"; }

page="$(req GET /)"
check "ページを返す" "${page%% *}" "200"
check "ページは同梱の board.html で、保存先の口をこのサーバーに差し替えている" "$(grep -c -e '<title>YOUR TURN!!!</title>' -e 'window.claude = {use' <<<"$page")" "2"
TOKEN="$(sed -n 's/.*var TOKEN = "\([^"]*\)";.*/\1/p' <<<"$page" | head -1)"
export TOKEN
check "ページに、保存に要る合言葉を埋める" "$([ "${#TOKEN}" -ge 32 ] && echo long || echo short)" "long"

check "合言葉の無い読み取りを断る" "$(NOTOKEN=1 req GET /api/items | cut -c1-3)" "403"
check "項目の一覧を返す" "$(req GET /api/items | sed 's/^200 //' | jq -c '[.[].id]')" '["_seq","note-a"]'
check "項目 1 件を返す" "$(req GET /api/items/note-a | sed 's/^200 //' | jq -c '[.id, .data.ask]')" '["note-a","A を進める？"]'

# --- 人が書く欄だけを保存できる ---
REPLY='{"reply":"はい","replyNote":"","repliedAt":"2026-01-02T00:00:00.000Z","replyId":"r_1","replies":[{"replyId":"r_1","repliedAt":"2026-01-02T00:00:00.000Z","reply":"はい"}]}'
check "返事を保存できる" "$(req POST /api/items/note-a "$REPLY" | cut -c1-3)" "200"
check "返事は正本に入り、AI が書いた欄は変わらない" "$(jq -c '[.reply, .repliedAt, .ask, .handledAt, .no]' "$STORE/items/note-a.json")" '["はい","2026-01-02T00:00:00.000Z","A を進める？","",1]'
check "保留と並べ替えを保存できる" "$(req POST /api/items/note-a '{"hold":true,"holdAt":"2026-01-02T00:01:00.000Z","userAfter":"","userMovedAt":"2026-01-02T00:01:00.000Z"}' | cut -c1-3):$(jq -c '.hold' "$STORE/items/note-a.json")" "200:true"
before="$(cat "$STORE/items/note-a.json")"
check "AI が書く欄を含む保存を断る" "$(req POST /api/items/note-a '{"reply":"いいえ","ask":"書き換え"}' | cut -c1-3)" "403"
check "処理済みの印を付ける保存を断る" "$(req POST /api/items/note-a '{"handledAt":"2026-01-02T00:00:00.000Z"}' | cut -c1-3)" "403"
check "断った保存では正本を変えない" "$(cat "$STORE/items/note-a.json")" "$before"
check "項番の台帳には書けない" "$(req POST /api/items/_seq '{"hold":true}' | cut -c1-3)" "404"
check "無い項目には書けない（新しい項目を作らない）" "$(req POST /api/items/note-x '{"hold":true}' | cut -c1-3):$([ -e "$STORE/items/note-x.json" ] && echo made || echo none)" "404:none"
check "置き場の外を指す ID には書けない" "$(req POST /api/items/..%2Fescape '{"hold":true}' | cut -c1-3)" "404"

# --- ほかのサイトのページからの送信を断る ---
check "合言葉の無い保存を断る" "$(NOTOKEN=1 req POST /api/items/note-a '{"hold":false}' | cut -c1-3)" "403"
check "JSON の型でない保存を断る（フォームからの送信）" "$(req POST /api/items/note-a '{"hold":false}' 'Content-Type=text/plain' | cut -c1-3)" "415"
check "知らないホスト名での読み取りを断る（名前の付け替え）" "$(req GET / '' 'Host=evil.example.test' | cut -c1-3)" "403"
check "知らないホスト名での保存を断る" "$(req POST /api/items/note-a '{"hold":false}' 'Host=evil.example.test' | cut -c1-3)" "403"
check "--allow-host に渡したホスト名は受け付ける" "$(req GET / '' 'Host=board.example.test' | head -c 3)" "200"
check "--allow-host の名前は、ポートが付いていても受け付ける" "$(req GET / '' 'Host=board.example.test:8787' | head -c 3)" "200"
check "127.0.0.1 と localhost はポート転送でポート番号が変わっても受け付ける" "$(req GET / '' 'Host=localhost:54321' | head -c 3):$(req GET / '' 'Host=127.0.0.1:54321' | head -c 3)" "200:200"
check "ページを、ほかのサイトのページに埋め込ませない" "$(python3 -B -c 'import sys, urllib.request; print(urllib.request.urlopen(sys.argv[1] + "/").headers.get("Content-Security-Policy"))' "$BASE")" "frame-ancestors 'none'"
check "断った保存では正本を変えない（ほかのサイト）" "$(cat "$STORE/items/note-a.json")" "$before"

# --- クライアントやポート転送が途中で接続をリセットしても、トレースバックを出さず動き続ける ---
python3 -B - "$BASE" <<'PY'
import socket, struct, sys, time, urllib.parse
u = urllib.parse.urlsplit(sys.argv[1])
for payload in (b"", b"GET / HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n"):
    s = socket.create_connection((u.hostname, u.port), timeout=5)
    if payload:
        s.sendall(payload)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
    s.close()
time.sleep(0.05)
PY
check "接続リセット後も通常どおり応答し、標準エラーにトレースバックを出さない" "$(req GET / | head -c 3):$(grep -cE 'Traceback|Exception occurred' "$WORK/srv.err")" "200:0"

# --- ページで保存した返事を、窓口が読める ---
python3 -B "$YT" board export --store "$STORE" --out "$WORK/snap" >/dev/null 2>&1
check "ページで保存した返事が pending に出る" "$(python3 -B "$YT" board pending --board "$WORK/snap" --plan 2>/dev/null | jq -r '[.items[] | select(.id == "note-a") | .replies[].reply] | join(",")')" "はい"

# --- 窓口が進め始めた返事は、ページの古い表示から書き換え・取り消しできない ---
python3 -B "$YT" board mark-sent --board "$WORK/snap" >"$WORK/sent.json" 2>/dev/null
python3 -B "$YT" board apply --store "$STORE" --writes "$WORK/sent.json" 2>/dev/null
locked="$(cat "$STORE/items/note-a.json")"
UNDO='{"reply":"","replyNote":"","repliedAt":"","replyId":"","replies":[],"undoneReplies":[{"repliedAt":"2026-01-02T00:00:00.000Z","replyId":"r_1"}]}'
check "進め始めた返事の取り消しを断る" "$(req POST /api/items/note-a "$UNDO" | cut -c1-3)" "409"
check "進め始めた返事の書き直しを断る" "$(req POST /api/items/note-a '{"reply":"いいえ","repliedAt":"2026-01-02T00:02:00.000Z","replyId":"r_2","replies":[]}' | cut -c1-3)" "409"
check "断った取り消しでは返事が残る" "$(cat "$STORE/items/note-a.json")" "$locked"

# --- 差し替えた口を、ページと同じ呼び方で使える ---
if command -v node >/dev/null 2>&1 && node -e 'process.exit(typeof fetch === "function" ? 0 : 1)' 2>/dev/null; then
  sed -n '/<script>/,/<\/script>/p' <<<"${page#* }" | sed -n '1,/<\/script>/p' | sed 's/.*<script>//; s/<\/script>.*//' >"$WORK/shim.js"
  cat >"$WORK/run.js" <<'JS'
const fs = require("fs");
const base = process.argv[2];
const realFetch = fetch;
globalThis.window = globalThis;
globalThis.fetch = (p, init) => realFetch(base + p, init);
eval(fs.readFileSync(process.argv[3], "utf8"));
(async () => {
  const room = await window.claude.use("room");
  const col = (await window.claude.use("db")).collection("items");
  const snap = await col.get();
  const ids = snap.docs.map((d) => d.id).join(",");
  const one = await col.doc("note-a").get();
  await col.doc("note-a").update({hold: false, holdAt: ""});
  let denied = "";
  try { await col.doc("note-a").update({ask: "x"}); } catch (e) { denied = e.code; }
  console.log([room === null, ids, one.data().ask, denied].join("|"));
})().catch((e) => { console.log("error " + (e && (e.code || e.message))); });
JS
  check "差し替えた口で、一覧・1 件の取得・保存ができ、断られた保存は失敗として返る" "$(node "$WORK/run.js" "$BASE" "$WORK/shim.js" 2>&1)" "true|_seq,note-a|A を進める？|http-403"
  check "差し替えた口からの保存が正本に入る" "$(jq -c '.hold' "$STORE/items/note-a.json")" "false"
else
  echo "ok   （node が無いので、差し替えた口の呼び出しの確認は省いた）"
fi

exit "$FAILED"
