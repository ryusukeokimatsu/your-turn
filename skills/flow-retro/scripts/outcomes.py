#!/usr/bin/env python3
"""返事履歴・reversals 判定・較正ダイジェストから、期間別の「判断の仕事の成果表」を JSON と Markdown で出力する。

使い方:
  outcomes.py --replies <replies.jsonl> [--stats <reversals.json>] [--messages <messages.jsonl>]
              [--digest <calibration-digest.json>] [--period YYYY-MM-DD..YYYY-MM-DD ...]
              [--by period|month|week] [--human-reversed-id <id> ...]
              [--batch-gap-minutes 30] [--out <decision-outcomes.json>] [--markdown <decision-outcomes.md>]
  outcomes.py --read <decision-outcomes.json>

生の返事本文・補足・個別リポジトリ名や案件 ID は出力 JSON / Markdown に含めず（containsRawReplies: false）、
振り返りの置き場に保存して評価報告などの成果提示にそのまま使える形にする。
"""

import argparse
import calendar
import datetime
import json
import os
import re
import sys
from typing import Dict, List, Optional, Set, Tuple
from urllib.parse import urlparse

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

from calibration import atomic_write_text, fmt_rev, sanitize_bucket  # noqa: E402
from reversals import classify_category, load_jsonl, parse_iso_date, parse_iso_dt  # noqa: E402

CATEGORY_ORDER = ("merge", "review", "post", "issue", "note", "other")
POLICY_PREFERENCE_CATEGORIES = ("issue", "note")
IRREVERSIBLE_EXTERNAL_CATEGORIES = ("merge", "review", "post")
SYSTEM_ROOT_SYMLINKS = {"/tmp", "/var", "/etc"}

GITHUB_REPO_URL_RE = re.compile(
    r"https?://(?:www\.)?github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?(?=[/?#]|$)",
    re.I,
)
GITLAB_REPO_URL_RE = re.compile(
    r"https?://(?:www\.)?gitlab\.com/([A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)+?)(?:\.git)?(?:/-/|[?#]|$)",
    re.I,
)
GH_WORK_REF_RE = re.compile(r"^([A-Za-z0-9][A-Za-z0-9_.-]*(?:/[A-Za-z0-9_.-]+)+)#\d+$")
ISSUE_ID_KEY_RE = re.compile(r"^issue-([A-Z][A-Z0-9]*)-\d+$")
WORK_ISSUE_KEY_RE = re.compile(r"^([A-Za-z][A-Za-z0-9]*)-\d+$")
BARE_NUM_REF_RE = re.compile(r"^#?\d+$")
LINEAR_ISSUE_URL_RE = re.compile(r"linear\.app/[^/\s?#]+/issue/([A-Z][A-Z0-9]*)-\d+", re.I)
LINEAR_PROJ_URL_RE = re.compile(r"linear\.app/[^/\s?#]+/project/([^/\s?#]+)", re.I)
JIRA_BROWSE_URL_RE = re.compile(r"atlassian\.net/browse/([A-Z][A-Z0-9]*)-\d+", re.I)
PR_ID_FALLBACK_RE = re.compile(r"^pr-(.+)-\d+$")
RESERVED_REPO_OWNERS = {"orgs", "organizations", "settings", "notifications", "pulls", "issues", "explore", "topics"}

# 読み取り専用の「今どうなってる？」「整理して」、旧窓口の素の「窓口を引き継いで」、引用・否定・作業指示文は除外する。
COLLECT_TRIGGER_RE = re.compile(
    r"^\s*(?:"
    r"さあ[、,\s]*(?:やるぞ|やろう)"
    r"|今日やること(?:を?教えて)?"
    r"|(?:ボードを\s*)?更新して"
    r"|窓口を引き継いで\s+\S+"
    r"|let['\u2019]?s\s+start"
    r"|what['\u2019]?s\s+on\s+for\s+today"
    r"|update(?:\s+(?:the\s+)?board)?"
    r")\s*[。！!？?.]*\s*$",
    re.I,
)
QUOTED_OR_NEGATED_RE = re.compile(r"(?:[「『`\"]|更新せず|更新しない|しないで|なくてよい|不要)")


