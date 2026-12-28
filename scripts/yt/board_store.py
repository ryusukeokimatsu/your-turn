"""手元に置いたボードの正本を読み書きする。Artifact の read_db に当たる export と、write_db に当たる apply を持つ。

置き場は <置き場>/items/<項目の ID>.json と <置き場>/archive/<項目の ID>.json。1 ファイルが 1 件である。

使い方:
  yt board export --store <置き場> --out <フォルダ> [--collection items|archive]
      正本を <フォルダ>/<collection>/<項目の ID>.json に書き出す。board pending・writes・mark-sent・receipt・archive の
      --board には、この <フォルダ> を渡す（read_db に out_dir を付けて書き出したフォルダと同じ形）。
  yt board apply --store <置き場> --writes <ファイル>
      board writes・mark-sent・receipt・archive が出した writes（write_db の batch と同じ形）を、正本に書く。
      書く直前の正本に対して board-guard と同じ検査を行い、1 つでも当たれば 1 件も書かずに止める。

書き出しを読んでから apply するまでに届いた返事は、書き出しに無いので handledAt が進まず、未処理のまま残る。
"""
from contextlib import contextmanager
import fcntl
import json
import os
import sys
from typing import Any, Dict, Iterator, List

from yt.board_guard import apply_update_patch, validate_write_docs
from yt.util import read_json_doc, save_json_atomic

COLLECTIONS = ("items", "archive")
OPS = ("set", "update", "delete")


def _safe_doc_id(doc_id: Any) -> bool:
    return isinstance(doc_id, str) and bool(doc_id) and os.path.basename(doc_id) == doc_id and not doc_id.startswith(".")


@contextmanager
def store_lock(store: str) -> Iterator[None]:
    """置き場を、読み書きのあいだ 1 つの書き手に限る。ロックを取れなければ、読み書きせずに止める。"""
    try:
        os.makedirs(store, exist_ok=True)
        lf = open(os.path.join(store, ".lock"), "a+", encoding="utf-8")
    except OSError as e:
        sys.exit(f"{store}: 置き場をロックできない（{e}）")
    with lf:
        fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lf.fileno(), fcntl.LOCK_UN)


def read_collection(store: str, collection: str) -> Dict[str, Dict[str, Any]]:
    """<置き場>/<collection>/ の全件を {項目の ID: 項目} で返す。読めないファイルがあれば止める。"""
    folder = os.path.join(store, collection)
    docs: Dict[str, Dict[str, Any]] = {}
    if not os.path.isdir(folder):
        return docs
    for fn in sorted(os.listdir(folder)):
        if not fn.endswith(".json") or fn.startswith("."):
            continue
        path = os.path.join(folder, fn)
        doc, err = read_json_doc(path)
        if doc is None:
            # 読めない項目を飛ばすと、その項目への書き込みが既存の返事を消す。止めて直させる。
            sys.exit(f"{path}: 読めない（{err}）")
        docs[fn[: -len(".json")]] = doc
    return docs


def export(args: Any) -> None:
    dest = os.path.join(args.out, args.collection)
    with store_lock(args.store):
        docs = read_collection(args.store, args.collection)
        os.makedirs(dest, exist_ok=True)
        # 前の書き出しの項目を残すと、正本から消えた項目が今ある項目として読まれる
        for fn in os.listdir(dest):
            if fn.endswith(".json"):
                os.unlink(os.path.join(dest, fn))
        for doc_id, doc in docs.items():
            save_json_atomic(os.path.join(dest, doc_id + ".json"), doc)
    print(os.path.abspath(args.out))
    print(f"書き出した: {args.collection} {len(docs)} 件", file=sys.stderr)


