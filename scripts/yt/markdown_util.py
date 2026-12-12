"""CommonMark 準拠のコードフェンス・HTML コメント除去を提供する共通ヘルパ。"""
import re
from typing import Iterable, Iterator, List, Optional, Tuple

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


def _find_comment_open_outside_code_spans(line: str, start: int) -> int:
    """バッククォートのインラインコードスパンを飛ばしつつ `<!--` の開始位置を返す。無ければ -1。"""
    n = len(line)
    i = start
    while i < n:
        ch = line[i]
        if ch == "`":
            j = i
            while j < n and line[j] == "`":
                j += 1
            tick_len = j - i
            # 対応する同長の閉じバッククォート列を探す
            k = j
            closed = -1
            while k < n:
                if line[k] == "`":
                    m = k
                    while m < n and line[m] == "`":
                        m += 1
                    if m - k == tick_len:
                        closed = m
                        break
                    k = m
                else:
                    k += 1
            i = closed if closed != -1 else j
            continue
        if ch == "<" and line.startswith("<!--", i):
            return i
        i += 1
    return -1


def strip_fenced_and_html_comments(text: str, *, allow_indent: bool = True) -> str:
    """コードフェンスと HTML コメント（<!-- ... -->）を 1 パスで除去する。

    - フェンス内の `<!--` やインラインコードスパン内の `` `<!--` `` はコメント開始とみなさない。
    - HTML コメント内の ``` / ~~~ はフェンス開始とみなさない。
    - 複数行コメント除去時は開始行の前半と終了行の後半を 1 行へ連結する。
    - 文書末尾まで閉じ `-->` が無い `<!--` はコメント除去せず元の文字列を保持する。
    """
    if not text:
        return ""
    tracker = FenceTracker(allow_indent=allow_indent)
    in_comment = False
    comment_prefix = ""
    comment_raw_lines: List[str] = []
    out_lines: List[str] = []

    def _scan_inline_comments(line: str, start_pos: int) -> None:
        nonlocal in_comment, comment_prefix, comment_raw_lines
        buf: List[str] = [line[:start_pos]]
        pos = start_pos
        while True:
            c_idx = _find_comment_open_outside_code_spans(line, pos)
            if c_idx == -1:
                buf.append(line[pos:])
                out_lines.append("".join(buf))
                return
            buf.append(line[pos:c_idx])
            end_idx = line.find("-->", c_idx + 4)
            if end_idx == -1:
                in_comment = True
                comment_prefix = "".join(buf)
                comment_raw_lines = [comment_prefix + line[c_idx:]]
                return
            pos = end_idx + 3

    for raw_line in text.replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        if tracker.in_fence:
            tracker.feed(raw_line)
            continue

        if in_comment:
            end_idx = raw_line.find("-->")
            if end_idx == -1:
                comment_raw_lines.append(raw_line)
                continue
            # 複数行コメントの前後を 1 行に連結する（行頭通過済みのためフェンス判定は行わない）
            merged = comment_prefix + raw_line[end_idx + 3 :]
            prefix_len = len(comment_prefix)
            in_comment = False
            comment_prefix = ""
            comment_raw_lines = []
            _scan_inline_comments(merged, prefix_len)
            continue

        if tracker.feed(raw_line):
            continue

        _scan_inline_comments(raw_line, 0)

    if in_comment and comment_raw_lines:
        out_lines.append(comment_raw_lines[0])
        tail_tracker = FenceTracker(allow_indent=allow_indent)
        for tl in comment_raw_lines[1:]:
            if not tail_tracker.feed(tl):
                out_lines.append(tl)

    return "\n".join(out_lines)
