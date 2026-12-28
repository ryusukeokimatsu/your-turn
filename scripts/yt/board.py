#!/usr/bin/env python3
"""YOUR TURN!!! の項目を、書き出したフォルダから読み、窓口が毎回する定形の処理を行う。board の手順から呼ぶ。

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
      detail、hold、doneBy、rank、rankReason）を、変更に書かなければ空にする（前の聞き方の欄を残さないため）。ただし、
      column も waitFor も書かなければ、waitFor は書き込まない（今の値が残る）。DONE に移すときは、domain を書かなければ今の値を残す
      （check done が反映済みの項目の後始末を見るため）。column も ask も変わらなければ、
      変更に書いた欄だけを書き込む。書き出しに無い ID は、set で新しく作る。
      updatedAt は --now（無ければ今の時刻）。ただし、既存の項目に rank と rankReason（TODO の並べる順と、その理由）
      だけを書く変更では、updatedAt を書き込まない（並べ直しで、待っている長さの目安を消さないため）。
      既存の TODO 項目と前後関係が変わらない rank は元の数値を自動維持し（新規挿入・移動分のみ疎ランク/中間値を採番）、
      書き出し時点から実効差分の無い欄・項目は出力から除外する（手並べ位置 userMovedAt と updatedAt を保全しトークンを圧縮するため）。
      rank は数か null、rankReason は改行の無い 1 行で、rank を書くときは rankReason も書く。ユーザーが
      手で並べた位置は、返事の欄と同じく書き込みに入れない。
      変更のファイルは {"<項目の ID>": {"column": ..., "ask": ..., ...}, ...} の JSON である。
      変更の "handled" は、書き込む欄ではなく指示である。true なら、書き出したときの項目の repliedAt を
      handledAt に入れる。文字列なら、その値を handledAt に入れる。無ければ、書き出したときの
      handledAt（新しい項目は空の文字列）を入れる（board-guard が handledAt の無い書き込みを止めるため）。進めた返事を読んだのと同じ書き出しを
      --board に渡す（あとから書き出し直すと、そのあいだに届いた返事を、進めたものと取り違える）。
      項番（no）は、新しい項目と、項番の無い既存の項目（updatedAt の古い順）にだけ、_seq の lastNo と今ある最大の項番の
      大きいほうの次から振り、_seq の lastNo も書く（振らない回でも、lastNo が今ある最大の項番より小さければ書く）。
      lastNo を今の値より小さくは書かない。項番の付いた項目があるのに _seq が無い書き出しは一部だけの書き出しと見なし、
      _seq を書かず、項番を振る項目があれば止める（全件を書き出し直してからやり直す）。
      同じ項番が 2 つ以上の項目にあれば、ID の順で最初の項目に残し、ほかは振り直す。変更に書いた no は書き込みに入れない。振った項番は標準エラーに
      「項番: <ID>=#<番号>, ...」で出す。
  board.py mark-sent --board <フォルダ> [--now <ISO 8601>] [--out <フォルダ>]
      返事 1 回分の処理の最初に（「Send to Claude」の合図でも会話の「答えた」でも）、未処理かつ未ロックの REPLIED 項目を PROCESSING にロックする writes を出す。
  board.py receipt --board <フォルダ> --sources <ファイル> [--now <ISO 8601>] [--html-synced] [--out <フォルダ>]
      収集の証跡（レシート: どの発生源をいつ確認し、何件見つけ、何件載せたか、未確認の理由は何か）を、
      ボードの _receipt 文書として書き出す JSON を出力する。
  board.py hub set <ID> | hub show
  board.py brief dispatch --spec <ファイル> | brief forward --item <ID> --file <ファイル> | brief retarget  [--hub <ID>]
      窓口の ID を記録し、作業のセッションへの連絡文をその ID で組み立てる（詳細は board_brief.py）。
  board.py html-status --board <フォルダ>
      公開済み Artifact の記録済み htmlSha256 と同梱 board.html を比較し、更新が必要なときだけ update-required を出す。
  board.py archive --board <フォルダ> [--changes <ファイル>] [--today YYYY-MM-DD] [--tz +09:00|Z] [--candidates | --out <フォルダ>]
      前日以前に DONE になった退避対象項目の ID 抽出（--candidates）または set(archive) + delete(items) バッチ出力を行う。

<フォルダ> は、Artifact の read_db（collection items）に out_dir を付けて書き出したフォルダである。
中の .json を 1 件 1 項目として読み、ファイル名を項目の ID とする。
"""
import argparse
import datetime
import glob
import hashlib
import json
import math
import os
import re
import sys
import time
from typing import Optional

_SCRIPTS_DIR = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from yt.board_guard import (
    BOT_REPLY_ASK_RE,
    POST_ASK_RE,
    VALID_DOMAINS,
    VALID_STOP_REASONS,
    _parse_iso_epoch,
    iso_ge,
    iso_gt,
    save_board_snapshot_for_guard,
    specific_target_url,
    user_action_problem,
    validate_write_docs,
)
from yt.config import config_paths, resolve_board_id
from yt.decisions import compute_ask_version, sync_board_decisions
from yt.pr_checklist import (
    PrBodyFetcher,
    extract_item_pr_refs,
    extract_unchecked_items,
    PR_STATE_HEAD_RE,
    fetch_pr_body,
    fetch_pr_state,
    github_pack_enabled,
    unchecked_digest,
)

CLEAR = {"choices": [], "links": [], "waitFor": "", "detail": "", "hold": False, "holdAt": "", "doneBy": "",
         "doneReason": "", "doneUncheckedDigest": "", "donePrUrls": [],
         "rank": None, "rankReason": "", "pair": None,
         "stopReason": "", "domain": "", "choiceBindings": None, "choiceWork": None, "recommendedChoice": "", "askVersion": ""}
# choiceWork: 選ぶと作業のセッションで work スキルの手順書を進める選択肢（{"<選択肢>": "build" | "decide" | "pr-fix"}）。
# push のあとにレビュー・CI の往復がある作業を、窓口やサブエージェントで途切れさせないため（pending --plan の dispatch_session）。
WORK_PLAYBOOKS = ("build", "decide", "pr-fix")
# userAfter と userMovedAt は、ユーザーがページで TODO を手で並べ替えた位置。Claude の順番（rank）より先に使うので、Claude は書かない。
FORBIDDEN = {"handled", "forwarded", "forwardedAt", "reply", "replyNote", "repliedAt", "replies", "replyId", "undoneReplies", "sentAt", "sentRepliedAt", "askVersion", "userAfter", "userMovedAt", "no", "choiceBindings"}
# no: 項目の項番。board writes が新しい項目（と項番の無い既存の項目）にだけ振り、変更からは書かない（並べ替えや書き換えで変わらないため）。
# 振った最後の番号は SEQ_ID の文書の lastNo に残す（DONE の退避で items から消えた項目の番号を振り直さないため）。
SEQ_ID = "_seq"
READ_DB_EXPORT_CAP = 1000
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


def _valid_no(v) -> bool:
    return isinstance(v, int) and not isinstance(v, bool) and v > 0


def _assign_numbers(board, out):
    """項番の無い項目に、振った最後の番号の次から順に項番を振り、out の書き込みに足す。振った {ID: 番号} を返す。

    既存の項目は updatedAt の古い順、新しく作る項目は変更に書いた順に振る。2 つのセッションが同じ番号を振って重なった
    項目は、ID の順で最初の 1 つに番号を残し、ほかは振り直す（重なった番号のリンクがどれを開くか定まらないため）。
    _seq の lastNo は、今ある最大の項番より小さければ、振らない回でも書き直す（消えた項目の番号を使い直さないため）。

    項番の付いた項目があるのに _seq が無い書き出しは、一部だけの書き出し（read_db の get や絞った書き出し）と見なす。
    項番は _seq と同じ書き込みでしか振られないため、全件の書き出しなら _seq もある。一部だけの書き出しでは、
    今ある最大の項番が分からないので、_seq を書かず、項番を振る必要があれば止める（小さい lastNo で書き戻し、
    使った番号を振り直さないため）。
    """
    if SEQ_ID not in board and any(
        isinstance(item, dict) and _valid_no(item.get("no"))
        for iid, item in board.items() if not str(iid).startswith("_")
    ):
        new = [e["doc_id"] for e in out if e["op"] == "set" and not str(e["doc_id"]).startswith("_")]
        unnumbered = sorted(
            iid for iid, item in board.items()
            if not str(iid).startswith("_") and isinstance(item, dict) and not _valid_no(item.get("no"))
        )
        if new or unnumbered:
            sys.exit(
                f"書き出しに {SEQ_ID} が無いのに項番の付いた項目があるため、一部だけの書き出しと見なした。"
                f"項番を振る項目（{', '.join(new + unnumbered)}）があるが、今ある最大の項番が分からず、使った番号と重なる。"
                f"read_db（limit {READ_DB_EXPORT_CAP}）で全件を書き出し直してから board writes をやり直す"
                f"（全件でも {SEQ_ID} が無いときは、write_db で {SEQ_ID} に lastNo［今ある最大の項番以上］を set してからやり直す）"
            )
        # 重なった項番の振り直しも、全体の最大が分からないので行わない（一部だけでは重なりを判定できない）。
        return {}
    seq = board.get(SEQ_ID) if isinstance(board.get(SEQ_ID), dict) else {}
    seq_last = seq.get("lastNo") if _valid_no(seq.get("lastNo")) else 0
    last = seq_last
    owner = {}
    for iid in sorted(k for k in board if not str(k).startswith("_")):
        item = board[iid]
        if isinstance(item, dict) and _valid_no(item.get("no")):
            last = max(last, item["no"])
            owner.setdefault(item["no"], iid)
    existing = sorted(
        (iid for iid, item in board.items()
         if not str(iid).startswith("_") and isinstance(item, dict)
         and (not _valid_no(item.get("no")) or owner.get(item["no"]) != iid)),
        key=lambda iid: (_iso_sort_key(board[iid].get("updatedAt")), iid),
    )
    new = [e["doc_id"] for e in out if e["op"] == "set" and not str(e["doc_id"]).startswith("_")]
    assigned = {}
    for iid in existing + new:
        if iid not in assigned:
            last += 1
            assigned[iid] = last
    by_id = {e["doc_id"]: e for e in out}
    for iid, n in assigned.items():
        if iid in by_id:
            by_id[iid]["data"]["no"] = n
        else:
            out.append({"op": "update", "collection": "items", "doc_id": iid, "data": {"no": n}})
    if last > seq_last:
        out.append({"op": "update" if SEQ_ID in board else "set", "collection": "items", "doc_id": SEQ_ID, "data": {"lastNo": last}})
    return assigned


def _walk_json_files(folder):
    if not folder or not os.path.isdir(folder):
        sys.exit(f"{folder}: ボードのフォルダが見つからない。read_db で書き出し直す")
    found = []

    def _onerror(err):
        raise err

    try:
        for root, dirs, files in os.walk(folder, onerror=_onerror):
            dirs.sort()
            for fn in sorted(files):
                if fn.endswith(".json"):
                    found.append(os.path.join(root, fn))
    except OSError as e:
        sys.exit(f"{folder}: ボードのフォルダを読めない（{e}）。read_db で書き出し直す")
    found.sort()
    return found


