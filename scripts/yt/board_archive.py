"""前日以前に DONE になった項目の退避（yt board archive）。退避の候補の抽出と、archive への set + items からの delete のバッチ生成を行う。"""
import datetime
import json
import os
import re
import sys
from typing import Optional

from yt.board import (
    _best_effort_sync_decisions,
    _check_board_freshness,
    _coalesce_duplicate_new_items,
    _iso_sort_key,
    _valid_no,
    load_board,
)
from yt.board_guard import specific_target_url, validate_write_docs
from yt.util import iso_gt, parse_iso_epoch, parse_tz_arg, read_json_doc

ARCHIVE_FIELDS = (
    "title", "column", "no", "ask", "detail", "choices", "links",
    "reply", "replyNote", "repliedAt", "replyId", "replies", "undoneReplies",
    "state", "stopReason", "recommendedChoice",
    "askVersion", "work", "url", "doneBy", "updatedAt",
)
PERSISTENT_ARCHIVE_FIELDS = ("title", "no", "work", "url")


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
_URL_REPO_NUM_RE = re.compile(r"https?://[^/\s?#]+/([^/\s?#]+)/([^/\s?#]+)/(?:issues?|pulls?|merge_requests)/([1-9][0-9]*)(?:$|[/?#])", re.I)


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
    for m_u2 in _URL_REPO_NUM_RE.finditer(s):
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
        for fn in sorted(os.listdir(base)):
            if not fn.endswith(".json"):
                continue
            path = os.path.join(base, fn)
            doc, err = read_json_doc(path)
            if doc is None:
                sys.exit(f"{path}: 既存の archive 文書を読めない（履歴消失を防ぐため中断）: {err}")
            out[os.path.splitext(fn)[0]] = doc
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
    for k in ("replyId", "state", "stopReason"):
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
    tz = parse_tz_arg(getattr(args, "tz", ""))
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
        upd_ep = parse_iso_epoch(item.get("updatedAt"))
        if upd_ep is None:
            continue
        latest_ep = upd_ep
        for extra_ts in (hnd_s, rep_s):
            ex_ep = parse_iso_epoch(extra_ts)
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
            elif k in PERSISTENT_ARCHIVE_FIELDS and k in old_arc:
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
