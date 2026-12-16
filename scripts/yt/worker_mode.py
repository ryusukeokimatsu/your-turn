"""作業のセッションの印（`yt.py approval worker-mode`）。

印を付けたセッションでは、停止ゲートの確認（ask）を deny に変え、拒否文で窓口とボードへ返すよう促す。
止める操作は変わらない（ask になる操作だけが deny になる）。印が無いセッション（窓口・対話・登録忘れ）は今どおり ask になる。
"""
import io
import json
import os
import re
import sys
from typing import Callable, List

from yt.config import state_dir

NOTE = "作業のセッションなので確認画面を出さずに止めました。止めた操作・理由・選択肢を窓口のセッションへ send_message で知らせ、ボードの TODO に載せてもらってください。"
_SID_RE = re.compile(r"^[A-Za-z0-9_-]{1,128}$")


def _path(sid: str) -> str:
    return os.path.join(state_dir(), "worker-sessions", sid)


def is_worker(sid: str) -> bool:
    return bool(_SID_RE.fullmatch(sid or "")) and os.path.isfile(_path(sid))


def wrap(run: Callable[[], int]) -> int:
    """停止ゲートを実行し、印を付けたセッションなら、出した確認（ask）を deny に変えて理由の頭に NOTE を付ける。"""
    raw = sys.stdin.read()
    try:
        sid = str(json.loads(raw).get("session_id") or "")
    except (ValueError, AttributeError):
        sid = ""
    real_in, real_out, buf = sys.stdin, sys.stdout, io.StringIO()
    sys.stdin, sys.stdout = io.StringIO(raw), buf
    try:
        rc = run()
    finally:
        sys.stdin, sys.stdout = real_in, real_out
    out = buf.getvalue()
    if out.strip() and is_worker(sid):
        try:
            o = json.loads(out)
            h = o["hookSpecificOutput"]
            if h.get("permissionDecision") == "ask":
                h["permissionDecision"], h["permissionDecisionReason"] = "deny", NOTE + str(h.get("permissionDecisionReason") or "")
                out = json.dumps(o, ensure_ascii=False) + "\n"
        except (ValueError, KeyError, TypeError):
            pass  # 読めない出力は変えない（ask のまま）
    sys.stdout.write(out)
    return rc


def main(argv: List[str]) -> int:
    if argv:
        print("usage: yt.py approval worker-mode（引数なし。$CLAUDE_CODE_SESSION_ID のセッションを作業のセッションとして登録する）", file=sys.stderr)
        return 0 if argv in (["-h"], ["--help"]) else 2
    sid = os.environ.get("CLAUDE_CODE_SESSION_ID") or os.environ.get("CLAUDE_SESSION_ID") or ""
    if not _SID_RE.fullmatch(sid):
        print("セッションの ID（$CLAUDE_CODE_SESSION_ID）を読めないため登録できません。登録しなくても、承認の要る操作は確認（ask）で止まります。", file=sys.stderr)
        return 1
    os.makedirs(os.path.dirname(_path(sid)), exist_ok=True)
    with open(_path(sid), "w", encoding="utf-8") as f:
        f.write("worker\n")
    print(f"作業のセッションとして登録しました（{sid}）。承認の無い操作は確認画面を出さずに止まり、窓口とボードへ返すよう案内されます。")
    return 0
