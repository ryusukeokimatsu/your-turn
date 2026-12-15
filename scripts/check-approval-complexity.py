#!/usr/bin/env python3
"""承認まわり（approval.py・stop_gate.py）の行数と拒否理由の数が上限以下か検査する。"""
import os
import re
import sys

MAX_APPROVAL_LINES = 2899
MAX_STOP_GATE_LINES = 698
MAX_REJECTION_REASONS = 102

REJECTION_RE = re.compile(
    r'sys\.exit\((?!\s*(?:0|1|main\b|\)))'
    r'|^\s*return\s+f?["\'][^\n]*[\u3040-\u30ff\u4e00-\u9fff]'
    r'|blocked\.append\('
    r'|_emit_decision\(\s*["\']deny["\']',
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

    reasons = len(REJECTION_RE.findall(app_src)) + len(REJECTION_RE.findall(sg_src))
    checks = [
        ("scripts/yt/approval.py の行数", len(app_src.splitlines()), MAX_APPROVAL_LINES),
        ("scripts/yt/stop_gate.py の行数", len(sg_src.splitlines()), MAX_STOP_GATE_LINES),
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
