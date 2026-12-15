#!/usr/bin/env python3
"""承認まわり（approval.py・stop_gate.py の承認判定）の行数と拒否理由の種類数が上限を超えていないか検査する。

使い方:
  python3 scripts/check-approval-complexity.py [REPO_ROOT] [--json]

上限を超える変更は、既存の検査・分岐を外す変更とセットで行い、複雑さが単調増加しないようにする。
"""
import argparse
import ast
import json
import os
import sys
from typing import Dict, List, Optional, Set, Tuple

# 現行（v3.4.2 時点）の実測値を上限とする
MAX_APPROVAL_PY_LINES = 2899
MAX_STOP_GATE_APPROVAL_LINES = 94
MAX_STOP_GATE_PY_LINES = 698
MAX_REJECTION_REASON_KINDS = 98

STOP_GATE_APPROVAL_ENTRY_FUNCS = {
    "_invocation_key",
    "_emit_decision",
    "_run",
    "_run_post",
    "main_post",
    "main_failure",
    "main",
}

APPROVAL_DECISION_CALLABLES = {
    "approval_dir",
    "check_pr_merge_method_allowed",
    "commit_reserved",
    "consume_record",
    "has_valid_config_edit_lease",
    "is_subsession_transcript",
    "pretool_lease_seconds",
    "release_reserved",
    "release_token_ids",
    "reserve_record",
    "reserve_record_with_meta",
    "revoke_records",
    "_emit_decision",
}


def _templates_of(expr: ast.AST) -> Optional[Set[str]]:
    """文字列・f-string・文字列連結・条件式（IfExp）の AST 式から正規化テンプレート集合を抽出する。"""
    if isinstance(expr, ast.Constant) and isinstance(expr.value, str):
        return {expr.value}
    if isinstance(expr, ast.JoinedStr):
        parts: List[str] = []
        for val in expr.values:
            if isinstance(val, ast.Constant) and isinstance(val.value, str):
                parts.append(val.value)
            else:
                parts.append("{}")
        return {"".join(parts)}
    if isinstance(expr, ast.BinOp) and isinstance(expr.op, ast.Add):
        left = _templates_of(expr.left)
        right = _templates_of(expr.right)
        if left is not None and right is not None:
            return {l_s + r_s for l_s in left for r_s in right}
    if isinstance(expr, ast.IfExp):
        body_t = _templates_of(expr.body)
        else_t = _templates_of(expr.orelse)
        if body_t is not None and else_t is not None:
            return body_t | else_t
    return None


def _call_name(node: ast.Call) -> str:
    func = node.func
    if isinstance(func, ast.Name):
        return func.id
    if isinstance(func, ast.Attribute):
        if isinstance(func.value, ast.Name):
            return f"{func.value.id}.{func.attr}"
        return f"*.{func.attr}"
    return ""


def _is_error_return_validator(fn: ast.FunctionDef) -> bool:
    """失敗時にエラー理由文字列（Optional[str]）を返し、正常時に None を返す検証関数かを判定する。"""
    if not any(fn.name.startswith(p) for p in ("validate_", "check_", "_validate_", "_check_")):
        return False
    if fn.returns is not None:
        ann = ast.unparse(fn.returns)
        if ann not in ("Optional[str]", "str | None", "str"):
            return False
    return True


def _is_passthrough_wrapper(expr: ast.AST, passthrough_vars: Set[str]) -> bool:
    """f"- `{label}` ({action}): {m_err}" のように既存の検証関数の返り値変数を包むだけのラッパーかを判定する。"""
    if isinstance(expr, ast.Name) and expr.id in passthrough_vars:
        return True
    if isinstance(expr, ast.JoinedStr):
        for val in expr.values:
            if isinstance(val, ast.FormattedValue) and isinstance(val.value, ast.Name) and val.value.id in passthrough_vars:
                static_text = "".join(
                    v.value for v in expr.values if isinstance(v, ast.Constant) and isinstance(v.value, str)
                )
                cleaned = static_text.replace("-", "").replace("`", "").replace("(", "").replace(")", "").replace(":", "").strip()
                if not cleaned:
                    return True
    return False


