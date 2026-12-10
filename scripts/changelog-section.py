#!/usr/bin/env python3
"""CHANGELOG.md から 1 つのバージョンの節の本文を抜き出して標準出力に出す。

    python3 scripts/changelog-section.py X.Y.Z [CHANGELOG.md]

`## [X.Y.Z]` の見出し（そのあとは行末か空白）の次の行から、次の `## ` 見出しの前までを出す。見出しは CommonMark の
ATX 見出しに合わせ、3 文字までの字下げと、`##` のあとの空白・タブ・行末を認める（`###` は節の中の見出し）。
コードフェンスの中の行は見出しとみなさない。フェンスは CommonMark に合わせ、開きの文字（` か ~）と長さ（3 以上）を覚え、
同じ文字で同じ長さ以上が並び、後ろが空白だけの行で閉じる（字下げは 3 文字まで）。前後の空行は除く。
見出しが無いとき、本文が空のとき、節の中のフェンスが閉じていないときは、理由を標準エラーに出して 1 で終わる。
リリースの workflow（.github/workflows/release.yml）が Release の本文に使い、scripts/plugin.test.sh が PR の時点で同じ抜き出しを確かめる。
"""
import re
import sys

FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")
H2 = re.compile(r"^ {0,3}##(?:[ \t]+(.*?))?[ \t]*$")


def section(text, version):
    head = f"[{version}]"
    fence = None  # 開いているフェンスの (文字, 長さ)
    found = False
    body = []
    # str.splitlines() は U+2028 や改ページでも行を分けるので、Markdown の行の終わり（\n・\r\n・\r）だけで分ける
    for line in re.split(r"\r\n|\r|\n", text):
        m = FENCE.match(line)
        if fence:
            if m and m.group(1)[0] == fence[0] and len(m.group(1)) >= fence[1] and not m.group(2).strip(" \t"):
                fence = None
        elif m and not (m.group(1)[0] == "`" and "`" in m.group(2)):
            fence = (m.group(1)[0], len(m.group(1)))
        elif H2.match(line):
            if found:
                break
            title = H2.match(line).group(1) or ""
            found = title == head or (title.startswith(head) and title[len(head)].isspace())
            continue
        if found:
            body.append(line)
    if not found:
        return None
    if fence:
        raise ValueError("節の中のコードフェンスが閉じていない")
    return "\n".join(body).strip("\n")


def main(argv):
    if len(argv) not in (2, 3):
        print("usage: changelog-section.py X.Y.Z [CHANGELOG.md]", file=sys.stderr)
        return 2
    path = argv[2] if len(argv) == 3 else "CHANGELOG.md"
    with open(path, encoding="utf-8") as f:
        text = f.read()
    try:
        body = section(text, argv[1])
    except ValueError as e:
        print(f"{path} の ## [{argv[1]}]: {e}", file=sys.stderr)
        return 1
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
