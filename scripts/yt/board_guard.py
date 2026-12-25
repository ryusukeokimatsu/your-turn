"""PreToolUse(Artifact) フック: ボードの返事欄保護・根拠・下書き・waitFor を検証する。"""
from contextlib import contextmanager
import datetime
import fcntl
import hashlib
import json
import math
import os
import re
import sys
import tempfile
import time
from typing import Any, Dict, Iterator, List, Optional, Tuple

from yt.config import board_claims_cache_path, board_handled_cache_path, board_items_cache_path, decide_pair_mode, resolve_board_id
from yt.markdown_util import FenceTracker


def is_literal_delete_marker(val: object) -> bool:
    return isinstance(val, dict) and "__delete__" in val


def is_delete_tombstone(val: object) -> bool:
    return val is None or (isinstance(val, dict) and len(val) == 1 and val.get("__delete__") is True)


def strip_tombstones_dict(val: object) -> Dict[str, Any]:
    return {str(k): v for k, v in val.items() if not is_delete_tombstone(v)} if isinstance(val, dict) else {}


VALID_STOP_REASONS = ("", "irreversible", "external", "policy", "scope", "routine")
VALID_DOMAINS = ("", "pr_merge", "pr_review", "external_post", "issue_triage", "design_policy", "release_deploy", "other")
PR_ID_NUM_RE = re.compile(r"^pr-[A-Za-z0-9_.-]+-([1-9][0-9]*)$")
PR_URL_NUM_RE = re.compile(r"/pull/([1-9][0-9]*)(?:$|[/?#])")

SKEW_SECONDS = 120
FORBIDDEN_USER_FIELDS = ("reply", "replyNote", "repliedAt", "replies", "replyId", "undoneReplies", "userAfter", "userMovedAt", "sentAt", "sentRepliedAt")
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
# 空白は、ボード（board.html の REC_LINE_RE）がおすすめの行として読む空白にそろえる（全角空白など）。
# 大文字・小文字を無視する照合は ASCII に限る（点のない ı を i と読まない。board.html の /i と同じ）。
DECIDE_WS = r"[ \t\x1f\u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]"
DECIDE_PREFIX = r"(?:^|\n)(?:" + DECIDE_WS + r"|>)*(?:(?:#{1,6}|[-*+・]|\d+[.)])" + DECIDE_WS + r"*)?[*_`]{0,3}"
DECIDE_RECOMMEND_RE = re.compile(
    DECIDE_PREFIX + r"(?:おすすめ|推奨|(?i:recommended|recommendation))(?:[*_`]|" + DECIDE_WS + r")*[:：][*_`]{0,3}", re.ASCII
)
DECIDE_MARKER_RE = re.compile(
    DECIDE_PREFIX + r"(?:残す先|(?i:record(?:ed)? (?:to|in)|write[- ]?back to))(?:[*_`]|" + DECIDE_WS + r")*[:：][*_`]{0,3}", re.ASCII
)
# 相手に書いても、当てたことにならない値
PAIR_NO_PEER_RE = re.compile(r"^(?:なし|無し|自分|自分自身|-|ー|(?i:none|self|n/a))?$")
# 呼べなかった相手は、peer ではなく unreached に書く
PAIR_UNREACHED_RE = re.compile(r"呼べ(?:なかった|ず|ない)|使えなかった|(?i:unavailable|could not|couldn't)")
PAIR_VERDICT_RE = re.compile(
    r"採用|不採用|採る|採らない|採った|採らなかった|反映|退け|直した|直さない|指摘(?:は)?(?:なし|無し|ゼロ|0 ?件)"
    r"|(?i:\b(?:accepted|adopted|applied|rejected|declined|dismissed|no findings)\b)"
)
BOARD_TODO_ID_RE = re.compile(
    r"(?<![A-Za-z0-9_-])(?:pr|issue|slack|chatwork|discord|teams|note|chat)-[^\s/()（）「」『』、。,:：;；\"']+"
)
WAIT_TARGET_RE = re.compile(
    r"https?://|(?<![A-Za-z0-9])[A-Z][A-Z0-9]*-[0-9]+|(?<![A-Za-z0-9_./-])[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+#[0-9]+(?:[^A-Za-z0-9]|$)|session_[A-Za-z0-9]|[0-9]{4}-[0-9]{2}-[0-9]{2}"
    r"|(?<![A-Za-z0-9_-])(?:pr|issue|slack|chatwork|discord|teams|note|chat)-[^\s/()（）「」『』、。,:：;；\"']+"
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
    r"^(?:[^\n]{0,24}[:：][ \t]*)?(?:(?:~|\./|\.\./|/[A-Za-z0-9._-]+/)[ A-Za-z0-9._/-]*|[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)+\.(?:md|txt|json|ya?ml|html))$"
)
# 投稿する文面を囲む区切り節の開きの行（例: 「--- 投稿する文面 ---」「--- 返信 1 ---」）。閉じは「---」だけの行
POST_SECTION_OPEN_RE = re.compile(r"^[ \t]*-{3,}[ \t]*(\S.*?)[ \t]*-{3,}[ \t]*$")
POST_SECTION_CLOSE_RE = re.compile(r"^[ \t]*-{3,}[ \t]*$")
# 本文なしの approve は区切り節を置かない（items.md）。本文・コメント付きの approve は文面を求める
APPROVE_ONLY_RE = re.compile(r"(?i)(?<![A-Za-z])approve(?![A-Za-z])|アプルーブ")
APPROVE_WITH_BODY_RE = re.compile(r"コメント|本文(?!なし|無し)|文面|返信|comment|body|message", re.I)
# 返事や投稿を「待つ」かの判断は、送る判断ではない
WAIT_DECISION_RE = re.compile(r"待つ|待ち|待って|[Ww]ait")
POST_SECTION_FIX = (
    "送る文面は、detail に「--- 投稿する文面 ---」の行・全文・「---」の行の順で囲んで入れる"
    "（クローズ理由は「--- 閉じる理由 ---」、複数件は「--- 返信 1 ---」のように見出し付きで順に囲む。"
    "「報告にある」のような参照だけでは、ユーザーがボードから文面を読めない。board の「項目の書き方」）"
)
FRAC_SEC_RE = re.compile(r"\.([0-9]+)")
NAIVE_ISO_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?$")


def _norm_frac_sec(m: re.Match) -> str:
    # Python 3.9/3.10 の fromisoformat 互換のため小数秒を 6 桁（マイクロ秒）に正規化して精度を保つ
    return "." + m.group(1)[:6].ljust(6, "0")


def _parse_iso_epoch(val: Any) -> Optional[float]:
    if not isinstance(val, str) or not val:
        return None
    s = FRAC_SEC_RE.sub(_norm_frac_sec, val.strip(), count=1)
    if s.endswith(("Z", "z")):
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


def iso_ge(a: str, b: str) -> bool:
    ea, eb = _parse_iso_epoch(a), _parse_iso_epoch(b)
    if ea is not None and eb is not None:
        return ea >= eb
    return a >= b


def iso_gt(a: str, b: str) -> bool:
    ea, eb = _parse_iso_epoch(a), _parse_iso_epoch(b)
    if ea is not None and eb is not None:
        return ea > eb
    return a > b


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
        if op == "delete":
            docs.append({"doc_id": str(w.get("doc_id") or ""), "op": "delete", "data": {}})
            continue
        if op not in ("set", "update"):
            docs.append({"doc_id": str(w.get("doc_id") or "_unknown"), "op": f"unsupported:{op}", "data": {}})
            continue
        data = w.get("data")
        if not isinstance(data, dict):
            fpath = w.get("file_path")
            if fpath is None or fpath == "":
                continue
            if not isinstance(fpath, str):
                raise ValueError("write_db file_path must be a string")
            exp_path = os.path.expanduser(fpath)
            if not os.path.isfile(exp_path):
                raise ValueError(f"write_db file_path not found: {fpath}")
            with open(exp_path, encoding="utf-8") as fp_obj:
                loaded = json.load(fp_obj)
            if not isinstance(loaded, dict):
                raise ValueError(f"write_db file_path must contain a JSON object: {fpath}")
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