def validate_safe_path(raw_path: str, must_exist_file: bool = False, forbid_dir: bool = True) -> Optional[str]:
    exp = os.path.expanduser(raw_path)
    abs_p = os.path.abspath(exp)
    if os.path.islink(exp) or os.path.islink(abs_p):
        return f"シンボリックリンクは指定できません: {raw_path}"
    cur = abs_p
    while cur not in ("/", ""):
        if os.path.islink(cur) and cur not in SYSTEM_ROOT_SYMLINKS:
            return f"経路にシンボリックリンクが含まれています: {cur}"
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
    if forbid_dir and os.path.isdir(abs_p):
        return f"ディレクトリは指定できません: {raw_path}"
    if must_exist_file and not os.path.isfile(abs_p):
        return f"ファイルが見つかりません: {raw_path}"
    return None


def parse_period_arg(spec: str) -> Optional[Tuple[datetime.date, datetime.date, str]]:
    m = re.fullmatch(r"(\d{4}-\d{2}-\d{2})\.\.(\d{4}-\d{2}-\d{2})", (spec or "").strip())
    if not m:
        return None
    d_start = parse_iso_date(m.group(1))
    d_end = parse_iso_date(m.group(2))
    if d_start is None or d_end is None or d_start > d_end:
        return None
    return d_start, d_end, f"{d_start.isoformat()}..{d_end.isoformat()}"


def deduplicate_replies(raw_replies: List[Dict[str, object]]) -> List[Dict[str, object]]:
    """複数回書き出した replies.jsonl を結合した場合でも同一 (id, repliedAt) を二重計上しない。"""
    merged: Dict[Tuple[str, str], Dict[str, object]] = {}
    for r in raw_replies:
        rid = str(r.get("id") or "").strip()
        ra = str(r.get("repliedAt") or "").strip()
        if not rid or not ra or parse_iso_dt(ra) is None:
            continue
        key = (rid, ra)
        cur = merged.get(key)
        if cur is None:
            merged[key] = dict(r)
            continue
        if not cur.get("recommended") and r.get("recommended"):
            for k in ("detail", "choices", "state", "recommended", "adopted"):
                if r.get(k) or k == "adopted":
                    cur[k] = r[k]
        for k in ("title", "url", "work", "state", "doneBy", "detail", "choices", "reply", "replyNote"):
            if not cur.get(k) and r.get(k):
                cur[k] = r[k]
    return sorted(merged.values(), key=lambda x: (str(x.get("repliedAt") or ""), str(x.get("id") or "")))


def primary_source_system(r: Dict[str, object]) -> str:
    rid = str(r.get("id") or "").strip()
    url = str(r.get("url") or "").strip().lower()
    work = str(r.get("work") or "").strip()

    if rid.startswith("slack-") or "slack.com" in url:
        return "slack"
    if rid.startswith("chatwork-") or "chatwork.com" in url:
        return "chatwork"
    if rid.startswith("note-"):
        return "notes"
    if rid.startswith(("cal-", "calendar-", "event-")) or "calendar.google.com" in url or "outlook." in url:
        return "calendar"
    if rid.startswith("pr-"):
        return "gitlab" if "gitlab.com" in url else "github"
    if "github.com" in url or GH_WORK_REF_RE.match(work):
        return "github"
    if "gitlab.com" in url:
        return "gitlab"
    if "atlassian.net" in url:
        return "jira"
    if "notion.so" in url or "notion.site" in url:
        return "notion"
    if "linear.app" in url or ISSUE_ID_KEY_RE.match(rid) or WORK_ISSUE_KEY_RE.match(work):
        return "linear"
    if rid.startswith("issue-"):
        return "issues"
    if url.startswith(("http://", "https://")):
        host = (urlparse(url).hostname or "").lower()
        if host:
            return host
    return "chat"


def extract_repositories(r: Dict[str, object]) -> Set[str]:
    repos: Set[str] = set()
    url = str(r.get("url") or "").strip()
    work = str(r.get("work") or "").strip()
    rid = str(r.get("id") or "").strip()

    for text in (url, work):
        for m in GITHUB_REPO_URL_RE.finditer(text):
            owner, repo = m.group(1).lower(), m.group(2).lower()
            if owner not in RESERVED_REPO_OWNERS:
                repos.add(f"{owner}/{repo}")
        for gm in GITLAB_REPO_URL_RE.finditer(text):
            slug = gm.group(1).lower().strip("/")
            first_seg = slug.split("/", 1)[0]
            if first_seg and first_seg not in RESERVED_REPO_OWNERS:
                repos.add(slug)
    wm = GH_WORK_REF_RE.match(work)
    if wm:
        repos.add(wm.group(1).lower())
    if not repos:
        pm = PR_ID_FALLBACK_RE.match(rid)
        if pm:
            repos.add(f"pr-id:{pm.group(1).lower()}")
    return repos


