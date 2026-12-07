#!/usr/bin/env python3
"""YOUR TURN!!! の項目を、書き出したフォルダから読み、窓口が毎回する定形の処理を行う。flow-board の手順から呼ぶ。

使い方:
  board.py pending --board <フォルダ>
      まだ進めていない返事を、古い順に 1 行 1 件で出す。列は、項目の ID、repliedAt、選んだ答え、補足、
      返事をしたときの state。補足の改行は「⏎」にする。
      進めていない返事は、repliedAt があり、handledAt がそれより前か、無い項目の返事である。
      履歴（replies）のうち repliedAt が handledAt より後のものを出し、履歴の無い項目は reply・replyNote を出す。
  board.py waiting --board <フォルダ>
      WAITING の項目を、1 行 1 件（項目の ID、ask、waitFor）で出す。updatedAt の新しい順。
  board.py writes --board <フォルダ> --changes <ファイル> [--now <ISO 8601>]
      項目ごとの変更から、Artifact の write_db（db_op: batch）に渡す writes の JSON を、標準出力に出す。
      書き出しにある項目は update で書く。返事の欄（reply、replyNote、repliedAt、replies）と手で並べた位置（userAfter、userMovedAt）と、変更に書かない
      source・state・work・url・title は、書き込みに入れないので、いまの値のまま残る（書き出したあとに届いた
      返事を消さないため）。column か ask が書き出しの値から変わるときは、CLEAR の欄（choices、links、waitFor、
      detail、hold、remindAt、doneBy、rank、rankReason）を、変更に書かなければ空にする（前の聞き方の欄を残さないため）。ただし、
      column も waitFor も書かなければ、waitFor は書き込まない（今の値が残る）。column も ask も変わらなければ、
      変更に書いた欄だけを書き込む。書き出しに無い ID は、set で新しく作る。
      updatedAt は --now（無ければ今の時刻）。ただし、既存の項目に rank と rankReason（TODO の並べる順と、その理由）
      だけを書く変更では、updatedAt を書き込まない（並べ直しで、待っている長さの目安を消さないため）。
      rank は数か null、rankReason は改行の無い 1 行で、rank を書くときは rankReason も書く。ユーザーが手で並べ替えた
      手で並べた位置は、返事の欄と同じく書き込みに入れない。
      変更のファイルは {"<項目の ID>": {"column": ..., "ask": ..., ...}, ...} の JSON である。
      変更の "handled" は、書き込む欄ではなく指示である。true なら、書き出したときの項目の repliedAt を
      handledAt に入れる。文字列なら、その値を handledAt に入れる。無ければ、書き出したときの
      handledAt（新しい項目は空の文字列）を入れる（board-guard が handledAt の無い書き込みを止めるため）。進めた返事を読んだのと同じ書き出しを
      --board に渡す（あとから書き出し直すと、そのあいだに届いた返事を、進めたものと取り違える）。
  board.py receipt --board <フォルダ> --sources <ファイル> [--learning <ファイル>] [--clear-learning] [--now <ISO 8601>]
      収集の証跡（レシート: どの発生源をいつ確認し、何件見つけ、何件載せたか、未確認の理由は何か）および
      任意の学び候補（Accepted / Rejected / Backlog）を、ボードの _receipt 文書として書き出す JSON を出力する。
      既存の _receipt にある learningCandidates は（--clear-learning を付けない限り）保持して追記統合する。

<フォルダ> は、Artifact の read_db（collection items）に out_dir を付けて書き出したフォルダである。
中の .json を 1 件 1 項目として読み、ファイル名を項目の ID とする。
"""
import argparse
import datetime
import glob
import json
import math
import os
import sys

CLEAR = {"choices": [], "links": [], "waitFor": "", "detail": "", "hold": False, "remindAt": "", "doneBy": "",
         "rank": None, "rankReason": ""}
# userAfter と userMovedAt は、ユーザーがページで TODO を手で並べ替えた位置。Claude の順番（rank）より先に使うので、Claude は書かない。
FORBIDDEN = {"handled", "reply", "replyNote", "repliedAt", "replies", "userAfter", "userMovedAt"}
# 並べる順だけの欄。これだけを書く変更では updatedAt を変えない（updatedAt は中身を書いた日時で、待っている長さの目安に使う）。
ORDER_ONLY = {"rank", "rankReason"}