def _record_reason_expr(
    expr: ast.AST,
    prefix: str,
    dyn_prefix: str,
    rel_label: str,
    fn_name: str,
    lineno: int,
    passthrough_vars: Set[str],
    local_templates: Dict[str, Set[str]],
    reasons: Set[str],
) -> None:
    if isinstance(expr, ast.Constant) and isinstance(expr.value, (int, type(None))):
        return
    if _is_passthrough_wrapper(expr, passthrough_vars):
        return
    tmpls = _templates_of(expr)
    if tmpls is not None:
        for t_s in tmpls:
            if t_s.strip():
                reasons.add(f"{prefix}:{t_s.strip()}")
    elif isinstance(expr, ast.Name) and expr.id in local_templates:
        for lt in local_templates[expr.id]:
            reasons.add(f"{prefix}:{lt}")
    else:
        reasons.add(f"{dyn_prefix}:{rel_label}:{fn_name}:{lineno}")


def _find_exit_wrapper_funcs(func_defs: Dict[str, ast.FunctionDef]) -> Dict[str, int]:
    """引数をそのまま sys.exit(param) / raise SystemExit(param) に渡す共通ヘルパー関数と引数位置を検出する。"""
    wrappers: Dict[str, int] = {}
    for fname, fn in func_defs.items():
        param_names = [a.arg for a in fn.args.args]
        if not param_names:
            continue
        for sub in ast.walk(fn):
            if isinstance(sub, ast.Call) and _call_name(sub) in ("sys.exit", "exit") and sub.args:
                if isinstance(sub.args[0], ast.Name) and sub.args[0].id in param_names:
                    wrappers[fname] = param_names.index(sub.args[0].id)
                    break
            if isinstance(sub, ast.Raise) and isinstance(sub.exc, ast.Call) and _call_name(sub.exc) == "SystemExit" and sub.exc.args:
                if isinstance(sub.exc.args[0], ast.Name) and sub.exc.args[0].id in param_names:
                    wrappers[fname] = param_names.index(sub.exc.args[0].id)
                    break
    return wrappers


def _collect_approval_reasons(tree: ast.Module, rel_label: str) -> Set[str]:
    reasons: Set[str] = set()
    func_defs = {fn.name: fn for fn in tree.body if isinstance(fn, ast.FunctionDef)}
    validator_names = {
        fn.name for fn in func_defs.values() if _is_error_return_validator(fn)
    }
    exit_wrappers = _find_exit_wrapper_funcs(func_defs)
    exit_sinks = {"sys.exit": 0, "exit": 0}
    exit_sinks.update(exit_wrappers)

    # sys.exit(var) または exit ラッパーに返り値が直接渡される同一モジュール内関数も検証関数として自動追跡する
    for fn in func_defs.values():
        assigned_callees: Dict[str, str] = {}
        for sub in ast.walk(fn):
            if isinstance(sub, ast.Assign) and len(sub.targets) == 1 and isinstance(sub.targets[0], ast.Name):
                if isinstance(sub.value, ast.Call):
                    callee = _call_name(sub.value).split(".")[-1]
                    if callee in func_defs and callee not in exit_wrappers:
                        assigned_callees[sub.targets[0].id] = callee
        for sub in ast.walk(fn):
            if isinstance(sub, ast.Call):
                cname = _call_name(sub)
                arg_idx = exit_sinks.get(cname, exit_sinks.get(cname.split(".")[-1]))
                if arg_idx is not None and len(sub.args) > arg_idx:
                    target_arg = sub.args[arg_idx]
                    if isinstance(target_arg, ast.Name) and target_arg.id in assigned_callees:
                        validator_names.add(assigned_callees[target_arg.id])

    for node in tree.body:
        if not isinstance(node, ast.FunctionDef):
            continue
        is_val = node.name in validator_names
        is_exit_wrapper = node.name in exit_wrappers
        wrapper_param_names = {a.arg for a in node.args.args} if is_exit_wrapper else set()

        passthrough_vars: Set[str] = set(wrapper_param_names)
        local_templates: Dict[str, Set[str]] = {}
        for sub in ast.walk(node):
            if isinstance(sub, ast.Assign) and len(sub.targets) == 1 and isinstance(sub.targets[0], ast.Name):
                vname = sub.targets[0].id
                if isinstance(sub.value, ast.Call):
                    callee = _call_name(sub.value).split(".")[-1]
                    if callee in validator_names or callee in APPROVAL_DECISION_CALLABLES:
                        passthrough_vars.add(vname)
                        continue
                tmpls = _templates_of(sub.value)
                if tmpls is not None:
                    for t_s in tmpls:
                        if t_s.strip():
                            local_templates.setdefault(vname, set()).add(t_s.strip())

        for sub in ast.walk(node):
            # 1. sys.exit(...) / exit(...) / 共通 exit ラッパー呼び出し
            if isinstance(sub, ast.Call):
                cname = _call_name(sub)
                arg_idx = exit_sinks.get(cname)
                if arg_idx is None and "." not in cname:
                    arg_idx = exit_sinks.get(cname)
                if arg_idx is not None and len(sub.args) > arg_idx:
                    arg0 = sub.args[arg_idx]
                    if isinstance(arg0, ast.Call) and _call_name(arg0) == "main":
                        continue
                    _record_reason_expr(
                        arg0, "exit", "dynamic_exit", rel_label, node.name, sub.lineno,
                        passthrough_vars, local_templates, reasons,
                    )

            # 2. raise SystemExit(...)
            if isinstance(sub, ast.Raise) and isinstance(sub.exc, ast.Call) and _call_name(sub.exc) == "SystemExit" and sub.exc.args:
                _record_reason_expr(
                    sub.exc.args[0], "exit", "dynamic_exit", rel_label, node.name, sub.lineno,
                    passthrough_vars, local_templates, reasons,
                )

            # 3. 検証関数の return <エラー文字列>
            if is_val and isinstance(sub, ast.Return) and sub.value is not None:
                _record_reason_expr(
                    sub.value, "validator", "dynamic_validator", rel_label, node.name, sub.lineno,
                    passthrough_vars, local_templates, reasons,
                )

    return reasons


