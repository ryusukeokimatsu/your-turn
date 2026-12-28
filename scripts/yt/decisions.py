"""Immutable append-only Decision Trace (decisions-YYYY-MM.jsonl) and retro cursor."""
import argparse
import datetime
import fcntl
import glob
import hashlib
import json
import os
import re
import sys
import tempfile
from typing import Any, Dict, List, Optional, Set, Tuple

from yt.config import is_pure_evidence_note, state_dir
from yt.stop_log import summarize_stop_log

CURRENT_SCHEMA_VERSION = 2
EXCLUDED_REPLIES = {"already done", "済んだ"}
ISO_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}")
TZ_OFFSET_RE = re.compile(r"^(?:Z|[+-]\d{2}:\d{2})$")


def is_excluded_reply(r: Optional[Dict[str, Any]]) -> bool:
    """振り返り集計対象外のクイック終了返事（Already done / 済んだ）か。"""
    return str((r or {}).get("reply") or "").strip().lower() in EXCLUDED_REPLIES


def compute_ask_version(
    detail: Any,
    choices: Optional[List[Any]] = None,
    choice_bindings: Optional[Dict[str, Any]] = None,
) -> str:
    """質問内容（detail / choices / choiceBindings）から決定的な短い版ハッシュ（12桁）を算出する。"""
    d_norm = str(detail or "").replace("\r\n", "\n").replace("\r", "\n").strip()
    c_norm = [str(c) for c in (choices or []) if isinstance(c, str) and c]
    cb_norm = choice_bindings if isinstance(choice_bindings, dict) and choice_bindings else None
    if not d_norm and not c_norm and cb_norm is None:
        return ""
    payload: Dict[str, Any] = {"detail": d_norm, "choices": c_norm}
    if cb_norm is not None:
        payload["choiceBindings"] = cb_norm
    raw = json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()[:12]


_CIRCLED_MAP = str.maketrans("①②③④⑤⑥⑦⑧⑨", "123456789")
_CHOICE_KEY_RE = re.compile(
    r"^\s*(?:案\s*|Option\s+|Choice\s+)?([A-Za-z][0-9①-⑨]?|[0-9]|[①-⑨])(?:\s*[:：.)）】、（(\s]|$)",
    re.I,
)
_REC_KEY_RE = re.compile(
    r"^\s*(?:[「『（(])?(?:"
    r"(?:案\s*|Option\s+|Choice\s+)([A-Za-z][0-9①-⑨]?|[0-9]|[①-⑨])(?:\s*[:：.)）】、\s「（(]|に|を|$)"
    r"|([A-Za-z][0-9①-⑨]?|[0-9]|[①-⑨])(?:\s*[:：.)）】、（(]|に|を|案|$)"
    r")",
    re.I,
)
_REC_KEY_SPACE_RE = re.compile(
    r"^\s*(?:[「『（(])?(?:案\s*|[Oo]ption\s+|[Cc]hoice\s+)?([A-Z][0-9①-⑨]?|[0-9]|[①-⑨])\s+(?![a-z])"
)
_REC_KEY_WA_RE = re.compile(r"^\s*([A-Z])\s*は\s*([0-9①-⑨])")
_EXPLICIT_NONE_RE = re.compile(
    r"^\s*[*_`「『（(]*\s*(?:なし|無し|特になし|おすすめなし|推奨なし|none|n/a|no recommendation)(?:[\s（(。、.,:：\-—*`」』）)]|$)",
    re.I,
)
_NEGATIVE_REC_RE = re.compile(
    r"^\s*[*_`「『（(]*(?:なし|無し|見送|やらない|保留|スキップ|none|skip|defer|won'?t)",
    re.I,
)
_PARENS_RE = re.compile(r"[（(][^（）()]*[）)]")
_REASON_SPLIT_RE = re.compile(
    r"(?:[。\n]\s*(?:根拠|理由|背景|注意|補足|Reason|Because|Note)\s*[:：]|(?:\s+(?:根拠|理由)\s*[:：]))",
    re.I,
)


def _norm_choice_key(raw: str) -> str:
    return raw.translate(_CIRCLED_MAP).upper()


def _strip_parens_compact(text: str) -> str:
    prev = None
    cur = text
    while cur != prev:
        prev = cur
        cur = _PARENS_RE.sub("", cur)
    return re.sub(r"\s+", " ", cur).strip()


def extract_recommendation(detail: Any, choices: Any, recommended_choice: str = "") -> Tuple[str, str]:
    """recommendedChoice（上流構造化欄）または detail と choices から (recommended_choice, status) を返す。"""
    valid_choices = [c for c in (choices or []) if isinstance(c, str) and c]
    rc_s = str(recommended_choice or "").strip()
    if rc_s and rc_s in valid_choices:
        return rc_s, "resolved"
    detail_s = detail if isinstance(detail, str) else ""
    if not detail_s.strip():
        return "", "missing_detail"
    lines = detail_s.splitlines()
    found_heading = False
    explicit_none_seen = False
    for idx, line in enumerate(lines):
        m = re.match(
            r"^\s*(?:>\s*)*(?:(?:#{1,6}|[-*+]|\d+[.)])\s+)?[*_]{0,3}(?:おすすめ|推奨|Recommended|Recommendation)[*_]{0,3}\s*(?::|：)(.*)$",
            line,
            re.I,
        )
        rest = ""
        if m:
            rest = m.group(1)
        else:
            mh = re.match(
                r"^\s*(?:>\s*)*(?:(?:#{1,6}|[-*+]|\d+[.)])\s+)?[*_]{0,3}(?:おすすめ|推奨|Recommended|Recommendation)[*_]{0,3}\s*$",
                line,
                re.I,
            )
            if not mh:
                continue
        found_heading = True
        if not rest.strip():
            for nxt in lines[idx + 1 :]:
                s = nxt.strip()
                if not s:
                    continue
                if re.match(r"^#{1,6}\s", s):
                    break
                rest = nxt
                break
        rest_s = rest.strip()
        if not rest_s:
            continue
        if _EXPLICIT_NONE_RE.match(rest_s):
            explicit_none_seen = True
            continue
        if not valid_choices:
            continue
        hits = [(rest.find(c), -len(c), c) for c in valid_choices if c in rest]
        if hits:
            return min(hits)[2], "resolved"
        claim = _REASON_SPLIT_RE.split(rest_s, maxsplit=1)[0].strip()
        claim_first = claim.split("。", 1)[0].strip() or claim
        claim_core = _strip_parens_compact(claim_first)
        if len(claim_core) >= 2:
            exact_core = [c for c in valid_choices if _strip_parens_compact(c) == claim_core]
            if len(exact_core) == 1:
                return exact_core[0], "resolved"
        if len(claim_core) >= 3:
            core_matches = []
            for c in valid_choices:
                cc = _strip_parens_compact(c)
                if len(cc) >= 3 and (cc in claim_core or claim_core in cc):
                    core_matches.append(c)
            if len(core_matches) == 1:
                return core_matches[0], "resolved"
        keyed_choices = []
        for c in valid_choices:
            ck = _CHOICE_KEY_RE.match(c)
            if ck:
                keyed_choices.append((_norm_choice_key(ck.group(1)), c))
        wa_m = _REC_KEY_WA_RE.match(rest_s)
        if wa_m and keyed_choices:
            want_wa = _norm_choice_key(wa_m.group(1) + wa_m.group(2))
            wa_matches = [c for k, c in keyed_choices if k == want_wa]
            if len(wa_matches) == 1:
                return wa_matches[0], "resolved"
        rk = _REC_KEY_RE.match(rest_s)
        if not rk and len(keyed_choices) >= 2:
            rk = _REC_KEY_SPACE_RE.match(rest_s)
        if rk:
            want_key = _norm_choice_key(rk.group(1) or (rk.group(2) if rk.lastindex and rk.lastindex >= 2 else ""))
            key_matches = [c for k, c in keyed_choices if k == want_key]
            if len(key_matches) == 1:
                return key_matches[0], "resolved"
        if len(valid_choices) == 1 and not _NEGATIVE_REC_RE.match(claim):
            return valid_choices[0], "resolved"
    if not found_heading:
        return "", "absent"
    if explicit_none_seen:
        return "", "explicit_none"
    return "", "unmatched"


