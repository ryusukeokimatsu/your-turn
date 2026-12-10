"""PreToolUse(Artifact) フック: ボードの返事欄保護・根拠・下書き・waitFor を検証する。"""
import datetime
import hashlib
import json
import os
import re
import sys
import time
from typing import Any, Dict, List, Optional

from yt.config import board_guard_state_dir, resolve_board_id

SKEW_SECONDS = 120
FORBIDDEN_USER_FIELDS = ("reply", "replyNote", "repliedAt", "replies", "userAfter", "userMovedAt")
HEADING_PREFIX = r"(?:^|\n)[ \t>]*(?:(?:#{1,6}|[-*+]|\d+[.)])[ \t]+)?[*_]{0,3}"
RECOMMEND_RE = re.compile(
    HEADING_PREFIX + r"(?:おすすめ|推奨|(?i:recommended|recommendation))[*_]{0,3}(?:[ \t]*[:：]|[ \t]*\n(?:[ \t]*\n)*[ \t]*[^\n#\s])"
)
SOURCE_RE = re.compile(
    HEADING_PREFIX + r"(?:読んだもの|原典|出典|(?i:sources?))[*_]{0,3}[ \t]*[:：][ \t]*[^\n\s]"
)
URL_STRIP_RE = re.compile(r"<?https?://[^\s<>\"']+>?")
EVIDENCE_RE = re.compile(
    HEADING_PREFIX + r"(?:根拠|事実|理由|確認(?:結果)?|(?i:evidence|facts?|reasons?|basis))[*_]{0,3}[ \t]*[:：][ \t]*[^\n\s]"
    r"|(?<![A-Za-z0-9])#[0-9]+\b"
    r"|(?<![A-Za-z0-9])[A-Z][A-Z0-9]*-[0-9]+\b"
    r"|[A-Za-z0-9_.-]+\.[A-Za-z0-9_]+:[0-9]+\b"
    r"|(?:[0-9]+行目?|\b[Ll](?:ine)?\s*#?\s*[0-9]+\b)"
    r"|`[^`\n]+`"
)
# decide（work の playbooks/decide.md 手順 4）の項目は、「残す先:」の行で見分ける。build や PR の項目には書かない行。
# ボードが箇条書きとして出す「・」も、行の頭の印として読む（board.html）
DECIDE_PREFIX = r"(?:^|\n)[ \t\u3000>]*(?:(?:#{1,6}|[-*+・]|\d+[.)])[ \t\u3000]*)?[*_]{0,3}"
DECIDE_RECOMMEND_RE = re.compile(DECIDE_PREFIX + r"(?:おすすめ|推奨|(?i:recommended|recommendation))[*_]{0,3}[ \t]*[:：]")
DECIDE_MARKER_RE = re.compile(
    DECIDE_PREFIX + r"(?:残す先|(?i:record(?:ed)? (?:to|in)|write[- ]?back to))[*_]{0,3}[ \t]*[:：]"
)
# 「ペア:」の欄の頭。見出し（## ペア）、箇条書き（- ペア:）、行の頭（ペア:）の 3 つの形で書ける。
PAIR_LABEL = r"[*_]{0,3}(?:ペア(?:の(?:レビュー|指摘|結果))?|(?i:pair(?: review)?))[*_]{0,3}"
# 見出しは名前が「ペア」などに一致するときだけ読む（「## ペア以外の補足」は読まない）
PAIR_HEADING_RE = re.compile(r"^[ \t\u3000>]*(#{1,6})[ \t]+" + PAIR_LABEL + r"[ \t]*(?:[:：][*_]{0,3}[ \t]*(.*))?$")
PAIR_ITEM_RE = re.compile(r"^([ \t\u3000>]*)(?:(?:[-*+]|\d+[.)])[ \t\u3000]+|・[ \t\u3000]*)" + PAIR_LABEL + r"[ \t]*[:：][*_]{0,3}[ \t]*(.*)$")
PAIR_LINE_RE = re.compile(r"^[ \t\u3000>]*" + PAIR_LABEL + r"[ \t]*[:：][*_]{0,3}[ \t]*(.*)$")
HEADING_LINE_RE = re.compile(r"^[ \t>]*(#{1,6})[ \t]+")
# 「ペア:」の欄の続きとして読む行（相手・指摘・採否の行）。これ以外の「〇〇:」の行は別の欄として止める。
PAIR_CONT_RE = re.compile(r"^[ \t>]*(?:(?:[-*+]|\d+[.)])[ \t]+|・[ \t]*)?[*_]{0,2}(?:相手|指摘|採否|(?i:peer|finding|verdict))")
# 欄名は空白を含んでよい（Record to: など）
OTHER_LABEL_RE = re.compile(r"^[ \t\u3000>]*(?:(?:[-*+]|\d+[.)])[ \t\u3000]+|・[ \t\u3000]*)?[*_]{0,2}[^\s:：|・][^:：|\n]{0,23}[*_]{0,2}[ \t\u3000]*[:：]")
# 当てた相手（別のモデル、サブエージェントなど）と、指摘ごとの採否（または指摘なし）の両方が要る。
PAIR_PEER_RE = re.compile(
    r"サブエージェント|エージェント|モデル|レビュー役|Codex|Gemini|Claude|GPT|Mistral|Llama|DeepSeek|Grok|Qwen"
    r"|(?i:\b(?:subagent|sub-agent|agent|model|reviewer)s?\b)"
)
PAIR_VERDICT_RE = re.compile(
    r"採用|不採用|採る|採らない|採った|採らなかった|反映|退け|直した|直さない|指摘(?:は)?(?:なし|無し|ゼロ|0 ?件)"
    r"|(?i:\b(?:accepted|adopted|applied|rejected|declined|dismissed|no findings)\b)"
)
# 「〇〇を呼べなかった…」の節は、相手を探す前に除く（呼べなかった相手を、当てた相手と数えない）
PAIR_UNREACHED_RE = re.compile(r"[^。、,\n]*(?:呼べ|使え|つなが|動か)(?:なかった|ない|ず)[^。、,\n]*|(?i:[^.,\n]*\b(?:unavailable|could not|couldn't)\b[^.,\n]*)")
# 事実を確かめれば終わる Issue は、ペアに当てなくてよい（decide.md 手順 3）。その旨を「ペア:」に書けば通す。
PAIR_EXEMPT_RE = re.compile(r"事実を確かめ[^\n]*?(?:当てない|当てていない|対象外)|(?i:fact[- ]finding[^\n]*?(?:not|no) (?:pair|review))")
BOARD_TODO_ID_RE = re.compile(
    r"(?<![A-Za-z0-9_-])(?:pr|issue|slack|note|chat)-[^\s/()（）「」『』、。,:：;；\"']+"
)
WAIT_TARGET_RE = re.compile(
    r"https?://|(?<![A-Za-z0-9])[A-Z][A-Z0-9]*-[0-9]+|(?<![A-Za-z0-9_./-])[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+#[0-9]+(?:[^A-Za-z0-9]|$)|session_[A-Za-z0-9]|[0-9]{4}-[0-9]{2}-[0-9]{2}"
    r"|(?<![A-Za-z0-9_-])(?:pr|issue|slack|note|chat)-[^\s/()（）「」『』、。,:：;；\"']+"
)
USER_WAIT_RE = re.compile(
    r"(?:あなた|ユーザー|本人)(?:が|の(?:判断|回答|返事|承認|確認|操作|入力|レビュー)|からの(?:判断|回答|返事|承認|確認|連絡)|を待|[にへ](?:聞|確認)|自身を待)"
    r"|[Tt]he user(?:'s)?\s+(?:reply|decision|approval|confirm|input|review|action)"
    r"|[Yy]ou(?:r)?\s+(?:reply|decision|approval|input|review|action)"
)
POST_ASK_RE = re.compile(
    r"(投稿して|送信して|返信して|送って|(レビュー|コメント|文面|案内文)を?(出す|投稿|送信|返信)"
    r"|Slack.*(投稿|送信|返信)|Chatwork.*(投稿|送信|返信)"
    r"|[Pp]ost (this|the|a|comment|review|message)"
    r"|[Ss]end (this|the|a|message|reply)"
    r"|[Ss]ubmit.*(comment|review|message))"
)
BOT_REPLY_ASK_RE = re.compile(r"bot[の\s]*(?:コメント|指摘).*対応")
PATH_ONLY_DETAIL_RE = re.compile(
    r"^(?:[^\n]{0,24}[:：][ \t]*)?(?:~|\./|/[A-Za-z0-9._-]+/)[ A-Za-z0-9._/-]*$"
)
FRAC_SEC_RE = re.compile(r"\.[0-9]+")
NAIVE_ISO_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$")


