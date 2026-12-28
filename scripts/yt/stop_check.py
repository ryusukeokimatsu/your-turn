"""Stop hook: 窓口が会話でだけ人に聞いた問いを、トランスクリプトの増分走査で見つけて 1 回止める。"""
from contextlib import contextmanager
import fcntl
import hashlib
import json
import os
import re
import sys
import time
import unicodedata
from typing import Any, Dict, Iterator, List, Optional, Tuple

from yt.board_brief import read_hub_id
from yt.config import config_paths, state_dir
from yt.markdown_util import iter_non_fenced_lines
from yt.util import save_json_atomic

SESSION_TTL_SECONDS = 7 * 86400


def _stop_check_dir() -> str:
    return os.path.join(state_dir(), "stop-check")


def _session_key(session_id: str) -> str:
    sid = (session_id or "").strip() or "default"
    safe = re.sub(r"[^A-Za-z0-9_.-]+", "_", sid)[:48]
    digest = hashlib.sha256(sid.encode("utf-8")).hexdigest()[:16]
    return f"{safe}-{digest}"


def _session_files(session_id: str) -> Tuple[str, str]:
    d = _stop_check_dir()
    key = _session_key(session_id)
    return os.path.join(d, f"{key}.json"), os.path.join(d, f"{key}.lock")


@contextmanager
def _session_lock(lock_path: str) -> Iterator[None]:
    os.makedirs(os.path.dirname(lock_path), mode=0o700, exist_ok=True)
    with open(lock_path, "a+", encoding="utf-8") as lock_f:
        fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)


def _purge_old_sessions(d: str, now_ts: float, keep_prefix: str = "") -> None:
    if not os.path.isdir(d):
        return
    for fn in os.listdir(d):
        if not fn.endswith((".json", ".asked", ".lock")):
            continue
        if keep_prefix and fn in (f"{keep_prefix}.json", f"{keep_prefix}.lock"):
            continue
        p = os.path.join(d, fn)
        try:
            if now_ts - os.path.getmtime(p) > SESSION_TTL_SECONDS:
                os.unlink(p)
        except OSError:
            pass


_QUESTION_TAIL_STRIP_RE = re.compile(r"[\s\"'）)\]*_`~！!…。.　]+$")
_HUB_SET_RE = re.compile(r"\bboard\s+hub\s+set\s+(session_[A-Za-z0-9]{8,})")
_BOARD_WRITE_TOOLS = {"Artifact", "ArtifactData"}
_BOARD_APPLY_RE = re.compile(r"\bboard\s+apply\b")  # 手元の正本への書き込み（config.json の boardStore を使うとき）
_QUESTION_PHRASE_RE = re.compile(r"(?:ますか|ましょうか|でしょうか|ですか)$")
_BOARD_ITEM_LINE_RE = re.compile(r"^[-*+]\s*(?:\*\*|__)?#\d+")


def _strip_trailing_symbols(line: str) -> str:
    """行末の絵文字・記号・閉じ括弧・強調記号を落とす（「どうする？✨」を「どうする？」として読むため）。"""
    out = line.rstrip()
    while out:
        ch = out[-1]
        if unicodedata.category(ch) in ("So", "Sk", "Mn", "Cf", "Cs") or _QUESTION_TAIL_STRIP_RE.fullmatch(ch):
            out = out[:-1]
            continue
        break
    return out


def question_lines(text: str) -> List[str]:
    """応答の中の、人への問いの行を返す。

    行末（絵文字・記号を除く）が ? か ？、または「〜ますか」「〜でしょうか」「〜ですか」で終わる行を問いとして読む。
    コードブロック・引用（>）・表（|）・見出し（#）・ボードの項番で始まる箇条書き（- #12 …）・「」で閉じる行は、
    ボードや資料や相手の発言の写しなので問いとして読まない。
    """
    found: List[str] = []
    for _, raw in iter_non_fenced_lines(str(text or "").splitlines(), allow_indent=True):
        line = raw.strip()
        if not line:
            continue
        if line[0] in (">", "|", "#") or _BOARD_ITEM_LINE_RE.match(line):
            continue
        core = _strip_trailing_symbols(line)
        if core.endswith("?") or core.endswith("？") or _QUESTION_PHRASE_RE.search(core):
            found.append(line)
    return found


def _recorded_hub_id() -> str:
    try:
        return read_hub_id()
    except (OSError, ValueError):
        return ""


def hub_question_reason(payload: Dict[str, object], turn: Dict[str, Any]) -> Optional[str]:
    """窓口のセッションが、ボードに書かずに会話の応答でだけ人に問いを出していれば、止める理由を返す。

    窓口かどうかは、このセッションが `board hub set <ID>` で記録した ID が、いまの hub.json の ID と同じかで決める。
    """
    hub_id = str(turn.get("hub") or "")
    if not hub_id or turn.get("boardWrite") is True or _recorded_hub_id() != hub_id:
        return None
    text = payload.get("last_assistant_message")
    if not isinstance(text, str) or not text.strip():
        return None
    asked = question_lines(text)
    if not asked:
        return None
    shown = "\n".join(f"- {ln[:120]}" for ln in asked[:3])
    return (
        "この応答は人への問いを含みますが、このターンでボードに書き込んでいません:\n"
        + shown
        + "\n承認・選択・あとで答えてよい問いは、ボードの TODO に載せてから止まってください。"
        "いまの会話の続きですぐ答えが返る確認（言葉の確かめ、会話に出した文面の直し）や、問いではない行だけなら、このまま停止を続行してください。"
    )


