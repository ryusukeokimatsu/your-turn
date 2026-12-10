#!/usr/bin/env python3
"""CHANGELOG.md から 1 つのバージョンの節の本文を抜き出して標準出力に出す。

    python3 scripts/changelog-section.py X.Y.Z [CHANGELOG.md]

`## [X.Y.Z]` で始まる見出し（そのあとは行末か空白）の次の行から、次の `## ` 見出しの前までを出す。
コードフェンス（``` と ~~~）の中の行は見出しとみなさない。前後の空行は除く。
見出しが無いとき、本文が空のときは、理由を標準エラーに出して 1 で終わる。
リリースの workflow（.github/workflows/release.yml）が Release の本文に使い、scripts/plugin.test.sh が PR の時点で同じ抜き出しを確かめる。
"""
import sys


def section(text, version):
    head = f"## [{version}]"
    fence = False
    found = False
    body = []
    for line in text.splitlines():
        if line.startswith(("```", "~~~")):
            fence = not fence
        elif not fence and line.startswith("## "):
            if found:
                break
            found = line == head or line.startswith(head + " ")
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
        body = section(f.read(), argv[1])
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
