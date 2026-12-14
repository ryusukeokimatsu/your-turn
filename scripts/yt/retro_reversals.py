#!/usr/bin/env python3
"""返事スナップショット（replies.jsonl）と git ログ／発言履歴から採用率・撤回率を計算し、散文棚卸し監査も行う。

出典: 散文の棚卸し監査（--prose-audit）は pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は skills/principles/references/pstack-LICENSE.txt）の no-prose の考え方を参考にした。

使い方:
  reversals.py --replies <replies.jsonl> [--messages <messages.jsonl>] [--repo <git-repo> ...]
               [--prs-json <prs.json>] [--profile <profile.md>] [--window-days 7]
               [--today YYYY-MM-DD] [--digest <calibration-digest.json>] [--json <out.json>]
  reversals.py --prose-audit --skills <skills-dir> [--projects <transcripts-dir>] [--json <out.json>]
"""

import argparse
import collections
import datetime
import glob
import json
import os
import re
import subprocess
import sys
from typing import Dict, List, Optional, Set, Tuple

from yt.config import config_paths
from yt.decisions import classify_outcome
from yt.markdown_util import iter_non_fenced_lines
from yt.retro_collect import coalesce_replies, is_excluded_reply

PR_URL_RE = re.compile(r"https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/pull/(\d+)(?!\d)")
LINEAR_ID_RE = re.compile(r"(?<![A-Za-z0-9])[A-Z][A-Z0-9]*-\d+(?!\d)")
GH_ISSUE_RE = re.compile(r"(?<![A-Za-z0-9_./-])[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+#\d+(?![A-Za-z0-9])")
PROOF_STEP_RE = re.compile(
    r"(?:証明の階段|Proof\s*(?:level|step))\s*[:：]\s*(?:([1-5])|(unproven|未証明))",
    re.I,
)
MECHANICAL_WORDS_RE = re.compile(
    r"(?:必ず.*(?:書く|付ける|入れる|含める)|禁止|してはならない|文字以内|行以内|JSON|フロントマター|拡張子|ファイル名|終了コード)"
)


# 撤回の原因。キーは JSON に残す値、値は --cause で受け付ける呼び名。
REVERSAL_CAUSES = {
    "judgment": "判断ミス",
    "information": "材料ミス",
    "circumstance": "状況変化",
}


def parse_cause_args(raw: List[str]) -> Tuple[Dict[str, str], str]:
    """`--cause <項目ID>=<分類>` を {ID: 原因のキー} にする。分類は呼び名とキーのどちらでもよい。"""
    by_name = {name: key for key, name in REVERSAL_CAUSES.items()}
    by_name.update({key: key for key in REVERSAL_CAUSES})
    out: Dict[str, str] = {}
    for item in raw:
        rid, sep, cause = str(item).partition("=")
        rid, cause = rid.strip(), cause.strip()
        if not sep or not rid or cause not in by_name:
            names = "|".join(REVERSAL_CAUSES.values())
            return {}, f"--cause は <項目ID>=<{names}> の形で指定してください: {item}"
        out[rid] = by_name[cause]
    return out, ""


def parse_window_from_profile(profile_path: str) -> Optional[int]:
    if not profile_path or not os.path.isfile(profile_path):
        return None
    with open(profile_path, encoding="utf-8") as f:
        for _, line in iter_non_fenced_lines(f):
            s = line.rstrip("\r\n")
            m = re.match(
                r"^[ \t]*-[ \t]*(?:\*\*)?(?:撤回判定ウィンドウ|Reversal window)(?:\*\*)?[ \t]*[:：][ \t]*(.*)$",
                s,
                re.I,
            )
            if m:
                dm = re.search(r"(\d+)", m.group(1))
                if dm:
                    val = int(dm.group(1))
                    if val > 0:
                        return val
    return None


def parse_iso_date(s: str) -> Optional[datetime.date]:
    if not s or len(s) < 10:
        return None
    try:
        return datetime.date.fromisoformat(s[:10])
    except ValueError:
        return None


def parse_iso_dt(s: str) -> Optional[datetime.datetime]:
    if not s:
        return None
    txt = str(s).strip()
    try:
        if len(txt) == 10:
            d = datetime.date.fromisoformat(txt)
            return datetime.datetime(d.year, d.month, d.day, tzinfo=datetime.timezone.utc)
        dt = datetime.datetime.fromisoformat(txt.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.timezone.utc)
        return dt.astimezone(datetime.timezone.utc)
    except ValueError:
        return None


def classify_category(r: Dict[str, object]) -> str:
    rid = str(r.get("id") or "")
    dom = str(r.get("domain") or "").strip().lower()
    reply_or_rec = f"{r.get('reply', '')} {r.get('recommended', '')}"
    text = f"{r.get('title', '')} {r.get('detail', '')} {reply_or_rec}"
    if rid.startswith("slack-") or rid.startswith("chatwork-"):
        return "post"
    # Issue 起点の PR マージ判断もコード検証対象（merge）として漏らさない
    if dom == "pr_merge" or re.search(r"マージ|\bmerge\b", reply_or_rec, re.I):
        return "merge"
    if dom == "pr_review":
        return "review"
    if rid.startswith("issue-"):
        return "issue"
    if rid.startswith("note-"):
        return "note"
    if rid.startswith("pr-"):
        if re.search(r"レビュー|review|コメント|approve", text, re.I):
            return "review"
        return "merge"
    if re.search(r"投稿|返信|送信|Slack|Chatwork", text, re.I):
        return "post"
    return "other"


def extract_proof_step(detail: str) -> str:
    m = PROOF_STEP_RE.search(detail or "")
    if not m:
        return ""
    if m.group(1):
        return f"step-{m.group(1)}"
    return "unproven"