def _is_stop_gate_approval_func(fn: ast.FunctionDef) -> bool:
    if fn.name in STOP_GATE_APPROVAL_ENTRY_FUNCS:
        return True
    for sub in ast.walk(fn):
        if isinstance(sub, ast.Call):
            callee = _call_name(sub).split(".")[-1]
            if callee in APPROVAL_DECISION_CALLABLES:
                return True
    return False


def _record_iterable_reasons(
    seq_expr: ast.AST,
    rel_label: str,
    fn_name: str,
    lineno: int,
    passthrough_vars: Set[str],
    local_templates: Dict[str, Set[str]],
    reasons: Set[str],
) -> None:
    if isinstance(seq_expr, (ast.List, ast.Tuple, ast.Set)):
        for elt in seq_expr.elts:
            _record_reason_expr(
                elt, "gate_block", "dynamic_gate_block", rel_label, fn_name, lineno,
                passthrough_vars, local_templates, reasons,
            )
    else:
        reasons.add(f"dynamic_gate_block:{rel_label}:{fn_name}:{lineno}")


def _collect_stop_gate_metrics(tree: ast.Module, rel_label: str) -> Tuple[int, Set[str]]:
    approval_func_lines = 0
    reasons: Set[str] = set()

    for node in tree.body:
        if not isinstance(node, ast.FunctionDef):
            continue
        if not _is_stop_gate_approval_func(node):
            continue
        end_ln = getattr(node, "end_lineno", node.lineno)
        approval_func_lines += end_ln - node.lineno + 1

        passthrough_vars: Set[str] = set()
        local_templates: Dict[str, Set[str]] = {}
        local_assign_exprs: Dict[str, List[ast.AST]] = {}
        list_Candidate_vars: Set[str] = set()
        for sub in ast.walk(node):
            if isinstance(sub, ast.AnnAssign) and isinstance(sub.target, ast.Name):
                if sub.value is not None:
                    local_assign_exprs.setdefault(sub.target.id, []).append(sub.value)
                if isinstance(sub.value, ast.List):
                    list_Candidate_vars.add(sub.target.id)
            elif isinstance(sub, ast.Assign) and len(sub.targets) == 1 and isinstance(sub.targets[0], ast.Name):
                vname = sub.targets[0].id
                local_assign_exprs.setdefault(vname, []).append(sub.value)
                if isinstance(sub.value, ast.List):
                    list_Candidate_vars.add(vname)
                    continue
                if isinstance(sub.value, ast.Call):
                    callee = _call_name(sub.value).split(".")[-1]
                    if callee.startswith(("validate_", "check_")):
                        passthrough_vars.add(vname)
                        continue
                tmpls = _templates_of(sub.value)
                if tmpls is not None:
                    for t_s in tmpls:
                        if t_s.strip():
                            local_templates.setdefault(vname, set()).add(t_s.strip())

        def _reachable_names(root_expr: ast.AST) -> Set[str]:
            seen: Set[str] = set()
            stack: List[ast.AST] = [root_expr]
            while stack:
                cur = stack.pop()
                for inner in ast.walk(cur):
                    if isinstance(inner, ast.Name) and inner.id not in seen:
                        seen.add(inner.id)
                        for rhs in local_assign_exprs.get(inner.id, []):
                            stack.append(rhs)
            return seen

        # _emit_decision("deny", <reason_expr>) に（ローカル変数中継を含め）渡されるリスト変数（例: blocked）を特定する
        deny_list_vars: Set[str] = set()
        direct_deny_exprs: List[Tuple[int, ast.AST]] = []
        for sub in ast.walk(node):
            if isinstance(sub, ast.Call) and _call_name(sub) == "_emit_decision" and sub.args:
                first_set = _templates_of(sub.args[0])
                if first_set and "deny" in first_set and len(sub.args) >= 2:
                    reason_arg = sub.args[1]
                    rnames = _reachable_names(reason_arg)
                    referenced_lists = {vn for vn in rnames if vn in list_Candidate_vars}
                    if not referenced_lists:
                        referenced_lists = {
                            vn
                            for vn in rnames
                            if any(
                                isinstance(c, ast.Call) and _call_name(c) in (f"{vn}.append", f"{vn}.extend")
                                for c in ast.walk(node)
                            )
                        }
                    if referenced_lists:
                        deny_list_vars.update(referenced_lists)
                    else:
                        direct_deny_exprs.append((sub.lineno, reason_arg))

        # 直接 _emit_decision("deny", "...") でリストを介さず拒否理由を出す箇所を数える
        for lineno, rexpr in direct_deny_exprs:
            _record_reason_expr(
                rexpr, "gate_direct_deny", "dynamic_gate_deny", rel_label, node.name, lineno,
                passthrough_vars, local_templates, reasons,
            )

        # deny_list_vars（例: blocked）への初期値・代入・+=・.append・.extend をすべて数える（無関係なリストは数えない）
        for sub in ast.walk(node):
            if isinstance(sub, ast.AnnAssign) and isinstance(sub.target, ast.Name) and sub.target.id in deny_list_vars and sub.value is not None:
                _record_iterable_reasons(sub.value, rel_label, node.name, sub.lineno, passthrough_vars, local_templates, reasons)
            elif isinstance(sub, ast.Assign) and len(sub.targets) == 1 and isinstance(sub.targets[0], ast.Name) and sub.targets[0].id in deny_list_vars:
                _record_iterable_reasons(sub.value, rel_label, node.name, sub.lineno, passthrough_vars, local_templates, reasons)
            elif isinstance(sub, ast.AugAssign) and isinstance(sub.target, ast.Name) and sub.target.id in deny_list_vars and isinstance(sub.op, ast.Add):
                _record_iterable_reasons(sub.value, rel_label, node.name, sub.lineno, passthrough_vars, local_templates, reasons)
            elif isinstance(sub, ast.Call) and isinstance(sub.func, ast.Attribute) and isinstance(sub.func.value, ast.Name):
                vname = sub.func.value.id
                if vname not in deny_list_vars:
                    continue
                if sub.func.attr == "append" and sub.args:
                    _record_reason_expr(
                        sub.args[0], "gate_block", "dynamic_gate_block", rel_label, node.name, sub.lineno,
                        passthrough_vars, local_templates, reasons,
                    )
                elif sub.func.attr == "extend" and sub.args:
                    _record_iterable_reasons(
                        sub.args[0], rel_label, node.name, sub.lineno, passthrough_vars, local_templates, reasons,
                    )

    return approval_func_lines, reasons