def _iso_sort_key(val):
    s = str(val or "")
    ep = _parse_iso_epoch(s)
    return (0 if ep is not None else 1, ep if ep is not None else 0.0, s)


def _load_board_with_paths(folder):
    items = {}
    paths = {}
    max_mtime = 0.0
    try:
        max_mtime = os.path.getmtime(folder)
    except OSError:
        pass
    for path in _walk_json_files(folder):
        try:
            max_mtime = max(max_mtime, os.path.getmtime(path))
            with open(path, encoding="utf-8") as f:
                item = json.load(f)
        except (OSError, ValueError) as e:
            # 読めない項目を飛ばすと、その ID の書き込みが set になり、保存済みの返事を消す。止めて読み直させる。
            sys.exit(f"{path}: 読めない（{e}）。read_db で書き出し直す")
        if not isinstance(item, dict):
            sys.exit(f"{path}: JSON のルートがオブジェクトではない。read_db で書き出し直す")
        if isinstance(item.get("data"), dict):
            item = item["data"]
        item_id = os.path.splitext(os.path.basename(path))[0]
        items[item_id] = item
        paths[item_id] = os.path.abspath(path)
    if os.path.isfile(config_paths()[0]) or os.environ.get("BOARD_GUARD_BOARD_ID") or os.environ.get("BOARD_GUARD_STATE_DIR"):
        bid = resolve_board_id()
        if bid:
            save_board_snapshot_for_guard(items, bid, export_mtime=max_mtime)
    return items, paths


def load_board(folder):
    items, _ = _load_board_with_paths(folder)
    return items


def one_line(s):
    return str(s or "").replace("\r\n", "\n").replace("\n", "⏎").replace("\t", " ")


def unhandled(item):
    """進めていない返事を、古い順に [{repliedAt, reply, replyNote, state}] で返す。"""
    at, done = str(item.get("repliedAt") or ""), str(item.get("handledAt") or "")
    if not at or (done and iso_ge(done, at)):
        return []
    history = [
        h for h in item.get("replies") or []
        if isinstance(h, dict) and str(h.get("repliedAt") or "") and (not done or iso_gt(str(h.get("repliedAt") or ""), done))
    ]
    if history:
        return sorted(
            history,
            key=lambda h: (
                _parse_iso_epoch(h.get("repliedAt")) if _parse_iso_epoch(h.get("repliedAt")) is not None else float("inf"),
                str(h.get("repliedAt") or ""),
            ),
        )
    return [{"repliedAt": at, "reply": item.get("reply", ""), "replyNote": item.get("replyNote", ""),
             "state": item.get("state", "")}]


def _best_effort_sync_decisions(board_dir: str) -> None:
    if not (os.path.isfile(config_paths()[0]) or os.environ.get("YOUR_TURN_STATE_DIR")):
        return
    try:
        sync_board_decisions([board_dir])
    except Exception:
        pass


def _dispatch_playbook(item, reply, reply_state=None):
    """返事が choiceWork の選択肢で、返事のときと対象の版が同じなら、その手順書。"""
    cw = item.get("choiceWork")
    pb = cw.get(reply) if isinstance(cw, dict) and reply else None
    if pb not in WORK_PLAYBOOKS:
        return ""
    if reply_state is not None and str(reply_state) != str(item.get("state") or ""):
        return ""
    return pb


CLOSE_WORDS = ("やらない", "済んだ")


def _classify_route(item, pending_replies):
    latest = pending_replies[-1] if pending_replies else {}
    rep = str(latest.get("reply") or "").strip()
    note = str(latest.get("replyNote") or "").strip()
    # 終わりの答え（補足なし）は、作業のセッションや choiceWork より先に、窓口が元の置き場を確かめる。
    if rep in CLOSE_WORDS and not note:
        return "close_only"
    if str(item.get("session") or "").strip():
        return "forward_session"
    if _dispatch_playbook(item, rep, latest.get("state") if "state" in latest else None):
        return "dispatch_session"
    if rep == "あとで" and not note:
        return "hold"
    return "handle_in_hub"


def _validate_choice_work(item_id, cw, choices):
    if cw is None:
        return
    if not isinstance(cw, dict) or not cw:
        sys.exit(f"{item_id}: choiceWork は {{\"<選択肢>\": \"build\" | \"decide\" | \"pr-fix\"}} の形（消すときは null）で書く")
    valid = {str(c) for c in (choices or []) if isinstance(c, str)}
    for k, v in cw.items():
        if isinstance(v, dict) and v.get("__delete__") is True:
            continue
        if v not in WORK_PLAYBOOKS:
            sys.exit(f"{item_id}: choiceWork の {k!r} は build / decide / pr-fix のどれかで書く（{v!r}）")
        if k not in valid:
            sys.exit(f"{item_id}: choiceWork の {k!r} が choices に無い。choices の文字列をそのまま書く")


def _is_forwarded(item, pending_replies):
    fwd = str(item.get("forwardedAt") or "")
    if not fwd or not pending_replies:
        return False
    latest_at = str(pending_replies[-1].get("repliedAt") or item.get("repliedAt") or "")
    return bool(latest_at) and iso_ge(fwd, latest_at)


def _waiting_findings(folder, github_provider=None):
    """WAITING・ON HOLD の待ち先を照合し、動かす判断が要る項目だけを [{section, items}] で返す（check done・woken と同じ判定）。
    返事の保存では updatedAt が進まず、外の変化もボードに出ないため、差分読みだけでは拾えない。"""
    from yt import board_check

    bc_board = board_check.load_board(folder)
    sections = board_check.done_sections(bc_board, "", github_provider) + board_check.woken_sections(bc_board, github_provider)
    out, failed = [], []
    for title, lines in sections:
        if title == "取得できなかったもの":
            failed.extend(lines)
        elif lines:
            # 同じ項目のイベントが何件あっても 1 行にまとめる（判断する単位は項目）
            per_item = {}
            for line in lines:
                key = line.split(":", 1)[0]
                if key in per_item:
                    per_item[key][1] += 1
                else:
                    per_item[key] = [line, 1]
            out.append({"section": title, "items": [ln + (f"（ほか {n - 1} 件）" if n > 1 else "") for ln, n in per_item.values()]})
    if failed:
        out.append({"section": "取得できなかったもの", "items": failed})
    return out


def pending(args, github_provider=None):
    _best_effort_sync_decisions(args.board)
    items_map, paths_map = _load_board_with_paths(args.board)
    if getattr(args, "plan", False):
        include_forwarded = getattr(args, "include_forwarded", False)
        plan_items = []
        already_forwarded = []
        on_hold_count = 0
        on_hold_sessions = []
        summary = {"forward_session": 0, "dispatch_session": 0, "close_only": 0, "hold": 0, "handle_in_hub": 0}
        for item_id, item in items_map.items():
            if item_id.startswith("_"):
                continue
            uh = unhandled(item)
            if (item.get("column") or "you") == "you" and bool(item.get("hold")) and not uh:
                on_hold_count += 1
                h_sids = set(re.findall(r"session_[A-Za-z0-9_-]+", str(item.get("waitFor") or "")))
                hold_sess = str(item.get("session") or "").strip()
                if hold_sess:
                    h_sids.add(hold_sess)
                for hs in sorted(h_sids):
                    on_hold_sessions.append({
                        "id": item_id,
                        "session": hs,
                        "title": str(item.get("title") or ""),
                        "holdAt": str(item.get("holdAt") or ""),
                        "updatedAt": str(item.get("updatedAt") or ""),
                    })
            if not uh:
                continue
            route = _classify_route(item, uh)
            forwarded = _is_forwarded(item, uh)
            if forwarded and not include_forwarded:
                already_forwarded.append({
                    "id": item_id,
                    "session": str(item.get("session") or ""),
                    "repliedAt": str(uh[-1].get("repliedAt") or ""),
                    "forwardedAt": str(item.get("forwardedAt") or ""),
                })
                continue
            latest = uh[-1]
            latest_st = str(latest.get("state") or "").strip()
            cur_st = str(item.get("state") or "").strip()
            latest_av = str(latest.get("askVersion") or "").strip()
            cur_av = str(item.get("askVersion") or "").strip()
            is_stale_reply = bool(
                (latest_st and cur_st and latest_st != cur_st)
                or (latest_av and cur_av and latest_av != cur_av)
            )
            if is_stale_reply and route not in ("close_only", "hold"):
                route = "handle_in_hub"
            summary[route] += 1
            if route != "handle_in_hub" and len(uh) == 1:
                # 判断の要らない項目は、次の一手に要る欄だけを返す（窓口の文脈を小さく保つ）
                slim = {"id": item_id, "firstRepliedAt": str(uh[0].get("repliedAt") or ""), "route": route,
                        "file": paths_map.get(item_id, "")}
                if _valid_no(item.get("no")):
                    slim["no"] = item["no"]
                if route == "close_only":
                    slim.update({"reply": str(latest.get("reply") or ""), "session": str(item.get("session") or ""),
                                 "url": str(item.get("url") or "")})
                if route == "forward_session":
                    slim.update({"session": str(item.get("session") or ""), "forwarded": forwarded})
                elif route == "dispatch_session":
                    slim.update({"playbook": _dispatch_playbook(item, str(latest.get("reply") or "").strip(), latest.get("state") if "state" in latest else None),
                                 "title": str(item.get("title") or ""), "url": str(item.get("url") or ""),
                                 "work": str(item.get("work") or ""), "state": str(item.get("state") or ""),
                                 "reply": str(latest.get("reply") or ""), "replyNote": str(latest.get("replyNote") or "")})
                plan_items.append(slim)
                continue
            detail_full = str(item.get("detail") or "")
            ask_s = str(item.get("ask") or "")
            has_ext_post = (
                str(item.get("domain") or "") == "external_post"
                or "\n---" in detail_full
                or (bool(POST_ASK_RE.search(ask_s)) and not bool(BOT_REPLY_ASK_RE.search(ask_s)))
            )
            full_detail = getattr(args, "full_detail", False) or has_ext_post
            detail_limit = 600
            detail_out = detail_full if (full_detail or len(detail_full) <= detail_limit) else (detail_full[:detail_limit] + "…")
            plan_entry = {
                "id": item_id,
                "firstRepliedAt": str(uh[0].get("repliedAt") or ""),
                "title": str(item.get("title") or ""),
                "session": str(item.get("session") or ""),
                "url": str(item.get("url") or ""),
                "work": str(item.get("work") or ""),
                "state": str(item.get("state") or ""),
                "ask": ask_s,
                "column": str(item.get("column") or "you"),
                "waitFor": str(item.get("waitFor") or ""),
                "choices": item.get("choices") if isinstance(item.get("choices"), list) else [],
                "recommendedChoice": str(item.get("recommendedChoice") or ""),
                "detail": detail_out,
                "file": paths_map.get(item_id, ""),
                "route": route,
                "forwarded": forwarded,
                "replies": [
                    {
                        "repliedAt": str(h.get("repliedAt") or ""),
                        "reply": str(h.get("reply") or ""),
                        "replyNote": str(h.get("replyNote") or ""),
                        "state": str(h.get("state") or ""),
                    }
                    for h in uh
                ],
            }
            if is_stale_reply:
                plan_entry["stale"] = True
            if str(item.get("domain") or "").strip():
                plan_entry["domain"] = str(item.get("domain")).strip()
            if str(item.get("stopReason") or "").strip():
                plan_entry["stopReason"] = str(item.get("stopReason")).strip()
            if _valid_no(item.get("no")):
                plan_entry["no"] = item["no"]
            if not full_detail and len(detail_full) > detail_limit:
                plan_entry["detailTruncated"] = True
            if route == "dispatch_session":
                plan_entry["playbook"] = _dispatch_playbook(item, str(latest.get("reply") or "").strip(), latest.get("state") if "state" in latest else None)
            plan_items.append(plan_entry)
        plan_items.sort(key=lambda x: (_iso_sort_key(x["firstRepliedAt"]), x["id"]))
        for entry in plan_items:
            entry.pop("firstRepliedAt", None)
        already_forwarded.sort(key=lambda x: (_iso_sort_key(x["repliedAt"]), x["id"]))
        on_hold_sessions.sort(key=lambda x: (_iso_sort_key(x.get("holdAt") or x.get("updatedAt") or ""), x["id"]))
        manifest = {
            "count": len(plan_items),
            "alreadyForwardedCount": len(already_forwarded),
            "alreadyForwarded": already_forwarded,
            "onHoldCount": on_hold_count,
            "onHoldSessions": on_hold_sessions,
            "summary": summary,
            "items": plan_items,
            "waiting": _waiting_findings(args.board, github_provider),
        }
        json.dump(manifest, sys.stdout, ensure_ascii=False, indent=2)
        print()
        return

    rows = []
    for item_id, item in items_map.items():
        if item_id.startswith("_"):
            continue
        for h in unhandled(item):
            rows.append((str(h.get("repliedAt")), item_id, h))
    for at, item_id, h in sorted(rows, key=lambda r: (_iso_sort_key(r[0]), r[1])):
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


