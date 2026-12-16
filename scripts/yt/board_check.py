#!/usr/bin/env python3
"""YOUR TURN!!! の項目を、元の置き場と突き合わせる。board の集める手順から呼ぶ。

使い方:
  board-check.py missing --board <フォルダ> [--issues <ファイル>] [--notes <フォルダ> ...]
      ボードのどの項目にも載っていない対象を挙げる。対象は、メモの「次にすること」の付いていない項目、
      担当 Issue（Linear または GitHub Issues）、自分の開いている PR、レビューを頼まれた開いている PR である。
      集めた担当 Issue は --issues（旧名 --linear も可）のファイルに 1 行 1 件で、行の頭に Issue の ID
      （例: "ABC-123 題名" または "owner/repo#42 題名"）を書いて渡す。渡さなければ Issue は見ない。
  board-check.py woken --board <フォルダ>
      待ちの項目のうち、待つ対象（url と waitFor、どちらも無ければ links と detail）に書いた PR に、
      項目の updatedAt より後に、人（bot でも自分でもない人）のレビュー・行コメント・PR コメントが付いたものを挙げる。
  board-check.py done --board <フォルダ> [--today YYYY-MM-DD]
      待ちの項目のうち、次のものを挙げる。済んだ待ち・だれも動かない待ちを、AI が覚えていなくても動かせるようにするため。
      - 待つ対象（url と waitFor）に書いた PR（URL、または PR 文脈での owner/repo#N）がマージされたか、マージされずに閉じたもの。links と detail の PR は見ない
      - waitFor に書いた日付（YYYY-MM-DD）がすべて今日より前のもの（会議や振り返り、効きを数える日を待つ項目）
      - waitFor が人のレビューを待つのに、項目に書いた開いている PR にレビューの依頼先（人もチームも）が無いもの。
        bot（CodeRabbit、Copilot など）が自動で始めるレビューを待つ項目は見ない
      - waitFor が CI を待っており、対象 PR の全チェックが通過したもの
      - waitFor に書いた別のボード項目 ID が DONE またはアーカイブ済み（ボード不在）のもの
      - waitFor または session 欄でセッション完了を待っており、MCP での状態確認が必要なもの

<フォルダ> は、Artifact の read_db（collection items）に out_dir を付けて書き出したフォルダである。
中の .json を 1 件 1 項目として読み、ファイル名を項目の ID とする。

載っているかは、次のとおりに見る。項目の中身は、どの欄に書いたかを問わず、文字列として探す。
- PR: 項目の ID が pr-<owner>-<リポジトリ名>-<番号>（または pr-<リポジトリ名>-<番号>）か、PR の URL が項目の中にある
- Issue: 項目の ID が issue-<Issue の ID>（GitHub Issues は issue-<owner>-<repo>-<番号>）か、Issue の ID が項目の中にある
- メモ: 同じ文書の項目（ID が note-<文書の名前> で始まるか、項目の中に <文書の名前>.md がある）があるか、
  メモの行に書いた項目の ID か Issue の ID が、ボードにある。文書の中のどの行の項目かまでは見ない
  （メモの項目は、文書ごとに 1 件にまとめることがあるため）

GitHub は gh で読む。読めなかったものは「取得できなかったもの」に出し、止まらない。
"""
import argparse
import datetime
import glob
import json
import os
import re
import sys

from yt.board_guard import apply_update_patch
from yt.decisions import load_retro_state
from yt.pr_checklist import extract_item_pr_refs, extract_unchecked_items, unchecked_digest