def extract_projects(r: Dict[str, object]) -> Set[str]:
    """タイトル等の自由記述は SHA-256 等の誤検知を防ぐため走査せず、構造化欄（id・work・url）のみを見る。"""
    projs: Set[str] = set()
    rid = str(r.get("id") or "").strip()
    work = str(r.get("work") or "").strip()
    url = str(r.get("url") or "").strip()

    im = ISSUE_ID_KEY_RE.match(rid)
    if im:
        projs.add(im.group(1).upper())
    wm = WORK_ISSUE_KEY_RE.match(work)
    if wm:
        projs.add(wm.group(1).upper())
    for rx in (LINEAR_ISSUE_URL_RE, JIRA_BROWSE_URL_RE):
        um = rx.search(url)
        if um:
            projs.add(um.group(1).upper())
    pm = LINEAR_PROJ_URL_RE.search(url)
    if pm:
        projs.add(f"linear-project:{pm.group(1).lower()}")
    if (
        work
        and not wm
        and not BARE_NUM_REF_RE.match(work)
        and not GH_WORK_REF_RE.match(work)
        and not work.startswith(("http://", "https://"))
    ):
        projs.add(work)
    return projs


def count_collect_rounds(messages: List[Dict[str, object]], d_start: datetime.date, d_end: datetime.date) -> int:
    seen: Set[Tuple[str, str]] = set()
    for m in messages:
        sess = str(m.get("session") or "")
        if "subagents" in sess:
            continue
        raw_t = str(m.get("time") or "").strip()
        dt = parse_iso_dt(raw_t)
        if dt is None or not (d_start <= dt.date() <= d_end):
            continue
        text = str(m.get("text") or "").strip()
        if not text or len(text) > 120 or QUOTED_OR_NEGATED_RE.search(text):
            continue
        if COLLECT_TRIGGER_RE.match(text):
            seen.add((raw_t, text))
    return len(seen)


def count_reply_batches(period_replies: List[Dict[str, object]], gap_minutes: int) -> int:
    dts = sorted(dt for dt in (parse_iso_dt(str(r.get("repliedAt") or "")) for r in period_replies) if dt is not None)
    if not dts:
        return 0
    batches = 1
    gap = datetime.timedelta(minutes=gap_minutes)
    prev = dts[0]
    for cur in dts[1:]:
        if cur - prev > gap:
            batches += 1
        prev = cur
    return batches


def compute_difficult_summary(by_cat: Dict[str, Dict[str, object]]) -> Dict[str, object]:
    pol = sum(int((by_cat.get(c) or {}).get("totalReplies") or 0) for c in POLICY_PREFERENCE_CATEGORIES)
    irr = sum(int((by_cat.get(c) or {}).get("totalReplies") or 0) for c in IRREVERSIBLE_EXTERNAL_CATEGORIES)
    return {
        "total": pol + irr,
        "policyPreference": pol,
        "irreversibleExternal": irr,
        "policyPreferenceCategories": list(POLICY_PREFERENCE_CATEGORIES),
        "irreversibleExternalCategories": list(IRREVERSIBLE_EXTERNAL_CATEGORIES),
        "classificationBasis": "mechanical_by_category",
    }


def build_period_from_digest_only(dg_entry: Dict[str, object], recorded_at: str) -> Dict[str, object]:
    raw_by_cat = dg_entry.get("byCategory") if isinstance(dg_entry.get("byCategory"), dict) else {}
    by_cat: Dict[str, Dict[str, object]] = {}
    for c in list(CATEGORY_ORDER) + sorted(str(k) for k in raw_by_cat if str(k) not in CATEGORY_ORDER):  # type: ignore[union-attr]
        st = raw_by_cat.get(c)  # type: ignore[union-attr]
        if isinstance(st, dict):
            by_cat[c] = sanitize_bucket(st)
    ov = sanitize_bucket(dg_entry.get("overall") or {})  # type: ignore[arg-type]
    return {
        "period": str(dg_entry.get("period") or ""),
        "recordedAt": str(dg_entry.get("recordedAt") or recorded_at),
        "windowDays": int(dg_entry.get("windowDays") or 7),
        "overall": ov,
        "byCategory": by_cat,
        "difficultDecisions": compute_difficult_summary(by_cat),
        "contexts": dg_entry.get("contexts") if isinstance(dg_entry.get("contexts"), dict) else None,
        "batchScale": dg_entry.get("batchScale") if isinstance(dg_entry.get("batchScale"), dict) else None,
    }


