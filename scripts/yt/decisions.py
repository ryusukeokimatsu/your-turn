"""Immutable append-only Decision Trace (decisions-YYYY-MM.jsonl)."""
import datetime
import fcntl
import glob
import hashlib
import json
import os
import re
from typing import Any, Dict, List, Optional, Set, Tuple

from yt.config import state_dir
from yt.util import iso_ge, iso_gt, iter_board_docs, parse_iso_utc, save_json_atomic

CURRENT_SCHEMA_VERSION = 2
EXCLUDED_REPLIES = {"already done", "済んだ"}
ISO_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}")


def is_excluded_reply(r: Optional[Dict[str, Any]]) -> bool:
    """振り返り集計対象外のクイック終了返事（Already done / 済んだ）か。"""
    return str((r or {}).get("reply") or "").strip().lower() in EXCLUDED_REPLIES


def compute_ask_version(detail: Any, choices: Optional[List[Any]] = None, ask: Any = "") -> str:
    """質問内容（ask / detail / choices）から決定的な短い版ハッシュ（12桁）を算出する。"""
    a_norm = str(ask or "").replace("\r\n", "\n").replace("\r", "\n").strip()
    d_norm = str(detail or "").replace("\r\n", "\n").replace("\r", "\n").strip()
    c_norm = [str(c) for c in (choices or []) if isinstance(c, str) and c]
    if not a_norm and not d_norm and not c_norm:
        return ""
    payload: Dict[str, Any] = {"detail": d_norm, "choices": c_norm}
    if a_norm:
        payload["ask"] = a_norm
    raw = json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()[:12]


def resolve_recommendation(choices: Any, recommended_choice: Any) -> str:
    """recommendedChoice が choices の 1 つならその値、そうでなければ空文字（おすすめ無し）を返す。"""
    rc_s = str(recommended_choice or "").strip()
    return rc_s if rc_s and rc_s in [c for c in (choices or []) if isinstance(c, str) and c] else ""


def _clean_str(v: Any) -> str:
    if isinstance(v, str):
        return v
    if v is None or isinstance(v, (bool, list, dict)):
        return ""
    return str(v)


def _extract_link_urls(raw_links: Any) -> List[str]:
    if not isinstance(raw_links, list):
        return []
    out: List[str] = []
    for entry in raw_links:
        u = entry.get("url") if isinstance(entry, dict) else entry
        if isinstance(u, str) and u.strip():
            out.append(u.strip())
    return out[:20]


