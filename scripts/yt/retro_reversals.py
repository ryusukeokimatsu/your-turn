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

PR_URL_RE = re.compile(r"https://github\.com/([^/\s\"]+)/([^/\s\"]+)/pull/(\d+)(?!\d)")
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
    fence = False
    with open(profile_path, encoding="utf-8") as f:
        for line in f:
            s = line.rstrip("\r\n")
            if re.match(r"^ {0,3}(```|~~~)", s):
                fence = not fence
                continue
            if fence:
                continue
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
    text = f"{r.get('title', '')} {r.get('detail', '')} {r.get('reply', '')}"
    if rid.startswith("slack-") or rid.startswith("chatwork-"):
        return "post"
    if rid.startswith("issue-"):
        return "issue"
    if rid.startswith("note-"):
        return "note"
    if rid.startswith("pr-") or re.search(r"マージ|\bmerge\b", str(r.get("reply") or ""), re.I):
        if re.search(r"レビュー|review|コメント|approve", text, re.I) and not re.search(
            r"マージ|\bmerge\b", str(r.get("reply") or ""), re.I
        ):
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
        tokens.add(work)
    for m in LINEAR_ID_RE.findall(f"{url} {work} {r.get('title', '')}"):
        tokens.add(m)
    for m in GH_ISSUE_RE.findall(f"{url} {work} {r.get('title', '')}"):
        tokens.add(m)
    return {t for t in tokens if len(t) >= 2}, pr_ref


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


def collect_git_commits(repos: List[str], since_date: str) -> List[Dict[str, str]]:
    commits: List[Dict[str, str]] = []
    d0 = parse_iso_date(since_date)
    since_iso = ((d0 - datetime.timedelta(days=1)).isoformat() + "T00:00:00Z") if d0 else f"{since_date}T00:00:00Z"
    for repo in repos:
        rp = os.path.expanduser(repo)
        if not os.path.isdir(rp):
            continue
        slug = origin_slug_of(rp)
        cmd = [
            "git",
            "-C",
            rp,
            "log",
            f"--since={since_iso}",
            "--format=%H%x09%aI%x09%s%x09%b%x1e",
        ]
        res = subprocess.run(cmd, capture_output=True, text=True)
        if res.returncode != 0:
            continue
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
    return commits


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


def new_bucket() -> Dict[str, int]:
    return {
        "totalReplies": 0,
        "withRecommendation": 0,
        "adopted": 0,
        "maturedAdopted": 0,
        "reversed": 0,
    }


def finalize_bucket(b: Dict[str, int], verified: bool) -> Dict[str, object]:
    w = b["withRecommendation"]
    m = b["maturedAdopted"]
    return {
        "totalReplies": b["totalReplies"],
        "withRecommendation": w,
        "adopted": b["adopted"],
        "maturedAdopted": m,
        "reversalVerified": verified,
        "reversed": b["reversed"] if verified else None,
        "adoptionRate": round(b["adopted"] / w, 4) if w > 0 else None,
        "reversalRate": (round(b["reversed"] / m, 4) if (verified and m > 0) else None),
    }


def token_in_text(tok: str, text: str) -> bool:
    if re.search(r"\d+$", tok):
        if tok.startswith("http"):
            return re.search(re.escape(tok) + r"(?![0-9A-Za-z])", text) is not None
        return re.search(r"(?<![A-Za-z0-9_])" + re.escape(tok) + r"(?!\d)", text, re.I) is not None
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


