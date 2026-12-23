#!/usr/bin/env python3
"""PR 本文の未チェック確認項目（- [ ]）を抽出し、ボードの DONE 遷移・取りこぼし検査で共有する。"""
import hashlib
import json
import os
import re
import subprocess
from typing import Callable, Dict, List, Optional, Tuple

from yt.config import config_paths
from yt.markdown_util import strip_fenced_and_html_comments

PR_URL_RE = re.compile(r"https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/pull/([0-9]+)(?!\d)")
_UNCHECKED_RE = re.compile(r"^[ \t]*(?:[-*+]|\d+[.)])[ \t]+\[ \][ \t]+(.+?)[ \t]*$")
_STRUCK_RE = re.compile(r"^~~.+~~$")


def github_pack_enabled() -> bool:
    """config.json で packs.github が明示的に false なら False、それ以外は True。"""
    cfg_path = config_paths()[0]
    if not os.path.isfile(cfg_path):
        return True
    try:
        with open(cfg_path, encoding="utf-8") as f:
            cfg = json.load(f)
    except (OSError, ValueError):
        return True
    if not isinstance(cfg, dict):
        return True
    packs = cfg.get("packs")
    if isinstance(packs, dict) and packs.get("github") is False:
        return False
    return True


def strip_non_task_markdown(body: str) -> str:
    """コードフェンス（``` / ~~~）・HTML コメント・引用行（>）を除いた本文を返す。"""
    if not body:
        return ""
    text = strip_fenced_and_html_comments(body, allow_indent=True)
    return "\n".join(ln for ln in text.split("\n") if not ln.lstrip(" \t").startswith(">"))


def extract_unchecked_items(body: str) -> List[str]:
    """PR 本文から未チェック項目（- [ ] ...）のテキスト一覧を返す。打ち消し線のみ（~~...~~）は除外する。"""
    cleaned = strip_non_task_markdown(body)
    items: List[str] = []
    for line in cleaned.split("\n"):
        m = _UNCHECKED_RE.match(line)
        if not m:
            continue
        txt = m.group(1).strip()
        if not txt or _STRUCK_RE.match(txt):
            continue
        items.append(txt)
    return items


def extract_item_pr_refs(item: Dict) -> List[Tuple[str, str, str]]:
    """ボード項目の url・links・donePrUrls から GitHub PR の (owner, repo, num) を重複なく返す。"""
    texts: List[str] = []
    if item.get("url"):
        texts.append(str(item.get("url")))
    for link in item.get("links") or []:
        if isinstance(link, str):
            texts.append(link)
        elif isinstance(link, dict) and link.get("url"):
            texts.append(str(link.get("url")))
    for pr_url in item.get("donePrUrls") or []:
        if isinstance(pr_url, str):
            texts.append(pr_url)
    seen = set()
    refs: List[Tuple[str, str, str]] = []
    for t in texts:
        for m in PR_URL_RE.finditer(t):
            key = m.groups()
            if key not in seen:
                seen.add(key)
                refs.append(key)
    return refs


def unchecked_digest(items: List[str]) -> str:
    """未チェック項目一覧の決定的ダイジェスト（doneReason 承認後に新規項目が増えたかを検知する）。"""
    payload = "\n".join(items).encode("utf-8")
    return hashlib.sha256(payload).hexdigest()[:16]


def fetch_pr_body(owner: str, repo: str, num: str, timeout: float = 5.0) -> Optional[str]:
    """gh CLI で PR 本文を取得する。失敗・タイムアウト時は None。"""
    try:
        proc = subprocess.run(
            ["gh", "api", f"repos/{owner}/{repo}/pulls/{num}", "--jq", ".body // \"\""],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0:
        return None
    return proc.stdout


PrBodyFetcher = Optional[Callable[[str, str, str], Optional[str]]]


def fetch_pr_state(owner: str, repo: str, num: str, timeout: float = 5.0) -> Optional[str]:
    """gh CLI で PR の版（`<40 桁の head SHA>:<base ブランチ名>:<draft|ready>`）を組み立てる。失敗・タイムアウト時は None。"""
    try:
        proc = subprocess.run(
            ["gh", "api", f"repos/{owner}/{repo}/pulls/{num}", "--jq",
             '[.head.sha, .base.ref, (if .draft then "draft" else "ready" end)] | join(":")'],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0:
        return None
    out = proc.stdout.strip()
    return out if PR_STATE_RE.match(out) else None


PR_STATE_RE = re.compile(r"^[0-9a-f]{40}:[^:\s]+:(?:draft|ready)$")
PR_STATE_HEAD_RE = re.compile(r"^[0-9a-f]{40}(?::|$)")
