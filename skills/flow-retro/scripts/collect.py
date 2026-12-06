#!/usr/bin/env python3
"""振り返りの材料を、Claude Code のセッションの記録から、毎回同じ数え方で集める。

使い方: collect.py --since YYYY-MM-DD --out <書き出すフォルダ> [--board <フォルダ> ...] [--skills <フォルダ>]

標準出力に、数えた結果を Markdown で出す。<書き出すフォルダ> には、次の 2 つを書く。会話の中身を含むので、
書き出すフォルダはリポジトリの外にする。
- messages.jsonl: 人が打った発言を 1 行 1 件（読む手順で、訂正かどうかを判定するのに使う）
- replies.jsonl: YOUR TURN!!! の返事を 1 行 1 件。項目の ID と repliedAt が同じものは 1 件にする。
  返事の履歴に、そのとき出ていた detail と choices があれば、それと、おすすめの答え（recommended）、
  おすすめの答えを選んだか（adopted。補足の中身は見ない）を出す。url と work は、戻す PR を探すのに使う。
  拾う元は 2 つある。--board に渡したフォルダ（Artifact の read_db に out_dir を付けて、collection items と
  archive を書き出したもの）と、セッションが out_dir を付けずに read_db で読んだ結果である。
  項目の返事の履歴（replies）と、最新の返事（reply・replyNote・repliedAt）の両方を拾う。

スキルを使った跡は、次の 3 つから数える。サブエージェントの記録（subagents/ の下）は、本体と分けて数える。
- Skill ツールの呼び出し（Plugin 名前空間 your-turn:flow-board 等を含む）
- スキルのファイル（SKILL.md、references/、playbooks/）の読み込み。Read ツールと、Bash の cat・sed・head など
- ほかのセッションとエージェントへの依頼文（create_session、start_session、send_message、Agent）に書いたスキルの名前
"""
import argparse
import collections
import glob
import json
import os
import re
import subprocess
import sys

REMINDER = re.compile(r"<system-reminder>.*?</system-reminder>", re.S)
READERS = {"cat", "sed", "head", "tail", "less", "more", "bat", "nl", "view"}
SKILL_FILE = re.compile(r"(?:^|[\s'\"/=])([a-z0-9-]+)/(SKILL\.md|(?:references|playbooks)/[^\s'\"|;&)<>]+\.md)")
DELEGATE = ("create_session", "start_session", "send_message")
DEFAULT_SKILLS = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))


def text_of(content):
    """発言の本文。ツールの結果だけの発言は None。"""
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return None
    if any(isinstance(x, dict) and x.get("type") == "tool_result" for x in content):
        return None
    return "\n".join(x.get("text", "") for x in content if isinstance(x, dict) and x.get("type") == "text")


def typed_by_human(d):
    origin = d.get("origin")
    kind = origin.get("kind") if isinstance(origin, dict) else None
    return kind == "human" and not d.get("textNotTyped") and not d.get("isMeta") and not d.get("isSidechain")


def bash_reads(command, own):
    """Bash のコマンドのうち、READERS で始まる部分が読むスキルのファイルを、<スキル>/<ファイル> で返す。"""
    found = []
    for part in re.split(r"\|\||&&|[|;\n]", command):
        words = part.split()
        if not words or os.path.basename(words[0]) not in READERS:
            continue
        for m in SKILL_FILE.finditer(part):
            if m.group(1) in own:
                found.append(m.group(1) + "/" + m.group(2))
    return found


def delegated_skills(name, inp, own):
    """依頼文に名前を書いたスキル。1 つの依頼文で同じスキルは 1 回にする。"""
    if name != "Agent" and not name.endswith(DELEGATE):
        return set()
    text = " ".join(str(inp.get(k) or "") for k in ("prompt", "message", "description"))
    return {s for s in own if re.search(r"(?<![a-z0-9-])" + re.escape(s) + r"(?![a-z0-9-])", text)}


