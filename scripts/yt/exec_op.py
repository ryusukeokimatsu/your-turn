#!/usr/bin/env python3
"""ボードで承認済みの操作を、承認レコードの構造化データから直接検証・実行する（二重承認ゼロ・シェル構文非依存）。"""
import argparse
import json
import os
import re
import shlex
import subprocess
import sys
import time
from typing import Callable, Dict, List, Optional, Tuple

from yt.approval import (
    DONE,
    NOT_RUN_ERROR_RE,
    PENDING,
    RUNNING,
    SLUG_NUM_RE,
    SLUG_ONLY_RE,
    UNKNOWN,
    UNKNOWN_ERROR_RE,
    Obj,
    _lock,
    _merge_check,
    _records,
    _snapshot,
    _still_valid,
    _write,
)
from yt.config import approval_dir, load_config

Runner = Callable[[List[str]], Tuple[int, str, str]]


def _default_runner(argv: List[str]) -> Tuple[int, str, str]:
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=60)
        return r.returncode, r.stdout or "", r.stderr or ""
    except subprocess.TimeoutExpired:
        return 124, "", "command timed out"
    except OSError as e:
        return 127, "", f"not found: {e}"


def _is_pr_target(rec: Obj, op: Obj) -> bool:
    url = str(rec.get("url") or "")
    item_id = str(rec.get("item") or "").lower()
    if "/pull/" in url:
        return True
    if "/issues/" in url:
        return False
    return item_id.startswith("pr-")


def _pick_draft(op: Obj) -> str:
    for k in ("rawDrafts", "drafts"):
        drafts = op.get(k)
        if isinstance(drafts, list) and drafts:
            return str(drafts[0])
    return ""


def _pick_title_body(op: Obj) -> Tuple[str, str]:
    for k in ("rawPairs", "pairs"):
        pairs = op.get(k)
        if isinstance(pairs, list) and pairs and isinstance(pairs[0], list) and len(pairs[0]) == 2:
            return str(pairs[0][0]), str(pairs[0][1])
    title = str(op.get("title") or "").strip()
    body = _pick_draft(op)
    return title, body


def build_command(rec: Obj, op: Obj, head_sha: str = "") -> Tuple[Optional[List[str]], str, str]:
    """承認済み op から実行用の argv リスト・本文（preflight 用）・エラー文を返す。"""
    action = str(op.get("action") or "")
    key = str(op.get("key") or "")
    kind = str(op.get("kind") or "")
    value = str(op.get("value") or "").strip()

    if action == "merge":
        m = SLUG_NUM_RE.fullmatch(key)
        if not m:
            return None, "", f"merge の対象が owner/repo#N 形式ではありません: {key}"
        owner, repo, num = m.groups()
        sha = head_sha or str(op.get("headSha") or "")
        if not sha:
            return None, "", f"{key} の head SHA が承認記録にありません"
        cmd_str = str(op.get("command") or "")
        method_flag = next((f for f in ("--squash", "--merge", "--rebase") if f in cmd_str.split()), "")
        argv = ["gh", "pr", "merge", num, "-R", f"{owner}/{repo}"]
        if method_flag:
            argv.append(method_flag)
        argv.extend(["--match-head-commit", sha])
        return argv, "", ""

    if action == "external_post":
        m_num = SLUG_NUM_RE.fullmatch(key)
        m_repo = SLUG_ONLY_RE.fullmatch(key)
        if m_num:
            owner, repo, num = m_num.groups()
            slug = f"{owner}/{repo}"
            is_pr = _is_pr_target(rec, op)
            draft = _pick_draft(op)
            if kind == "approve":
                argv = ["gh", "pr", "review", num, "-R", slug, "--approve"]
                if draft:
                    argv.extend(["--body", draft])
                return argv, draft, ""
            if kind == "request_changes":
                if not draft:
                    return None, "", f"{key} の request_changes に承認済み本文がありません"
                return ["gh", "pr", "review", num, "-R", slug, "--request-changes", "--body", draft], draft, ""
            if kind == "post":
                if not draft:
                    return None, "", f"{key} の投稿に承認済み本文がありません"
                sub = "pr" if is_pr else "issue"
                return ["gh", sub, "comment", num, "-R", slug, "--body", draft], draft, ""
            if kind == "close":
                sub = "pr" if is_pr else "issue"
                argv = ["gh", sub, "close", num, "-R", slug]
                if not is_pr and value:
                    argv.extend(["--reason", value])
                if draft:
                    argv.extend(["--comment", draft])
                return argv, draft, ""
            if kind == "label":
                if not value:
                    return None, "", f"{key} の label に値がありません"
                sub = "pr" if is_pr else "issue"
                return ["gh", sub, "edit", num, "-R", slug, "--add-label", value], value, ""
            if kind == "reviewer":
                if not value:
                    return None, "", f"{key} の reviewer に値がありません"
                return ["gh", "pr", "edit", num, "-R", slug, "--add-reviewer", value], value, ""
            return None, "", f"未対応の external_post kind です: {kind}"
        if m_repo and kind == "post":
            title, body = _pick_title_body(op)
            if not title or not body:
                return None, "", f"{key} の起票に承認済みの件名または本文がありません"
            return ["gh", "issue", "create", "-R", key, "--title", title, "--body", body], f"{title}\n{body}", ""
        return None, "", f"yt.py exec は現在 GitHub 操作（merge / external_post）に対応しています（対象: {key}）"

    return None, "", f"yt.py exec は action={action!r} には未対応です（単一コマンドで実行してください）"