def doc_replies(doc_id: Any, data: Any) -> List[Dict[str, Any]]:
    """1 つのボード項目の返事履歴（replies）と最新の返事（reply / replyNote / repliedAt）を合わせて返す。"""
    doc_id_s = _clean_str(doc_id).strip()
    if not doc_id_s or doc_id_s.startswith("_") or not isinstance(data, dict):
        return []
    history = [h for h in (data.get("replies") or []) if isinstance(h, dict)]
    undone_ats = set()
    undone_ids = set()
    for u in data.get("undoneReplies") or []:
        if isinstance(u, dict):
            u_at = _clean_str(u.get("repliedAt")).strip()
            u_id = _clean_str(u.get("replyId")).strip()
            if u_at:
                undone_ats.add(u_at)
            if u_id:
                undone_ids.add(u_id)
    done_by = _clean_str(data.get("doneBy"))
    handled_at = _clean_str(data.get("handledAt")).strip()
    out: List[Dict[str, Any]] = []
    seen_at = set()
    candidates = [(h, True) for h in history] + [(data, False)]
    for h, in_history in candidates:
        raw_at = h.get("repliedAt")
        if not isinstance(raw_at, str):
            continue
        ra = raw_at.strip()
        if not ISO_DATE_RE.match(ra):
            continue
        reply_id_cand = _clean_str(h.get("replyId")).strip()
        if ra in undone_ats or (reply_id_cand and reply_id_cand in undone_ids):
            continue
        if not in_history and ra in seen_at:
            continue
        reply_s = _clean_str(h.get("reply"))
        note_s = _clean_str(h.get("replyNote"))
        if not (reply_s or note_s):
            continue
        if in_history:
            seen_at.add(ra)
        keep_snapshot = in_history or not history
        detail = _clean_str(h.get("detail")) if keep_snapshot else ""
        choices = [c for c in (h.get("choices") or []) if isinstance(c, str)] if keep_snapshot else []
        state = _clean_str(h.get("state")) if keep_snapshot else ""
        reply_id = _clean_str(h.get("replyId")).strip()
        unmoved_single = (
            not history
            and (_clean_str(data.get("column")) or "you") == "you"
            and (not handled_at or iso_gt(ra, handled_at))
        )
        ask_ver = _clean_str(h.get("askVersion")).strip() if keep_snapshot else ""
        if not ask_ver and (in_history or unmoved_single) and (detail or choices):
            ask_ver = compute_ask_version(detail, choices, _clean_str(data.get("ask")) if not in_history else "")
        cur_item_av = _clean_str(data.get("askVersion")).strip() or compute_ask_version(
            str(data.get("detail") or ""), data.get("choices") or [], str(data.get("ask") or "")
        )
        same_current_ask = unmoved_single or bool(ask_ver and ask_ver == cur_item_av)
        stop_reason = _clean_str(h.get("stopReason")).strip() if keep_snapshot else ""
        if not stop_reason and same_current_ask:
            stop_reason = _clean_str(data.get("stopReason")).strip()
        rc_hint = _clean_str(h.get("recommendedChoice")) if in_history else _clean_str(data.get("recommendedChoice"))
        rec = resolve_recommendation(choices, rc_hint) if (in_history or unmoved_single) else ""
        rec_out: Dict[str, Any] = {
            "id": doc_id_s,
            "repliedAt": ra,
            "reply": reply_s,
            "replyNote": note_s,
            "title": _clean_str(data.get("title")),
            "url": _clean_str(data.get("url")),
            "work": _clean_str(data.get("work")),
            "state": state,
            "doneBy": done_by,
            "detail": detail,
            "choices": choices,
            "recommended": rec,
            "adopted": bool(rec) and reply_s == rec,
        }
        if rc_hint and (in_history or unmoved_single):
            rec_out["recommendedChoice"] = rc_hint
        if reply_id:
            rec_out["replyId"] = reply_id
        if ask_ver:
            rec_out["askVersion"] = ask_ver
        if stop_reason:
            rec_out["stopReason"] = stop_reason
        links_u = _extract_link_urls(h.get("links") if in_history else None) or _extract_link_urls(data.get("links"))
        if links_u:
            rec_out["links"] = links_u
        out.append(rec_out)
    return out


def exported_replies(folder: str) -> List[Dict[str, Any]]:
    """read_db の out_dir で書き出したフォルダのボード項目から返事一覧を抽出する。"""
    out: List[Dict[str, Any]] = []
    for doc_id, data, _ in iter_board_docs(folder):
        out.extend(doc_replies(doc_id, data))
    return out


def _reply_sort_key(r: Dict[str, Any]) -> Tuple[float, str, str]:
    ra = str(r.get("repliedAt") or "")
    dt = parse_iso_utc(ra)
    return (dt.timestamp() if dt is not None else float("inf"), ra, str(r.get("id") or ""))