def check_rank(item_id, change):
    """rank は数か null、rankReason は改行の無い 1 行で、rank を書くときは空にしない。"""
    if "rank" in change:
        r = change["rank"]
        if r is not None and (isinstance(r, bool) or not isinstance(r, (int, float)) or not math.isfinite(r)):
            sys.exit(f"{item_id}: rank は有限の数か null で書く（{r!r}）")
        if r is not None and not str(change.get("rankReason") or "").strip():
            sys.exit(f"{item_id}: rank を書くときは、どの事実で上にしたかを rankReason に 1 行で書く")
    if "rankReason" in change:
        reason = change["rankReason"]
        if not isinstance(reason, str) or "\n" in reason or "\r" in reason:
            sys.exit(f"{item_id}: rankReason は改行の無い 1 行の文字列で書く")


def load_board(folder):
    items = {}
    for path in sorted(glob.glob(os.path.join(folder, "**", "*.json"), recursive=True)):
        try:
            with open(path, encoding="utf-8") as f:
                item = json.load(f)
        except (OSError, ValueError) as e:
            # 読めない項目を飛ばすと、その ID の書き込みが set になり、保存済みの返事を消す。止めて読み直させる。
            sys.exit(f"{path}: 読めない（{e}）。read_db で書き出し直す")
        if isinstance(item, dict) and isinstance(item.get("data"), dict):
            item = item["data"]
        if isinstance(item, dict):
            items[os.path.splitext(os.path.basename(path))[0]] = item
    return items


def one_line(s):
    return str(s or "").replace("\r\n", "\n").replace("\n", "⏎").replace("\t", " ")


def unhandled(item):
    """進めていない返事を、古い順に [{repliedAt, reply, replyNote, state}] で返す。"""
    at, done = str(item.get("repliedAt") or ""), str(item.get("handledAt") or "")
    if not at or (done and done >= at):
        return []
    history = [h for h in item.get("replies") or [] if isinstance(h, dict) and str(h.get("repliedAt") or "") > done]
    if history:
        return sorted(history, key=lambda h: str(h.get("repliedAt")))
    return [{"repliedAt": at, "reply": item.get("reply", ""), "replyNote": item.get("replyNote", ""),
             "state": item.get("state", "")}]


def pending(args):
    rows = []
    for item_id, item in load_board(args.board).items():
        if item_id.startswith("_"):
            continue
        for h in unhandled(item):
            rows.append((str(h.get("repliedAt")), item_id, h))
    for at, item_id, h in sorted(rows):
        print("\t".join([item_id, at, one_line(h.get("reply")), one_line(h.get("replyNote")), one_line(h.get("state"))]))
    if not rows:
        print("進めていない返事はない")


def waiting(args):
    rows = [(str(item.get("updatedAt") or ""), item_id, item) for item_id, item in load_board(args.board).items()
            if not item_id.startswith("_") and item.get("column") == "waiting"]
    for _, item_id, item in sorted(rows, reverse=True):
        print("\t".join([item_id, one_line(item.get("ask")), one_line(item.get("waitFor"))]))
    if not rows:
        print("WAITING の項目はない")


def writes(args):
    board = load_board(args.board)
    try:
        with open(args.changes, encoding="utf-8") as f:
            changes = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit(f"変更のファイルを読めない: {e}")
    if not isinstance(changes, dict) or not all(isinstance(v, dict) for v in changes.values()):
        sys.exit('変更のファイルは {"<項目の ID>": {欄: 値}} の形で書く')
    now = args.now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    out = []
    for item_id, change in changes.items():
        old = board.get(item_id)
        moved = old is not None and any(k in change and change[k] != old.get(k) for k in ("column", "ask"))
        # 列か ask が変わるときだけ、前の聞き方の欄を空にする。どちらも変わらなければ、指定した欄だけを書く
        # （ユーザーが付けた hold などを、関係の無い書き込みで消さないため）
        cleaned = {k: v for k, v in change.items() if k not in FORBIDDEN}
        if not cleaned and "handled" not in change:
            continue
        check_rank(item_id, cleaned)
        order_only = old is not None and set(cleaned) <= ORDER_ONLY and "handled" not in change
        data = dict(CLEAR) if moved else {}
        data.update(cleaned)
        old = old or {}
        # 列を変えない書き込みでは、waitFor を空にしない。列は書き込まない（書き出しのあとにユーザーが変えた列を戻さないため）。
        # 新規作成（set）で column が省略されたときは、空でない waitFor があれば waiting、無ければ you を補い空の waitFor は落とす。
        if "column" not in change:
            if item_id not in board:
                raw_wait = change.get("waitFor")
                has_wait = isinstance(raw_wait, str) and bool(raw_wait.strip())
                data["column"] = "waiting" if has_wait else "you"
                if not has_wait and (raw_wait is None or isinstance(raw_wait, str)):
                    data.pop("waitFor", None)
            elif "waitFor" not in change:
                data.pop("waitFor", None)
        handled = change.get("handled")
        if handled is True:
            if not old.get("repliedAt"):
                sys.exit(f"{item_id}: handled が true だが、書き出しに repliedAt が無い")
            data["handledAt"] = old["repliedAt"]
        elif isinstance(handled, str):
            data["handledAt"] = handled
        else:
            # 進めた返事が無いときは、いまの handledAt（新しい項目は空）を入れる。board-guard は、ask・column・choices を
            # 書くのに handledAt の無い書き込みを止めるため。
            data["handledAt"] = old.get("handledAt") or ""
        if not order_only:
            data["updatedAt"] = now
        op = "update" if item_id in board else "set"
        out.append({"op": op, "collection": "items", "doc_id": item_id, "data": data})
    json.dump(out, sys.stdout, ensure_ascii=False, indent=1)
    print()