def _check_board_freshness(folder: str, changes: dict, max_age_minutes: float) -> None:
    """変更対象に含まれる既存項目の書き出し mtime が古すぎるときは上書き事故を防ぐため止める。"""
    if max_age_minutes <= 0:
        return
    all_paths = glob.glob(os.path.join(folder, "**", "*.json"), recursive=True)
    if not all_paths:
        return
    by_id = {os.path.splitext(os.path.basename(p))[0]: p for p in all_paths}
    target_paths = [by_id[iid] for iid in changes if iid in by_id]
    if not target_paths:
        return
    try:
        oldest_mtime = min(os.path.getmtime(p) for p in target_paths)
    except OSError:
        return
    age_minutes = (time.time() - oldest_mtime) / 60.0
    if age_minutes > max_age_minutes:
        sys.exit(
            f"{folder}: 変更対象項目の書き出しが {age_minutes:.1f} 分前の古いものです（上限 {max_age_minutes:g} 分）。"
            "処理済み返事の巻き戻りを防ぐため、read_db で書き出し直してから再実行してください"
            "（返事対応時は board pending で新しい返事を確認するか handled に進めた返事の repliedAt 文字列を指定。"
            "意図的に古い書き出しを使うときは --max-age-minutes 0 を指定）"
        )


def _check_pr_unchecked_before_done(
    item_id: str,
    merged_item: dict,
    change: dict,
    pr_body_fetcher: PrBodyFetcher = None,
) -> tuple:
    """column=done への遷移時、紐づく PR 本文の未チェック項目（- [ ]）を検査する。
    (digest_or_None, pr_urls_list) を返す。
    未チェックあり or PR 本文取得失敗で doneReason が無ければ fail-closed で sys.exit する。
    取得失敗が 1 件でもあるときは doneUncheckedDigest を記録せず、次回 check done での再確認対象に残す。
    """
    if change.get("doneBy") == "user" or merged_item.get("doneBy") == "user":
        return None, []
    pr_refs = extract_item_pr_refs(merged_item)
    if not pr_refs or not github_pack_enabled():
        return None, []
    pr_urls = [f"https://github.com/{o}/{r}/pull/{n}" for o, r, n in pr_refs]
    raw_reason = change.get("doneReason")
    has_reason = isinstance(raw_reason, str) and bool(raw_reason.strip())
    if "doneReason" in change and not has_reason:
        sys.exit(f"{item_id}: doneReason は空でない理由の文字列で書いてください")
    fetcher = pr_body_fetcher or fetch_pr_body
    all_unchecked = []
    unchecked_details = []
    failed_urls = []
    for owner, repo, num in pr_refs:
        url = f"https://github.com/{owner}/{repo}/pull/{num}"
        body = fetcher(owner, repo, num)
        if body is None:
            failed_urls.append(url)
            continue
        items = extract_unchecked_items(body)
        if items:
            all_unchecked.extend(items)
            sample = " / ".join(items[:3]) + (f" ほか {len(items) - 3} 件" if len(items) > 3 else "")
            unchecked_details.append(f"  - {url} ({len(items)} 件): {sample}")
    if failed_urls and not has_reason:
        sys.exit(
            f"{item_id}: DONE に移す前に PR 本文の未チェック項目を確認できませんでした（取得失敗: {', '.join(failed_urls)}）。"
            '再試行するか WAITING に残してください。意図的に未確認のまま完了する場合は "doneReason": "<理由>" を指定してください'
        )
    if unchecked_details and not has_reason:
        sys.exit(
            f"{item_id}: 紐づく PR 本文に未チェックの確認項目（- [ ]）が残っているため DONE にできません:\n"
            + "\n".join(unchecked_details)
            + '\n前提待ちの確認なら column: "waiting" と waitFor（残った確認内容と前提）にして残してください。'
            'テンプレートの選択外項目など意図的に残して完了する場合は "doneReason": "<理由>" を指定してください'
        )
    if has_reason and all_unchecked and not failed_urls:
        return unchecked_digest(all_unchecked), pr_urls
    return None, pr_urls


def _is_valid_num_rank(v) -> bool:
    return v is not None and not isinstance(v, bool) and isinstance(v, (int, float)) and math.isfinite(v)


def _clean_rank_num(v: float):
    iv = int(v)
    return iv if float(iv) == v else v


def _stabilize_todo_ranks(board: dict, changes: dict) -> dict:
    """前後関係が変わらない既存 TODO 項目の rank を維持し、新規挿入・順位移動のみ中間値/疎ランクを採番する。"""
    change_ranked = []
    for idx, (iid, ch) in enumerate(changes.items()):
        if str(iid).startswith("_") or not isinstance(ch, dict) or "rank" not in ch or not _is_valid_num_rank(ch["rank"]):
            continue
        eff_col = ch.get("column") if "column" in ch else ((board.get(iid) or {}).get("column") or "you")
        if eff_col == "you":
            change_ranked.append((idx, iid, float(ch["rank"]), ch["rank"]))
    if not change_ranked:
        return changes

    untouched = []
    for u_idx, (iid, old) in enumerate(board.items()):
        if str(iid).startswith("_") or not isinstance(old, dict) or not _is_valid_num_rank(old.get("rank")):
            continue
        ch = changes.get(iid)
        eff_col = ch.get("column") if (isinstance(ch, dict) and "column" in ch) else (old.get("column") or "you")
        if eff_col == "you" and (ch is None or "rank" not in ch) and float(old["rank"]) > 0:
            untouched.append((u_idx, iid, float(old["rank"]), old["rank"]))
    has_untouched = bool(untouched)
    untouched_set = {u[2] for u in untouched}

    combined = [(req_f, 0, idx, iid, raw_r, False) for idx, iid, req_f, raw_r in change_ranked] + [
        (old_f, 1, u_idx, iid, raw_old, True) for u_idx, iid, old_f, raw_old in untouched
    ]
    combined.sort(key=lambda t: (t[0], t[1], t[2]))
    m = len(combined)
    weight_u = m + 1

    cand_vals = []
    seen_u_vals = set()
    for req_f, _, _, iid, raw_r, is_u in combined:
        if is_u:
            if req_f in seen_u_vals:
                cand_vals.append((None, raw_r, 0))
            else:
                seen_u_vals.add(req_f)
                cand_vals.append((req_f, raw_r, weight_u))
        else:
            old = board.get(iid)
            r_old = old.get("rank") if (isinstance(old, dict) and (old.get("column") or "you") == "you") else None
            can_anchor = (
                _is_valid_num_rank(r_old)
                and float(r_old) > 0
                and float(r_old) not in untouched_set
                and (not has_untouched or float(r_old) == req_f)
            )
            cand_vals.append((float(r_old), r_old, 1) if can_anchor else (None, None, 0))

    dp = [0] * m
    prev_idx = [-1] * m
    best_end = -1
    for i in range(m):
        vi, _, wi = cand_vals[i]
        if vi is None:
            continue
        dp[i] = wi
        for j in range(i):
            vj = cand_vals[j][0]
            if vj is not None and vj < vi and dp[j] + wi > dp[i]:
                dp[i] = dp[j] + wi
                prev_idx[i] = j
        if best_end < 0 or dp[i] > dp[best_end]:
            best_end = i

    anchors = {}
    cur_a = best_end
    while cur_a >= 0:
        anchors[cur_a] = cand_vals[cur_a]
        cur_a = prev_idx[cur_a]

    assigned = {}
    need_respace = False
    anchor_positions = sorted(anchors.keys())
    bounds = [(-1, None)] + [(p, anchors[p][0]) for p in anchor_positions] + [(m, None)]
    for pos, (_, raw_old, _) in anchors.items():
        if not combined[pos][5]:
            assigned[combined[pos][3]] = raw_old

    for bi in range(len(bounds) - 1):
        p_left, l_val = bounds[bi]
        p_right, r_val = bounds[bi + 1]
        gap = [p for p in range(p_left + 1, p_right) if not combined[p][5]]
        if not gap:
            continue
        reqs = [combined[p][0] for p in gap]
        low_chk = l_val if l_val is not None else 0.0
        high_chk = r_val if r_val is not None else float("inf")
        if (
            all(low_chk < reqs[j] < high_chk for j in range(len(reqs)))
            and all(reqs[j] < reqs[j + 1] for j in range(len(reqs) - 1))
            and all(reqs[j] not in untouched_set for j in range(len(reqs)))
        ):
            for p in gap:
                assigned[combined[p][3]] = combined[p][4]
            continue
        k = len(gap)
        if r_val is not None:
            low = l_val if l_val is not None else 0.0
            high = r_val
            denom = 1
            while denom <= k:
                denom <<= 1
            step = (high - low) / denom
            vals = [_clean_rank_num(low + step * (j + 1)) for j in range(k)]
            if (
                step < 1e-6
                or not (low < float(vals[0]) and float(vals[-1]) < high)
                or any(float(vals[j]) >= float(vals[j + 1]) for j in range(k - 1))
                or any(float(v) in untouched_set for v in vals)
            ):
                need_respace = True
                break
            for p, v in zip(gap, vals):
                assigned[combined[p][3]] = v
        else:
            cur_v = int(math.floor(l_val)) if l_val is not None else 0
            for p in gap:
                cur_v += 1000
                while float(cur_v) in untouched_set:
                    cur_v += 1000
                assigned[combined[p][3]] = cur_v

    patched = dict(changes)
    if need_respace:
        for pos, (_, _, _, iid, _, is_u) in enumerate(combined, 1):
            new_v = pos * 1000
            if iid in patched and isinstance(patched[iid], dict):
                d_copy = dict(patched[iid])
                d_copy["rank"] = new_v
                if is_u and "rankReason" not in d_copy:
                    d_copy["rankReason"] = str((board.get(iid) or {}).get("rankReason") or "順位再採番").strip()
                patched[iid] = d_copy
            else:
                old_reason = str((board.get(iid) or {}).get("rankReason") or "順位再採番").strip()
                patched[iid] = {"rank": new_v, "rankReason": old_reason}
        return patched

    for iid, new_r in assigned.items():
        if patched[iid].get("rank") != new_r:
            d_copy = dict(patched[iid])
            d_copy["rank"] = new_r
            patched[iid] = d_copy
    return patched