def coalesce_replies(rows: List[Dict[str, Any]], window_sec: int = 900, reclick_sec: int = 180) -> List[Dict[str, Any]]:
    """同一 id の短時間重複返事（連打・再保存・直後の押し直し）を最新 1 件へ統合する。"""
    if not rows:
        return []
    indexed = list(enumerate(rows))

    def _sort_key(item: Tuple[int, Dict[str, Any]]) -> Tuple[str, float, int]:
        idx, r = item
        dt = parse_iso_utc(str(r.get("repliedAt") or ""))
        return (str(r.get("id") or ""), dt.timestamp() if dt is not None else float(idx), idx)

    indexed.sort(key=_sort_key)
    kept: List[Dict[str, Any]] = []
    for _, r in indexed:
        if not kept:
            kept.append(r)
            continue
        prev = kept[-1]
        if str(prev.get("id") or "") != str(r.get("id") or ""):
            kept.append(r)
            continue
        prev_state = str(prev.get("state") or "").strip()
        cur_state = str(r.get("state") or "").strip()
        same_state = (not prev_state) or (not cur_state) or (prev_state == cur_state)
        prev_av = str(prev.get("askVersion") or "").strip()
        cur_av = str(r.get("askVersion") or "").strip()
        same_ask = (not prev_av) or (not cur_av) or (prev_av == cur_av)
        dt_prev = parse_iso_utc(str(prev.get("repliedAt") or ""))
        dt_cur = parse_iso_utc(str(r.get("repliedAt") or ""))
        if not same_state or not same_ask or dt_prev is None or dt_cur is None:
            kept.append(r)
            continue
        delta = (dt_cur - dt_prev).total_seconds()
        same_reply = str(prev.get("reply") or "").strip() == str(r.get("reply") or "").strip()
        if (same_reply and 0 <= delta <= window_sec) or (0 <= delta <= reclick_sec):
            merged = dict(r)
            for k in (
                "title",
                "url",
                "work",
                "state",
                "detail",
                "choices",
                "links",
                "recommended",
                "recommendedChoice",
                "stopReason",
                "askVersion",
                "replyId",
            ):
                if not merged.get(k) and prev.get(k):
                    merged[k] = prev[k]
            if merged.get("recommended"):
                merged["adopted"] = str(merged.get("reply") or "") == str(merged.get("recommended") or "")
            kept[-1] = merged
        else:
            kept.append(r)
    kept.sort(key=_reply_sort_key)
    return kept


DEFERRED_RE = re.compile(
    r"^(?:やらない|保留|スキップ|見送|後で|あとで|今はやらない|今は残す|今回は見送"
    r"|(?:skip|defer|later|won'?t do|not now|cancel)(?:\s+(?:for now|this|it))?\s*(?:[.,!?:;（(]|$))",
    re.I,
)
SNAPSHOT_LIMIT = 500
NON_BOARD_KINDS = ("agreed", "failed_autonomy", "other_decision")
NON_BOARD_SOURCES = ("chat", "retro")
VALID_STOP_REASON_VALUES = ("irreversible", "external", "policy", "scope", "routine")


def row_kind(row: Dict[str, Any]) -> str:
    k = str(row.get("kind") or "").strip()
    if k in NON_BOARD_KINDS:
        return k
    return "board_reply"


def classify_outcome(row: Dict[str, Any]) -> str:
    reply = str(row.get("reply") or "").strip()
    note = str(row.get("replyNote") or "").strip()
    rec = str(row.get("recommended") or "").strip()
    adopted = bool(row.get("adopted")) or (bool(rec) and reply == rec)
    # 選択肢を選ばずに自由入力欄（replyNote）だけを返した場合は、見送り語なら deferred、それ以外は freeform（相談・結果貼り付け・補足）
    if not reply:
        if note and DEFERRED_RE.match(note):
            return "deferred"
        return "freeform"
    # AI 自身が見送りを推奨しユーザーがそのまま同意した場合は「採用」として扱う
    if rec and adopted:
        return "adopted_modified" if note else "adopted_clean"
    if DEFERRED_RE.match(reply):
        return "deferred"
    if rec:
        return "rejected"
    return "no_recommendation"


