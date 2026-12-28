"""日時・時差の解釈と、JSON の読み書きの共通関数（Python 3.9+ 互換）。"""
import datetime
import json
import os
import re
import sys
import tempfile
from typing import Any, Callable, Dict, Iterator, List, Optional, Tuple

_FRAC_SEC_RE = re.compile(r"\.(\d+)")


def parse_iso(val: Any) -> Optional[datetime.datetime]:
    """ISO 8601 の日時を、時差つきの datetime で返す（時差が無ければ UTC として読む）。読めなければ None。"""
    if not isinstance(val, str):
        return None
    s = val.strip()
    if not s:
        return None
    if s.endswith(("Z", "z")):
        s = s[:-1] + "+00:00"
    # Python 3.9/3.10 の fromisoformat は小数秒が 3 桁か 6 桁でないと読めないので、6 桁にそろえる
    s = _FRAC_SEC_RE.sub(lambda m: "." + m.group(1)[:6].ljust(6, "0"), s, count=1)
    try:
        dt = datetime.datetime.fromisoformat(s)
    except ValueError:
        return None
    return dt.replace(tzinfo=datetime.timezone.utc) if dt.tzinfo is None else dt


def parse_iso_utc(val: Any) -> Optional[datetime.datetime]:
    dt = parse_iso(val)
    if dt is None:
        return None
    try:
        return dt.astimezone(datetime.timezone.utc)
    except (ValueError, OverflowError):
        return None


def parse_iso_epoch(val: Any) -> Optional[float]:
    dt = parse_iso_utc(val)
    return dt.timestamp() if dt is not None else None


def iso_gt(a: str, b: str) -> bool:
    """a が b より後か。どちらかを日時として読めなければ、文字列として比べる。"""
    da, db = parse_iso_utc(a), parse_iso_utc(b)
    if da is not None and db is not None:
        return da > db
    return a > b


def iso_ge(a: str, b: str) -> bool:
    da, db = parse_iso_utc(a), parse_iso_utc(b)
    if da is not None and db is not None:
        return da >= db
    return a >= b


def iso_max(a: str, b: str) -> str:
    if not a:
        return b
    if not b:
        return a
    da, db = parse_iso_utc(a), parse_iso_utc(b)
    if da is not None and db is not None:
        return a if da >= db else b
    if da is not None:
        return a
    if db is not None:
        return b
    return a if a >= b else b


def parse_tz_arg(tz_raw: str) -> datetime.tzinfo:
    """--tz の値（+09:00 または Z）を読む。空なら実行環境の時差を返す。形が違えば終了する。"""
    s = (tz_raw or "").strip()
    if not s:
        return datetime.datetime.now().astimezone().tzinfo or datetime.timezone.utc
    if s in ("Z", "z"):
        return datetime.timezone.utc
    m = re.fullmatch(r"([+-])(\d{2}):(\d{2})", s)
    if not m:
        sys.exit(f"--tz は +09:00 または Z の形で書く（{tz_raw!r}）")
    hh, mm = int(m.group(2)), int(m.group(3))
    if hh > 23 or mm > 59:
        sys.exit(f"--tz の時差が範囲外です（{tz_raw!r}）")
    sign = 1 if m.group(1) == "+" else -1
    return datetime.timezone(sign * datetime.timedelta(hours=hh, minutes=mm))


def json_files(folder: str) -> List[str]:
    """フォルダ以下の .json のパスを、パスの順で返す。フォルダを読めなければ OSError を上げる。"""
    found: List[str] = []

    def _onerror(err: OSError) -> None:
        raise err

    for root, dirs, files in os.walk(folder, onerror=_onerror):
        dirs.sort()
        found.extend(os.path.join(root, fn) for fn in files if fn.endswith(".json"))
    found.sort()
    return found


def read_json_doc(path: str) -> Tuple[Optional[Dict[str, Any]], str]:
    """read_db で書き出した 1 件を (項目, "") で返す。{"data": {...}} の包みは外す。読めなければ (None, 理由)。"""
    try:
        with open(path, encoding="utf-8") as f:
            doc = json.load(f)
    except (OSError, ValueError) as e:
        return None, str(e)
    if not isinstance(doc, dict):
        return None, "JSON のルートがオブジェクトではない"
    if isinstance(doc.get("data"), dict):
        doc = doc["data"]
    return doc, ""


def iter_board_docs(
    folder: str, on_error: Optional[Callable[[str, str], None]] = None
) -> Iterator[Tuple[str, Dict[str, Any], str]]:
    """read_db で書き出したフォルダの項目を (項目の ID, 項目, パス) で、パスの順に返す。

    項目の ID はファイル名から拡張子を除いたもの。読めないファイルは on_error(パス, 理由) に渡す（省略時は飛ばす）。
    """
    try:
        paths = json_files(folder)
    except OSError as e:
        if on_error is not None:
            on_error(folder, str(e))
        return
    for path in paths:
        doc, err = read_json_doc(path)
        if doc is None:
            if on_error is not None:
                on_error(path, err)
            continue
        yield os.path.splitext(os.path.basename(path))[0], doc, path


def save_json_atomic(path: str, data: Any, *, indent: Optional[int] = None, newline: bool = False) -> None:
    """同じフォルダの一時ファイル（本人だけが読める）に書いてから置き換える。失敗したら一時ファイルを消して例外を上げる。"""
    fd, tmp = tempfile.mkstemp(prefix="." + os.path.basename(path) + ".", suffix=".tmp", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=indent)
            if newline:
                f.write("\n")
        os.replace(tmp, path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