def is_valid_pair_obj(pair: Any) -> bool:
    """構造化 pair 欄（{peer, verdict[, unreached]} または {exempt}）が妥当かを検証する。"""
    if not isinstance(pair, dict) or not pair:
        return False
    keys = set(pair.keys())
    if keys == {"exempt"}:
        val = pair.get("exempt")
        return isinstance(val, str) and bool(val.strip())
    if keys in ({"peer", "verdict"}, {"peer", "verdict", "unreached"}):
        peer = pair.get("peer")
        verdict = pair.get("verdict")
        if not isinstance(peer, str) or not peer.strip():
            return False
        if not isinstance(verdict, str) or not verdict.strip():
            return False
        if PAIR_NO_PEER_RE.match(peer.strip()) or PAIR_UNREACHED_RE.search(peer):
            return False
        if not PAIR_VERDICT_RE.search(verdict):
            return False
        if "unreached" in pair:
            unr = pair.get("unreached")
            if not isinstance(unr, str) or not unr.strip():
                return False
        return True
    return False


def _has_delete_tombstone_recursive(val: Any) -> bool:
    if is_literal_delete_marker(val):
        return True
    if isinstance(val, dict):
        return any(_has_delete_tombstone_recursive(v) for v in val.values())
    if isinstance(val, list):
        return any(_has_delete_tombstone_recursive(x) for x in val)
    return False


def user_action_problem(item: Dict[str, Any]) -> str:
    """人が行う操作（userAction）が残る項目の置き方の誤りを 1 文で返す（問題が無ければ空文字）。

    ユーザーはボードの TODO だけを見るため、人の操作が残る項目は TODO に置き、ask にその操作をそのまま書く。
    """
    action = item.get("userAction")
    if action is None or action == "":
        return ""
    if not isinstance(action, str):
        return "userAction は文字列で書く（済んだら空文字にする）"
    action = action.strip()
    if not action:
        return ""
    if (item.get("column") or "you") != "you":
        return f"ユーザーが行う操作（userAction: {action}）が残る項目は TODO に置く（済んだと返事が来たら userAction を空文字にしてから移す）"
    if action not in str(item.get("ask") or ""):
        return f"ユーザーが行う操作（userAction: {action}）が残る項目は、ask にその操作をそのまま書く"
    return ""


# ask・userAction はボードの見出しの行に 1 行で出すため、短い 1 文に限る（手順・URL・コマンドは detail、URL は links に置く）。
HEADLINE_MAX_CHARS = 120
HEADLINE_FIELDS = ("ask", "userAction")


def _send_decision_texts(item: Dict[str, Any]) -> List[str]:
    texts: List[str] = []
    for key in ("ask", "userAction"):
        v = item.get(key)
        if isinstance(v, str) and v.strip():
            texts.append(v)
    ch = item.get("choices")
    if isinstance(ch, list):
        texts.extend(c for c in ch if isinstance(c, str) and c.strip())
    elif isinstance(ch, str) and ch.strip():
        texts.append(ch)
    return texts


def asks_send_decision(item: Dict[str, Any]) -> bool:
    """ask・userAction・choices のどれかが、文面を送るかの判断を求めるか（bot の指摘への対応と、本文なしの approve は除く）。"""
    for t in _send_decision_texts(item):
        if not POST_ASK_RE.search(t) or BOT_REPLY_ASK_RE.search(t) or WAIT_DECISION_RE.search(t):
            continue
        if APPROVE_ONLY_RE.search(t) and not APPROVE_WITH_BODY_RE.search(t):
            continue
        return True
    return False


def has_post_body_section(detail: Any) -> bool:
    """detail に、見出し付きの区切り行（--- 見出し ---）で始まり、空でない本文を「---」だけの行で閉じる節があるか。"""
    if not isinstance(detail, str):
        return False
    lines = detail.splitlines()
    for i, ln in enumerate(lines):
        if not POST_SECTION_OPEN_RE.match(ln):
            continue
        has_body = False
        for body_ln in lines[i + 1:]:
            if POST_SECTION_CLOSE_RE.match(body_ln) or POST_SECTION_OPEN_RE.match(body_ln):
                if has_body and POST_SECTION_CLOSE_RE.match(body_ln):
                    return True
                break
            if body_ln.strip():
                has_body = True
    return False


def headline_problem(key: str, val: Any) -> str:
    """ask・userAction の文字列が見出しの行に出せない形なら、直し方を 1 文で返す（問題が無ければ空文字）。"""
    if not isinstance(val, str):
        return ""
    s = val.strip()
    reasons = []
    if "\n" in val or "\r" in val:
        reasons.append("改行")
    if re.search(r"(?i)https?://", s):
        reasons.append("URL")
    if "`" in s:
        reasons.append("コード（`）")
    if len(s) > HEADLINE_MAX_CHARS:
        reasons.append(f"{HEADLINE_MAX_CHARS} 字を超える長さ（{len(s)} 字）")
    if not reasons:
        return ""
    return (
        f"{key} に{'・'.join(reasons)}がある。{key} は見出しの行に出すため、{HEADLINE_MAX_CHARS} 字以内の短い 1 文にし、"
        "改行・URL・コードを入れない。手順・コマンドは detail に、URL は links（または detail）に書く（board の「項目の書き方」）"
    )


def field_changed(op: str, d: Dict[str, Any], old_item: Optional[Dict[str, Any]], key: str) -> bool:
    """この書き込みが key を新しく書くか書き換えるか。既存の値をそのまま書き直すだけの書き込みは含めない。

    op=update で既存の項目が分からない（手元に書き出しが無い）ときは、書き換えとして扱う。
    """
    if key not in d or is_delete_tombstone(d.get(key)):
        return False
    if isinstance(old_item, dict):
        return d[key] != old_item.get(key)
    return True


_TABLE_SEP_RE = re.compile(r"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$")
_PIPE_ROW_RE = re.compile(r"^\s*\|.*\|\s*$")
_QUOTE_PIPE_ROW_RE = re.compile(r"^\s*>\s?\s*\|.*\|\s*$")
_FULLWIDTH_PIPE_ROW_RE = re.compile(r"^\s*｜.*｜\s*$")


def _table_cells(line: str) -> List[str]:
    """board.html の tableCells と同じ規則でセルに分ける（「\\|」とコードの中の | は区切りにしない）。"""
    s = line.strip()
    if s.startswith("|"):
        s = s[1:]
    if s.endswith("|") and not s.endswith("\\|"):
        s = s[:-1]
    cells, cur, code, k = [], "", False, 0
    while k < len(s):
        c = s[k]
        if c == "\\" and s[k + 1:k + 2] == "|":
            cur += "|"
            k += 2
            continue
        if c == "`":
            code = not code
        if c == "|" and not code:
            cells.append(cur.strip())
            cur = ""
        else:
            cur += c
        k += 1
    cells.append(cur.strip())
    return cells


def _row_shape(line: Optional[str]) -> Tuple[int, bool]:
    """表の行に見える行の (セルの数, 両端が | か) を返す。表の行に見えない行は (0, False)。"""
    if line is None or "|" not in line or _QUOTE_PIPE_ROW_RE.match(line):
        return 0, False
    if re.match(r"^\s*(?:[-*+・]|\d+[.)]|#{1,6})\s", line):
        return 0, False
    n = len(_table_cells(line))
    return (n, bool(_PIPE_ROW_RE.match(line))) if n >= 2 else (0, False)


def detail_table_problem(detail: Any) -> str:
    """detail の表のつもりの行が、ボード（board.html の markdown()）で表にならない形なら、直し方を 1 文で返す。

    ボードは推測で表にしない。表と見なすのは、| を含む見出しの行の直後に、列の数が同じ区切り行（|---|---|）があるときだけ。
    表になった見出し・区切り行に続く | を含む行は、ボードと同じく表の本文として読み飛ばす。
    """
    if not isinstance(detail, str) or ("|" not in detail and "｜" not in detail):
        return ""
    tracker = FenceTracker(allow_indent=True)
    lines: List[Optional[str]] = []
    for raw in detail.replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        lines.append(None if tracker.feed(raw) else raw)
    fix = "表は「| 見出し | 見出し |」の行の直後に、同じ列の数の区切り行「|---|---|」を置き、表の行は引用（>）に入れず、半角の | と - で書く（board の「項目の書き方」）"
    i = 0
    while i < len(lines):
        line = lines[i]
        nxt = lines[i + 1] if i + 1 < len(lines) else None
        if line is None or nxt is None:
            i += 1
            continue
        if "|" in line and "|" in nxt and _TABLE_SEP_RE.match(nxt) and not _TABLE_SEP_RE.match(line):
            head_n, sep_n = len(_table_cells(line)), len(_table_cells(nxt))
            if head_n != sep_n:
                return f"detail の表の見出し（{head_n} 列）と区切り行（{sep_n} 列）の列の数が違い、ボードで表にならない（{line.strip()[:40]}）。{fix}"
            i += 2
            while i < len(lines) and lines[i] is not None and "|" in lines[i]:
                i += 1
            continue
        for row_re, label in ((_QUOTE_PIPE_ROW_RE, "引用（>）の中の表"), (_FULLWIDTH_PIPE_ROW_RE, "全角の ｜ で書いた表")):
            if row_re.match(line) and row_re.match(nxt):
                return f"detail の{label}はボードで表にならない（{line.strip()[:40]}）。{fix}"
        (n1, outer1), (n2, outer2) = _row_shape(line), _row_shape(nxt)
        if n1 and n2 and not _TABLE_SEP_RE.match(line) and ((outer1 and outer2) or n1 == n2):
            return f"detail の表に区切り行が無い（または「- -」「—」のような区切り行になっている）ため、ボードで表にならない（{line.strip()[:40]}）。{fix}"
        i += 1
    return ""