def _parse_iso_epoch(val: Any) -> Optional[float]:
    if not isinstance(val, str) or not val:
        return None
    s = FRAC_SEC_RE.sub("", val.strip())
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    elif NAIVE_ISO_RE.match(s):
        s = s + "+00:00"
    try:
        dt = datetime.datetime.fromisoformat(s)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    return dt.timestamp()


def _deny(reason: str) -> None:
    out = {
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": reason,
        }
    }
    print(json.dumps(out, ensure_ascii=False))


def _load_docs(tool: Dict[str, Any]) -> List[Dict[str, Any]]:
    raw_writes = (
        tool.get("writes")
        if tool.get("db_op") == "batch"
        else [
            {
                "op": tool.get("db_op"),
                "collection": tool.get("collection"),
                "doc_id": tool.get("doc_id"),
                "data": tool.get("data"),
                "file_path": tool.get("file_path"),
            }
        ]
    )
    if not isinstance(raw_writes, list):
        return []
    docs: List[Dict[str, Any]] = []
    for w in raw_writes:
        if not isinstance(w, dict) or w.get("collection") != "items":
            continue
        op = w.get("op")
        if op not in ("set", "update"):
            continue
        data = w.get("data")
        if not isinstance(data, dict):
            fpath = w.get("file_path")
            if not isinstance(fpath, str) or not fpath or not os.path.isfile(fpath):
                continue
            try:
                loaded = json.load(open(fpath, encoding="utf-8"))
            except (OSError, ValueError):
                continue
            if not isinstance(loaded, dict):
                continue
            data = loaded
        docs.append({"doc_id": str(w.get("doc_id") or ""), "op": op, "data": data})
    return docs