def preserve_verified_from_reference(
    rebuilt: Dict[str, object],
    ref_entry: Optional[Dict[str, object]],
    recorded_at: str,
) -> Dict[str, object]:
    """--stats 未指定の再実行・過去期間補完時に、検証済みの既存ダイジェスト／成果表の撤回率を unknown で潰さない。"""
    if not isinstance(ref_entry, dict):
        return rebuilt
    rebuilt_ov = rebuilt.get("overall") if isinstance(rebuilt.get("overall"), dict) else {}
    if rebuilt_ov.get("reversalVerified") is True:
        return rebuilt
    ref_ov = ref_entry.get("overall") if isinstance(ref_entry.get("overall"), dict) else {}
    if ref_ov.get("reversalVerified") is not True:
        return rebuilt
    ref_total = int(ref_ov.get("totalReplies") or 0)
    cur_total = int(rebuilt_ov.get("totalReplies") or 0)
    if ref_total != cur_total:
        return rebuilt
    preserved = build_period_from_digest_only(ref_entry, recorded_at)
    preserved["contexts"] = rebuilt.get("contexts")
    preserved["batchScale"] = rebuilt.get("batchScale")
    preserved["recordedAt"] = rebuilt.get("recordedAt") or recorded_at
    return preserved


def build_period_from_replies(
    period_label: str,
    d_start: datetime.date,
    d_end: datetime.date,
    all_replies: List[Dict[str, object]],
    stats: Optional[Dict[str, object]],
    messages: Optional[List[Dict[str, object]]],
    human_reversed_ids: Set[str],
    gap_minutes: int,
    recorded_at: str,
) -> Dict[str, object]:
    period_replies = []
    for r in all_replies:
        dt = parse_iso_dt(str(r.get("repliedAt") or ""))
        if dt is not None and d_start <= dt.date() <= d_end:
            period_replies.append(r)

    has_stats = isinstance(stats, dict)
    verified = bool(stats.get("reversalVerified")) if has_stats else False  # type: ignore[union-attr]
    window_days = int((stats or {}).get("windowDays") or 7)
    today_dt = parse_iso_date(str((stats or {}).get("today") or "")) or parse_iso_date(recorded_at[:10]) or d_end

    confirmed_pairs: Set[Tuple[str, str]] = set()
    confirmed_ids_only: Set[str] = set()
    confirmed_id_at: Set[Tuple[str, str]] = set()
    for raw_hid in human_reversed_ids:
        if "@" in raw_hid:
            hid_part, hat_part = raw_hid.split("@", 1)
            if hid_part and hat_part:
                confirmed_id_at.add((hid_part, hat_part))
        elif raw_hid:
            confirmed_ids_only.add(raw_hid)
    if has_stats and isinstance(stats.get("confirmedReversals"), list):  # type: ignore[union-attr]
        for item in stats["confirmedReversals"]:  # type: ignore[index]
            if not isinstance(item, dict):
                continue
            cid = str(item.get("id") or "").strip()
            cra = str(item.get("repliedAt") or "").strip()
            if cid and cra:
                confirmed_pairs.add((cid, cra))
            elif cid:
                confirmed_ids_only.add(cid)

    latest_matured_at_by_id: Dict[str, str] = {}
    for r in period_replies:
        rid = str(r.get("id") or "").strip()
        ra = str(r.get("repliedAt") or "").strip()
        r_dt = parse_iso_dt(ra)
        has_rec = bool(str(r.get("recommended") or "").strip())
        adopted = has_rec and bool(r.get("adopted"))
        if r_dt is not None and adopted and (today_dt - r_dt.date()).days >= window_days:
            if rid not in latest_matured_at_by_id or ra > latest_matured_at_by_id[rid]:
                latest_matured_at_by_id[rid] = ra

    def blank() -> Dict[str, object]:
        return {
            "totalReplies": 0,
            "withRecommendation": 0,
            "adopted": 0,
            "maturedAdopted": 0,
            "reversed": 0,
            "reversalVerified": verified,
        }

    overall_raw = blank()
    cat_raw: Dict[str, Dict[str, object]] = {}
    systems: Set[str] = set()
    projects: Set[str] = set()
    repositories: Set[str] = set()

    for r in period_replies:
        rid = str(r.get("id") or "").strip()
        ra = str(r.get("repliedAt") or "").strip()
        r_dt = parse_iso_dt(ra)
        if r_dt is None:
            continue
        cat = classify_category(r)
        if cat not in cat_raw:
            cat_raw[cat] = blank()
        has_rec = bool(str(r.get("recommended") or "").strip())
        adopted = has_rec and bool(r.get("adopted"))

        systems.add(primary_source_system(r))
        projects.update(extract_projects(r))
        repositories.update(extract_repositories(r))

        for b in (overall_raw, cat_raw[cat]):
            b["totalReplies"] = int(b["totalReplies"]) + 1
            if has_rec:
                b["withRecommendation"] = int(b["withRecommendation"]) + 1
            if adopted:
                b["adopted"] = int(b["adopted"]) + 1

        if adopted and (today_dt - r_dt.date()).days >= window_days:
            overall_raw["maturedAdopted"] = int(overall_raw["maturedAdopted"]) + 1
            cat_raw[cat]["maturedAdopted"] = int(cat_raw[cat]["maturedAdopted"]) + 1
            is_rev = (
                (rid, ra) in confirmed_pairs
                or (rid, ra) in confirmed_id_at
                or (rid in confirmed_ids_only and latest_matured_at_by_id.get(rid) == ra)
            )
            if verified and is_rev:
                overall_raw["reversed"] = int(overall_raw["reversed"]) + 1
                cat_raw[cat]["reversed"] = int(cat_raw[cat]["reversed"]) + 1

    ordered_cats: Dict[str, Dict[str, object]] = {}
    for c in list(CATEGORY_ORDER) + sorted(k for k in cat_raw if k not in CATEGORY_ORDER):
        if c in cat_raw:
            ordered_cats[c] = sanitize_bucket(cat_raw[c])

    total_decisions = int(overall_raw["totalReplies"])
    collect_rounds = count_collect_rounds(messages, d_start, d_end) if messages is not None else 0
    reply_batches = count_reply_batches(period_replies, gap_minutes)
    if collect_rounds > 0:
        batch_scale: Dict[str, object] = {
            "averageDecisions": round(total_decisions / collect_rounds, 2),
            "collectRounds": collect_rounds,
            "replyBatches": reply_batches,
            "basis": "collect_messages",
        }
    elif reply_batches > 0:
        batch_scale = {
            "averageDecisions": round(total_decisions / reply_batches, 2),
            "collectRounds": None,
            "replyBatches": reply_batches,
            "basis": f"reply_window_{gap_minutes}m",
        }
    else:
        batch_scale = {
            "averageDecisions": None,
            "collectRounds": 0 if messages is not None else None,
            "replyBatches": 0,
            "basis": "empty",
        }

    return {
        "period": period_label,
        "recordedAt": recorded_at,
        "windowDays": window_days,
        "overall": sanitize_bucket(overall_raw),
        "byCategory": ordered_cats,
        "difficultDecisions": compute_difficult_summary(ordered_cats),
        "contexts": {
            "systems": len(systems),
            "projects": len(projects),
            "repositories": len(repositories),
        },
        "batchScale": batch_scale,
    }


