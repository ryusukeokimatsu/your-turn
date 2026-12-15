#!/bin/bash
#
# scripts/check-approval-complexity.py のテスト（上限以内なら通る・上限を超えたら落ちるの 2 本）。
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/check-approval-complexity.py"
REPO="$(cd "$DIR/.." && pwd)"
FAILED=0

raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT

ok() { echo "ok   $1"; }
ng() { echo "FAIL $1"; printf '%s\n' "$2" | sed 's/^/  got: /'; FAILED=1; }

# 1. 上限以内なら通る
out1="$(python3 -B "$SCRIPT" "$REPO" 2>&1)"
rc1=$?
if [ "$rc1" -eq 0 ] && grep -qF "ok 承認まわりの複雑さ上限内" <<<"$out1"; then
  ok "approval_complexity_within_ceiling_passes"
else
  ng "approval_complexity_within_ceiling_passes (rc=$rc1)" "$out1"
fi

# 2. 上限を超えたら落ちる
mkdir -p "$WORK/over/scripts/yt"
python3 -B - "$WORK/over" <<'PY'
import os, sys
root = sys.argv[1]
with open(os.path.join(root, "scripts/yt/approval.py"), "w", encoding="utf-8") as f:
    for i in range(103):
        f.write(f'sys.exit("拒否理由 {i}")\n')
    for i in range(2900 - 103):
        f.write("# line\n")
with open(os.path.join(root, "scripts/yt/stop_gate.py"), "w", encoding="utf-8") as f:
    for i in range(699):
        f.write("# line\n")
PY
out2="$(python3 -B "$SCRIPT" "$WORK/over" 2>&1)"
rc2=$?
if [ "$rc2" -eq 1 ] \
  && grep -qF "scripts/yt/approval.py の行数が上限を超えています" <<<"$out2" \
  && grep -qF "scripts/yt/stop_gate.py の行数が上限を超えています" <<<"$out2" \
  && grep -qF "承認まわりの拒否理由の数が上限を超えています" <<<"$out2"; then
  ok "approval_complexity_exceeding_ceiling_fails"
else
  ng "approval_complexity_exceeding_ceiling_fails (rc=$rc2)" "$out2"
fi

exit "$FAILED"