def recommended(detail: Any, choices: Any) -> str:
    """detail の「おすすめ」（推奨・Recommended・Recommendation）の行が挙げる選択肢を返す。"""
    return extract_recommendation(detail, choices)[0]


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
            and (not handled_at or _ts_gt(ra, handled_at))
        )
        ask_ver = _clean_str(h.get("askVersion")).strip() if keep_snapshot else ""
        if not ask_ver and (in_history or unmoved_single) and (detail or choices):
            ask_ver = compute_ask_version(detail, choices)
        same_current_ask = unmoved_single or bool(
            ask_ver and ask_ver == compute_ask_version(str(data.get("detail") or ""), data.get("choices") or [])
        )
        stop_reason = _clean_str(h.get("stopReason")).strip() if keep_snapshot else ""
        if not stop_reason and same_current_ask:
            stop_reason = _clean_str(data.get("stopReason")).strip()
        domain_val = _clean_str(h.get("domain")).strip() if keep_snapshot else ""
        if not domain_val and same_current_ask:
            domain_val = _clean_str(data.get("domain")).strip()
        rc_hint = _clean_str(h.get("recommendedChoice")) if in_history else _clean_str(data.get("recommendedChoice"))
        if in_history or unmoved_single:
            rec, rec_status = extract_recommendation(detail, choices, recommended_choice=rc_hint)
        else:
            rec, rec_status = "", ("missing_detail" if not detail else "absent")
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
            "recommendedStatus": rec_status,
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
        if domain_val:
            rec_out["domain"] = domain_val
        cb_legacy = h.get("choiceBindings") if keep_snapshot else None
        if not isinstance(cb_legacy, dict) and same_current_ask:
            cb_legacy = data.get("choiceBindings")
        if isinstance(cb_legacy, dict) and cb_legacy:
            rec_out["choiceBindings"] = cb_legacy
        links_u = _extract_link_urls(h.get("links") if in_history else None) or _extract_link_urls(data.get("links"))
        if links_u:
            rec_out["links"] = links_u
        out.append(rec_out)
    return out


def exported_replies(folder: str) -> List[Dict[str, Any]]:
    """read_db の out_dir で書き出したフォルダのボード項目から返事一覧を抽出する。"""
    paths = sorted(glob.glob(os.path.join(folder, "**", "*.json"), recursive=True))
    out: List[Dict[str, Any]] = []
    for path in paths:
        doc_id = os.path.splitext(os.path.basename(path))[0]
        if doc_id.startswith("_"):
            continue
        try:
            with open(path, encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError):
            continue
        if not isinstance(data, dict):
            continue
        inner = data.get("data") if isinstance(data.get("data"), dict) else data
        out.extend(doc_replies(doc_id, inner))
    return out


def _reply_sort_key(r: Dict[str, Any]) -> Tuple[float, str, str]:
    ra = str(r.get("repliedAt") or "")
    dt = _parse_iso_utc(ra)
    return (dt.timestamp() if dt is not None else float("inf"), ra, str(r.get("id") or ""))


def coalesce_replies(rows: List[Dict[str, Any]], window_sec: int = 900, reclick_sec: int = 180) -> List[Dict[str, Any]]:
    """同一 id の短時間重複返事（連打・再保存・直後の押し直し）を最新 1 件へ統合する。"""
    if not rows:
        return []
    indexed = list(enumerate(rows))

    def _sort_key(item: Tuple[int, Dict[str, Any]]) -> Tuple[str, float, int]:
        idx, r = item
        dt = _parse_iso_utc(str(r.get("repliedAt") or ""))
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
        dt_prev = _parse_iso_utc(str(prev.get("repliedAt") or ""))
        dt_cur = _parse_iso_utc(str(r.get("repliedAt") or ""))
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
                "recommendedStatus",
                "stopReason",
                "domain",
                "askVersion",
                "replyId",
            ):
                if not merged.get(k) and prev.get(k):
                    merged[k] = prev[k]
            if "stopReasonExplicit" not in merged and isinstance(prev.get("stopReasonExplicit"), bool):
                merged["stopReasonExplicit"] = prev["stopReasonExplicit"]
            if merged.get("recommended"):
                merged["adopted"] = str(merged.get("reply") or "") == str(merged.get("recommended") or "")
            kept[-1] = merged
        else:
            kept.append(r)
    kept.sort(key=_reply_sort_key)
    return kept


def since_match(replied_at: str, since: str, tz_str: str = "") -> bool:
    if not since:
        return True
    s = since.strip()
    tz = (tz_str or "").strip()
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", s) and tz and tz not in ("Z", "+00:00", "-00:00"):
        q_since = f"{s}T00:00:00{tz}"
    else:
        q_since = s
    dt = _parse_iso_utc(replied_at)
    since_dt = _parse_iso_utc(q_since)
    if dt is not None and since_dt is not None:
        return dt >= since_dt
    return replied_at[:10] >= s
DEFERRED_RE = re.compile(
    r"^(?:やらない|保留|スキップ|見送|後で|あとで|今はやらない|今は残す|今回は見送"
    r"|(?:skip|defer|later|won'?t do|not now|cancel)(?:\s+(?:for now|this|it))?\s*(?:[.,!?:;（(]|$))",
    re.I,
)
CHOICE_PREFIX_RE = re.compile(r"^(?:案\s*[A-Za-z0-9]|[A-Za-z]\s*[:：]|Option\s+[A-Za-z0-9]|[①-⑨]|\d+[.)]\s)")
IRREVERSIBLE_RE = re.compile(r"マージ|merge|force.?push|強制.?push|デプロイ|deploy|リリース|release|削除|delete|destroy", re.I)
EXTERNAL_RE = re.compile(r"投稿|送信|返信|コメント|共有|通知|slack|gmail|email|post|send|reply|comment", re.I)
POLICY_RE = re.compile(r"方針|設計|案|比較|優先|残す|外す|ルール|仕組み|整理|policy|design|architecture|option", re.I)
SNAPSHOT_LIMIT = 500
NON_BOARD_KINDS = ("agreed", "failed_autonomy", "other_decision")
NON_BOARD_SOURCES = ("chat", "retro")
KNOWN_DOMAINS = ("pr_merge", "pr_review", "external_post", "issue_triage", "design_policy", "release_deploy", "other")
VALID_STOP_REASON_VALUES = ("irreversible", "external", "policy", "scope", "routine")
STOP_LOG_SIGNAL_RE = re.compile(r"^stop-log:([A-Za-z0-9._:-]+)$")


def row_kind(row: Dict[str, Any]) -> str:
    k = str(row.get("kind") or "").strip()
    if k in NON_BOARD_KINDS:
        return k
    return "board_reply"