def measure(repo_root: str) -> Dict[str, object]:
    app_rel = "scripts/yt/approval.py"
    sg_rel = "scripts/yt/stop_gate.py"
    app_path = os.path.join(repo_root, app_rel)
    sg_path = os.path.join(repo_root, sg_rel)

    if not os.path.isfile(app_path):
        raise FileNotFoundError(f"missing {app_rel}: {app_path}")
    if not os.path.isfile(sg_path):
        raise FileNotFoundError(f"missing {sg_rel}: {sg_path}")

    with open(app_path, encoding="utf-8") as f:
        app_src = f.read()
    with open(sg_path, encoding="utf-8") as f:
        sg_src = f.read()

    app_lines = len(app_src.splitlines())
    sg_lines = len(sg_src.splitlines())

    app_tree = ast.parse(app_src, filename=app_rel)
    sg_tree = ast.parse(sg_src, filename=sg_rel)

    app_reasons = _collect_approval_reasons(app_tree, app_rel)
    sg_approval_lines, sg_reasons = _collect_stop_gate_metrics(sg_tree, sg_rel)
    all_reasons = app_reasons | sg_reasons

    metrics = {
        "approvalPyLines": {"current": app_lines, "max": MAX_APPROVAL_PY_LINES},
        "stopGateApprovalLines": {"current": sg_approval_lines, "max": MAX_STOP_GATE_APPROVAL_LINES},
        "stopGatePyLines": {"current": sg_lines, "max": MAX_STOP_GATE_PY_LINES},
        "rejectionReasonKinds": {
            "current": len(all_reasons),
            "max": MAX_REJECTION_REASON_KINDS,
            "approvalPy": len(app_reasons),
            "stopGatePy": len(sg_reasons),
        },
    }
    return metrics


