#!/bin/bash
#
# scripts/check-approval-complexity.py のテスト。
# 現在のリポジトリが承認まわりの複雑さ上限以内であること、および上限を超える行数・拒否理由（リテラル・変数経由・条件式分岐・exitラッパー・extendとも）を確実に止め、無関係なリスト操作では誤検知しないことを検証する。
# #189 で現行実装の行数・拒否理由が上限より減ったあとも負例テストが上限超過を検証し続けるよう、--json の現在値と上限の差分（slack + 1）を注入する。
#   bash scripts/check-approval-complexity.test.sh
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

expect_check() {
  local name="$1" want_rc="$2" want_substr="$3" target_repo="$4"
  local out rc=0
  out="$(python3 -B "$SCRIPT" "$target_repo" 2>&1)" || rc=$?
  if [ "$rc" != "$want_rc" ]; then
    ng "$name (rc=$rc, want=$want_rc)" "$out"
    return
  fi
  if [ -n "$want_substr" ] && ! grep -qF -- "$want_substr" <<<"$out"; then
    ng "$name (missing '$want_substr')" "$out"
    return
  fi
  ok "$name"
}

copy_fixture() {
  local dst="$1"
  rm -rf "$dst"
  mkdir -p "$dst/scripts/yt"
  cp "$REPO/scripts/yt/approval.py" "$dst/scripts/yt/approval.py"
  cp "$REPO/scripts/yt/stop_gate.py" "$dst/scripts/yt/stop_gate.py"
}

METRICS_JSON="$WORK/metrics.json"
python3 -B "$SCRIPT" "$REPO" --json >"$METRICS_JSON" || true

# 1. 現行リポジトリが上限内であること
expect_check "approval_complexity_current_repo_within_ceiling" 0 "ok 承認まわりの複雑さ上限内" "$REPO"

# 2. approval.py の行数が上限を 1 行超えると止まること
f_app_ln="$WORK/app-line"
copy_fixture "$f_app_ln"
python3 - "$f_app_ln/scripts/yt/approval.py" "$METRICS_JSON" <<'PY'
import json, sys
p, mp = sys.argv[1], sys.argv[2]
m = json.load(open(mp, encoding="utf-8"))["approvalPyLines"]
need = int(m["max"]) - int(m["current"]) + 1
assert need >= 1
with open(p, "a", encoding="utf-8") as f:
    for i in range(need):
        f.write(f"# extra line {i}\n")
PY
expect_check "approval_complexity_blocks_approval_py_line_growth" 1 "scripts/yt/approval.py の行数が上限を超えています" "$f_app_ln"

# 3. stop_gate.py の承認判定部の行数が（非承認判定部の行を削って総行数を上限内に保っても）上限を 1 行超えると止まること
f_sg_ln="$WORK/sg-approval-line"
copy_fixture "$f_sg_ln"
python3 - "$f_sg_ln/scripts/yt/stop_gate.py" "$SCRIPT" "$METRICS_JSON" <<'PY'
import ast, importlib.util, json, sys
p, sp, mp = sys.argv[1], sys.argv[2], sys.argv[3]
spec = importlib.util.spec_from_file_location("cac", sp)
cac = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cac)

metrics = json.load(open(mp, encoding="utf-8"))
sga = metrics["stopGateApprovalLines"]
sg = metrics["stopGatePyLines"]
need = int(sga["max"]) - int(sga["current"]) + 1
assert need >= 1

src = open(p, encoding="utf-8").read()
lines = src.splitlines()
tree = ast.parse(src)

approval_line_nums = set()
target_insert_line = None
for node in tree.body:
    if isinstance(node, ast.FunctionDef) and cac._is_stop_gate_approval_func(node):
        end_ln = getattr(node, "end_lineno", node.lineno)
        for ln_no in range(node.lineno, end_ln + 1):
            approval_line_nums.add(ln_no)
        if target_insert_line is None:
            target_insert_line = node.body[0].lineno

assert target_insert_line is not None
max_total = int(sg["max"])
must_remove = max(0, (len(lines) + need) - max_total)