def _id_kind_prefix(item_id: str) -> str:
    m = re.match(r"^(pr|issue|slack|chatwork|discord|teams|note|chat)-", str(item_id or ""))
    return m.group(1) if m else ""


_WAIT_GH_PR_URL_RE = re.compile(r"https://github\.com/([^/\s?#)]+)/([^/\s?#)]+)/pull/([1-9][0-9]*)", re.I)
_WAIT_GH_PR_SHORT_RE = re.compile(r"(?<![A-Za-z0-9_./-])([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#([1-9][0-9]*)\b")


def _extract_pr_keys_from_text(text: str) -> set:
    keys = set()
    if not isinstance(text, str) or not text:
        return keys
    for m in _WAIT_GH_PR_URL_RE.finditer(text):
        keys.add(f"{m.group(1).lower()}/{m.group(2).lower()}#{m.group(3)}")
    for m in _WAIT_GH_PR_SHORT_RE.finditer(text):
        keys.add(f"{m.group(1).lower()}/{m.group(2).lower()}#{m.group(3)}")
    return keys


def _extract_waiting_pr_keys(item: dict) -> set:
    keys = set()
    keys.update(_extract_pr_keys_from_text(str(item.get("url") or "")))
    keys.update(_extract_pr_keys_from_text(str(item.get("waitFor") or "")))
    links = item.get("links")
    if isinstance(links, list):
        for lk in links:
            u = lk.get("url") if isinstance(lk, dict) else lk
            keys.update(_extract_pr_keys_from_text(str(u or "")))
    return keys


def _coalesce_duplicate_new_items(board: dict, changes: dict, quiet: bool = False) -> dict:
    """新規 ID（board に未存在）が既存項目と同じ個別対象 url または稼働中 session を指すとき、重複作成せず既存項目の更新へ合流させる（#265）。

    ただし合流先がすでに TODO（column=you / ON HOLD 含む）で別の問いを出しており、かつ対象 URL・domain・項目種別が食い違うか
    session のみでの一致・保留中であるときは、既存の問いや保留を暗黙に上書きで消さないようエラーで止めて Q1/Q2 統合を促す。
    """
    seen_new_urls = {}
    seen_new_sess = {}
    out = {}
    for raw_id, ch in changes.items():
        if raw_id in board or not isinstance(ch, dict):
            out[raw_id] = ch
            continue
        tu = specific_target_url(ch.get("url"))
        ts = str(ch.get("session") or "").strip() if (ch.get("column") or "you") != "done" else ""
        if tu:
            if tu in seen_new_urls:
                sys.exit(f"{raw_id}: 同じ対象 url（{ch.get('url')}）を持つ新規項目 {seen_new_urls[tu]} が同一バッチにあります。1 つの項目にまとめてください")
            seen_new_urls[tu] = raw_id
        if ts:
            if ts in seen_new_sess:
                sys.exit(f"{raw_id}: 同じ session（{ts}）を持つ新規項目 {seen_new_sess[ts]} が同一バッチにあります。1 つの項目にまとめてください")
            seen_new_sess[ts] = raw_id
        match_id = ""
        matched_by_url = False
        if tu or ts:
            act_matches = []
            done_matches = []
            for ek in sorted(k for k in board if not str(k).startswith("_") and isinstance(board.get(k), dict)):
                ev = board[ek]
                is_act = (ev.get("column") or "you") != "done"
                url_hit = bool(tu and specific_target_url(ev.get("url")) == tu)
                sess_hit = bool(ts and is_act and str(ev.get("session") or "").strip() == ts)
                if url_hit or sess_hit:
                    (act_matches if is_act else done_matches).append((ek, url_hit))
            cands = act_matches if act_matches else done_matches
            if len(cands) == 1:
                match_id, matched_by_url = cands[0]
            elif len(cands) > 1:
                cand_ids = [ek for ek, _ in cands]
                sys.exit(f"{raw_id}: 同じ対象（{ch.get('url') or ts}）を持つ既存項目が複数あります（{', '.join(cand_ids)}）。更新したい既存 ID を明示してください")
        if match_id:
            if match_id in changes or match_id in out:
                sys.exit(f"{raw_id}: 同じ対象（{ch.get('url') or ts}）を指す既存項目 {match_id} も同じ変更に含まれています。別 ID で重複作成せず {match_id} にまとめてください")
            old_ev = board.get(match_id) or {}
            old_col = str(old_ev.get("column") or "you").strip() or "you"
            old_ask = str(old_ev.get("ask") or "").strip()
            new_ask = str(ch.get("ask") or "").strip()
            old_tu = specific_target_url(old_ev.get("url"))
            diff_url = bool(tu and old_tu and tu != old_tu)
            old_kind = _id_kind_prefix(match_id)
            new_kind = _id_kind_prefix(raw_id)
            if old_col == "you" and old_ask and new_ask and old_ask != new_ask:
                old_dom = str(old_ev.get("domain") or "").strip()
                new_dom = str(ch.get("domain") or "").strip()
                diff_dom = bool(old_dom and new_dom and old_dom != new_dom)
                hold_unhandled = bool(old_ev.get("hold") is True and "hold" not in ch)
                is_legacy_chat_patch = bool(
                    old_kind in ("pr", "issue")
                    and new_kind == "chat"
                    and matched_by_url
                    and not diff_url
                    and not diff_dom
                    and not hold_unhandled
                    and not old_dom
                    and not new_dom
                )
                if not is_legacy_chat_patch:
                    sys.exit(
                        f"{raw_id}: 同じ対象（{ch.get('url') or ts}）を持つ既存 TODO 項目 {match_id}（現在の ask: {old_ask}）がすでに回答待ちです。"
                        f"既存の問いを上書きで消さないよう、{match_id} の ask・detail に Q1/Q2 として統合して {match_id} を指定してください"
                    )
            elif old_col == "waiting" and not matched_by_url:
                new_pr_keys = _extract_pr_keys_from_text(str(ch.get("url") or ""))
                old_pr_keys = _extract_waiting_pr_keys(old_ev)
                waiting_other_pr = bool(new_pr_keys and old_pr_keys and not (new_pr_keys & old_pr_keys))
                if waiting_other_pr or (diff_url and old_kind == "pr"):
                    sys.exit(
                        f"{raw_id}: 同じ稼働 session（{ts}）を持つ既存 WAITING 項目 {match_id}（対象/waitFor: {old_ev.get('waitFor') or old_ev.get('url')}）があります。"
                        f"既存の PR 待ちを上書きしないよう、{match_id} の links・detail にまとめるか、前の PR が完了していれば {match_id} を更新してください"
                    )
            ch_merged = dict(ch)
            if "column" not in ch_merged:
                raw_wait = ch_merged.get("waitFor")
                has_wait = isinstance(raw_wait, str) and bool(raw_wait.strip())
                ch_merged["column"] = "waiting" if has_wait else "you"
                if not has_wait and (raw_wait is None or isinstance(raw_wait, str)):
                    ch_merged.pop("waitFor", None)
            if not quiet:
                print(f"警告: {raw_id} は同じ対象（{ch.get('url') or ts}）を持つ既存項目 {match_id} への更新に統合しました", file=sys.stderr)
            out[match_id] = ch_merged
        else:
            out[raw_id] = ch
    return out


_GH_PULL_URL_RE = re.compile(r"^https://github\.com/([^/\s?#]+)/([^/\s?#]+)/pull/([1-9][0-9]*)(?:$|[/?#])")


def _fill_pr_state(item_id, cleaned, eff_url):
    """PR の項目に書く state の head が 40 桁の SHA でなければ、PR の URL から今の版で埋める。

    state は、承認のあとに「聞いたときの PR と今の PR が同じコミットか」を突き合わせるのに使う。ブランチ名などが入ると
    突き合わせができないため、書き手に探させず yt が埋める。取れないときだけ、直し方を添えて止める。
    """
    st = cleaned.get("state")
    if not isinstance(st, str) or not st.strip() or PR_STATE_HEAD_RE.match(st.strip()):
        return
    m = _GH_PULL_URL_RE.match(eff_url or "")
    if not m:
        return
    filled = fetch_pr_state(*m.groups())
    if not filled:
        sys.exit(
            f"{item_id}: state（{st}）の head が 40 桁の SHA でなく、{eff_url} から今の版を取れなかった。"
            f"gh pr view {eff_url} --json headRefOid,baseRefName,isDraft で読み、state を <headRefOid>:<baseRefName>:<draft|ready> で書き直す"
        )
    print(f"state: {item_id} の state を {st} から {filled} に置き換えた（PR の今の版）", file=sys.stderr)
    cleaned["state"] = filled