def _load_snapshots_unlocked(sdir: str) -> Dict[str, Dict[str, Any]]:
    path = os.path.join(sdir, "item-snapshots.json")
    if not os.path.isfile(path):
        return {}
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def _save_snapshots_unlocked(sdir: str, snaps: Dict[str, Dict[str, Any]]) -> None:
    if len(snaps) > SNAPSHOT_LIMIT:
        ordered = sorted(snaps.items(), key=lambda kv: str((kv[1] or {}).get("capturedAt") or ""))
        snaps = dict(ordered[-SNAPSHOT_LIMIT:])
    path = os.path.join(sdir, "item-snapshots.json")
    save_json_atomic(path, snaps, indent=2, newline=True)


def _capture_board_snapshots(board_dirs: List[str], snaps: Dict[str, Dict[str, Any]], now_iso: str) -> bool:
    changed = False
    for folder in board_dirs:
        if not folder or not os.path.isdir(folder):
            continue
        for doc_id, data, _ in iter_board_docs(folder):
            if not doc_id or doc_id.startswith("_"):
                continue
            col = str(data.get("column") or "you").strip()
            if col != "you":
                continue
            detail = str(data.get("detail") or "")
            choices = [c for c in (data.get("choices") or []) if isinstance(c, str) and c]
            ask_s = str(data.get("ask") or "")
            if not detail and not choices and not ask_s:
                continue
            rec_guess = resolve_recommendation(choices, data.get("recommendedChoice"))
            ask_ver = str(data.get("askVersion") or "").strip() or compute_ask_version(detail, choices, ask_s)
            stop_reason = str(data.get("stopReason") or "").strip()
            raw_links = data.get("links") if isinstance(data.get("links"), list) else []
            snap_links = [
                (e.get("url") if isinstance(e, dict) else e).strip()
                for e in raw_links
                if isinstance((e.get("url") if isinstance(e, dict) else e), str) and (e.get("url") if isinstance(e, dict) else e).strip()
            ][:20]
            prev = snaps.get(doc_id)
            entry: Dict[str, Any] = {
                "state": str(data.get("state") or ""),
                "askVersion": ask_ver,
                "stopReason": stop_reason,
                "choices": choices,
                "links": snap_links,
                "recommended": rec_guess,
                "capturedAt": now_iso,
            }
            if (
                prev is None
                or prev.get("state") != entry["state"]
                or prev.get("askVersion") != entry["askVersion"]
                or prev.get("stopReason") != entry["stopReason"]
                or prev.get("choices") != entry["choices"]
                or prev.get("links") != entry["links"]
                or prev.get("recommended") != entry["recommended"]
            ):
                snaps[doc_id] = entry
                changed = True
    return changed


def _resolve_state_dir(override: Optional[str] = None) -> str:
    if override:
        return os.path.expanduser(override)
    return state_dir()


def _decisions_glob(sdir: str) -> List[str]:
    return sorted(glob.glob(os.path.join(sdir, "decisions-*.jsonl")))


def _existing_keys(sdir: str) -> Set[Tuple[str, str]]:
    keys: Set[Tuple[str, str]] = set()
    for path in _decisions_glob(sdir):
        try:
            with open(path, encoding="utf-8") as f:
                for line in f:
                    if not line.strip():
                        continue
                    try:
                        obj = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(obj, dict):
                        did = str(obj.get("id") or "").strip()
                        rat = str(obj.get("repliedAt") or "").strip()
                        if did and rat:
                            # undone=True の取消レコードも既知キーに残し、古い書き出しからの再追記を防ぐ
                            keys.add((did, rat))
        except OSError:
            continue
    return keys


def _existing_undone_reply_ids(sdir: str) -> Set[Tuple[str, str]]:
    ids: Set[Tuple[str, str]] = set()
    for path in _decisions_glob(sdir):
        try:
            with open(path, encoding="utf-8") as f:
                for line in f:
                    if not line.strip():
                        continue
                    try:
                        obj = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(obj, dict) and obj.get("undone") is True:
                        did = str(obj.get("id") or "").strip()
                        rid = str(obj.get("replyId") or "").strip()
                        if did and rid:
                            ids.add((did, rid))
        except OSError:
            continue
    return ids