def apply_update_patch(old_item: Optional[Dict[str, Any]], patch: Dict[str, Any]) -> Dict[str, Any]:
    """Artifact write_db(op=update) の再帰的辞書マージと {"__delete__": true} キー削除を再現する。"""
    out: Dict[str, Any] = dict(old_item) if isinstance(old_item, dict) else {}
    for k, v in patch.items():
        if is_literal_delete_marker(v):
            out.pop(k, None)
        elif isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = apply_update_patch(out[k], v)
        elif isinstance(v, dict):
            out[k] = apply_update_patch({}, v)
        else:
            out[k] = v
    return out


def _load_handled_watermarks(board_id: str = "") -> Dict[str, str]:
    bid = (board_id or resolve_board_id()).strip()
    if not bid:
        return {}
    p = board_handled_cache_path(bid)
    try:
        with open(p, encoding="utf-8") as f:
            raw = json.load(f)
        if isinstance(raw, dict):
            return {str(k): str(v) for k, v in raw.items() if isinstance(k, str) and isinstance(v, str) and v.strip()}
    except (OSError, ValueError):
        pass
    return {}


def _save_handled_watermarks(wm: Dict[str, str], board_id: str = "") -> None:
    bid = (board_id or resolve_board_id()).strip()
    if not bid:
        return
    p = board_handled_cache_path(bid)
    parent = os.path.dirname(p)
    try:
        os.makedirs(parent, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=".board-hnd.", suffix=".tmp", dir=parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(wm, f, ensure_ascii=False)
            os.replace(tmp, p)
        except Exception:
            if os.path.exists(tmp):
                os.unlink(tmp)
    except OSError:
        pass


_SPECIFIC_GH_REL_URL_RE = re.compile(r"^https://github\.com/([^/\s?#]+)/([^/\s?#]+)/releases/tag/([^\s?#]+)", re.I)
_SPECIFIC_GH_URL_RE = re.compile(
    r"^https://github\.com/([^/\s?#]+)/([^/\s?#]+)/(pull|issues|discussions|commit|actions/runs)/([^/\s?#]+)",
    re.I,
)
_SPECIFIC_SLACK_MSG_RE = re.compile(r"^(https://[A-Za-z0-9.-]+\.slack\.com/archives/[A-Za-z0-9]+/p\d+)", re.I)
_SPECIFIC_TRACKER_RE = re.compile(r"^(https://[^\s?#]+/(?:pull|pulls|issue|issues|document|project|merge_requests|browse)/[^/\s?#]+)", re.I)


def specific_target_url(raw_url: Any) -> str:
    """個別対象（PR・Issue・課題管理票・Slack メッセージ等）を指す URL を正規化して返す。リポや Team 等のコンテナ URL は空文字。"""
    if not isinstance(raw_url, str) or not raw_url.strip():
        return ""
    no_frag = re.split(r"#(?!!)", raw_url.strip(), maxsplit=1)[0]
    u_base, sep, q_part = no_frag.partition("?")
    u = u_base.rstrip("/") + (sep + q_part if sep else "")
    m_rel = _SPECIFIC_GH_REL_URL_RE.match(u)
    if m_rel:
        return f"https://github.com/{m_rel.group(1).lower()}/{m_rel.group(2).lower()}/releases/tag/{m_rel.group(3)}"
    m_gh = _SPECIFIC_GH_URL_RE.match(u)
    if m_gh:
        return f"https://github.com/{m_gh.group(1).lower()}/{m_gh.group(2).lower()}/{m_gh.group(3).lower()}/{m_gh.group(4)}"
    m_sl = _SPECIFIC_SLACK_MSG_RE.match(u)
    if m_sl:
        q = ""
        m_th = re.search(r"[?&](thread_ts=[0-9.]+)", u)
        if m_th:
            q = "?" + m_th.group(1)
        return m_sl.group(1).lower() + q
    m_tr = _SPECIFIC_TRACKER_RE.match(u)
    if m_tr:
        return m_tr.group(1).lower()
    return ""


def _valid_pos_no(v: Any) -> bool:
    return isinstance(v, int) and not isinstance(v, bool) and v > 0


@contextmanager
def board_guard_lock(board_id: str = "") -> Iterator[None]:
    bid = (board_id or resolve_board_id() or "default").strip()
    lock_path = board_items_cache_path(bid)[:-5] + ".lock"
    parent = os.path.dirname(lock_path)
    try:
        os.makedirs(parent, exist_ok=True)
        lf = open(lock_path, "a+", encoding="utf-8")
    except OSError:
        yield
        return
    with lf:
        fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lf.fileno(), fcntl.LOCK_UN)


def _load_claims(board_id: str = "") -> Dict[str, Any]:
    bid = (board_id or resolve_board_id()).strip()
    empty: Dict[str, Any] = {"lastNo": 0, "claimedAt": 0.0, "nos": {}, "urls": {}, "sessions": {}}
    if not bid:
        return empty
    p = board_claims_cache_path(bid)
    if not os.path.isfile(p):
        return empty
    try:
        with open(p, encoding="utf-8") as f:
            raw = json.load(f)
        if not isinstance(raw, dict):
            return empty
        ln = raw.get("lastNo") if _valid_pos_no(raw.get("lastNo")) else 0
        cat = float(raw.get("claimedAt") or 0.0) if isinstance(raw.get("claimedAt"), (int, float)) else 0.0
        nos = {str(k): str(v) for k, v in (raw.get("nos") or {}).items() if str(k).isdigit() and isinstance(v, str) and v}
        urls = {str(k): str(v) for k, v in (raw.get("urls") or {}).items() if isinstance(k, str) and k and isinstance(v, str) and v}
        sess = {str(k): str(v) for k, v in (raw.get("sessions") or {}).items() if isinstance(k, str) and k and isinstance(v, str) and v}
        return {"lastNo": ln, "claimedAt": cat, "nos": nos, "urls": urls, "sessions": sess}
    except (OSError, ValueError):
        return empty