def _extract_bound_ops(row: Dict[str, Any]) -> List[Tuple[str, str]]:
    """過去レコードに残る choiceBindings から構造化された (action, kind) の一覧を取り出す。"""
    cb = row.get("choiceBindings")
    if not isinstance(cb, dict) or not cb:
        return []
    reply_s = str(row.get("reply") or "").strip()
    entries = [cb[reply_s]] if (reply_s and reply_s in cb) else list(cb.values())
    ops: List[Tuple[str, str]] = []
    for raw in entries:
        seq = raw if isinstance(raw, list) else ([raw] if isinstance(raw, dict) else [])
        for el in seq:
            if not isinstance(el, dict) or el.get("__delete__") is True:
                continue
            act = str(el.get("action") or "").strip()
            kind = str(el.get("kind") or ("post" if act == "external_post" else "")).strip()
            if act:
                ops.append((act, kind))
    return ops


def classify_domain(row: Dict[str, Any]) -> str:
    existing = str(row.get("domain") or "").strip()
    if existing in KNOWN_DOMAINS:
        return existing
    did = str(row.get("id") or "").lower()
    bound_ops = _extract_bound_ops(row)
    if bound_ops:
        acts = {a for a, _ in bound_ops}
        if "merge" in acts:
            return "pr_merge"
        if "external_post" in acts:
            kinds = {k for a, k in bound_ops if a == "external_post"}
            if did.startswith("pr-") and kinds & {"approve", "request_changes"}:
                return "pr_review"
            return "external_post"
        if "config_edit" in acts:
            return "design_policy"
    reply_or_rec = f"{row.get('reply') or ''} {row.get('recommended') or ''}"
    text = f"{row.get('title') or ''} {reply_or_rec}"
    url_s = str(row.get("url") or "").strip().lower()
    if did.startswith(("release-", "deploy-")) or "/releases/" in url_s or (not did.startswith("pr-") and re.search(r"デプロイ|deploy", text, re.I)):
        return "release_deploy"
    if re.search(r"マージ|merge", reply_or_rec, re.I):
        return "pr_merge"
    if did.startswith("pr-") or any(seg in url_s for seg in ("/pull/", "/pulls/", "/merge_requests/")):
        return "pr_merge" if re.search(r"マージ|merge", text, re.I) else "pr_review"
    if did.startswith(("slack-", "chatwork-", "discord-", "teams-")) or ".slack.com/" in url_s or "chatwork.com/" in url_s:
        return "external_post"
    if did.startswith("issue-") or any(seg in url_s for seg in ("/issues/", "/issue/", "/browse/")):
        return "issue_triage"
    if did.startswith(("chat-", "proposal-", "note-", "measure-")):
        return "design_policy"
    if re.search(r"投稿|送信|slack|gmail|メール", text, re.I):
        return "external_post"
    if re.search(r"(?<![A-Za-z0-9_])issue(?![A-Za-z0-9_])|起票|トリアージ", text, re.I):
        return "issue_triage"
    if re.search(r"(?<![A-Za-z0-9_])pr(?![A-Za-z0-9_])|pull\s*request|レビュー", text, re.I):
        return "pr_review"
    if re.search(r"方針|設計|アーキテクチャ|スキーマ|規約", text, re.I):
        return "design_policy"
    return "other"


_ENV_WORD_RE = re.compile(
    r"(?:(?<![A-Za-z0-9_])(?:prod|production|staging|stg)(?![A-Za-z0-9_])|本番|商用)",
    re.I,
)
_MUTATE_ACTION_RE = re.compile(
    r"(?:(?<![A-Za-z0-9_])(?:deploy|apply|push|release|migrate|migration|destroy|delete|drop|truncate|rollback|merge)(?![A-Za-z0-9_])"
    r"|デプロイ|反映|適用|削除|マイグレーション|ロールバック|マージ)",
    re.I,
)


def classify_stop_reason(row: Dict[str, Any]) -> str:
    existing = str(row.get("stopReason") or "").strip()
    # "routine" は後続の安全下限ガードで上位分類へ昇格できるよう短絡しない
    if existing in ("irreversible", "external", "policy", "scope"):
        return existing
    bound_ops = _extract_bound_ops(row)
    if bound_ops:
        acts = {a for a, _ in bound_ops}
        if acts & {"merge", "force_push", "deploy"}:
            return "irreversible"
        if "external_post" in acts:
            return "external"
        if "config_edit" in acts:
            return "policy"
    did = str(row.get("id") or "").lower()
    dom_raw = str(row.get("domain") or "").strip()
    action_text = f"{row.get('reply') or ''} {row.get('recommended') or ''}"
    text = f"{row.get('title') or ''} {action_text}"
    if dom_raw in ("pr_merge", "release_deploy") or IRREVERSIBLE_RE.search(text):
        return "irreversible"
    if _ENV_WORD_RE.search(action_text) and _MUTATE_ACTION_RE.search(action_text):
        return "irreversible"
    if dom_raw == "external_post" or did.startswith(("slack-", "chatwork-", "discord-", "teams-")) or EXTERNAL_RE.search(text):
        return "external"
    if dom_raw == "design_policy" or did.startswith(("chat-", "proposal-", "note-", "measure-")) or POLICY_RE.search(text):
        return "policy"
    return "routine"


def classify_outcome(row: Dict[str, Any]) -> str:
    reply = str(row.get("reply") or "").strip()
    raw_note = str(row.get("replyNote") or "").strip()
    note = "" if (raw_note and is_pure_evidence_note(raw_note)) else raw_note
    rec = str(row.get("recommended") or "").strip()
    adopted = bool(row.get("adopted")) or (bool(rec) and reply == rec)
    choices = row.get("choices") if isinstance(row.get("choices"), list) else []
    rec_status = str(row.get("recommendedStatus") or "").strip()
    # 選択肢を選ばずに自由入力欄（replyNote）だけを返した場合は、見送り語なら deferred、それ以外は freeform（相談・結果貼り付け・補足）
    if not reply:
        if raw_note and DEFERRED_RE.match(raw_note):
            return "deferred"
        return "freeform"
    # AI 自身が見送りを推奨しユーザーがそのまま同意した場合は「採用」として扱う（証跡 URL のみの replyNote は無修正採用として扱う）
    if rec and adopted:
        return "adopted_modified" if note else "adopted_clean"
    if DEFERRED_RE.match(reply):
        return "deferred"
    if rec:
        return "rejected"
    if rec_status in ("explicit_none", "absent", "no_recommendation"):
        return "no_recommendation"
    if reply or choices:
        return "unresolved_choice"
    return "freeform"


def classify_recommended_status(row: Dict[str, Any]) -> str:
    rec = str(row.get("recommended") or "").strip()
    if rec:
        return "resolved"
    existing = str(row.get("recommendedStatus") or "").strip()
    if existing in ("explicit_none", "absent", "unmatched", "missing_detail", "no_recommendation"):
        return existing
    outcome = classify_outcome(row)
    if outcome == "unresolved_choice":
        return "unmatched"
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
    fd, tmp = tempfile.mkstemp(prefix=".item-snapshots.", suffix=".tmp", dir=sdir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(snaps, f, ensure_ascii=False, indent=2)
            f.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def _capture_board_snapshots(board_dirs: List[str], snaps: Dict[str, Dict[str, Any]], now_iso: str) -> bool:
    changed = False
    for folder in board_dirs:
        if not folder or not os.path.isdir(folder):
            continue
        for path in sorted(glob.glob(os.path.join(folder, "**", "*.json"), recursive=True)):
            doc_id = os.path.splitext(os.path.basename(path))[0]
            if not doc_id or doc_id.startswith("_"):
                continue
            try:
                with open(path, encoding="utf-8") as f:
                    raw = json.load(f)
            except (OSError, ValueError):
                continue
            if not isinstance(raw, dict):
                continue
            data = raw.get("data") if isinstance(raw.get("data"), dict) else raw
            col = str(data.get("column") or "you").strip()
            if col != "you":
                continue
            detail = str(data.get("detail") or "")
            choices = [c for c in (data.get("choices") or []) if isinstance(c, str) and c]
            if not detail and not choices:
                continue
            rc_val = str(data.get("recommendedChoice") or "").strip()
            rec_guess = extract_recommendation(detail, choices, recommended_choice=rc_val)[0] if (detail or rc_val) and choices else ""
            ask_ver = str(data.get("askVersion") or "").strip() or compute_ask_version(detail, choices)
            stop_reason = str(data.get("stopReason") or "").strip()
            domain_snap = str(data.get("domain") or "").strip()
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
                "domain": domain_snap,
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
                or prev.get("domain") != entry.get("domain")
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


def _parse_iso_utc(raw: str) -> Optional[datetime.datetime]:
    s = (raw or "").strip()
    if not s:
        return None
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", s):
        s = s + "T00:00:00+00:00"
    elif s.endswith(("Z", "z")):
        s = s[:-1] + "+00:00"
    s = re.sub(r"\.(\d+)", lambda m: "." + (m.group(1)[:6]).ljust(6, "0"), s, count=1)
    try:
        dt = datetime.datetime.fromisoformat(s)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.timezone.utc)
        return dt.astimezone(datetime.timezone.utc)
    except (ValueError, OverflowError):
        return None