def _load_writes(path: str) -> List[Dict[str, Any]]:
    """writes を [{collection, doc_id, op, data}] に直す。file_path の中身は読み込む。形が違えば止める。"""
    try:
        if path == "-":
            raw = json.load(sys.stdin)
        else:
            with open(path, encoding="utf-8") as f:
                raw = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit(f"writes のファイルを読めない: {e}")
    if not isinstance(raw, list) or not all(isinstance(w, dict) for w in raw):
        sys.exit("writes は [{op, collection, doc_id, data または file_path}] の配列で書く（board writes などの出力をそのまま渡す）")
    out: List[Dict[str, Any]] = []
    for w in raw:
        collection, doc_id, op = w.get("collection"), w.get("doc_id"), w.get("op")
        if collection not in COLLECTIONS:
            sys.exit(f"{doc_id}: collection は {' / '.join(COLLECTIONS)} で書く（{collection!r}）")
        if not _safe_doc_id(doc_id):
            sys.exit(f"{doc_id!r}: ファイル名にできない項目の ID")
        if op not in OPS:
            sys.exit(f"{doc_id}: op は {' / '.join(OPS)} で書く（{op!r}）")
        data: Any = {}
        if op != "delete":
            data = w.get("data")
            if not isinstance(data, dict):
                fpath = w.get("file_path")
                if not isinstance(fpath, str) or not fpath:
                    sys.exit(f"{doc_id}: data も file_path も無い")
                data, err = read_json_doc(os.path.expanduser(fpath))
                if data is None:
                    sys.exit(f"{fpath}: 読めない（{err}）")
        out.append({"collection": collection, "doc_id": doc_id, "op": op, "data": data})
    return out


def _record_stop(reason: str) -> None:
    """止めた理由を、フックの board-guard と同じ名前で停止ログに残す（振り返りが止めた件数を数えるため）。"""
    try:
        from yt import stop_log

        out = {"hookSpecificOutput": {"permissionDecision": "deny", "permissionDecisionReason": reason}}
        stop_log.record("your-turn:board-guard", json.dumps(out, ensure_ascii=False), "{}")
    except Exception:  # noqa: BLE001 - 記録できなくても、止める判定は変えない
        pass


def apply(args: Any) -> None:
    writes = _load_writes(args.writes)
    with store_lock(args.store):
        live = {name: read_collection(args.store, name) for name in COLLECTIONS}
        item_docs = [{"doc_id": w["doc_id"], "op": w["op"], "data": w["data"]} for w in writes if w["collection"] == "items"]
        reply_lines, hard_problems, soft_problems = validate_write_docs(item_docs, existing_items=live["items"])
        problems = reply_lines + hard_problems + soft_problems
        for w in writes:
            if w["op"] == "update" and w["doc_id"] not in live[w["collection"]]:
                problems.append(
                    f"- {w['doc_id']}: 正本に無い項目への update。書き出したあとに消えた項目なので、board export で書き出し直してからやり直す"
                )
        if problems:
            reason = "YOUR TURN!!! への書き込みを止めました（1 件も書いていません）。\n" + "\n".join(problems)
            _record_stop(reason)
            sys.exit(reason + "\n内容を直すか、board export で書き出し直してから、やり直してください。")

        # 途中で止まっても項目が消えず、項番が重ならない順に書く: 退避先 → _seq・_receipt → 項目 → 削除
        def order(w: Dict[str, Any]) -> int:
            if w["op"] == "delete":
                return 3
            if w["collection"] == "archive":
                return 0
            return 1 if w["doc_id"].startswith("_") else 2

        for w in sorted(writes, key=order):
            folder = os.path.join(args.store, w["collection"])
            path = os.path.join(folder, w["doc_id"] + ".json")
            if w["op"] == "delete":
                if os.path.isfile(path):
                    os.unlink(path)
                continue
            old = live[w["collection"]].get(w["doc_id"])
            doc = apply_update_patch(old, w["data"]) if w["op"] == "update" else w["data"]
            os.makedirs(folder, exist_ok=True)
            save_json_atomic(path, doc, indent=1, newline=True)
    counts = {op: sum(1 for w in writes if w["op"] == op) for op in OPS}
    print(f"書き込んだ: set {counts['set']} 件・update {counts['update']} 件・delete {counts['delete']} 件", file=sys.stderr)
