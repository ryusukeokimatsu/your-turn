#!/usr/bin/env python3
"""W4: 停止ルールの決定的ゲート用の一回限り承認レコードを発行・照合・消費する。

使い方:
  approval.py grant --action <merge|force_push|deploy|external_post> --target <対象>
                    (--from-board <書き出した項目.json> | --chat-approved --source <説明>)
                    [--ttl 1800]
      ボードの未処理承認返事（repliedAt > handledAt、選択肢選択済み、拒否・保留語でない、スコープ一致）
      または会話での明示承認に基づき、ローカルに一回限りの承認レコードを作成する。
      ボード項目からの発行時は項目内容に基づく識別子で二重発行も防ぐ。
  approval.py consume --action <merge|force_push|deploy|external_post> [--target <候補> ...]
      hooks/stop-gate.sh から呼ばれ、有効期限内かつ対象が一致する承認レコードがあれば 1 件だけ原子的に
      削除（消費）して 0 を返す。無ければ 1 を返す（再試行しても承認なしでは通らない）。
"""

import argparse
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from typing import Dict, List, Optional, Set

VALID_ACTIONS = ("merge", "force_push", "deploy", "external_post")
PR_URL_RE = re.compile(r"https://github\.com/([^/\s\"']+)/([^/\s\"']+)/pull/(\d+)(?!\d)")
ISSUE_URL_RE = re.compile(r"https://github\.com/([^/\s\"']+)/([^/\s\"']+)/issues/(\d+)(?!\d)")
GH_REPO_URL_RE = re.compile(r"https://github\.com/([^/\s\"']+)/([^/\s\"'#?]+)")
SLUG_NUM_RE = re.compile(r"^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#(\d+)$")
BOARD_PR_ID_RE = re.compile(r"^(?:pr|issue)-([A-Za-z0-9_.-]+)-([A-Za-z0-9_.-]+)-(\d+)$")
LINEAR_ID_RE = re.compile(r"(?<![A-Za-z0-9])[A-Z][A-Z0-9]*-\d+(?!\d)")
SLACK_DOC_RE = re.compile(r"^slack-([A-Za-z0-9]+)-", re.I)
SLACK_URL_RE = re.compile(r"/(?:archives|slack)/([A-Za-z0-9]+)(?:/|$)", re.I)
CHATWORK_DOC_RE = re.compile(r"^chatwork-([0-9]+)-", re.I)
CHATWORK_URL_RE = re.compile(r"rid([0-9]+)", re.I)
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
SCHEME_RE = re.compile(r"^[A-Za-z][A-Za-z0-9+.-]*://")
TOOL_PREFIX_RE = re.compile(r"^([a-z0-9_-]+):(.+)$", re.I)
REJECT_OR_HOLD_RE = re.compile(
    r"(?:^(?:やらない|済んだ|いいえ|中止|Won't do|Already done|No\b|Don't\b|Do not\b|保留|見送|今回は見送|あとで|後で|差し戻|却下|[Hh]old\b|[Dd]efer\b|[Ss]kip\b|[Ll]ater\b|[Rr]eject\b|[Dd]ecline\b)|(?:マージ|投稿|送信|実行|反映|公開)しない)"
)


def approval_dir() -> str:
    return os.environ.get("YOUR_TURN_APPROVAL_DIR") or os.path.join(
        os.path.expanduser("~"), ".local", "state", "your-turn", "approvals"
    )


def parse_iso_dt(s: str) -> Optional[datetime.datetime]:
    if not s:
        return None
    txt = str(s).strip()
    try:
        dt = datetime.datetime.fromisoformat(txt.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.timezone.utc)
        return dt.astimezone(datetime.timezone.utc)
    except ValueError:
        return None


def origin_slug_of_dir(path_str: str) -> str:
    try:
        p = os.path.realpath(os.path.expanduser(path_str))
        if not os.path.isdir(p):
            return ""
        r = subprocess.run(
            ["git", "-C", p, "config", "--get", "remote.origin.url"],
            capture_output=True,
            text=True,
            timeout=2,
        )
        u = (r.stdout or "").strip()
    except Exception:
        return ""
    m = re.search(r"github\.com[:/]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$", u)
    return f"{m.group(1)}/{m.group(2)}".lower() if m else ""