def _month_key(replied_at: str) -> str:
    if len(replied_at) >= 7 and ISO_DATE_RE.match(replied_at):
        return replied_at[:7]
    return "unknown"


def _load_existing_map(sdir: str) -> Dict[Tuple[str, str], Dict[str, Any]]:
    by_key: Dict[Tuple[str, str], Dict[str, Any]] = {}
    for path in _decisions_glob(sdir):
        try:
            with open(path, encoding="utf-8") as f:
                for line in f:
                    if not line.strip():
                        continue
                    try:
                        obj = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(obj, dict):
                        continue
                    key = (str(obj.get("id") or "").strip(), str(obj.get("repliedAt") or "").strip())
                    if key[0] and not key[0].startswith("_") and key[1] and ISO_DATE_RE.match(key[1]):
                        if obj.get("undone") is True:
                            by_key.pop(key, None)
                            u_rid = str(obj.get("replyId") or "").strip()
                            if u_rid:
                                for ek in [ek for ek, ev in by_key.items() if ek[0] == key[0] and str(ev.get("replyId") or "").strip() == u_rid]:
                                    by_key.pop(ek, None)
                        else:
                            by_key[key] = _merge_decision_record(by_key.get(key), obj)
        except OSError:
            continue
    return by_key


def _merge_decision_record(prev: Optional[Dict[str, Any]], cur: Dict[str, Any]) -> Dict[str, Any]:
    """同一 (id, repliedAt) の追記レコードを後勝ちかつ欠損補完で統合する。"""
    if prev is None:
        return dict(cur)
    prev_v = int(prev.get("schemaVersion") or 1)
    cur_v = int(cur.get("schemaVersion") or 1)
    if cur_v < prev_v and prev.get("recommendedStatus") in ("resolved", "explicit_none", "absent"):
        base, other = dict(prev), cur
    else:
        base, other = dict(cur), prev
    for k in ("title", "url", "work", "state", "doneBy", "choices", "links", "detail", "reply", "replyNote"):
        if not base.get(k) and other.get(k):
            base[k] = other[k]
    if not base.get("recommended") and other.get("recommended"):
        base["recommended"] = other["recommended"]
        base["adopted"] = str(base.get("reply") or "") == str(base["recommended"])
        base["recommendedStatus"] = "resolved"
    return base


def _collect_undone_targets(
    board_dirs: List[str],
) -> Tuple[Set[Tuple[str, str]], Set[Tuple[str, str]], Dict[Tuple[str, str], str]]:
    undone_ats: Set[Tuple[str, str]] = set()
    undone_ids: Set[Tuple[str, str]] = set()
    undone_entries: Dict[Tuple[str, str], str] = {}
    for folder in board_dirs:
        if not folder or not os.path.isdir(folder):
            continue
        for doc_id, data, _ in iter_board_docs(folder):
            if not doc_id or doc_id.startswith("_"):
                continue
            for u in data.get("undoneReplies") or []:
                if not isinstance(u, dict):
                    continue
                u_at = str(u.get("repliedAt") or "").strip()
                u_id = str(u.get("replyId") or "").strip()
                if u_at:
                    undone_ats.add((doc_id, u_at))
                    if ISO_DATE_RE.match(u_at):
                        prev_uid = undone_entries.get((doc_id, u_at), "")
                        undone_entries[(doc_id, u_at)] = u_id or prev_uid
                if u_id:
                    undone_ids.add((doc_id, u_id))
    return undone_ats, undone_ids, undone_entries