def _ts_gt(a: str, b: str) -> bool:
    da, db = _parse_iso_utc(a), _parse_iso_utc(b)
    if da is not None and db is not None:
        return da > db
    return a > b


def _ts_ge(a: str, b: str) -> bool:
    da, db = _parse_iso_utc(a), _parse_iso_utc(b)
    if da is not None and db is not None:
        return da >= db
    return a >= b


def _ts_max(a: str, b: str) -> str:
    if not a:
        return b
    if not b:
        return a
    da, db = _parse_iso_utc(a), _parse_iso_utc(b)
    if da is not None and db is not None:
        return a if da >= db else b
    if da is not None:
        return a
    if db is not None:
        return b
    return a if a >= b else b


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
        for path in sorted(glob.glob(os.path.join(folder, "**", "*.json"), recursive=True)):
            doc_id = os.path.splitext(os.path.basename(path))[0]
            if not doc_id or doc_id.startswith("_"):
                continue
            try:
                with open(path, encoding="utf-8") as f:
                    raw = json.load(f)
            except (OSError, ValueError):
                continue
            if not isinstance(raw, dict):
                continue
            data = raw.get("data") if isinstance(raw.get("data"), dict) else raw
            if not isinstance(data, dict):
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


def sync_board_decisions(board_dirs: List[str], out_dir: Optional[str] = None, reconcile: bool = False) -> int:
    """Append unseen board decisions (excluding Already done / 済んだ) into decisions-YYYY-MM.jsonl.
    reconcile=True のときは既存の未解決・旧スキーマレコードに対して再解決結果を append-only で追記する。
    """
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
            need_full_map = reconcile or bool(undone_ats or undone_ids)
            existing_map = _load_existing_map(sdir) if need_full_map else {}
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
                is_existing = key in seen
                if is_existing and (not reconcile or key not in existing_map):
                    continue
                detail_val = str(r.get("detail") or "")
                choices_val = [c for c in (r.get("choices") or []) if isinstance(c, str) and c]
                reply_val = str(r.get("reply") or "")
                rec_val = str(r.get("recommended") or "")
                rec_status = str(r.get("recommendedStatus") or "").strip()
                rc_hint = str(r.get("recommendedChoice") or "").strip()
                if (detail_val or rc_hint) and (not rec_val or not rec_status):
                    rec_val, rec_status = extract_recommendation(detail_val, choices_val, recommended_choice=rc_hint)
                adopted_val = bool(rec_val) and reply_val == rec_val
                snap = snaps.get(key[0])
                explicit_sr = str(r.get("stopReason") or "").strip()
                explicit_dom = str(r.get("domain") or "").strip()
                cb_val = r.get("choiceBindings") if isinstance(r.get("choiceBindings"), dict) else None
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
                        both_state_match or not snap_cap or _ts_ge(key[1], snap_cap)
                    )
                    if state_ok and (exact_ask or fallback_ask_ok):
                        if not choices_val and isinstance(snap.get("choices"), list):
                            choices_val = [c for c in snap["choices"] if isinstance(c, str) and c]
                        if not rec_val and snap.get("recommended"):
                            rec_val = str(snap["recommended"])
                            rec_status = "resolved"
                            adopted_val = bool(rec_val) and reply_val == rec_val
                        if not explicit_sr and snap.get("stopReason"):
                            explicit_sr = str(snap["stopReason"]).strip()
                        if not explicit_dom and snap.get("domain"):
                            explicit_dom = str(snap["domain"]).strip()
                        if not cb_val and isinstance(snap.get("choiceBindings"), dict):
                            cb_val = snap["choiceBindings"]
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
                    "source": "board_reconcile" if is_existing else "board",
                    "recordedAt": now_iso,
                }
                if choices_val:
                    rec["choices"] = choices_val
                if links_val:
                    rec["links"] = links_val
                if detail_val:
                    rec["detail"] = detail_val[:4000]
                if rec_status:
                    rec["recommendedStatus"] = rec_status
                if str(r.get("replyId") or "").strip():
                    rec["replyId"] = str(r.get("replyId") or "").strip()
                if r_av:
                    rec["askVersion"] = r_av
                if explicit_dom in KNOWN_DOMAINS:
                    rec["domain"] = explicit_dom
                rec["outcome"] = classify_outcome(rec)
                cls_probe = dict(rec, choiceBindings=cb_val) if cb_val else rec
                rec["domain"] = classify_domain(cls_probe)
                # stopReason は上流明示値と下流下限ガードの強い方を採用し、上流明示時のみ stopReasonExplicit=True を記録する
                sr_rank = {"": 0, "routine": 1, "scope": 2, "policy": 2, "external": 3, "irreversible": 4}
                inferred_sr = classify_stop_reason(cls_probe)
                if explicit_sr in VALID_STOP_REASON_VALUES:
                    final_sr = inferred_sr if sr_rank[inferred_sr] > sr_rank[explicit_sr] else explicit_sr
                    rec["stopReason"] = final_sr
                    rec["stopReasonExplicit"] = True
                    if final_sr != explicit_sr:
                        rec["requestedStopReason"] = explicit_sr
                else:
                    rec["stopReason"] = "" if inferred_sr == "routine" else inferred_sr
                rec["recommendedStatus"] = classify_recommended_status(rec)
                if is_existing:
                    prev_rec = existing_map.get(key) or {}
                    prev_ver = int(prev_rec.get("schemaVersion") or 1)
                    prev_out = classify_outcome(prev_rec)
                    # すでに v2 で同じ結果なら追記しない（冪等性）
                    if prev_ver >= CURRENT_SCHEMA_VERSION and prev_out == rec["outcome"] and prev_rec.get("recommended") == rec["recommended"]:
                        continue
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


# path-guard は廃止したフック。過去の停止ログを台帳で数えられるよう名前だけ残す
BUILTIN_STOP_LOG_HOOKS = ("board-guard", "path-guard", "stop-check")


def _normalize_stop_log_hook(hk_name: str) -> str:
    s = (hk_name or "").strip()
    if s in BUILTIN_STOP_LOG_HOOKS:
        return f"your-turn:{s}"
    return s