removable = [
    idx for idx, text in enumerate(lines, start=1)
    if idx not in approval_line_nums and (text.strip() == "" or text.lstrip().startswith("#"))
]
drop_set = set(removable[:must_remove])
if len(drop_set) < must_remove:
    for node in tree.body:
        if len(drop_set) >= must_remove:
            break
        if isinstance(node, ast.FunctionDef) and not cac._is_stop_gate_approval_func(node):
            b0 = node.body[0].lineno
            end_ln = getattr(node, "end_lineno", node.lineno)
            if end_ln > b0:
                lines[b0 - 1] = "    return None"
                for ln_no in range(b0 + 1, end_ln + 1):
                    drop_set.add(ln_no)

out = []
for idx, text in enumerate(lines, start=1):
    if idx in drop_set:
        continue
    if idx == target_insert_line:
        for k in range(need):
            out.append(f"    # added line inside approval judgment {k}")
    out.append(text)

open(p, "w", encoding="utf-8").write("\n".join(out) + "\n")
PY
expect_check "approval_complexity_blocks_stop_gate_approval_judgment_line_growth" 1 "scripts/yt/stop_gate.py の承認判定の行数が上限を超えています" "$f_sg_ln"

# 4a. 行数を上限内に保ったまま approval.py に新しいリテラル拒否理由を上限超過分足すと止まること
f_app_rej="$WORK/app-rej-literal"
copy_fixture "$f_app_rej"
python3 - "$f_app_rej/scripts/yt/approval.py" "$METRICS_JSON" <<'PY'
import ast, json, sys
p, mp = sys.argv[1], sys.argv[2]
rej = json.load(open(mp, encoding="utf-8"))["rejectionReasonKinds"]
need = int(rej["max"]) - int(rej["current"]) + 1
assert need >= 1

src = open(p, encoding="utf-8").read()
lines = src.splitlines()
tree = ast.parse(src)
fn = next(n for n in tree.body if isinstance(n, ast.FunctionDef))
ins_ln = fn.body[0].lineno
indent = " " * fn.body[0].col_offset
stmts = "; ".join(f'sys.exit("新しい追加の拒否理由テスト_{i}")' for i in range(need))
dropped = False
out = []
for idx, ln in enumerate(lines, start=1):
    if not dropped and idx != ins_ln and (ln.strip() == "" or ln.lstrip().startswith("# ")):
        dropped = True
        continue
    if idx == ins_ln:
        out.append(f"{indent}if False: {stmts}")
    out.append(ln)
open(p, "w", encoding="utf-8").write("\n".join(out) + "\n")
PY
expect_check "approval_complexity_blocks_new_approval_rejection_reason_without_removing_existing" 1 "承認まわりの拒否の理由の種類数が上限を超えています" "$f_app_rej"

# 4b. ローカル変数経由の拒否理由も追跡して上限超過を止めること
f_app_var="$WORK/app-rej-var"
copy_fixture "$f_app_var"
python3 - "$f_app_var/scripts/yt/approval.py" "$METRICS_JSON" <<'PY'
import ast, json, sys
p, mp = sys.argv[1], sys.argv[2]
rej = json.load(open(mp, encoding="utf-8"))["rejectionReasonKinds"]
slack = int(rej["max"]) - int(rej["current"])
assert slack >= 0

src = open(p, encoding="utf-8").read()
lines = src.splitlines()
tree = ast.parse(src)
fn = next(n for n in tree.body if isinstance(n, ast.FunctionDef))
ins_ln = fn.body[0].lineno
indent = " " * fn.body[0].col_offset
pad_parts = [f'sys.exit("変数テスト埋め草理由_{i}")' for i in range(slack)]
pad_parts.append('_extra_err = "変数経由の新しい拒否理由"')
pad_parts.append("sys.exit(_extra_err)")
stmt_line = f"{indent}if False: " + "; ".join(pad_parts)

dropped = False
out = []
for idx, ln in enumerate(lines, start=1):
    if not dropped and idx != ins_ln and (ln.strip() == "" or ln.lstrip().startswith("# ")):
        dropped = True
        continue
    if idx == ins_ln:
        out.append(stmt_line)
    out.append(ln)
