"""CommonMark 準拠のコードフェンス判定を提供する共通ヘルパ。"""
import re
from typing import Iterable, Iterator, Optional, Tuple

_FENCE_OPEN_TOP_RE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")
_FENCE_OPEN_INDENT_RE = re.compile(r"^[ \t]*(`{3,}|~{3,})(.*)$")


class FenceTracker:
    """CommonMark 4.5 準拠のコードフェンス状態機械。

    - 開きフェンスと同じ文字種（` または ~）かつ同じ長さ以上の閉じ行でのみ閉じる。
    - バッククォート（`）フェンスの info string に ` を含む行（例: ```inline```）はフェンス開始とみなさない。
    """

    def __init__(self, *, allow_indent: bool = False) -> None:
        self._open_re = _FENCE_OPEN_INDENT_RE if allow_indent else _FENCE_OPEN_TOP_RE
        self._indent_pat = r"^[ \t]*" if allow_indent else r"^ {0,3}"
        self._char: Optional[str] = None
        self._len: int = 0

    @property
    def in_fence(self) -> bool:
        return self._char is not None

    def feed(self, line: str) -> bool:
        """1 行を処理し、フェンス行またはフェンス内であれば True を返す。"""
        s = line.rstrip("\r\n")
        if self._char is not None:
            close_re = re.compile(
                self._indent_pat + re.escape(self._char) + "{" + str(self._len) + r",}[ \t]*$"
            )
            if close_re.match(s):
                self._char = None
                self._len = 0
            return True
        m = self._open_re.match(s)
        if m:
            tok, info = m.group(1), m.group(2)
            # CommonMark 4.5: backtick fence の info string には ` を含められない
            if tok[0] == "`" and "`" in info:
                return False
            self._char = tok[0]
            self._len = len(tok)
            return True
        return False


def iter_non_fenced_lines(
    lines: Iterable[str], *, allow_indent: bool = False
) -> Iterator[Tuple[int, str]]:
    """コードフェンス外の各行を (行番号, 行文字列) で順に返す。"""
    tracker = FenceTracker(allow_indent=allow_indent)
    for idx, line in enumerate(lines):
        if tracker.feed(line):
            continue
        yield idx, line

