#!/usr/bin/env python3
"""ボードで承認済みの操作を、承認レコードの構造化データから表引きで直接検証・実行する（二重承認ゼロ・シェル構文非依存）。"""
import argparse
import json
import os
import re
import shlex
import subprocess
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
    _op_satisfied_for_close,
    _records,
    _snapshot,
    _still_valid,
    _write,
)
from yt.config import approval_dir, load_config

Runner = Callable[[List[str]], Tuple[int, str, str]]
BuildResult = Tuple[Optional[List[str]], str, str]
_EXEC_GH_RELEASE_RE = re.compile(r"^gh-release:([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+):(edit|create|delete):((?!-)[A-Za-z0-9._/+@-]+)$")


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
    op_tgt = str(op.get("target") or "")
    item_id = str(rec.get("item") or "").lower()
    if "/pull/" in op_tgt or "/pull/" in url:
        return True
    if "/issues/" in op_tgt or "/issues/" in url:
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


def _build_merge(ctx: Obj) -> BuildResult:
    sha = str(ctx["head_sha"] or ctx["op"].get("headSha") or "")
    if not sha:
        return None, "", f"{ctx['key']} の head SHA が承認記録にありません"
    cmd_str = str(ctx["op"].get("command") or "")
    method_flag = next((f for f in ("--squash", "--merge", "--rebase") if f in cmd_str.split()), "")
    argv = ["gh", "pr", "merge", str(ctx["num"]), "-R", str(ctx["slug"])]
    if method_flag:
        argv.append(method_flag)
    argv.extend(["--match-head-commit", sha])
    return argv, "", ""


def _build_pr_approve(ctx: Obj) -> BuildResult:
    draft = _pick_draft(ctx["op"])  # type: ignore[arg-type]
    argv = ["gh", "pr", "review", str(ctx["num"]), "-R", str(ctx["slug"]), "--approve"]
    if draft:
        argv.extend(["--body", draft])
    return argv, draft, ""


def _build_pr_request_changes(ctx: Obj) -> BuildResult:
    draft = _pick_draft(ctx["op"])  # type: ignore[arg-type]
    if not draft:
        return None, "", f"{ctx['key']} の request_changes に承認済み本文がありません"
    return ["gh", "pr", "review", str(ctx["num"]), "-R", str(ctx["slug"]), "--request-changes", "--body", draft], draft, ""


def _build_comment(ctx: Obj) -> BuildResult:
    draft = _pick_draft(ctx["op"])  # type: ignore[arg-type]
    if not draft:
        return None, "", f"{ctx['key']} の投稿に承認済み本文がありません"
    return ["gh", str(ctx["sub"]), "comment", str(ctx["num"]), "-R", str(ctx["slug"]), "--body", draft], draft, ""


def _build_pr_reply(ctx: Obj) -> BuildResult:
    draft, cid = _pick_draft(ctx["op"]), str(ctx["value"])  # type: ignore[arg-type]
    if not cid or not cid.isdigit():
        return None, "", f"{ctx['key']} の reply に返信先コメントの数値 ID（value）がありません"
    if not draft:
        return None, "", f"{ctx['key']} の返信に承認済み本文がありません"
    return ["gh", "api", "-X", "POST", f"repos/{ctx['slug']}/pulls/{ctx['num']}/comments/{cid}/replies", "-f", f"body={draft}"], draft, ""


def _build_pr_ready(ctx: Obj) -> BuildResult:
    return ["gh", "pr", "ready", str(ctx["num"]), "-R", str(ctx["slug"])], "", ""


def _build_close(ctx: Obj) -> BuildResult:
    draft, value, sub = _pick_draft(ctx["op"]), str(ctx["value"]), str(ctx["sub"])  # type: ignore[arg-type]
    argv = ["gh", sub, "close", str(ctx["num"]), "-R", str(ctx["slug"])]
    if sub == "issue" and value:
        argv.extend(["--reason", value])
    if draft:
        argv.extend(["--comment", draft])
    return argv, draft, ""


def _build_label(ctx: Obj) -> BuildResult:
    value = str(ctx["value"])
    if not value:
        return None, "", f"{ctx['key']} の label に値がありません"
    return ["gh", str(ctx["sub"]), "edit", str(ctx["num"]), "-R", str(ctx["slug"]), "--add-label", value], value, ""


