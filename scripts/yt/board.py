#!/usr/bin/env python3
"""YOUR TURN!!! の項目を、書き出したフォルダから読み、窓口が毎回する定形の処理を行う。board の手順から呼ぶ。"""
import argparse
import datetime
import hashlib
import json
import math
import os
import re
import sys
import time

_SCRIPTS_DIR = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from yt.board_guard import (
    VALID_STOP_REASONS,
    save_board_snapshot_for_guard,
    specific_target_url,
    validate_write_docs,
)
from yt.config import board_store_dir, config_paths, plugin_version, resolve_board_id
from yt.decisions import compute_ask_version, sync_board_decisions
from yt.util import iso_ge, iso_gt, iter_board_docs, json_files, parse_iso_epoch

CLEAR = {
    "choices": [], "links": [], "waitFor": "", "detail": "", "hold": False, "holdAt": "", "doneBy": "",
    "rank": None, "rankReason": "", "userAction": "",
    "stopReason": "", "choiceWork": None, "recommendedChoice": "", "askVersion": "",
}
FORBIDDEN = {
    "handled", "forwarded", "forwardedAt", "reply", "replyNote", "repliedAt", "replies", "replyId",
    "undoneReplies", "sentAt", "sentRepliedAt", "askVersion", "userAfter", "userMovedAt", "no",
}
SEQ_ID = "_seq"
READ_DB_EXPORT_CAP = 1000
ORDER_ONLY = {"rank", "rankReason"}
_RAW_URL_IN_TEXT_RE = re.compile(r"https?://[^\s)>\"'」』、。]+")


def check_rank(item_id, change):
    """rank は数か null、rankReason は改行の無い 1 行。"""
    if "rank" in change:
        r = change["rank"]
        if r is not None and (isinstance(r, bool) or not isinstance(r, (int, float)) or not math.isfinite(r)):
            sys.exit(f"{item_id}: rank は有限の数か null で書く（{r!r}）")
    if "rankReason" in change:
        reason = change["rankReason"]
        if not isinstance(reason, str) or "\n" in reason or "\r" in reason:
            sys.exit(f"{item_id}: rankReason は改行の無い 1 行の文字列で書く")


def _valid_no(v) -> bool:
    return isinstance(v, int) and not isinstance(v, bool) and v > 0


def _assign_numbers(board, out):
    """項番の無い項目に、振った最後の番号の次から順に項番を振り、out の書き込みに足す。振った {ID: 番号} を返す。"""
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


def _iso_sort_key(val):
    s = str(val or "")
    ep = parse_iso_epoch(s)
    return (0 if ep is not None else 1, ep if ep is not None else 0.0, s)


def _unreadable_export(path, err):
    sys.exit(f"{path}: 読めない（{err}）。read_db で書き出し直す")


def _load_board_with_paths(folder):
    if not folder or not os.path.isdir(folder):
        sys.exit(f"{folder}: ボードのフォルダが見つからない。read_db で書き出し直す")
    items = {}
    paths = {}
    max_mtime = 0.0
    try:
        max_mtime = os.path.getmtime(folder)
    except OSError:
        pass
    for item_id, item, path in iter_board_docs(folder, on_error=_unreadable_export):
        try:
            max_mtime = max(max_mtime, os.path.getmtime(path))
        except OSError as e:
            _unreadable_export(path, e)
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
                parse_iso_epoch(h.get("repliedAt")) if parse_iso_epoch(h.get("repliedAt")) is not None else float("inf"),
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


def _is_playbook_name(v):
    return isinstance(v, str) and "\n" not in v and "\r" not in v


def _dispatch_playbook(item, reply, reply_state=None):
    cw = item.get("choiceWork")
    pb = cw.get(reply) if isinstance(cw, dict) and reply else None
    if not _is_playbook_name(pb):
        return None
    if reply_state is not None and str(reply_state) != str(item.get("state") or ""):
        return None
    return pb.strip()


CLOSE_WORDS = ("やらない", "済んだ")


def _classify_route(item, pending_replies):
    latest = pending_replies[-1] if pending_replies else {}
    rep = str(latest.get("reply") or "").strip()
    note = str(latest.get("replyNote") or "").strip()
    if rep in CLOSE_WORDS and not note:
        return "close_only"
    if str(item.get("session") or "").strip():
        return "forward_session"
    if _dispatch_playbook(item, rep, latest.get("state") if "state" in latest else None) is not None:
        return "dispatch_session"
    if rep == "あとで" and not note:
        return "hold"
    return "handle_in_hub"