def sync_board_decisions(board_dirs: List[str], out_dir: Optional[str] = None) -> int:
    """Append unseen board decisions (excluding Already done / 済んだ) into decisions-YYYY-MM.jsonl."""
    sdir = _resolve_state_dir(out_dir)
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    undone_ats, undone_ids, undone_entries = _collect_undone_targets(board_dirs)
    collected: Dict[Tuple[str, str], Dict[str, Any]] = {}
    for folder in board_dirs:
        if not folder or not os.path.isdir(folder):
            continue
        for r in exported_replies(folder):
            reply_s = str(r.get("reply") or "").strip()
            if reply_s.lower() in EXCLUDED_REPLIES:
                continue
            key = (str(r.get("id") or "").strip(), str(r.get("repliedAt") or "").strip())
            if not key[0] or not key[1]:
                continue
            r_rid = str(r.get("replyId") or "").strip()
            if key in undone_ats or (r_rid and (key[0], r_rid) in undone_ids):
                continue
            prev_c = collected.get(key)
            if prev_c is None or (not prev_c.get("detail") and r.get("detail")) or (not prev_c.get("recommended") and r.get("recommended")):
                collected[key] = r

    now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    lock_path = os.path.join(sdir, ".decisions.lock")
    appended = 0
    with open(lock_path, "a+", encoding="utf-8") as lock_f:
        fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
        try:
            snaps = _load_snapshots_unlocked(sdir)
            if _capture_board_snapshots(board_dirs, snaps, now_iso):
                _save_snapshots_unlocked(sdir, snaps)
            if not collected and not undone_ats and not undone_ids:
                return 0
            existing_map = _load_existing_map(sdir) if (undone_ats or undone_ids) else {}
            seen = _existing_keys(sdir)
            known_undone_rids = _existing_undone_reply_ids(sdir)
            by_month: Dict[str, List[Dict[str, Any]]] = {}
            if undone_ats or undone_ids:
                for (e_id, e_ra), e_rec in sorted(existing_map.items()):
                    e_rid = str(e_rec.get("replyId") or "").strip()
                    if (e_id, e_ra) in undone_ats or (e_rid and (e_id, e_rid) in undone_ids):
                        tomb: Dict[str, Any] = {"id": e_id, "repliedAt": e_ra, "undone": True, "recordedAt": now_iso}
                        if e_rid:
                            tomb["replyId"] = e_rid
                            known_undone_rids.add((e_id, e_rid))
                        by_month.setdefault(_month_key(e_ra), []).append(tomb)
                        existing_map.pop((e_id, e_ra), None)
                        seen.add((e_id, e_ra))
                for (u_id, u_ra), u_rid in sorted(undone_entries.items()):
                    if (u_id, u_ra) in seen or (u_rid and (u_id, u_rid) in known_undone_rids):
                        continue
                    tomb_new: Dict[str, Any] = {"id": u_id, "repliedAt": u_ra, "undone": True, "recordedAt": now_iso}
                    if u_rid:
                        tomb_new["replyId"] = u_rid
                        known_undone_rids.add((u_id, u_rid))
                    by_month.setdefault(_month_key(u_ra), []).append(tomb_new)
                    seen.add((u_id, u_ra))
            for key, r in sorted(collected.items(), key=lambda kv: (kv[1]["repliedAt"], kv[0][0])):
                r_rid_check = str(r.get("replyId") or "").strip()
                if r_rid_check and (key[0], r_rid_check) in known_undone_rids:
                    continue
                if key in seen:
                    continue
                detail_val = str(r.get("detail") or "")
                choices_val = [c for c in (r.get("choices") or []) if isinstance(c, str) and c]
                reply_val = str(r.get("reply") or "")
                rec_val = str(r.get("recommended") or "")
                adopted_val = bool(rec_val) and reply_val == rec_val
                snap = snaps.get(key[0])
                explicit_sr = str(r.get("stopReason") or "").strip()
                r_av = str(r.get("askVersion") or "").strip()
                links_val = [str(u) for u in r["links"] if isinstance(u, str) and u][:20] if isinstance(r.get("links"), list) else []
                if isinstance(snap, dict):
                    snap_state = str(snap.get("state") or "")
                    r_state = str(r.get("state") or "")
                    snap_av = str(snap.get("askVersion") or "")
                    snap_cap = str(snap.get("capturedAt") or "")
                    state_ok = (not snap_state) or (not r_state) or (snap_state == r_state)
                    both_state_match = bool(snap_state and r_state and snap_state == r_state)
                    exact_ask = bool(snap_av and r_av and snap_av == r_av)
                    fallback_ask_ok = (not snap_av or not r_av) and (
                        both_state_match or not snap_cap or iso_ge(key[1], snap_cap)
                    )
                    if state_ok and (exact_ask or fallback_ask_ok):
                        if not choices_val and isinstance(snap.get("choices"), list):
                            choices_val = [c for c in snap["choices"] if isinstance(c, str) and c]
                        if not rec_val and snap.get("recommended"):
                            rec_val = str(snap["recommended"])
                            adopted_val = bool(rec_val) and reply_val == rec_val
                        if not explicit_sr and snap.get("stopReason"):
                            explicit_sr = str(snap["stopReason"]).strip()
                        if not links_val and isinstance(snap.get("links"), list):
                            links_val = [str(u) for u in snap["links"] if isinstance(u, str) and u][:20]
                rec: Dict[str, Any] = {
                    "schemaVersion": CURRENT_SCHEMA_VERSION,
                    "id": key[0],
                    "repliedAt": key[1],
                    "reply": reply_val,
                    "replyNote": str(r.get("replyNote") or ""),
                    "recommended": rec_val,
                    "adopted": adopted_val,
                    "title": str(r.get("title") or ""),
                    "url": str(r.get("url") or ""),
                    "work": str(r.get("work") or ""),
                    "state": str(r.get("state") or ""),
                    "doneBy": str(r.get("doneBy") or ""),
                    "source": "board",
                    "recordedAt": now_iso,
                }
                if choices_val:
                    rec["choices"] = choices_val
                if links_val:
                    rec["links"] = links_val
                if detail_val:
                    rec["detail"] = detail_val[:4000]
                if str(r.get("replyId") or "").strip():
                    rec["replyId"] = str(r.get("replyId") or "").strip()
                if r_av:
                    rec["askVersion"] = r_av
                rec["outcome"] = classify_outcome(rec)
                rec["stopReason"] = explicit_sr if explicit_sr in VALID_STOP_REASON_VALUES else ""
                seen.add(key)
                by_month.setdefault(_month_key(key[1]), []).append(rec)

            for ym, rows in sorted(by_month.items()):
                path = os.path.join(sdir, f"decisions-{ym}.jsonl")
                with open(path, "a", encoding="utf-8") as f:
                    for rec in rows:
                        f.write(json.dumps(rec, ensure_ascii=False) + "\n")
                        appended += 1
                    f.flush()
                    os.fsync(f.fileno())
                os.chmod(path, 0o600)
        finally:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)
    return appended