def normalize_targets(raw: str) -> Set[str]:
    s = (raw or "").strip()
    if not s:
        return set()
    out: Set[str] = {s.lower()}

    for pm in PR_URL_RE.finditer(s):
        o, r, n = pm.groups()
        out.add(f"https://github.com/{o}/{r}/pull/{n}".lower())
        out.add(f"{o}/{r}#{n}".lower())
    for im in ISSUE_URL_RE.finditer(s):
        o, r, n = im.groups()
        out.add(f"https://github.com/{o}/{r}/issues/{n}".lower())
        out.add(f"{o}/{r}#{n}".lower())

    sm = SLUG_NUM_RE.match(s)
    if sm:
        o, r, n = sm.groups()
        out.add(f"{o}/{r}#{n}".lower())
        out.add(f"https://github.com/{o}/{r}/pull/{n}".lower())
        out.add(f"https://github.com/{o}/{r}/issues/{n}".lower())

    if not SCHEME_RE.match(s):
        tm = TOOL_PREFIX_RE.match(s)
        if tm:
            prefix, raw_p = tm.groups()
            if raw_p.startswith(("/", ".", "~")):
                try:
                    rp = os.path.realpath(os.path.expanduser(raw_p)).lower()
                    out.add(f"{prefix.lower()}:{rp}")
                except OSError:
                    pass
            else:
                out.add(f"{prefix.lower()}:{raw_p.lower()}")
        elif os.path.sep in s or s.startswith(".") or s.startswith("~"):
            if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:#\d+|@.+)?", s):
                try:
                    out.add(os.path.realpath(os.path.expanduser(s)).lower())
                except OSError:
                    pass
    return out


def purge_expired(adir: str, now_ts: float) -> None:
    if not os.path.isdir(adir):
        return
    for fn in os.listdir(adir):
        if not fn.endswith(".json"):
            continue
        p = os.path.join(adir, fn)
        try:
            with open(p, encoding="utf-8") as f:
                obj = json.load(f)
            if float(obj.get("expiresAt") or 0) < now_ts:
                os.unlink(p)
        except Exception:
            pass


def extract_item_scopes(item: dict, doc_id: str) -> tuple[Set[str], Set[str]]:
    """(関連スコープ集合, merge 照合用の主対象 PR slug#N 集合) を返す。"""
    scopes: Set[str] = set()
    primary_pr_refs: Set[str] = set()

    primary_url = str(item.get("url") or "").strip()
    for pm in PR_URL_RE.finditer(primary_url):
        o, r, n = pm.groups()
        primary_pr_refs.add(f"{o}/{r}#{n}".lower())

    texts = [primary_url, str(item.get("work") or "")]
    for lk in item.get("links") or []:
        u = lk.get("url") if isinstance(lk, dict) else lk
        if isinstance(u, str):
            texts.append(u)

    for raw in texts:
        t = raw.strip()
        if not t:
            continue
        scopes |= normalize_targets(t)
        for pm in PR_URL_RE.finditer(t):
            o, r, _n = pm.groups()
            slug = f"{o}/{r}".lower()
            scopes.add(slug)
            scopes.add(f"gh-release:{slug}")
        for im in ISSUE_URL_RE.finditer(t):
            o, r, _n = im.groups()
            slug = f"{o}/{r}".lower()
            scopes.add(slug)
            scopes.add(f"gh-release:{slug}")
        for gm in GH_REPO_URL_RE.finditer(t):
            o, r = gm.groups()
            r_clean = re.sub(r"\.git$", "", r)
            slug = f"{o}/{r_clean}".lower()
            scopes.add(slug)
            scopes.add(f"gh-release:{slug}")
        for sm in SLACK_URL_RE.finditer(t):
            scopes.add(sm.group(1).lower())
        for cm in CHATWORK_URL_RE.finditer(t):
            scopes.add(cm.group(1).lower())

    m_pr = BOARD_PR_ID_RE.match(doc_id)
    if m_pr:
        o, r, n = m_pr.groups()
        slug = f"{o}/{r}".lower()
        if doc_id.startswith("pr-"):
            primary_pr_refs.add(f"{slug}#{n}")
        scopes |= normalize_targets(f"{slug}#{n}")
        scopes.add(slug)
        scopes.add(f"gh-release:{slug}")

    if doc_id.lower().startswith("issue-") and not m_pr:
        scopes.add(doc_id[6:].lower())

    sm_doc = SLACK_DOC_RE.match(doc_id)
    if sm_doc:
        scopes.add(sm_doc.group(1).lower())

    cm_doc = CHATWORK_DOC_RE.match(doc_id)
    if cm_doc:
        scopes.add(cm_doc.group(1).lower())

    full_blob = " ".join(texts + [str(item.get("title") or ""), str(item.get("detail") or ""), doc_id])
    for lid in LINEAR_ID_RE.findall(full_blob):
        scopes.add(lid.lower())
    for em in EMAIL_RE.findall(full_blob):
        scopes.add(em.lower())

    return scopes, primary_pr_refs


