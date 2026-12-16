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
python3 -B - "$WORK/over" "$SCRIPT" <<'PY'
import importlib.util, os, sys
root, script = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("cac", script)
cac = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cac)
half = cac.MAX_REJECTION_REASONS // 2 + 1
with open(os.path.join(root, "scripts/yt/approval.py"), "w", encoding="utf-8") as f:
    for i in range(half):
        f.write(f'_fail(f"拒否理由 {i}")\n')
    f.write("#" * (cac.MAX_APPROVAL_CHARS + 1) + "\n")
with open(os.path.join(root, "scripts/yt/stop_gate.py"), "w", encoding="utf-8") as f:
    for i in range(half):
        f.write(f'    _emit_decision("ask", "確認理由 {i}")\n')
    f.write("#" * (cac.MAX_STOP_GATE_CHARS + 1) + "\n")
with open(os.path.join(root, "scripts/yt/drafts.py"), "w", encoding="utf-8") as f:
    f.write("#" * (cac.MAX_DRAFTS_CHARS + 1) + "\n")
PY
out2="$(python3 -B "$SCRIPT" "$WORK/over" 2>&1)"
rc2=$?
if [ "$rc2" -eq 1 ] \
  && grep -qF "scripts/yt/approval.py の文字数が上限を超えています" <<<"$out2" \
  && grep -qF "scripts/yt/stop_gate.py の文字数が上限を超えています" <<<"$out2" \
  && grep -qF "scripts/yt/drafts.py の文字数が上限を超えています" <<<"$out2" \
  && grep -qF "承認まわりの拒否理由の数が上限を超えています" <<<"$out2"; then
  ok "approval_complexity_exceeding_ceiling_fails"
else
  ng "approval_complexity_exceeding_ceiling_fails (rc=$rc2)" "$out2"
fi

exit "$FAILED"