def doc_replies(doc_id, data):
    """1 つの項目の返事。履歴（replies）と、最新の返事（reply・replyNote・repliedAt）を合わせて返す。"""
    found = [h for h in data.get("replies") or [] if isinstance(h, dict)]
    found.append(data)
    out = []
    for h in found:
        if h.get("repliedAt") and (h.get("reply") or h.get("replyNote")):
            shown = h is not data
            detail = str(h.get("detail") or "") if shown else ""
            choices = [str(c) for c in h.get("choices") or [] if isinstance(c, str)] if shown else []
            rec = recommended(detail, choices)
            out.append({"id": doc_id, "repliedAt": h["repliedAt"], "reply": h.get("reply", ""),
                        "replyNote": h.get("replyNote", ""), "title": data.get("title", ""),
                        "url": data.get("url", ""), "work": data.get("work", ""),
                        "detail": detail, "choices": choices, "recommended": rec,
                        "adopted": bool(rec) and h.get("reply") == rec})
    return out


def recommended(detail, choices):
    """detail の「おすすめ」（推奨・Recommended・Recommendation）の行が挙げる答え。行の中でいちばん前に出る答えを、同じ位置なら長いほうを取る。"""
    for line in detail.splitlines():
        m = re.match(r"[\s\-*]*(?:おすすめ|推奨|Recommended|Recommendation)[*\s]*[:：]", line, re.I)
        if not m:
            continue
        rest = line[m.end():]
        hits = [(rest.find(c), -len(c), c) for c in choices if c and c in rest]
        if hits:
            return min(hits)[2]
    return ""


def exported_replies(folder):
    """read_db の out_dir で書き出したフォルダの、項目の返事。ファイル名を項目の ID とする。"""
    out = []
    for path in sorted(glob.glob(os.path.join(folder, "**", "*.json"), recursive=True)):
        doc_id = os.path.splitext(os.path.basename(path))[0]
        if doc_id.startswith("_"):
            continue
        try:
            with open(path, encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError):
            continue
        if isinstance(data, dict):
            data = data.get("data") if isinstance(data.get("data"), dict) else data
            out += doc_replies(doc_id, data)
    return out


def board_replies(content, result):
    """read_db の結果に入った文書のうち、返事のあるもの。"""
    docs = []
    db = result.get("db_read") if isinstance(result, dict) else None
    if isinstance(db, dict):
        docs += [x for x in db.get("docs") or [] if isinstance(x, dict)]
    texts = [content] if isinstance(content, str) else [
        x.get("text", "") for x in content or [] if isinstance(x, dict) and x.get("type") == "text"]
    for t in texts:
        for line in t.splitlines():
            if line.startswith("{") and "repliedAt" in line:
                try:
                    docs.append(json.loads(line))
                except ValueError:
                    pass
    out = []
    for doc in docs:
        doc_id = str(doc.get("id") or "")
        if doc_id.startswith("_"):
            continue
        data = doc.get("data") if isinstance(doc.get("data"), dict) else {}
        out += doc_replies(doc.get("id"), data)
    return out


def table(title, counters, where):
    print(f"\n## {title}\n\n| 名前 | 本体 | サブエージェント |\n|---|---|---|")
    names = set(counters["main"]) | set(counters["sub"])
    for n in sorted(names, key=lambda n: (-counters["main"][n] - counters["sub"][n], n)):
        print(f"| {n} | {counters['main'][n]} | {counters['sub'][n]} |")
    if where:
        print(f"\n{where}")