def target_tokens(r: Dict[str, object]) -> Tuple[Set[str], Optional[Tuple[str, str]]]:
    """(強い識別トークン集合, (repo_slug_lower, pr_num) または None) を返す。"""
    tokens: Set[str] = set()
    pr_ref: Optional[Tuple[str, str]] = None
    url = str(r.get("url") or "").strip()
    work = str(r.get("work") or "").strip()
    if url:
        tokens.add(url)
        pm = PR_URL_RE.match(url)
        if pm:
            owner, repo, num = pm.groups()
            slug = f"{owner}/{repo}".lower()
            pr_ref = (slug, num)
            tokens.add(f"{owner}/{repo}#{num}")
    if work:
        pm_work = PR_URL_RE.search(work)
        if pm_work:
            tokens.add(pm_work.group(0))
            tokens.add(f"{pm_work.group(1)}/{pm_work.group(2)}#{pm_work.group(3)}")
            if pr_ref is None:
                pr_ref = (f"{pm_work.group(1)}/{pm_work.group(2)}".lower(), pm_work.group(3))
        elif len(work) >= 4 and not re.search(r"\s", work) and re.search(r"[0-9/#:-]", work):
            tokens.add(work)
    if pr_ref is None:
        raw_links = r.get("links") if isinstance(r.get("links"), list) else []
        links_text = "\n".join(
            (e.get("url") if isinstance(e, dict) else e)
            for e in raw_links
            if isinstance((e.get("url") if isinstance(e, dict) else e), str)
        )
        detail_s = str(r.get("detail") or "")
        scan_pr_text = f"{links_text}\n{detail_s}"
        detail_prs = {(f"{o}/{rp}".lower(), num, f"{o}/{rp}#{num}", f"https://github.com/{o}/{rp}/pull/{num}") for o, rp, num in PR_URL_RE.findall(scan_pr_text)}
        unique_refs = {(slug, num) for slug, num, _, _ in detail_prs}
        if len(unique_refs) == 1:
            slug, num = next(iter(unique_refs))
            pr_ref = (slug, num)
            for _, _, ref_tok, full_url in detail_prs:
                tokens.add(ref_tok)
                tokens.add(full_url)
    for m in LINEAR_ID_RE.findall(f"{url} {work} {r.get('title', '')}"):
        tokens.add(m)
    for m in GH_ISSUE_RE.findall(f"{url} {work} {r.get('title', '')}"):
        tokens.add(m)
    return {t for t in tokens if len(t) >= 4}, pr_ref


def origin_slug_of(repo_dir: str) -> str:
    try:
        r = subprocess.run(
            ["git", "-C", repo_dir, "config", "--get", "remote.origin.url"],
            capture_output=True,
            text=True,
            timeout=2,
        )
        u = (r.stdout or "").strip()
    except Exception:
        return ""
    m = re.search(r"github\.com[:/]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$", u)
    return f"{m.group(1)}/{m.group(2)}".lower() if m else ""


def collect_git_commits(repos: List[str], since_date: str) -> Tuple[List[Dict[str, str]], List[str], List[str]]:
    """(commits, ok_repos, failed_repos) を返す。git log 失敗・非ディレクトリは failed_repos に分離する。"""
    commits: List[Dict[str, str]] = []
    ok_repos: List[str] = []
    failed_repos: List[str] = []
    d0 = parse_iso_date(since_date)
    since_iso = ((d0 - datetime.timedelta(days=1)).isoformat() + "T00:00:00Z") if d0 else f"{since_date}T00:00:00Z"
    for repo in repos:
        rp = os.path.expanduser(repo)
        if not os.path.isdir(rp):
            failed_repos.append(repo)
            continue
        cmd = [
            "git",
            "-C",
            rp,
            "log",
            f"--since={since_iso}",
            "--format=%H%x09%aI%x09%s%x09%b%x1e",
        ]
        try:
            res = subprocess.run(cmd, capture_output=True, text=True)
        except OSError:
            failed_repos.append(repo)
            continue
        if res.returncode != 0:
            failed_repos.append(repo)
            continue
        ok_repos.append(rp)
        slug = origin_slug_of(rp)
        for rec in res.stdout.split("\x1e"):
            rec = rec.strip()
            if not rec:
                continue
            parts = rec.split("\t", 3)
            if len(parts) < 3:
                continue
            sha, iso_dt, subj = parts[0], parts[1], parts[2]
            body = parts[3] if len(parts) > 3 else ""
            commits.append(
                {
                    "sha": sha[:8],
                    "iso": iso_dt,
                    "date": iso_dt[:10],
                    "repoSlug": slug,
                    "subject": subj,
                    "text": f"{subj}\n{body}",
                }
            )
    return commits, ok_repos, failed_repos


def _match_reversal_evidence(
    r: Dict[str, object],
    cat: str,
    toks: Set[str],
    pr_ref: Optional[Tuple[str, str]],
    min_commit_dt: datetime.datetime,
    win_end_dt: datetime.datetime,
    commits: List[Dict[str, str]],
    prs_extra: List[Dict[str, object]],
    single_repo: bool,
) -> Tuple[Optional[str], List[str]]:
    """採用された返事 1 件に対し、commits と prs_extra から (confirmed_ev, cand_evs) を判定する。"""
    confirmed_ev: Optional[str] = None
    cand_evs: List[str] = []
    r_title = str(r.get("title") or "").strip()
    r_is_revert_pr = bool(re.match(r"^(?:revert\b|差し戻し|ロールバック)", r_title, re.I))
    own_pr_num = pr_ref[1] if pr_ref is not None else ""

    for c in commits:
        c_dt = parse_iso_dt(c["iso"])
        if c_dt is None or c_dt < min_commit_dt or c_dt > win_end_dt:
            continue
        if not commit_matches_reply(c, toks, pr_ref, single_repo):
            continue
        subj = c["subject"].strip()
        if own_pr_num:
            if re.match(rf"^Merge pull request #{re.escape(own_pr_num)}\b", subj, re.I):
                continue
            if re.search(rf"\(#{re.escape(own_pr_num)}\)\s*$", subj):
                if not re.match(r"^revert\b", subj, re.I):
                    continue
                if r_is_revert_pr and not re.match(r'^revert\s+"?revert\b', subj, re.I):
                    continue
        if re.search(r"\brevert\b|差し戻し|ロールバック", subj, re.I):
            if r_is_revert_pr and not re.search(r'revert\s+"?revert\b', subj, re.I):
                continue
            if cat in CODE_CATEGORIES:
                confirmed_ev = f"revert commit {c['sha']} ({c['date']}): {subj}"
                break
            cand_evs.append(f"関連 revert コミット {c['sha']} ({c['date']}): {subj}")
            continue
        if re.search(r"\b(?:fix|hotfix|bugfix)\b|修正|手戻り|不具合", subj, re.I):
            cand_evs.append(f"後続修正コミット {c['sha']} ({c['date']}): {subj}")

    if not confirmed_ev:
        for pr in prs_extra:
            created_dt = parse_iso_dt(str(pr.get("createdAt") or ""))
            if created_dt is None or created_dt < min_commit_dt or created_dt > win_end_dt:
                continue
            pr_url = str(pr.get("url") or "")
            if pr_url and pr_url == str(r.get("url") or ""):
                continue
            pr_text = f"{pr.get('title', '')}\n{pr.get('body', '')}"
            if not any(token_in_text(t, pr_text) for t in toks):
                continue
            if re.search(r"\brevert\b|差し戻し|ロールバック", str(pr.get("title") or ""), re.I):
                pr_state = str(pr.get("state") or "").strip().upper()
                pr_merged = pr.get("merged")
                pr_merged_at = str(pr.get("mergedAt") or pr.get("merged_at") or "").strip()
                is_unmerged_pr = (pr_merged is False) or (
                    pr_state in ("OPEN", "CLOSED") and not pr_merged_at and pr_merged is not True
                )
                if cat in CODE_CATEGORIES and not is_unmerged_pr:
                    confirmed_ev = f"revert PR {pr_url} ({created_dt.date().isoformat()}): {pr.get('title', '')}"
                    break
                label = "未マージ revert PR" if is_unmerged_pr else "関連 revert PR"
                cand_evs.append(f"{label} {pr_url} ({created_dt.date().isoformat()}): {pr.get('title', '')}")
                continue
            if re.search(r"\b(?:fix|hotfix)\b|修正|手戻り", str(pr.get("title") or ""), re.I):
                cand_evs.append(f"後続修正 PR {pr_url} ({created_dt.date().isoformat()}): {pr.get('title', '')}")

    return confirmed_ev, cand_evs