def _validate_choice_work(item_id, cw, choices):
    if cw is None:
        return
    if not isinstance(cw, dict) or not cw:
        sys.exit(f"{item_id}: choiceWork は {{\"<選択肢>\": \"<作業のセッションに渡す手順の名前>\"}} の形（消すときは null）で書く")
    valid = {str(c) for c in (choices or []) if isinstance(c, str)}
    for k, v in cw.items():
        if isinstance(v, dict) and v.get("__delete__") is True:
            continue
        if not _is_playbook_name(v):
            sys.exit(f"{item_id}: choiceWork の {k!r} は、作業のセッションに渡す手順の名前を改行の無い 1 行の文字列で書く（{v!r}）")
        if k not in valid:
            sys.exit(f"{item_id}: choiceWork の {k!r} が choices に無い。choices の文字列をそのまま書く")


def _is_forwarded(item, pending_replies):
    fwd = str(item.get("forwardedAt") or "")
    if not fwd or not pending_replies:
        return False
    latest_at = str(pending_replies[-1].get("repliedAt") or item.get("repliedAt") or "")
    return bool(latest_at) and iso_ge(fwd, latest_at)


def _waiting_findings(folder):
    """WAITING・ON HOLD の待ち先をローカル照合し、動かす判断が要る項目だけを [{section, items}] で返す。"""
    from yt import board_check

    bc_board = board_check.load_board(folder)
    sections = board_check.done_sections(bc_board, "")
    out = []
    for title, lines in sections:
        if lines:
            per_item = {}
            for line in lines:
                key = line.split(":", 1)[0]
                if key in per_item:
                    per_item[key][1] += 1
                else:
                    per_item[key] = [line, 1]
            out.append({"section": title, "items": [ln + (f"（ほか {n - 1} 件）" if n > 1 else "") for ln, n in per_item.values()]})
    return out


def pending(args):
    _best_effort_sync_decisions(args.board)
    items_map, paths_map = _load_board_with_paths(args.board)
    plan_items = []
    on_hold_sessions = []
    for item_id, item in items_map.items():
        if item_id.startswith("_"):
            continue
        uh = unhandled(item)
        if (item.get("column") or "you") == "you" and bool(item.get("hold")) and not uh:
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
        if _is_forwarded(item, uh):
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
        if route != "handle_in_hub" and len(uh) == 1:
            slim = {"id": item_id, "firstRepliedAt": str(uh[0].get("repliedAt") or ""), "route": route,
                    "file": paths_map.get(item_id, "")}
            if _valid_no(item.get("no")):
                slim["no"] = item["no"]
            if route == "close_only":
                slim.update({"reply": str(latest.get("reply") or ""), "session": str(item.get("session") or ""),
                             "url": str(item.get("url") or "")})
            if route == "forward_session":
                slim["session"] = str(item.get("session") or "")
            elif route == "dispatch_session":
                slim.update({"playbook": _dispatch_playbook(item, str(latest.get("reply") or "").strip(), latest.get("state") if "state" in latest else None) or "",
                             "title": str(item.get("title") or ""), "url": str(item.get("url") or ""),
                             "work": str(item.get("work") or ""), "state": str(item.get("state") or ""),
                             "reply": str(latest.get("reply") or ""), "replyNote": str(latest.get("replyNote") or "")})
            plan_items.append(slim)
            continue
        detail_full = str(item.get("detail") or "")
        ask_s = str(item.get("ask") or "")
        full_detail = detail_full.startswith("---") or "\n---" in detail_full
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
        if str(item.get("stopReason") or "").strip():
            plan_entry["stopReason"] = str(item.get("stopReason")).strip()
        if _valid_no(item.get("no")):
            plan_entry["no"] = item["no"]
        if not full_detail and len(detail_full) > detail_limit:
            plan_entry["detailTruncated"] = True
        if route == "dispatch_session":
            plan_entry["playbook"] = _dispatch_playbook(item, str(latest.get("reply") or "").strip(), latest.get("state") if "state" in latest else None) or ""
        plan_items.append(plan_entry)
    plan_items.sort(key=lambda x: (_iso_sort_key(x["firstRepliedAt"]), x["id"]))
    for entry in plan_items:
        entry.pop("firstRepliedAt", None)
    on_hold_sessions.sort(key=lambda x: (_iso_sort_key(x.get("holdAt") or x.get("updatedAt") or ""), x["id"]))
    manifest = {
        "onHoldSessions": on_hold_sessions,
        "items": plan_items,
        "waiting": _waiting_findings(args.board),
    }
    json.dump(manifest, sys.stdout, ensure_ascii=False, indent=2)
    print()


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
    try:
        all_paths = json_files(folder)
    except OSError:
        return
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


