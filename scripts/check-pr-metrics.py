#!/usr/bin/env python3
"""skills/ の手順を変える PR で、PR 本文の計測欄が「該当しない」になっていないかを確かめる。

使い方:
  check-pr-metrics.py --body-file <PR 本文> --changed-files <変えたファイルの一覧（NUL か改行で区切る）>

skills/ の下の .md（SKILL.md、playbooks、references など）を変える PR は、エージェントの判断を変える。
その PR では、.github/pull_request_template.md の計測欄で次のどちらかに印を付け、「該当しない」には付けない。
  - 実測値を本文に添えた（Measured numbers attached）
  - 未計測の提案である（Unmeasured proposal）。本文（チェックボックスの外）に「未計測の提案」（Unmeasured proposal）と、
    「測り方」（How to measure）の見出しか行で、導入後に何をどう数えるかを書く
守っていなければ、終了コード 1 で止める。skills/ の .md を変えない PR は見ない（終了コード 0）。
変えたファイルの一覧は、移動の元と先の両方と、引用符を付けないパスで渡す（git -c core.quotepath=false diff --no-renames -z）。
"""
import argparse
import re
import sys
from typing import List

SECTION_RE = re.compile(r"^##[ \t]+(?:計測値|(?i:metrics))[^\n]*$", re.M)
HEADING_RE = re.compile(r"^(#{1,6})[ \t]+", re.M)
CHECKED_RE = re.compile(r"^[ \t]*[-*][ \t]+\[[xX]\][ \t]+(?P<label>[^\n]*)$", re.M)
CHECKBOX_LINE_RE = re.compile(r"^[ \t]*[-*][ \t]+\[[ xX]\][^\n]*$", re.M)
MEASURED_RE = re.compile(r"実測値|(?i:measured numbers)")
UNMEASURED_RE = re.compile(r"未計測の提案|(?i:unmeasured proposal)")
NOT_APPLICABLE_RE = re.compile(r"該当しない|(?i:\bN/A\b)")
HOW_LABEL = r"(?:測り方|(?i:how to measure))"
HOW_HEADING_RE = re.compile(r"^(#{1,6})[ \t]+[^\n]*" + HOW_LABEL + r"[^\n]*$", re.M)
HOW_LINE_RE = re.compile(r"^[ \t]*(?:[-*][ \t]+)?[*_]{0,2}" + HOW_LABEL + r"[*_]{0,2}[ \t]*[:：]?[*_]{0,2}[ \t]*(?P<rest>[^\n]*)$", re.M)


def touches_procedures(paths: List[str]) -> List[str]:
    return [p for p in paths if p.startswith("skills/") and p.endswith(".md")]


def _section(body: str, start: int, level: int) -> str:
    """start から、level 以上（# の数が level 以下）の次の見出しの手前までを返す。"""
    for h in HEADING_RE.finditer(body, start):
        if len(h.group(1)) <= level:
            return body[start:h.start()]
    return body[start:]


def checked_labels(body: str) -> List[str]:
    m = SECTION_RE.search(body)
    if not m:
        return []
    section = _section(body, m.end(), 2)
    return [c.group("label") for c in CHECKED_RE.finditer(section)]


def _has_text(s: str) -> bool:
    return any(line.strip() and not HEADING_RE.match(line) for line in s.split("\n"))


def has_how_to_measure(text: str) -> bool:
    """「測り方」の見出しの下か、「測り方:」の行（同じ行か、続く空でない行）に中身があるか。"""
    for h in HOW_HEADING_RE.finditer(text):
        if _has_text(_section(text, h.end(), len(h.group(1)))):
            return True
    for m in HOW_LINE_RE.finditer(text):
        if HEADING_RE.match(text, m.start()):
            continue
        rest = m.group("rest").strip().strip("*_").strip()
        if rest:
            return True
        following = []
        for line in text[m.end():].lstrip("\n").split("\n"):
            if not line.strip() or HEADING_RE.match(line):
                break
            following.append(line)
        if _has_text("\n".join(following)):
            return True
    return False


def check(body: str, paths: List[str]) -> List[str]:
    procedures = touches_procedures(paths)
    if not procedures:
        return []
    shown = ", ".join(procedures[:5]) + (" ほか" if len(procedures) > 5 else "")
    labels = checked_labels(body)
    measured = any(MEASURED_RE.search(label) for label in labels)
    unmeasured = any(UNMEASURED_RE.search(label) for label in labels)
    not_applicable = any(NOT_APPLICABLE_RE.search(label) and not (MEASURED_RE.search(label) or UNMEASURED_RE.search(label)) for label in labels)
    if not labels:
        return [f"skills/ の手順（{shown}）を変える PR なのに、PR 本文の「計測値」欄に印が無い。「実測値を本文に添えた」か「未計測の提案である」に印を付ける"]
    if not_applicable or not (measured or unmeasured):
        return [
            f"skills/ の手順（{shown}）を変える PR は、計測欄の「該当しない」に印を付けられない（手順の変更はエージェントの判断を変えるので、効果を測る対象になる）。"
            "実測値を添えるか、「未計測の提案である」に印を付けて本文に「未計測の提案」と測り方を書く"
        ]
    if measured and unmeasured:
        return ["計測欄の「実測値を本文に添えた」と「未計測の提案である」の両方に印がある。どちらか 1 つにする"]
    problems = []
    if unmeasured:
        text = CHECKBOX_LINE_RE.sub("", body)
        if not UNMEASURED_RE.search(text):
            problems.append("「未計測の提案である」に印があるのに、本文（チェックボックスの外）に「未計測の提案」（Unmeasured proposal）と書いていない")
        if not has_how_to_measure(text):
            problems.append("「未計測の提案である」に印があるのに、測り方が無い。「測り方」（How to measure）の見出しか「測り方: 」の行で、導入後に何をどう数えれば効果を判定できるかを書く")
    return problems


def read_paths(path: str) -> List[str]:
    with open(path, encoding="utf-8") as f:
        raw = f.read()
    return [p.strip() for p in re.split(r"[\0\n]", raw) if p.strip()]


def main(argv: List[str]) -> int:
    ap = argparse.ArgumentParser(prog="check-pr-metrics.py")
    ap.add_argument("--body-file", required=True)
    ap.add_argument("--changed-files", required=True)
    args = ap.parse_args(argv)
    with open(args.body_file, encoding="utf-8") as f:
        body = f.read().replace("\r\n", "\n")
    paths = read_paths(args.changed_files)
    problems = check(body, paths)
    if problems:
        for p in problems:
            print(f"::error::{p}")
        return 1
    print("ok: 計測欄の検査を通過（skills/ の手順の変更: %d 件）" % len(touches_procedures(paths)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