def _run_preflight(preflight_cmd: str, payload: Obj) -> Optional[str]:
    """config.json の execPreflight が設定されていれば構造化 JSON を渡して検証する。"""
    if not preflight_cmd:
        return None
    try:
        argv = shlex.split(preflight_cmd)
    except ValueError as e:
        return f"execPreflight のコマンド形式が不正です: {e}"
    if not argv:
        return None
    try:
        r = subprocess.run(argv, input=json.dumps(payload, ensure_ascii=False), capture_output=True, text=True, timeout=15)
    except (OSError, subprocess.TimeoutExpired) as e:
        return f"execPreflight の実行に失敗しました: {e}"
    if r.returncode != 0:
        msg = (r.stderr or r.stdout or "").strip()
        return msg or f"execPreflight が終了コード {r.returncode} で拒否しました"
    return None


def _find_record(adir: str, ref: str, snap: Optional[Obj], snap_mtime: float) -> Tuple[Optional[str], Optional[Obj], str]:
    matches: List[Tuple[str, Obj]] = []
    for p, rec in _records(adir):
        if not _still_valid(rec, snap, snap_mtime):
            continue
        if str(rec.get("id") or "") == ref or str(rec.get("item") or "") == ref:
            matches.append((p, rec))
    if not matches:
        return None, None, f"有効な承認記録が見つかりません: {ref}"
    if len(matches) > 1:
        ids = ", ".join(str(r.get("id")) for _, r in matches)
        return None, None, f"項目 {ref} に有効な承認記録が複数あります（{ids}）。承認 ID を指定してください"
    return matches[0][0], matches[0][1], ""


