"""手元に置いたボードの正本を読み書きする。Artifact の read_db に当たる export と、write_db に当たる apply を持つ。

置き場は <置き場>/items/<項目の ID>.json と <置き場>/archive/<項目の ID>.json。1 ファイルが 1 件である。

使い方:
  yt board export --store <置き場> --out <フォルダ> [--collection items|archive]
      正本を <フォルダ>/<collection>/<項目の ID>.json に書き出す。board pending・writes・mark-sent・receipt・archive の
      --board には、この <フォルダ> を渡す（read_db に out_dir を付けて書き出したフォルダと同じ形）。
      items と archive は、別のフォルダに書き出す（--board はフォルダの下をすべて読むため）。
  yt board apply --store <置き場> --writes <ファイル> [--item <項目の ID>]
      board writes・mark-sent・receipt・archive が出した writes（write_db の batch と同じ形）を、正本に書く。
      --item を付けたときは、items のその項目 1 件への update だけを受け付ける（作業のセッションが担当項目だけを更新するときに使う）。
      書く直前の正本に対して board-guard と同じ検査を行い、1 つでも当たれば 1 件も書かずに止める。
      writes を作ったあとに正本が変わっていたとき（返事が届いた、項番が進んだ、項目が消えた）も止める。

書き出しを読んでから apply するまでに届いた返事は、書き出しに無いので handledAt が進まず、未処理のまま残る。
"""
from contextlib import contextmanager
import fcntl
import json
import os
import sys
from typing import Any, Dict, Iterator, List, Optional, Tuple

from yt.board_guard import apply_update_patch, validate_write_docs
from yt.util import parse_iso_epoch, save_json_atomic

COLLECTIONS = ("items", "archive")
OPS = ("set", "update", "delete")


def _safe_doc_id(doc_id: Any) -> bool:
    return isinstance(doc_id, str) and bool(doc_id) and os.path.basename(doc_id) == doc_id and not doc_id.startswith(".")


def _read_doc(path: str) -> Tuple[Optional[Dict[str, Any]], str]:
    """JSON のオブジェクト 1 件を (中身, "") で返す。読めなければ (None, 理由)。"""
    try:
        with open(path, encoding="utf-8") as f:
            doc = json.load(f)
    except (OSError, ValueError) as e:
        return None, str(e)
    if not isinstance(doc, dict):
        return None, "JSON のルートがオブジェクトではない"
    return doc, ""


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
        doc, err = _read_doc(path)
        if doc is None:
            # 読めない項目を飛ばすと、その項目への書き込みが既存の返事を消す。止めて直させる。
            sys.exit(f"{path}: 読めない（{err}）")
        docs[fn[: -len(".json")]] = doc
    return docs


def export(args: Any) -> None:
    out, store = os.path.abspath(args.out), os.path.abspath(args.store)
    dest = os.path.join(out, args.collection)
    if os.path.commonpath([out, store]) == store:
        sys.exit(f"{args.out}: 書き出し先に正本の置き場の中は選べない（正本の項目を消してしまうため）")
    for other in COLLECTIONS:
        if other != args.collection and os.path.isdir(os.path.join(out, other)):
            # --board はフォルダの下をすべて読むので、混ぜると退避した項目が今ある項目として読まれる
            sys.exit(f"{args.out}: {other} を書き出したフォルダには {args.collection} を書き出せない。別のフォルダを --out に渡す")
    with store_lock(args.store):
        docs = read_collection(args.store, args.collection)
        os.makedirs(dest, exist_ok=True)
        # 前の書き出しの項目を残すと、正本から消えた項目が今ある項目として読まれる
        for fn in os.listdir(dest):
            if fn.endswith(".json"):
                os.unlink(os.path.join(dest, fn))
        for doc_id, doc in docs.items():
            save_json_atomic(os.path.join(dest, doc_id + ".json"), doc)
    print(out)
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
                data, err = _read_doc(os.path.expanduser(fpath))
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


def _same_time(a: Any, b: Any) -> bool:
    a, b = str(a or "").strip(), str(b or "").strip()
    return a == b or (parse_iso_epoch(a) is not None and parse_iso_epoch(a) == parse_iso_epoch(b))