def writes(args, pr_body_fetcher: PrBodyFetcher = None):
    _best_effort_sync_decisions(args.board)
    board = load_board(args.board)
    try:
        if args.changes == "-":
            changes = json.load(sys.stdin)
        else:
            with open(args.changes, encoding="utf-8") as f:
                changes = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit(f"変更のファイルを読めない: {e}")
    if not isinstance(changes, dict) or not all(isinstance(v, dict) for v in changes.values()):
        sys.exit('変更のファイルは {"<項目の ID>": {欄: 値}} の形で書く')
    for item_id in changes:
        if str(item_id).startswith("_"):
            # _seq（項番の最後の番号）と _receipt は board writes と board receipt だけが書く（巻き戻すと消えた番号を使い直すため）
            sys.exit(f"{item_id}: _ で始まる文書は変更に書かない（_seq は board writes が、_receipt は board receipt が書く）")
    changes = _coalesce_duplicate_new_items(board, changes)
    _check_board_freshness(args.board, changes, getattr(args, "max_age_minutes", 30.0))
    changes = _stabilize_todo_ranks(board, changes)
    now = args.now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    out = []
    user_actions = {}
    for item_id, change in changes.items():
        if "handledAt" in change:
            sys.exit(f"{item_id}: handledAt は直接書かず handled を使う")
        if "forwardedAt" in change:
            sys.exit(f"{item_id}: forwardedAt は直接書かず forwarded を使う")
        if "forwarded" in change and "handled" in change:
            sys.exit(
                f"{item_id}: forwarded と handled は同時に指定できません。"
                "作業セッションへ中継した返事は handled を付けず forwarded: true のみ指定し、"
                "作業セッションの完了・差し戻し報告を受けたあとの更新で handled を付けてください"
            )
        old = board.get(item_id)
        if old is None and len(board) >= READ_DB_EXPORT_CAP:
            sys.exit(
                f"{item_id}: 書き出しが上限（{READ_DB_EXPORT_CAP} 件）に達しているため、既存の項目か新規かを判定できません（op=set にすると保存済みの返事や項番が消えます）。"
                f"read_db(db_op: 'get', doc_id: '{item_id}') で個別に書き出しフォルダへ補うか、古い DONE を退避してから実行してください"
            )
        if old is not None:
            old_replied = str(old.get("repliedAt") or "")
            old_handled = str(old.get("handledAt") or "")
            has_unhandled = bool(old_replied) and (not old_handled or iso_gt(old_replied, old_handled))
            old_ask_s = str(old.get("ask") or "")
            old_det_s = str(old.get("detail") or "")
            old_cb = old.get("choiceBindings")
            old_has_cb_ext = isinstance(old_cb, dict) and any(
                isinstance(bv, dict) and bv.get("action") == "external_post" for bv in old_cb.values()
            )
            old_has_ext_post = (
                str(old.get("domain") or "") == "external_post"
                or "\n---" in old_det_s
                or old_has_cb_ext
                or (bool(POST_ASK_RE.search(old_ask_s)) and not bool(BOT_REPLY_ASK_RE.search(old_ask_s)))
            )
            guarded_keys = (
                ("column", "ask", "choices", "detail", "url", "state", "diffSha256")
                if old_has_ext_post
                else ("column", "ask", "choices", "url", "state", "diffSha256")
            )
            if old.get("choiceWork"):
                # 作業のセッションへ回す返事は、返事のあとに対象・手順書を変えると別の作業への委任になる
                guarded_keys = guarded_keys + ("choiceWork", "work")
            changed_q_or_col = any(
                k in change and change[k] != old.get(k)
                for k in guarded_keys
            )
            strict_keys = ("detail", "url", "state", "diffSha256") if old_has_ext_post else ("url", "state", "diffSha256")
            if old.get("choiceWork"):
                strict_keys = strict_keys + ("choiceWork", "work")
            changed_strict = any(k in change and change[k] != old.get(k) for k in strict_keys)
            handled_val = change.get("handled")
            if handled_val is True:
                eff_handled = old_replied
            elif isinstance(handled_val, str) and handled_val.strip():
                eff_handled = handled_val.strip()
            else:
                eff_handled = ""
            has_any_handled = bool(eff_handled) and (not old_handled or iso_gt(eff_handled, old_handled))
            has_full_handled = bool(eff_handled) and not iso_gt(old_replied, eff_handled)
            if has_unhandled and changed_strict and not has_full_handled:
                sys.exit(
                    f"{item_id}: 未処理の返事（repliedAt: {old_replied}）が残っている項目の {'/'.join(strict_keys)} は最新の返事まで handled にしないと変えられません。"
                    f'この返事を踏まえた更新・聞き直しなら "handled": "{old_replied}"（または "handled": true）を指定してください'
                )
            if has_unhandled and changed_q_or_col and not has_any_handled:
                sys.exit(
                    f"{item_id}: 未処理の返事（repliedAt: {old_replied}）が残っている項目の {'/'.join(guarded_keys)} は handled 無しで変えられません。"
                    f'この返事を踏まえた更新・聞き直しなら "handled": "{old_replied}"（または "handled": true）を指定してください'
                )
        moved = old is not None and any(k in change and change[k] != old.get(k) for k in ("column", "ask"))
        # 列か ask が変わるときに既存 detail・choices を意図せず空で潰す事故を防ぐ
        if (
            moved
            and "detail" not in change
            and str(old.get("detail") or "").strip()
            and change.get("column") != "done"
        ):
            sys.exit(
                f"{item_id}: column または ask を変える変更に detail がありません（既存の detail が空で消えます）。"
                '引き継ぐ本文を detail に書くか、意図的に空にするときは "detail": "" を明示してください'
            )
        eff_target_col = change.get("column") if "column" in change else ((old.get("column") or "you") if old is not None else "you")
        old_choices = [str(c) for c in ((old or {}).get("choices") or []) if isinstance(c, str) and c.strip()]
        if moved and eff_target_col not in ("waiting", "done"):
            if "choices" not in change and (old_choices or (old or {}).get("column") == "waiting"):
                sys.exit(
                    f"{item_id}: TODO の項目で column または ask を変える変更に choices がありません（choices が空になります）。"
                    '選択肢を choices に書くか、意図的に空にするときは "choices": [] を明示してください'
                )
        if "choiceBindings" in change and change["choiceBindings"] is not None:
            sys.exit(f"{item_id}: choiceBindings は v5.0.0 で廃止されました（domain と stopReason を指定してください）")
        eff_url_chk = str(change["url"] if "url" in change else ((old or {}).get("url") or "")).strip()
        m_id_pr = re.match(r"^pr-[A-Za-z0-9_.-]+-([1-9][0-9]*)$", item_id)
        m_url_pr = re.search(r"/pull/([1-9][0-9]*)(?:$|[/?#])", eff_url_chk) if eff_url_chk else None
        if m_id_pr and m_url_pr and m_id_pr.group(1) != m_url_pr.group(1):
            sys.exit(f"{item_id}: PR 項目 ID（#{m_id_pr.group(1)}）と url（#{m_url_pr.group(1)}）の PR 番号が一致しません。別 PR は新しい項目として起票してください")
        # 列か ask が変わるときだけ、前の聞き方の欄を空にする。どちらも変わらなければ、指定した欄だけを書く
        # （ユーザーが付けた hold などを、関係の無い書き込みで消さないため）
        cleaned = {k: v for k, v in change.items() if k not in FORBIDDEN}
        if not cleaned and "handled" not in change and "forwarded" not in change:
            continue
        check_rank(item_id, cleaned)
        _fill_pr_state(item_id, cleaned, eff_url_chk)
        # userAction は CLEAR に入れない（列を移すだけで消えると、人の操作を残したまま WAITING に置けてしまうため）
        eff_item = dict(old or {})
        eff_item.update(cleaned)
        if "column" not in cleaned and old is None:
            raw_wait = cleaned.get("waitFor")
            eff_item["column"] = "waiting" if isinstance(raw_wait, str) and raw_wait.strip() else "you"
        ua_problem = user_action_problem(eff_item)
        if ua_problem:
            sys.exit(f"{item_id}: {ua_problem}")
        # 作業のセッションへ中継しただけの書き込み（forwarded）は、ユーザーが済んだと返した操作を残りとして出さない
        if str(eff_item.get("userAction") or "").strip() and "forwarded" not in change:
            user_actions[item_id] = str(eff_item["userAction"]).strip()
        if "stopReason" in cleaned:
            sr_val = cleaned["stopReason"]
            if not isinstance(sr_val, str) or sr_val not in VALID_STOP_REASONS:
                sys.exit(f"{item_id}: stopReason は {' / '.join(x for x in VALID_STOP_REASONS if x)}（または空文字）で書く（{sr_val!r}）")
        if "domain" in cleaned:
            dm_val = cleaned["domain"]
            if not isinstance(dm_val, str) or dm_val not in VALID_DOMAINS:
                sys.exit(f"{item_id}: domain は {' / '.join(x for x in VALID_DOMAINS if x)}（または空文字）で書く（{dm_val!r}）")
        eff_choices = cleaned.get("choices") if "choices" in cleaned else (None if moved else (old or {}).get("choices"))
        if "choiceWork" in cleaned or ("choices" in cleaned and (old or {}).get("choiceWork") and not moved):
            eff_cw = cleaned["choiceWork"] if "choiceWork" in cleaned else (old or {}).get("choiceWork")
            _validate_choice_work(item_id, eff_cw, eff_choices)
        if "recommendedChoice" in cleaned and cleaned["recommendedChoice"] is not None:
            if not isinstance(cleaned["recommendedChoice"], str):
                sys.exit(f"{item_id}: recommendedChoice は文字列または null で書く")
        detail_changed = "detail" in cleaned
        if "recommendedChoice" in cleaned:
            eff_rec = cleaned["recommendedChoice"]
        elif moved or detail_changed:
            eff_rec = ""
        else:
            eff_rec = (old or {}).get("recommendedChoice", "")
        # 並べる順（ORDER_ONLY）または配送済み印（forwarded）だけの純粋更新では派生欄バックフィルや updatedAt 更新を行わない（手並べ userMovedAt と待機日数を保つため）。
        is_order_only_input = old is not None and set(cleaned) <= ORDER_ONLY and "handled" not in change
        valid_ch = [str(c) for c in (eff_choices or []) if isinstance(c, str) and c]
        if eff_rec and ("recommendedChoice" in cleaned or "choices" in cleaned):
            if not valid_ch or eff_rec not in valid_ch:
                sys.exit(f"{item_id}: recommendedChoice（{eff_rec!r}）が choices に含まれていません")
        if not is_order_only_input and not eff_rec and "recommendedChoice" not in cleaned:
            eff_detail_for_rec = cleaned["detail"] if detail_changed else ("" if moved else (old or {}).get("detail", ""))
            auto_rec = ""
            if valid_ch and isinstance(eff_detail_for_rec, str) and eff_detail_for_rec:
                from yt.decisions import extract_recommendation

                cand_rec, auto_status = extract_recommendation(eff_detail_for_rec, valid_ch)
                if auto_status == "resolved" and cand_rec:
                    auto_rec = cand_rec
            if auto_rec:
                cleaned["recommendedChoice"] = auto_rec
            elif detail_changed and not moved and (old or {}).get("recommendedChoice"):
                cleaned["recommendedChoice"] = ""
        keep_updated_at = is_order_only_input
        data = dict(CLEAR) if moved else {}
        if moved and cleaned.get("column") == "done" and "domain" not in cleaned and (old or {}).get("domain"):
            # DONE に移しても何の項目だったか（release_deploy など）を残し、check done が反映済みの後始末を見られるようにする
            data["domain"] = old["domain"]
        data.update(cleaned)
        old = old or {}
        if change.get("hold") is True and not old.get("hold") and "holdAt" not in cleaned:
            data["holdAt"] = now
        elif change.get("hold") is False and "holdAt" not in cleaned:
            data["holdAt"] = ""
        if item_id in board:
            for nested_k in ("pair", "choiceWork"):
                old_nested = old.get(nested_k)
                new_nested = data.get(nested_k)
                if isinstance(old_nested, dict) and isinstance(new_nested, dict):
                    patched_nested = dict(new_nested)
                    for old_subk, old_subv in old_nested.items():
                        if old_subk not in patched_nested:
                            patched_nested[old_subk] = {"__delete__": True}
                        elif isinstance(old_subv, dict) and isinstance(patched_nested[old_subk], dict):
                            inner_p = dict(patched_nested[old_subk])
                            for ik in old_subv:
                                if ik not in inner_p:
                                    inner_p[ik] = {"__delete__": True}
                            patched_nested[old_subk] = inner_p
                    data[nested_k] = patched_nested
        # 列を変えない書き込みでは、waitFor を空にしない。列は書き込まない（書き出しのあとにユーザーが変えた列を戻さないため）。
        # 新規作成（set）で column が省略されたときは、空でない waitFor があれば waiting、無ければ you を補い空の waitFor は落とす。
        if "column" not in change:
            if item_id not in board:
                raw_wait = change.get("waitFor")
                has_wait = isinstance(raw_wait, str) and bool(raw_wait.strip())
                data["column"] = "waiting" if has_wait else "you"
                if not has_wait and (raw_wait is None or isinstance(raw_wait, str)):
                    data.pop("waitFor", None)
            elif "waitFor" not in change or change.get("waitFor") is None or (
                isinstance(change.get("waitFor"), str) and not change["waitFor"].strip()
            ):
                data.pop("waitFor", None)
        handled = change.get("handled")
        if handled is not None and not isinstance(handled, bool):
            if not isinstance(handled, str) or not handled.strip() or _parse_iso_epoch(handled) is None:
                sys.exit(f"{item_id}: handled は true または有効な ISO 8601 日時文字列で指定してください（{handled!r}）")
        if handled is True:
            if not old.get("repliedAt"):
                sys.exit(f"{item_id}: handled が true だが、書き出しに repliedAt が無い")
            data["handledAt"] = old["repliedAt"]
        elif isinstance(handled, str):
            data["handledAt"] = handled
        elif not keep_updated_at and "forwarded" not in change:
            # 進めた返事が無いときは、いまの handledAt（新しい項目は空）を入れる。board-guard は、ask・column・choices を
            # 書くのに handledAt の無い書き込みを止めるため。rank / rankReason または forwarded のみの更新では
            # handledAt を書かず、他セッションが先に進めた handledAt を古い値で巻き戻さない。
            data["handledAt"] = old.get("handledAt") or ""
        if "forwarded" in change:
            forwarded = change.get("forwarded")
            if forwarded is not True:
                sys.exit(f"{item_id}: forwarded は true のみ指定できる（書き出しの repliedAt を forwardedAt へ転写する）")
            old_replied_s = str(old.get("repliedAt") or "")
            old_handled_s = str(old.get("handledAt") or "")
            if item_id not in board or not old_replied_s:
                sys.exit(f"{item_id}: forwarded が true だが、書き出しに repliedAt が無い")
            if old_handled_s and iso_ge(old_handled_s, old_replied_s):
                sys.exit(f"{item_id}: forwarded が true だが、書き出しに未処理の返事（repliedAt > handledAt）が無い")
            data["forwardedAt"] = old_replied_s
        elif old:
            old_fwd_s = str(old.get("forwardedAt") or "")
            eff_hnd_s = str(data.get("handledAt") if "handledAt" in data else (old.get("handledAt") or "")).strip()
            if old_fwd_s and ((eff_hnd_s and iso_ge(eff_hnd_s, old_fwd_s)) or change.get("column") == "done"):
                data["forwardedAt"] = ""
        # DONE のまま ask だけ更新するときは doneReason / doneUncheckedDigest / donePrUrls を CLEAR で消さない
        staying_done = old.get("column") == "done" and change.get("column", "done") == "done"
        if staying_done and moved:
            for dk in ("doneReason", "doneUncheckedDigest", "donePrUrls"):
                if dk not in cleaned:
                    data.pop(dk, None)
        if change.get("column") == "done" and old.get("column") != "done":
            old_rep_done = str(old.get("repliedAt") or "").strip()
            eff_hnd_done = str(data.get("handledAt") if "handledAt" in data else (old.get("handledAt") or "")).strip()
            if old_rep_done and (not eff_hnd_done or iso_gt(old_rep_done, eff_hnd_done)):
                sys.exit(
                    f"{item_id}: 未処理の返事（repliedAt: {old_rep_done}）が残ったまま DONE に移せません。返事を進めて handled を指定してください"
                )
            # CLEAR が links を空にする前の old + cleaned から紐づく PR を抽出する
            merged_for_done = dict(old)
            merged_for_done.update(cleaned)
            digest, pr_urls = _check_pr_unchecked_before_done(item_id, merged_for_done, change, pr_body_fetcher=pr_body_fetcher)
            if digest:
                data["doneUncheckedDigest"] = digest
            if pr_urls:
                data["donePrUrls"] = pr_urls
        if not keep_updated_at:
            data["updatedAt"] = now
            eff_col = data.get("column") or old.get("column") or "you"
            if eff_col == "you" and (
                item_id not in board
                or moved
                or not str(old.get("askVersion") or "").strip()
                or any(k in cleaned for k in ("detail", "choices"))
            ):
                eff_detail = data["detail"] if "detail" in data else old.get("detail", "")
                eff_choices = data["choices"] if "choices" in data else old.get("choices", [])
                data["askVersion"] = compute_ask_version(eff_detail, eff_choices)
        op = "update" if item_id in board else "set"
        if op == "update":
            keep_col_with_wait = "waitFor" in data and data.get("column") != "waiting" and ("waitFor" not in old or old.get("waitFor") != data["waitFor"])
            for k in list(data.keys()):
                if k in ("updatedAt", "handledAt"):
                    continue
                if keep_col_with_wait and k == "column":
                    continue
                if k in old and old[k] == data[k]:
                    del data[k]
            eff_changed = {k for k in data if k not in ("updatedAt", "handledAt")}
            handled_changed = "handledAt" in data and ("handledAt" not in old or old["handledAt"] != data["handledAt"])
            if not eff_changed and not handled_changed:
                continue
            if set(change) <= {"handled", "forwarded"} and (old.get("column") or "you") == "waiting":
                # WAITING の項目の返事を進めただけでは updatedAt を進めない（check woken が、その間に届いたレビューを取りこぼすため）。
                data.pop("updatedAt", None)
            if not handled_changed and "handled" not in change and not any(k in data for k in ("ask", "column", "choices")):
                data.pop("handledAt", None)
            if not handled_changed and eff_changed and eff_changed <= ORDER_ONLY and "handled" not in change and "forwarded" not in change:
                data.pop("updatedAt", None)
                data.pop("handledAt", None)
        out.append({"op": op, "collection": "items", "doc_id": item_id, "data": data})
    assigned = _assign_numbers(board, out)
    if out:
        now_ep = _parse_iso_epoch(now) if args.now else None
        existing_items = {k: v for k, v in board.items() if isinstance(v, dict)}
        reply_lines, hard_problems, soft_problems = validate_write_docs(
            out, now_epoch=now_ep, existing_items=existing_items
        )
        if reply_lines or hard_problems:
            sys.exit(
                "board-guard 事前検査で書き込みを止めました（Artifact 書き込み前に内容を修正してください）:\n"
                + "\n".join(reply_lines + hard_problems)
            )
        if soft_problems:
            print(
                "board-guard 事前警告（このまま write_db すると初回 deny されます）:\n"
                + "\n".join(soft_problems),
                file=sys.stderr,
            )
    if assigned:
        # 報告で項目を項番のリンクで指すため、この書き込みで振った項番を出す（--out では書き込みの中身を出さないため）。
        print("項番: " + ", ".join(f"{iid}=#{n}" for iid, n in assigned.items()), file=sys.stderr)
    if user_actions:
        # 報告の「ユーザーに残ったこと」をこの行から書くため、この書き込みで残っている人の操作を出す
        print("ユーザーの操作: " + ", ".join(f"{iid}={a}" for iid, a in user_actions.items()), file=sys.stderr)
    if _emit_slim_writes(out, getattr(args, "out", "")):
        return
    json.dump(out, sys.stdout, ensure_ascii=False, indent=1)
    print()