def load_retro_state(out_dir: Optional[str] = None) -> Dict[str, Any]:
    sdir = _resolve_state_dir(out_dir)
    path = os.path.join(sdir, "retro-state.json")
    if not os.path.isfile(path):
        return {}
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def _load_retro_state_strict(sdir: str) -> Dict[str, Any]:
    path = os.path.join(sdir, "retro-state.json")
    if not os.path.lexists(path):
        return {}
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError) as e:
        raise RuntimeError(f"retro-state.json を読み込めないため更新を中止しました: {path} ({e})") from e
    if not isinstance(data, dict):
        raise RuntimeError(f"retro-state.json が JSON オブジェクトではないため更新を中止しました: {path}")
    return data


def _merge_retro_state_fields(
    cur: Dict[str, Any],
    last_retro_at: str = "",
    summarized_keys: Optional[List[str]] = None,
    last_run_at: Optional[str] = None,
    measured_items: Optional[Dict[str, str]] = None,
) -> Dict[str, Any]:
    updated = dict(cur)
    existing_cursor = str(updated.get("last_retro_at") or "").strip()
    if last_retro_at:
        updated["last_retro_at"] = _ts_max(existing_cursor, last_retro_at)
    if last_run_at:
        existing_run = str(updated.get("last_run_at") or "").strip()
        updated["last_run_at"] = _ts_max(existing_run, last_run_at)
    if summarized_keys is not None:
        merged_keys = {str(k) for k in (updated.get("summarized_keys") or []) if isinstance(k, str) and k}
        merged_keys.update(str(k) for k in summarized_keys if str(k))
        updated["summarized_keys"] = sorted(merged_keys)
    if measured_items:
        merged_mi = {
            str(k).strip(): str(v).strip()
            for k, v in (updated.get("measuredItems") or {}).items()
            if str(k).strip() and str(v).strip()
        } if isinstance(updated.get("measuredItems"), dict) else {}
        for mk, mv in measured_items.items():
            ks, vs = str(mk).strip(), str(mv).strip()
            if ks and vs:
                merged_mi[ks] = _ts_max(merged_mi.get(ks, ""), vs)
        updated["measuredItems"] = merged_mi
    return updated


def _write_retro_state_unlocked(sdir: str, data: Dict[str, Any]) -> None:
    path = os.path.join(sdir, "retro-state.json")
    fd, tmp = tempfile.mkstemp(prefix=".retro-state.", suffix=".tmp", dir=sdir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
            f.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def save_retro_state(
    last_retro_at: str,
    summarized_keys: Optional[List[str]] = None,
    out_dir: Optional[str] = None,
    last_run_at: Optional[str] = None,
    measured_items: Optional[Dict[str, str]] = None,
) -> None:
    sdir = _resolve_state_dir(out_dir)
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    lock_path = os.path.join(sdir, ".decisions.lock")
    with open(lock_path, "a+", encoding="utf-8") as lock_f:
        fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
        try:
            cur = _load_retro_state_strict(sdir)
            updated = _merge_retro_state_fields(
                cur,
                last_retro_at=last_retro_at,
                summarized_keys=summarized_keys,
                last_run_at=last_run_at,
                measured_items=measured_items,
            )
            _write_retro_state_unlocked(sdir, updated)
        finally:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)


def _decision_key(row: Dict[str, Any]) -> str:
    return f"{row.get('id') or ''}\0{row.get('repliedAt') or ''}"


def _select_unsummarized(
    all_rows: List[Dict[str, Any]],
    state: Dict[str, Any],
) -> Tuple[List[Dict[str, Any]], str]:
    existing_keys = {str(k) for k in (state.get("summarized_keys") or []) if isinstance(k, str)}
    has_summarized_keys = "summarized_keys" in state and isinstance(state.get("summarized_keys"), list)
    cursor = str(state.get("last_retro_at") or "").strip()
    if has_summarized_keys:
        rows = [r for r in all_rows if _decision_key(r) not in existing_keys]
        label = f"前回以降（未集計・前回末尾 {cursor}）" if cursor else "前回以降（未集計）"
    else:
        rows = [
            r for r in all_rows
            if not cursor or _ts_gt(str(r.get("repliedAt") or ""), cursor)
        ]
        label = f"{cursor} より後" if cursor else "全期間"
    return rows, label