def check_limits(metrics: Dict[str, object]) -> List[str]:
    errors: List[str] = []
    labels = [
        ("approvalPyLines", "scripts/yt/approval.py の行数"),
        ("stopGateApprovalLines", "scripts/yt/stop_gate.py の承認判定の行数"),
        ("stopGatePyLines", "scripts/yt/stop_gate.py 全体の行数"),
        ("rejectionReasonKinds", "承認まわりの拒否の理由の種類数"),
    ]
    for key, label in labels:
        entry = metrics[key]
        assert isinstance(entry, dict)
        cur = int(entry["current"])
        lim = int(entry["max"])
        if cur > lim:
            errors.append(
                f"{label}が上限を超えています（現在 {cur} > 上限 {lim}）。既存の検査・分岐を外す変更とセットにしてください。"
            )
    return errors


def main(argv: List[str]) -> int:
    ap = argparse.ArgumentParser(description="承認まわりの行数と拒否理由の種類数の上限検査")
    ap.add_argument("repo_root", nargs="?", default=None, help="検査対象リポジトリのルートディレクトリ")
    ap.add_argument("--json", action="store_true", help="計測結果を JSON で出力する")
    args = ap.parse_args(argv)

    repo_root = os.path.abspath(args.repo_root or os.path.join(os.path.dirname(__file__), ".."))
    try:
        metrics = measure(repo_root)
    except (OSError, SyntaxError) as exc:
        print(f"NG 承認複雑さ検査の読み取りに失敗しました: {exc}", file=sys.stderr)
        return 1

    errors = check_limits(metrics)
    if args.json:
        out = dict(metrics, ok=(len(errors) == 0), errors=errors)
        print(json.dumps(out, ensure_ascii=False, indent=2))
        return 1 if errors else 0

    app_l = metrics["approvalPyLines"]
    sga_l = metrics["stopGateApprovalLines"]
    sg_l = metrics["stopGatePyLines"]
    rej = metrics["rejectionReasonKinds"]
    assert isinstance(app_l, dict) and isinstance(sga_l, dict) and isinstance(sg_l, dict) and isinstance(rej, dict)

    if errors:
        for err in errors:
            print(f"NG {err}")
        return 1

    print(
        f"ok 承認まわりの複雑さ上限内: "
        f"approval.py={app_l['current']}/{app_l['max']}行, "
        f"stop_gate承認判定={sga_l['current']}/{sga_l['max']}行 (全体={sg_l['current']}/{sg_l['max']}行), "
        f"拒否理由={rej['current']}/{rej['max']}種類"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