def _save_state_atomic(sfile: str, state_obj: Dict[str, Any]) -> None:
    sdir = os.path.dirname(sfile)
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    save_json_atomic(sfile, state_obj, newline=True)


def _scan_transcript(path: str, prev_offset: int, turn: Dict[str, Any]) -> int:
    """前回の続きから読み、このセッションが記録した窓口 ID と、いまのターンでボードに書いたかを turn に入れる。"""
    try:
        st = os.stat(path)
    except OSError:
        return prev_offset
    start = prev_offset if 0 <= prev_offset <= st.st_size else 0
    if start == st.st_size:
        return start
    try:
        with open(path, "rb") as f:
            f.seek(start)
            chunk = f.read()
    except OSError:
        return prev_offset
    last_nl = chunk.rfind(b"\n")
    if last_nl < 0:
        return start

    for raw_line in chunk[: last_nl + 1].splitlines():
        if not raw_line.strip():
            continue
        try:
            obj = json.loads(raw_line.decode("utf-8", errors="ignore"))
        except ValueError:
            continue
        if not isinstance(obj, dict):
            continue
        msg = obj.get("message")
        content = msg.get("content") if isinstance(msg, dict) else None
        if obj.get("type") == "user" and obj.get("isMeta") is not True:
            # ツールの結果ではない user 行（人や別のセッションからの発言）で、ターンが切り替わる
            if isinstance(content, str) or (
                isinstance(content, list)
                and not any(isinstance(b, dict) and b.get("type") == "tool_result" for b in content)
            ):
                turn["boardWrite"] = False
        if not isinstance(content, list):
            continue
        for blk in content:
            if not isinstance(blk, dict) or blk.get("type") != "tool_use":
                continue
            t_inp = blk.get("input") if isinstance(blk.get("input"), dict) else {}
            if blk.get("name") in _BOARD_WRITE_TOOLS and t_inp.get("action") == "write_db":
                turn["boardWrite"] = True
            elif blk.get("name") == "Bash":
                cmd = str(t_inp.get("command") or "")
                m_hub = _HUB_SET_RE.search(cmd)
                if m_hub:
                    turn["hub"] = m_hub.group(1)
                if _BOARD_APPLY_RE.search(cmd):
                    turn["boardWrite"] = True
    return start + last_nl + 1


def evaluate_stop(payload: Dict[str, object]) -> Optional[str]:
    """止める理由を返す（窓口が会話でだけ人に問いを出した）。無ければ None。"""
    if not os.path.isfile(config_paths()[0]):
        return None
    if payload.get("stop_hook_active") is True:
        return None

    sess_id = str(payload.get("session_id") or "")
    transcript_path = str(payload.get("transcript_path") or "")
    main_tp = os.path.abspath(os.path.expanduser(transcript_path)) if transcript_path else ""
    has_transcript = bool(main_tp) and os.path.isfile(main_tp)
    sfile, lock_path = _session_files(sess_id)
    sdir = os.path.dirname(sfile)
    keep_prefix = os.path.splitext(os.path.basename(sfile))[0]

    if not has_transcript and not os.path.isfile(sfile):
        return None

    with _session_lock(lock_path):
        _purge_old_sessions(sdir, time.time(), keep_prefix=keep_prefix)
        data: Dict[str, Any] = {}
        if os.path.isfile(sfile):
            try:
                with open(sfile, encoding="utf-8") as f:
                    loaded = json.load(f)
                if isinstance(loaded, dict):
                    data = loaded
            except Exception:
                data = {}

        raw_offsets = data.get("offsets") if isinstance(data.get("offsets"), dict) else {}
        old_off = raw_offsets.get(main_tp)
        old_off = old_off if isinstance(old_off, int) and not isinstance(old_off, bool) else 0
        turn: Dict[str, Any] = {
            "hub": str(data.get("hub") or ""),
            "boardWrite": data.get("turnBoardWrite") is True,
        }
        if has_transcript:
            new_off = _scan_transcript(main_tp, old_off, turn)
            if new_off != old_off:
                _save_state_atomic(
                    sfile,
                    {"offsets": {main_tp: new_off}, "hub": turn["hub"], "turnBoardWrite": turn["boardWrite"]},
                )
        return hub_question_reason(payload, turn)



def main() -> int:
    try:
        raw = sys.stdin.read()
        if not raw.strip():
            return 0
        payload = json.loads(raw)
        if not isinstance(payload, dict):
            return 0
        reason = evaluate_stop(payload)
        if reason:
            print(json.dumps({"decision": "block", "reason": reason}, ensure_ascii=False))
    except Exception:
        return 0
    return 0