open(p, "w", encoding="utf-8").write("\n".join(out) + "\n")
PY
expect_check "approval_complexity_blocks_variable_wrapped_rejection_reason" 1 "承認まわりの拒否の理由の種類数が上限を超えています" "$f_app_var"

# 4c. 条件式（三項演算子 A if cond else B）で 1 箇所の sys.exit に 2 種類の拒否理由を押し込んでも両分岐を展開して上限超過を止めること
f_app_ifexp="$WORK/app-rej-ifexp"
copy_fixture "$f_app_ifexp"
python3 - "$f_app_ifexp/scripts/yt/approval.py" "$SCRIPT" "$METRICS_JSON" <<'PY'
import ast, importlib.util, json, sys
p, sp, mp = sys.argv[1], sys.argv[2], sys.argv[3]
spec = importlib.util.spec_from_file_location("cac", sp)
cac = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cac)

rej = json.load(open(mp, encoding="utf-8"))["rejectionReasonKinds"]
cur = int(rej["current"])
lim = int(rej["max"])
slack = lim - cur

src = open(p, encoding="utf-8").read()
tree = ast.parse(src)

if slack == 0:
    replaced = False
    lines = src.splitlines()
    for node in ast.walk(tree):
        if (
            isinstance(node, ast.Call)
            and cac._call_name(node) in ("sys.exit", "exit")
            and len(node.args) == 1
            and isinstance(node.args[0], ast.Constant)
            and isinstance(node.args[0].value, str)
            and node.lineno == getattr(node, "end_lineno", node.lineno)
        ):
            arg = node.args[0]
            ln_idx = node.lineno - 1
            b = lines[ln_idx].encode("utf-8")
            lines[ln_idx] = (b[: arg.col_offset] + b"0" + b[arg.end_col_offset :]).decode("utf-8")
            replaced = True
            break
    assert replaced, "failed to find single-line string sys.exit to replace"
    src = "\n".join(lines) + "\n"
    tree = ast.parse(src)
    pad_count = 0
else:
    pad_count = slack - 1

lines = src.splitlines()
fn = next(n for n in tree.body if isinstance(n, ast.FunctionDef))
ins_ln = fn.body[0].lineno
indent = " " * fn.body[0].col_offset
parts = [f'sys.exit("三項テスト埋め草理由_{i}")' for i in range(pad_count)]
parts.append('sys.exit("三項演算子の拒否理由A" if True else "三項演算子の拒否理由B")')
stmt_line = f"{indent}if False: " + "; ".join(parts)

dropped = False
out = []
for idx, ln in enumerate(lines, start=1):
    if not dropped and idx != ins_ln and (ln.strip() == "" or ln.lstrip().startswith("# ")):
        dropped = True
        continue
    if idx == ins_ln:
        out.append(stmt_line)
    out.append(ln)
open(p, "w", encoding="utf-8").write("\n".join(out) + "\n")
PY
expect_check "approval_complexity_blocks_ternary_conditional_rejection_reason" 1 "承認まわりの拒否の理由の種類数が上限を超えています" "$f_app_ifexp"

# 4d. 共通 exit ヘルパー関数（def _fail(m): sys.exit(m)）越しに拒否理由を足しても呼び出し元を数えて止めること
f_app_helper="$WORK/app-rej-helper"
copy_fixture "$f_app_helper"
python3 - "$f_app_helper/scripts/yt/approval.py" "$METRICS_JSON" <<'PY'
import ast, json, sys
p, mp = sys.argv[1], sys.argv[2]
rej = json.load(open(mp, encoding="utf-8"))["rejectionReasonKinds"]
slack = int(rej["max"]) - int(rej["current"])

src = open(p, encoding="utf-8").read()
lines = src.splitlines()
tree = ast.parse(src)
fn = next(n for n in tree.body if isinstance(n, ast.FunctionDef))
def_ln = fn.lineno
ins_ln = fn.body[0].lineno
indent = " " * fn.body[0].col_offset
calls = [f'_fail_helper("ヘルパー埋め草理由_{i}")' for i in range(slack)]
calls.append('_fail_helper("ヘルパー関数経由の新しい拒否理由")')
stmt_line = f"{indent}if False: " + "; ".join(calls)