def record_non_board_decision(
    *,
    kind: str,
    title: str,
    item_id: str = "",
    domain: str = "",
    stop_reason: str = "",
    url: str = "",
    note: str = "",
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
    dom = str(domain or "").strip()
    if dom and dom not in KNOWN_DOMAINS:
        raise ValueError(f"--domain は {', '.join(KNOWN_DOMAINS)} のいずれかで指定してください: {dom}")
    sr = str(stop_reason or "").strip()
    if sr and sr not in VALID_STOP_REASON_VALUES:
        raise ValueError(f"--stop-reason は {', '.join(VALID_STOP_REASON_VALUES)} のいずれかで指定してください: {sr}")
    now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    if at_iso:
        dt = _parse_iso_utc(str(at_iso).strip())
        if dt is None:
            raise ValueError(f"--at の日時形式が不正です: {at_iso}")
        replied_at = dt.strftime("%Y-%m-%dT%H:%M:%SZ")
    else:
        replied_at = now_iso
    note_s = str(note or "").strip()
    url_s = str(url or "").strip()
    explicit_id = str(item_id or "").strip()
    probe_pre: Dict[str, Any] = {
        "id": explicit_id,
        "title": title_s,
        "url": url_s,
        "replyNote": note_s,
        "domain": dom,
        "stopReason": sr,
    }
    final_dom = dom if dom else classify_domain(probe_pre)
    did = explicit_id
    if not did:
        day_stamp = replied_at[:10].replace("-", "")
        digest = hashlib.sha256(f"{k}\0{final_dom}\0{title_s}\0{url_s}\0{note_s}".encode("utf-8")).hexdigest()[:8]
        did = f"{k}-{day_stamp}-{digest}"

    probe: Dict[str, Any] = {
        "id": did,
        "title": title_s,
        "url": url_s,
        "replyNote": note_s,
        "domain": final_dom,
        "stopReason": sr,
    }
    final_sr = sr if sr else classify_stop_reason(probe)
    rec: Dict[str, Any] = {
        "schemaVersion": CURRENT_SCHEMA_VERSION,
        "kind": k,
        "id": did,
        "repliedAt": replied_at,
        "title": title_s,
        "reply": "",
        "replyNote": note_s,
        "url": url_s,
        "domain": final_dom,
        "stopReason": final_sr,
        "source": src,
        "recordedAt": now_iso,
    }
    if sr:
        rec["stopReasonExplicit"] = True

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


def main_record(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt retro record")
    p.add_argument("--kind", required=True, choices=NON_BOARD_KINDS, help="記録種別 (agreed / failed_autonomy / other_decision)")
    p.add_argument("--title", required=True, help="合意・失敗・判断の短い要約")
    p.add_argument("--id", default="", help="任意の識別子（省略時は時刻と内容から自動生成）")
    p.add_argument("--domain", default="", help=f"対象領域 ({', '.join(KNOWN_DOMAINS)})")
    p.add_argument("--stop-reason", default="", help=f"停止理由 ({', '.join(VALID_STOP_REASON_VALUES)})")
    p.add_argument("--url", default="", help="関連する PR / Issue / チャットの URL")
    p.add_argument("--note", default="", help="背景・原因・還元先候補の補足")
    p.add_argument("--source", default="chat", choices=NON_BOARD_SOURCES, help="記録経路 (chat / retro)")
    p.add_argument("--at", default="", help="発生日時（YYYY-MM-DD または ISO8601。省略時は現在 UTC）")
    p.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")
    args = p.parse_args(argv)
    try:
        res = record_non_board_decision(
            kind=args.kind,
            title=args.title,
            item_id=args.id,
            domain=args.domain,
            stop_reason=args.stop_reason,
            url=args.url,
            note=args.note,
            source=args.source,
            at_iso=args.at,
            out_dir=args.state_dir or None,
        )
    except ValueError as e:
        print(str(e), file=sys.stderr)
        return 2
    print(json.dumps(res, ensure_ascii=False))
    return 0


def _summarize_non_board(nb_rows: List[Dict[str, Any]]) -> Dict[str, Any]:
    counts = {k: 0 for k in NON_BOARD_KINDS}
    items: List[Dict[str, Any]] = []
    for r in nb_rows:
        k = row_kind(r)
        if k in counts:
            counts[k] += 1
        items.append(
            {
                "id": str(r.get("id") or ""),
                "kind": k,
                "repliedAt": str(r.get("repliedAt") or ""),
                "domain": classify_domain(r),
                "stopReason": classify_stop_reason(r),
                "title": str(r.get("title") or ""),
                "note": str(r.get("replyNote") or ""),
                "url": str(r.get("url") or ""),
                "source": str(r.get("source") or ""),
            }
        )
    return {
        "total": len(nb_rows),
        "agreed": counts["agreed"],
        "failedAutonomy": counts["failed_autonomy"],
        "otherDecision": counts["other_decision"],
        "items": items,
    }


def build_insights(
    rows: List[Dict[str, Any]],
    non_board_rows: Optional[List[Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """判断履歴から、振り返りで読む記録（修正して採用・別案・補足メモ付きの返事と、ボード外の記録）の一覧を作る。"""
    reading: List[Dict[str, Any]] = []
    unresolved = 0
    for r in rows:
        out = classify_outcome(r)
        if out == "unresolved_choice":
            unresolved += 1
        raw_note = str(r.get("replyNote") or "").strip()
        note = "" if (raw_note and is_pure_evidence_note(raw_note)) else raw_note
        if out in ("adopted_modified", "rejected") or note:
            reading.append(
                {
                    "id": str(r.get("id") or ""),
                    "repliedAt": str(r.get("repliedAt") or ""),
                    "domain": classify_domain(r),
                    "stopReason": classify_stop_reason(r),
                    "outcome": out,
                    "recommended": str(r.get("recommended") or ""),
                    "reply": str(r.get("reply") or ""),
                    "replyNote": note,
                }
            )
    return {
        "total": len(rows),
        "unresolvedChoice": unresolved,
        "steeringExamples": reading,
        "nonBoard": _summarize_non_board(list(non_board_rows or [])),
    }


def _emit_json_out(target: str, payload: Dict[str, Any]) -> None:
    dumped = json.dumps(payload, ensure_ascii=False, indent=2) + "\n"
    if target == "-":
        sys.stdout.write(dumped)
    else:
        out_p = os.path.abspath(os.path.expanduser(target))
        os.makedirs(os.path.dirname(out_p) or ".", exist_ok=True)
        with open(out_p, "w", encoding="utf-8") as f:
            f.write(dumped)


def _clip(text: Any, limit: int) -> str:
    one = " ".join(str(text or "").split())
    return one if len(one) <= limit else one[: limit - 1] + "…"


def main_insights(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt retro insights")
    p.add_argument("--since", default="", help="この日時以降の判断を対象にする（YYYY-MM-DD または ISO8601）")
    p.add_argument("--since-cursor", action="store_true", help="前回振り返り（retro-state.json）以降の未読の判断だけを対象にする")
    p.add_argument("--tz", default="+00:00", help="--since が YYYY-MM-DD のときの日付境界時差（例: +09:00、既定 +00:00）")
    p.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")
    p.add_argument("--board", action="append", default=[], help="先に判断履歴へ同期するボード書き出しディレクトリ（複数指定可）")
    p.add_argument("--reconcile", action="store_true", help="--board 同期時に未解決・旧スキーマレコードを再解決追記する（非破壊）")
    p.add_argument("--update-cursor", action="store_true", help="対象期間の履歴を振り返り済みとして retro-state.json に記録する")
    p.add_argument("--measured-item", action="append", default=[], help="個別計測完了を retro-state.json に記録するボード項目 ID（複数指定可）")
    p.add_argument("--now", default=None, help="基準日時の上書き（YYYY-MM-DD または ISO8601）")
    p.add_argument("--json", dest="json_out", nargs="?", const="-", default="", help="JSON を出力する（引数省略または - で標準出力、パス指定でファイル出力）")
    args = p.parse_args(argv)

    sdir = _resolve_state_dir(args.state_dir or None)
    synced_count: Optional[int] = None
    if args.board:
        board_dirs = [os.path.expanduser(str(b)) for b in args.board]
        for bdir in board_dirs:
            if not bdir or not os.path.isdir(bdir):
                print(f"--board のディレクトリが存在しません: {bdir}", file=sys.stderr)
                return 2
        synced_count = sync_board_decisions(board_dirs, out_dir=sdir, reconcile=bool(args.reconcile))

    if args.since and args.since_cursor:
        print("--since と --since-cursor は同時に指定できません", file=sys.stderr)
        return 2
    since = (args.since or "").strip()
    if since:
        if re.fullmatch(r"\d{4}-\d{2}-\d{2}", since):
            try:
                datetime.date.fromisoformat(since)
            except ValueError:
                print(f"--since は実在する YYYY-MM-DD（または ISO8601）で指定してください: {since}", file=sys.stderr)
                return 2
        elif not ISO_DATE_RE.match(since) or _parse_iso_utc(since) is None:
            print(f"--since は実在する YYYY-MM-DD（または ISO8601）で指定してください: {since}", file=sys.stderr)
            return 2
    if args.now is not None:
        now_dt = _parse_iso_utc(args.now) if str(args.now).strip() else None
        if now_dt is None:
            print(f"--now の形式が不正です: {args.now}", file=sys.stderr)
            return 2
    else:
        now_dt = datetime.datetime.now(datetime.timezone.utc)
    tz_ins = (args.tz or "+00:00").strip()
    if tz_ins and not re.fullmatch(r"(?:Z|[+-]\d{2}:\d{2})", tz_ins):
        print("--tz は +09:00 または Z の形で指定してください", file=sys.stderr)
        return 2

    all_rows = load_decisions(sdir)
    all_nb_rows = load_non_board_decisions(sdir)
    as_of_rows = all_rows
    nb_as_of = all_nb_rows
    if args.now is not None:
        now_iso = now_dt.strftime("%Y-%m-%dT%H:%M:%SZ")
        as_of_rows = [
            r for r in all_rows
            if not str(r.get("repliedAt") or "") or not _ts_gt(str(r.get("repliedAt") or ""), now_iso)
        ]
        nb_as_of = [
            r for r in all_nb_rows
            if not str(r.get("repliedAt") or "") or not _ts_gt(str(r.get("repliedAt") or ""), now_iso)
        ]

    state = load_retro_state(out_dir=sdir)
    if since:
        if re.fullmatch(r"\d{4}-\d{2}-\d{2}", since):
            since_tz = "Z" if tz_ins in ("", "Z", "+00:00", "-00:00") else tz_ins
            since_cmp = f"{since}T00:00:00{since_tz}"
        else:
            since_cmp = since
        rows = [r for r in as_of_rows if _ts_ge(str(r.get("repliedAt") or ""), since_cmp)]
        nb_rows = [r for r in nb_as_of if _ts_ge(str(r.get("repliedAt") or ""), since_cmp)]
        window_label = f"{since} 以降"
    elif args.since_cursor:
        rows, window_label = _select_unsummarized(as_of_rows, state)
        nb_rows, _ = _select_unsummarized(nb_as_of, state)
    else:
        rows = as_of_rows
        nb_rows = nb_as_of
        window_label = "全期間"

    res = build_insights(rows, non_board_rows=nb_rows)
    res["window"] = window_label
    if synced_count is not None:
        res["synced"] = synced_count
        res["reconcile"] = bool(args.reconcile)
    raw_watches = state.get("watches") if isinstance(state.get("watches"), list) else []
    res["watches"] = evaluate_watches(raw_watches, now_dt=now_dt if args.now is not None else None)

    if args.json_out and args.json_out != "-":
        try:
            _emit_json_out(args.json_out, res)
        except OSError as e:
            print(str(e), file=sys.stderr)
            return 1

    measured_ids = [str(x).strip() for x in (args.measured_item or []) if str(x).strip()]
    if args.update_cursor or measured_ids:
        run_now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        mi_map = {mid: run_now for mid in measured_ids} if measured_ids else None
        try:
            if args.update_cursor:
                existing_keys = {str(k) for k in (state.get("summarized_keys") or []) if isinstance(k, str)}
                has_summarized_keys = "summarized_keys" in state and isinstance(state.get("summarized_keys"), list)
                cursor = str(state.get("last_retro_at") or "").strip()
                merged_keys = set(existing_keys)
                if cursor and not has_summarized_keys:
                    for r in list(all_rows) + list(all_nb_rows):
                        if not _ts_gt(str(r.get("repliedAt") or ""), cursor):
                            merged_keys.add(_decision_key(r))
                merged_keys.update(_decision_key(r) for r in rows)
                merged_keys.update(_decision_key(r) for r in nb_rows)
                new_cursor = cursor
                for r in list(rows) + list(nb_rows):
                    new_cursor = _ts_max(new_cursor, str(r.get("repliedAt") or ""))
                save_retro_state(
                    new_cursor,
                    summarized_keys=sorted(merged_keys),
                    out_dir=sdir,
                    last_run_at=run_now,
                    measured_items=mi_map,
                )
            else:
                save_retro_state("", out_dir=sdir, measured_items=mi_map)
        except RuntimeError as e:
            print(str(e), file=sys.stderr)
            return 1

    if args.json_out == "-":
        _emit_json_out("-", res)
    elif not args.json_out:
        reading = res["steeringExamples"]
        nb = res["nonBoard"]
        lines = [f"# 振り返りで読む記録（期間: {window_label} / ボードの返事: {res['total']} 件）", ""]
        if res["unresolvedChoice"]:
            lines.append(
                f"⚠️ 推奨と照合できなかった返事が {res['unresolvedChoice']} 件あります（選択肢形式なのに `recommended` を解決できず、下の一覧に入っていません）。出題スナップショットまたは表記照合を確認してください。"
            )
            lines.append("")
        lines.append(f"## 1. 修正して採用・別案・補足メモ付きの返事（{len(reading)} 件）")
        if reading:
            for ex in reading:
                note_s = f" / メモ `{_clip(ex['replyNote'], 160)}`" if ex["replyNote"] else ""
                lines.append(
                    f"- {ex['id']} ({ex['repliedAt'][:10]}, `{ex['domain']} × {ex['stopReason']}`, `{ex['outcome']}`): "
                    f"おすすめ `{_clip(ex['recommended'], 60)}` → 返事 `{_clip(ex['reply'], 60)}`{note_s}"
                )
        else:
            lines.append("- （該当なし）")
        lines.append("")
        lines.append(
            f"## 2. ボード外の記録（{nb['total']} 件: 合意 `agreed` {nb['agreed']} 件 / 自律実行の失敗 `failed_autonomy` {nb['failedAutonomy']} 件 / その他の判断 `other_decision` {nb['otherDecision']} 件）"
        )
        if nb["items"]:
            for it in nb["items"]:
                note_s = f" / メモ `{_clip(it['note'], 160)}`" if it["note"] else ""
                lines.append(
                    f"- {it['id']} ({it['repliedAt'][:10]}, `{it['kind']}`, `{it['domain']}`): {_clip(it['title'], 80)}{note_s}"
                )
        else:
            lines.append("- （該当なし）")
        ws = res.get("watches") or []
        if ws:
            lines.append("")
            lines.append(f"## 3. ガードレール・文書ルールの台帳（active: {len(ws)} 件）")
            for w in ws:
                since_disp = str(w.get("since") or "")[:10]
                sig = str(w.get("signal") or "manual")
                tgt = f" / 置き場 `{w['target']}`" if w.get("target") else ""
                if not sig.startswith("stop-log:"):
                    lines.append(
                        f"- ⏳ `{w['id']}`（{w['label']} / {since_disp} 以降{tgt}）: 手動点検対象（機械計測 `unknown` — 振り返り時に要否を確認）"
                    )
                    continue
                hk_name = str(w.get("hook") or sig.split(":", 1)[1])
                if w.get("evaluation") == "unknown":
                    lines.append(
                        f"- ⏳ `{w['id']}`（{w['label']} / {since_disp} 以降 / `{hk_name}`{tgt}）: 停止ログ未生成・読取不可（機械計測 `unknown` — 廃止候補には入れません）"
                    )
                    continue
                fire_n = int(w.get("fireCount") or 0)
                if fire_n == 0:
                    lines.append(
                        f"- ⚪ `{w['id']}`（{w['label']} / {since_disp} 以降 / `{hk_name}`{tgt}）: 発火 0 件 → 不要化・廃止候補の点検対象"
                    )
                else:
                    lines.append(
                        f"- 🛡️ `{w['id']}`（{w['label']} / {since_disp} 以降 / `{hk_name}`{tgt}）: 発火 {fire_n} 件（稼働中・高頻度なら上流設計への押し下げも検討）"
                    )
        print("\n".join(lines))
    return 0


WATCH_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")


def _parse_watch_domains(domain_raw: str) -> Set[str]:
    return {d.strip() for d in str(domain_raw or "").split(",") if d.strip()}


def _normalize_watch_since(raw: str) -> str:
    s = str(raw or "").strip()
    if not s:
        return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", s):
        try:
            datetime.date.fromisoformat(s)
        except ValueError:
            return ""
        return f"{s}T00:00:00Z"
    dt = _parse_iso_utc(s)
    if dt is None:
        return ""
    return dt.strftime("%Y-%m-%dT%H:%M:%SZ")


def _watch_signal(w: Dict[str, Any]) -> str:
    """台帳項目の signal を返す。stop-log:<hook> 以外（v8.0.0 で廃止した signal=watch の残りを含む）は manual として扱う。"""
    sig = str(w.get("signal") or "").strip()
    return sig if STOP_LOG_SIGNAL_RE.fullmatch(sig) else "manual"


def evaluate_watches(
    watches: List[Dict[str, Any]],
    now_dt: Optional[datetime.datetime] = None,
    stop_log_path: str = "",
) -> List[Dict[str, Any]]:
    """active な台帳項目を返す。stop-log:<hook> はフックの発火件数を数え、それ以外は機械計測なし（unknown）とする。"""
    now_iso = now_dt.strftime("%Y-%m-%dT%H:%M:%SZ") if now_dt is not None else ""
    results: List[Dict[str, Any]] = []
    for w in watches:
        if not isinstance(w, dict) or str(w.get("status") or "active") != "active":
            continue
        wid = str(w.get("id") or "").strip()
        sig = _watch_signal(w)
        since_s = str(w.get("since") or "").strip()
        if not wid or not since_s:
            continue
        base = {
            "id": wid,
            "label": str(w.get("label") or wid),
            "target": str(w.get("target") or "").strip(),
            "since": since_s,
            "domain": str(w.get("domain") or ""),
        }
        m_sl = STOP_LOG_SIGNAL_RE.fullmatch(sig)
        if not m_sl:
            results.append({**base, "signal": "manual", "evaluation": "unknown"})
            continue
        from yt.stop_log import stop_log_available

        hk_name = m_sl.group(1)
        if not stop_log_available(stop_log_path):
            results.append({**base, "signal": sig, "hook": hk_name, "evaluation": "unknown"})
            continue
        sl_counts = summarize_stop_log(since_iso=since_s, log_path=stop_log_path, until_iso=now_iso)
        canon_hk = _normalize_stop_log_hook(hk_name)
        fire_n = int(sl_counts.get(canon_hk, 0))
        if canon_hk != hk_name:
            fire_n += int(sl_counts.get(hk_name, 0))
        results.append({**base, "signal": sig, "hook": canon_hk, "fireCount": fire_n, "zeroFire": fire_n == 0})
    return results


def main_watch(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt retro watch")
    sub = p.add_subparsers(dest="watch_cmd", required=True)

    p_add = sub.add_parser("add", help="追加したガードレール・文書ルールを台帳に登録する")
    p_add.add_argument("--id", required=True, help="監視 ID（英数字と ._- のみ）")
    p_add.add_argument("--label", required=True, help="対象ルールの短い説明")
    p_add.add_argument("--signal", default="manual", help="観測信号: manual（既定: 機械計測なし・振り返りで要否を確認）/ stop-log:<hook>（フックの発火件数）")
    p_add.add_argument("--target", default="", help="ガードレールの置き場パスや URL（見直し・廃止提案の参照先）")
    p_add.add_argument("--since", default="", help="ルール導入日時（YYYY-MM-DD または ISO8601。省略時は現在 UTC）")
    p_add.add_argument("--domain", default="", help="対象 domain（カンマ区切り可）")
    p_add.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")

    p_list = sub.add_parser("list", help="台帳の一覧を表示する")
    p_list.add_argument("--all", action="store_true", help="closed 済みも含めて表示する")
    p_list.add_argument("--json", action="store_true", help="JSON 形式で出力する")
    p_list.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")

    p_close = sub.add_parser("close", help="機械化完了または撤去した項目を閉じる")
    p_close.add_argument("id", help="閉じる監視 ID")
    p_close.add_argument("--reason", default="", help="終了理由（機械化先 PR・フック名・撤去理由など）")
    p_close.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")

    args = p.parse_args(argv)
    sdir = _resolve_state_dir(args.state_dir or None)

    if args.watch_cmd == "list":
        state = load_retro_state(out_dir=sdir)
        watches = state.get("watches") if isinstance(state.get("watches"), list) else []
        shown = [w for w in watches if isinstance(w, dict) and (args.all or str(w.get("status") or "active") == "active")]
        if args.json:
            listed = [
                {**{k: v for k, v in w.items() if k not in ("match", "seedId")}, "signal": _watch_signal(w)}
                for w in shown
            ]
            print(json.dumps(listed, ensure_ascii=False, indent=2))
            return 0
        if not shown:
            print("登録済みの監視ルールはありません")
            return 0
        for w in shown:
            st = str(w.get("status") or "active")
            sig_s = _watch_signal(w)
            sig_part = f" signal={sig_s}" if sig_s != "manual" else ""
            tgt_part = f" target={w['target']}" if w.get("target") else ""
            dom = f" domain={w['domain']}" if w.get("domain") else ""
            rsn = f" reason={w['closedReason']}" if w.get("closedReason") else ""
            print(f"- [{st}] {w.get('id')}: {w.get('label')} (since={w.get('since')}{sig_part}{tgt_part}{dom}{rsn})")
        return 0

    if args.watch_cmd == "add":
        wid = str(args.id).strip()
        if not WATCH_ID_RE.fullmatch(wid):
            print(f"--id は英数字先頭・英数字と ._- のみ 64 文字以内で指定してください: {wid}", file=sys.stderr)
            return 2
        if not str(args.label or "").strip():
            print("--label は空にできません", file=sys.stderr)
            return 2
        sig = str(args.signal or "manual").strip()
        if sig == "watch":
            print(
                "--signal watch（判断履歴への正規表現の監視）は v8.0.0 で廃止しました。manual か stop-log:<hook> を指定してください",
                file=sys.stderr,
            )
            return 2
        if sig != "manual" and not STOP_LOG_SIGNAL_RE.fullmatch(sig):
            print(
                f"--signal は manual / stop-log:<hook> のいずれかで指定してください: {sig}",
                file=sys.stderr,
            )
            return 2
        if sig.startswith("stop-log:"):
            sig = "stop-log:" + _normalize_stop_log_hook(sig[len("stop-log:"):])
        since_iso = _normalize_watch_since(args.since)
        if not since_iso:
            print(f"--since の形式が不正です: {args.since}", file=sys.stderr)
            return 2
        domains = _parse_watch_domains(args.domain)
        unknown_domains = sorted(domains - set(KNOWN_DOMAINS))
        if unknown_domains:
            print(
                f"--domain に未知の値が含まれています: {', '.join(unknown_domains)}（有効値: {', '.join(KNOWN_DOMAINS)}）",
                file=sys.stderr,
            )
            return 2

        entry = {
            "id": wid,
            "label": str(args.label).strip(),
            "signal": sig,
            "target": str(args.target or "").strip(),
            "since": since_iso,
            "domain": ",".join(sorted(domains)),
            "status": "active",
            "closedAt": "",
            "closedReason": "",
        }
        os.makedirs(sdir, mode=0o700, exist_ok=True)
        lock_path = os.path.join(sdir, ".decisions.lock")
        with open(lock_path, "a+", encoding="utf-8") as lock_f:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
            try:
                try:
                    cur = _load_retro_state_strict(sdir)
                except RuntimeError as e:
                    print(str(e), file=sys.stderr)
                    return 1
                watches = list(cur.get("watches") or []) if isinstance(cur.get("watches"), list) else []
                if any(isinstance(w, dict) and str(w.get("id") or "") == wid for w in watches):
                    print(f"同じ id の監視ルールが既に存在します（別 ID を指定してください）: {wid}", file=sys.stderr)
                    return 2
                watches.append(entry)
                cur["watches"] = watches
                _write_retro_state_unlocked(sdir, cur)
            finally:
                fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)
        print(json.dumps(entry, ensure_ascii=False))
        return 0

    if args.watch_cmd == "close":
        wid = str(args.id).strip()
        now_s = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        os.makedirs(sdir, mode=0o700, exist_ok=True)
        lock_path = os.path.join(sdir, ".decisions.lock")
        with open(lock_path, "a+", encoding="utf-8") as lock_f:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
            try:
                try:
                    cur = _load_retro_state_strict(sdir)
                except RuntimeError as e:
                    print(str(e), file=sys.stderr)
                    return 1
                watches = list(cur.get("watches") or []) if isinstance(cur.get("watches"), list) else []
                found_w = None
                for w in watches:
                    if isinstance(w, dict) and str(w.get("id") or "") == wid:
                        if str(w.get("status") or "active") == "closed":
                            print(f"監視ルールは既に closed です: {wid}", file=sys.stderr)
                            return 2
                        w["status"] = "closed"
                        w["closedAt"] = now_s
                        w["closedReason"] = str(args.reason or "").strip()
                        found_w = w
                        break
                if found_w is None:
                    print(f"監視ルールが見つかりません: {wid}", file=sys.stderr)
                    return 2
                cur["watches"] = watches
                _write_retro_state_unlocked(sdir, cur)
            finally:
                fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)
        print(json.dumps(found_w, ensure_ascii=False))
        return 0
    return 2