def load_decisions(out_dir: Optional[str] = None, coalesce: bool = True, include_non_board: bool = False) -> List[Dict[str, Any]]:
    sdir = _resolve_state_dir(out_dir)
    if not os.path.isdir(sdir):
        return []
    by_key = _load_existing_map(sdir)
    rows: List[Dict[str, Any]] = []
    for r in by_key.values():
        rk = row_kind(r)
        if rk == "board_reply":
            if is_excluded_reply(r):
                continue
            if not (str(r.get("reply") or "").strip() or str(r.get("replyNote") or "").strip()):
                continue
            rows.append(r)
        elif include_non_board:
            rows.append(r)
    rows.sort(key=lambda x: (str(x.get("repliedAt") or ""), str(x.get("id") or "")))
    if coalesce:
        board_part = coalesce_replies([r for r in rows if row_kind(r) == "board_reply"])
        if not include_non_board:
            return board_part
        other_part = [r for r in rows if row_kind(r) != "board_reply"]
        merged = board_part + other_part
        merged.sort(key=lambda x: (str(x.get("repliedAt") or ""), str(x.get("id") or "")))
        return merged
    return rows


def load_non_board_decisions(out_dir: Optional[str] = None) -> List[Dict[str, Any]]:
    sdir = _resolve_state_dir(out_dir)
    if not os.path.isdir(sdir):
        return []
    by_key = _load_existing_map(sdir)
    rows = [r for r in by_key.values() if row_kind(r) != "board_reply"]
    rows.sort(key=lambda x: (str(x.get("repliedAt") or ""), str(x.get("id") or "")))
    return rows