def requested_scopes(raw_target: str, requested_norm: Set[str]) -> tuple[Set[str], Set[str], bool]:
    """要求された --target から (照合用スコープ, slug#N 集合, ローカルディレクトリ指定か) を返す。"""
    req_scopes = set(requested_norm)
    req_numbered: Set[str] = set()
    s = raw_target.strip()
    for pm in PR_URL_RE.finditer(s):
        o, r, n = pm.groups()
        req_numbered.add(f"{o}/{r}#{n}".lower())
    for im in ISSUE_URL_RE.finditer(s):
        o, r, n = im.groups()
        req_numbered.add(f"{o}/{r}#{n}".lower())
    sm = SLUG_NUM_RE.match(s)
    if sm:
        o, r, n = sm.groups()
        req_numbered.add(f"{o}/{r}#{n}".lower())

    cand_dir = ""
    if not SCHEME_RE.match(s):
        tm = TOOL_PREFIX_RE.match(s)
        if tm and tm.group(2).startswith(("/", ".", "~")):
            cand_dir = tm.group(2)
        elif os.path.sep in s or s.startswith(".") or s.startswith("~"):
            if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:#\d+|@.+)?", s):
                cand_dir = s
    is_local_dir = False
    if cand_dir:
        is_local_dir = os.path.isdir(os.path.expanduser(cand_dir))
        slug = origin_slug_of_dir(cand_dir)
        if slug:
            req_scopes.add(slug)
    return req_scopes, req_numbered, is_local_dir


def verify_board_item(item_path: str, adir: str, action: str, raw_target: str, requested_norm: Set[str]) -> Dict[str, str]:
    if not os.path.isfile(item_path):
        sys.exit(f"ボード項目ファイルが見つかりません: {item_path}")
    try:
        with open(item_path, encoding="utf-8") as f:
            raw = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit(f"ボード項目ファイルを読めません: {e}")
    item = raw.get("data") if isinstance(raw, dict) and isinstance(raw.get("data"), dict) else raw
    if not isinstance(item, dict):
        sys.exit("ボード項目ファイルの形式が不正です")

    replied_at = str(item.get("repliedAt") or "").strip()
    handled_at = str(item.get("handledAt") or "").strip()
    reply = str(item.get("reply") or "").strip()
    if not replied_at:
        sys.exit("未処理のボード返事（repliedAt > handledAt）がありません")
    if handled_at:
        r_dt, h_dt = parse_iso_dt(replied_at), parse_iso_dt(handled_at)
        if r_dt is not None and h_dt is not None:
            if h_dt >= r_dt:
                sys.exit("未処理のボード返事（repliedAt > handledAt）がありません")
        elif handled_at >= replied_at:
            sys.exit("未処理のボード返事（repliedAt > handledAt）がありません")

    if not reply or REJECT_OR_HOLD_RE.search(reply):
        sys.exit(f"承認として扱えない返事です（選択肢未選択・拒否・保留）: {reply or '(選択肢なし)'}")

    choices = item.get("choices")
    if isinstance(choices, list) and choices:
        valid_choices = [str(c).strip() for c in choices if str(c).strip()]
        if valid_choices and reply not in valid_choices:
            sys.exit(f"返事が choices に含まれていません: {reply}")

    explicit_id = str(item.get("id") or raw.get("doc_id") or "").strip()
    doc_id = explicit_id or os.path.splitext(os.path.basename(item_path))[0]
    item_scopes, item_numbered = extract_item_scopes(item, doc_id)
    req_scopes, req_numbered, is_local_dir = requested_scopes(raw_target, requested_norm)

    # 番号付き PR の merge 承認では、一致する PR 番号指定（owner/repo#N または PR URL）またはローカルクローンパスのみ許可し、
    # リポジトリ名単体（owner/repo）による別 PR マージ流用を拒否する
    if action == "merge" and item_numbered:
        if req_numbered:
            if not (item_numbered & req_numbered):
                sys.exit(f"ボード項目の PR 番号と --target の PR 番号が一致しません: {sorted(item_numbered)} vs {sorted(req_numbered)}")
        elif not is_local_dir:
            sys.exit(f"PR の merge 承認では PR 番号（owner/repo#番号 または URL）またはローカルクローンを指定してください: {raw_target}")

    # チャット直接発・メモ発以外の外部ソース紐づき項目では、スコープ交差を必須にする
    is_local_origin_doc = doc_id.startswith(("chat-", "note-"))
    if item_scopes and not is_local_origin_doc and not (item_scopes & req_scopes):
        sys.exit(f"ボード項目のスコープと --target が一致しません: {sorted(item_scopes)} vs {sorted(req_scopes)}")

    canonical_identity = explicit_id or str(item.get("url") or "").strip() or str(item.get("ask") or "").strip() or doc_id
    id_digest = hashlib.sha256(f"{canonical_identity}\0{replied_at}".encode("utf-8")).hexdigest()[:24]
    replay_key = f"{doc_id}@{replied_at}#{id_digest}"
    log_path = os.path.join(adir, "minted-replies.log")
    if os.path.isfile(log_path):
        with open(log_path, encoding="utf-8") as lf:
            used_hashes = {ln.strip().split("#")[-1] for ln in lf if ln.strip()}
        if id_digest in used_hashes:
            sys.exit(f"この返事からはすでに承認レコードを発行済みです: {canonical_identity}@{replied_at}")
    os.makedirs(adir, mode=0o700, exist_ok=True)
    with open(log_path, "a", encoding="utf-8") as lf:
        lf.write(replay_key + "\n")
    os.chmod(log_path, 0o600)
    return {"source": f"board:{doc_id}@{replied_at}"}