def _build_reviewer(ctx: Obj) -> BuildResult:
    value = str(ctx["value"])
    if not value:
        return None, "", f"{ctx['key']} の reviewer に値がありません"
    return ["gh", "pr", "edit", str(ctx["num"]), "-R", str(ctx["slug"]), "--add-reviewer", value], value, ""


def _build_issue_create(ctx: Obj) -> BuildResult:
    title, body = _pick_title_body(ctx["op"])  # type: ignore[arg-type]
    if not title or not body:
        return None, "", f"{ctx['key']} の起票に承認済みの件名または本文がありません"
    return ["gh", "issue", "create", "-R", str(ctx["slug"]), "--title", title, "--body", body], f"{title}\n{body}", ""


def _build_release_edit(ctx: Obj) -> BuildResult:
    return ["gh", "release", "edit", str(ctx["tag"]), "-R", str(ctx["slug"]), "--draft=false"], "", ""


def _build_release_create(ctx: Obj) -> BuildResult:
    draft = _pick_draft(ctx["op"])  # type: ignore[arg-type]
    tag = str(ctx["tag"])
    title = str(ctx["op"].get("title") or "").strip() or tag  # type: ignore[union-attr]
    argv = ["gh", "release", "create", tag, "-R", str(ctx["slug"]), "--title", title]
    argv.extend(["--notes", draft] if draft else ["--generate-notes"])
    return argv, draft, ""


def _build_release_delete(ctx: Obj) -> BuildResult:
    return ["gh", "release", "delete", str(ctx["tag"]), "-R", str(ctx["slug"]), "--yes"], "", ""


# 操作の種類 → コマンド組み立て関数の対応表（新しい操作はこの表に 1 行足す）
COMMAND_BUILDERS: Dict[str, Callable[[Obj], BuildResult]] = {
    "merge": _build_merge,
    "external_post:pr:approve": _build_pr_approve,
    "external_post:pr:request_changes": _build_pr_request_changes,
    "external_post:pr:reply": _build_pr_reply,
    "external_post:pr:ready_for_review": _build_pr_ready,
    "external_post:pr:post": _build_comment,
    "external_post:issue:post": _build_comment,
    "external_post:pr:close": _build_close,
    "external_post:issue:close": _build_close,
    "external_post:pr:label": _build_label,
    "external_post:issue:label": _build_label,
    "external_post:pr:reviewer": _build_reviewer,
    "external_post:repo:post": _build_issue_create,
    "deploy:gh-release:edit": _build_release_edit,
    "deploy:gh-release:create": _build_release_create,
    "deploy:gh-release:delete": _build_release_delete,
}


def _resolve_command_route(rec: Obj, op: Obj, head_sha: str = "") -> Tuple[str, Obj, str]:
    action = str(op.get("action") or "")
    key = str(op.get("key") or "")
    kind = str(op.get("kind") or "")
    value = str(op.get("value") or "").strip()
    ctx: Obj = {"rec": rec, "op": op, "key": key, "kind": kind, "value": value, "head_sha": head_sha}

    if action == "merge":
        m = SLUG_NUM_RE.fullmatch(key)
        if not m:
            return "", ctx, f"merge の対象が owner/repo#N 形式ではありません: {key}"
        owner, repo, num = m.groups()
        ctx.update(slug=f"{owner}/{repo}", num=num)
        return "merge", ctx, ""

    if action == "external_post":
        m_num = SLUG_NUM_RE.fullmatch(key)
        if m_num:
            owner, repo, num = m_num.groups()
            sub = "pr" if _is_pr_target(rec, op) else "issue"
            ctx.update(slug=f"{owner}/{repo}", num=num, sub=sub)
            route = f"external_post:{'pr' if kind in ('reply', 'approve', 'request_changes', 'reviewer', 'ready_for_review') else sub}:{kind}"
            if route not in COMMAND_BUILDERS:
                return "", ctx, f"未対応の external_post kind です: {kind}"
            return route, ctx, ""
        if SLUG_ONLY_RE.fullmatch(key) and kind == "post":
            ctx.update(slug=key)
            return "external_post:repo:post", ctx, ""
        return "", ctx, f"yt.py exec は現在 GitHub 操作（merge / external_post / deploy gh-release）に対応しています（対象: {key}）"

    if action == "deploy":
        m_rel = _EXEC_GH_RELEASE_RE.fullmatch(key)
        if m_rel:
            owner, repo, rsub, tag = m_rel.groups()
            ctx.update(owner=owner, repo=repo, slug=f"{owner}/{repo}", tag=tag, release_sub=rsub)
            return f"deploy:gh-release:{rsub}", ctx, ""
        return "", ctx, f"yt.py exec の deploy は gh-release:<owner>/<repo>:(edit|create|delete):<tag> に対応しています（対象: {key}）"

    return "", ctx, f"yt.py exec は action={action!r} には未対応です（単一コマンドで実行してください）"