def category_group_label(cat: str) -> str:
    if cat in IRREVERSIBLE_EXTERNAL_CATEGORIES:
        return "不可逆・対外"
    if cat in POLICY_PREFERENCE_CATEGORIES:
        return "方針・好み"
    return "その他"


def fmt_adoption_cell(b: Dict[str, object]) -> str:
    w = int(b.get("withRecommendation") or 0)
    a = int(b.get("adopted") or 0)
    ar = b.get("adoptionRate")
    if w == 0 or ar is None:
        return "-"
    return f"{a} / {w} ({float(ar):.1%})"


def fmt_reversal_cell(b: Dict[str, object]) -> str:
    if b.get("reversalVerified") is False:
        return "unknown"
    mat = int(b.get("maturedAdopted") or 0)
    rev = int(b.get("reversed") or 0)
    if mat == 0:
        return "0 / 0 (-)"
    return f"{rev} / {mat} ({fmt_rev(b)})"


def fmt_contexts_cell(ctx: Optional[Dict[str, object]]) -> str:
    if not isinstance(ctx, dict):
        return "unknown"
    return (
        f"発生源 {int(ctx.get('systems') or 0)} / "
        f"プロジェクト {int(ctx.get('projects') or 0)} / "
        f"リポジトリ {int(ctx.get('repositories') or 0)}"
    )


