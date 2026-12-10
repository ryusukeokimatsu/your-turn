#!/usr/bin/env python3
"""CHANGELOG.md から 1 つのバージョンの節の本文を抜き出して標準出力に出す。

    python3 scripts/changelog-section.py X.Y.Z [CHANGELOG.md]

`## [X.Y.Z]` の見出し（そのあとは行末か空白）の次の行から、次の `## ` 見出しの前までを出す。見出しは CommonMark の
ATX 見出しに合わせ、3 文字までの字下げと、`##` のあとの空白・タブ・行末を認める（`###` は節の中の見出し）。
前後の空行は除く。
CHANGELOG.md にはコードフェンスを書かない決まりにしている。フェンスの中の見出しの例を本物の節と取り違えないよう、
フェンスを解釈する代わりに、``` か ~~~ を含む行が 1 つでもあれば（字下げ・リスト・引用の中、行の途中も）失敗する。
HTML コメント（<!-- -->）は表示されないので、インラインコード（`...`）の外にある閉じたコメントを除いてから見出しと本文を
判定する（コメントの中の見出しは節にならず、コメントだけの本文は空とみなす）。閉じていない <!-- があれば失敗する。
扱わない形（既知の限界）: Setext 見出し（=== や --- の下線）、リストの中で字下げした ## 見出し、2 つ以上のバッククォートで
囲んだインラインコード、コメント以外の HTML ブロック。CHANGELOG ではこれらを使わない（版の節は行頭の `## [X.Y.Z]` で書く）。
フェンスの行があるとき、見出しが無いとき、本文が空のときは、理由を標準エラーに出して 1 で終わる。
リリースの workflow（.github/workflows/release.yml）が Release の本文に使い、scripts/plugin.test.sh が PR の時点で同じ抜き出しを確かめる。
"""
import re
import sys

FENCE = re.compile(r"```|~~~")
# インラインコードはそのまま残し、その外の HTML コメントだけを拾う
CODE_OR_COMMENT = re.compile(r"(`[^`\n]*`)|<!--.*?-->", re.S)
CODE_OR_OPEN = re.compile(r"(`[^`\n]*`)|<!--")
H2 = re.compile(r"^ {0,3}##(?:[ \t]+(.*?))?[ \t]*$")


def lines_of(text):
    # str.splitlines() は U+2028 や改ページでも行を分けるので、Markdown の行の終わり（\n・\r\n・\r）だけで分ける
    return re.split(r"\r\n|\r|\n", text)


def fence_lines(text):
    return [i for i, line in enumerate(lines_of(text), 1) if FENCE.search(line)]


def strip_comments(text):
    """インラインコードの外の閉じた HTML コメントを除く。閉じていない <!-- が残れば ValueError。"""
    text = CODE_OR_COMMENT.sub(lambda m: m.group(1) or "", text)
    if any(not m.group(1) for m in CODE_OR_OPEN.finditer(text)):
        raise ValueError("閉じていない HTML コメント（<!--）がある")
    return text


def section(text, version):
    head = f"[{version}]"
    found = False
    body = []
    for line in lines_of(text):
        m = H2.match(line)
        if m:
            if found:
                break
            title = m.group(1) or ""
            found = title == head or (title.startswith(head) and title[len(head)].isspace())
            continue
        if found:
            body.append(line)
    if not found:
        return None
    return "\n".join(body).strip("\n")


def main(argv):
    if len(argv) not in (2, 3):
        print("usage: changelog-section.py X.Y.Z [CHANGELOG.md]", file=sys.stderr)
        return 2
    path = argv[2] if len(argv) == 3 else "CHANGELOG.md"
    with open(path, encoding="utf-8") as f:
        text = f.read()
    fences = fence_lines(text)
    if fences:
        where = "・".join(str(n) for n in fences[:5])
        print(f"{path} の {where} 行目にコードフェンスがある（CHANGELOG にはコードフェンスを書かない）", file=sys.stderr)
        return 1
    try:
        text = strip_comments(text)
    except ValueError as e:
        print(f"{path}: {e}", file=sys.stderr)
        return 1
    body = section(text, argv[1])
    if body is None:
        print(f"{path} に ## [{argv[1]}] の見出しが無い", file=sys.stderr)
        return 1
    if not body.strip():
        print(f"{path} の ## [{argv[1]}] の節の本文が空", file=sys.stderr)
        return 1
    print(body)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