def _emit_slim_writes(out, out_dir):
    """out_dir があれば中身を <out_dir>/<項目の ID>.json に置き、write_db の batch に渡す file_path だけの writes を出す。

    同じ変更を窓口の文脈に何度も流さないため（出力と write_db の writes に data を載せない）。
    """
    if not out_dir:
        return False
    os.makedirs(out_dir, exist_ok=True)
    slim = []
    for e in out:
        if os.path.basename(e["doc_id"]) != e["doc_id"] or e["doc_id"].startswith("."):
            sys.exit(f"{e['doc_id']}: ファイル名にできない項目の ID")
        fp = os.path.abspath(os.path.join(out_dir, e["doc_id"] + ".json"))
        with open(fp, "w", encoding="utf-8") as f:
            json.dump(e["data"], f, ensure_ascii=False)
        slim.append({"op": e["op"], "collection": e["collection"], "doc_id": e["doc_id"], "file_path": fp})
    json.dump(slim, sys.stdout, ensure_ascii=False, separators=(",", ":"))
    print()
    return True


def mark_sent(args):
    """返事 1 回分の処理の最初に、未処理かつ未ロックの REPLIED 項目を PROCESSING にする writes を出す。

    PROCESSING（sentAt・sentRepliedAt）の書き手は窓口だけである（ページの「Send to Claude」は合図だけで書かない）。
    合図でも会話の「答えた」でも、この writes を write_db で書いてから pending に進む。
    sentRepliedAt は書き出し時点の repliedAt。書き出しのあとに書き直した返事は sentRepliedAt より新しいので PROCESSING にならず、次の回で読む。
    """
    board = load_board(args.board)
    now = args.now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    now_ep = _parse_iso_epoch(now)
    if now_ep is None:
        sys.exit(f"mark-sent: --now が有効な ISO 8601 日時ではありません（{now!r}）")
    out = []
    for item_id in sorted(board.keys()):
        if item_id.startswith("_"):
            continue
        item = board[item_id]
        if not isinstance(item, dict):
            continue
        rep = str(item.get("repliedAt") or "").strip()
        hnd = str(item.get("handledAt") or "").strip()
        fwd = str(item.get("forwardedAt") or "").strip()
        col = str(item.get("column") or "you").strip() or "you"
        if not rep or (hnd and iso_ge(hnd, rep)):
            continue
        if fwd and col != "done" and iso_ge(fwd, rep):
            continue
        s_at = str(item.get("sentAt") or "").strip()
        s_rep = str(item.get("sentRepliedAt") or "").strip()
        if s_at and s_rep and iso_ge(s_rep, rep):
            continue
        out.append({"op": "update", "collection": "items", "doc_id": item_id, "data": {"sentAt": now, "sentRepliedAt": rep}})
    if out:
        existing_items = {k: v for k, v in board.items() if isinstance(v, dict)}
        reply_lines, hard_problems, soft_problems = validate_write_docs(out, now_epoch=now_ep, existing_items=existing_items)
        if reply_lines or hard_problems or soft_problems:
            sys.exit("board-guard 事前検査で mark-sent を止めました:\n" + "\n".join(reply_lines + hard_problems + soft_problems))
    print(f"ロックの時刻: {now}（ロックした項目 {len(out)} 件）", file=sys.stderr)
    if _emit_slim_writes(out, getattr(args, "out", "")):
        return
    json.dump(out, sys.stdout, ensure_ascii=False, indent=1)
    print()


def _board_html_path() -> str:
    return os.path.abspath(os.path.join(_SCRIPTS_DIR, "..", "skills", "board", "assets", "board.html"))


def _board_html_sha256() -> str:
    try:
        with open(_board_html_path(), "rb") as f:
            return hashlib.sha256(f.read()).hexdigest()
    except OSError:
        return ""


def _plugin_version() -> str:
    plugin_json = os.path.abspath(os.path.join(_SCRIPTS_DIR, "..", ".claude-plugin", "plugin.json"))
    try:
        with open(plugin_json, encoding="utf-8") as f:
            ver = json.load(f).get("version")
            if isinstance(ver, str) and ver.strip():
                return ver.strip()
    except (OSError, ValueError, AttributeError):
        pass
    return ""