def build_command(rec: Obj, op: Obj, head_sha: str = "") -> BuildResult:
    """承認済み op から実行用の argv リスト・本文（preflight 用）・エラー文を返す。"""
    route, ctx, err = _resolve_command_route(rec, op, head_sha=head_sha)
    if err or route not in COMMAND_BUILDERS:
        return None, "", err or "コマンドを組み立てられませんでした"
    return COMMAND_BUILDERS[route](ctx)


def _release_edit_check(op: Obj, fetchers: Obj) -> Optional[str]:
    """gh release edit による下書き公開の直前に、対象リリースがまだ下書き（draft）でタグが承認と一致することを確かめる。"""
    m_rel = _EXEC_GH_RELEASE_RE.fullmatch(str(op.get("key") or ""))
    if not m_rel or m_rel.group(3) != "edit":
        return None
    owner, repo, _, tag = m_rel.groups()
    rel_f = fetchers.get("release")
    meta = rel_f(owner, repo, tag, timeout=6.0) if callable(rel_f) else None
    if not isinstance(meta, dict) or not meta:
        return f"GitHub から {owner}/{repo} のリリース {tag} を読めませんでした。下書きリリースが存在するか確かめて再実行すると通ります。"
    if str(meta.get("tagName") or "") != tag:
        return f"{owner}/{repo} のリリースのタグ（{meta.get('tagName') or '不明'}）が承認されたタグ（{tag}）と一致しません。"
    if meta.get("isDraft") is not True:
        return f"{owner}/{repo} のリリース {tag} は下書き（draft）ではないため公開できません（すでに公開済みか確かめてください）。"
    return None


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
        first = next((o for o in ops[: n - 1] if not _op_satisfied_for_close(o)), None)
        if first is not None:
            return 1, {"ok": False, "error": f"操作 {n} の前に操作 {first['n']}（{first['action']} {first['target']}）を完了させてください"}

    head_sha = ""
    if target_op.get("action") == "merge":
        owner, repo, num = SLUG_NUM_RE.fullmatch(str(target_op["key"])).groups()  # type: ignore[union-attr]
        meta_f = fetchers.get("meta")
        meta = meta_f(owner, repo, num, timeout=6.0) if callable(meta_f) else {}
        cur_head = str((meta or {}).get("headSha") or target_op.get("headSha") or "").lower()
        cached_fetchers = dict(fetchers, meta=lambda o, r, n, timeout=4.0: meta) if meta else fetchers
        why = _merge_check(target_op, cur_head, cached_fetchers, time.monotonic() + 12.0)
        if why:
            return 1, {"ok": False, "error": why}
        head_sha = cur_head
    elif target_op.get("action") == "deploy":
        why_rel = _release_edit_check(target_op, fetchers)
        if why_rel:
            return 1, {"ok": False, "error": why_rel}

    argv, body_text, build_err = build_command(rec, target_op, head_sha=head_sha)
    if build_err or not argv:
        return 1, {"ok": False, "error": build_err or "コマンドを組み立てられませんでした"}

    pf_payload: Obj = {
        "id": rec.get("id"),
        "item": rec.get("item"),
        "url": rec.get("url") or "",
        "evidenceNote": rec.get("evidenceNote") or "",
        "priorEvidenceNotes": rec.get("priorEvidenceNotes") or [],
        "ops": [
            {
                "n": o.get("n"),
                "action": o.get("action") or "",
                "target": o.get("target") or "",
                "key": o.get("key") or "",
                "kind": o.get("kind") or "",
                "state": o.get("state") or "",
                "tp": o.get("tp") or "",
                "tu": o.get("tu") or "",
                "resolvedEvidence": o.get("resolvedEvidence") or "",
                "rawDrafts": o.get("rawDrafts") or [],
            }
            for o in ops
            if isinstance(o, dict)
        ],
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