def _extract_wait_target_urls(item: dict) -> set:
    urls = set()
    for raw in _RAW_URL_IN_TEXT_RE.findall(str(item.get("waitFor") or "")):
        tu = specific_target_url(raw)
        if tu:
            urls.add(tu)
    links = item.get("links")
    if isinstance(links, list):
        for lk in links:
            u = lk.get("url") if isinstance(lk, dict) else lk
            tu = specific_target_url(u)
            if tu:
                urls.add(tu)
    return urls


def _coalesce_duplicate_new_items(board: dict, changes: dict, quiet: bool = False) -> dict:
    """新規 ID（board に未存在）が既存項目と同じ個別対象 url または稼働中 session を指すとき、重複作成せず既存項目の更新へ合流させる。"""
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
            if old_col == "you" and old_ask and new_ask and old_ask != new_ask:
                sys.exit(
                    f"{raw_id}: 同じ対象（{ch.get('url') or ts}）を持つ既存 TODO 項目 {match_id}（現在の ask: {old_ask}）がすでに回答待ちです。"
                    f"既存の問いを上書きで消さないよう、{match_id} の ask・detail に Q1/Q2 として統合して {match_id} を指定してください"
                )
            elif old_col == "waiting" and not matched_by_url and tu:
                old_wait_urls = _extract_wait_target_urls(old_ev)
                has_existing_wait = bool(str(old_ev.get("waitFor") or "").strip() or old_tu)
                if has_existing_wait and tu != old_tu and tu not in old_wait_urls:
                    sys.exit(
                        f"{raw_id}: 同じ稼働 session（{ts}）を持つ既存 WAITING 項目 {match_id}（対象/waitFor: {old_ev.get('waitFor') or old_ev.get('url')}）があります。"
                        f"既存の待ちを上書きしないよう、{match_id} の links・detail にまとめるか、前の対象が完了していれば {match_id} を更新してください"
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


def writes(args):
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
            sys.exit(f"{item_id}: _ で始まる文書は変更に書かない（_seq は board writes が、_receipt は board receipt が書く）")
    changes = _coalesce_duplicate_new_items(board, changes)
    _check_board_freshness(args.board, changes, getattr(args, "max_age_minutes", 30.0))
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
        moved = old is not None and any(k in change and change[k] != old.get(k) for k in ("column", "ask"))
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
        cleaned = {k: v for k, v in change.items() if k not in FORBIDDEN}
        if not cleaned and "handled" not in change and "forwarded" not in change:
            continue
        check_rank(item_id, cleaned)
        eff_user_action = cleaned["userAction"] if "userAction" in cleaned else ("" if moved else (old or {}).get("userAction"))
        if isinstance(eff_user_action, str) and eff_user_action.strip() and "forwarded" not in change:
            user_actions[item_id] = eff_user_action.strip()
        if "stopReason" in cleaned:
            sr_val = cleaned["stopReason"]
            if not isinstance(sr_val, str) or sr_val not in VALID_STOP_REASONS:
                sys.exit(f"{item_id}: stopReason は {' / '.join(x for x in VALID_STOP_REASONS if x)}（または空文字）で書く（{sr_val!r}）")
        eff_choices = cleaned.get("choices") if "choices" in cleaned else (None if moved else (old or {}).get("choices"))
        if "choiceWork" in cleaned or ("choices" in cleaned and (old or {}).get("choiceWork") and not moved):
            eff_cw = cleaned["choiceWork"] if "choiceWork" in cleaned else (old or {}).get("choiceWork")
            _validate_choice_work(item_id, eff_cw, eff_choices)
        if "recommendedChoice" in cleaned and cleaned["recommendedChoice"] is not None:
            if not isinstance(cleaned["recommendedChoice"], str):
                sys.exit(f"{item_id}: recommendedChoice は文字列または null で書く")
        detail_changed = "detail" in cleaned and cleaned["detail"] != (old or {}).get("detail")
        if "recommendedChoice" in cleaned:
            eff_rec = cleaned["recommendedChoice"]
        elif moved or detail_changed:
            eff_rec = ""
        else:
            eff_rec = (old or {}).get("recommendedChoice", "")
        is_order_only_input = old is not None and set(cleaned) <= ORDER_ONLY and "handled" not in change
        valid_ch = [str(c) for c in (eff_choices or []) if isinstance(c, str) and c]
        if eff_rec and ("recommendedChoice" in cleaned or "choices" in cleaned):
            if not valid_ch or eff_rec not in valid_ch:
                sys.exit(f"{item_id}: recommendedChoice（{eff_rec!r}）が choices に含まれていません")
        if "recommendedChoice" not in cleaned and detail_changed and not moved and (old or {}).get("recommendedChoice"):
            cleaned["recommendedChoice"] = ""
        keep_updated_at = is_order_only_input
        data = dict(CLEAR) if moved else {}
        data.update(cleaned)
        old = old or {}
        if eff_target_col == "done" and "session" not in cleaned and old.get("session"):
            data["session"] = ""
        if change.get("hold") is True and not old.get("hold") and "holdAt" not in cleaned:
            data["holdAt"] = now
        elif change.get("hold") is False and "holdAt" not in cleaned:
            data["holdAt"] = ""
        if item_id in board:
            for nested_k in ("choiceWork",):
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
        if "column" not in change:
            if item_id not in board:
                raw_wait = change.get("waitFor")
                has_wait = isinstance(raw_wait, str) and bool(raw_wait.strip())
                data["column"] = "waiting" if has_wait else "you"
                if not has_wait and (raw_wait is None or isinstance(raw_wait, str)):
                    data.pop("waitFor", None)
            elif "waitFor" not in change or change.get("waitFor") is None:
                data.pop("waitFor", None)
            elif isinstance(change.get("waitFor"), str) and not change["waitFor"].strip():
                if old.get("waitFor") and (old.get("column") or "you") != "waiting":
                    data["column"] = old.get("column") or "you"
                else:
                    data.pop("waitFor", None)
        handled = change.get("handled")
        if handled is not None and not isinstance(handled, bool):
            if not isinstance(handled, str) or not handled.strip() or parse_iso_epoch(handled) is None:
                sys.exit(f"{item_id}: handled は true または有効な ISO 8601 日時文字列で指定してください（{handled!r}）")
        if handled is True:
            if not old.get("repliedAt"):
                sys.exit(f"{item_id}: handled が true だが、書き出しに repliedAt が無い")
            data["handledAt"] = old["repliedAt"]
        elif isinstance(handled, str):
            data["handledAt"] = handled
        elif not keep_updated_at and "forwarded" not in change:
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
        if not keep_updated_at:
            data["updatedAt"] = now
            eff_col = data.get("column") or old.get("column") or "you"
            if eff_col == "you" and (
                item_id not in board
                or moved
                or not str(old.get("askVersion") or "").strip()
                or any(k in cleaned for k in ("ask", "detail", "choices"))
            ):
                eff_ask = data["ask"] if "ask" in data else old.get("ask", "")
                eff_detail = data["detail"] if "detail" in data else old.get("detail", "")
                eff_choices = data["choices"] if "choices" in data else old.get("choices", [])
                data["askVersion"] = compute_ask_version(eff_detail, eff_choices, eff_ask)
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
                data.pop("updatedAt", None)
            if not handled_changed and "handled" not in change and not any(k in data for k in ("ask", "column", "choices")):
                data.pop("handledAt", None)
            if not handled_changed and eff_changed and eff_changed <= ORDER_ONLY and "handled" not in change and "forwarded" not in change:
                data.pop("updatedAt", None)
                data.pop("handledAt", None)
        out.append({"op": op, "collection": "items", "doc_id": item_id, "data": data})
    assigned = _assign_numbers(board, out)
    if out:
        now_ep = parse_iso_epoch(now) if args.now else None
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
                "board-guard 事前警告（このまま write_db すると deny されます）:\n"
                + "\n".join(soft_problems),
                file=sys.stderr,
            )
    if assigned:
        print("項番: " + ", ".join(f"{iid}=#{n}" for iid, n in assigned.items()), file=sys.stderr)
    if user_actions:
        print("ユーザーの操作: " + ", ".join(f"{iid}={a}" for iid, a in user_actions.items()), file=sys.stderr)
    if _emit_slim_writes(out, getattr(args, "out", "")):
        return
    json.dump(out, sys.stdout, ensure_ascii=False, indent=1)
    print()


