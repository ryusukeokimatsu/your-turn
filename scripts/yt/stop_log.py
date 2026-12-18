"""フックが止めた（deny・ask・block）理由を、共有の記録ファイルへ 1 行 1 件の JSON で残す。

置き場は環境変数 STOP_LOG_FILE（既定 ~/.local/state/stop-log/stop-log.jsonl）。ほかのツールのフックも同じ形式で
追記してよい共有の置き場で、1 行は {ts, hook, tool, decision, reason（理由の 1 行目）, session_id}。
フックの判定と出力は変えない: cli.py がフックの標準入出力を写し取り、出力を書き終えたあとにここを呼ぶ。
ここで何が起きても黙って終わり、FIFO などの通常ファイル以外には書かず待たず、3 秒で諦める。
"""
import datetime
import json
import os
import signal
import stat
from typing import Any, Dict, List

DEFAULT_PATH = "~/.local/state/stop-log/stop-log.jsonl"


class Tee:
    """読み書きした文字列を写し取りながら、元のストリームへそのまま渡す。"""

    def __init__(self, stream: Any) -> None:
        self._stream = stream
        self.seen: List[str] = []

    def read(self, *a: Any) -> str:
        s = self._stream.read(*a)
        self.seen.append(s)
        return s

    def write(self, s: str) -> int:
        n = self._stream.write(s)
        self.seen.append(s)
        return n

    def __getattr__(self, name: str) -> Any:
        return getattr(self._stream, name)


def _text(v: Any) -> str:
    return v if isinstance(v, str) else ""


def _line(hook: str, out: str, inp: str) -> str:
    try:
        o = json.loads(out)
    except ValueError:
        return ""
    if not isinstance(o, dict):
        return ""
    spec = o.get("hookSpecificOutput")
    spec = spec if isinstance(spec, dict) else {}
    decision, reason = spec.get("permissionDecision"), spec.get("permissionDecisionReason")
    if decision not in ("deny", "ask"):
        if o.get("decision") != "block":
            return ""
        decision, reason = "block", o.get("reason")
    try:
        i = json.loads(inp)
    except ValueError:
        i = {}
    i = i if isinstance(i, dict) else {}
    return json.dumps({
        "ts": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "hook": hook,
        "tool": _text(i.get("tool_name")),
        "decision": decision,
        "reason": (str(reason or "").splitlines() or [""])[0],
        "session_id": _text(i.get("session_id")),
    }, ensure_ascii=False) + "\n"


def _write(line: str) -> None:
    path = os.path.expanduser(os.environ.get("STOP_LOG_FILE") or DEFAULT_PATH)
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    # 置き場が FIFO などに差し替えられていても待たない（待つとフックが時間切れになり、出した判定が使われないおそれがある）
    fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NONBLOCK, 0o600)
    try:
        if stat.S_ISREG(os.fstat(fd).st_mode):
            os.write(fd, line.encode("utf-8"))  # O_APPEND の 1 回の write で、同時に止めた行が混ざらない
    finally:
        os.close(fd)


class _Timeout(Exception):  # Exception の子にして、割り込み（KeyboardInterrupt）は今までどおり外へ出す
    pass


def _on_alarm(*_: Any) -> None:
    raise _Timeout()


def record(hook: str, out: str, inp: str) -> None:
    """フックの出力 out が止める判定なら 1 行を追記する。例外は外へ出さない。"""
    old = None
    try:
        if hasattr(signal, "SIGALRM"):
            old = signal.signal(signal.SIGALRM, _on_alarm)
            signal.alarm(3)  # 読み直しも書き込みも含めて 3 秒で諦め、フックの時間切れより前に終わる
        line = _line(hook, out.strip(), inp)
        if line:
            _write(line)
    except Exception:  # noqa: BLE001 - 記録の失敗で判定・終了コードを変えない
        pass
    finally:
        if old is not None:
            try:
                signal.alarm(0)
                signal.signal(signal.SIGALRM, old)
            except Exception:  # noqa: BLE001
                pass


def stop_log_available(log_path: str = "") -> bool:
    """STOP_LOG_FILE が実在し読み取り可能かを返す（未作成・読取不能時は unknown 判定にするため）。"""
    path = os.path.expanduser(log_path or os.environ.get("STOP_LOG_FILE") or DEFAULT_PATH)
    if not os.path.isfile(path):
        return False
    try:
        with open(path, encoding="utf-8", errors="replace"):
            return True
    except OSError:
        return False


def summarize_stop_log(since_iso: str = "", log_path: str = "", until_iso: str = "") -> Dict[str, int]:
    """STOP_LOG_FILE（既定 ~/.local/state/stop-log/stop-log.jsonl）の期間内フック発火件数を {hook: count} で返す。"""
    path = os.path.expanduser(log_path or os.environ.get("STOP_LOG_FILE") or DEFAULT_PATH)
    counts: Dict[str, int] = {}
    if not os.path.isfile(path):
        return counts
    s_cut = (since_iso or "").strip()
    if len(s_cut) == 10 and s_cut[4:5] == "-" and s_cut[7:8] == "-":
        s_cut = s_cut + "T00:00:00Z"
    u_cut = (until_iso or "").strip()
    if len(u_cut) == 10 and u_cut[4:5] == "-" and u_cut[7:8] == "-":
        u_cut = u_cut + "T23:59:59Z"
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                if not line.strip():
                    continue
                try:
                    row = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(row, dict):
                    continue
                ts = str(row.get("ts") or "").strip()
                hk = str(row.get("hook") or "").strip()
                if not hk:
                    continue
                if s_cut and ts and ts < s_cut:
                    continue
                if u_cut and ts and ts > u_cut:
                    continue
                counts[hk] = counts.get(hk, 0) + 1
    except OSError:
        return counts
    return counts