def fmt_batch_cell(bs: Optional[Dict[str, object]]) -> str:
    if not isinstance(bs, dict):
        return "unknown"
    avg = bs.get("averageDecisions")
    if avg is None:
        return "-"
    basis = str(bs.get("basis") or "")
    if basis == "collect_messages":
        return f"{float(avg):.1f} 件/回（収集 {int(bs.get('collectRounds') or 0)} 回）"
    m = re.match(r"^reply_window_(\d+)m$", basis)
    if m:
        return f"{float(avg):.1f} 件/回（{m.group(1)}分窓 {int(bs.get('replyBatches') or 0)} 回）"
    return f"{float(avg):.1f} 件/回"


def render_outcomes_markdown(doc: Dict[str, object]) -> str:
    periods = doc.get("periods") or []
    lines = [
        "# 判断の仕事の成果表",
        "",
        "| 期間 | 判断件数 | 推奨採用数（採用率） | 撤回件数（撤回率） | 難しい判断の件数（方針・好み / 不可逆・対外） | 扱った文脈の数（代理指標） | まとめ答えの規模（代理指標） |",
        "|---|---|---|---|---|---|---|",
    ]
    for p in periods:  # type: ignore[assignment]
        ov = p.get("overall") or {}
        diff = p.get("difficultDecisions") or {}
        total_dec = int(ov.get("totalReplies") or 0)
        d_tot = int(diff.get("total") or 0)
        d_pol = int(diff.get("policyPreference") or 0)
        d_irr = int(diff.get("irreversibleExternal") or 0)
        lines.append(
            f"| {p.get('period')} | {total_dec} | {fmt_adoption_cell(ov)} | {fmt_reversal_cell(ov)} | "
            f"{d_tot}（{d_pol} / {d_irr}） | {fmt_contexts_cell(p.get('contexts'))} | {fmt_batch_cell(p.get('batchScale'))} |"
        )

    for p in periods:  # type: ignore[assignment]
        by_cat = p.get("byCategory") or {}
        if not by_cat:
            continue
        lines += [
            "",
            f"## 種類別の内訳（{p.get('period')}）",
            "",
            "| 種類 | 区分 | 判断件数 | 推奨あり | 採用数（採用率） | 撤回判定対象 | 撤回件数（撤回率） |",
            "|---|---|---|---|---|---|---|",
        ]
        ordered = [c for c in CATEGORY_ORDER if c in by_cat] + sorted(k for k in by_cat if k not in CATEGORY_ORDER)
        for cat in ordered:
            st = by_cat[cat]
            lines.append(
                f"| {cat} | {category_group_label(cat)} | {int(st.get('totalReplies') or 0)} | "
                f"{int(st.get('withRecommendation') or 0)} | {fmt_adoption_cell(st)} | "
                f"{int(st.get('maturedAdopted') or 0)} | {fmt_reversal_cell(st)} |"
            )

    lines += [
        "",
        "## 注記",
        "",
        "- **撤回**: 判定ウィンドウ経過済みの採用件数を分母とし、採用後に取り消された件数と割合です。前提や状況の変化による見直しを含むため、「撤回」のまま表記しています（履歴の照合元が未指定の場合は `unknown` と表記します）。",
        "- **代理指標**: 「扱った文脈の数」（発生源システム・プロジェクト・リポジトリの distinct 数）と「まとめ答えの規模」（収集 1 回あたりの平均判断件数。収集回の記録が無い場合は連続返信の時間窓 1 回あたりの平均判断件数）は、多案件の並行処理と集約処理の規模を表す代理指標です。",
        "- **難しい判断の定義**: 「難しい判断の件数」は個々の判断内容の難易度を意味判定したものではなく、種類分類に基づき「方針・好み」（`issue`・`note`）と「不可逆・対外」（`merge`・`review`・`post`）に分類された件数を機械的に合算した値です（`other` は含みません）。",
    ]
    return "\n".join(lines) + "\n"