def _emit_slim_writes(out, out_dir):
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
    """返事 1 回分の処理の最初に、未処理かつ未ロックの REPLIED 項目を PROCESSING にする writes を出す。"""
    board = load_board(args.board)
    now = args.now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    now_ep = parse_iso_epoch(now)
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


def html_status(args):
    board = load_board(args.board)
    cur_sha = _board_html_sha256()
    if not cur_sha:
        return
    old_rc = board.get("_receipt")
    old_sha = str(old_rc.get("htmlSha256") or "").strip() if isinstance(old_rc, dict) else ""
    if old_sha != cur_sha:
        ver = plugin_version()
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
        cur_ver = plugin_version()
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


def main(argv=None):
    p = argparse.ArgumentParser(prog="yt board")
    sub = p.add_subparsers(dest="cmd", required=True)
    pp = sub.add_parser("pending")
    pp.add_argument("--board", required=True)
    pp.add_argument("--plan", action="store_true", required=True, help="項目ごとのルーティング・session・url・state・choices・detail・ファイルパスを含む JSON マニフェストを出力する")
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
    hb = sub.add_parser("hub", help="窓口のリモートセッション ID を記録する（連絡文の窓口 ID の正本）")
    hb_sub = hb.add_subparsers(dest="hub_cmd", required=True)
    hb_sub.add_parser("set").add_argument("session", help="get_session で確かめた窓口自身の ID（session_...）")
    bf = sub.add_parser("brief", help="作業のセッションへの連絡文を、記録した窓口 ID を埋めて出す")
    bf.add_argument("kind", choices=("dispatch", "forward", "retarget"))
    bf.add_argument("--spec", default="", help="dispatch: {purpose,target,playbook,deliverable,constraints,worktree,notes} の JSON ファイル（- は標準入力）")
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
    ex = sub.add_parser("export", help="手元の正本を <フォルダ>/<collection>/<項目の ID>.json に書き出す（read_db に当たる）")
    ex.add_argument("--store", default="", help="正本の置き場（items/ と archive/ を持つフォルダ）。省くと config.json の boardStore")
    ex.add_argument("--out", required=True)
    ex.add_argument("--collection", choices=("items", "archive"), default="items")
    ap = sub.add_parser("apply", help="writes を検査して手元の正本に書く（write_db と board-guard に当たる）")
    ap.add_argument("--store", default="", help="正本の置き場（items/ と archive/ を持つフォルダ）。省くと config.json の boardStore")
    ap.add_argument("--writes", required=True, help="board writes・mark-sent・receipt・archive が出した writes のファイル（- は標準入力）")
    sv = sub.add_parser("serve", help="手元の正本を、ボードのページで開けるように 127.0.0.1 で配る")
    sv.add_argument("--store", default="", help="正本の置き場（items/ と archive/ を持つフォルダ）。省くと config.json の boardStore")
    sv.add_argument("--port", type=int, default=8787, help="待ち受けるポート（既定 8787。0 は空いている番号）")
    sv.add_argument("--allow-host", action="append", default=[], help="ほかの端末から開く経路でのホスト名（例: mypc.example.net。ポートは書かない）。何度でも書ける")
    a = p.parse_args(argv)
    if a.cmd in ("export", "apply", "serve"):
        a.store = a.store or board_store_dir()
        if not a.store:
            sys.exit(f"board {a.cmd}: 正本の置き場が無い（--store で渡すか、config.json の boardStore に書く）")
    if a.cmd == "serve":
        from yt import board_serve

        board_serve.serve(a)
        return
    if a.cmd in ("export", "apply"):
        from yt import board_store

        (board_store.export if a.cmd == "export" else board_store.apply)(a)
        return
    if a.cmd == "pending":
        pending(a)
        return
    if a.cmd in ("hub", "brief"):
        from yt import board_brief

        (board_brief.main_hub if a.cmd == "hub" else board_brief.main_brief)(a)
        return
    if a.cmd == "archive":
        from yt import board_archive

        board_archive.archive(a)
        return
    {"waiting": waiting, "writes": writes, "mark-sent": mark_sent, "receipt": receipt, "html-status": html_status}[a.cmd](a)


if __name__ == "__main__":
    main()