def html_status(args):
    """書き出したボードの _receipt.htmlSha256 と同梱 board.html のハッシュを比較し、未同期時のみ 1 行出す。"""
    board = load_board(args.board)
    cur_sha = _board_html_sha256()
    if not cur_sha:
        return
    old_rc = board.get("_receipt")
    old_sha = str(old_rc.get("htmlSha256") or "").strip() if isinstance(old_rc, dict) else ""
    if old_sha != cur_sha:
        ver = _plugin_version()
        ver_tag = f"v{ver}" if ver else "unknown"
        print(f"update-required\t{_board_html_path()}\t{ver_tag}")


def receipt(args):
    board = load_board(args.board)
    try:
        if args.sources == "-":
            sources = json.load(sys.stdin)
        else:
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
    data = {"sources": norm_sources, "updatedAt": now}
    if getattr(args, "html_synced", False):
        cur_sha = _board_html_sha256()
        cur_ver = _plugin_version()
        if cur_sha:
            data["htmlSha256"] = cur_sha
        if cur_ver:
            data["version"] = cur_ver
    else:
        old_rc = board.get("_receipt")
        if isinstance(old_rc, dict):
            old_sha = str(old_rc.get("htmlSha256") or "").strip()
            old_ver = str(old_rc.get("version") or "").strip()
            if old_sha:
                data["htmlSha256"] = old_sha
            if old_ver:
                data["version"] = old_ver
    op = "update" if "_receipt" in board else "set"
    out = [{"op": op, "collection": "items", "doc_id": "_receipt", "data": data}]
    if _emit_slim_writes(out, getattr(args, "out", "")):
        return
    json.dump(out, sys.stdout, ensure_ascii=False, indent=1)
    print()


ARCHIVE_FIELDS = (
    "title", "column", "no", "ask", "detail", "choices", "links",
    "reply", "replyNote", "repliedAt", "replyId", "replies", "undoneReplies",
    "state", "diffSha256", "pair", "domain", "stopReason", "recommendedChoice",
    "askVersion", "work", "url", "doneBy", "doneReason", "doneUncheckedDigest",
    "donePrUrls", "updatedAt",
)


def _parse_tz_arg(tz_raw: str) -> datetime.tzinfo:
    s = (tz_raw or "").strip()
    if not s:
        return datetime.datetime.now().astimezone().tzinfo or datetime.timezone.utc
    if s in ("Z", "z"):
        return datetime.timezone.utc
    m = re.fullmatch(r"([+-])(\d{2}):(\d{2})", s)
    if not m:
        sys.exit(f"--tz は +09:00 または Z の形で書く（{tz_raw!r}）")
    hh, mm = int(m.group(2)), int(m.group(3))
    if hh > 23 or mm > 59:
        sys.exit(f"--tz の時差が範囲外です（{tz_raw!r}）")
    sign = 1 if m.group(1) == "+" else -1
    return datetime.timezone(sign * datetime.timedelta(hours=hh, minutes=mm))


def _norm_raw_url(raw_url) -> str:
    if not isinstance(raw_url, str):
        return ""
    no_frag = re.split(r"#(?!!)", raw_url.strip(), maxsplit=1)[0]
    u_base, sep, rest = no_frag.partition("#!")
    s = u_base.rstrip("/") + (sep + rest if sep else "")
    return s if re.match(r"^https?://\S+$", s, re.I) else ""


_BARE_TRACKER_ID_RE = re.compile(r"^([A-Z][A-Z0-9]*-[1-9][0-9]*)$")
_BARE_REPO_NUM_RE = re.compile(r"^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#([1-9][0-9]*)$")
_URL_TRACKER_KEY_RE = re.compile(r"/(?:issue|issues|browse)/([A-Z][A-Z0-9]*-[1-9][0-9]*)(?:$|[/?#])", re.I)
_URL_GH_KEY_RE = re.compile(r"https://github\.com/([^/\s?#]+)/([^/\s?#]+)/(?:issues|pull)/([1-9][0-9]*)(?:$|[/?#])", re.I)


def _extract_issue_keys_from_url_or_ref(raw) -> set:
    keys = set()
    if not isinstance(raw, str) or not raw.strip():
        return keys
    s = raw.strip()
    m_b1 = _BARE_TRACKER_ID_RE.match(s)
    if m_b1:
        keys.add(m_b1.group(1).upper())
    m_b2 = _BARE_REPO_NUM_RE.match(s)
    if m_b2:
        keys.add(f"{m_b2.group(1).lower()}/{m_b2.group(2).lower()}#{m_b2.group(3)}")
    for m_u1 in _URL_TRACKER_KEY_RE.finditer(s):
        keys.add(m_u1.group(1).upper())
    for m_u2 in _URL_GH_KEY_RE.finditer(s):
        keys.add(f"{m_u2.group(1).lower()}/{m_u2.group(2).lower()}#{m_u2.group(3)}")
    return keys


def _expand_token_candidates(tok: str, ids: set, urls: set, raw_urls: set, issue_refs: set) -> None:
    if not tok:
        return
    ids.add(tok)
    m_tr = _BARE_TRACKER_ID_RE.match(tok)
    if m_tr:
        ids.add(f"issue-{m_tr.group(1)}")
    m_rn = _BARE_REPO_NUM_RE.match(tok)
    if m_rn:
        slug = f"{m_rn.group(1)}-{m_rn.group(2)}-{m_rn.group(3)}"
        ids.add(f"issue-{slug}")
        ids.add(f"pr-{slug}")
    issue_refs.update(_extract_issue_keys_from_url_or_ref(tok))
    tu = specific_target_url(tok)
    if tu:
        urls.add(tu)
    ru = _norm_raw_url(tok)
    if ru:
        raw_urls.add(ru)


def _item_matches_active_tokens(
    iid: str, item: dict, ids: set, urls: set, raw_urls: set, issue_refs: set, include_secondary: bool = True
) -> bool:
    if iid in ids:
        return True
    cand_urls = [item.get("url")]
    if include_secondary:
        links = item.get("links")
        if isinstance(links, list):
            for lk in links:
                if isinstance(lk, dict):
                    cand_urls.append(lk.get("url"))
                elif isinstance(lk, str):
                    cand_urls.append(lk)
        done_prs = item.get("donePrUrls")
        if isinstance(done_prs, list):
            cand_urls.extend(done_prs)
        if issue_refs and (_extract_issue_keys_from_url_or_ref(item.get("work")) & issue_refs):
            return True
    for u in cand_urls:
        tu = specific_target_url(u)
        if tu and tu in urls:
            return True
        ru = _norm_raw_url(u)
        if ru and ru in raw_urls:
            return True
        if issue_refs and (_extract_issue_keys_from_url_or_ref(u) & issue_refs):
            return True
    return False


def _load_id_or_url_tokens(paths, stdin_consumed: Optional[set] = None) -> tuple:
    ids = set()
    urls = set()
    raw_urls = set()
    issue_refs = set()
    used_stdin = stdin_consumed if stdin_consumed is not None else set()
    for p in paths or ():
        if not p:
            continue
        try:
            if p == "-":
                if "-" in used_stdin:
                    sys.exit("標準入力（-）は 1 つのオプションにしか指定できません")
                used_stdin.add("-")
                lines = sys.stdin.read().splitlines()
            else:
                with open(p, encoding="utf-8") as f:
                    lines = f.read().splitlines()
        except OSError as e:
            sys.exit(f"対象一覧ファイルを読めない（{p}）: {e}")
        for raw in lines:
            tok = raw.strip()
            if not tok or tok.startswith("#"):
                continue
            _expand_token_candidates(tok, ids, urls, raw_urls, issue_refs)
            head = tok.split()[0]
            if head != tok:
                _expand_token_candidates(head, ids, urls, raw_urls, issue_refs)
    return ids, urls, raw_urls, issue_refs


def _items_needing_auto_number(board: dict) -> set:
    """board writes の _assign_numbers が自動で no 付与 update を出す既存項目 ID 集合を返す。"""
    owner = {}
    for iid in sorted(k for k in board if not str(k).startswith("_")):
        item = board[iid]
        if isinstance(item, dict) and _valid_no(item.get("no")):
            owner.setdefault(item["no"], iid)
    return {
        iid
        for iid, item in board.items()
        if not str(iid).startswith("_")
        and isinstance(item, dict)
        and (not _valid_no(item.get("no")) or owner.get(item["no"]) != iid)
    }


def _load_existing_archive_dir(folder: str) -> dict:
    if not folder:
        return {}
    if not os.path.isdir(folder):
        sys.exit(f"既存の archive フォルダが見つかりません: {folder}")
    out = {}
    for base in (folder, os.path.join(folder, "archive")):
        if not os.path.isdir(base):
            continue
        for path in sorted(glob.glob(os.path.join(base, "*.json"))):
            iid = os.path.splitext(os.path.basename(path))[0]
            try:
                with open(path, encoding="utf-8") as f:
                    doc = json.load(f)
            except (OSError, ValueError) as e:
                sys.exit(f"{path}: 既存の archive 文書を読めない（履歴消失を防ぐため中断）: {e}")
            if not isinstance(doc, dict):
                sys.exit(f"{path}: 既存の archive 文書が JSON オブジェクトではありません")
            if isinstance(doc.get("data"), dict):
                doc = doc["data"]
            out[iid] = doc
    return out


def _normalized_reply_entries(doc: dict) -> list:
    raw = doc.get("replies")
    if isinstance(raw, list) and raw:
        return [dict(r) for r in raw if isinstance(r, dict)]
    rep_at = str(doc.get("repliedAt") or "").strip()
    if not rep_at:
        return []
    rep_s = str(doc.get("reply") or "")
    note_s = str(doc.get("replyNote") or "")
    if not rep_s.strip() and not note_s.strip():
        return []
    # replies 配列が無い処理済み DONE 項目の detail / choices / recommendedChoice は完了後に上書きされた値であり、
    # 回答時点のスナップショットではないためコピーしない（判断履歴に、回答時点のものではないおすすめと選択肢を残さないため）。
    entry = {
        "repliedAt": rep_at,
        "reply": rep_s,
        "replyNote": note_s,
    }
    for k in ("replyId", "state", "domain", "stopReason"):
        if k in doc and doc[k] is not None:
            entry[k] = doc[k]
    return [entry]


def _merge_history_by_replied_at(old_list: list, cur_list: list) -> list:
    by_ts = {}
    order = []
    for entry in list(old_list) + list(cur_list):
        if not isinstance(entry, dict):
            continue
        ts = str(entry.get("repliedAt") or "").strip()
        if not ts:
            continue
        if ts not in by_ts:
            order.append(ts)
            by_ts[ts] = dict(entry)
        else:
            merged = dict(by_ts[ts])
            merged.update(entry)
            by_ts[ts] = merged
    order.sort(key=_iso_sort_key)
    return [by_ts[k] for k in order]