def record_non_board_decision(
    *,
    kind: str,
    title: str,
    item_id: str = "",
    stop_reason: str = "",
    url: str = "",
    source: str = "chat",
    at_iso: str = "",
    out_dir: Optional[str] = None,
) -> Dict[str, Any]:
    """ボード外の判断・合意・自律実行失敗（agreed / failed_autonomy / other_decision）を decisions-YYYY-MM.jsonl に追記する。"""
    k = str(kind or "").strip()
    if k not in NON_BOARD_KINDS:
        raise ValueError(f"--kind は {', '.join(NON_BOARD_KINDS)} のいずれかで指定してください: {k}")
    title_s = str(title or "").strip()
    if not title_s:
        raise ValueError("--title は空にできません")
    src = str(source or "chat").strip()
    if src not in NON_BOARD_SOURCES:
        raise ValueError(f"--source は {', '.join(NON_BOARD_SOURCES)} のいずれかで指定してください: {src}")
    sr = str(stop_reason or "").strip()
    if sr and sr not in VALID_STOP_REASON_VALUES:
        raise ValueError(f"--stop-reason は {', '.join(VALID_STOP_REASON_VALUES)} のいずれかで指定してください: {sr}")
    now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    if at_iso:
        dt = parse_iso_utc(str(at_iso).strip())
        if dt is None:
            raise ValueError(f"--at の日時形式が不正です: {at_iso}")
        replied_at = dt.strftime("%Y-%m-%dT%H:%M:%SZ")
    else:
        replied_at = now_iso
    url_s = str(url or "").strip()
    explicit_id = str(item_id or "").strip()
    did = explicit_id
    if not did:
        day_stamp = replied_at[:10].replace("-", "")
        digest = hashlib.sha256(f"{k}\0{title_s}\0{url_s}\0".encode("utf-8")).hexdigest()[:8]
        did = f"{k}-{day_stamp}-{digest}"

    rec: Dict[str, Any] = {
        "schemaVersion": CURRENT_SCHEMA_VERSION,
        "kind": k,
        "id": did,
        "repliedAt": replied_at,
        "title": title_s,
        "reply": "",
        "replyNote": "",
        "url": url_s,
        "stopReason": sr,
        "source": src,
        "recordedAt": now_iso,
    }

    sdir = _resolve_state_dir(out_dir)
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    lock_path = os.path.join(sdir, ".decisions.lock")
    with open(lock_path, "a+", encoding="utf-8") as lock_f:
        fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
        try:
            seen = _existing_keys(sdir)
            if (did, replied_at) in seen or (not explicit_id and any(ek[0] == did for ek in seen)):
                rec["appended"] = False
                return rec
            path = os.path.join(sdir, f"decisions-{_month_key(replied_at)}.jsonl")
            with open(path, "a", encoding="utf-8") as f:
                f.write(json.dumps(rec, ensure_ascii=False) + "\n")
                f.flush()
                os.fsync(f.fileno())
            os.chmod(path, 0o600)
        finally:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)
    out = dict(rec)
    out["appended"] = True
    return out