def _stale_problems(writes: List[Dict[str, Any]], live: Dict[str, Dict[str, Dict[str, Any]]]) -> List[str]:
    """writes を作ったあとに正本が変わっていると起きる壊れ方を挙げる。

    フックは書き出したときの控えと照合するので見つけられないが、ここは正本そのものと照合できる。
    """
    problems: List[str] = []
    redo = "board export で書き出し直してからやり直す"
    seq = live["items"].get("_seq")
    seq_last = seq["lastNo"] if isinstance(seq, dict) and isinstance(seq.get("lastNo"), int) else 0
    lower_ids = {name: {k.lower(): k for k in live[name]} for name in COLLECTIONS}
    archived = {w["doc_id"]: w["data"] for w in writes if w["collection"] == "archive" and w["op"] != "delete"}
    for w in writes:
        doc_id, op, data = w["doc_id"], w["op"], w["data"]
        old = live[w["collection"]].get(doc_id)
        if op == "update" and old is None:
            problems.append(f"- {doc_id}: 正本に無い項目への update。書き出したあとに消えた項目なので、{redo}")
        twin = lower_ids[w["collection"]].get(doc_id.lower())
        if op == "set" and old is None and twin:
            problems.append(f"- {doc_id}: 大文字・小文字だけが違う項目 {twin} がある（同じファイルに書かれ、返事が消える）。{twin} を update する")
        if w["collection"] != "items" or doc_id.startswith("_"):
            continue
        old = old or {}
        if op == "delete":
            arc = archived.get(doc_id)
            if arc is not None and not all(_same_time(old.get(k), arc.get(k)) for k in ("repliedAt", "updatedAt")):
                problems.append(f"- {doc_id}: 退避の writes を作ったあとに項目が変わった（退避すると、あとから届いた返事が消える）。{redo}")
            continue
        no = data.get("no")
        if isinstance(no, int) and not isinstance(no, bool) and no != old.get("no") and no <= seq_last:
            problems.append(f"- {doc_id}: 項番 #{no} は、振った最後の項番（{seq_last}）以下。書き出したあとに項番が進んだので、{redo}")
        hnd = data.get("handledAt")
        if isinstance(hnd, str) and hnd.strip():
            replies = [h.get("repliedAt") for h in (old.get("replies") or []) if isinstance(h, dict)]
            if not any(_same_time(hnd, t) for t in [old.get("handledAt"), old.get("repliedAt")] + replies if t):
                problems.append(
                    f"- {doc_id}: handledAt（{hnd}）が、正本にある返事の時刻のどれでもない。"
                    "進めた返事の repliedAt を入れる（今の時刻を入れると、読んでいない返事まで処理済みになる）"
                )
    return problems


def apply(args: Any) -> None:
    raw_item = getattr(args, "item", None)
    only_item = ""
    if raw_item is not None:
        only_item = str(raw_item).strip()
        if not only_item or not _safe_doc_id(only_item) or only_item.startswith("_"):
            sys.exit(f"{raw_item!r}: --item には空でないボード項目の ID を指定する")
    writes = _load_writes(args.writes)
    if only_item and (
        len(writes) != 1
        or writes[0]["collection"] != "items"
        or writes[0]["op"] != "update"
        or writes[0]["doc_id"] != only_item
    ):
        reason = (
            "YOUR TURN!!! への書き込みを止めました（1 件も書いていません）。\n"
            f"- --item {only_item}: 担当項目 {only_item} 1 件への update だけを書けます"
            "（別項目の変更・新規作成と項番採番・削除・退避は窓口に任せてください）"
        )
        _record_stop(reason)
        sys.exit(reason)
    with store_lock(args.store):
        live = {name: read_collection(args.store, name) for name in COLLECTIONS}
        item_docs = [{"doc_id": w["doc_id"], "op": w["op"], "data": w["data"]} for w in writes if w["collection"] == "items"]
        reply_lines, hard_problems, soft_problems = validate_write_docs(item_docs, existing_items=live["items"])
        problems = reply_lines + hard_problems + soft_problems + _stale_problems(writes, live)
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