def receipt(args):
    board = load_board(args.board)
    try:
        with open(args.sources, encoding="utf-8") as f:
            sources = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit(f"レシートのファイルを読めない: {e}")
    if not isinstance(sources, list):
        sys.exit("レシートの sources は配列で書く")
    now = args.now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    norm_sources = []
    for s in sources:
        if not isinstance(s, dict) or not str(s.get("name") or "").strip():
            sys.exit("レシートの各要素には空でない name が必要")
        st = str(s.get("status") or "ok")
        if st not in ("ok", "unverified", "skipped"):
            sys.exit(f"レシートの status が不正: {st}（ok / unverified / skipped のみ）")
        found = int(s.get("found") or 0)
        placed = int(s.get("placed") or 0)
        if found < 0 or placed < 0:
            sys.exit("found / placed は 0 以上の整数で書く")
        norm_sources.append({
            "name": str(s["name"]).strip(),
            "status": st,
            "checkedAt": str(s.get("checkedAt") or now),
            "found": found,
            "placed": placed,
            "reason": str(s.get("reason") or "").strip(),
        })
    learning = []
    if args.learning:
        try:
            with open(args.learning, encoding="utf-8") as f:
                raw_learn = json.load(f)
        except (OSError, ValueError) as e:
            sys.exit(f"学び候補のファイルを読めない: {e}")
        if not isinstance(raw_learn, list):
            sys.exit("学び候補は配列で書く")
        for item in raw_learn:
            if not isinstance(item, dict):
                sys.exit("学び候補の各要素はオブジェクトで書く")
            lst = str(item.get("status") or "")
            if lst not in ("Accepted", "Rejected", "Backlog"):
                sys.exit(f"学び候補の status は Accepted / Rejected / Backlog のみ: {lst}")
            reason = str(item.get("reason") or "").strip()
            if lst == "Rejected" and not reason:
                sys.exit("Rejected の学び候補には再出防止のため reason が必須")
            learning.append({
                "status": lst,
                "skill": str(item.get("skill") or "").strip(),
                "summary": str(item.get("summary") or "").strip(),
                "reason": reason,
                "recordedAt": str(item.get("recordedAt") or now),
            })
    prev_doc = board.get("_receipt") if isinstance(board.get("_receipt"), dict) else {}
    merged_learning = []
    seen_keys = set()
    if not getattr(args, "clear_learning", False):
        for prev in (prev_doc.get("learningCandidates") or []):
            if isinstance(prev, dict):
                k = (str(prev.get("status") or ""), str(prev.get("skill") or ""), str(prev.get("summary") or ""))
                if k not in seen_keys:
                    seen_keys.add(k)
                    merged_learning.append(prev)
    for item in learning:
        k = (item["status"], item["skill"], item["summary"])
        if k not in seen_keys:
            seen_keys.add(k)
            merged_learning.append(item)

    data = {"sources": norm_sources, "updatedAt": now}
    if merged_learning or getattr(args, "clear_learning", False):
        data["learningCandidates"] = merged_learning
    op = "update" if "_receipt" in board else "set"
    json.dump([{"op": op, "collection": "items", "doc_id": "_receipt", "data": data}], sys.stdout, ensure_ascii=False, indent=1)
    print()


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    for name in ("pending", "waiting"):
        sub.add_parser(name).add_argument("--board", required=True)
    w = sub.add_parser("writes")
    w.add_argument("--board", required=True)
    w.add_argument("--changes", required=True)
    w.add_argument("--now", default="")
    rc = sub.add_parser("receipt")
    rc.add_argument("--board", required=True)
    rc.add_argument("--sources", required=True)
    rc.add_argument("--learning", default="")
    rc.add_argument("--clear-learning", action="store_true")
    rc.add_argument("--now", default="")
    a = p.parse_args()
    {"pending": pending, "waiting": waiting, "writes": writes, "receipt": receipt}[a.cmd](a)


if __name__ == "__main__":
    main()
