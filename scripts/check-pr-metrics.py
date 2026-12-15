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

承認まわりの複雑さ上限（scripts/check-approval-complexity.py）を変える PR は、本文に「上限の変更」（Cap change）の見出しか
「上限の変更: 」の行で、なぜ変えるかを書く。上げてよいのは、docs/threat-model.md の「防ぐもの」の穴を塞ぐときだけで、
塞ぐ穴と増えた文字数を書く（下げるだけなら、そう 1 行書けばよい）。
変えたファイルの一覧は、移動の元と先の両方と、引用符を付けないパスで渡す（git -c core.quotepath=false diff --no-renames -z）。
"""
import argparse
import re
import sys
from typing import List

SECTION_RE = re.compile(r"^##[ \t]+(?:計測値|(?i:metrics))[^\n]*$", re.M)
HEADING_RE = re.compile(r"^(#{1,6})[ \t]+", re.M)
CHECKED_RE = re.compile(r"^ {0,3}[-*][ \t]+\[[xX]\][ \t]+(?P<label>[^\n]*)$", re.M)
CHECKBOX_LINE_RE = re.compile(r"^[ \t]*[-*][ \t]+\[[ xX]\][^\n]*$", re.M)
# 選択肢は、ラベルの頭の語で見分ける（説明の括弧の中の語に引きずられないように）
MEASURED_RE = re.compile(r"^[ \t]*(?:実測値|(?i:measured numbers))")
UNMEASURED_RE = re.compile(r"^[ \t]*(?:未計測の提案|(?i:unmeasured proposal))")
NOT_APPLICABLE_RE = re.compile(r"^[ \t]*(?:該当しない|(?i:N/A\b))")
UNMEASURED_TEXT_RE = re.compile(r"未計測の提案|(?i:unmeasured proposal)")
HOW_LABEL = r"(?:測り方|(?i:how to measure))"
HOW_HEADING_RE = re.compile(r"^(#{1,6})[ \t]+[^\n]*" + HOW_LABEL + r"[^\n]*$", re.M)
# 「測り方:」の行か、太字の「**測り方**」だけの行（「測り方はまだ決めていない」は数えない）
HOW_LINE_RE = re.compile(
    r"^(?P<indent>[ \t]*)(?P<bullet>(?:[-*+]|\d+[.)])[ \t]+)?(?:[*_]{0,2}" + HOW_LABEL + r"[*_]{0,2}[ \t]*[:：][*_]{0,2}[ \t]*(?P<rest>[^\n]*)"
    r"|[*_]{2}" + HOW_LABEL + r"[*_]{2}[ \t]*)$",
    re.M,
)
LIST_ITEM_RE = re.compile(r"^(?P<indent>[ \t]*)(?:[-*+]|\d+[.)])[ \t]+")
INDENT_CODE_RE = re.compile(r"^(?: {4,}|\t)")
# 囲みのコードブロック（``` か ~~~）。記入例の中の [x] や「測り方:」を、本文の選択や記述として数えない
FENCE_RE = re.compile(r"^[ \t]{0,3}(?P<fence>`{3,}|~{3,})[^\n]*\n.*?(?:^[ \t]{0,3}(?P=fence)[`~]*[ \t]*$|\Z)", re.M | re.S)
EMPTY_ITEM_RE = re.compile(r"^[ \t]*(?:[-*+]|\d+[.)])?[ \t]*$")


def _indent_width(ws: str) -> int:
    width = 0
    for ch in ws:
        width += 4 - (width % 4) if ch == "\t" else 1
    return width


def _strip_indented_code_blocks(body: str) -> str:
    """空行または文書先頭に続く 4 空白/タブ字下げのコードブロックを除く。"""
    out = []
    in_code = False
    prev_blank = True
    for line in body.split("\n"):
        is_blank = not line.strip()
        is_indented = bool(INDENT_CODE_RE.match(line)) and not is_blank
        if in_code:
            if is_blank or is_indented:
                if is_blank:
                    out.append("")
                continue
            in_code = False
        if prev_blank and is_indented:
            in_code = True
            continue
        out.append(line)
        prev_blank = is_blank
    return "\n".join(out)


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
    s = re.sub(r"<!--.*?-->", "", s, flags=re.S)
    return any(line.strip() and not HEADING_RE.match(line) and not EMPTY_ITEM_RE.match(line) for line in s.split("\n"))


def has_how_to_measure(text: str) -> bool:
    """「測り方」の見出しの下か、「測り方:」の行（同じ行か、続く空でない行）に中身があるか。"""
    for h in HOW_HEADING_RE.finditer(text):
        if _has_text(_section(text, h.end(), len(h.group(1)))):
            return True
    for m in HOW_LINE_RE.finditer(text):
        if HEADING_RE.match(text, m.start()):
            continue
        rest = (m.group("rest") or "").strip().strip("*_").strip()
        if _has_text(rest):
            return True
        following = []
        base_indent = _indent_width(m.group("indent")) if m.group("bullet") else None
        # すぐ次の行から、空行・見出し・同階層以上の別箇条書きまでを読む
        for line in text[m.end():].split("\n")[1:]:
            if not line.strip() or HEADING_RE.match(line):
                break
            if base_indent is not None:
                lm = LIST_ITEM_RE.match(line)
                if lm and _indent_width(lm.group("indent")) <= base_indent:
                    break
            following.append(line)
        if _has_text("\n".join(following)):
            return True
    return False


def check(body: str, paths: List[str]) -> List[str]:
    procedures = touches_procedures(paths)
    if not procedures:
        return []
    body = _strip_indented_code_blocks(FENCE_RE.sub("", body))
    shown = ", ".join(procedures[:5]) + (" ほか" if len(procedures) > 5 else "")
    labels = checked_labels(body)
    measured = any(MEASURED_RE.search(label) for label in labels)
    unmeasured = any(UNMEASURED_RE.search(label) for label in labels)
    not_applicable = any(NOT_APPLICABLE_RE.search(label) for label in labels)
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
        if not UNMEASURED_TEXT_RE.search(text):
            problems.append("「未計測の提案である」に印があるのに、本文（チェックボックスの外）に「未計測の提案」（Unmeasured proposal）と書いていない")
        if not has_how_to_measure(text):
            problems.append("「未計測の提案である」に印があるのに、測り方が無い。「測り方」（How to measure）の見出しか「測り方: 」の行で、導入後に何をどう数えれば効果を判定できるかを書く")
    return problems


CAP_FILE = "scripts/check-approval-complexity.py"
CAP_LABEL = r"(?:上限の変更|(?i:cap change))"
CAP_HEADING_RE = re.compile(r"^(#{1,6})[ \t]+[^\n]*" + CAP_LABEL + r"[^\n]*$", re.M)
CAP_LINE_RE = re.compile(r"^[ \t]*(?:[-*+][ \t]+)?[*_]{0,2}" + CAP_LABEL + r"[*_]{0,2}[ \t]*[:：][*_]{0,2}[ \t]*[^\s*_]", re.M)


def check_cap(body: str, paths: List[str]) -> List[str]:
    if CAP_FILE not in paths:
        return []
    body = _strip_indented_code_blocks(FENCE_RE.sub("", body))
    if CAP_LINE_RE.search(body) or any(_has_text(_section(body, h.end(), len(h.group(1)))) for h in CAP_HEADING_RE.finditer(body)):
        return []
    return [f"{CAP_FILE} の上限を変える PR は、本文に「上限の変更」の見出しか「上限の変更: 」の行で理由を書く。"
            "上げてよいのは docs/threat-model.md の「防ぐもの」の穴を塞ぐときだけで、塞ぐ穴と増えた文字数を書く"]


def read_paths(path: str) -> List[str]:
    with open(path, encoding="utf-8") as f:
        raw = f.read()
    # NUL があれば NUL だけで区切る（改行を含むパスを割らない）。無ければ改行で区切る。
    parts = raw.split("\0") if "\0" in raw else raw.split("\n")
    return [p for p in (x.strip("\n") if "\0" in raw else x.strip() for x in parts) if p]


def main(argv: List[str]) -> int:
    ap = argparse.ArgumentParser(prog="check-pr-metrics.py")
    ap.add_argument("--body-file", required=True)
    ap.add_argument("--changed-files", required=True)
    args = ap.parse_args(argv)
    with open(args.body_file, encoding="utf-8") as f:
        # HTML コメントは PR を読む人に見えないので、除いてから判定する
        body = re.sub(r"<!--.*?-->", "", f.read().replace("\r\n", "\n"), flags=re.S)
    paths = read_paths(args.changed_files)
    problems = check(body, paths) + check_cap(body, paths)
    if problems:
        for p in problems:
            print(f"::error::{p}")
        return 1
    print("ok: 計測欄の検査を通過（skills/ の手順の変更: %d 件）" % len(touches_procedures(paths)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