def _save_claims(claims: Dict[str, Any], board_id: str = "") -> None:
    bid = (board_id or resolve_board_id()).strip()
    if not bid:
        return
    p = board_claims_cache_path(bid)
    parent = os.path.dirname(p)
    try:
        os.makedirs(parent, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=".board-clm.", suffix=".tmp", dir=parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(claims, f, ensure_ascii=False)
            os.replace(tmp, p)
        except Exception:
            if os.path.exists(tmp):
                os.unlink(tmp)
    except OSError:
        pass


def _save_board_snapshot_unlocked(
    items_map: Dict[str, Any], bid: str, _from_guard: bool = False, export_mtime: float = 0.0
) -> None:
    snap_path = board_items_cache_path(bid)
    wm = _load_handled_watermarks(bid)
    wm_changed = False
    clean: Dict[str, Dict[str, Any]] = {}
    export_last = 0
    seq_doc = items_map.get("_seq")
    if isinstance(seq_doc, dict) and _valid_pos_no(seq_doc.get("lastNo")):
        export_last = seq_doc["lastNo"]
    for k, v in items_map.items():
        if not (isinstance(k, str) and k and not k.startswith("_") and isinstance(v, dict)):
            continue
        sk = str(k)
        if _valid_pos_no(v.get("no")):
            export_last = max(export_last, int(v["no"]))
        nh = str(v.get("handledAt") or "").strip()
        wh = wm.get(sk, "")
        if nh and (not wh or iso_gt(nh, wh)):
            wm[sk] = nh
            wm_changed = True
        elif wh and (not nh or iso_gt(wh, nh)):
            v = dict(v, handledAt=wh)
        clean[sk] = v
    if wm_changed:
        _save_handled_watermarks(wm, bid)
    if not _from_guard:
        cur_claims = _load_claims(bid)
        claimed_at = float(cur_claims.get("claimedAt") or 0.0)
        is_post_claim_export = export_mtime > 0.0 and claimed_at > 0.0 and export_mtime > (claimed_at + 0.05)
        # 並行する別サブエージェントの write_db で項番が先に進んでいる場合は、予約前に書いた古い書き出しでスナップショットや予約台帳を巻き戻さない（write_db 失敗後に新しく read_db した書き出しは再同期する）
        if int(cur_claims.get("lastNo") or 0) > export_last and not is_post_claim_export and os.path.isfile(snap_path):
            return
        nos_map: Dict[str, str] = {}
        urls_map: Dict[str, str] = {}
        sess_map: Dict[str, str] = {}
        for sk in sorted(clean.keys()):
            it = clean[sk]
            if _valid_pos_no(it.get("no")):
                nos_map.setdefault(str(it["no"]), sk)
            if (it.get("column") or "you") != "done":
                tu = specific_target_url(it.get("url"))
                if tu:
                    urls_map.setdefault(tu, sk)
                ts = str(it.get("session") or "").strip()
                if ts:
                    sess_map.setdefault(ts, sk)
        _save_claims(
            {"lastNo": export_last, "claimedAt": export_mtime if export_mtime > 0.0 else time.time(), "nos": nos_map, "urls": urls_map, "sessions": sess_map},
            bid,
        )
    parent = os.path.dirname(snap_path)
    try:
        os.makedirs(parent, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=".board-snap.", suffix=".tmp", dir=parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(clean, f, ensure_ascii=False)
            os.replace(tmp, snap_path)
        except Exception:
            if os.path.exists(tmp):
                os.unlink(tmp)
    except OSError:
        pass


def save_board_snapshot_for_guard(
    items_map: Dict[str, Any], board_id: str = "", _from_guard: bool = False, export_mtime: float = 0.0
) -> None:
    """read_db 書き出しを読んだ時点のボード項目スナップショットを保存し、直 write_db(update) の不整合検知に使う。"""
    bid = (board_id or resolve_board_id()).strip()
    if not bid or not isinstance(items_map, dict):
        return
    if _from_guard:
        _save_board_snapshot_unlocked(items_map, bid, _from_guard=True, export_mtime=export_mtime)
        return
    with board_guard_lock(bid):
        _save_board_snapshot_unlocked(items_map, bid, _from_guard=False, export_mtime=export_mtime)


def load_board_snapshot_for_guard(board_id: str = "") -> Optional[Dict[str, Dict[str, Any]]]:
    bid = (board_id or resolve_board_id()).strip()
    if not bid:
        return None
    snap_path = board_items_cache_path(bid)
    if not os.path.isfile(snap_path):
        return None
    try:
        with open(snap_path, encoding="utf-8") as f:
            raw = json.load(f)
        if isinstance(raw, dict):
            return {str(k): v for k, v in raw.items() if isinstance(k, str) and isinstance(v, dict)}
    except (OSError, ValueError):
        return None
    return None


def update_board_snapshot_for_guard(docs: List[Dict[str, Any]], board_id: str = "") -> Tuple[Optional[Dict[str, Dict[str, Any]]], Dict[str, str]]:
    bid = (board_id or resolve_board_id()).strip()
    if not bid:
        return None, {}
    cur = load_board_snapshot_for_guard(bid)
    wm = _load_handled_watermarks(bid)
    claims = _load_claims(bid)
    has_seq = any(str(e.get("doc_id") or "") == "_seq" for e in docs)
    track_claims = bool(cur is not None or has_seq or claims["lastNo"] > 0 or claims["nos"] or claims["urls"] or claims["sessions"])
    claims_changed = False
    wm_changed = False
    touched: Dict[str, Dict[str, Any]] = {}
    touched_hnd: Dict[str, str] = {}
    cur_changed = False
    for entry in docs:
        doc_id = str(entry.get("doc_id") or "").strip()
        if not doc_id:
            continue
        if doc_id == "_seq":
            d_seq = entry.get("data")
            if track_claims and isinstance(d_seq, dict) and _valid_pos_no(d_seq.get("lastNo")):
                if int(d_seq["lastNo"]) > int(claims["lastNo"]):
                    claims["lastNo"] = int(d_seq["lastNo"])
                    claims_changed = True
            continue
        if doc_id.startswith("_"):
            continue
        if entry.get("op") == "delete":
            if cur is not None and doc_id in cur:
                cur.pop(doc_id, None)
                cur_changed = True
            if doc_id in wm:
                wm.pop(doc_id, None)
                wm_changed = True
            if track_claims:
                for mp in (claims["urls"], claims["sessions"]):
                    for mk in [k for k, v in mp.items() if v == doc_id]:
                        mp.pop(mk, None)
                        claims_changed = True
            continue
        d = entry.get("data")
        if not isinstance(d, dict):
            continue
        if track_claims:
            if _valid_pos_no(d.get("no")):
                for nk in [k for k, v in claims["nos"].items() if v == doc_id]:
                    claims["nos"].pop(nk, None)
                claims["nos"][str(int(d["no"]))] = doc_id
                claims["lastNo"] = max(int(claims["lastNo"]), int(d["no"]))
                claims_changed = True
            eff_c = apply_update_patch((cur or {}).get(doc_id), d) if entry.get("op") == "update" else d
            if (eff_c.get("column") or "you") == "done" or d.get("column") == "done":
                for mp in (claims["urls"], claims["sessions"]):
                    for mk in [k for k, v in mp.items() if v == doc_id]:
                        mp.pop(mk, None)
                        claims_changed = True
            else:
                if entry.get("op") == "set" or "url" in d:
                    for uk in [k for k, v in claims["urls"].items() if v == doc_id]:
                        claims["urls"].pop(uk, None)
                    tu = specific_target_url(eff_c.get("url"))
                    if tu:
                        claims["urls"][tu] = doc_id
                    claims_changed = True
                if entry.get("op") == "set" or "session" in d:
                    for sk in [k for k, v in claims["sessions"].items() if v == doc_id]:
                        claims["sessions"].pop(sk, None)
                    ts = str(eff_c.get("session") or "").strip()
                    if ts:
                        claims["sessions"][ts] = doc_id
                    claims_changed = True
        if entry.get("op") == "set":
            if doc_id in wm:
                wm.pop(doc_id, None)
                wm_changed = True
            continue
        # PreToolUse 時点で set を cur に入れると通信失敗時の再試行が「既存項目への set」で止まるため、update と handledAt 水位のみ記録する
        hnd_s = str(d.get("handledAt") or "").strip() if isinstance(d.get("handledAt"), str) else ""
        if entry.get("op") == "update" and hnd_s:
            prev_h = wm.get(doc_id, "")
            if not prev_h or iso_gt(hnd_s, prev_h):
                wm[doc_id] = hnd_s
                wm_changed = True
            touched_hnd[doc_id] = wm.get(doc_id, hnd_s)
        if entry.get("op") == "update" and cur is not None and doc_id in cur:
            cur[doc_id] = apply_update_patch(cur.get(doc_id), d)
            touched[doc_id] = cur[doc_id]
            cur_changed = True
    if wm_changed:
        _save_handled_watermarks(wm, bid)
    if track_claims and claims_changed:
        claims["claimedAt"] = time.time()
        _save_claims(claims, bid)
    if cur is not None and cur_changed:
        save_board_snapshot_for_guard(cur, bid, _from_guard=True)
    return (touched or None), touched_hnd


def _missing_todo_rank(
    doc_id: str,
    op: str,
    d: Dict[str, Any],
    old_item: Optional[Dict[str, Any]],
    eff_item: Dict[str, Any],
) -> str:
    """TODO に置く（新しく置く・ほかの列や保留から戻す・ask を変える）項目に rank と rankReason が無ければ理由を返す。

    rank の無い項目はページで rank のある全項目のあとに出るため、人を止めている項目が一番下に埋もれる。
    今の項目が分からない update（スナップショットが無い生の write_db）は、列も実効の rank も分からないので判定しない。
    """
    if op != "set" and not isinstance(old_item, dict):
        return ""
    # ページ（board.html の colOf）は waiting・done 以外の列（未指定を含む）を TODO に出す
    if eff_item.get("column") in ("waiting", "done"):
        return ""
    # 列を書く update は、今の列と違えば戻したものとして見る（列の無い古い項目に you を書くと board writes は rank を空にする）
    # 保留を外すと、ページは保留の欄から TODO の本体に移す
    enters_todo = (
        op == "set"
        or old_item.get("column") in ("waiting", "done")
        or ("column" in d and d["column"] != old_item.get("column"))
        or (old_item.get("hold") is True and eff_item.get("hold") is not True)
    )
    ask_changed = isinstance(old_item, dict) and "ask" in d and d["ask"] != old_item.get("ask")
    # 保留のままの項目も、進めていない返事が残る項目も止める（置く時点で求めないと、あとで保留を外す・
    # 返事を処理するだけの書き込みのあと、rank の無いまま TODO の本体に出るため）
    if not (enters_todo or ask_changed):
        return ""
    r = eff_item.get("rank")
    rank_ok = r is not None and not isinstance(r, bool) and isinstance(r, (int, float)) and math.isfinite(r)
    if rank_ok and isinstance(eff_item.get("rankReason"), str) and eff_item["rankReason"].strip():
        return ""
    return (
        f"- {doc_id}: TODO に置く項目（新しく置く・WAITING や DONE や保留から戻す・ask を変える）に rank（数）と rankReason が無い。"
        "rank の無い項目はページで一番下に出て、人を止めている項目が埋もれる。"
        "board の playbooks/collect/rank.md の根拠で rank と、どの事実で上にしたかを 1 行で rankReason に書く"
    )


def _is_valid_mark_sent(
    entry: Dict[str, Any],
    ref_now: float,
    existing_items: Optional[Dict[str, Dict[str, Any]]],
) -> bool:
    """窓口が返事 1 回分の処理の最初に yt.py board mark-sent で出す PROCESSING ロック更新（sentAt + sentRepliedAt のみ）か。"""
    if entry.get("op") != "update":
        return False
    d = entry.get("data")
    if not isinstance(d, dict) or set(d.keys()) != {"sentAt", "sentRepliedAt"}:
        return False
    sent_at, sent_rep = d.get("sentAt"), d.get("sentRepliedAt")
    if not isinstance(sent_at, str) or not isinstance(sent_rep, str) or not sent_at.strip() or not sent_rep.strip():
        return False
    sent_ep = _parse_iso_epoch(sent_at)
    if sent_ep is None or _parse_iso_epoch(sent_rep) is None or abs(sent_ep - ref_now) > SKEW_SECONDS:
        return False
    doc_id = str(entry.get("doc_id") or "")
    old = existing_items.get(doc_id) if isinstance(existing_items, dict) else None
    if not isinstance(old, dict):
        return False
    old_rep = str(old.get("repliedAt") or "").strip()
    old_hnd = str(old.get("handledAt") or "").strip()
    old_fwd = str(old.get("forwardedAt") or "").strip()
    if not old_rep or (old_hnd and iso_ge(old_hnd, old_rep)):
        return False
    if old_fwd and old.get("column") != "done" and iso_ge(old_fwd, old_rep):
        return False
    old_s_at = str(old.get("sentAt") or "").strip()
    old_s_rep = str(old.get("sentRepliedAt") or "").strip()
    if old_s_at and old_s_rep and iso_ge(old_s_rep, old_rep):
        return False
    return sent_rep.strip() == old_rep


def validate_write_docs(
    docs: List[Dict[str, Any]],
    now_epoch: Optional[float] = None,
    existing_items: Optional[Dict[str, Dict[str, Any]]] = None,
    claims: Optional[Dict[str, Any]] = None,
) -> tuple:
    """書き込みドキュメント一覧を検証し (reply_lines, hard_problems, soft_problems) を返す。"""
    ref_now = float(time.time() if now_epoch is None else now_epoch)
    reply_lines: List[str] = []
    for entry in docs:
        doc_id = entry["doc_id"]
        if entry["op"] == "delete" or str(entry["op"]).startswith("unsupported:"):
            continue
        d = entry["data"]
        if any(k in d for k in FORBIDDEN_USER_FIELDS) and not _is_valid_mark_sent(entry, ref_now, existing_items):
            reply_lines.append(
                f"- {doc_id}: 返事の欄（ユーザーがページで保存する reply・replyNote・repliedAt・replies・replyId・undoneReplies・userAfter・userMovedAt、処理中の印の sentAt・sentRepliedAt）を書いている。処理中の印は返事 1 回分の処理の最初に scripts/yt.py board mark-sent の出力だけで書く。書き込みから外す（今ある項目は update で書く。board の scripts/yt.py board writes）"
            )
    if reply_lines:
        return reply_lines, [], []

    limit = int(ref_now) + SKEW_SECONDS
    hard_problems: List[str] = []
    batch_ts: Dict[str, Dict[str, str]] = {}
    working_existing: Optional[Dict[str, Dict[str, Any]]] = (
        dict(existing_items) if existing_items is not None else None
    )
    reassigned_ids = {
        str(e["doc_id"]) for e in docs
        if e["op"] in ("set", "update") and not str(e["doc_id"]).startswith("_") and isinstance(e.get("data"), dict) and _valid_pos_no(e["data"].get("no"))
    }
    no_owners: Dict[int, str] = {}
    if isinstance(working_existing, dict):
        for ek, ev in sorted(working_existing.items()):
            if not ek.startswith("_") and isinstance(ev, dict) and _valid_pos_no(ev.get("no")) and ek not in reassigned_ids:
                no_owners.setdefault(int(ev["no"]), ek)
    if isinstance(claims, dict):
        for nk, nv in (claims.get("nos") or {}).items():
            if str(nk).isdigit() and str(nv) not in reassigned_ids:
                no_owners.setdefault(int(nk), str(nv))
    done_or_del_ids = {
        str(e["doc_id"]) for e in docs
        if e["op"] == "delete" or (isinstance(e.get("data"), dict) and e["data"].get("column") == "done")
    }
    url_owners: Dict[str, str] = {}
    sess_owners: Dict[str, str] = {}
    if isinstance(working_existing, dict):
        for ek, ev in sorted(working_existing.items()):
            if not ek.startswith("_") and isinstance(ev, dict) and ek not in done_or_del_ids and (ev.get("column") or "you") != "done":
                tu_e = specific_target_url(ev.get("url"))
                if tu_e:
                    url_owners.setdefault(tu_e, ek)
                ts_e = str(ev.get("session") or "").strip()
                if ts_e:
                    sess_owners.setdefault(ts_e, ek)
    if isinstance(claims, dict):
        for uk, uv in (claims.get("urls") or {}).items():
            if str(uv) not in done_or_del_ids:
                url_owners.setdefault(str(uk), str(uv))
        for sk, sv in (claims.get("sessions") or {}).items():
            if str(sv) not in done_or_del_ids:
                sess_owners.setdefault(str(sk), str(sv))
    prev_seq_last = 0
    if isinstance(working_existing, dict) and isinstance(working_existing.get("_seq"), dict) and _valid_pos_no(working_existing["_seq"].get("lastNo")):
        prev_seq_last = max(prev_seq_last, int(working_existing["_seq"]["lastNo"]))
    if isinstance(claims, dict) and _valid_pos_no(claims.get("lastNo")):
        prev_seq_last = max(prev_seq_last, int(claims["lastNo"]))

    seen_batch_ops: Dict[str, str] = {}
    for entry in docs:
        doc_id = entry["doc_id"]
        if str(entry["op"]).startswith("unsupported:"):
            bad_op = str(entry["op"]).split(":", 1)[1]
            hard_problems.append(
                f"- {doc_id}: 未対応の書き込み操作（op={bad_op}）は許可されていません。scripts/yt.py board writes で生成した set / update（または delete）を使ってください"
            )
            continue
        if doc_id in seen_batch_ops:
            hard_problems.append(
                f"- {doc_id}: 同一バッチ内に同じ項目への複数操作（{seen_batch_ops[doc_id]} と {entry['op']}）が含まれています。更新と削除が競合しないよう board archive に --changes を渡すか 1 操作にまとめてください"
            )
            continue
        seen_batch_ops[doc_id] = str(entry["op"])
        if entry["op"] == "delete":
            old_del = working_existing.get(doc_id) if isinstance(working_existing, dict) else None
            if isinstance(old_del, dict):
                old_del_col = str(old_del.get("column") or "you").strip() or "you"
                if old_del_col != "done":
                    hard_problems.append(
                        f"- {doc_id}: DONE でない稼働中の項目（現在の列: {old_del_col}）は delete（削除・退避）できません。最新のボードを書き出し直してください"
                    )
                del_rep_s = str(old_del.get("repliedAt") or "").strip()
                del_hnd_s = str(old_del.get("handledAt") or "").strip()
                if del_rep_s and (not del_hnd_s or iso_gt(del_rep_s, del_hnd_s)):
                    hard_problems.append(
                        f"- {doc_id}: 未処理の返事（repliedAt: {del_rep_s}）が残っている項目は delete（削除・退避）できません。先に返事を処理して handledAt を進めてください"
                    )
                working_existing.pop(doc_id, None)
            continue
        d = entry["data"]
        if entry["op"] == "set" and _has_delete_tombstone_recursive(d):
            hard_problems.append(
                f"- {doc_id}: op=set の書き込みには削除指定 {{\"__delete__\": true}} を使えません（Artifact write_db が拒否するため、不要なキーは最初から省いて書いてください）"
            )
        if doc_id == "_seq":
            ln_val = d.get("lastNo")
            if ln_val is not None:
                if not _valid_pos_no(ln_val):
                    hard_problems.append("- _seq: lastNo は正の整数で指定してください")
                elif int(ln_val) < prev_seq_last:
                    hard_problems.append(
                        f"- _seq: lastNo（{ln_val}）が現在の値（{prev_seq_last}）より古くなっています。並行する別の書き込みで項番が進んだため、read_db で最新のボードを書き出し直してから board writes をやり直してください"
                    )
            continue
        if doc_id == "_receipt":
            continue
        if "no" in d and d["no"] is not None:
            if not _valid_pos_no(d["no"]):
                hard_problems.append(f"- {doc_id}: no は正の整数で指定してください")
            else:
                n_int = int(d["no"])
                n_owner = no_owners.get(n_int)
                if n_owner and n_owner != doc_id:
                    hard_problems.append(
                        f"- {doc_id}: 項番 #{n_int} が別項目（{n_owner}）と重複しています。並行する書き込みで同じ番号が振られたため、read_db で最新のボードを書き出し直してから board writes をやり直してください"
                    )
                else:
                    no_owners[n_int] = doc_id
        if entry["op"] == "set" and isinstance(working_existing, dict) and doc_id in working_existing:
            hard_problems.append(
                f"- {doc_id}: 既存のボード項目に対して op=set（全置換）を使うと保存済みの返事履歴や手並べ位置が消えます。op=update（scripts/yt.py board writes）で書き換えてください"
            )
        old_for_dup = working_existing.get(doc_id) if (working_existing is not None and entry["op"] == "update") else None
        eff_col_dup = d.get("column") if d.get("column") is not None else (old_for_dup.get("column") if isinstance(old_for_dup, dict) and old_for_dup.get("column") is not None else "you")
        if eff_col_dup != "done" and (entry["op"] == "set" or "url" in d or "session" in d):
            if entry["op"] == "set" or "url" in d:
                tu_new = specific_target_url(d.get("url"))
                if tu_new:
                    u_owner = url_owners.get(tu_new)
                    if u_owner and u_owner != doc_id:
                        hard_problems.append(
                            f"- {doc_id}: 同じ対象 url（{d.get('url')}）を持つ項目 {u_owner} がすでにボードにあります。別 ID で重複させず、{u_owner} を update してください"
                        )
                    else:
                        url_owners[tu_new] = doc_id
            if entry["op"] == "set" or "session" in d:
                ts_new = str(d.get("session") or "").strip() if not is_delete_tombstone(d.get("session")) else ""
                if ts_new:
                    s_owner = sess_owners.get(ts_new)
                    if s_owner and s_owner != doc_id:
                        hard_problems.append(
                            f"- {doc_id}: 同じ session（{ts_new}）を持つ項目 {s_owner} がすでにボードにあります。別 ID で重複させず、{s_owner} を update してください"
                        )
                    else:
                        sess_owners[ts_new] = doc_id
        if "detail" in d and d["detail"] is not None and not isinstance(d["detail"], str):
            hard_problems.append(f"- {doc_id}: detail は文字列で書いてください")
        for k in ("updatedAt", "handledAt", "forwardedAt", "holdAt"):
            ep = _parse_iso_epoch(d.get(k))
            if ep is not None and ep > limit:
                hard_problems.append(
                    f"- {doc_id}: {k} が今より先の時刻（{d[k]}）。先の時刻を入れるとユーザーの返事が処理済みに化けるため通しません。date -u で読んだ今の時刻か、進めた返事の repliedAt を入れる"
                )
        state = batch_ts.setdefault(doc_id, {"forwardedAt": "", "handledAt": ""})
        if "forwardedAt" in d:
            state["forwardedAt"] = str(d.get("forwardedAt") or "").strip() if isinstance(d.get("forwardedAt"), str) else ""
        if "handledAt" in d:
            state["handledAt"] = str(d.get("handledAt") or "").strip() if isinstance(d.get("handledAt"), str) else ""
        old_item = working_existing.get(doc_id) if (working_existing is not None and entry["op"] == "update") else None
        fwd_s = state["forwardedAt"]
        hnd_s = state["handledAt"]
        if fwd_s and hnd_s and iso_ge(hnd_s, fwd_s):
            hard_problems.append(
                f"- {doc_id}: forwardedAt（{fwd_s}）と handledAt（{hnd_s}）を同時に同じ時刻以上で書いている。"
                "作業セッションへ中継した返事は handled を付けず forwarded: true のみ指定する（同時に書くとボード上で未回答 TODO に戻って見える）"
            )
        if fwd_s and isinstance(old_item, dict):
            old_hnd_for_fwd = str(old_item.get("handledAt") or "").strip()
            if old_hnd_for_fwd and iso_ge(old_hnd_for_fwd, fwd_s):
                hard_problems.append(
                    f"- {doc_id}: すでに処理済みの返事（handledAt: {old_hnd_for_fwd} >= forwardedAt: {fwd_s}）に後から配送印（forwardedAt）を書くことはできません"
                )
        if "handledAt" in d and isinstance(old_item, dict):
            old_hnd_prev = str(old_item.get("handledAt") or "").strip()
            new_hnd_cur = str(d.get("handledAt") or "").strip() if isinstance(d.get("handledAt"), str) else ""
            if old_hnd_prev and (not new_hnd_cur or iso_gt(old_hnd_prev, new_hnd_cur)):
                hard_problems.append(
                    f"- {doc_id}: すでに進んだ handledAt（{old_hnd_prev}）をより古い値（{new_hnd_cur or '空'}）に巻き戻すことはできません。read_db で最新のボードを書き出し直してください"
                )
            old_fwd_prev = str(old_item.get("forwardedAt") or "").strip()
            if old_fwd_prev and new_hnd_cur and iso_ge(new_hnd_cur, old_fwd_prev) and ("forwardedAt" not in d or str(d.get("forwardedAt") or "").strip()):
                hard_problems.append(
                    f"- {doc_id}: 配送済み返事（forwardedAt: {old_fwd_prev}）を handledAt（{new_hnd_cur}）で完了にする更新では forwardedAt: \"\" も一緒に指定して配送印を消してください"
                )
        col = d.get("column") if d.get("column") is not None else (old_item.get("column") if isinstance(old_item, dict) and old_item.get("column") is not None else "you")
        detail = d.get("detail")
        wait_for_raw = d["waitFor"] if "waitFor" in d else (old_item.get("waitFor") if isinstance(old_item, dict) else None)
        wait_for_str = str(wait_for_raw or "").strip() if wait_for_raw is not None else ""
        eff_links = d["links"] if "links" in d else (old_item.get("links") if isinstance(old_item, dict) else None)
        if col == "you" and len(wait_for_str) == 0 and isinstance(detail, str) and RECOMMEND_RE.search(detail):
            has_source = bool(SOURCE_RE.search(detail)) or _has_https_link(eff_links)
            detail_no_urls = URL_STRIP_RE.sub("", detail)
            has_evidence = bool(EVIDENCE_RE.search(detail_no_urls))
            if not (has_source and has_evidence):
                hard_problems.append(
                    f"- {doc_id}: detail におすすめがあるのに、原典（読んだもの / Sources / links）と具体的な根拠（ファイル:行・PR/Issue番号・コマンド出力・根拠: …）の両方が揃っていない。links に URL を置くだけでも通らないため、detail に確認した原典と具体的根拠を書く"
                )
        if isinstance(old_item, dict):
            old_rep_s = str(old_item.get("repliedAt") or "").strip()
            old_hnd_s = str(old_item.get("handledAt") or "").strip()
            if old_rep_s and (not old_hnd_s or iso_gt(old_rep_s, old_hnd_s)):
                old_ask_s = old_item.get("ask")
                old_det_s = str(old_item.get("detail") or "")
                old_cb = old_item.get("choiceBindings")
                old_has_cb_ext = isinstance(old_cb, dict) and any(
                    isinstance(bv, dict) and bv.get("action") == "external_post" for bv in old_cb.values()
                )
                old_is_ext_post = (
                    str(old_item.get("domain") or "") == "external_post"
                    or "\n---" in old_det_s
                    or old_has_cb_ext
                    or (
                        isinstance(old_ask_s, str)
                        and bool(POST_ASK_RE.search(old_ask_s))
                        and not bool(BOT_REPLY_ASK_RE.search(old_ask_s))
                    )
                )
                g_keys = (
                    ("column", "ask", "choices", "detail", "url", "state", "diffSha256")
                    if old_is_ext_post
                    else ("column", "ask", "choices", "url", "state", "diffSha256")
                )
                changed_protected_q = any(k in d and d[k] != old_item.get(k) for k in g_keys)
                strict_g_keys = ("detail", "url", "state", "diffSha256") if old_is_ext_post else ("url", "state", "diffSha256")
                changed_strict_q = any(k in d and d[k] != old_item.get(k) for k in strict_g_keys)
                new_hnd_s = str(d.get("handledAt") or "").strip() if isinstance(d.get("handledAt"), str) else ""
                if old_is_ext_post or changed_strict_q:
                    hnd_ok = bool(new_hnd_s) and iso_ge(new_hnd_s, old_rep_s)
                else:
                    hnd_ok = bool(new_hnd_s) and (not old_hnd_s or iso_gt(new_hnd_s, old_hnd_s))
                if changed_protected_q and not hnd_ok:
                    hard_problems.append(
                        f"- {doc_id}: 未処理の返事（repliedAt: {old_rep_s}）が残っている項目の {'・'.join(g_keys)} を handledAt の進行なしで書き換えると、古い返事が新しい内容と混同されます。handledAt に進めた返事の repliedAt を指定してください"
                    )
        eff_item = apply_update_patch(old_item, d) if entry["op"] == "update" else dict(d)
        problem = _missing_todo_rank(doc_id, entry["op"], d, old_item, eff_item)
        if problem:
            hard_problems.append(problem)
        if any(k in d for k in ("userAction", "column", "ask")):
            ua_problem = user_action_problem(eff_item)
            if ua_problem:
                hard_problems.append(f"- {doc_id}: {ua_problem}")
        for hl_key in HEADLINE_FIELDS:
            if field_changed(entry["op"], d, old_item, hl_key):
                hl_problem = headline_problem(hl_key, d[hl_key])
                if hl_problem:
                    hard_problems.append(f"- {doc_id}: {hl_problem}")
        if field_changed(entry["op"], d, old_item, "detail"):
            tbl_problem = detail_table_problem(d["detail"])
            if tbl_problem:
                hard_problems.append(f"- {doc_id}: {tbl_problem}")
        if "choiceBindings" in d and not is_delete_tombstone(d["choiceBindings"]):
            hard_problems.append(f"- {doc_id}: choiceBindings は v5.0.0 で廃止されました（domain と stopReason を指定してください）")
        m_pr_id = PR_ID_NUM_RE.match(doc_id)
        eff_url_s = str(eff_item.get("url") or "").strip()
        m_pr_url = PR_URL_NUM_RE.search(eff_url_s) if eff_url_s else None
        if m_pr_id and m_pr_url and m_pr_id.group(1) != m_pr_url.group(1):
            hard_problems.append(
                f"- {doc_id}: PR 項目 ID（#{m_pr_id.group(1)}）と url（#{m_pr_url.group(1)}）の PR 番号が一致しません。別 PR は新しい項目として起票してください"
            )
        if "stopReason" in d and d["stopReason"] is not None:
            if not isinstance(d["stopReason"], str) or d["stopReason"] not in VALID_STOP_REASONS:
                hard_problems.append(
                    f"- {doc_id}: stopReason は {' / '.join(x for x in VALID_STOP_REASONS if x)}（または空文字）で書いてください"
                )
        if "domain" in d and d["domain"] is not None:
            if not isinstance(d["domain"], str) or d["domain"] not in VALID_DOMAINS:
                hard_problems.append(
                    f"- {doc_id}: domain は {' / '.join(x for x in VALID_DOMAINS if x)}（または空文字）で書いてください"
                )
        choices_known = ("choices" in d) or isinstance(old_item, dict) or (entry["op"] == "set")
        eff_choices_raw = d["choices"] if "choices" in d else (old_item.get("choices") if isinstance(old_item, dict) else None)
        valid_ch = [str(c) for c in (eff_choices_raw or []) if isinstance(c, str) and c] if isinstance(eff_choices_raw, list) else []
        detail_updated_without_rec = ("detail" in d) and ("recommendedChoice" not in d)
        eff_rec_choice = (
            d["recommendedChoice"]
            if "recommendedChoice" in d
            else ("" if detail_updated_without_rec else (old_item.get("recommendedChoice") if isinstance(old_item, dict) else None))
        )
        if "recommendedChoice" in d and d["recommendedChoice"] is not None:
            if not isinstance(d["recommendedChoice"], str):
                hard_problems.append(f"- {doc_id}: recommendedChoice は文字列または null で書いてください")
        if isinstance(eff_rec_choice, str) and eff_rec_choice and choices_known and ("recommendedChoice" in d or "choices" in d):
            if not valid_ch or eff_rec_choice not in valid_ch:
                hard_problems.append(
                    f"- {doc_id}: recommendedChoice（{eff_rec_choice!r}）が choices に含まれていません。choices のいずれかの文字列をそのまま指定してください"
                )
        rec_col = d["column"] if "column" in d else (old_item.get("column") if isinstance(old_item, dict) else ("you" if entry["op"] == "set" else None))
        rec_detail = d["detail"] if "detail" in d else (old_item.get("detail") if isinstance(old_item, dict) else None)
        rec_wait = d["waitFor"] if "waitFor" in d else (old_item.get("waitFor") if isinstance(old_item, dict) else "")
        rec_wait_s = str(rec_wait or "").strip() if rec_wait is not None else ""
        if (
            rec_col == "you"
            and len(rec_wait_s) == 0
            and valid_ch
            and isinstance(rec_detail, str)
            and RECOMMEND_RE.search(rec_detail)
            and (entry["op"] == "set" or any(k in d for k in ("detail", "choices", "recommendedChoice", "column")))
        ):
            from yt.decisions import extract_recommendation

            _, rec_status = extract_recommendation(
                rec_detail,
                valid_ch,
                recommended_choice=eff_rec_choice if isinstance(eff_rec_choice, str) else "",
            )
            if rec_status == "unmatched":
                hard_problems.append(
                    f"- {doc_id}: detail におすすめがあるのに choices のどれとも一意に一致せず、recommendedChoice も未指定です。recommendedChoice に choices のいずれかの文字列をそのまま指定してください"
                )
        had_pair_tombstones = (
            entry["op"] == "update"
            and isinstance(d.get("pair"), dict)
            and bool(d["pair"])
            and any(is_delete_tombstone(v) for v in d["pair"].values())
        )
        eff_pair_val = eff_item.get("pair") if entry["op"] == "update" else d.get("pair")
        if "pair" in d and d["pair"] is not None:
            if not isinstance(d["pair"], dict) or not d["pair"]:
                hard_problems.append(
                    f"- {doc_id}: pair 欄の形式が不正です。{{\"peer\": \"<当てた相手>\", \"verdict\": \"<採否・指摘なし>\"}}（必要時 \"unreached\" を追加）または {{\"exempt\": \"<対象外理由>\"}}（消すときは null）で書いてください"
                )
            elif not (had_pair_tombstones and eff_pair_val == {}) and not is_valid_pair_obj(eff_pair_val):
                hard_problems.append(
                    f"- {doc_id}: pair 欄の形式が不正です。{{\"peer\": \"<当てた相手>\", \"verdict\": \"<採否・指摘なし>\"}}（必要時 \"unreached\" を追加）または {{\"exempt\": \"<対象外理由>\"}}（消すときは null）で書いてください"
                )
        # decide のペアの欄は、TODO に出ると分かる書き込み（column に you を書いたか、列を書かずに新しく作る set）なら、
        # waitFor が残っていても見る。列を書かない update は、今の列が WAITING かもしれないので見ない。
        # existing_items が渡された事前検査では、detail / pair / column / ask のいずれかを触る update について
        # 既存値と今回更新を重ねた実効値で判定する（detail のみ部分更新で既存 pair を誤ブロックせず、pair: null 単独消去も止める）。
        # ボード（board.html の colOf）は、waiting・done 以外の列（null や知らない値を含む）を TODO に出す。
        if isinstance(old_item, dict):
            touches_decide = any(k in d for k in ("detail", "pair", "column", "ask"))
            eff_col = eff_item.get("column")
            eff_detail = eff_item.get("detail")
            eff_pair = None if eff_pair_val == {} else eff_pair_val
            decide_todo = touches_decide and (eff_col not in ("waiting", "done"))
        else:
            eff_detail = detail
            eff_pair = None if eff_pair_val == {} else eff_pair_val
            if "column" in d:
                decide_todo = d.get("column") not in ("waiting", "done")
            else:
                decide_todo = entry["op"] == "set"
        if decide_todo and decide_pair_mode() != "off" and isinstance(eff_detail, str) and (RECOMMEND_RE.search(eff_detail) or DECIDE_RECOMMEND_RE.search(eff_detail)):
            if DECIDE_MARKER_RE.search(eff_detail) and not is_valid_pair_obj(eff_pair):
                hard_problems.append(
                    f"- {doc_id}: decide のおすすめ（「残す先:」のある項目）なのに、構造化 pair 欄が無い。pair 欄に {{\"peer\": \"<当てた相手>\", \"verdict\": \"<指摘ごとの採否か『指摘なし』>\"}}（呼べなかった相手があれば \"unreached\" を追加、事実確認のみなら {{\"exempt\": \"事実を確かめる Issue\"}}）を書いてください"
                )
        is_ext_post_dom = str(eff_item.get("domain") or "") == "external_post"
        if isinstance(old_item, dict):
            eff_col_post = eff_item.get("column") if eff_item.get("column") is not None else "you"
            eff_ask_post = eff_item.get("ask")
            is_post_ask = (
                isinstance(eff_ask_post, str)
                and bool(POST_ASK_RE.search(eff_ask_post))
                and not bool(BOT_REPLY_ASK_RE.search(eff_ask_post))
            )
            touches_post = any(k in d for k in ("ask", "detail", "domain", "column"))
            if touches_post and eff_col_post not in ("waiting", "done") and (is_post_ask or is_ext_post_dom):
                raw_ed = eff_item.get("detail")
                eff_body = raw_ed.strip() if isinstance(raw_ed, str) else ""
                if len(eff_body) == 0 or bool(PATH_ONLY_DETAIL_RE.match(eff_body)):
                    hard_problems.append(
                        f"- {doc_id}: 外部投稿の承認を求める項目なのに、detail に投稿する文面そのものが入っていない（未指定・空・またはファイルパス参照のみ）。ユーザーはボードだけを見て承認するため、投稿文全文を detail に入れる（board の「項目の書き方」）"
                    )
            touches_send = any(k in d for k in ("ask", "userAction", "choices", "detail", "column"))
            if (
                touches_send
                and eff_col_post not in ("waiting", "done")
                and asks_send_decision(eff_item)
                and not has_post_body_section(eff_item.get("detail"))
            ):
                hard_problems.append(f"- {doc_id}: 文面を送るかの判断を求める項目なのに、detail に文面の区切り節が無い。{POST_SECTION_FIX}")
        else:
            ask = d.get("ask")
            is_post_ask = (
                "ask" in d
                and isinstance(ask, str)
                and bool(POST_ASK_RE.search(ask))
                and not bool(BOT_REPLY_ASK_RE.search(ask))
            )
            implied_waiting_update = entry["op"] == "update" and ("column" not in d) and len(wait_for_str) > 0
            if col not in ("waiting", "done") and not implied_waiting_update and (is_post_ask or ("domain" in d and is_ext_post_dom)):
                raw_dd = d.get("detail")
                body = raw_dd.strip() if isinstance(raw_dd, str) else ""
                if ("detail" not in d) or len(body) == 0 or bool(PATH_ONLY_DETAIL_RE.match(body)):
                    hard_problems.append(
                        f"- {doc_id}: 外部投稿の承認を求める項目なのに、detail に投稿する文面そのものが入っていない（未指定・空・またはファイルパス参照のみ）。ユーザーはボードだけを見て承認するため、投稿文全文を detail に入れる（board の「項目の書き方」）"
                    )
            if (
                col not in ("waiting", "done")
                and not implied_waiting_update
                and "detail" in d
                and asks_send_decision(d)
                and not has_post_body_section(d.get("detail"))
            ):
                hard_problems.append(f"- {doc_id}: 文面を送るかの判断を求める項目なのに、detail に文面の区切り節が無い。{POST_SECTION_FIX}")
        if working_existing is not None:
            working_existing[doc_id] = eff_item

    if hard_problems:
        return [], hard_problems, []

    problems: List[str] = []
    for entry in docs:
        doc_id = entry["doc_id"]
        op = entry["op"]
        d = entry["data"]
        if doc_id == "_receipt":
            if "sources" not in d or not isinstance(d.get("sources"), list):
                problems.append("- _receipt: sources 配列が無い（scripts/yt.py board receipt で生成する）")
        elif doc_id == "_seq":
            continue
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
    return [], [], problems


def run() -> int:
    raw = sys.stdin.read()
    if not raw.strip():
        sys.stderr.write("board-guard internal error: empty hook payload\n")
        return 1
    payload = json.loads(raw)
    if not isinstance(payload, dict):
        sys.stderr.write("board-guard internal error: hook payload must be a JSON object\n")
        return 1
    tool = payload.get("tool_input")
    if not isinstance(tool, dict) or tool.get("action") != "write_db":
        return 0

    board_id = resolve_board_id()
    if not board_id or board_id not in str(tool.get("url") or ""):
        return 0

    docs = _load_docs(tool)
    if not docs:
        return 0

    with board_guard_lock(board_id):
        existing_items = load_board_snapshot_for_guard(board_id)
        raw_claims = _load_claims(board_id)
        eff_claims = raw_claims if (existing_items is not None or raw_claims["lastNo"] > 0 or raw_claims["nos"] or raw_claims["urls"] or raw_claims["sessions"]) else None
        reply_lines, hard_problems, problems = validate_write_docs(docs, existing_items=existing_items, claims=eff_claims)
        if reply_lines:
            _deny(
                "YOUR TURN!!! への書き込みを止めました（board の「項目の書き方」）。\n"
                + "\n".join(reply_lines)
            )
            return 0

        if hard_problems:
            _deny(
                "YOUR TURN!!! への書き込みを止めました（停止ルール・返事保全に関わる違反のため、再試行してもそのままでは通りません）。\n"
                + "\n".join(hard_problems)
                + "\n内容を直してから書き込み直してください。"
            )
            return 0

        if not problems:
            update_board_snapshot_for_guard(docs, board_id)
            return 0

    _deny(
        "YOUR TURN!!! への書き込みを止めました。このままだと、ユーザーの返事が消えて見えるか、根拠の無いおすすめ、古い返事、済んだ待ちが残ります（board の「項目の書き方」）。\n"
        + "\n".join(problems)
        + "\n内容を直してから書き込み直してください。"
    )
    return 0


def main() -> int:
    try:
        return run()
    except Exception as e:
        sys.stderr.write(f"board-guard internal error: {e}\n")
        return 1