def load_jsonl(path: str) -> List[Dict[str, object]]:
    if not path or not os.path.isfile(path):
        return []
    out = []
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except ValueError:
                continue
            if isinstance(obj, dict):
                out.append(obj)
    return out


CODE_CATEGORIES = {"merge", "review"}


def new_bucket() -> Dict[str, int]:
    return {
        "totalReplies": 0,
        "deferred": 0,
        "withRecommendation": 0,
        "adopted": 0,
        "maturedAdopted": 0,
        "observableMatured": 0,
        "reversed": 0,
        "earlyReversed": 0,
    }


def finalize_bucket(b: Dict[str, int], verified: bool, is_non_code: bool = False) -> Dict[str, object]:
    tot = b["totalReplies"]
    w = b["withRecommendation"]
    m = b["maturedAdopted"]
    obs = b["observableMatured"]
    return {
        "totalReplies": tot,
        "deferred": b["deferred"],
        "deferredRate": round(b["deferred"] / tot, 4) if tot > 0 else None,
        "withRecommendation": w,
        "adopted": b["adopted"],
        "maturedAdopted": m,
        "observableMatured": 0 if is_non_code else obs,
        "reversalVerified": False if is_non_code else verified,
        "nonCodeCategory": is_non_code,
        "reversed": None if (is_non_code or not verified) else b["reversed"],
        "earlyReversed": None if (is_non_code or not verified) else b["earlyReversed"],
        "adoptionRate": round(b["adopted"] / w, 4) if w > 0 else None,
        "reversalRate": (round(b["reversed"] / obs, 4) if (not is_non_code and verified and obs > 0) else None),
    }


def token_in_text(tok: str, text: str) -> bool:
    if tok.startswith("http"):
        return re.search(re.escape(tok) + r"(?![0-9A-Za-z])", text) is not None
    if re.search(r"\d+$", tok):
        return re.search(r"(?<![A-Za-z0-9_])" + re.escape(tok) + r"(?!\d)", text, re.I) is not None
    if re.search(r"[A-Za-z0-9]", tok):
        return re.search(r"(?<![A-Za-z0-9_])" + re.escape(tok) + r"(?![A-Za-z0-9_])", text, re.I) is not None
    return tok in text


def commit_matches_reply(c: Dict[str, str], toks: Set[str], pr_ref: Optional[Tuple[str, str]], single_repo: bool) -> bool:
    if any(token_in_text(t, c["text"]) for t in toks):
        return True
    if pr_ref is not None:
        slug, num = pr_ref
        c_slug = c.get("repoSlug") or ""
        if c_slug == slug or (not c_slug and single_repo):
            if re.search(rf"(?:(?<![A-Za-z0-9])#{re.escape(num)}(?!\d)|\bpull/{re.escape(num)}(?!\d))", c["text"], re.I):
                return True
    return False


