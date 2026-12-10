#!/usr/bin/env python3
"""振り返りの材料を、Claude Code のセッションの記録から、毎回同じ数え方で集める。

使い方:
  collect.py [--since YYYY-MM-DD] --out <書き出すフォルダ> [--board <フォルダ> ...] [--skills <フォルダ>]
  collect.py --replies-only [--since YYYY-MM-DD] --board <フォルダ> [--board <フォルダ> ...] --out <書き出すフォルダ>

標準出力に、数えた結果を Markdown で出す（--replies-only のときは replies.jsonl だけを書き出して件数を 1 行で出す）。
<書き出すフォルダ> には、次のファイルを書く。会話や返事の中身を含むので、書き出すフォルダはリポジトリの外にする。
- messages.jsonl: 人が打った発言を 1 行 1 件（読む手順で、訂正かどうかを判定するのに使う。--replies-only では書かない）
- replies.jsonl: YOUR TURN!!! の返事を 1 行 1 件。項目の ID と repliedAt が同じものは 1 件にする。
  返事の履歴（replies）または単発返事の項目に detail・choices・state があれば保持し、doneBy、おすすめの答え（recommended）、
  おすすめの答えを選んだか（adopted。補足の中身は見ない）を出す。url と work は、戻す PR を探すのに使う。
  拾う元は 2 つある。--board に渡したフォルダ（Artifact の read_db に out_dir を付けて、collection items と
  archive を書き出したもの）と、セッションが out_dir を付けずに read_db で読んだ結果である。
  項目の返事の履歴（replies）と、最新の返事（reply・replyNote・repliedAt）の両方を拾う。

スキルを使った跡は、次の 3 つから数える。サブエージェントの記録（subagents/ の下）は、本体と分けて数える。
- Skill ツールの呼び出し（Plugin 名前空間 your-turn:board 等を含む）
- スキルのファイル（SKILL.md、references/、playbooks/）の読み込み。Read ツールと、Bash の cat・sed・head など
- ほかのセッションとエージェントへの依頼文（create_session、start_session、send_message、Agent）に書いたスキルの名前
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

from yt.config import state_dir as _default_state_dir

REMINDER = re.compile(
    r"<(system-reminder|artifact-view-context|command-message|command-name|command-args|local-command-stdout)\b[^>]*>.*?</\1>",
    re.S,
)
READERS = {"cat", "sed", "head", "tail", "less", "more", "bat", "nl", "view"}
SKILL_FILE = re.compile(r"(?:^|[\s'\"/=])([a-z0-9-]+)/(SKILL\.md|(?:references|playbooks)/[^\s'\"|;&)<>]+\.md)")
DELEGATE = ("create_session", "start_session", "send_message")
DEFAULT_SKILLS = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "skills"))
LEGACY_SKILL_MAP = {
    "flow-board": "board",
    "flow-build": "work",
    "flow-decide": "work",
    "flow-pr-fix": "work",
    "flow-pr-review": "review",
    "flow-retro": "retro",
}


def normalize_own_skill(raw_name, own_set):
    """自プラグイン（your-turn: または無印）のスキル名（旧名を含む）を現行スキル名へ正規化する。他プラグインは None。"""
    if not isinstance(raw_name, str) or not raw_name:
        return None
    if ":" in raw_name:
        ns, _, short = raw_name.partition(":")
        if ns != "your-turn":
            return None
        mapped = LEGACY_SKILL_MAP.get(short, short)
        return mapped if mapped in own_set else None
    mapped = LEGACY_SKILL_MAP.get(raw_name, raw_name)
    return mapped if mapped in own_set else None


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


NS_SKILL_RE = re.compile(r"(?<![A-Za-z0-9_/-])([a-z0-9-]+):([a-z0-9-]+)(?![a-z0-9-])")


def _is_external_plugin_cache(path_str):
    """plugins/cache/<marketplace>/<plugin>/<ver>/skills/ 形式等で他プラグイン配下なら True。"""
    m = re.search(r"/plugins/cache/(.+?)/skills/", path_str)
    if not m:
        return False
    segs = [s for s in m.group(1).strip("/").split("/") if s]
    if len(segs) >= 3:
        plugin_name = segs[1]
    elif len(segs) >= 1:
        plugin_name = segs[0]
    else:
        return False
    return plugin_name != "your-turn"


def extract_skill_files(path_str, own_set):
    """Read / Bash で読まれたパスから、自プラグイン所属の <正規化スキル>/<ファイル> のみを返す。"""
    if _is_external_plugin_cache(path_str):
        return []
    known = own_set | set(LEGACY_SKILL_MAP)
    out = []
    for m in SKILL_FILE.finditer(path_str):
        raw_skill = m.group(1)
        if raw_skill not in known:
            continue
        if _is_external_plugin_cache(path_str[:m.end()]):
            continue
        mapped = LEGACY_SKILL_MAP.get(raw_skill, raw_skill)
        if mapped in own_set:
            out.append(mapped + "/" + m.group(2))
    return out


def bash_reads(command, own):
    """Bash のコマンドのうち、READERS で始まる部分が読むスキルのファイルを、<スキル>/<ファイル> で返す。"""
    own_set = set(own)
    found = []
    for part in re.split(r"\|\||&&|[|;\n]", command):
        words = part.split()
        if not words or os.path.basename(words[0]) not in READERS:
            continue
        found.extend(extract_skill_files(part, own_set))
    return found


def delegated_skills(name, inp, own):
    """依頼文に名前を書いたスキル。他プラグインと英語一般語を除き、1 つの依頼文で同じスキルは 1 回にする。"""
    if name != "Agent" and not name.endswith(DELEGATE):
        return set()
    own_set = set(own)
    text = " ".join(str(inp.get(k) or "") for k in ("prompt", "message", "description"))
    out = set()
    for m in NS_SKILL_RE.finditer(text):
        ns, short = m.group(1), m.group(2)
        if ns == "your-turn":
            mapped = LEGACY_SKILL_MAP.get(short, short)
            if mapped in own_set:
                out.add(mapped)
    cleaned = NS_SKILL_RE.sub(" ", text)
    for f in extract_skill_files(cleaned, own_set):
        out.add(f.split("/")[0])
    for leg, mapped in LEGACY_SKILL_MAP.items():
        if mapped in own_set and re.search(r"(?<![a-z0-9-])" + re.escape(leg) + r"(?![a-z0-9-])", cleaned):
            out.add(mapped)
    for s in own_set:
        if re.search(
            r"(?<![a-z0-9-])`?" + re.escape(s) + r"`?\s*(?:スキル|skill\b)"
            r"|(?:スキル|skill)\s*[:：]?\s*`?" + re.escape(s) + r"`?(?![a-z0-9-])",
            cleaned,
            re.I,
        ):
            out.add(s)
    return out


ISO_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}")


def _clean_str(v):
    if isinstance(v, str):
        return v
    if v is None or isinstance(v, (bool, list, dict)):
        return ""
    return str(v)


def merge_reply(replies, r):
    """同一 (id, repliedAt) の返事が複数経路（read_db と --board 等）から届いたとき、欠けている欄を補完統合する。"""
    key = (r["id"], r["repliedAt"])
    cur = replies.get(key)
    if cur is None:
        replies[key] = dict(r)
        return
    if not cur.get("recommended") and r.get("recommended"):
        for k in ("detail", "choices", "state", "recommended", "adopted"):
            if r.get(k) or k == "adopted":
                cur[k] = r[k]
    for k in ("title", "url", "work", "state", "doneBy", "detail", "choices", "reply", "replyNote"):
        if not cur.get(k) and r.get(k):
            cur[k] = r[k]


def doc_replies(doc_id, data):
    """1 つの項目の返事。履歴（replies）と、最新の返事（reply・replyNote・repliedAt）を合わせて返す。"""
    doc_id = _clean_str(doc_id).strip()
    if not doc_id or doc_id.startswith("_") or not isinstance(data, dict):
        return []
    history = [h for h in data.get("replies") or [] if isinstance(h, dict)]
    done_by = _clean_str(data.get("doneBy"))
    handled_at = _clean_str(data.get("handledAt")).strip()
    out = []
    seen_at = set()
    candidates = [(h, True) for h in history] + [(data, False)]
    for h, in_history in candidates:
        raw_at = h.get("repliedAt")
        if not isinstance(raw_at, str):
            continue
        ra = raw_at.strip()
        if not ISO_DATE_RE.match(ra):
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
        unmoved_single = (
            not history
            and (_clean_str(data.get("column")) or "you") == "you"
            and (not handled_at or _iso_gt(ra, handled_at))
        )
        rec = recommended(detail, choices) if (in_history or unmoved_single) else ""
        out.append({"id": doc_id, "repliedAt": ra, "reply": reply_s,
                    "replyNote": note_s, "title": _clean_str(data.get("title")),
                    "url": _clean_str(data.get("url")), "work": _clean_str(data.get("work")),
                    "state": state, "doneBy": done_by,
                    "detail": detail, "choices": choices, "recommended": rec,
                    "adopted": bool(rec) and reply_s == rec})
    return out


def _parse_iso_utc(raw: str) -> "datetime.datetime | None":
    s = (raw or "").strip()
    if not s:
        return None
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", s):
        s = s + "T00:00:00+00:00"
    elif s.endswith(("Z", "z")):
        s = s[:-1] + "+00:00"
    try:
        dt = datetime.datetime.fromisoformat(s)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    return dt.astimezone(datetime.timezone.utc)


def _iso_gt(a: str, b: str) -> bool:
    da, db = _parse_iso_utc(a), _parse_iso_utc(b)
    if da is not None and db is not None:
        return da > db
    return a > b


_CIRCLED_MAP = str.maketrans("①②③④⑤⑥⑦⑧⑨", "123456789")
_CHOICE_KEY_RE = re.compile(
    r"^\s*(?:案\s*|Option\s+|Choice\s+)?([A-Za-z]|[0-9]|[①-⑨])(?:\s*[:：.)）】、\s]|$)",
    re.I,
)
_REC_KEY_RE = re.compile(
    r"^\s*(?:[「『（(])?(?:"
    r"(?:案\s*|Option\s+|Choice\s+)([A-Za-z]|[0-9]|[①-⑨])(?:\s*[:：.)）】、\s「（(]|に|を|$)"
    r"|([A-Za-z]|[0-9]|[①-⑨])(?:\s*[:：.)）】、]|に|を|案|$)"
    r")",
    re.I,
)


def _norm_choice_key(raw: str) -> str:
    return raw.translate(_CIRCLED_MAP).upper()


def recommended(detail, choices):
    """detail の「おすすめ」（推奨・Recommended・Recommendation）の行が挙げる答え。行の中でいちばん前に出る答えを、同じ位置なら長いほうを取る。"""
    lines = detail.splitlines()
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
        if not rest.strip():
            for nxt in lines[idx + 1 :]:
                s = nxt.strip()
                if not s:
                    continue
                if re.match(r"^#{1,6}\s", s):
                    break
                rest = nxt
                break
        hits = [(rest.find(c), -len(c), c) for c in choices if c and c in rest]
        if hits:
            return min(hits)[2]
        # 表記揺れフォールバック: 「おすすめ: 案 A」と選択肢「A：...」「① ...」の先頭キーを正規化照合
        rk = _REC_KEY_RE.match(rest.strip())
        if rk:
            want_key = _norm_choice_key(rk.group(1) or rk.group(2))
            key_matches = []
            for c in choices:
                if not c:
                    continue
                ck = _CHOICE_KEY_RE.match(c)
                if ck and _norm_choice_key(ck.group(1)) == want_key:
                    key_matches.append(c)
            if len(key_matches) == 1:
                return key_matches[0]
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
        if not isinstance(doc, dict):
            continue
        raw_id = doc.get("id")
        doc_id = raw_id.strip() if isinstance(raw_id, str) else ""
        if not doc_id or doc_id.startswith("_"):
            continue
        data = doc.get("data") if isinstance(doc.get("data"), dict) else {}
        out += doc_replies(doc_id, data)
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
    cmd = ["git", "-C", repo, "log"]
    if since:
        since_arg = f"{since}T00:00:00Z" if re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(since)) else since
        cmd += ["--since", since_arg]
    cmd.append("--oneline")
    if rel != ".":
        cmd += ["--", rel]
    log = subprocess.run(cmd, capture_output=True, text=True)
    return len(log.stdout.splitlines()) if log.returncode == 0 else None


def decisions_replies(sdir):
    """状態フォルダの decisions-*.jsonl（追記専用の判断履歴）から返事レコードを読む。"""
    if not sdir or not os.path.isdir(sdir):
        return []
    out = []
    for path in sorted(glob.glob(os.path.join(sdir, "decisions-*.jsonl"))):
        try:
            with open(path, encoding="utf-8", errors="ignore") as f:
                for line in f:
                    if not line.strip():
                        continue
                    try:
                        d = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(d, dict):
                        continue
                    did = _clean_str(d.get("id")).strip()
                    ra = _clean_str(d.get("repliedAt")).strip()
                    if not did or did.startswith("_") or not ISO_DATE_RE.match(ra):
                        continue
                    reply_s = _clean_str(d.get("reply"))
                    note_s = _clean_str(d.get("replyNote"))
                    if not (reply_s or note_s):
                        continue
                    rec = _clean_str(d.get("recommended"))
                    adopted = bool(d.get("adopted")) if isinstance(d.get("adopted"), bool) else (bool(rec) and reply_s == rec)
                    out.append({
                        "id": did,
                        "repliedAt": ra,
                        "reply": reply_s,
                        "replyNote": note_s,
                        "title": _clean_str(d.get("title")),
                        "url": _clean_str(d.get("url")),
                        "work": _clean_str(d.get("work")),
                        "state": _clean_str(d.get("state")),
                        "doneBy": _clean_str(d.get("doneBy")),
                        "detail": _clean_str(d.get("detail")),
                        "choices": [c for c in (d.get("choices") or []) if isinstance(c, str)],
                        "recommended": rec,
                        "adopted": adopted,
                    })
        except OSError:
            continue
    return out


def _since_match(replied_at: str, since: str) -> bool:
    if not since:
        return True
    dt = _parse_iso_utc(replied_at)
    since_dt = _parse_iso_utc(since)
    if dt is not None and since_dt is not None:
        return dt >= since_dt
    return replied_at[:10] >= since


def _reply_sort_key(r):
    ra = str(r.get("repliedAt") or "")
    dt = _parse_iso_utc(ra)
    return (dt.timestamp() if dt is not None else float("inf"), ra, str(r.get("id") or ""))


def main(argv=None):
    p = argparse.ArgumentParser()
    p.add_argument("--since", default="", help="この日（UTC）以降の記録を数える。YYYY-MM-DD（省略時は全期間）")
    p.add_argument("--out", required=True, help="messages.jsonl と replies.jsonl を書き出すフォルダ")
    p.add_argument("--projects", default=os.path.expanduser("~/.claude/projects"))
    p.add_argument("--skills", default=DEFAULT_SKILLS)
    p.add_argument("--board", action="append", default=[],
                   help="read_db の out_dir で書き出したボードのフォルダ（items、archive）。複数を渡せる")
    p.add_argument("--state-dir", default="",
                   help="判断履歴 decisions-*.jsonl を読む状態フォルダ（省略時は既定の your-turn 状態フォルダ）")
    p.add_argument("--replies-only", action="store_true",
                   help="--board から replies.jsonl だけを書き出す（セッション記録の走査と集計出力を行わない）")
    p.add_argument("--digest", default="",
                   help="calibration-digest.json から過去期間の推移も読み戻す場合に指定")
    a = p.parse_args(argv)
    if a.since and not re.fullmatch(r"\d{4}-\d{2}-\d{2}", a.since):
        sys.exit("--since は YYYY-MM-DD で書く")
    if a.replies_only and not a.board:
        sys.exit("--replies-only には --board を 1 つ以上指定する")
    sdir = os.path.expanduser(a.state_dir) if a.state_dir else _default_state_dir()

    replies = {}
    if a.replies_only:
        for folder in a.board:
            for r in exported_replies(folder):
                if _since_match(r["repliedAt"], a.since):
                    merge_reply(replies, r)
        os.makedirs(a.out, exist_ok=True)
        out_path = os.path.join(a.out, "replies.jsonl")
        with open(out_path, "w", encoding="utf-8") as f:
            for r in sorted(replies.values(), key=_reply_sort_key):
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
        print(f"返事履歴書き出し完了: {out_path}（{len(replies)} 件）")
        return

    skills_dir = os.path.expanduser(a.skills)
    own = sorted(n for n in os.listdir(skills_dir)
                 if os.path.isfile(os.path.join(skills_dir, n, "SKILL.md"))) if os.path.isdir(skills_dir) else []
    own_set = set(own)
    new = lambda: {"main": collections.Counter(), "sub": collections.Counter()}  # noqa: E731
    skill_calls, skill_reads, delegated, used_in = new(), new(), new(), new()
    per_day = collections.Counter()
    sessions = set()
    messages = []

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
                if not isinstance(d, dict):
                    continue
                raw_ts = d.get("timestamp")
                ts = raw_ts.strip() if isinstance(raw_ts, str) else ""
                ts_has_date = bool(ISO_DATE_RE.match(ts))
                msg = d.get("message") or {}
                content = msg.get("content")
                if d.get("type") == "assistant" and isinstance(content, list):
                    for x in content:
                        if not isinstance(x, dict):
                            continue
                        if x.get("type") == "text":
                            last_assistant = x.get("text", "")
                        if x.get("type") != "tool_use" or (a.since and (not ts_has_date or ts[:10] < a.since)):
                            continue
                        name, inp = x.get("name") or "", x.get("input") or {}
                        if name == "Skill" and inp.get("skill"):
                            mapped = normalize_own_skill(inp["skill"], own_set)
                            if mapped is not None:
                                skill_calls[where][mapped] += 1
                                used.add(mapped)
                        files = []
                        if name == "Read":
                            files.extend(extract_skill_files(inp.get("file_path") or "", own_set))
                        if name == "Bash":
                            files += bash_reads(inp.get("command") or "", own_set)
                        for file in files:
                            skill_reads[where][file] += 1
                            if file.endswith("/SKILL.md"):
                                used.add(file.split("/")[0])
                        for s in delegated_skills(name, inp, own_set):
                            delegated[where][s] += 1
                        if name == "Artifact" and inp.get("action") == "read_db" and not inp.get("out_dir"):
                            read_db_calls.add(x.get("id"))
                elif d.get("type") == "user" and isinstance(content, list) and read_db_calls:
                    for x in content:
                        if isinstance(x, dict) and x.get("type") == "tool_result" and x.get("tool_use_id") in read_db_calls:
                            for r in board_replies(x.get("content"), d.get("toolUseResult")):
                                if not a.since or r["repliedAt"][:10] >= a.since:
                                    merge_reply(replies, r)
                if d.get("type") == "user" and (not a.since or (ts_has_date and ts[:10] >= a.since)) and typed_by_human(d):
                    text = text_of(content)
                    text = REMINDER.sub("", text or "").strip()
                    if not text:
                        continue
                    if ts_has_date:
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
            if _since_match(r["repliedAt"], a.since):
                merge_reply(replies, r)
    for r in decisions_replies(sdir):
        if _since_match(r["repliedAt"], a.since):
            merge_reply(replies, r)

    os.makedirs(a.out, exist_ok=True)
    messages.sort(key=lambda m: m["time"])
    with open(os.path.join(a.out, "messages.jsonl"), "w") as f:
        for m in messages:
            f.write(json.dumps(m, ensure_ascii=False) + "\n")
    with open(os.path.join(a.out, "replies.jsonl"), "w") as f:
        for r in sorted(replies.values(), key=_reply_sort_key):
            f.write(json.dumps(r, ensure_ascii=False) + "\n")

    changes = count_skill_commits(skills_dir, a.since)
    noted = sum(1 for r in replies.values() if r["replyNote"])
    period_label = f"{a.since} 以降、UTC" if a.since else "全期間、UTC"
    print(f"# 数えた結果（{period_label}）\n")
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