def cmd_grant(args: argparse.Namespace) -> int:
    if args.action not in VALID_ACTIONS:
        sys.exit(f"不正な action: {args.action}")
    if not args.target.strip():
        sys.exit("--target が空です")
    if args.ttl <= 0 or args.ttl > 86400:
        sys.exit("--ttl は 1〜86400 秒で指定してください")

    adir = approval_dir()
    os.makedirs(adir, mode=0o700, exist_ok=True)
    now_ts = time.time()
    purge_expired(adir, now_ts)

    requested_norm = normalize_targets(args.target)
    if not requested_norm:
        sys.exit("--target を正規化できません")

    if args.from_board:
        info = verify_board_item(os.path.expanduser(args.from_board), adir, args.action, args.target, requested_norm)
        source_str = info["source"]
    elif args.chat_approved:
        if not args.source.strip():
            sys.exit("--chat-approved には --source（会話での承認根拠）が必須です")
        source_str = f"chat:{args.source.strip()}"
    else:
        sys.exit("--from-board または --chat-approved のいずれかを指定してください")

    # 発行トークンには要求された --target の正規化値のみを格納し、同リポジトリ内の別 PR への流用を防ぐ
    norm = sorted(requested_norm)
    token_seed = f"{args.action}\0{args.target}\0{now_ts}\0{os.getpid()}"
    token_id = hashlib.sha256(token_seed.encode("utf-8")).hexdigest()[:20]
    rec = {
        "id": token_id,
        "action": args.action,
        "rawTarget": args.target.strip(),
        "normalizedTargets": norm,
        "source": source_str,
        "createdAt": now_ts,
        "expiresAt": now_ts + args.ttl,
    }
    fd, tmp = tempfile.mkstemp(prefix=".appr.", suffix=".tmp", dir=adir)
    dst = os.path.join(adir, f"{token_id}.json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(rec, f, ensure_ascii=False, indent=2)
            f.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, dst)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise

    print(json.dumps({"granted": token_id, "action": args.action, "target": args.target.strip()}, ensure_ascii=False))
    return 0


def cmd_consume(args: argparse.Namespace) -> int:
    if args.action not in VALID_ACTIONS:
        return 1
    adir = approval_dir()
    if not os.path.isdir(adir):
        return 1
    now_ts = time.time()
    purge_expired(adir, now_ts)

    wanted: Set[str] = set()
    for t in args.target or []:
        wanted |= normalize_targets(t)
    if not wanted:
        return 1

    candidates: List[tuple] = []
    for fn in sorted(os.listdir(adir)):
        if not fn.endswith(".json"):
            continue
        p = os.path.join(adir, fn)
        try:
            with open(p, encoding="utf-8") as f:
                rec = json.load(f)
        except Exception:
            continue
        if rec.get("action") != args.action:
            continue
        if float(rec.get("expiresAt") or 0) < now_ts:
            continue
        rec_targets = {str(x).lower() for x in (rec.get("normalizedTargets") or [])}
        if rec_targets & wanted:
            candidates.append((float(rec.get("createdAt") or 0), p, rec))

    if not candidates:
        return 1
    candidates.sort(key=lambda x: x[0])
    _, chosen_path, chosen_rec = candidates[0]
    try:
        os.unlink(chosen_path)
    except OSError:
        return 1
    print(json.dumps({"consumed": chosen_rec.get("id"), "source": chosen_rec.get("source")}, ensure_ascii=False))
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description="Manage one-time stop-rule approval records")
    sub = p.add_subparsers(dest="cmd", required=True)

    gr = sub.add_parser("grant")
    gr.add_argument("--action", required=True, choices=VALID_ACTIONS)
    gr.add_argument("--target", required=True)
    gr.add_argument("--from-board", default="")
    gr.add_argument("--chat-approved", action="store_true")
    gr.add_argument("--source", default="")
    gr.add_argument("--ttl", type=int, default=1800)

    cs = sub.add_parser("consume")
    cs.add_argument("--action", required=True, choices=VALID_ACTIONS)
    cs.add_argument("--target", action="append", default=[])

    args = p.parse_args()
    return cmd_grant(args) if args.cmd == "grant" else cmd_consume(args)


if __name__ == "__main__":
    sys.exit(main())