def archive(args):
    """前日以前の DONE 項目の退避候補抽出（--candidates）と、archive への set + items からの delete バッチ生成を行う。"""
    tz = _parse_tz_arg(getattr(args, "tz", ""))
    today_str = (getattr(args, "today", "") or "").strip() or datetime.datetime.now(tz).strftime("%Y-%m-%d")
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", today_str):
        sys.exit(f"--today は YYYY-MM-DD で書く（{today_str!r}）")
    try:
        datetime.date.fromisoformat(today_str)
    except ValueError:
        sys.exit(f"--today が有効な暦日ではありません（{today_str!r}）")

    board = load_board(args.board)
    stdin_used: set = set()
    touched_ids = set()
    raw_changes_arg = getattr(args, "changes", None)
    if raw_changes_arg is not None:
        changes_path = raw_changes_arg.strip()
        if not changes_path:
            sys.exit("--changes のパスが空です（指定しない場合はオプションごと省略してください）")
        try:
            if changes_path == "-":
                stdin_used.add("-")
                raw_changes = json.load(sys.stdin)
            else:
                with open(changes_path, encoding="utf-8") as cf:
                    raw_changes = json.load(cf)
        except (OSError, ValueError) as e:
            sys.exit(f"変更のファイルを読めない（{changes_path}）: {e}")
        if not isinstance(raw_changes, dict) or not all(isinstance(v, dict) for v in raw_changes.values()):
            sys.exit('変更のファイルは {"<項目の ID>": {欄: 値}} の形で書く')
        coalesced_ch = _coalesce_duplicate_new_items(board, raw_changes, quiet=True)
        for cid, ch_val in coalesced_ch.items():
            if not str(cid).startswith("_") and isinstance(ch_val, dict) and ch_val:
                touched_ids.add(str(cid))
        # board writes と同一バッチで結合する回は、自動採番 update が出る旧項目を退避から外して update+delete 衝突を防ぐ
        touched_ids.update(_items_needing_auto_number(board))

    active_ids, active_urls, active_raw_urls, active_issue_refs = _load_id_or_url_tokens(
        getattr(args, "active_ids", []), stdin_consumed=stdin_used
    )
    verified_ids, verified_urls, verified_raw_urls, verified_issue_refs = _load_id_or_url_tokens(
        getattr(args, "verified_closed", []), stdin_consumed=stdin_used
    )
    keep_user_done = bool(getattr(args, "keep_user_done", False))

    candidates = []
    for iid in sorted(board.keys()):
        if str(iid).startswith("_") or iid in touched_ids:
            continue
        item = board[iid]
        if not isinstance(item, dict) or item.get("column") != "done":
            continue
        rep_s = str(item.get("repliedAt") or "").strip()
        hnd_s = str(item.get("handledAt") or "").strip()
        if rep_s and (not hnd_s or iso_gt(rep_s, hnd_s)):
            continue
        upd_ep = _parse_iso_epoch(item.get("updatedAt"))
        if upd_ep is None:
            continue
        latest_ep = upd_ep
        for extra_ts in (hnd_s, rep_s):
            ex_ep = _parse_iso_epoch(extra_ts)
            if ex_ep is not None and ex_ep > latest_ep:
                latest_ep = ex_ep
        upd_day = datetime.datetime.fromtimestamp(latest_ep, tz=tz).strftime("%Y-%m-%d")
        if upd_day >= today_str:
            continue
        if _item_matches_active_tokens(
            iid, item, active_ids, active_urls, active_raw_urls, active_issue_refs, include_secondary=True
        ):
            continue
        if keep_user_done and item.get("doneBy") == "user":
            if not _item_matches_active_tokens(
                iid, item, verified_ids, verified_urls, verified_raw_urls, verified_issue_refs, include_secondary=False
            ):
                continue
        candidates.append(iid)

    if getattr(args, "candidates", False):
        for iid in candidates:
            print(iid)
        return

    if not candidates:
        print("[]")
        return

    _check_board_freshness(args.board, {iid: {} for iid in candidates}, getattr(args, "max_age_minutes", 30.0))

    _best_effort_sync_decisions(args.board)
    existing_arc = _load_existing_archive_dir(getattr(args, "existing_archive", ""))
    set_ops = []
    del_ops = []
    for iid in candidates:
        item = board[iid]
        old_arc = existing_arc.get(iid) if isinstance(existing_arc.get(iid), dict) else {}
        arc_data = {}
        for k in ARCHIVE_FIELDS:
            if k in item:
                arc_data[k] = item[k]
            elif k in old_arc:
                arc_data[k] = old_arc[k]
        merged_replies = _merge_history_by_replied_at(
            _normalized_reply_entries(old_arc),
            _normalized_reply_entries(item),
        )
        if merged_replies:
            arc_data["replies"] = merged_replies
        old_undone = old_arc.get("undoneReplies") if isinstance(old_arc.get("undoneReplies"), list) else []
        cur_undone = item.get("undoneReplies") if isinstance(item.get("undoneReplies"), list) else []
        merged_undone = _merge_history_by_replied_at(old_undone, cur_undone)
        if merged_undone:
            arc_data["undoneReplies"] = merged_undone
        set_ops.append({"op": "set", "collection": "archive", "doc_id": iid, "data": arc_data})
        del_ops.append({"op": "delete", "collection": "items", "doc_id": iid, "data": {}})

    existing_items = {k: v for k, v in board.items() if isinstance(v, dict)}
    reply_lines, hard_problems, _ = validate_write_docs(del_ops, existing_items=existing_items)
    if reply_lines or hard_problems:
        sys.exit("board-guard 事前検査で退避を止めました:\n" + "\n".join(reply_lines + hard_problems))

    out_dir = getattr(args, "out", "")
    if out_dir:
        arc_out_dir = os.path.join(out_dir, "archive")
        os.makedirs(arc_out_dir, exist_ok=True)
        slim = []
        for e in set_ops:
            doc_id = e["doc_id"]
            if os.path.basename(doc_id) != doc_id or doc_id.startswith("."):
                sys.exit(f"{doc_id}: ファイル名にできない項目の ID")
            fp = os.path.abspath(os.path.join(arc_out_dir, doc_id + ".json"))
            with open(fp, "w", encoding="utf-8") as f:
                json.dump(e["data"], f, ensure_ascii=False)
            slim.append({"op": "set", "collection": "archive", "doc_id": doc_id, "file_path": fp})
        for d in del_ops:
            slim.append({"op": "delete", "collection": "items", "doc_id": d["doc_id"]})
        json.dump(slim, sys.stdout, ensure_ascii=False, separators=(",", ":"))
        print()
        return

    full_out = set_ops + [{"op": "delete", "collection": "items", "doc_id": d["doc_id"]} for d in del_ops]
    json.dump(full_out, sys.stdout, ensure_ascii=False, indent=1)
    print()


def main(argv=None, github_provider=None):
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    pp = sub.add_parser("pending")
    pp.add_argument("--board", required=True)
    pp.add_argument("--plan", action="store_true", help="項目ごとのルーティング・session・url・state・choices・detail・ファイルパスを含む JSON マニフェストを出力する")
    pp.add_argument("--include-forwarded", action="store_true", help="--plan 時に配送済み（forwardedAt >= repliedAt）の項目も items に含める")
    pp.add_argument("--full-detail", action="store_true", help="--plan 時に detail を省略せず全文出力する")
    sub.add_parser("waiting").add_argument("--board", required=True)
    w = sub.add_parser("writes")
    w.add_argument("--board", required=True)
    w.add_argument("--changes", required=True)
    w.add_argument("--now", default="")
    w.add_argument("--max-age-minutes", type=float, default=30.0)
    w.add_argument("--out", default="", help="書き込む中身を <フォルダ>/<項目の ID>.json に置き、write_db の batch に渡す file_path だけの writes を出す")
    ms = sub.add_parser("mark-sent")
    ms.add_argument("--board", required=True)
    ms.add_argument("--now", default="")
    ms.add_argument("--out", default="", help="writes --out と同じく、sentAt・sentRepliedAt だけの更新を <フォルダ>/<ID>.json に書き file_path だけの writes を出す")
    rc = sub.add_parser("receipt")
    rc.add_argument("--board", required=True)
    rc.add_argument("--sources", required=True)
    rc.add_argument("--now", default="")
    rc.add_argument("--html-synced", action="store_true", help="公開中 Artifact の HTML を同梱 board.html と一致させた回に指定し、htmlSha256 と version を記録する")
    rc.add_argument("--out", default="", help="writes --out と同じく、中身を <フォルダ>/_receipt.json に置き file_path だけの writes を出す")
    hs = sub.add_parser("html-status")
    hs.add_argument("--board", required=True)
    hb = sub.add_parser("hub", help="窓口のリモートセッション ID を記録する・読む（連絡文の窓口 ID の正本）")
    hb_sub = hb.add_subparsers(dest="hub_cmd", required=True)
    hb_sub.add_parser("set").add_argument("session", help="get_session で確かめた窓口自身の ID（session_...）")
    hb_sub.add_parser("show")
    bf = sub.add_parser("brief", help="作業のセッションへの連絡文を、記録した窓口 ID を埋めて出す")
    bf.add_argument("kind", choices=("dispatch", "forward", "retarget"))
    bf.add_argument("--spec", default="", help="dispatch: {purpose,target,playbook,deliverable,constraints,worktree} の JSON ファイル（- は標準入力）")
    bf.add_argument("--item", default="", help="forward: 項目の ID")
    bf.add_argument("--file", default="", help="forward: 書き出しファイル")
    bf.add_argument("--hub", default=None, help="照合する窓口の ID。記録した ID と違えば止める")
    ar = sub.add_parser("archive")
    ar.add_argument("--board", required=True)
    ar.add_argument("--changes", default=None, help="今回の変更 JSON ファイル（または -）。指定時はこの回で更新・再オープンする項目を退避・削除対象から除外する")
    ar.add_argument("--today", default="", help="当日の日付 YYYY-MM-DD（省略時は --tz での現在日）")
    ar.add_argument("--tz", default="", help="日を区切る時差（例: +09:00 または Z。省略時は実行環境の時差）")
    ar.add_argument("--max-age-minutes", type=float, default=30.0)
    ar.add_argument("--active-ids", action="append", default=[], help="今回集めた開いている対象の項目 ID または URL（1 行 1 件）を書いたファイル。doneBy=user の開存項目を items に残す")
    ar.add_argument("--keep-user-done", action="store_true", help="収集を省いた「整理して」単体回やソース取得失敗時に doneBy=user の項目を保持する")
    ar.add_argument("--verified-closed", action="append", default=[], help="--keep-user-done 時に元の置き場で閉じたと個別確認した ID または URL のファイル")
    ar.add_argument("--existing-archive", default="", help="既存 archive 文書（<ID>.json または archive/<ID>.json）のフォルダ。指定時は replies・undoneReplies を重複除去で統合する")
    ar.add_argument("--candidates", action="store_true", help="退避対象となる項目 ID を 1 行 1 件で出すだけにする（0 件なら空）")
    ar.add_argument("--out", default="", help="archive 文書を <フォルダ>/archive/<ID>.json に書き、file_path 付きの set(archive) + delete(items) バッチを出す")
    a = p.parse_args(argv)
    if a.cmd == "pending":
        pending(a, github_provider=github_provider)
        return
    if a.cmd in ("hub", "brief"):
        from yt import board_brief

        (board_brief.main_hub if a.cmd == "hub" else board_brief.main_brief)(a)
        return
    {"waiting": waiting, "writes": writes, "mark-sent": mark_sent, "receipt": receipt, "html-status": html_status, "archive": archive}[a.cmd](a)


if __name__ == "__main__":
    main()