def run_reversals(args: argparse.Namespace, gh_commit_fetcher=None) -> int:
    today = parse_iso_date(args.today) if args.today else datetime.date.today()
    if today is None:
        print("--today は YYYY-MM-DD で指定してください", file=sys.stderr)
        return 2

    profile_path = os.path.expanduser(args.profile) if args.profile else config_paths()[2]
    prof_win = parse_window_from_profile(profile_path) if profile_path else None
    window_days = args.window_days if args.window_days is not None else (prof_win or 7)
    if window_days <= 0:
        print("--window-days は 1 以上で指定してください", file=sys.stderr)
        return 2

    all_state_replies: List[Dict[str, object]] = []
    if args.replies:
        replies = load_jsonl(os.path.expanduser(args.replies))
    else:
        from yt.config import state_dir as _default_state_dir
        from yt.retro_collect import _reply_sort_key, _since_match, decisions_replies, merge_reply

        sdir = os.path.expanduser(args.state_dir) if args.state_dir else _default_state_dir()
        merged_all: Dict[Tuple[str, str], Dict[str, object]] = {}
        merged: Dict[Tuple[str, str], Dict[str, object]] = {}
        for r in decisions_replies(sdir):
            merge_reply(merged_all, r)
            if _since_match(str(r.get("repliedAt") or ""), args.since or ""):
                merge_reply(merged, r)
        all_state_replies = [
            r for r in coalesce_replies(sorted(merged_all.values(), key=_reply_sort_key)) if not is_excluded_reply(r)
        ]
        replies = sorted(merged.values(), key=_reply_sort_key)
        if not replies:
            print("集計には --replies が必要です（または判断履歴 decisions-*.jsonl がありません）", file=sys.stderr)
            return 2
    if args.replies and args.since:
        from yt.retro_collect import _since_match

        replies = [r for r in replies if _since_match(str(r.get("repliedAt") or ""), args.since)]
    replies = [r for r in coalesce_replies(replies) if not is_excluded_reply(r)]

    # --since が直近ウィンドウのみを覆う場合、直前の成熟コホート（[today-2W+1, today-W] の W 日間）も decisions-*.jsonl から補完取得する
    mature_cohort_replies: List[Dict[str, object]] = []
    cohort_start_date: Optional[datetime.date] = None
    cohort_end_date: Optional[datetime.date] = None
    if args.since and (not args.replies or getattr(args, "auto_repo", False) or bool(args.repo) or bool(args.prs_json)):
        if not all_state_replies:
            from yt.config import state_dir as _default_state_dir
            from yt.retro_collect import _reply_sort_key, decisions_replies, merge_reply

            sdir_mc = os.path.expanduser(args.state_dir) if args.state_dir else _default_state_dir()
            merged_mc: Dict[Tuple[str, str], Dict[str, object]] = {}
            for r in decisions_replies(sdir_mc):
                merge_reply(merged_mc, r)
            all_state_replies = [
                r for r in coalesce_replies(sorted(merged_mc.values(), key=_reply_sort_key)) if not is_excluded_reply(r)
            ]
        since_d = parse_iso_date(args.since)
        mature_cutoff = today - datetime.timedelta(days=window_days)
        c_start = mature_cutoff - datetime.timedelta(days=window_days - 1)
        if since_d is not None and since_d > c_start and all_state_replies:
            cands = []
            has_pre_since = False
            for r in all_state_replies:
                r_dt = parse_iso_dt(str(r.get("repliedAt") or ""))
                if r_dt is None:
                    continue
                rd = r_dt.date()
                if c_start <= rd <= mature_cutoff and classify_outcome(r) in ("adopted_clean", "adopted_modified"):
                    cands.append(r)
                    if rd < since_d:
                        has_pre_since = True
            if cands and has_pre_since:
                mature_cohort_replies = cands
                cohort_start_date = c_start
                cohort_end_date = mature_cutoff

    messages = load_jsonl(os.path.expanduser(args.messages)) if args.messages else []
    prs_extra: List[Dict[str, object]] = []
    has_prs_file = bool(args.prs_json and os.path.isfile(os.path.expanduser(args.prs_json)))
    if has_prs_file:
        with open(os.path.expanduser(args.prs_json), encoding="utf-8") as f:
            loaded_prs = json.load(f)
            if isinstance(loaded_prs, list):
                prs_extra = loaded_prs

    all_date_sources = replies + mature_cohort_replies
    earliest = min(
        (d.isoformat() for d in (parse_iso_date(str(r.get("repliedAt") or "")) for r in all_date_sources) if d is not None),
        default=today.isoformat(),
    )
    commits, valid_repos, failed_repos = (
        collect_git_commits(args.repo or [], earliest) if (args.repo or []) else ([], [], [])
    )
    auto_resolved_repos: List[str] = []
    auto_failed_repos: List[str] = []
    truncated_since_dt: Dict[str, datetime.datetime] = {}
    want_auto_repo = (
        gh_commit_fetcher is not None
        and not (args.repo or [])
        and not has_prs_file
        and (getattr(args, "auto_repo", False) or (not args.replies and not getattr(args, "no_auto_repo", False)))
    )
    if want_auto_repo:
        from yt.config import pack_enabled

        if pack_enabled("github", default=True):
            slug_counts: Dict[str, int] = collections.Counter()
            for r in all_date_sources:
                if classify_outcome(r) not in ("adopted_clean", "adopted_modified"):
                    continue
                if classify_category(r) not in CODE_CATEGORIES:
                    continue
                _, pr_ref = target_tokens(r)
                if pr_ref is not None and pr_ref[0]:
                    slug_counts[pr_ref[0]] += 1
            if slug_counts:
                ordered_slugs = [s for s, _ in sorted(slug_counts.items(), key=lambda kv: (-kv[1], kv[0]))]
                d0 = parse_iso_date(earliest)
                gh_since_iso = ((d0 - datetime.timedelta(days=1)).isoformat() + "T00:00:00Z") if d0 else f"{earliest}T00:00:00Z"
                gh_commits, ok_slugs, fail_slugs, trunc_map = gh_commit_fetcher(ordered_slugs, gh_since_iso)
                commits.extend(gh_commits)
                auto_resolved_repos = ok_slugs
                auto_failed_repos = fail_slugs
                for t_slug, t_iso in (trunc_map or {}).items():
                    t_dt = parse_iso_dt(t_iso)
                    if t_dt is not None:
                        truncated_since_dt[t_slug] = t_dt

    has_reversal_source = bool(valid_repos or has_prs_file or auto_resolved_repos)
    repo_slugs = {origin_slug_of(r) for r in valid_repos}
    has_unidentified_local_repo = "" in repo_slugs
    covered_slugs: Set[str] = {s for s in repo_slugs if s} | set(auto_resolved_repos)
    for pr in prs_extra:
        pm = PR_URL_RE.search(str(pr.get("url") or ""))
        if pm:
            covered_slugs.add(f"{pm.group(1)}/{pm.group(2)}".lower())
    unverified_repos: Set[str] = set(auto_failed_repos)
    unverified_no_pr_ref = 0
    single_repo = len(valid_repos) == 1 and not auto_resolved_repos

    overall = new_bucket()
    by_cat: Dict[str, Dict[str, int]] = collections.defaultdict(new_bucket)
    by_proof: Dict[str, Dict[str, int]] = collections.defaultdict(new_bucket)
    immature_adopted = 0
    early_observable = 0
    adopted_clean = 0
    adopted_modified = 0
    deferred_with_rec = 0
    unresolved_choice = 0
    no_recommendation_count = 0
    legacy_unresolved = 0
    freeform_count = 0
    confirmed_list: List[Dict[str, str]] = []
    early_confirmed_list: List[Dict[str, str]] = []
    candidate_list: List[Dict[str, str]] = []
    reopened_list: List[Dict[str, str]] = []

    # 判断履歴自身から見送り・取り下げへの変化候補（非コード含む）を検出する（正常な次フェーズ進行を誤検知しないよう deferred への変化に限定）
    prev_by_id: Dict[str, Tuple[datetime.datetime, str, bool]] = {}
    prev_by_url: Dict[str, Tuple[datetime.datetime, str, str, bool]] = {}
    for r in replies:
        r_dt = parse_iso_dt(str(r.get("repliedAt") or ""))
        if r_dt is None:
            continue
        rid = str(r.get("id") or "").strip()
        url = str(r.get("url") or "").strip()
        rep = str(r.get("reply") or "").strip()
        cat = classify_category(r)
        out = classify_outcome(r)
        is_def = out == "deferred"
        adopted_now = out in ("adopted_clean", "adopted_modified")
        if rid and rid in prev_by_id:
            p_dt, p_rep, p_def = prev_by_id[rid]
            if (not p_def) and is_def:
                p_disp = p_rep or "(補足メモのみ)"
                c_disp = rep or str(r.get("replyNote") or "") or "(補足メモのみ)"
                reopened_list.append(
                    {
                        "id": rid,
                        "repliedAt": str(r.get("repliedAt") or ""),
                        "category": cat,
                        "kind": "same_id_deferred",
                        "evidence": f"同一 ID の見送り・取り下げへ変化 ({p_dt.date().isoformat()} `{p_disp}` → {r_dt.date().isoformat()} `{c_disp}`)",
                    }
                )
        elif url and url in prev_by_url:
            p_dt, p_id, p_rep, p_adopted = prev_by_url[url]
            if p_adopted and is_def and (r_dt - p_dt).days <= window_days:
                p_disp = p_rep or "(補足メモのみ)"
                c_disp = rep or str(r.get("replyNote") or "") or "(補足メモのみ)"
                reopened_list.append(
                    {
                        "id": rid or p_id,
                        "repliedAt": str(r.get("repliedAt") or ""),
                        "category": cat,
                        "kind": "same_url_deferred",
                        "evidence": f"同一 URL の {window_days} 日以内の見送り変化 ({p_id}:{p_dt.date().isoformat()} `{p_disp}` → {rid}:{r_dt.date().isoformat()} `{c_disp}`)",
                    }
                )
        if rid:
            prev_by_id[rid] = (r_dt, rep, is_def)
        if url:
            prev_by_url[url] = (r_dt, rid, rep, adopted_now)

    for r in replies:
        r_dt = parse_iso_dt(str(r.get("repliedAt") or ""))
        if r_dt is None:
            continue
        r_date = r_dt.date()
        cat = classify_category(r)
        pstep = extract_proof_step(str(r.get("detail") or ""))
        has_rec = bool(str(r.get("recommended") or "").strip())
        out = classify_outcome(r)
        is_def = out == "deferred"
        eval_with_rec = out in ("adopted_clean", "adopted_modified", "rejected")
        adopted = out in ("adopted_clean", "adopted_modified")

        if out == "deferred":
            if has_rec:
                deferred_with_rec += 1
        elif out == "freeform":
            freeform_count += 1
        elif out == "no_recommendation":
            no_recommendation_count += 1
        elif out == "unresolved_choice":
            unresolved_choice += 1
            if int(r.get("schemaVersion") or 1) < 2:
                legacy_unresolved += 1
        elif out == "adopted_modified":
            adopted_modified += 1
        elif out == "adopted_clean":
            adopted_clean += 1

        for b in (overall, by_cat[cat]):
            b["totalReplies"] += 1
            if is_def:
                b["deferred"] += 1
            if eval_with_rec:
                b["withRecommendation"] += 1
            if adopted:
                b["adopted"] += 1
        if pstep:
            bp = by_proof[pstep]
            bp["totalReplies"] += 1
            if is_def:
                bp["deferred"] += 1
            if eval_with_rec:
                bp["withRecommendation"] += 1
            if adopted:
                bp["adopted"] += 1

        if not adopted:
            continue

        is_immature = (today - r_date).days < window_days
        win_end_dt = r_dt + datetime.timedelta(days=window_days, hours=23, minutes=59, seconds=59)
        min_commit_dt = r_dt - datetime.timedelta(minutes=5)
        toks, pr_ref = target_tokens(r)
        slug_covered = bool(single_repo)
        if pr_ref is not None and pr_ref[0]:
            if has_reversal_source:
                slug_covered = (pr_ref[0] in covered_slugs) or (has_unidentified_local_repo and single_repo)
                if slug_covered and pr_ref[0] in truncated_since_dt and min_commit_dt < truncated_since_dt[pr_ref[0]]:
                    slug_covered = False
                if not slug_covered and (cat in CODE_CATEGORIES):
                    unverified_repos.add(pr_ref[0])
            elif cat in CODE_CATEGORIES:
                unverified_repos.add(pr_ref[0])
        elif cat in CODE_CATEGORIES and not single_repo:
            unverified_no_pr_ref += 1
        is_code_obs = has_reversal_source and slug_covered and (cat in CODE_CATEGORIES) and (pr_ref is not None or bool(toks))

        if is_immature:
            immature_adopted += 1
            if is_code_obs:
                early_observable += 1
        else:
            overall["maturedAdopted"] += 1
            by_cat[cat]["maturedAdopted"] += 1
            if pstep:
                by_proof[pstep]["maturedAdopted"] += 1
            if is_code_obs:
                overall["observableMatured"] += 1
                by_cat[cat]["observableMatured"] += 1
                if pstep:
                    by_proof[pstep]["observableMatured"] += 1

        if not toks and pr_ref is None:
            continue

        confirmed_ev, cand_evs = _match_reversal_evidence(
            r, cat, toks, pr_ref, min_commit_dt, win_end_dt, commits, prs_extra, single_repo
        )

        if not confirmed_ev and not is_immature:
            for m in messages:
                m_dt = parse_iso_dt(str(m.get("time") or ""))
                if m_dt is None or m_dt < min_commit_dt or m_dt > win_end_dt:
                    continue
                m_text = str(m.get("text") or "")
                if any(token_in_text(t, m_text) for t in toks):
                    snippet = m_text.replace("\n", " ")[:80]
                    cand_evs.append(f"対象への後続発言 ({m_dt.date().isoformat()}): {snippet}")

        if confirmed_ev and is_code_obs:
            if is_immature:
                overall["earlyReversed"] += 1
                by_cat[cat]["earlyReversed"] += 1
                if pstep:
                    by_proof[pstep]["earlyReversed"] += 1
                early_confirmed_list.append(
                    {
                        "id": str(r.get("id") or ""),
                        "repliedAt": str(r.get("repliedAt") or ""),
                        "category": cat,
                        "evidence": confirmed_ev,
                    }
                )
            else:
                overall["reversed"] += 1
                by_cat[cat]["reversed"] += 1
                if pstep:
                    by_proof[pstep]["reversed"] += 1
                confirmed_list.append(
                    {
                        "id": str(r.get("id") or ""),
                        "repliedAt": str(r.get("repliedAt") or ""),
                        "category": cat,
                        "evidence": confirmed_ev,
                    }
                )
        elif confirmed_ev or cand_evs:
            all_cands = ([confirmed_ev] if confirmed_ev else []) + cand_evs
            cand_id = str(r.get("id") or "")
            cand_ev = ("【早期検出】" if is_immature else "") + " / ".join(all_cands[:2])
            if not any(c["id"] == cand_id and c["evidence"] == cand_ev for c in candidate_list):
                candidate_list.append(
                    {
                        "id": cand_id,
                        "repliedAt": str(r.get("repliedAt") or ""),
                        "category": cat,
                        "evidence": cand_ev,
                    }
                )

    # 直前成熟コホート（[today-2W+1, today-W]）が補完取得された場合、確定撤回率を独立集計する
    mature_cohort_payload: Optional[Dict[str, object]] = None
    if mature_cohort_replies and cohort_start_date is not None and cohort_end_date is not None:
        mc_matured = 0
        mc_obs = 0
        mc_rev = 0
        mc_confirmed: List[Dict[str, str]] = []
        for r in mature_cohort_replies:
            r_dt = parse_iso_dt(str(r.get("repliedAt") or ""))
            if r_dt is None:
                continue
            mc_matured += 1
            cat = classify_category(r)
            toks, pr_ref = target_tokens(r)
            win_end_dt = r_dt + datetime.timedelta(days=window_days, hours=23, minutes=59, seconds=59)
            min_commit_dt = r_dt - datetime.timedelta(minutes=5)
            slug_cov = bool(single_repo)
            if pr_ref is not None and pr_ref[0]:
                if has_reversal_source:
                    slug_cov = (pr_ref[0] in covered_slugs) or (has_unidentified_local_repo and single_repo)
                    if slug_cov and pr_ref[0] in truncated_since_dt and min_commit_dt < truncated_since_dt[pr_ref[0]]:
                        slug_cov = False
                    if not slug_cov and (cat in CODE_CATEGORIES):
                        unverified_repos.add(pr_ref[0])
                elif cat in CODE_CATEGORIES:
                    unverified_repos.add(pr_ref[0])
            is_obs = has_reversal_source and slug_cov and (cat in CODE_CATEGORIES) and (pr_ref is not None or bool(toks))
            if not is_obs:
                continue
            mc_obs += 1
            mc_ev, _ = _match_reversal_evidence(
                r, cat, toks, pr_ref, min_commit_dt, win_end_dt, commits, prs_extra, single_repo
            )
            if mc_ev:
                mc_rev += 1
                mc_confirmed.append(
                    {
                        "id": str(r.get("id") or ""),
                        "repliedAt": str(r.get("repliedAt") or ""),
                        "category": cat,
                        "evidence": mc_ev,
                    }
                )
        mature_cohort_payload = {
            "from": cohort_start_date.isoformat(),
            "to": cohort_end_date.isoformat(),
            "maturedAdopted": mc_matured,
            "observableMatured": mc_obs,
            "reversed": mc_rev if has_reversal_source else None,
            "reversalRate": (round(mc_rev / mc_obs, 4) if (has_reversal_source and mc_obs > 0) else None),
            "confirmedReversals": mc_confirmed,
        }

    causes, cause_err = parse_cause_args(args.cause or [])
    if cause_err:
        print(cause_err, file=sys.stderr)
        return 2
    all_cause_targets = confirmed_list + early_confirmed_list + candidate_list + reopened_list
    known_ids = {item["id"] for item in all_cause_targets}
    unknown = sorted(set(causes) - known_ids)
    if unknown:
        print(f"--cause の項目 ID が、確定した撤回にも曖昧な撤回候補にもありません: {', '.join(unknown)}", file=sys.stderr)
        return 2
    for item in all_cause_targets:
        if item["id"] in causes:
            item["cause"] = causes[item["id"]]

    past_periods = []
    if args.digest and os.path.isfile(os.path.expanduser(args.digest)):
        with open(os.path.expanduser(args.digest), encoding="utf-8") as f:
            dg = json.load(f)
            if isinstance(dg, dict) and isinstance(dg.get("periods"), list):
                past_periods = dg["periods"]

    structured_denom = overall["totalReplies"] - freeform_count - no_recommendation_count
    unresolved_rate = (unresolved_choice / structured_denom) if structured_denom > 0 else 0.0
    health_ok = unresolved_rate <= 0.05

    payload = {
        "today": today.isoformat(),
        "since": args.since or None,
        "windowDays": window_days,
        "reversalVerified": has_reversal_source,
        "autoResolvedRepos": auto_resolved_repos,
        "unverifiedRepos": sorted(unverified_repos),
        "unverifiedNoPrRef": unverified_no_pr_ref,
        "failedRepos": failed_repos,
        "matureCohort": mature_cohort_payload,
        "noRecommendation": no_recommendation_count,
        "immatureAdoptedExcluded": immature_adopted,
        "earlyObservable": early_observable,
        "health": {
            "ok": health_ok,
            "unresolvedChoice": unresolved_choice,
            "legacySchemaUnresolved": legacy_unresolved,
            "unresolvedRatePct": round(unresolved_rate * 100.0, 1),
            "freeform": freeform_count,
            "adoptedClean": adopted_clean,
            "adoptedModified": adopted_modified,
        },
        "overall": finalize_bucket(overall, has_reversal_source),
        "byCategory": {
            k: finalize_bucket(v, has_reversal_source, is_non_code=(k not in CODE_CATEGORIES))
            for k, v in sorted(by_cat.items())
        },
        "byProofStep": {k: finalize_bucket(v, has_reversal_source) for k, v in sorted(by_proof.items())},
        "confirmedReversals": confirmed_list,
        "earlyConfirmedReversals": early_confirmed_list,
        "ambiguousCandidates": candidate_list,
        "reopenedOrChangedCandidates": reopened_list,
        "pastDigestPeriodsCount": len(past_periods),
    }

    if args.json:
        out_p = os.path.abspath(os.path.expanduser(args.json))
        os.makedirs(os.path.dirname(out_p) or ".", exist_ok=True)
        with open(out_p, "w", encoding="utf-8") as f:
            json.dump(payload, f, ensure_ascii=False, indent=2)
            f.write("\n")

    ov = payload["overall"]
    ar = f"{ov['adoptionRate']:.1%}" if ov["adoptionRate"] is not None else "-"  # type: ignore[index]
    dr = f"{ov['deferredRate']:.1%}" if ov["deferredRate"] is not None else "-"  # type: ignore[index]
    since_hdr = f"、開始日: {args.since}" if args.since else ""
    print(f"# 採用率・撤回率の集計（基準日: {today.isoformat()}{since_hdr}、判定ウィンドウ: {window_days} 日）\n")
    if not health_ok:
        legacy_s = f"（うち旧スキーマ＝スナップショット導入前の履歴が {legacy_unresolved} 件）" if legacy_unresolved else ""
        print(
            f"⚠️ **計器異常**: 選択肢形式なのに `recommended` 未解決が **{unresolved_choice} 件（{unresolved_rate*100:.1f}%）** あります（5% 超）{legacy_s}。以下の採用率は推奨解決済みのみを分母としています。\n"
        )
    def_rec_note = f"、うち推奨付き {deferred_with_rec} 件" if deferred_with_rec else ""
    print(
        f"- 総返事数: {ov['totalReplies']} 件（推奨あり評価対象: {ov['withRecommendation']} 件 / 未解決選択肢: {unresolved_choice} 件 / 推奨なし・報告: {no_recommendation_count} 件 / 見送り・不要提案: {ov['deferred']} 件 [{dr}{def_rec_note}] / 自由相談: {freeform_count} 件）"  # type: ignore[index]
    )
    print(
        f"- 推奨採用（無修正 {adopted_clean} + 条件付き {adopted_modified}）: {ov['adopted']} 件 / 推奨あり {ov['withRecommendation']} 件（採用率: {ar}。※見送り {ov['deferred']} 件・未解決 {unresolved_choice} 件は別集計）"  # type: ignore[index]
    )
    print(
        f"- 判定ウィンドウ経過済みの採用: {ov['maturedAdopted']} 件（うちコード検証可能: {ov['observableMatured']} 件） / 期間未満: {immature_adopted} 件（うちコード早期検証対象: {early_observable} 件）"  # type: ignore[index]
    )
    if has_reversal_source:
        rr = f"{ov['reversalRate']:.1%}" if ov["reversalRate"] is not None else "-"  # type: ignore[index]
        print(
            f"- 確定した撤回（revert）: 成熟 {ov['reversed']}/{ov['observableMatured']} 件（確定撤回率: {rr}） + 早期確定（{window_days}日未満・検証対象 {early_observable} 件中）: {ov['earlyReversed']} 件"  # type: ignore[index]
        )
    else:
        print("- 確定した撤回（revert）: unknown（--repo / --prs-json 未指定のため未検証）")
    if auto_resolved_repos:
        print(f"- 自動検証リポジトリ（GitHub API）: {', '.join(auto_resolved_repos)}")
    if mature_cohort_payload is not None:
        mc_rr = (
            f"{mature_cohort_payload['reversalRate']:.1%}"
            if mature_cohort_payload["reversalRate"] is not None
            else ("unknown" if not has_reversal_source else "-")
        )
        mc_rev_s = str(mature_cohort_payload["reversed"]) if has_reversal_source else "unknown"
        print(
            f"- 直前成熟コホート（{mature_cohort_payload['from']}〜{mature_cohort_payload['to']}）の確定撤回: "
            f"{mc_rev_s}/{mature_cohort_payload['observableMatured']} 件（採用 {mature_cohort_payload['maturedAdopted']} 件、確定撤回率: {mc_rr}）"
        )
    if unverified_repos:
        print(f"- 未検証リポジトリ（未取得・上限超過・100件超打切等）: {', '.join(sorted(unverified_repos))}")
    if unverified_no_pr_ref:
        print(f"- PR URL 未紐付けのため検証対象外のコード採用: {unverified_no_pr_ref} 件")
    if failed_repos:
        print(f"- ⚠️ 履歴取得に失敗したリポジトリ（検証対象外）: {', '.join(failed_repos)}")
    print(f"- 人が確定する曖昧候補（修正コミット／後続発言）: {len(candidate_list)} 件")
    print(f"- 見送り・取り下げ変化候補（履歴上の要確認・非コード含む）: {len(reopened_list)} 件\n")

    print("## 種類別の内訳\n\n| 種類 | 推奨あり | 見送り | 採用数（採用率） | 判定対象採用数（検証可能） | 確定撤回数（撤回率） |\n|---|---|---|---|---|---|")
    for cat, st in payload["byCategory"].items():  # type: ignore[attr-defined]
        car = f"{st['adoptionRate']:.1%}" if st["adoptionRate"] is not None else "-"
        if st.get("nonCodeCategory"):
            rev_col = "n/a（非コード）"
            mat_col = f"{st['maturedAdopted']} (0)"
        elif has_reversal_source:
            crr = f"{st['reversalRate']:.1%}" if st["reversalRate"] is not None else "-"
            early_s = f" + 早期{st['earlyReversed']}" if st.get("earlyReversed") else ""
            rev_col = f"{st['reversed']} ({crr}){early_s}"
            mat_col = f"{st['maturedAdopted']} ({st['observableMatured']})"
        else:
            rev_col = "unknown"
            mat_col = f"{st['maturedAdopted']} (0)"
        print(f"| {cat} | {st['withRecommendation']} | {st['deferred']} | {st['adopted']} ({car}) | {mat_col} | {rev_col} |")

    if confirmed_list:
        print("\n## 確定した撤回\n")
        for item in confirmed_list:
            print(f"- `{item['id']}` ({item['repliedAt'][:10]}, {item['category']}): {item['evidence']}")

    if early_confirmed_list:
        print(f"\n## 早期確定した撤回（判定ウィンドウ {window_days} 日未満の速報・分母外）\n")
        for item in early_confirmed_list:
            print(f"- `{item['id']}` ({item['repliedAt'][:10]}, {item['category']}): {item['evidence']}")

    print("\n## 曖昧な撤回候補（retro の場で人が確定）\n")
    if candidate_list:
        for item in candidate_list:
            print(f"- `{item['id']}` ({item['repliedAt'][:10]}, {item['category']}): {item['evidence']}")
    else:
        print("なし")

    if reopened_list:
        print("\n## 再浮上・見送り変化候補（要確認：正常な次フェーズ進行と区別して人が判定）\n")
        for item in reopened_list:
            print(f"- `{item['id']}` ({item['repliedAt'][:10]}, {item['category']}): {item['evidence']}")

    if past_periods:
        print("\n## ダイジェストから読み戻した過去期間の推移\n\n| 期間 | 採用率 | 撤回率 |\n|---|---|---|")
        for p in past_periods:
            pov = p.get("overall") or {}
            par = f"{pov['adoptionRate']:.1%}" if pov.get("adoptionRate") is not None else "-"
            if pov.get("reversalVerified") is False:
                prr = "unknown"
            else:
                prr = f"{pov['reversalRate']:.1%}" if pov.get("reversalRate") is not None else "-"
            print(f"| {p.get('period')} | {par} | {prr} |")
    return 0