PR_URL = re.compile(r"https://github\.com/([^/\s\"]+)/([^/\s\"]+)/pull/(\d+)")
GH_ISSUE_URL = re.compile(r"https://github\.com/([^/\s\"]+)/([^/\s\"]+)/issues/(\d+)")
UNAMBIG_PR_DOC_ID = re.compile(r"^pr-([A-Za-z0-9_.]+)-([A-Za-z0-9_.]+)-(\d+)$")
UNAMBIG_ISSUE_DOC_ID = re.compile(r"^issue-([A-Za-z0-9_.]+)-([A-Za-z0-9_.]+)-(\d+)$")
DATE = re.compile(r"(?<!\d)(\d{4}-\d{2}-\d{2})(?!\d)")
REVIEW_WAIT = re.compile(r"レビュー|review|approve|承認", re.I)
HUMAN_REVIEW = re.compile(r"人の\s*(?:レビュー|承認)|human\s*(?:review|approval)", re.I)
# bot が自動で始めるレビュー。依頼先は要らない
BOT_REVIEW = re.compile(
    r"(?:coderabbit(?:\[bot\])?|copilot(?:\[bot\])?|(?:^|[^A-Za-z])bot)\s*(?:の\s*)?(?:自動\s*)?(?:レビュー|review|承認|approve)",
    re.I,
)
LINEAR_ID = re.compile(r"(?<![A-Za-z0-9])[A-Z][A-Z0-9]*-\d+(?!\d)")
GH_ISSUE_ID = re.compile(r"(?<![A-Za-z0-9_./-])[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+#\d+(?![A-Za-z0-9])")
PR_SLUG_REF = re.compile(r"(?<![A-Za-z0-9_./-])([A-Za-z0-9][A-Za-z0-9-]*)/([A-Za-z0-9_.-]+)#(\d+)(?![A-Za-z0-9])")
PR_CONTEXT_RE = re.compile(r"(?:^|[^A-Za-z])(?:PR|pull|merge|review|approve|CI)(?:$|[^A-Za-z])|マージ|レビュー|承認", re.I)
RETRO_WAIT = re.compile(r"flow-retro|(?:^|[^A-Za-z])retro(?:[^A-Za-z]|$)|数える|計測日|効果測定", re.I)
CI_WAIT = re.compile(r"(?:^|[^A-Za-z])CI(?:$|[^A-Za-z])|必須チェック|ステータスチェック|gh\s+pr\s+checks", re.I)
BOARD_ITEM_ID = re.compile(r"(?<![^\s,、。()（）「」『』\[\]\"'`])((?:pr|issue|chat|note|slack)-[^\s,、。()（）「」『』\[\]\"'`]+)")
SESSION_ID_RE = re.compile(r"(?<![A-Za-z0-9_-])(session_[A-Za-z0-9_-]+)(?![A-Za-z0-9_-])")
SESSION_WAIT_RE = re.compile(r"セッション|session", re.I)


def canonical_source_key(name):
    s = re.sub(r"\s+", " ", str(name or "").strip().lower())
    if s in ("github", "gh") or s.startswith("github "):
        return "github"
    if s in ("google calendar", "gcal", "calendar", "カレンダー"):
        return "calendar"
    if s.startswith("linear"):
        return "linear"
    if s.startswith("slack"):
        return "slack"
    if s.startswith("chatwork"):
        return "chatwork"
    return s


def load_board(folder):
    """{項目の ID: (項目, 項目を文字列にしたもの)}（_receipt 等の内部メタ文書は除く）"""
    items = {}
    for path in glob.glob(os.path.join(folder, "**", "*.json"), recursive=True):
        doc_id = os.path.splitext(os.path.basename(path))[0]
        if doc_id.startswith("_"):
            continue
        try:
            with open(path, encoding="utf-8") as f:
                item = json.load(f)
        except (OSError, ValueError):
            continue
        if isinstance(item, dict) and isinstance(item.get("data"), dict):
            item = item["data"]
        if isinstance(item, dict):
            items[doc_id] = (item, json.dumps(item, ensure_ascii=False))
    return items


def load_receipt(folder):
    """収集レシート（_receipt.json）があれば辞書で返す。無ければ None。"""
    for path in glob.glob(os.path.join(folder, "**", "_receipt.json"), recursive=True):
        try:
            with open(path, encoding="utf-8") as f:
                item = json.load(f)
        except (OSError, ValueError):
            return None
        if isinstance(item, dict) and isinstance(item.get("data"), dict):
            item = item["data"]
        return item if isinstance(item, dict) else None
    return None



def on_board(board, item_ids, needle_re):
    return any(i in item_ids or needle_re.search(text) for i, (_, text) in board.items())


def pr_on_board(board, url):
    owner, repo, num = PR_URL.match(url).groups()
    return on_board(
        board,
        {f"pr-{owner}-{repo}-{num}", f"pr-{repo}-{num}"},
        re.compile(re.escape(url) + r"(?!\d)"),
    )


def issue_on_board(board, issue_id):
    if "#" in issue_id:
        owner_repo, num = issue_id.split("#", 1)
        owner, repo = owner_repo.split("/", 1)
        url = f"https://github.com/{owner}/{repo}/issues/{num}"
        ids = {f"issue-{owner}-{repo}-{num}", f"issue-{repo}-{num}"}
        needle = re.compile(
            r"(?:(?<![A-Za-z0-9_./-])" + re.escape(issue_id) + r"(?![A-Za-z0-9])|"
            + re.escape(url) + r"(?!\d))"
        )
        return on_board(board, ids, needle)
    return on_board(board, {f"issue-{issue_id}"}, re.compile(r"(?<![A-Za-z0-9])" + re.escape(issue_id) + r"(?!\d)"))


def extract_issue_ids(text):
    return LINEAR_ID.findall(text) + GH_ISSUE_ID.findall(text)