def _has_https_link(links: Any) -> bool:
    if not isinstance(links, list):
        return False
    for entry in links:
        u = entry.get("url") if isinstance(entry, dict) else entry
        if isinstance(u, str) and re.match(r"^https://[^\s]", u):
            return True
    return False


def _indent(line: str) -> int:
    return len(line) - len(line.lstrip(" \t\u3000>"))


def _pair_sections(detail: str) -> List[str]:
    """「ペア:」の欄の中身を返す。見出しは次の同じか上の見出しまで、箇条書きはその子の行まで、行の頭の形は空行までを読む。"""
    lines = detail.replace("\r\n", "\n").split("\n")
    out: List[str] = []
    for i, line in enumerate(lines):
        m = PAIR_HEADING_RE.match(line)
        if m:
            level = len(m.group(1))
            body = [m.group(2) or ""]
            for nxt in lines[i + 1:]:
                h = HEADING_LINE_RE.match(nxt)
                if h and len(h.group(1)) <= level:
                    break
                body.append(nxt)
            out.append("\n".join(body))
            continue
        m = PAIR_ITEM_RE.match(line)
        if m:
            base = _indent(line)
            body = [m.group(2)]
            for nxt in lines[i + 1:]:
                if not nxt.strip():
                    continue
                if _indent(nxt) <= base or HEADING_LINE_RE.match(nxt):
                    break
                body.append(nxt)
            out.append("\n".join(body))
            continue
        m = PAIR_LINE_RE.match(line)
        if m:
            rest = m.group(1)
            body = [rest]
            for nxt in lines[i + 1:]:
                if not nxt.strip() or HEADING_LINE_RE.match(nxt):
                    break
                # 相手・指摘の行と、頭の行より深く字下げした行は続きとして読む。
                # 「リスク:」など別の欄の行は、字下げしていても止める。
                if PAIR_CONT_RE.match(nxt):
                    body.append(nxt)
                    continue
                if OTHER_LABEL_RE.match(nxt):
                    break
                if _indent(nxt) > _indent(line) or not rest.strip():
                    body.append(nxt)
                    continue
                break
            out.append("\n".join(body))
    return out


def _pair_reported(detail: str) -> bool:
    """decide の「ペア:」欄に、当てた相手と指摘ごとの採否（指摘なしを含む）があるか。事実を確かめる Issue で当てていない旨も認める。"""
    for body in _pair_sections(detail):
        if PAIR_EXEMPT_RE.search(body):
            return True
        if PAIR_PEER_RE.search(PAIR_UNREACHED_RE.sub("", body)) and PAIR_VERDICT_RE.search(body):
            return True
    return False


