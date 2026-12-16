#!/usr/bin/env python3
"""承認まわり（approval.py・stop_gate.py・下書きの読み方の drafts.py）の文字数と拒否・確認の理由の数が上限以下か検査する。

上限は、縮めたら今のサイズまで下げる。上げてよいのは docs/threat-model.md の「防ぐもの」の穴を塞ぐときだけで、
PR 本文の「上限の変更」に塞ぐ穴と増えた文字数を書く（scripts/check-pr-metrics.py が検査する）。"""
import os
import re
import sys

MAX_APPROVAL_CHARS = 37425
MAX_STOP_GATE_CHARS = 43701
MAX_DRAFTS_CHARS = 3417
MAX_REJECTION_REASONS = 44

# 拒否・確認の理由 1 つを 1 件と数える: sys.exit("…")・_fail("…")・日本語の理由を返す return・("deny"|"ask", …) を返す return・
# blocked / last_reason への理由の代入・deny / ask の出力。
REJECTION_RE = re.compile(
    r'sys\.exit\((?!\s*(?:0|1|main\b|\)))'
    r'|\b_fail\(f?["\']'
    r'|^\s*return\s+f?["\'][^\n]*[\u3040-\u30ff\u4e00-\u9fff]'
    r'|^\s*return\s+\(?["\'](?:deny|ask)["\'],'
    r'|blocked\.append\('
    r'|\bblocked\s*=\s*\(?f?["\']'
    r'|\blast_reason\s*='
    r'|_emit_decision\(\s*["\'](?:deny|ask)["\']',
    re.M,
)


def main() -> int:
    if sys.argv[1:] in (["-h"], ["--help"]):
        print("usage: check-approval-complexity.py [REPO_ROOT]")
        return 0
    root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), ".."))
    with open(os.path.join(root, "scripts/yt/approval.py"), encoding="utf-8") as f:
        app_src = f.read()
    with open(os.path.join(root, "scripts/yt/stop_gate.py"), encoding="utf-8") as f:
        sg_src = f.read()
    with open(os.path.join(root, "scripts/yt/drafts.py"), encoding="utf-8") as f:
        dr_src = f.read()

    reasons = sum(len(REJECTION_RE.findall(src)) for src in (app_src, sg_src, dr_src))
    checks = [
        ("scripts/yt/approval.py の文字数", len(app_src), MAX_APPROVAL_CHARS),
        ("scripts/yt/stop_gate.py の文字数", len(sg_src), MAX_STOP_GATE_CHARS),
        ("scripts/yt/drafts.py の文字数", len(dr_src), MAX_DRAFTS_CHARS),
        ("承認まわりの拒否理由の数", reasons, MAX_REJECTION_REASONS),
    ]
    errors = [f"NG {label}が上限を超えています（{cur} > {lim}）" for label, cur, lim in checks if cur > lim]
    if errors:
        print("\n".join(errors))
        return 1
    print("ok 承認まわりの複雑さ上限内: " + ", ".join(f"{label}={cur}/{lim}" for label, cur, lim in checks))
    return 0


if __name__ == "__main__":
    sys.exit(main())