def unchecked_notes(folders):
    """メモの「次にすること」の付いていない項目を (パス, 行番号, 文) で返す。archive の中は読まない。"""
    for folder in folders:
        expanded = os.path.expanduser(folder)
        if not os.path.isdir(expanded):
            continue
        for path in sorted(glob.glob(os.path.join(expanded, "**", "*.md"), recursive=True)):
            if "archive" in os.path.relpath(path, expanded).split(os.sep):
                continue
            try:
                with open(path, encoding="utf-8") as f:
                    lines = f.read().splitlines()
            except OSError:
                continue
            inside = False
            for n, line in enumerate(lines, 1):
                if re.match(r"#+\s", line):
                    inside = re.match(r"#+\s*(?:次にすること|Next actions?)\s*$", line, re.I) is not None
                    continue
                m = re.match(r"\s*[-*]\s+\[ \]\s+(.*)", line)
                if inside and m:
                    yield path, n, m.group(1).strip()


def note_on_board(board, path, text):
    stem = os.path.splitext(os.path.basename(path))[0]
    if any(i.startswith(f"note-{stem}") or f"{stem}.md" in t for i, (_, t) in board.items()):
        return True
    if any(re.search(r"(?<![\w-])" + re.escape(i) + r"(?![\w-])", text) for i in board):
        return True
    return any(issue_on_board(board, x) for x in extract_issue_ids(text))


def _overlay_changes(board, changes_path):
    """書き込み予定の変更 JSON（{"<id>": {...}}）を board.writes と同じ CLEAR 規則でメモリ上の board へ重ねて返す。"""
    if not changes_path:
        return board
    try:
        with open(changes_path, encoding="utf-8") as f:
            changes = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit(f"変更のファイルを読めない: {e}")
    if not isinstance(changes, dict) or not all(isinstance(v, dict) for v in changes.values()):
        sys.exit('変更のファイルは {"<項目の ID>": {欄: 値}} の形で書く')
    from yt.board import CLEAR, FORBIDDEN

    merged = dict(board)
    for item_id, patch in changes.items():
        if str(item_id).startswith("_"):
            continue
        cleaned = {k: v for k, v in patch.items() if k not in FORBIDDEN}
        old = merged[item_id][0] if item_id in merged else None
        if old is not None:
            cur = dict(old)
            moved = any(k in patch and patch[k] != old.get(k) for k in ("column", "ask"))
            if moved:
                staying_done = old.get("column") == "done" and patch.get("column", "done") == "done"
                keep_wait_for = "column" not in patch and "waitFor" not in patch
                for ck, cv in CLEAR.items():
                    if staying_done and ck in ("doneReason", "doneUncheckedDigest", "donePrUrls"):
                        continue
                    if keep_wait_for and ck == "waitFor":
                        continue
                    cur[ck] = cv
            cur = apply_update_patch(cur, cleaned)
        else:
            cur = apply_update_patch({}, cleaned)
        merged[item_id] = (cur, json.dumps(cur, ensure_ascii=False))
    return merged


def _load_receipt_override(receipt_path):
    """--receipt で渡された今回のレシート JSON（sources 配列 / _receipt 辞書 / board receipt 出力配列）を読む。"""
    try:
        with open(receipt_path, encoding="utf-8") as f:
            raw = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit(f"レシートのファイルを読めない: {e}")
    if isinstance(raw, list):
        if raw and isinstance(raw[0], dict) and isinstance(raw[0].get("data"), dict) and isinstance(raw[0]["data"].get("sources"), list):
            return raw[0]["data"]
        return {"sources": raw}
    if isinstance(raw, dict):
        if isinstance(raw.get("data"), dict) and isinstance(raw["data"].get("sources"), list):
            return raw["data"]
        if isinstance(raw.get("sources"), list):
            return raw
    sys.exit("レシート JSON の形式が不正です（sources 配列または board receipt 出力を指定してください）")


