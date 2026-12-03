#!/usr/bin/env python3
"""THIRD_PARTY_NOTICES.md と、取り込んだファイルの出典の記載が合っているかを確かめる。

    python3 scripts/check-third-party-notices.py [リポジトリの最上位]

THIRD_PARTY_NOTICES.md の節（`## <名前> (<出どころ>)`）ごとに、次を確かめる。

- License が許諾の緩いライセンス（ALLOWED_LICENSES）である。
- Applicable files にファイルが 1 つ以上、1 行に 1 つずつ並び、どれも存在する。
- 並んだファイルに、出典の行（`出典:` か `Source:` で始まる）があり、その行に節の名前とライセンスの名前がある。
- 節が指すライセンスの全文のファイルが存在する。

あわせて、skills/ の下で出典の行を持つファイルが、どれかの節に並んでいることを確かめる。
問題があれば 1 行ずつ出して 1 で終わる。
"""

import re
import sys
from pathlib import Path

ALLOWED_LICENSES = ("MIT", "Apache-2.0", "BSD-2-Clause", "BSD-3-Clause", "ISC")
SOURCE_LINE = re.compile(r"^\s*(出典|Source)\s*[:：]")


def parse_sections(text):
    sections = []
    for block in re.split(r"^## ", text, flags=re.M)[1:]:
        heading, _, body = block.partition("\n")
        license_match = re.search(r"^- \*\*License:\*\*\s*(.+)$", body, re.M)
        files_part = re.search(r"^- \*\*Applicable files:\*\*.*\n((?:[ \t]+- .*\n?)*)", body, re.M)
        sections.append({
            "name": heading.split()[0],
            "license": license_match.group(1).strip() if license_match else "",
            "files": re.findall(r"`([^`]+)`", files_part.group(1)) if files_part else [],
            "links": re.findall(r"\]\(([^)]+)\)", body),
        })
    return sections


def license_id(license_text):
    """License の欄の値から、ALLOWED_LICENSES の 1 つを返す。当たらなければ None。"""
    normalized = license_text.replace(" License", "").strip()
    return normalized if normalized in ALLOWED_LICENSES else None


def check(root):
    problems = []
    notices = root / "THIRD_PARTY_NOTICES.md"
    if not notices.is_file():
        return ["THIRD_PARTY_NOTICES.md が無い"]
    sections = parse_sections(notices.read_text(encoding="utf-8"))
    listed = set()
    for s in sections:
        lic = license_id(s["license"])
        if lic is None:
            problems.append(f"{s['name']}: 許諾の緩いライセンス（{', '.join(ALLOWED_LICENSES)}）でない: {s['license'] or '（License の欄が無い）'}")
        if not s["files"]:
            problems.append(f"{s['name']}: Applicable files にファイルが無い")
        for link in s["links"]:
            if not link.startswith(("http://", "https://")) and not (root / link).is_file():
                problems.append(f"{s['name']}: ライセンスの全文などのリンク先が無い: {link}")
        for f in s["files"]:
            listed.add(f)
            path = root / f
            if not path.is_file():
                problems.append(f"{f}: {s['name']} の対象に載せたファイルが無い（ディレクトリでなく、ファイルを 1 つずつ載せる）")
                continue
            lines = [l for l in path.read_text(encoding="utf-8").splitlines() if SOURCE_LINE.match(l)]
            license_word = (lic or s["license"]).split("-")[0]
            if not any(s["name"] in l and license_word in l for l in lines):
                problems.append(f"{f}: 出典の行（出典: か Source:）に、{s['name']} と {license_word} の記載が無い")
    for path in sorted((root / "skills").rglob("*")):
        if not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        rel = path.relative_to(root).as_posix()
        if rel not in listed and any(SOURCE_LINE.match(l) for l in text.splitlines()):
            problems.append(f"{rel}: 出典の行があるのに THIRD_PARTY_NOTICES.md に載っていない")
    return problems


def main():
    root = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent)
    problems = check(root)
    for p in problems:
        print(p)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