def run_reversals(args: argparse.Namespace) -> int:
    today = parse_iso_date(args.today) if args.today else datetime.date.today()
    if today is None:
        print("--today は YYYY-MM-DD で指定してください", file=sys.stderr)
        return 2

    prof_win = parse_window_from_profile(os.path.expanduser(args.profile)) if args.profile else None
    window_days = args.window_days if args.window_days is not None else (prof_win or 7)
    if window_days <= 0:
        print("--window-days は 1 以上で指定してください", file=sys.stderr)
        return 2

    if args.replies:
        replies = load_jsonl(os.path.expanduser(args.replies))
    else:
        from yt.config import state_dir as _default_state_dir
        from yt.retro_collect import _reply_sort_key, _since_match, decisions_replies, merge_reply

        sdir = os.path.expanduser(args.state_dir) if args.state_dir else _default_state_dir()
        merged: Dict[Tuple[str, str], Dict[str, object]] = {}
        for r in decisions_replies(sdir):
            if _since_match(str(r.get("repliedAt") or ""), args.since or ""):
                merge_reply(merged, r)
        replies = sorted(merged.values(), key=_reply_sort_key)
        if not replies:
            print("集計には --replies が必要です（または判断履歴 decisions-*.jsonl がありません）", file=sys.stderr)
            return 2
    if args.replies and args.since:
        from yt.retro_collect import _since_match

        replies = [r for r in replies if _since_match(str(r.get("repliedAt") or ""), args.since)]
    messages = load_jsonl(os.path.expanduser(args.messages)) if args.messages else []
    prs_extra: List[Dict[str, object]] = []
    has_prs_file = bool(args.prs_json and os.path.isfile(os.path.expanduser(args.prs_json)))
    if has_prs_file:
        with open(os.path.expanduser(args.prs_json), encoding="utf-8") as f:
            loaded_prs = json.load(f)
            if isinstance(loaded_prs, list):
                prs_extra = loaded_prs

    valid_repos = [r for r in (args.repo or []) if os.path.isdir(os.path.expanduser(r))]
    has_reversal_source = bool(valid_repos or has_prs_file)

    earliest = min(
        (d.isoformat() for d in (parse_iso_date(str(r.get("repliedAt") or "")) for r in replies) if d is not None),
        default=today.isoformat(),
    )
    commits = collect_git_commits(valid_repos, earliest) if valid_repos else []
    single_repo = len(valid_repos) == 1

    overall = new_bucket()
    by_cat: Dict[str, Dict[str, int]] = collections.defaultdict(new_bucket)
    by_proof: Dict[str, Dict[str, int]] = collections.defaultdict(new_bucket)
    immature_adopted = 0
    confirmed_list: List[Dict[str, str]] = []
    candidate_list: List[Dict[str, str]] = []

    for r in replies:
        r_dt = parse_iso_dt(str(r.get("repliedAt") or ""))
        if r_dt is None:
            continue
        r_date = r_dt.date()
        cat = classify_category(r)
        pstep = extract_proof_step(str(r.get("detail") or ""))
        has_rec = bool(str(r.get("recommended") or "").strip())
        adopted = has_rec and bool(r.get("adopted"))

        for b in (overall, by_cat[cat]):
            b["totalReplies"] += 1
            if has_rec:
                b["withRecommendation"] += 1
            if adopted:
                b["adopted"] += 1
        if pstep:
            bp = by_proof[pstep]
            bp["totalReplies"] += 1
            if has_rec:
                bp["withRecommendation"] += 1
            if adopted:
                bp["adopted"] += 1

        if not adopted:
            continue

        if (today - r_date).days < window_days:
            immature_adopted += 1
            continue

        overall["maturedAdopted"] += 1
        by_cat[cat]["maturedAdopted"] += 1
        if pstep:
            by_proof[pstep]["maturedAdopted"] += 1

        win_end_dt = r_dt + datetime.timedelta(days=window_days, hours=23, minutes=59, seconds=59)
        min_commit_dt = r_dt - datetime.timedelta(minutes=5)
        toks, pr_ref = target_tokens(r)
        if not toks and pr_ref is None:
            continue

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
            # 採用した PR 自身のマージ／squash コミット（例: `fix: ... (#51)`, `Merge pull request #50`,
            # および Revert PR #50 自身の `Revert "..." (#50)`）を自己撤回・後続修正と誤認しない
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
                confirmed_ev = f"revert commit {c['sha']} ({c['date']}): {subj}"
                break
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
                    confirmed_ev = f"revert PR {pr_url} ({created_dt.date().isoformat()}): {pr.get('title', '')}"
                    break
                if re.search(r"\b(?:fix|hotfix)\b|修正|手戻り", str(pr.get("title") or ""), re.I):
                    cand_evs.append(f"後続修正 PR {pr_url} ({created_dt.date().isoformat()}): {pr.get('title', '')}")

        if not confirmed_ev:
            for m in messages:
                m_dt = parse_iso_dt(str(m.get("time") or ""))
                if m_dt is None or m_dt < min_commit_dt or m_dt > win_end_dt:
                    continue
                m_text = str(m.get("text") or "")
                if any(token_in_text(t, m_text) for t in toks):
                    snippet = m_text.replace("\n", " ")[:80]
                    cand_evs.append(f"対象への後続発言 ({m_dt.date().isoformat()}): {snippet}")

        if confirmed_ev:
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
        elif cand_evs:
            candidate_list.append(
                {
                    "id": str(r.get("id") or ""),
                    "repliedAt": str(r.get("repliedAt") or ""),
                    "category": cat,
                    "evidence": " / ".join(cand_evs[:2]),
                }
            )

    causes, cause_err = parse_cause_args(args.cause or [])
    if cause_err:
        print(cause_err, file=sys.stderr)
        return 2
    known_ids = {item["id"] for item in confirmed_list + candidate_list}
    unknown = sorted(set(causes) - known_ids)
    if unknown:
        print(f"--cause の項目 ID が、確定した撤回にも曖昧な撤回候補にもありません: {', '.join(unknown)}", file=sys.stderr)
        return 2
    for item in confirmed_list + candidate_list:
        if item["id"] in causes:
            item["cause"] = causes[item["id"]]

    past_periods = []
    if args.digest and os.path.isfile(os.path.expanduser(args.digest)):
        with open(os.path.expanduser(args.digest), encoding="utf-8") as f:
            dg = json.load(f)
            if isinstance(dg, dict) and isinstance(dg.get("periods"), list):
                past_periods = dg["periods"]

    payload = {
        "today": today.isoformat(),
        "windowDays": window_days,
        "reversalVerified": has_reversal_source,
        "immatureAdoptedExcluded": immature_adopted,
        "overall": finalize_bucket(overall, has_reversal_source),
        "byCategory": {k: finalize_bucket(v, has_reversal_source) for k, v in sorted(by_cat.items())},
        "byProofStep": {k: finalize_bucket(v, has_reversal_source) for k, v in sorted(by_proof.items())},
        "confirmedReversals": confirmed_list,
        "ambiguousCandidates": candidate_list,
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
    print(f"# 採用率・撤回率の集計（基準日: {today.isoformat()}、判定ウィンドウ: {window_days} 日）\n")
    print(f"- 総返事数: {ov['totalReplies']} 件（推奨あり: {ov['withRecommendation']} 件）")  # type: ignore[index]
    print(f"- 推奨そのまま採用: {ov['adopted']} 件（採用率: {ar}）")  # type: ignore[index]
    print(
        f"- 判定ウィンドウ経過済みの採用: {ov['maturedAdopted']} 件（期間未満のため分母除外: {immature_adopted} 件）"  # type: ignore[index]
    )
    if has_reversal_source:
        rr = f"{ov['reversalRate']:.1%}" if ov["reversalRate"] is not None else "-"  # type: ignore[index]
        print(f"- 確定した撤回（revert）: {ov['reversed']} 件（確定撤回率: {rr}）")  # type: ignore[index]
    else:
        print("- 確定した撤回（revert）: unknown（--repo / --prs-json 未指定のため未検証）")
    print(f"- 人が確定する曖昧候補（修正コミット／後続発言）: {len(candidate_list)} 件\n")

    print("## 種類別の内訳\n\n| 種類 | 推奨あり | 採用数（採用率） | 判定対象採用数 | 確定撤回数（撤回率） |\n|---|---|---|---|---|")
    for cat, st in payload["byCategory"].items():  # type: ignore[attr-defined]
        car = f"{st['adoptionRate']:.1%}" if st["adoptionRate"] is not None else "-"
        if has_reversal_source:
            crr = f"{st['reversalRate']:.1%}" if st["reversalRate"] is not None else "-"
            rev_col = f"{st['reversed']} ({crr})"
        else:
            rev_col = "unknown"
        print(f"| {cat} | {st['withRecommendation']} | {st['adopted']} ({car}) | {st['maturedAdopted']} | {rev_col} |")

    if confirmed_list:
        print("\n## 確定した撤回\n")
        for item in confirmed_list:
            print(f"- `{item['id']}` ({item['repliedAt'][:10]}, {item['category']}): {item['evidence']}")

    print("\n## 曖昧な撤回候補（retro の場で人が確定）\n")
    if candidate_list:
        for item in candidate_list:
            print(f"- `{item['id']}` ({item['repliedAt'][:10]}, {item['category']}): {item['evidence']}")
    else:
        print("なし")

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
        fence = False
        bullets = 0
        mech_candidates = 0
        for ln in text.splitlines():
            if re.match(r"^ {0,3}(```|~~~)", ln):
                fence = not fence
                continue
            if fence:
                continue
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


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(description="Calculate adoption/reversal rates and audit prose rules")
    p.add_argument("--prose-audit", action="store_true")
    p.add_argument("--skills", default="")
    p.add_argument("--projects", default="")
    p.add_argument("--replies", default="")
    p.add_argument("--since", default="")
    p.add_argument("--state-dir", default="")
    p.add_argument("--messages", default="")
    p.add_argument("--repo", action="append")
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
    return run_reversals(args)


if __name__ == "__main__":
    sys.exit(main())