def missing(args, github_provider=None):
    board = _overlay_changes(load_board(args.board), getattr(args, "changes", ""))
    found, failed = [], []

    if github_provider is not None:
        for label, flag in (("自分の開いている PR", "--author=@me"), ("レビューを頼まれた PR", "--review-requested=@me")):
            prs = github_provider.open_prs(flag)
            if prs is None:
                failed.append(label)
                continue
            for pr in prs:
                if PR_URL.match(pr["url"]) and not pr_on_board(board, pr["url"]):
                    found.append(f"- {label}: {pr['url']} {pr['title']}")

    issue_file = args.issues or args.linear
    if issue_file:
        try:
            with open(issue_file, encoding="utf-8") as f:
                for raw in f:
                    line = raw.strip()
                    if not line:
                        continue
                    head = line.split()[0]
                    m = LINEAR_ID.fullmatch(head) or GH_ISSUE_ID.fullmatch(head)
                    if m and not issue_on_board(board, m.group(0)):
                        found.append(f"- 担当 Issue: {line}")
        except OSError:
            failed.append(f"Issue（{issue_file} を読めない）")
    else:
        failed.append("Issue（--issues が無いので見ていない）")

    for path, n, text in unchecked_notes(args.notes or []):
        if not note_on_board(board, path, text):
            found.append(f"- メモ: {path}:{n} {text}")

    # W2: 収集レシート（_receipt.json または --receipt）の未確認発生源・古い確認時刻・期待発生源の欠落を missing として浮上させる
    receipt_override = getattr(args, "receipt", "")
    receipt_doc = _load_receipt_override(receipt_override) if receipt_override else load_receipt(args.board)
    seen_sources = {}
    now_dt = parse_time(args.now) if getattr(args, "now", "") else datetime.datetime.now(datetime.timezone.utc)
    max_age_h = float(getattr(args, "max_receipt_age_hours", 0) or 0)
    if isinstance(receipt_doc, dict) and isinstance(receipt_doc.get("sources"), list):
        for s in receipt_doc["sources"]:
            if not isinstance(s, dict):
                continue
            sname = str(s.get("name") or "").strip()
            if not sname:
                continue
            seen_sources[sname.lower()] = s
            seen_sources[canonical_source_key(sname)] = s
            if s.get("status") == "unverified":
                reason = str(s.get("reason") or "連携切れ・取得失敗").strip()
                msg = f"未確認の発生源: {sname}（{reason}）"
                found.append(f"- {msg}")
                failed.append(msg)
            elif max_age_h > 0 and now_dt is not None:
                chk_dt = parse_time(s.get("checkedAt") or receipt_doc.get("updatedAt") or "")
                if chk_dt is None or (now_dt - chk_dt).total_seconds() > max_age_h * 3600:
                    msg = f"未確認の発生源: {sname}（確認時刻が {int(max_age_h)} 時間以上前または不明）"
                    found.append(f"- {msg}")
                    failed.append(msg)

    expected = [x.strip() for x in (args.expected_sources or "").split(",") if x.strip()]
    for exp in expected:
        if exp.lower() not in seen_sources and canonical_source_key(exp) not in seen_sources:
            msg = f"未確認の発生源: {exp}（収集レシートに記録なし）"
            found.append(f"- {msg}")
            failed.append(msg)

    # W3: 計測日が到来したのに retro 未実施（または個別計測未了）の項目を missing に混ぜる
    today_str = args.today or datetime.date.today().isoformat()
    latest_retro_end = ""
    measured_by_item = {}

    def _norm_local_date(raw_val):
        s = str(raw_val or "").strip()
        if not s:
            return ""
        if re.fullmatch(r"\d{4}-\d{2}-\d{2}", s):
            return s
        dt_v = parse_time(s)
        if dt_v is not None:
            return dt_v.astimezone().date().isoformat()
        return s[:10] if re.fullmatch(r"\d{4}-\d{2}-\d{2}.*", s) else ""

    def _record_measured(key, val):
        k = str(key or "").strip()
        d = _norm_local_date(val)
        if k and d and d > measured_by_item.get(k, ""):
            measured_by_item[k] = d

    if args.digest and os.path.isfile(os.path.expanduser(args.digest)):
        try:
            with open(os.path.expanduser(args.digest), encoding="utf-8") as f:
                dg = json.load(f)
            if isinstance(dg, dict):
                for p in dg.get("periods") or []:
                    if isinstance(p, dict) and ".." in str(p.get("period") or ""):
                        end_d = str(p["period"]).split("..", 1)[1][:10]
                        if end_d > latest_retro_end:
                            latest_retro_end = end_d
                if isinstance(dg.get("measuredItems"), dict):
                    for mk, mv in dg["measuredItems"].items():
                        _record_measured(mk, mv)
        except (OSError, ValueError):
            pass
    rs = load_retro_state()
    active_watch_ids = set()
    if isinstance(rs, dict):
        last_run = _norm_local_date(rs.get("last_run_at"))
        if last_run and last_run > latest_retro_end:
            latest_retro_end = last_run
        if isinstance(rs.get("measuredItems"), dict):
            for mk, mv in rs["measuredItems"].items():
                _record_measured(mk, mv)
        if isinstance(rs.get("watches"), list):
            for w in rs["watches"]:
                if not isinstance(w, dict):
                    continue
                wid = str(w.get("id") or "").strip()
                if not wid:
                    continue
                if str(w.get("status") or "").strip().lower() == "closed":
                    if w.get("closedAt"):
                        _record_measured(wid, w.get("closedAt"))
                else:
                    active_watch_ids.add(wid)

    for item_id, (item, _) in sorted(board.items()):
        col = item.get("column") or "you"
        if col == "done":
            continue
        wait_for = str(item.get("waitFor") or "")
        ask_detail = f"{item.get('ask', '')} {item.get('detail', '')} {wait_for}"
        dates = DATE.findall(wait_for)
        if dates and max(dates) <= today_str and RETRO_WAIT.search(ask_detail):
            due_d = max(dates)
            watch_id = str(item.get("watchId") or "").strip()
            item_measured = max(
                _norm_local_date(item.get("measuredAt")),
                measured_by_item.get(item_id, ""),
                measured_by_item.get(watch_id, "") if watch_id else "",
            )
            # watchId や個別計測記録（measuredAt / measuredItems）がある場合は全体 last_run_at だけで消さず個別判定する
            if watch_id or item_measured:
                if watch_id and watch_id in active_watch_ids and (not item_measured or item_measured < due_d):
                    found.append(f"- 計測日到来（個別計測未了）: {item_id} ({due_d} / watch:{watch_id} / {wait_for})")
                elif not item_measured or item_measured < due_d:
                    found.append(f"- 計測日到来（個別計測未了）: {item_id} ({due_d} / {wait_for})")
            elif not latest_retro_end or latest_retro_end < due_d:
                found.append(f"- 計測日到来（retro 未実施）: {item_id} ({due_d} / {wait_for})")

    print("## ボードに無い対象")
    print("\n".join(found) if found else "なし")
    print("\n## 取得できなかったもの")
    print("\n".join(f"- {x}" for x in failed) if failed else "なし")


