#!/usr/bin/env python3
"""YOUR TURN!!! の項目を、元の置き場と突き合わせる。flow-board の集める手順から呼ぶ。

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
      待ちと保留の項目のうち、次のものを挙げる。済んだ待ち・だれも動かない待ち・期限の来た保留を、AI が覚えていなくても動かせるようにするため。
      - 待つ対象（url と waitFor）に書いた PR がマージされたか、マージされずに閉じたもの。links と detail の PR は見ない
      - waitFor に書いた日付（YYYY-MM-DD）がすべて今日より前のもの（会議や振り返り、効きを数える日を待つ項目）
      - waitFor が人のレビューを待つのに、項目に書いた開いている PR にレビューの依頼先（人もチームも）が無いもの。
        bot（CodeRabbit、Copilot など）が自動で始めるレビューを待つ項目は見ない
      - ON HOLD（column が you または省略で、hold が true）のうち、remindAt の日付（YYYY-MM-DD）が今日以前になったもの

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
import subprocess
import sys

PR_URL = re.compile(r"https://github\.com/([^/\s\"]+)/([^/\s\"]+)/pull/(\d+)")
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


def load_board(folder):
    """{項目の ID: (項目, 項目を文字列にしたもの)}"""
    items = {}
    for path in glob.glob(os.path.join(folder, "**", "*.json"), recursive=True):
        try:
            with open(path, encoding="utf-8") as f:
                item = json.load(f)
        except (OSError, ValueError):
            continue
        if isinstance(item, dict) and isinstance(item.get("data"), dict):
            item = item["data"]
        if isinstance(item, dict):
            items[os.path.splitext(os.path.basename(path))[0]] = (item, json.dumps(item, ensure_ascii=False))
    return items


def gh(args):
    """gh を実行して標準出力を返す。失敗したら None。"""
    try:
        r = subprocess.run(["gh"] + args, capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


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


def missing(args):
    board = load_board(args.board)
    found, failed = [], []

    for label, flag in (("自分の開いている PR", "--author=@me"), ("レビューを頼まれた PR", "--review-requested=@me")):
        out = gh(["search", "prs", flag, "--state=open", "-L", "100", "--json", "url,title"])
        if out is None:
            failed.append(label)
            continue
        for pr in json.loads(out):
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

    print("## ボードに無い対象")
    print("\n".join(found) if found else "なし")
    print("\n## 取得できなかったもの")
    print("\n".join(f"- {x}" for x in failed) if failed else "なし")


def parse_time(s):
    try:
        dt = datetime.datetime.fromisoformat(str(s).replace("Z", "+00:00"))
        return dt.replace(tzinfo=datetime.timezone.utc) if dt.tzinfo is None else dt
    except ValueError:
        return None


def human_activity(owner, repo, num, me):
    """PR についた、人のレビュー・行コメント・PR コメント。読めなければ None。"""
    jq = '.[] | {login: (.user.login // ""), type: (.user.type // ""), at: (.submitted_at // .created_at), state: (.state // ""), url: .html_url} | tojson'
    events = []
    for kind, path in (("review", f"repos/{owner}/{repo}/pulls/{num}/reviews"),
                       ("comment", f"repos/{owner}/{repo}/pulls/{num}/comments"),
                       ("pr-comment", f"repos/{owner}/{repo}/issues/{num}/comments")):
        out = gh(["api", f"{path}?per_page=100", "--paginate", "--jq", jq])
        if out is None:
            return None
        for line in out.splitlines():
            e = json.loads(line)
            login = e.get("login") or ""
            if e.get("type") == "Bot" or login == me or login.endswith("[bot]") or not e.get("at"):
                continue
            e["login"] = login or "ghost"
            e["kind"] = kind
            events.append(e)
    return events


def waiting_prs(item, waited_only=False):
    """待ちの項目に書いた PR（owner、repo、番号）。waited_only なら、待つ対象（url と waitFor）の PR だけにする。
    links と detail には、参考に入れたマージ済みの PR もあるため。"""
    keys = ("url", "waitFor") if waited_only else ("url", "detail", "waitFor")
    texts = [str(item.get(k, "")) for k in keys]
    if not waited_only:
        texts += [l if isinstance(l, str) else str((l or {}).get("url", "")) for l in item.get("links") or []]
    return sorted({m.groups() for t in texts for m in PR_URL.finditer(t)})


def woken(args):
    board = load_board(args.board)
    me = (gh(["api", "user", "--jq", ".login"]) or "").strip()
    found, failed, cache = [], [], {}
    for item_id, (item, _) in sorted(board.items()):
        if item.get("column") != "waiting":
            continue
        since = parse_time(item.get("updatedAt", ""))
        if since is None:
            failed.append(f"{item_id}（updatedAt を読めない）")
            continue
        prs = waiting_prs(item, waited_only=True) or waiting_prs(item, waited_only=False)
        for owner, repo, num in prs:
            key = (owner, repo, num)
            if key not in cache:
                cache[key] = human_activity(owner, repo, num, me) if me else None
            events = cache[key]
            url = f"https://github.com/{owner}/{repo}/pull/{num}"
            if events is None:
                failed.append(f"{item_id} の {url}")
                continue
            for e in sorted(events, key=lambda e: e["at"]):
                at = parse_time(e["at"])
                if at and at > since:
                    state = f" {e['state']}" if e["kind"] == "review" else ""
                    found.append(f"- {item_id}: {url} {e['kind']} {e['login']}{state} {e['at']} {e['url']}")

    print("## 人の動きがあった待ちの項目")
    print("\n".join(found) if found else "なし")
    print("\n## 取得できなかったもの")
    if not me:
        failed.insert(0, "GitHub のログイン名（gh api user）")
    print("\n".join(f"- {x}" for x in failed) if failed else "なし")


def valid_iso_date(s):
    if not isinstance(s, str):
        return None
    s = s.strip()
    if not DATE.fullmatch(s):
        return None
    try:
        return datetime.date.fromisoformat(s)
    except ValueError:
        return None


def done(args):
    board = load_board(args.board)
    today = args.today or datetime.date.today().isoformat()
    today_date = valid_iso_date(today)
    found, dated, unassigned, unheld, failed, cache = [], [], [], [], [], {}
    for item_id, (item, _) in sorted(board.items()):
        col = item.get("column") or "you"
        replied_at = str(item.get("repliedAt") or "")
        handled_at = str(item.get("handledAt") or "")
        has_unhandled = bool(replied_at) and (not handled_at or replied_at > handled_at)
        if col == "you" and item.get("hold") is True and not has_unhandled and today_date is not None:
            remind_date = valid_iso_date(item.get("remindAt") or "")
            if remind_date is not None and remind_date <= today_date:
                unheld.append(f"- {item_id}: 保留の期限 {remind_date.isoformat()} になった")
        if col != "waiting":
            continue
        wait_for = str(item.get("waitFor", ""))
        dates = DATE.findall(wait_for)
        if dates and max(dates) < today:
            dated.append(f"- {item_id}: {max(dates)} を過ぎた（{wait_for}）")
        for owner, repo, num in waiting_prs(item, waited_only=True):
            key = (owner, repo, num)
            if key not in cache:
                out = gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "--jq",
                          "{state, merged_at, reviewers: ((.requested_reviewers // []) + (.requested_teams // []) | length)} | tojson"])
                cache[key] = json.loads(out) if out else None
            pr = cache[key]
            url = f"https://github.com/{owner}/{repo}/pull/{num}"
            if pr is None:
                failed.append(f"{item_id} の {url}")
            elif pr.get("merged_at"):
                found.append(f"- {item_id}: {url} merged {pr['merged_at']}")
            elif pr.get("state") == "closed":
                found.append(f"- {item_id}: {url} closed")
            elif REVIEW_WAIT.search(wait_for) and (HUMAN_REVIEW.search(wait_for) or not BOT_REVIEW.search(wait_for)) and not pr.get("reviewers"):
                unassigned.append(f"- {item_id}: {url} にレビューの依頼先が無い（{wait_for}）")

    print("## PR が閉じた待ちの項目")
    print("\n".join(found) if found else "なし")
    print("\n## 日付を過ぎた待ちの項目")
    print("\n".join(dated) if dated else "なし")
    print("\n## レビューの依頼先が無い待ちの項目")
    print("\n".join(unassigned) if unassigned else "なし")
    print("\n## 保留の期限が来た項目")
    print("\n".join(unheld) if unheld else "なし")
    print("\n## 取得できなかったもの")
    print("\n".join(f"- {x}" for x in failed) if failed else "なし")


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    m = sub.add_parser("missing")
    m.add_argument("--board", required=True)
    m.add_argument("--issues")
    m.add_argument("--linear")
    m.add_argument("--notes", action="append")
    w = sub.add_parser("woken")
    w.add_argument("--board", required=True)
    d = sub.add_parser("done")
    d.add_argument("--board", required=True)
    d.add_argument("--today", default="")
    args = p.parse_args()
    if not os.path.isdir(args.board):
        sys.exit(f"ボードのフォルダが無い: {args.board}")
    {"missing": missing, "woken": woken, "done": done}[args.cmd](args)


if __name__ == "__main__":
    main()