dropped = 0
out = []
for idx, ln in enumerate(lines, start=1):
    if dropped < 2 and idx not in (def_ln, ins_ln) and (ln.strip() == "" or ln.lstrip().startswith("# ")):
        dropped += 1
        continue
    if idx == def_ln:
        out.append("def _fail_helper(msg): sys.exit(msg)")
    if idx == ins_ln:
        out.append(stmt_line)
    out.append(ln)
open(p, "w", encoding="utf-8").write("\n".join(out) + "\n")
PY
expect_check "approval_complexity_blocks_helper_wrapped_exit_reason" 1 "承認まわりの拒否の理由の種類数が上限を超えています" "$f_app_helper"

# 5a. stop_gate.py の拒否出力先（deny リストまたは直接 _emit_decision("deny", ...)）に新しい拒否理由を足すと止まること
f_sg_rej="$WORK/sg-rej-append"
copy_fixture "$f_sg_rej"
python3 - "$f_sg_rej/scripts/yt/stop_gate.py" "$SCRIPT" "$METRICS_JSON" <<'PY'
import ast, importlib.util, json, sys
p, sp, mp = sys.argv[1], sys.argv[2], sys.argv[3]
spec = importlib.util.spec_from_file_location("cac", sp)
cac = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cac)

rej = json.load(open(mp, encoding="utf-8"))["rejectionReasonKinds"]
need = int(rej["max"]) - int(rej["current"]) + 1
assert need >= 1

src = open(p, encoding="utf-8").read()
lines = src.splitlines()
tree = ast.parse(src)

# _emit_decision("deny", ...) を呼ぶ承認関数と、参照されている deny リスト変数名を探す
target_ln = None
deny_var = None
for node in tree.body:
    if isinstance(node, ast.FunctionDef) and cac._is_stop_gate_approval_func(node):
        for sub in ast.walk(node):
            if isinstance(sub, ast.Call) and cac._call_name(sub) == "_emit_decision" and len(sub.args) >= 2:
                fs = cac._templates_of(sub.args[0])
                if fs and "deny" in fs:
                    target_ln = sub.lineno
                    for inner in ast.walk(sub.args[1]):
                        if isinstance(inner, ast.Name) and inner.id != "guidance":
                            deny_var = inner.id
                            break
        if target_ln is not None:
            break

assert target_ln is not None
if deny_var:
    ops = ", ".join(f'{deny_var}.append("新しいゲート拒否理由_{i}")' for i in range(need))
else:
    ops = ", ".join(f'_emit_decision("deny", "新しいゲート拒否理由_{i}")' for i in range(need))
lines[target_ln - 1] = f"    ({ops},) if False else None; " + lines[target_ln - 1].lstrip()
open(p, "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY
expect_check "approval_complexity_blocks_new_stop_gate_rejection_reason_without_removing_existing" 1 "承認まわりの拒否の理由の種類数が上限を超えています" "$f_sg_rej"

# 5b. stop_gate.py で deny リストへ .extend(["理由A", "理由B"]) を使って複数理由を押し込んでも全要素を展開して止めること
f_sg_ext="$WORK/sg-rej-extend"
copy_fixture "$f_sg_ext"
python3 - "$f_sg_ext/scripts/yt/stop_gate.py" "$f_sg_ext/scripts/yt/approval.py" "$SCRIPT" "$METRICS_JSON" <<'PY'
import ast, importlib.util, json, sys
sg_p, app_p, sp, mp = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
spec = importlib.util.spec_from_file_location("cac", sp)
cac = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cac)

rej = json.load(open(mp, encoding="utf-8"))["rejectionReasonKinds"]
slack = int(rej["max"]) - int(rej["current"])