DONE_WOKEN = "人の動きがあったユーザーの DONE の PR"


def parse_time(s):
    try:
        dt = datetime.datetime.fromisoformat(str(s).replace("Z", "+00:00"))
        return dt.replace(tzinfo=datetime.timezone.utc) if dt.tzinfo is None else dt
    except ValueError:
        return None


def waiting_prs(item, waited_only=False):
    """待ちの項目に書いた PR（owner、repo、番号）。waited_only なら、待つ対象（url と waitFor）の PR だけにする。
    links と detail には、参考に入れたマージ済みの PR もあるため。"""
    keys = ("url", "waitFor") if waited_only else ("url", "detail", "waitFor")
    texts = [str(item.get(k, "")) for k in keys]
    if not waited_only:
        texts += [l if isinstance(l, str) else str((l or {}).get("url", "")) for l in item.get("links") or []]
    found = {m.groups() for t in texts for m in PR_URL.finditer(t)}
    if waited_only:
        wait_text = str(item.get("waitFor", ""))
        if PR_CONTEXT_RE.search(wait_text):
            for m in PR_SLUG_REF.finditer(wait_text):
                found.add(m.groups())
    return sorted(found)


def _primary_hold_prs(item_id, item):
    found = {m.groups() for m in PR_URL.finditer(str(item.get("url") or ""))}
    if not found:
        m = UNAMBIG_PR_DOC_ID.match(item_id)
        if m:
            found.add(m.groups())
    return sorted(found)


def _primary_hold_issues(item_id, item):
    found = {m.groups() for m in GH_ISSUE_URL.finditer(str(item.get("url") or ""))}
    if not found:
        m = UNAMBIG_ISSUE_DOC_ID.match(item_id)
        if m:
            found.add(m.groups())
    return sorted(found)


def _latest_hold_touch(item):
    best = None
    for k in ("holdAt", "updatedAt", "repliedAt", "handledAt"):
        dt = parse_time(item.get(k, ""))
        if dt is not None and (best is None or dt > best):
            best = dt
    return best


def _hold_start_for_stale(item):
    """ON HOLD 長期保留の起点時刻。holdAt があれば優先し、未記録の旧項目のみ最終更新にフォールバックする。"""
    dt_hold = parse_time(item.get("holdAt", ""))
    return dt_hold if dt_hold is not None else _latest_hold_touch(item)


def _hold_since_for_woken(item):
    """ON HOLD 起床判定の基準時刻。holdAt があれば非回答メタ更新（updatedAt）で前倒しして人の動きを取りこぼさないよう max(holdAt, repliedAt, handledAt) を使う。"""
    dt_hold = parse_time(item.get("holdAt", ""))
    if dt_hold is None:
        return _latest_hold_touch(item)
    best = dt_hold
    for k in ("repliedAt", "handledAt"):
        dt = parse_time(item.get(k, ""))
        if dt is not None and dt > best:
            best = dt
    return best


def _last_reply(item):
    """最新の返事。reply が最新で、replies は保存のたびに末尾に足す（時刻の文字列は桁が揃わないので比べない）。"""
    latest = str(item.get("reply") or "").strip()
    if latest:
        return latest
    reps = [r for r in item.get("replies") or [] if isinstance(r, dict)]
    return str(reps[-1].get("reply") or "").strip() if reps else ""