def count_skill_commits(skills_dir, since):
    """スキルのフォルダが git 管理下にあれば、そのフォルダのコミット数を返す。無ければ None。"""
    real = os.path.realpath(skills_dir)
    if not os.path.isdir(real):
        return None
    r = subprocess.run(["git", "-C", real, "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    repo = r.stdout.strip() if r.returncode == 0 else ""
    if not repo:
        return None
    rel = os.path.relpath(real, os.path.realpath(repo))
    since_arg = f"{since}T00:00:00Z" if re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(since)) else since
    cmd = ["git", "-C", repo, "log", "--since", since_arg, "--oneline"]
    if rel != ".":
        cmd += ["--", rel]
    log = subprocess.run(cmd, capture_output=True, text=True)
    return len(log.stdout.splitlines()) if log.returncode == 0 else None


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--since", required=True, help="この日（UTC）以降の記録を数える。YYYY-MM-DD")
    p.add_argument("--out", required=True, help="messages.jsonl と replies.jsonl を書き出すフォルダ")
    p.add_argument("--projects", default=os.path.expanduser("~/.claude/projects"))
    p.add_argument("--skills", default=DEFAULT_SKILLS)
    p.add_argument("--board", action="append", default=[],
                   help="read_db の out_dir で書き出したボードのフォルダ（items、archive）。複数を渡せる")
    p.add_argument("--digest", default="",
                   help="calibration-digest.json から過去期間の推移も読み戻す場合に指定")
    a = p.parse_args()
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", a.since):
        sys.exit("--since は YYYY-MM-DD で書く")

    skills_dir = os.path.expanduser(a.skills)
    own = sorted(n for n in os.listdir(skills_dir)
                 if os.path.isfile(os.path.join(skills_dir, n, "SKILL.md"))) if os.path.isdir(skills_dir) else []
    new = lambda: {"main": collections.Counter(), "sub": collections.Counter()}  # noqa: E731
    skill_calls, skill_reads, delegated, used_in = new(), new(), new(), new()
    per_day = collections.Counter()
    sessions = set()
    messages = []
    replies = {}

    for path in sorted(glob.glob(os.path.join(a.projects, "**", "*.jsonl"), recursive=True)):
        where = "sub" if "subagents" in path.split(os.sep) else "main"
        last_assistant = ""
        read_db_calls = set()
        used = set()
        with open(path, errors="ignore") as f:
            for line in f:
                try:
                    d = json.loads(line)
                except ValueError:
                    continue
                ts = d.get("timestamp") or ""
                msg = d.get("message") or {}
                content = msg.get("content")
                if d.get("type") == "assistant" and isinstance(content, list):
                    for x in content:
                        if not isinstance(x, dict):
                            continue
                        if x.get("type") == "text":
                            last_assistant = x.get("text", "")
                        if x.get("type") != "tool_use" or ts[:10] < a.since:
                            continue
                        name, inp = x.get("name") or "", x.get("input") or {}
                        if name == "Skill" and inp.get("skill"):
                            skill_calls[where][inp["skill"]] += 1
                            used.add(inp["skill"].split(":")[-1])
                        files = []
                        if name == "Read":
                            m = re.search(r"/skills/([^/]+)/(.+)$", inp.get("file_path") or "")
                            if m:
                                files.append(m.group(1) + "/" + m.group(2))
                        if name == "Bash":
                            files += bash_reads(inp.get("command") or "", own)
                        for file in files:
                            skill_reads[where][file] += 1
                            if file.endswith("/SKILL.md"):
                                used.add(file.split("/")[0])
                        for s in delegated_skills(name, inp, own):
                            delegated[where][s] += 1
                        if name == "Artifact" and inp.get("action") == "read_db" and not inp.get("out_dir"):
                            read_db_calls.add(x.get("id"))
                elif d.get("type") == "user" and isinstance(content, list) and read_db_calls:
                    for x in content:
                        if isinstance(x, dict) and x.get("type") == "tool_result" and x.get("tool_use_id") in read_db_calls:
                            for r in board_replies(x.get("content"), d.get("toolUseResult")):
                                if r["repliedAt"][:10] >= a.since:
                                    replies.setdefault((r["id"], r["repliedAt"]), r)
                if d.get("type") == "user" and ts[:10] >= a.since and typed_by_human(d):
                    text = text_of(content)
                    text = REMINDER.sub("", text or "").strip()
                    if not text:
                        continue
                    per_day[ts[:10]] += 1
                    sessions.add(path)
                    messages.append({
                        "time": ts,
                        "session": os.path.relpath(path, a.projects),
                        "before": last_assistant[-200:],
                        "text": text,
                    })
        for s in used & set(own):
            used_in[where][s] += 1

    for folder in a.board:
        for r in exported_replies(folder):
            if r["repliedAt"][:10] >= a.since:
                replies.setdefault((r["id"], r["repliedAt"]), r)

    os.makedirs(a.out, exist_ok=True)
    messages.sort(key=lambda m: m["time"])
    with open(os.path.join(a.out, "messages.jsonl"), "w") as f:
        for m in messages:
            f.write(json.dumps(m, ensure_ascii=False) + "\n")
    with open(os.path.join(a.out, "replies.jsonl"), "w") as f:
        for r in sorted(replies.values(), key=lambda r: r["repliedAt"]):
            f.write(json.dumps(r, ensure_ascii=False) + "\n")

    changes = count_skill_commits(skills_dir, a.since)
    noted = sum(1 for r in replies.values() if r["replyNote"])
    print(f"# 数えた結果（{a.since} 以降、UTC）\n")
    print(f"- 人が打った発言: {len(messages)} 件（セッション {len(sessions)} 本）")
    if changes is not None:
        print(f"- スキルを変えたコミット: {changes} 件")
    print(f"- ボードの返事（--board と、記録の read_db から）: {len(replies)} 件（うち補足のあるもの {noted} 件）")
    print(f"- おすすめをそのまま採った返事: {sum(1 for r in replies.values() if r['adopted'])} 件"
          f"（おすすめを返事の履歴から読めた返事 {sum(1 for r in replies.values() if r['recommended'])} 件のうち）")
    print(f"- 発言の一覧: {os.path.join(a.out, 'messages.jsonl')}")
    print(f"- 返事の一覧: {os.path.join(a.out, 'replies.jsonl')}\n")
    print("## 日ごとの発言\n\n| 日 | 発言 |\n|---|---|")
    for day in sorted(per_day):
        print(f"| {day} | {per_day[day]} |")
    table("スキルを使ったセッション（Skill ツールか、SKILL.md の読み込みがあったもの）", used_in, "")
    never = [n for n in own if used_in["main"][n] + used_in["sub"][n] == 0]
    print(f"\n使った跡の無いスキル: {'、'.join(never) if never else 'なし'}")
    table("スキルの呼び出し（Skill ツール）", skill_calls, "")
    table("依頼文に名前を書いたスキル（create_session・start_session・send_message・Agent）", delegated, "")
    table("スキルのファイルの読み込み（Read ツールと Bash）", skill_reads, "")
    if a.digest and os.path.isfile(os.path.expanduser(a.digest)):
        try:
            with open(os.path.expanduser(a.digest), encoding="utf-8") as df:
                dg = json.load(df)
            periods = dg.get("periods") if isinstance(dg, dict) else None
            if isinstance(periods, list) and periods:
                print("\n## 較正ダイジェストの過去推移\n\n| 期間 | 採用率 | 撤回率 | 外した仕組み |\n|---|---|---|---|")
                for per in periods:
                    ov = per.get("overall") or {}
                    ar = f"{ov['adoptionRate']:.1%}" if ov.get("adoptionRate") is not None else "-"
                    rr = "unknown" if ov.get("reversalVerified") is False else (f"{ov['reversalRate']:.1%}" if ov.get("reversalRate") is not None else "-")
                    pruned = "、".join(per.get("prunedMechanisms") or []) or "なし"
                    print(f"| {per.get('period')} | {ar} | {rr} | {pruned} |")
        except (OSError, ValueError):
            pass


if __name__ == "__main__":
    main()