def run() -> int:
    raw = sys.stdin.read()
    if not raw.strip():
        return 0
    payload = json.loads(raw)
    if not isinstance(payload, dict):
        return 0
    session = str(payload.get("session_id") or "")
    if not re.fullmatch(r"[A-Za-z0-9_-]+", session):
        return 0
    tool = payload.get("tool_input")
    if not isinstance(tool, dict) or tool.get("action") != "write_db":
        return 0

    board_id = resolve_board_id()
    if not board_id or board_id not in str(tool.get("url") or ""):
        return 0

    docs = _load_docs(tool)
    if not docs:
        return 0

    reply_lines = []
    for entry in docs:
        doc_id = entry["doc_id"]
        d = entry["data"]
        if any(k in d for k in FORBIDDEN_USER_FIELDS):
            reply_lines.append(
                f"- {doc_id}: ユーザーが書く欄（返事の reply・replyNote・repliedAt・replies か、手で並べた userAfter・userMovedAt）を書いている。どれもユーザーがページで保存する。書き込みから外す（今ある項目は update で書く。board の scripts/yt.py board writes）"
            )
    if reply_lines:
        _deny(
            "YOUR TURN!!! への書き込みを止めました（board の「項目の書き方」）。\n"
            + "\n".join(reply_lines)
        )
        return 0

    limit = int(time.time()) + SKEW_SECONDS
    hard_problems: List[str] = []
    for entry in docs:
        doc_id = entry["doc_id"]
        if doc_id == "_receipt":
            continue
        d = entry["data"]
        for k in ("updatedAt", "handledAt"):
            ep = _parse_iso_epoch(d.get(k))
            if ep is not None and ep > limit:
                hard_problems.append(
                    f"- {doc_id}: {k} が今より先の時刻（{d[k]}）。先の時刻を入れるとユーザーの返事が処理済みに化けるため通しません。date -u で読んだ今の時刻か、進めた返事の repliedAt を入れる"
                )
        col = d.get("column") if d.get("column") is not None else "you"
        detail = d.get("detail")
        wait_for_str = str(d.get("waitFor") or "").strip() if d.get("waitFor") is not None else ""
        if col == "you" and len(wait_for_str) == 0 and isinstance(detail, str) and RECOMMEND_RE.search(detail):
            has_source = bool(SOURCE_RE.search(detail)) or _has_https_link(d.get("links"))
            detail_no_urls = URL_STRIP_RE.sub("", detail)
            has_evidence = bool(EVIDENCE_RE.search(detail_no_urls))
            if not (has_source and has_evidence):
                hard_problems.append(
                    f"- {doc_id}: detail におすすめがあるのに、原典（読んだもの / Sources / links）と具体的な根拠（ファイル:行・PR/Issue番号・コマンド出力・根拠: …）の両方が揃っていない。links に URL を置くだけでも通らないため、detail に確認した原典と具体的根拠を書く"
                )
        # decide のペアの欄は、TODO に出ると分かる書き込み（column に you を書いたか、列を書かずに新しく作る set）なら、
        # waitFor が残っていても見る。列を書かない update は、今の列が WAITING かもしれないので見ない。
        decide_todo = d.get("column") == "you" or ("column" not in d and entry["op"] == "set")
        if decide_todo and isinstance(detail, str) and (RECOMMEND_RE.search(detail) or DECIDE_RECOMMEND_RE.search(detail)):
            if DECIDE_MARKER_RE.search(detail) and not _pair_reported(detail):
                hard_problems.append(
                    f"- {doc_id}: decide のおすすめ（「残す先:」のある項目）なのに、「ペア:」の欄に、当てた相手（別のモデルやサブエージェント）と指摘ごとの採否（採用・不採用・指摘なし など）が無い。外部モデルを呼べなかったときは、その理由と、代わりに当てた相手と、その指摘ごとの採否を書く。事実を確かめれば終わる Issue なら「ペア: 事実を確かめる Issue なので当てていない」と書く（work の playbooks/decide.md 手順 3・4）"
                )
        ask = d.get("ask")
        if (
            col == "you"
            and "ask" in d
            and isinstance(ask, str)
            and POST_ASK_RE.search(ask)
            and not BOT_REPLY_ASK_RE.search(ask)
        ):
            body = str(d.get("detail") or "").strip() if d.get("detail") is not None else ""
            if ("detail" not in d) or len(body) == 0 or bool(PATH_ONLY_DETAIL_RE.match(body)):
                hard_problems.append(
                    f"- {doc_id}: 外部投稿の承認を求める項目なのに、detail に投稿する文面そのものが入っていない（未指定・空・またはファイルパス参照のみ）。ユーザーはボードだけを見て承認するため、投稿文全文を detail に入れる（board の「項目の書き方」）"
                )

    if hard_problems:
        _deny(
            "YOUR TURN!!! への書き込みを止めました（停止ルール・返事保全に関わる違反のため、再試行してもそのままでは通りません）。\n"
            + "\n".join(hard_problems)
            + "\n内容を直してから書き込み直してください。"
        )
        return 0

    problems: List[str] = []
    for entry in docs:
        doc_id = entry["doc_id"]
        op = entry["op"]
        d = entry["data"]
        if doc_id == "_receipt":
            if "sources" not in d or not isinstance(d.get("sources"), list):
                problems.append("- _receipt: sources 配列が無い（scripts/yt.py board receipt で生成する）")
        else:
            if any(k in d for k in ("ask", "column", "choices")) and "handledAt" not in d:
                problems.append(
                    f"- {doc_id}: ask・column・choices を書き換えるのに handledAt が無い。項目を読み直し、進めた返事があればその repliedAt を、無ければ読んだ handledAt（無ければ \"\"）を入れる"
                )
            col_val = d.get("column") if d.get("column") is not None else ""
            is_waiting = (col_val == "waiting") or ("column" not in d and "waitFor" in d)
            if is_waiting and (op == "set" or "waitFor" in d):
                wf = d.get("waitFor")
                if not isinstance(wf, str) or not WAIT_TARGET_RE.search(wf):
                    wf_disp = "" if wf is None else str(wf)
                    problems.append(
                        f"- {doc_id}: waitFor に読み直せる対象が無い（{wf_disp}）。待つ PR・Issue の URL か ID、作業のセッションの ID、会議や計測日なら日付（YYYY-MM-DD）と、それに何が起きたら動かすかを書く。待ちでない項目の waitFor を空にするときは、column も書く。レビューを待つなら、PR に依頼先が入っていることを確かめる（board の「項目の書き方」）"
                    )
                elif USER_WAIT_RE.search(wf) and not BOARD_TODO_ID_RE.search(wf):
                    problems.append(
                        f"- {doc_id}: waitFor がユーザー自身を待っているのに TODO 項目の ID が無い（{wf}）。ユーザーの判断や操作で動く項目は TODO に置くか、対応する TODO の項目 ID（pr-... / issue-... / note-... / chat-... 等）を waitFor に書く（board の「項目の書き方」）"
                    )

    if not problems:
        return 0

    state_dir = board_guard_state_dir()
    os.makedirs(state_dir, exist_ok=True)
    cutoff = time.time() - 14 * 86400
    try:
        for fn in os.listdir(state_dir):
            fp = os.path.join(state_dir, fn)
            if fn.endswith(".denied") and not os.path.islink(fp) and os.path.isfile(fp):
                try:
                    if os.path.getmtime(fp) < cutoff:
                        os.unlink(fp)
                except OSError:
                    pass
    except OSError:
        pass

    digest = hashlib.sha256(
        json.dumps(tool, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    ).hexdigest()
    denied_path = os.path.join(state_dir, f"{session}.denied")
    try:
        if os.path.isfile(denied_path):
            with open(denied_path, encoding="utf-8", errors="ignore") as f:
                if digest in f.read().splitlines():
                    return 0
    except OSError:
        pass
    try:
        with open(denied_path, "a", encoding="utf-8") as f:
            f.write(digest + "\n")
    except OSError:
        pass

    _deny(
        "YOUR TURN!!! への書き込みを止めました。このままだと、ユーザーの返事が消えて見えるか、根拠の無いおすすめ、古い返事、済んだ待ちが残ります（board の「項目の書き方」）。\n"
        + "\n".join(problems)
        + "\n直して書き込み直してください。同じ中身でもう一度書くと、止めずに通します。"
    )
    return 0


def main() -> int:
    try:
        return run()
    except Exception:
        return 0