def _done_since(item):
    """ユーザーが済みにした時刻。返事の時刻を優先し、無い項目（前の版で済みにしたもの）は updatedAt を使う。"""
    times = [t for t in (parse_time(item.get(k, "")) for k in ("repliedAt", "handledAt") if item.get(k)) if t is not None]
    return max(times) if times else parse_time(item.get("updatedAt", ""))


def _print_sections(sections, failed_title="取得できなかったもの"):
    for i, (title, lines) in enumerate(sections):
        print(("\n" if i else "") + f"## {title}")
        if title == failed_title:
            print("\n".join(f"- {x}" for x in lines) if lines else "なし")
        else:
            print("\n".join(lines) if lines else "なし")


def woken(args, github_provider=None):
    _print_sections(woken_sections(load_board(args.board), github_provider))


def woken_sections(board, github_provider=None):
    """[(見出し, 行の一覧)]。人の動きがあった待ち・ON HOLD の項目、ユーザーが DONE にした PR と、取得できなかったもの。"""
    if github_provider is None:
        return [("人の動きがあった待ちの項目", []), ("人の動きがあった ON HOLD の項目", []), (DONE_WOKEN, []), ("取得できなかったもの", [])]
    me = None
    found, hold_found, done_found, failed, cache, issue_cache = [], [], [], [], {}, {}
    for item_id, (item, _) in sorted(board.items()):
        col = item.get("column") or "you"
        if col == "done":
            # ユーザーが済みにした PR は、head の変化（bot の rebase を含む）では戻さず、人の push とレビュー依頼でだけ戻す。
            # 「やらない」は閉じるまで戻さない（閉じた PR は戻す先が無い）
            if item.get("doneBy") != "user" or _last_reply(item) == "やらない" or not hasattr(github_provider, "human_pushes_and_review_requests"):
                continue
            prs = _primary_hold_prs(item_id, item)
            since = _done_since(item) if prs else None
            if prs and since is None:
                failed.append(f"{item_id}（済みにした時刻を読めない）")
                continue
            for owner, repo, num in prs:
                if me is None:
                    me = github_provider.current_login()
                url = f"https://github.com/{owner}/{repo}/pull/{num}"
                pr = github_provider.pull_status(owner, repo, num)
                if pr is not None and pr.get("state") == "closed":
                    continue
                head = str(item.get("state") or "").split(":", 1)[0].strip()
                head = head if re.fullmatch(r"[0-9a-fA-F]{7,40}", head) else ""
                events = github_provider.human_pushes_and_review_requests(owner, repo, num, me, head) if me and pr is not None else None
                if events is None:
                    failed.append(f"{item_id} の {url}")
                    continue
                hits = []
                for e in sorted(events, key=lambda e: e["at"]):
                    at = parse_time(e["at"])
                    after = parse_time(e.get("after") or "")
                    if e["kind"] != "undetermined" and at and (e.get("fresh") or at > since or (after is not None and after > since)):
                        hits.append(f"- {item_id}: {url} {e['kind']} {e['login']} {e['at']} {e['url']}".rstrip())
                done_found.extend(hits)
                unknown = [e for e in events if e["kind"] == "undetermined"]
                if unknown and not hits:
                    failed.append(f"{item_id} の {url}（判定できない［{unknown[0]['login']}］。項目の版が履歴に無く人の commit があるか、commit が多すぎて一覧に出ない。DONE のあとに人が積んだかを PR で確かめる）")
            continue
        is_waiting = col == "waiting"
        is_hold = col == "you" and bool(item.get("hold"))
        if not is_waiting and not is_hold:
            continue
        since = parse_time(item.get("updatedAt", "")) if is_waiting else _hold_since_for_woken(item)
        if since is None:
            failed.append(f"{item_id}（updatedAt を読めない）")
            continue
        target_out = found if is_waiting else hold_found
        hold_issues = _primary_hold_issues(item_id, item) if is_hold else []
        prs = (waiting_prs(item, waited_only=True) or waiting_prs(item, waited_only=False)) if is_waiting else (
            _primary_hold_prs(item_id, item) or ([] if hold_issues else waiting_prs(item, waited_only=False))
        )
        for owner, repo, num in prs:
            key = (owner, repo, num)
            if me is None:
                me = github_provider.current_login()
            if key not in cache:
                cache[key] = github_provider.human_activity(owner, repo, num, me) if me else None
            events = cache[key]
            url = f"https://github.com/{owner}/{repo}/pull/{num}"
            if events is None:
                failed.append(f"{item_id} の {url}")
                continue
            for e in sorted(events, key=lambda e: e["at"]):
                at = parse_time(e["at"])
                if at and at > since:
                    state = f" {e['state']}" if e["kind"] == "review" else ""
                    target_out.append(f"- {item_id}: {url} {e['kind']} {e['login']}{state} {e['at']} {e['url']}")
        if is_hold and hasattr(github_provider, "issue_human_activity"):
            for owner, repo, num in _primary_hold_issues(item_id, item):
                ikey = (owner, repo, num)
                if me is None:
                    me = github_provider.current_login()
                if ikey not in issue_cache:
                    issue_cache[ikey] = github_provider.issue_human_activity(owner, repo, num, me) if me else None
                ievents = issue_cache[ikey]
                iurl = f"https://github.com/{owner}/{repo}/issues/{num}"
                if ievents is None:
                    failed.append(f"{item_id} の {iurl}")
                    continue
                for e in sorted(ievents, key=lambda e: e["at"]):
                    at = parse_time(e["at"])
                    if at and at > since:
                        target_out.append(f"- {item_id}: {iurl} {e['kind']} {e['login']} {e['at']} {e['url']}")

    if me == "":
        failed.insert(0, "GitHub のログイン名（gh api user）")
    return [("人の動きがあった待ちの項目", found), ("人の動きがあった ON HOLD の項目", hold_found), (DONE_WOKEN, done_found), ("取得できなかったもの", failed)]