# extend(["A", "B"]) 追加前をちょうど (max - 1) に揃える
if slack == 0:
    app_src = open(app_p, encoding="utf-8").read()
    app_tree = ast.parse(app_src)
    app_lines = app_src.splitlines()
    for node in ast.walk(app_tree):
        if (
            isinstance(node, ast.Call)
            and cac._call_name(node) in ("sys.exit", "exit")
            and len(node.args) == 1
            and isinstance(node.args[0], ast.Constant)
            and isinstance(node.args[0].value, str)
            and node.lineno == getattr(node, "end_lineno", node.lineno)
        ):
            arg = node.args[0]
            b = app_lines[node.lineno - 1].encode("utf-8")
            app_lines[node.lineno - 1] = (b[: arg.col_offset] + b"0" + b[arg.end_col_offset :]).decode("utf-8")
            break
    open(app_p, "w", encoding="utf-8").write("\n".join(app_lines) + "\n")
    extra_items = ['"extend拒否理由A"', '"extend拒否理由B"']
else:
    extra_items = [f'"extend埋め草_{i}"' for i in range(slack - 1)] + ['"extend拒否理由A"', '"extend拒否理由B"']

sg_src = open(sg_p, encoding="utf-8").read()
sg_lines = sg_src.splitlines()
sg_tree = ast.parse(sg_src)
target_ln = None
deny_var = None
for node in sg_tree.body:
    if isinstance(node, ast.FunctionDef) and cac._is_stop_gate_approval_func(node):
        for sub in ast.walk(node):
            if isinstance(sub, ast.Call) and cac._call_name(sub) == "_emit_decision" and len(sub.args) >= 2:
                fs = cac._templates_of(sub.args[0])
                if fs and "deny" in fs:
                    target_ln = sub.lineno
                    for inner in ast.walk(sub.args[1]):
                        if isinstance(inner, ast.Name) and inner.id != "guidance":
                            deny_var = inner.id
                            break
        if target_ln is not None:
            break

assert target_ln is not None and deny_var is not None
items_code = ", ".join(extra_items)
sg_lines[target_ln - 1] = f"    {deny_var}.extend([{items_code}]) if False else None; " + sg_lines[target_ln - 1].lstrip()
open(sg_p, "w", encoding="utf-8").write("\n".join(sg_lines) + "\n")
PY
expect_check "approval_complexity_blocks_stop_gate_extend_reasons" 1 "承認まわりの拒否の理由の種類数が上限を超えています" "$f_sg_ext"

# 5c. stop_gate.py の承認関数内で拒否出力と無関係なローカルリストに .append しても誤検知しないこと
f_sg_unrel="$WORK/sg-unrelated-list"
copy_fixture "$f_sg_unrel"
python3 - "$f_sg_unrel/scripts/yt/stop_gate.py" "$SCRIPT" <<'PY'
import ast, importlib.util, sys
p, sp = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("cac", sp)
cac = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cac)

src = open(p, encoding="utf-8").read()
lines = src.splitlines()
tree = ast.parse(src)
simple_ln = None
for node in tree.body:
    if isinstance(node, ast.FunctionDef) and cac._is_stop_gate_approval_func(node):
        for stmt in node.body:
            if isinstance(stmt, (ast.Assign, ast.AnnAssign)) and stmt.lineno == getattr(stmt, "end_lineno", stmt.lineno):
                simple_ln = stmt.lineno
                break
    if simple_ln is not None:
        break
assert simple_ln is not None
lines[simple_ln - 1] = lines[simple_ln - 1] + '; _tmp_notes = []; _tmp_notes.append("拒否理由ではない内部メモ")'
open(p, "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY
expect_check "approval_complexity_ignores_unrelated_list_append_in_stop_gate" 0 "ok 承認まわりの複雑さ上限内" "$f_sg_unrel"

# 6. 行数・拒否理由が減る簡素化は通ること
f_shrunk="$WORK/shrunk"
copy_fixture "$f_shrunk"
python3 - "$f_shrunk/scripts/yt/approval.py" <<'PY'
import sys
p = sys.argv[1]
lines = [ln for ln in open(p, encoding="utf-8").read().splitlines() if not ln.lstrip().startswith("# ")]
open(p, "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY
expect_check "approval_complexity_allows_simplification_below_ceiling" 0 "ok 承認まわりの複雑さ上限内" "$f_shrunk"

exit "$FAILED"