def exec_approval(
    ref: str,
    op_num: Optional[int] = None,
    dry_run: bool = False,
    fetchers: Optional[Obj] = None,
    runner: Optional[Runner] = None,
    preflight_cmd: Optional[str] = None,
) -> Tuple[int, Obj]:
    """承認 ID または項目 ID の操作 1 件を検証・実行し、(exit_code, result_dict) を返す。"""
    adir = approval_dir()
    fetchers = fetchers or {}
    run_fn = runner or _default_runner
    if preflight_cmd is None:
        cfg = load_config()
        preflight_cmd = str(cfg.get("execPreflight") or "").strip() if isinstance(cfg, dict) else ""

    snap, snap_mtime = _snapshot()
    rec_path, rec, err = _find_record(adir, ref, snap, snap_mtime)
    if not rec_path or not rec:
        return 1, {"ok": False, "error": err}

    ops = rec.get("ops") or []
    if op_num is not None:
        if not (1 <= op_num <= len(ops)):
            return 1, {"ok": False, "error": f"操作番号 {op_num} が範囲外です（1〜{len(ops)}）"}
        target_op = ops[op_num - 1]
    else:
        target_op = next((o for o in ops if o.get("state") == PENDING), None)
        if target_op is None:
            return 1, {"ok": False, "error": f"{rec.get('item')} に未実行（pending）の操作がありません"}

    n = int(target_op["n"])
    if target_op.get("state") != PENDING:
        return 1, {"ok": False, "error": f"{rec.get('item')} の操作 {n} は {target_op.get('state')} のため実行できません"}

    # close の順序チェック（前の操作が未完了なら止める）
    if target_op.get("kind") == "close":
        first = next((o for o in ops[: n - 1] if o.get("state") != DONE and o.get("action") != "config_edit"), None)
        if first is not None:
            return 1, {"ok": False, "error": f"操作 {n} の前に操作 {first['n']}（{first['action']} {first['target']}）を完了させてください"}

    head_sha = ""
    if target_op.get("action") == "merge":
        owner, repo, num = SLUG_NUM_RE.fullmatch(str(target_op["key"])).groups()  # type: ignore[union-attr]
        meta_f = fetchers.get("meta")
        meta = meta_f(owner, repo, num, timeout=6.0) if callable(meta_f) else {}
        head_sha = str((meta or {}).get("headSha") or target_op.get("headSha") or "").lower()
        why = _merge_check(target_op, head_sha, fetchers, time.monotonic() + 10.0)
        if why:
            return 1, {"ok": False, "error": why}

    argv, body_text, build_err = build_command(rec, target_op, head_sha=head_sha)
    if build_err or not argv:
        return 1, {"ok": False, "error": build_err or "コマンドを組み立てられませんでした"}

    pf_payload: Obj = {
        "id": rec.get("id"),
        "item": rec.get("item"),
        "url": rec.get("url") or "",
        "evidenceNote": rec.get("evidenceNote") or "",
        "op": n,
        "action": target_op.get("action"),
        "kind": target_op.get("kind") or "",
        "target": target_op.get("key") or target_op.get("target") or "",
        "value": target_op.get("value") or "",
        "body": body_text,
        "argv": argv,
    }
    pf_err = _run_preflight(preflight_cmd, pf_payload)
    if pf_err:
        return 1, {"ok": False, "error": pf_err, "preflightBlocked": True}

    if dry_run:
        return 0, {"ok": True, "dryRun": True, "id": rec.get("id"), "item": rec.get("item"), "op": n, "argv": argv}

    # 排他ロックで RUNNING へ遷移
    try:
        with _lock(adir, deadline=time.monotonic() + 5.0):
            with open(rec_path, encoding="utf-8") as f:
                fresh = json.load(f)
            if fresh.get("revoked"):
                return 1, {"ok": False, "error": f"{fresh.get('item')} の承認は失効しています"}
            cur_op = fresh["ops"][n - 1]
            if cur_op.get("state") != PENDING:
                return 1, {"ok": False, "error": f"{fresh.get('item')} の操作 {n} はすでに {cur_op.get('state')} です"}
            cur_op["state"] = RUNNING
            cur_op["startedAt"] = time.time()
            cur_op["inv"] = f"yt-exec:{fresh.get('id')}:{n}"
            _write(rec_path, fresh)
    except (OSError, ValueError, TimeoutError) as e:
        return 1, {"ok": False, "error": f"承認記録のロック・更新に失敗しました: {e}"}

    rc, stdout, stderr = run_fn(argv)
    combined_err = (stderr or stdout or "").strip()
    if rc == 0:
        outcome = DONE
    elif not UNKNOWN_ERROR_RE.search(combined_err) and bool(NOT_RUN_ERROR_RE.search(combined_err)):
        outcome = PENDING
    else:
        outcome = UNKNOWN

    try:
        with _lock(adir, deadline=time.monotonic() + 5.0):
            if os.path.isfile(rec_path):
                with open(rec_path, encoding="utf-8") as f:
                    fresh = json.load(f)
                cur_op = fresh["ops"][n - 1]
                cur_op["state"] = outcome
                cur_op["finishedAt"] = time.time()
                _write(rec_path, fresh)
    except (OSError, ValueError, TimeoutError):
        pass

    result: Obj = {
        "ok": rc == 0,
        "id": rec.get("id"),
        "item": rec.get("item"),
        "op": n,
        "state": outcome,
        "argv": argv,
        "returncode": rc,
    }
    if stdout.strip():
        result["stdout"] = stdout.strip()
    if stderr.strip():
        result["stderr"] = stderr.strip()
    return (0 if rc == 0 else 1), result


def main(argv: Optional[List[str]] = None, fetchers: Optional[Obj] = None) -> int:
    ap = argparse.ArgumentParser(prog="yt exec", description="ボードで承認済みの操作を承認記録から直接実行する")
    ap.add_argument("ref", help="承認 ID（yt approval grant の granted）またはボード項目 ID")
    ap.add_argument("--op", type=int, default=None, help="実行する操作番号（省略時は先頭の未実行操作）")
    ap.add_argument("--dry-run", action="store_true", help="実行せず検証結果と組み立てたコマンドだけを表示する")
    args = ap.parse_args(argv)
    rc, res = exec_approval(args.ref, op_num=args.op, dry_run=args.dry_run, fetchers=fetchers)
    print(json.dumps(res, ensure_ascii=False))
    return rc