def done(args, github_provider=None):
    _print_sections(done_sections(load_board(args.board), args.today, github_provider, getattr(args, "hold_stale_days", 14)))


def done_sections(board, today="", github_provider=None, hold_stale_days=14):
    """[(見出し, 行の一覧)]。済んだ待ち・だれも動かない待ち・見直す ON HOLD と、取得できなかったもの。"""
    today = today or datetime.date.today().isoformat()
    try:
        today_date = datetime.date.fromisoformat(today)
    except ValueError:
        today_date = datetime.date.today()
    hold_stale_days = int(hold_stale_days or 14)
    found, dated, unassigned, ci_passed, item_done, session_check, done_unchecked, failed = [], [], [], [], [], [], [], []
    hold_closed, hold_stale, hold_sessions = [], [], []
    cache, ci_cache, issue_cache = {}, {}, {}
    for item_id, (item, _) in sorted(board.items()):
        col = item.get("column") or "you"
        if col == "done":
            if github_provider is None or item.get("doneBy") == "user":
                continue
            pr_refs = extract_item_pr_refs(item)
            if not pr_refs:
                continue
            all_unchecked = []
            pr_hits = []
            for owner, repo, num in pr_refs:
                key = (owner, repo, num)
                if key not in cache:
                    cache[key] = github_provider.pull_status(owner, repo, num)
                pr = cache[key]
                url = f"https://github.com/{owner}/{repo}/pull/{num}"
                if pr is None:
                    failed.append(f"{item_id} の {url}")
                    continue
                u_items = extract_unchecked_items(str(pr.get("body") or ""))
                if u_items:
                    all_unchecked.extend(u_items)
                    pr_hits.append((url, u_items))
            if all_unchecked:
                cur_digest = unchecked_digest(all_unchecked)
                if item.get("doneReason") and item.get("doneUncheckedDigest") == cur_digest:
                    continue
                for url, u_items in pr_hits:
                    done_unchecked.append(f"- {item_id}: {url} に未チェック項目が {len(u_items)} 件残っている（例: {u_items[0]}）")
            continue
        if col == "you" and bool(item.get("hold")):
            last_dt = _hold_start_for_stale(item)
            if last_dt is not None and hold_stale_days > 0:
                age_days = (today_date - last_dt.date()).days
                if age_days >= hold_stale_days:
                    hold_stale.append(f"- {item_id}: {last_dt.date().isoformat()} から {age_days} 日経過")
            h_sids = set(SESSION_ID_RE.findall(str(item.get("waitFor") or "")))
            raw_hs = str(item.get("session") or "").strip()
            if raw_hs:
                h_sids.add(raw_hs)
            if h_sids:
                hold_sessions.append(f"- {item_id}: {', '.join(sorted(h_sids))}")
            if github_provider is not None:
                for owner, repo, num in _primary_hold_prs(item_id, item):
                    key = (owner, repo, num)
                    if key not in cache:
                        cache[key] = github_provider.pull_status(owner, repo, num)
                    pr = cache[key]
                    url = f"https://github.com/{owner}/{repo}/pull/{num}"
                    if pr is None:
                        failed.append(f"{item_id} の {url}")
                    elif pr.get("merged_at"):
                        hold_closed.append(f"- {item_id}: {url} merged {pr['merged_at']}")
                    elif pr.get("state") == "closed":
                        hold_closed.append(f"- {item_id}: {url} closed")
                if hasattr(github_provider, "issue_status"):
                    for owner, repo, num in _primary_hold_issues(item_id, item):
                        ikey = (owner, repo, num)
                        if ikey not in issue_cache:
                            issue_cache[ikey] = github_provider.issue_status(owner, repo, num)
                        iss = issue_cache[ikey]
                        iurl = f"https://github.com/{owner}/{repo}/issues/{num}"
                        if iss is None:
                            failed.append(f"{item_id} の {iurl}")
                        elif iss.get("state") == "closed":
                            closed_at = str(iss.get("closed_at") or "").strip()
                            suffix = f" closed {closed_at}" if closed_at else " closed"
                            hold_closed.append(f"- {item_id}: {iurl}{suffix}")
            continue
        if col != "waiting":
            continue
        wait_for = str(item.get("waitFor", ""))
        dates = DATE.findall(wait_for)
        if dates and max(dates) < today:
            dated.append(f"- {item_id}: {max(dates)} を過ぎた（{wait_for}）")
        # ボード項目 ID 待ち（DONE またはアーカイブ済みでボード不在）
        for ref_id in sorted({m.group(1) for m in BOARD_ITEM_ID.finditer(wait_for)}):
            if ref_id == item_id:
                continue
            ref_entry = board.get(ref_id)
            if ref_entry is None:
                item_done.append(f"- {item_id}: 参照先 {ref_id} がアーカイブ済みまたは不在（{wait_for}）")
            elif (ref_entry[0].get("column") or "you") == "done":
                item_done.append(f"- {item_id}: 参照先 {ref_id} が DONE（{wait_for}）")
        # セッション ID 待ち（MCP で状態確認が必要な待ち）
        sess_ids = sorted({m.group(1) for m in SESSION_ID_RE.finditer(wait_for)})
        if sess_ids:
            session_check.append(f"- {item_id}: {', '.join(sess_ids)}（{wait_for}）")
        elif item.get("session") and SESSION_WAIT_RE.search(wait_for):
            session_check.append(f"- {item_id}: {item['session']}（{wait_for}）")

        if github_provider is None:
            continue
        for owner, repo, num in waiting_prs(item, waited_only=True):
            key = (owner, repo, num)
            if key not in cache:
                cache[key] = github_provider.pull_status(owner, repo, num)
            pr = cache[key]
            url = f"https://github.com/{owner}/{repo}/pull/{num}"
            if pr is None:
                failed.append(f"{item_id} の {url}")
            elif pr.get("merged_at"):
                found.append(f"- {item_id}: {url} merged {pr['merged_at']}")
            elif pr.get("state") == "closed":
                found.append(f"- {item_id}: {url} closed")
            else:
                if REVIEW_WAIT.search(wait_for) and (HUMAN_REVIEW.search(wait_for) or not BOT_REVIEW.search(wait_for)) and not pr.get("reviewers"):
                    unassigned.append(f"- {item_id}: {url} にレビューの依頼先が無い（{wait_for}）")
                if CI_WAIT.search(wait_for) and hasattr(github_provider, "pull_checks_passed"):
                    if key not in ci_cache:
                        ci_cache[key] = github_provider.pull_checks_passed(owner, repo, num)
                    if ci_cache[key] is True:
                        ci_passed.append(f"- {item_id}: {url} の CI が通過（{wait_for}）")

    return [
        ("PR が閉じた待ちの項目", found),
        ("日付を過ぎた待ちの項目", dated),
        ("レビューの依頼先が無い待ちの項目", unassigned),
        ("CI が通った待ちの項目", ci_passed),
        ("参照先の項目が終わった待ちの項目", item_done),
        ("セッション状態の確認が必要な待ちの項目", session_check),
        ("PR 本文に未チェックの確認項目が残る DONE 項目", done_unchecked),
        ("対象が閉じた ON HOLD の項目", hold_closed),
        ("長期保留（見直し対象）の ON HOLD の項目", hold_stale),
        ("セッション状態の確認が必要な ON HOLD の項目", hold_sessions),
        ("取得できなかったもの", failed),
    ]


def main(argv=None, github_provider=None) -> int:
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    m = sub.add_parser("missing")
    m.add_argument("--board", required=True)
    m.add_argument("--changes", default="")
    m.add_argument("--receipt", default="")
    m.add_argument("--issues")
    m.add_argument("--linear")
    m.add_argument("--notes", action="append")
    m.add_argument("--expected-sources", default="")
    m.add_argument("--max-receipt-age-hours", type=float, default=0)
    m.add_argument("--now", default="")
    m.add_argument("--today", default="")
    m.add_argument("--digest", default="")
    w = sub.add_parser("woken")
    w.add_argument("--board", required=True)
    d = sub.add_parser("done")
    d.add_argument("--board", required=True)
    d.add_argument("--today", default="")
    d.add_argument("--hold-stale-days", type=int, default=14)
    args = p.parse_args(argv)
    if not os.path.isdir(args.board):
        sys.exit(f"ボードのフォルダが無い: {args.board}")
    {"missing": missing, "woken": woken, "done": done}[args.cmd](args, github_provider=github_provider)
    return 0


if __name__ == "__main__":
    sys.exit(main())