def derive_auto_periods(replies: List[Dict[str, object]], mode: str) -> List[Tuple[datetime.date, datetime.date, str]]:
    dates = sorted({dt.date() for dt in (parse_iso_dt(str(r.get("repliedAt") or "")) for r in replies) if dt is not None})
    if not dates:
        return []
    if mode == "month":
        ym_set = sorted({(d.year, d.month) for d in dates})
        out = []
        for y, m in ym_set:
            last_day = calendar.monthrange(y, m)[1]
            d0 = datetime.date(y, m, 1)
            d1 = datetime.date(y, m, last_day)
            out.append((d0, d1, f"{d0.isoformat()}..{d1.isoformat()}"))
        return out
    if mode == "week":
        wk_starts = sorted({d - datetime.timedelta(days=d.weekday()) for d in dates})
        return [(ws, ws + datetime.timedelta(days=6), f"{ws.isoformat()}..{(ws + datetime.timedelta(days=6)).isoformat()}") for ws in wk_starts]
    return [(dates[0], dates[-1], f"{dates[0].isoformat()}..{dates[-1].isoformat()}")]


def main() -> int:
    p = argparse.ArgumentParser(description="Generate period-sliced decision work outcome summary (JSON + Markdown)")
    p.add_argument("--replies", default="", help="collect.py が出力した replies.jsonl")
    p.add_argument("--stats", default="", help="reversals.py --json が出力した集計 JSON")
    p.add_argument("--messages", default="", help="collect.py が出力した messages.jsonl（任意）")
    p.add_argument("--digest", default="", help="calibration-digest.json（過去期間の補完用・任意）")
    p.add_argument("--period", action="append", default=[], help="集計期間 YYYY-MM-DD..YYYY-MM-DD（複数指定可）")
    p.add_argument("--by", choices=("period", "month", "week"), default="period", help="期間未指定時の分割単位")
    p.add_argument("--human-reversed-id", action="append", default=[], help="人が追加確定した撤回項目 ID")
    p.add_argument("--batch-gap-minutes", type=int, default=30, help="messages 未指定時に連続返信を 1 まとまりとみなす分数")
    p.add_argument("--out", default="", help="出力先 decision-outcomes.json")
    p.add_argument("--markdown", default="", help="出力先 decision-outcomes.md")
    p.add_argument("--read", default="", help="既存の decision-outcomes.json から Markdown 表を表示")
    p.add_argument("--now", default="")
    args = p.parse_args()

    if args.read:
        err = validate_safe_path(args.read, must_exist_file=True)
        if err:
            print(err, file=sys.stderr)
            return 2
        rp = os.path.abspath(os.path.expanduser(args.read))
        try:
            with open(rp, encoding="utf-8") as f:
                doc = json.load(f)
        except (OSError, ValueError) as e:
            print(f"成果表 JSON の読み込みに失敗しました: {e}", file=sys.stderr)
            return 2
        if not isinstance(doc, dict):
            print(f"成果表 JSON の形式が不正です: {rp}", file=sys.stderr)
            return 2
        print(render_outcomes_markdown(doc), end="")
        return 0

    if args.batch_gap_minutes <= 0:
        print("--batch-gap-minutes は 1 以上で指定してください", file=sys.stderr)
        return 2
    if not args.replies and not args.digest:
        print("--replies または --digest のいずれかを指定してください", file=sys.stderr)
        return 2

    for in_opt, must_exist in (
        (args.replies, True),
        (args.stats, True),
        (args.messages, True),
        (args.digest, not bool(args.replies)),
    ):
        if in_opt:
            err = validate_safe_path(in_opt, must_exist_file=must_exist)
            if err:
                print(err, file=sys.stderr)
                return 2

    for target_opt in (args.out, args.markdown):
        if target_opt:
            err = validate_safe_path(target_opt, must_exist_file=False, forbid_dir=True)
            if err:
                print(err, file=sys.stderr)
                return 2

    parsed_periods: List[Tuple[datetime.date, datetime.date, str]] = []
    for raw_p in args.period:
        pp = parse_period_arg(raw_p)
        if pp is None:
            print(f"--period は開始日<=終了日の YYYY-MM-DD..YYYY-MM-DD 形式で指定してください: {raw_p}", file=sys.stderr)
            return 2
        parsed_periods.append(pp)

    recorded_at = args.now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    replies = deduplicate_replies(load_jsonl(os.path.expanduser(args.replies))) if args.replies else []
    messages: Optional[List[Dict[str, object]]] = None
    if args.messages:
        messages = load_jsonl(os.path.expanduser(args.messages))

    stats: Optional[Dict[str, object]] = None
    if args.stats:
        try:
            with open(os.path.expanduser(args.stats), encoding="utf-8") as f:
                loaded_s = json.load(f)
        except (OSError, ValueError) as e:
            print(f"stats JSON の読み込みに失敗しました: {e}", file=sys.stderr)
            return 2
        if not isinstance(loaded_s, dict):
            print(f"stats JSON の形式が不正です: {args.stats}", file=sys.stderr)
            return 2
        stats = loaded_s

    digest_periods: List[Dict[str, object]] = []
    if args.digest and os.path.isfile(os.path.expanduser(args.digest)):
        try:
            with open(os.path.expanduser(args.digest), encoding="utf-8") as f:
                dg = json.load(f)
        except (OSError, ValueError) as e:
            print(f"digest JSON の読み込みに失敗しました: {e}", file=sys.stderr)
            return 2
        if isinstance(dg, dict) and isinstance(dg.get("periods"), list):
            digest_periods = [x for x in dg["periods"] if isinstance(x, dict)]
    digest_by_period: Dict[str, Dict[str, object]] = {
        str(x.get("period")): x for x in digest_periods if x.get("period")
    }

    existing: Dict[str, object] = {"schemaVersion": 1, "containsRawReplies": False, "periods": []}
    if args.out:
        out_abs = os.path.abspath(os.path.expanduser(args.out))
        if os.path.isfile(out_abs):
            try:
                with open(out_abs, encoding="utf-8") as f:
                    loaded_e = json.load(f)
            except (OSError, ValueError) as e:
                print(f"既存の出力 JSON が破損しています: {e}", file=sys.stderr)
                return 2
            if isinstance(loaded_e, dict) and isinstance(loaded_e.get("periods"), list):
                existing = loaded_e

    existing_by_period: Dict[str, Dict[str, object]] = {
        str(x.get("period")): x
        for x in (existing.get("periods") or [])  # type: ignore[union-attr]
        if isinstance(x, dict) and x.get("period")
    }
    period_map: Dict[str, Dict[str, object]] = dict(existing_by_period)
    human_rev = {str(x).strip() for x in (args.human_reversed_id or []) if str(x).strip()}

    # 過去ダイジェスト期間の補完（replies に該当期間の返事があれば文脈数・まとめ規模を補完しつつ検証済み撤回率を保持する）
    for dg_p in digest_periods:
        plabel = str(dg_p.get("period") or "")
        pp = parse_period_arg(plabel)
        if not plabel or pp is None or plabel in period_map:
            continue
        d0, d1, _ = pp
        has_raw = any(
            (dt is not None and d0 <= dt.date() <= d1)
            for dt in (parse_iso_dt(str(r.get("repliedAt") or "")) for r in replies)
        )
        if has_raw:
            rebuilt = build_period_from_replies(
                plabel, d0, d1, replies, stats, messages, human_rev, args.batch_gap_minutes, recorded_at
            )
            dg_ov = dg_p.get("overall") if isinstance(dg_p.get("overall"), dict) else {}
            dg_total = int(dg_ov.get("totalReplies") or 0)
            rebuilt_total = int((rebuilt.get("overall") or {}).get("totalReplies") or 0)  # type: ignore[union-attr]
            if rebuilt_total < dg_total:
                period_map[plabel] = build_period_from_digest_only(dg_p, recorded_at)
            else:
                period_map[plabel] = preserve_verified_from_reference(rebuilt, dg_p, recorded_at)
        else:
            period_map[plabel] = build_period_from_digest_only(dg_p, recorded_at)

    target_periods = parsed_periods if parsed_periods else (derive_auto_periods(replies, args.by) if replies else [])
    for d0, d1, plabel in target_periods:
        rebuilt = build_period_from_replies(
            plabel, d0, d1, replies, stats, messages, human_rev, args.batch_gap_minutes, recorded_at
        )
        ref = existing_by_period.get(plabel) or digest_by_period.get(plabel)
        period_map[plabel] = preserve_verified_from_reference(rebuilt, ref, recorded_at)

    final_periods = [period_map[k] for k in sorted(period_map.keys())]
    doc_out: Dict[str, object] = {
        "schemaVersion": 1,
        "containsRawReplies": False,
        "periods": final_periods,
    }

    if args.out:
        atomic_write_text(
            os.path.abspath(os.path.expanduser(args.out)),
            json.dumps(doc_out, ensure_ascii=False, indent=2) + "\n",
        )
    md_text = render_outcomes_markdown(doc_out)
    if args.markdown:
        atomic_write_text(os.path.abspath(os.path.expanduser(args.markdown)), md_text)
    print(md_text, end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
