#!/usr/bin/env python3
"""skills/ の手順を変える PR で、PR 本文の計測欄が「該当しない」になっていないかを確かめる。

使い方:
  check-pr-metrics.py --body-file <PR 本文> --changed-files <変えたファイルの一覧（1 行 1 件）>

skills/ の下の .md（SKILL.md、playbooks、references など）を変える PR は、エージェントの判断を変える。
その PR では、.github/pull_request_template.md の計測欄で次のどちらかに印を付ける。
  - 実測値を本文に添えた
  - 未計測の提案である（本文に「未計測の提案」と、「測り方」の見出しか行で測り方を書く）
「該当しない」だけに印がある、または計測欄に印が無いときは、終了コード 1 で止める。
skills/ の .md を変えない PR は見ない（終了コード 0）。
"""
import argparse
import re
import sys
from typing import List

SECTION_RE = re.compile(r"^##[ \t]+計測値[^\n]*$", re.M)
NEXT_SECTION_RE = re.compile(r"^##[ \t]+", re.M)
CHECKED_RE = re.compile(r"^[ \t]*[-*][ \t]+\[[xX]\][ \t]+(?P<label>[^\n]*)$", re.M)
MEASURED = "実測値"
UNMEASURED = "未計測の提案"
NOT_APPLICABLE = "該当しない"
# 「測り方」の見出しか、「測り方:」の行に中身があること（チェックボックスの説明文の「測り方があれば添える」は数えない）
HOW_TO_MEASURE_RE = re.compile(
    r"^[ \t]*(?:#{1,6}[ \t]+[^\n]*(?:測り方|[Hh]ow to measure)[^\n]*\n+[ \t]*\S"
    r"|(?:[-*][ \t]+)?[*_]{0,2}(?:測り方|[Hh]ow to measure)[*_]{0,2}[ \t]*[:：][ \t]*\S)",
    re.M,
)


def touches_procedures(paths: List[str]) -> List[str]:
    return [p for p in paths if p.startswith("skills/") and p.endswith(".md")]


def checked_labels(body: str) -> List[str]:
    m = SECTION_RE.search(body)
    if not m:
        return []
    rest = body[m.end():]
    n = NEXT_SECTION_RE.search(rest)
    section = rest[: n.start()] if n else rest
    return [c.group("label") for c in CHECKED_RE.finditer(section)]


def body_without_checkboxes(body: str) -> str:
    return re.sub(r"^[ \t]*[-*][ \t]+\[[ xX]\][^\n]*$", "", body, flags=re.M)


def check(body: str, paths: List[str]) -> List[str]:
    procedures = touches_procedures(paths)
    if not procedures:
        return []
    shown = ", ".join(procedures[:5]) + (" ほか" if len(procedures) > 5 else "")
    labels = checked_labels(body)
    measured = any(MEASURED in label for label in labels)
    unmeasured = any(UNMEASURED in label for label in labels)
    if not labels:
        return [f"skills/ の手順（{shown}）を変える PR なのに、PR 本文の「計測値」欄に印が無い。「実測値を本文に添えた」か「未計測の提案である」に印を付ける"]
    if not (measured or unmeasured):
        return [
            f"skills/ の手順（{shown}）を変える PR は、計測欄を「該当しない」にできない（手順の変更はエージェントの判断を変えるので、効果を測る対象になる）。"
            "実測値を添えるか、「未計測の提案である」に印を付けて本文に「未計測の提案」と測り方を書く"
        ]
    problems = []
    if unmeasured and not measured:
        text = body_without_checkboxes(body)
        if UNMEASURED not in text:
            problems.append("「未計測の提案である」に印があるのに、本文（チェックボックスの外）に「未計測の提案」と書いていない")
        if not HOW_TO_MEASURE_RE.search(text):
            problems.append("「未計測の提案である」に印があるのに、測り方が無い。「測り方」の見出しか「測り方: 」の行で、導入後に何をどう数えれば効果を判定できるかを書く")
    return problems


def main(argv: List[str]) -> int:
    ap = argparse.ArgumentParser(prog="check-pr-metrics.py")
    ap.add_argument("--body-file", required=True)
    ap.add_argument("--changed-files", required=True)
    args = ap.parse_args(argv)
    with open(args.body_file, encoding="utf-8") as f:
        body = f.read().replace("\r\n", "\n")
    with open(args.changed_files, encoding="utf-8") as f:
        paths = [line.strip() for line in f if line.strip()]
    problems = check(body, paths)
    if problems:
        for p in problems:
            print(f"::error::{p}")
        return 1
    print("ok: 計測欄の検査を通過（skills/ の手順の変更: %d 件）" % len(touches_procedures(paths)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