def run_prose_audit(args: argparse.Namespace) -> int:
    skills_dir = os.path.abspath(os.path.expanduser(args.skills))
    if not os.path.isdir(skills_dir):
        print(f"--skills ディレクトリが見つかりません: {skills_dir}", file=sys.stderr)
        return 2
    skills_real = os.path.realpath(skills_dir)
    read_counts: Dict[str, int] = collections.Counter()
    if args.projects and os.path.isdir(os.path.expanduser(args.projects)):
        proj_dir = os.path.expanduser(args.projects)
        for jpath in sorted(glob.glob(os.path.join(proj_dir, "**", "*.jsonl"), recursive=True)):
            with open(jpath, errors="ignore") as f:
                for line in f:
                    if '"Read"' not in line:
                        continue
                    try:
                        rec = json.loads(line)
                    except ValueError:
                        continue
                    msg = rec.get("message") if isinstance(rec, dict) else None
                    content = msg.get("content") if isinstance(msg, dict) else None
                    if not isinstance(content, list):
                        continue
                    for blk in content:
                        if not isinstance(blk, dict) or blk.get("type") != "tool_use" or blk.get("name") != "Read":
                            continue
                        inp = blk.get("input") or {}
                        fp = str(inp.get("file_path") or "") if isinstance(inp, dict) else ""
                        if not fp:
                            continue
                        fp_real = os.path.realpath(fp) if os.path.exists(fp) else fp
                        if fp_real.startswith(skills_real + os.sep):
                            rel_hit = os.path.relpath(fp_real, skills_real).replace(os.sep, "/")
                            read_counts[rel_hit] += 1
                        else:
                            m = re.search(r"/skills/([a-z0-9_-]+/[^\s\"']+\.md)$", fp)
                            if m:
                                read_counts[m.group(1)] += 1

    rows = []
    for path in sorted(glob.glob(os.path.join(skills_dir, "**", "*.md"), recursive=True)):
        rel = os.path.relpath(path, skills_dir).replace(os.sep, "/")
        with open(path, encoding="utf-8") as f:
            text = f.read()
        byte_len = len(text.encode("utf-8"))
        bullets = 0
        mech_candidates = 0
        for _, ln in iter_non_fenced_lines(text.splitlines()):
            if re.match(r"^\s*(?:[-*]|\d+\.)\s+", ln):
                bullets += 1
                if MECHANICAL_WORDS_RE.search(ln):
                    mech_candidates += 1
        rows.append(
            {
                "file": rel,
                "bytes": byte_len,
                "claimBullets": bullets,
                "mechanicalCandidates": mech_candidates,
                "judgmentClaims": bullets - mech_candidates,
                "transcriptReads": read_counts.get(rel, 0),
            }
        )

    rows.sort(key=lambda r: (-int(r["bytes"]), str(r["file"])))
    out_obj = {"totalFiles": len(rows), "totalBytes": sum(int(r["bytes"]) for r in rows), "files": rows}
    if args.json:
        out_p = os.path.abspath(os.path.expanduser(args.json))
        os.makedirs(os.path.dirname(out_p) or ".", exist_ok=True)
        with open(out_p, "w", encoding="utf-8") as f:
            json.dump(out_obj, f, ensure_ascii=False, indent=2)
            f.write("\n")

    print(f"# 散文ルールの棚卸し監査（計 {out_obj['totalFiles']} ファイル / {out_obj['totalBytes']} bytes）\n")
    print("| ファイル | Bytes | 主張箇条数 | 機械化候補 | 判断事項 | 記録内 Read 数 |")
    print("|---|---|---|---|---|---|")
    for r in rows:
        print(
            f"| `{r['file']}` | {r['bytes']} | {r['claimBullets']} | {r['mechanicalCandidates']} | {r['judgmentClaims']} | {r['transcriptReads']} |"
        )
    return 0


def main(argv: Optional[List[str]] = None, gh_commit_fetcher=None) -> int:
    p = argparse.ArgumentParser(description="Calculate adoption/reversal rates and audit prose rules")
    p.add_argument("--prose-audit", action="store_true")
    p.add_argument("--skills", default="")
    p.add_argument("--projects", default="")
    p.add_argument("--replies", default="")
    p.add_argument("--since", default="")
    p.add_argument("--state-dir", default="")
    p.add_argument("--messages", default="")
    p.add_argument("--repo", action="append")
    p.add_argument("--auto-repo", action="store_true", help="--repo 未指定時に GitHub API（gh api）から対象リポのコミット履歴を自動取得する")
    p.add_argument("--no-auto-repo", action="store_true", help="decisions-*.jsonl 読込時の GitHub API 自動リポ解決を無効化する")
    p.add_argument("--prs-json", default="")
    p.add_argument("--profile", default="")
    p.add_argument("--window-days", type=int, default=None)
    p.add_argument("--today", default="")
    p.add_argument("--digest", default="")
    p.add_argument("--json", default="")
    p.add_argument("--cause", action="append", default=[], help="人が確定した撤回の原因 <項目ID>=<判断ミス|材料ミス|状況変化>（複数指定可）")
    args = p.parse_args(argv)

    if args.since and not re.fullmatch(r"\d{4}-\d{2}-\d{2}", args.since):
        print("--since は YYYY-MM-DD で指定してください", file=sys.stderr)
        return 2
    if args.prose_audit:
        if not args.skills:
            print("--prose-audit には --skills が必要です", file=sys.stderr)
            return 2
        return run_prose_audit(args)
    return run_reversals(args, gh_commit_fetcher=gh_commit_fetcher)


if __name__ == "__main__":
    sys.exit(main())
