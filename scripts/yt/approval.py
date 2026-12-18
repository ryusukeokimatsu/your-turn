#!/usr/bin/env python3
"""ボードに人が保存した返事から 1 回きりの承認記録を作り、停止ゲートの照合と操作ごとの実行状態（未実行・実行中・実行済み・結果不明）を管理する。"""
import argparse, datetime, fcntl, hashlib, json, os, re, stat, sys, tempfile, time
from contextlib import contextmanager
from typing import Callable, Dict, Iterator, List, Optional, Set, Tuple

from yt.config import approval_dir, board_handled_cache_path, board_items_cache_path, resolve_board_id, state_dir

VALID_ACTIONS = ("merge", "force_push", "deploy", "external_post", "config_edit")
POST_KINDS = ("post", "reply", "approve", "request_changes", "close", "label", "reviewer", "ready_for_review")
DEPLOY_KINDS = ("aws-delete", "aws-deploy")
REQ_DRAFT_KINDS = ("post", "reply", "request_changes")
OPT_DRAFT_KINDS = ("post", "reply", "approve", "request_changes", "close")
NO_DRAFT_KINDS = ("label", "reviewer", "ready_for_review")
WHEN_VALUES = ("ci-green",)
PENDING, RUNNING, DONE, UNKNOWN = "pending", "running", "done", "unknown"
PR_URL_RE = re.compile(r"https://github\.com/([^/\s\"']+)/([^/\s\"']+)/pull/(\d+)(?!\d)")
ISSUE_URL_RE = re.compile(r"https://github\.com/([^/\s\"']+)/([^/\s\"']+)/issues/(\d+)(?!\d)")
GH_REPO_URL_RE = re.compile(r"https://github\.com/([^/\s\"']+)/([^/\s\"'#?]+)")
SLUG_NUM_RE = re.compile(r"^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#(\d+)$")
SLUG_ONLY_RE = re.compile(r"^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$")
BOARD_PR_ID_RE = re.compile(r"^(?:pr|issue)-([A-Za-z0-9_.]+)-([A-Za-z0-9_.]+)-(\d+)$")
FULL_HEX_OID_RE = re.compile(r"^[0-9a-fA-F]{40,64}$")
LINEAR_ID_RE = re.compile(r"(?<![A-Za-z0-9])[A-Z][A-Z0-9]*-\d+(?!\d)")
SLACK_DOC_RE = re.compile(r"^slack-([A-Za-z0-9]+)-", re.I)
SLACK_URL_RE = re.compile(r"/(?:archives|slack)/([A-Za-z0-9]+)(?:/|$)", re.I)
SLACK_CHANNEL_ID_RE = re.compile(r"(?<![A-Za-z0-9_/-])(?=[A-Z0-9]*\d)[CGD][A-Z0-9]{8,14}(?![A-Za-z0-9_/-])")
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
REF_RE = re.compile(r"^(?!-)(?!HEAD$)[A-Za-z0-9._/-]+$")
GH_RELEASE_RE = re.compile(r"(gh-release:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+):(?:create|delete|edit|upload|delete-asset):(?!-)[A-Za-z0-9._/+@-]+", re.I)
GH_WORKFLOW_RE = re.compile(r"gh-workflow:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+):(?!-)[A-Za-z0-9._/-]+", re.I)
AWS_TARGET_RE = re.compile(r"^aws:(?!-)[A-Za-z0-9_+=,.@-]+$", re.I)
UNKNOWN_ERROR_RE = re.compile(r"timed?\s?out|timeout|ETIMEDOUT|ECONNRESET|connection (?:reset|closed|aborted)|broken pipe|\b50[24]\b|gateway", re.I)
# 送信先が受け付けなかったと分かる失敗（これ以外の失敗は結果不明として扱う）
NOT_RUN_ERROR_RE = re.compile(r"\b(?:HTTP|status|Error)\s*:?\s*(?:4(?:0[0-7]|09|1\d|2\d)|503)\b|service unavailable|rate limit|forbidden|not found|permission denied|validation failed|unprocessable|could not resolve host|connection refused", re.I)
STALE_RUNNING_SECONDS = 900
_META_LINE_RE = re.compile(
    r"^\s*(?:[-*+・]\s*)?[*_`]{0,3}(?:おすすめ|推奨|根拠|事実|理由|読んだもの|原典|出典|リスク|証明の階段|確認済み|残す先|ペア|つながり"
    r"|(?i:recommended|recommendation|evidence|facts?|reasons?|basis|sources?|risk|proof|cleared|record(?:ed)? (?:to|in)|write[- ]?back to|pair))\b[^:\n：]*[:：]"
)
_DELIM_RE = re.compile(r"^\s*-{3,}(?:\s+[^|\n]*)?\s*$")
GRANT = "python3 -B <プラグインのルート>/scripts/yt.py approval grant --from-board <項目ファイル.json>"

Obj = Dict[str, object]
PrMetaFetcher = Optional[Callable[..., Dict[str, str]]]
CiChecker = Optional[Callable[..., Optional[bool]]]
DiffChecker = Optional[Callable[..., bool]]


def _one_line(val: object) -> str:
    return " ".join(str(val or "").split())


def _fail(msg: str) -> None:
    sys.exit(_one_line(msg))


# ---- choiceBindings（board-guard・board writes・grant で共通の上流スキーマ） ----

def is_literal_delete_marker(val: object) -> bool:
    return isinstance(val, dict) and "__delete__" in val


def is_delete_tombstone(val: object) -> bool:
    return val is None or (isinstance(val, dict) and len(val) == 1 and val.get("__delete__") is True)


def strip_tombstones_dict(raw: object) -> Obj:
    if not isinstance(raw, dict) or is_delete_tombstone(raw):
        return {}
    return {str(k): (strip_tombstones_dict(v) if isinstance(v, dict) else v) for k, v in raw.items() if not is_delete_tombstone(v)}


def expand_choice_binding_ops(raw_b: object) -> Optional[List[Dict[str, str]]]:
    """選択肢 1 つの束縛を操作の並び（count 展開済み）にする。形が不正なら None。"""
    seq = [raw_b] if isinstance(raw_b, dict) else (raw_b if isinstance(raw_b, list) and raw_b else None)
    if not seq:
        return None
    ops: List[Dict[str, str]] = []
    for el in seq:
        if not isinstance(el, dict) or is_delete_tombstone(el):
            return None
        c = strip_tombstones_dict(el)
        act, tgt, cnt = c.get("action"), c.get("target"), c.get("count", 1)
        kind, value, when = c.get("kind", "post" if act == "external_post" else ""), c.get("value", ""), c.get("when", "")
        if act not in VALID_ACTIONS or not isinstance(tgt, str) or not tgt.strip() or not isinstance(value, str) or not isinstance(when, str):
            return None
        if isinstance(cnt, bool) or not isinstance(cnt, int) or not 1 <= cnt <= 50 or len(ops) + cnt > 50:
            return None
        if (
            (act == "external_post" and kind not in POST_KINDS)
            or (act == "deploy" and kind and kind not in DEPLOY_KINDS)
            or (act not in ("external_post", "deploy") and kind)
            or (kind in ("label", "reviewer", "reply", "aws-delete", "aws-deploy") and not value.strip())
            or (kind in DEPLOY_KINDS and (not AWS_TARGET_RE.fullmatch(tgt.strip()) or not [x.strip() for x in value.split(",") if x.strip()]))
            or (act == "deploy" and AWS_TARGET_RE.fullmatch(tgt.strip()) and kind not in DEPLOY_KINDS)
            or (kind == "reply" and not value.strip().isdigit())
            or (kind == "ready_for_review" and value.strip())
        ):
            return None
        if when and (act != "merge" or when not in WHEN_VALUES):
            return None
        ops.extend({"action": act, "target": tgt.strip(), "kind": kind, "value": value.strip(), "when": when} for _ in range(cnt))
    return ops


def choice_bindings_has_action(cb_val: object, act: str) -> bool:
    return any(op["action"] == act for v in strip_tombstones_dict(cb_val).values() for op in (expand_choice_binding_ops(v) or []))


def validate_choice_bindings(cb_val: object, choices: object = None, require_choices: bool = False, allow_all_deleted: bool = False) -> Optional[str]:
    if allow_all_deleted and is_delete_tombstone(cb_val):
        return None
    live = strip_tombstones_dict(cb_val) if isinstance(cb_val, dict) else {}
    if not live:
        return None if (isinstance(cb_val, dict) and cb_val and allow_all_deleted) else "choiceBindings は 1 件以上の {選択肢: {action, target[, count, kind, value, when]} または配列} を持つオブジェクトで指定してください"
    valid = {str(c).strip() for c in choices if str(c).strip()} if isinstance(choices, list) else set()
    if require_choices and not valid:
        return "choiceBindings を指定するときは choices に非空の選択肢配列を一緒に指定してください"
    for k, b in live.items():
        if valid and k not in valid:
            return f"choiceBindings のキー {k!r} が choices に含まれていません（choices の文字列と一致させてください）"
        if not expand_choice_binding_ops(b):
            return (f"choiceBindings[{k!r}] には action・非空 target と、任意で count（1〜50）・kind（external_post: {'/'.join(POST_KINDS)}、deploy の AWS 範囲束縛: {'/'.join(DEPLOY_KINDS)}。"
                    "label・reviewer・reply［返信先コメントの数値 ID］・aws-delete・aws-deploy［対象リソース名や ARN のカンマ区切り、target は aws:<profileまたは12桁アカウントID>］は value 必須、ready_for_review は value 不要）・when（merge のみ: ci-green）を持つオブジェクトか非空配列を指定してください")
    return None


# ---- 対象の正規化と、項目のスコープ ----

def norm_target(raw: str, action: str = "") -> str:
    """操作の対象を比較用の 1 つの文字列にする（owner/repo#N・owner/repo・slug@ref・/path@ref・ID）。"""
    s = (raw or "").strip().rstrip("/")
    m = PR_URL_RE.fullmatch(s) or ISSUE_URL_RE.fullmatch(s)
    if m:
        return f"{m.group(1)}/{m.group(2)}#{m.group(3)}".lower()
    if action == "force_push" and "@" in s:
        repo, _, ref = s.rpartition("@")
        ref = ref[11:] if ref.startswith("refs/heads/") else ref
        if not REF_RE.fullmatch(ref):
            return ""
        return (f"{repo.lower()}@{ref}" if SLUG_ONLY_RE.fullmatch(repo) else f"{os.path.realpath(os.path.expanduser(repo))}@{ref}")
    if s[:11].lower() == "gh-release:":  # タグは大文字と小文字を区別する
        return (s[:s.rindex(":")].lower() + s[s.rindex(":"):]) if GH_RELEASE_RE.fullmatch(s) else ""
    if s[:12].lower() == "gh-workflow:":  # ワークフローファイル名は大文字と小文字を区別する
        m_wf = GH_WORKFLOW_RE.fullmatch(s)
        return f"gh-workflow:{m_wf.group(1).lower()}:{s.split(':', 2)[2]}" if m_wf else ""
    if s[:4].lower() == "aws:":  # AWS プロファイル名・アカウント ID は大小文字を保持する
        return f"aws:{s[4:]}" if AWS_TARGET_RE.fullmatch(s) else ""
    if s.startswith(("/", "~", "./", "../")):
        return os.path.normcase(os.path.realpath(os.path.expanduser(s)))
    return s.lower()


def extract_item_scopes(item: dict, doc_id: str) -> Tuple[Set[str], Set[str]]:
    """項目が指す対象（url・links・work・本文の ID）と、主対象の GitHub 番号付き参照を返す。"""
    scopes: Set[str] = set()
    url = str(item.get("url") or "").strip().rstrip("/")
    primary = {f"{m.group(1)}/{m.group(2)}#{m.group(3)}".lower() for rx in (PR_URL_RE, ISSUE_URL_RE) for m in rx.finditer(url)}
    texts = [url, str(item.get("work") or "")] + [u for lk in (item.get("links") or []) for u in ((lk.get("url") if isinstance(lk, dict) else lk),) if isinstance(u, str)]
    for t in texts:
        scopes.add(norm_target(t))
        for rx in (PR_URL_RE, ISSUE_URL_RE):
            scopes.update(f"{m.group(1)}/{m.group(2)}#{m.group(3)}".lower() for m in rx.finditer(t))
        for gm in GH_REPO_URL_RE.finditer(t):
            slug = f"{gm.group(1)}/{re.sub(r'.git$', '', gm.group(2))}".lower()
            scopes.update((slug, f"gh-release:{slug}"))
        scopes.update(m.group(1).lower() for m in SLACK_URL_RE.finditer(t))
    repo = str(item.get("repo") or "").strip()
    if SLUG_ONLY_RE.fullmatch(repo):
        scopes.update((repo.lower(), f"gh-release:{repo.lower()}"))
    tail = doc_id.lower().partition("-")[2]  # ID は pr-<repo>-<番号> もあり、url と同じ PR を指すなら owner を読み違えないよう url に任せる
    m_id = None if (not SLUG_ONLY_RE.fullmatch(repo) or any(p.startswith(repo.lower() + "#") for p in primary)) and any(tail in (p.replace("/", "-").replace("#", "-"), p.partition("/")[2].replace("#", "-")) for p in primary) else BOARD_PR_ID_RE.match(doc_id)
    if m_id:
        slug = f"{m_id.group(1)}/{m_id.group(2)}".lower()
        scopes.update((slug, f"gh-release:{slug}", f"{slug}#{m_id.group(3)}"))
        primary = primary | {f"{slug}#{m_id.group(3)}"}
    elif doc_id.lower().startswith("issue-"):
        scopes.add(doc_id[6:].lower())
    m_sl = SLACK_DOC_RE.match(doc_id)
    if m_sl:
        scopes.add(m_sl.group(1).lower())
    blob = " ".join(texts + [str(item.get(k) or "") for k in ("title", "ask", "detail")] + [doc_id])
    scopes.update(m.group(1).lower() for m in SLACK_URL_RE.finditer(blob))
    scopes.update(x.lower() for x in SLACK_CHANNEL_ID_RE.findall(blob))
    scopes.update(x.lower() for x in LINEAR_ID_RE.findall(blob))
    scopes.update(x.lower() for x in EMAIL_RE.findall(blob))
    scopes.discard("")
    return scopes, primary


def _linear_team_grounded(item: Obj, team: str) -> bool:
    url, body = str(item.get("url") or ""), "\n".join(str(item.get(k) or "") for k in ("ask", "detail"))
    teams = {m.group(1).rstrip(".").lower() for m in re.finditer(r"https?://linear\.app/[^/\s]+/team/([A-Za-z0-9_.-]+)", url, re.I)}
    teams |= {m.group(1).rstrip(".").lower() for m in re.finditer(r"(?<![A-Za-z0-9_./-])linear-team:([A-Za-z0-9_.-]+)", body, re.I)}
    return team.lower() in teams


def _aws_value_grounded(item: Obj, key: str, raw_value: str) -> Optional[str]:
    blob = "\n".join(str(item.get(k) or "") for k in ("url", "title", "ask", "detail", "work"))
    acct_tok = key[4:] if key.startswith("aws:") else ""
    if acct_tok and acct_tok != "default" and acct_tok not in blob:
        return f"AWS 操作の対象アカウント／プロファイル（{acct_tok}）の根拠を項目の ask または detail に明記してください"
    tokens = [x.strip() for x in str(raw_value or "").split(",") if x.strip()]
    if not tokens:
        return "AWS 操作の value に対象リソース名または ARN を 1 つ以上書いてください"
    for tok in tokens:
        short = tok[5:].split("/", 1)[0] if tok.startswith("s3://") else (tok.split(":", 5)[5].rsplit("/", 1)[-1] if tok.startswith("arn:aws") and tok.count(":") >= 5 else tok)
        if tok not in blob and (not short or short not in blob):
            return f"AWS 操作の対象リソース（{tok}）の根拠を項目の ask または detail に明記してください"
    return None


def _check_item_target_scope(
    doc_id: str, item: Obj, act: str, raw_target: str, scope_known: bool = True, label: str = "", raw_value: str = "",
) -> Optional[str]:
    pfx = f"choiceBindings[{label!r}] の " if label else ""
    key = norm_target(raw_target, act)
    if not key:
        return f"{pfx}target を読めません（{_one_line(raw_target)}）。owner/repo#番号・owner/repo@ブランチ・linear-team:<KEY>・gh-release:owner/repo:サブコマンド:タグ・aws:<profileまたはアカウントID>・ID で書いてください"
    scopes, primary = extract_item_scopes(item, doc_id)
    local_doc = doc_id.startswith(("chat-", "note-"))
    if act == "merge" and not SLUG_NUM_RE.fullmatch(key):
        return f"{pfx}merge の target は owner/repo#番号 か PR の URL で書いてください（{_one_line(raw_target)}）"
    if act == "force_push":
        branch = str(item.get("headRefName") or item.get("branch") or "").strip()
        if branch and key.rpartition("@")[2] != branch:
            return f"{pfx}force_push のブランチ（{key.rpartition('@')[2]}）が項目のブランチ（{branch}）と違います"
        return None
    if key.startswith("aws:"):
        aws_err = _aws_value_grounded(item, key, raw_value) if scope_known else None
        return f"{pfx}{aws_err}" if aws_err else None
    if key.startswith("linear-team:"):
        return None if (not scope_known or _linear_team_grounded(item, key.split(":", 1)[1])) else f"{pfx}Linear チーム（{key}）の根拠（Team の URL か本文の {key}）を項目に書いてください"
    if key == "linear-workspace":
        blob = " ".join(str(item.get(k) or "") for k in ("url", "ask", "detail"))
        return None if (not scope_known or "linear-workspace" in blob.lower() or bool(re.search(r"https?://linear\.app/", blob, re.I))) else f"{pfx}Linear ワークスペース（linear-workspace）の根拠（Linear の URL か本文の linear-workspace）を項目に書いてください"
    if SLUG_NUM_RE.fullmatch(key) and primary and not local_doc and (key not in primary or len(primary) > 1):
        return f"{pfx}対象（{key}）が項目の主対象（{', '.join(sorted(primary))}）と違います。対象ごとに項目を分けてください"
    m_rel = GH_RELEASE_RE.fullmatch(key)
    m_wf = GH_WORKFLOW_RE.fullmatch(key)
    base_scope = m_rel.group(1) if m_rel else (m_wf.group(1) if m_wf else key.split("#")[0])
    if scope_known and scopes and not local_doc and key not in scopes and base_scope not in scopes and not os.path.isabs(key):
        return f"{pfx}target（{_one_line(raw_target)}）が項目の url・links・本文のどれとも結びつきません。対象の url か ID を項目に書いてください"
    return None


def _is_gh_exec_draft_op(o: Obj) -> bool:
    if o.get("action") != "external_post" or o.get("kind") not in REQ_DRAFT_KINDS:
        return False
    key = norm_target(str(o.get("target") or ""), "external_post")
    return bool(SLUG_NUM_RE.fullmatch(key) or (o.get("kind") == "post" and SLUG_ONLY_RE.fullmatch(key)))


def _check_choice_heading_drafts(item: Obj, cb_val: object, choices: object = None) -> Optional[str]:
    """detail の区切り見出し節と各選択肢の投稿・返信操作の対応が崩れていないか確かめる（#248・#258）。"""
    if str(item.get("column") or "you") in ("waiting", "done"):
        return None
    detail = str(item.get("detail") or "").strip()
    if not detail:
        return None
    live = strip_tombstones_dict(cb_val)
    all_choices = [str(c).strip() for c in (choices if isinstance(choices, list) else list(live.keys())) if str(c).strip()]
    _secs, _delim, labeled, labels = _draft_sections(detail)
    for k, b in live.items():
        ops_k = expand_choice_binding_ops(b) or []
        req_idx = [i for i, o in enumerate(ops_k) if o["action"] == "external_post" and o["kind"] in REQ_DRAFT_KINDS]
        gh_req_idx = [i for i, o in enumerate(ops_k) if _is_gh_exec_draft_op(o)]
        draft_idx = [i for i, o in enumerate(ops_k) if o["action"] == "external_post" and o["kind"] in OPT_DRAFT_KINDS]
        has_reply = any(o["action"] == "external_post" and o["kind"] == "reply" for o in ops_k)
        other = [c for c in all_choices if c != k]
        mine = [sec for lb, sec in zip(labels, labeled) if _ws(k) and _ws(k) in _ws(lb)]
        has_choice_headings = bool(labels) and (any(any(_ws(c) in _ws(lb) for c in other) for lb in labels) or bool(mine))
        if has_choice_headings:
            if req_idx and not _raw_drafts_of(mine, True)[0]:
                return (
                    f"detail の区切り見出し（--- ...）に他の選択肢名が含まれていますが、投稿を行う選択肢 {k!r} に対応する見出し節がありません。"
                    "選択肢ごとに見出し節を揃えるか、見出しから選択肢名を外してください"
                )
            eff_labeled, eff_secs = mine, mine
        else:
            eff_labeled, eff_secs = labeled, _secs
        if has_reply and (not _delim or not _raw_drafts_of(eff_secs, True)[0]):
            return f"choiceBindings[{k!r}] のスレッド返信（kind: 'reply'）には detail に --- 返信 --- … --- の区切り節で返信本文を書いてください"
        mapped_idx = draft_idx if (len(eff_labeled) >= 2 and len(eff_labeled) == len(draft_idx)) else (gh_req_idx if (len(eff_labeled) >= 2 and len(eff_labeled) == len(gh_req_idx)) else req_idx)
        if len(gh_req_idx) >= 2 and len(eff_labeled) not in (len(gh_req_idx), len(req_idx), len(draft_idx)):
            return (
                f"choiceBindings[{k!r}] に GitHub の投稿・返信操作が {len(gh_req_idx)} 件ありますが、detail の見出し付き区切り節（--- 見出し ---）が {len(eff_labeled)} 節です。"
                "操作ごとに見出し付きの区切り節を同数並べてください"
            )
        if len(eff_labeled) >= 2 and mapped_idx and len(eff_labeled) != len(mapped_idx):
            return (
                f"choiceBindings[{k!r}] の投稿・返信操作（{len(req_idx)} 件）と detail の見出し付き区切り節（{len(eff_labeled)} 節）の対応が決まりません。"
                "操作数と見出し節の数を揃えるか、選択肢ごとに見出しへ選択肢名を入れてください"
            )
        if len(eff_labeled) >= 2 and len(eff_labeled) == len(mapped_idx) and any(i in req_idx and not _raw_drafts_of([eff_labeled[pos]], True)[0] for pos, i in enumerate(mapped_idx)):
            return f"choiceBindings[{k!r}] に対応する detail の区切り節に本文が空の節があります。すべての投稿・返信節に本文を入れてください"
    return None


def validate_item_choice_bindings_scope(
    doc_id: str, item: Obj, cb_val: object, choices: object = None,
    require_choices: bool = False, allow_all_deleted: bool = False, scope_known: bool = True,
) -> Optional[str]:
    err = validate_choice_bindings(cb_val, choices=choices, require_choices=require_choices, allow_all_deleted=allow_all_deleted)
    if err:
        return err
    for k, b in strip_tombstones_dict(cb_val).items():
        for op in expand_choice_binding_ops(b) or []:
            err = _check_item_target_scope(
                (doc_id or "").strip(), item, op["action"], op["target"],
                scope_known=scope_known, label=k, raw_value=op.get("value", ""),
            )
            if err:
                return err
    return _check_choice_heading_drafts(item, cb_val, choices=choices)


# ---- 下書き（承認した文面） ----

def _ws(s: str) -> str:
    return re.sub(r"\s+", " ", str(s or "")).strip()


def _draft_sections(detail: str) -> Tuple[List[str], bool, List[str], List[str]]:
    """detail から投稿文の節を取り出す（区切り行で囲まれていればその中だけ）。戻り値: 節・区切りの有無・ラベル付き節・その見出し。"""
    kept = [ln for ln in str(detail or "").replace("\r\n", "\n").split("\n") if not _META_LINE_RE.match(ln)]
    d_idx = [i for i, ln in enumerate(kept) if _DELIM_RE.match(ln)]
    lbl = [i for i in d_idx if re.match(r"^\s*-{3,}\s+\S", kept[i])]
    if len(lbl) >= 2:
        secs = []
        for pos, st in enumerate(lbl):
            nx = lbl[pos + 1] if pos + 1 < len(lbl) else len(kept)
            inner = [d for d in d_idx if st < d < nx]
            secs.append("\n".join(kept[st + 1 : (inner[-1] if inner else nx)]).strip())
        return secs, True, secs, [kept[i].strip().lstrip("-").strip() for i in lbl]
    if len(lbl) == 1:
        end = d_idx[-1] if d_idx[-1] > lbl[0] else len(kept)
        sec_one = "\n".join(kept[lbl[0] + 1 : end]).strip()
        return [sec_one], True, [sec_one], [kept[lbl[0]].strip().lstrip("-").strip()]
    if len(d_idx) >= 2:
        return ["\n".join(kept[d_idx[0] + 1 : d_idx[-1]]).strip()], True, [], []
    return ["\n".join(kept).strip()], False, [], []


_TITLE_LABEL_RE = re.compile(r"^(?:題名|件名|タイトル|(?i:title|subject))\s*[:：]\s*")


def _strip_title_label(line: str) -> str:
    s = _ws(line)
    cleaned = _ws(_TITLE_LABEL_RE.sub("", s, count=1))
    return cleaned or s


def _raw_drafts_of(secs: List[str], delimited: bool) -> Tuple[List[str], List[List[str]]]:
    """yt.py exec 用に改行を保持した下書きと [題名, 本文] の組を返す。"""
    blocks: List[str] = []
    pairs: List[List[str]] = []
    for sec in secs:
        parts = [sec] + ([] if delimited else re.split(r"\n\s*\n", sec))
        for p in parts:
            s = p.strip()
            if s and s not in blocks:
                blocks.append(s)
        sp = re.split(r"\n\s*\n", sec.strip(), maxsplit=1)
        sp = sp if len(sp) == 2 else sec.strip().split("\n", 1)
        if len(sp) == 2 and _ws(sp[0]) and sp[1].strip():
            clean_t = _strip_title_label(sp[0])
            pair = [clean_t, sp[1].strip()]
            if pair not in pairs:
                pairs.append(pair)
    return blocks, pairs


def _kind_value_matches(op: Obj, kind: str, parts: Optional[List[str]]) -> bool:
    """停止ゲートが読んだ操作の種類（kind）と構造値（ラベル・レビュアー・close 理由）が記録と一致するか（文面は照合しない）。"""
    if op["action"] != "external_post":
        return True
    if parts is None or kind != op["kind"]:
        return False
    split: Dict[str, List[str]] = {"T": [], "B": [], "S": [], "C": []}
    for p in parts:
        tag, val = (p[0], p[2:]) if (len(p) > 1 and p[1] == ":" and p[0] in split) else ("B", p)
        if _ws(val):
            split[tag].append(_ws(val))
    if kind in ("label", "reviewer", "reply"):
        want = {x.strip().lstrip("@").lower() for x in str(op["value"]).split(",") if x.strip()}
        got = {x.strip().lstrip("@").lower() for b in split["B"] for x in b.split(",") if x.strip()}
        return not split["T"] and got == want
    if (split["S"] or (kind == "close" and op["value"])) and (not op["value"] or {s.lower() for s in split["S"]} != {str(op["value"]).lower()}):
        return False
    return True


# ---- 記録の保存 ----

@contextmanager
def _lock(adir: str, deadline: Optional[float] = None) -> Iterator[None]:
    os.makedirs(adir, mode=0o700, exist_ok=True)
    with open(os.path.join(adir, ".approval.lock"), "a+", encoding="utf-8") as lf:
        while True:
            try:
                fcntl.flock(lf.fileno(), fcntl.LOCK_EX | (fcntl.LOCK_NB if deadline else 0))
                break
            except BlockingIOError:
                if time.monotonic() >= (deadline or 0):
                    raise TimeoutError("approval lock deadline exceeded")
                time.sleep(0.01)
        try:
            yield
        finally:
            fcntl.flock(lf.fileno(), fcntl.LOCK_UN)


def _write(path: str, data: Obj) -> None:
    fd, tmp = tempfile.mkstemp(prefix=".appr.", suffix=".tmp", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=1)
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def _records(adir: str) -> Iterator[Tuple[str, Obj]]:
    for fn in sorted(os.listdir(adir)) if os.path.isdir(adir) else []:
        if fn.endswith(".json"):
            p = os.path.join(adir, fn)
            try:
                with open(p, encoding="utf-8") as f:
                    rec = json.load(f)
            except (OSError, ValueError):
                continue
            if isinstance(rec, dict) and isinstance(rec.get("ops"), list):
                yield p, rec


def _tombstone(rec_path: str) -> None:
    """消した記録の返事から、もう一度記録を作らせないための印（.used）を残す。"""
    with open(rec_path[: -len(".json")] + ".used", "w", encoding="utf-8") as f:
        f.write(str(int(time.time())))


def item_digest(item: Obj) -> str:
    """人が返事をした対象の版（ask・detail・choices・choiceBindings）のハッシュ。"""
    payload = {k: (strip_tombstones_dict(item.get(k)) if k == "choiceBindings" else (str(item.get(k) or "").strip() if k != "choices" else item.get(k) or []))
               for k in ("ask", "detail", "choices", "choiceBindings")}
    return hashlib.sha256(json.dumps(payload, ensure_ascii=False, sort_keys=True).encode("utf-8")).hexdigest()[:16]


def _reply_token(item: Obj) -> List[str]:
    return [str(item.get(k) or "").strip() for k in ("repliedAt", "replyId", "reply")]


def _snapshot() -> Tuple[Optional[Obj], float]:
    """board pending / read_db が保存したボードの写し。まだ無ければ None（空のボードは {}）。"""
    bid = resolve_board_id()
    p = board_items_cache_path(bid) if bid else ""
    try:
        with open(p, encoding="utf-8") as f:
            snap = json.load(f)
        return (snap if isinstance(snap, dict) else None), os.path.getmtime(p)
    except (OSError, ValueError):
        return None, 0.0


def _handled_watermarks() -> Dict[str, str]:
    bid = resolve_board_id()
    p = board_handled_cache_path(bid) if bid else ""
    try:
        with open(p, encoding="utf-8") as f:
            raw = json.load(f)
        return {str(k): str(v) for k, v in raw.items() if isinstance(k, str) and isinstance(v, str) and v.strip()} if isinstance(raw, dict) else {}
    except (OSError, ValueError):
        return {}


def _kept_waiting_ci(rec: Obj, cur: Optional[Obj]) -> bool:
    return (
        (not isinstance(cur, dict) or cur.get("column") != "done")
        and any(op.get("state") != DONE and op.get("when") == "ci-green" for op in rec.get("ops") or [])  # type: ignore[union-attr]
    )


def _still_valid(rec: Obj, snap: Optional[Obj], snap_mtime: float) -> bool:
    """最新のボード（写しと handledAt 水位）で、返事が取り消されず処理完了・書き換えもされていないか。"""
    if rec.get("revoked"):
        return False
    item_key = str(rec.get("item") or "")
    rec_rep = rec.get("reply")
    rec_ra = str(rec_rep[0] or "") if isinstance(rec_rep, list) and rec_rep else ""
    cur = snap.get(item_key) if isinstance(snap, dict) else None
    wm_h = _handled_watermarks().get(item_key, "")
    if rec_ra and wm_h and not _is_after(rec_ra, wm_h) and not _kept_waiting_ci(rec, cur if isinstance(cur, dict) else None):
        return False
    if snap is None or snap_mtime < float(rec.get("createdAt") or 0):
        return True
    if not isinstance(cur, dict):
        return True
    if _reply_token(cur) != rec_rep or item_digest(cur) != rec.get("digest"):
        return False
    if not _unhandled(cur) and not _kept_waiting_ci(rec, cur):
        return False
    return True


def revoke_records(
    doc_ids: Optional[List[str]] = None,
    active: Optional[Dict[str, Obj]] = None,
    partial_active: Optional[Dict[str, Obj]] = None,
    handled_watermarks: Optional[Dict[str, str]] = None,
) -> int:
    """記録を消す: doc_ids は書き換えた項目。active / partial_active / handled_watermarks では、返事か版が変わった項目・消えた項目・
    handledAt が追いついた項目（夜間 ci-green 待ちを除く）の記録を消す。実行中の操作がある記録は失効の印だけ付ける。"""
    adir, dids, n = approval_dir(), set(doc_ids or []), 0
    if not os.path.isdir(adir):
        return 0
    wms = dict(_handled_watermarks())
    if handled_watermarks:
        wms.update({str(k): str(v) for k, v in handled_watermarks.items() if v})
    try:
        with _lock(adir, deadline=time.monotonic() + 3.0):
            for p, rec in _records(adir):
                item_key = str(rec.get("item"))
                cur = active.get(item_key) if active is not None else None
                pcur = partial_active.get(item_key) if (partial_active is not None and item_key in partial_active) else None
                eff_cur = pcur if isinstance(pcur, dict) else (cur if isinstance(cur, dict) else None)
                rec_rep = rec.get("reply")
                rec_ra = str(rec_rep[0] or "") if isinstance(rec_rep, list) and rec_rep else ""
                wm_h = wms.get(item_key, "")
                states = {op.get("state") for op in rec["ops"]}
                handled_done = not _kept_waiting_ci(rec, eff_cur)
                stale = (
                    item_key in dids
                    or (bool(rec_ra and wm_h) and not _is_after(rec_ra, wm_h) and handled_done)
                    or (active is not None and (
                        not isinstance(cur, dict) or _reply_token(cur) != rec_rep or item_digest(cur) != rec.get("digest")
                        or (not _unhandled(cur) and handled_done)
                    ))
                    or (isinstance(pcur, dict) and (
                        _reply_token(pcur) != rec_rep or item_digest(pcur) != rec.get("digest")
                        or (not _unhandled(pcur) and handled_done)
                    ))
                )
                if stale and RUNNING not in states:
                    _tombstone(p)
                    os.unlink(p)
                    n += 1
                elif stale and not rec.get("revoked"):
                    rec["revoked"] = True
                    _write(p, rec)
                    n += 1
    except TimeoutError:
        return n
    return n


# ---- grant: ボードの返事 → 記録 ----

def _load_json(path: str) -> Obj:
    try:
        with open(path, encoding="utf-8") as f:
            raw = json.load(f)
    except (OSError, ValueError) as e:
        _fail(f"ボード項目を読めません（{e}）。read_db で書き出した項目の JSON ファイルか書き出しフォルダを --from-board に渡すと通ります。")
    if not isinstance(raw, dict):
        _fail("ボード項目の形が不正です。read_db で書き出した項目の JSON ファイルを --from-board に渡すと通ります。")
    return raw


def _unwrap(raw: Obj, path: str = "", fallback: str = "") -> Tuple[Obj, str]:
    item = raw.get("data") if isinstance(raw.get("data"), dict) else raw
    doc = str(item.get("id") or item.get("doc_id") or raw.get("doc_id") or fallback or os.path.splitext(os.path.basename(path))[0]).strip()
    return item, doc


def _epoch(val: str) -> Optional[float]:
    try:
        return datetime.datetime.fromisoformat(val.strip().replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def _is_after(a_iso: str, b_iso: str) -> bool:
    if not a_iso or not b_iso:
        return bool(a_iso)
    a, b = _epoch(a_iso), _epoch(b_iso)
    return (a > b) if (a is not None and b is not None) else a_iso > b_iso


def _unhandled(item: Obj) -> bool:
    return _is_after(str(item.get("repliedAt") or ""), str(item.get("handledAt") or ""))


def _resolve_item(src: str, board_item: str) -> Tuple[Obj, str, str]:
    src, bi = os.path.expanduser(src.strip()), board_item.strip()
    bi = bi[:-5] if bi.endswith(".json") else bi
    if os.path.isfile(src):
        item, doc = _unwrap(_load_json(src), src)
        return item, doc, src
    if os.path.isdir(src):
        files = [os.path.join(d, fn) for d in (os.path.join(src, "items"), src) if os.path.isdir(d) for fn in sorted(os.listdir(d)) if fn.endswith(".json") and not fn.startswith("_")]
        cands = []
        for p in files:
            try:
                item, doc = _unwrap(_load_json(p), p)
            except SystemExit:
                continue
            if (bi and doc == bi) or (not bi and _unhandled(item) and strip_tombstones_dict(item.get("choiceBindings"))):
                cands.append((item, doc, p))
        if len(cands) == 1:
            return cands[0]
        if bi or not cands:
            _fail(f"書き出しフォルダに{'項目 ' + bi if bi else '返事のある操作つき項目'}がありません。read_db で書き出し直すか、正しい項目 ID を --board-item に渡すと通ります。")
        _fail(f"書き出しフォルダに返事のある項目が {len(cands)} 件あります（{', '.join(c[1] for c in cands[:5])}）。--board-item <項目ID> で 1 つ選ぶと通ります。")
    _fail(f"ボード項目のファイルまたは書き出しフォルダが見つかりません（{src}）。read_db で書き出した項目の JSON ファイル（または書き出しフォルダと --board-item <項目ID>）を --from-board に渡すと通ります。")
    raise AssertionError


def _merge_op_fields(op: Obj, item: Obj, entry: Obj, pr_meta_fetcher: PrMetaFetcher, diff_checker: DiffChecker = None) -> None:
    state = str(entry["state"]) if "state" in entry else str(item.get("state") or "")
    sha_cands = [state.split(":", 1)[0].strip()] + ([] if entry else [str(item.get("headRefOid") or "").strip()])
    board_sha = next((x.lower() for x in sha_cands if FULL_HEX_OID_RE.fullmatch(x)), "")
    if not board_sha:
        _fail(f"マージの項目に 40 桁の head SHA（state か headRefOid）がありません（{op['target']}）。state に SHA を入れて項目を出し直し、選んでもらうと通ります。")
    owner, repo, num = SLUG_NUM_RE.fullmatch(str(op["key"])).groups()  # type: ignore[union-attr]
    meta = pr_meta_fetcher(owner, repo, num, timeout=6.0) if pr_meta_fetcher else {}
    if isinstance(meta, dict) and meta.get("baseRepo") and str(meta["baseRepo"]).lower() != f"{owner}/{repo}":
        _fail(f"PR の base リポジトリ（{meta['baseRepo']}）が対象（{owner}/{repo}）と違います。{meta['baseRepo']}#{num} を対象にした項目で選ぶと通ります。")
    meta = meta if isinstance(meta, dict) else {}
    state_parts = state.split(":")
    state_base = state_parts[1].strip() if len(state_parts) >= 2 else ""
    board_base = str(entry.get("baseRefName") or state_base or ("" if entry and state_base else item.get("baseRefName")) or "").strip()
    if board_base and meta.get("baseRef") and str(meta["baseRef"]) != board_base:
        _fail(f"{op['key']} のマージ先（{meta['baseRef']}）がボードで選んだ時点（{board_base}）と違います。項目を出し直して選び直してもらうと通ります。")
    eff_base = board_base or str(meta.get("baseRef") or "")
    cur = str(meta.get("headSha") or "").lower()
    if FULL_HEX_OID_RE.fullmatch(cur) and cur != board_sha:
        bsha = str(meta.get("baseSha") or "")
        if not (callable(diff_checker) and eff_base and diff_checker(owner, repo, num, eff_base, board_sha, cur, timeout=6.0, base_sha=bsha) is True):
            _fail(f"{op['key']} の現在の head（{cur[:12]}）がボードで選んだ時点の state（{board_sha[:12]}）から変わっています（base 取り込み以外の差分変化または未検証）。最新の state で項目を出し直して選び直してもらうと通ります。")
    op["headSha"], op["baseRef"] = board_sha, eff_base
    flags = [f for k, f in (("allowSquash", "--squash"), ("allowMerge", "--merge"), ("allowRebase", "--rebase")) if str(meta.get(k)) == "true"]
    op["command"] = f"gh pr merge {num} -R {owner}/{repo}{' ' + flags[0] if flags else ''} --match-head-commit {cur if FULL_HEX_OID_RE.fullmatch(cur) else board_sha}"


def cmd_grant(args: argparse.Namespace, pr_meta_fetcher: PrMetaFetcher = None, diff_checker: DiffChecker = None) -> int:
    item, doc, _path = _resolve_item(args.from_board, args.board_item)
    reply, note = str(item.get("reply") or "").strip(), str(item.get("replyNote") or "").strip()
    if not _unhandled(item):
        _fail(f"{doc} にまだ進めていない返事（repliedAt が handledAt より後）がありません。ボードで選択肢を選んで保存してもらうと通ります。")
    choices = item.get("choices") if isinstance(item.get("choices"), list) else []
    ops_raw = expand_choice_binding_ops(strip_tombstones_dict(item.get("choiceBindings")).get(reply)) if reply in choices and reply not in ("やらない", "済んだ") else None
    if not ops_raw:
        _fail(f"{doc} の返事「{reply or '未選択'}」は操作に結びついていません。choiceBindings に操作を書いた選択肢をボードで選んでもらうと通ります。")
    err = validate_item_choice_bindings_scope(doc, item, item.get("choiceBindings"), choices=choices, require_choices=True)
    if err:
        _fail(f"{doc}: {err}")
    rid_reply = _reply_token(item)
    entry = next((h for h in reversed(item.get("replies") or []) if isinstance(h, dict) and (
        (rid_reply[1] and h.get("replyId") == rid_reply[1]) or (not rid_reply[1] and h.get("repliedAt") == rid_reply[0]))), {})
    changed = [k for k in ("detail", "choices") if k in entry and (_ws(json.dumps(entry[k], ensure_ascii=False)) != _ws(json.dumps(item.get(k), ensure_ascii=False)) if k == "choices" else _ws(entry[k]) != _ws(item.get(k)))]
    if changed or (entry.get("askVersion") and item.get("askVersion") and entry["askVersion"] != item["askVersion"]):
        _fail(f"{doc} は返事のあとに{'・'.join(changed) or '質問'}が書き換えられています。ボードで最新の内容に選び直してもらうと通ります。")
    wm_h = _handled_watermarks().get(doc, "")
    if wm_h and not _is_after(rid_reply[0], wm_h):
        _fail(f"最新のボードでは {doc} の返事がすでに進め済みです。ボードで新しく選び直してもらうと通ります。")
    snap, snap_mtime = _snapshot()
    cur_snap = snap.get(doc) if snap is not None else None
    if isinstance(cur_snap, dict):
        snap_r, snap_h = str(cur_snap.get("repliedAt") or ""), str(cur_snap.get("handledAt") or "")
        file_mt = os.path.getmtime(_path) if (_path and os.path.exists(_path)) else 0.0
        stale_file = (
            (bool(snap_h) and not _is_after(rid_reply[0], snap_h))
            or (bool(snap_r) and (_is_after(snap_r, rid_reply[0]) or (not _is_after(rid_reply[0], snap_r) and _reply_token(cur_snap) != rid_reply)))
            or (not snap_r and snap_mtime > file_mt + 0.001)
        )
        if stale_file:
            _fail(f"最新のボードでは {doc} の返事が取り消された・変わった・進め済みのどれかです。read_db で読み直し、必要ならボードで選び直してもらうと通ります。")
    secs, delimited, labeled, labels = _draft_sections(str(item.get("detail") or ""))
    eff_secs = secs
    all_raw_drafts = _raw_drafts_of(secs, delimited)
    req_idx = [i for i, o in enumerate(ops_raw) if o["action"] == "external_post" and o["kind"] in REQ_DRAFT_KINDS]
    gh_req_idx = [i for i, o in enumerate(ops_raw) if _is_gh_exec_draft_op(o)]
    draft_idx = [i for i, o in enumerate(ops_raw) if o["action"] == "external_post" and o["kind"] in OPT_DRAFT_KINDS]
    # 見出しに選択肢の文字列を書いた節があれば、選んだ選択肢の節だけを文面にする（ほかの選択肢の下書きは使わない）
    other = [str(c).strip() for c in choices if str(c).strip() and str(c).strip() != reply]
    mine = [sec for lb, sec in zip(labels, labeled) if _ws(reply) and _ws(reply) in _ws(lb)]
    if any(any(_ws(c) in _ws(lb) for c in other) for lb in labels) or mine:
        labeled, eff_secs, all_raw_drafts = mine, mine, _raw_drafts_of(mine, True)
        if not all_raw_drafts[0] and req_idx:
            _fail(f"{doc} の detail の見出し（--- ...）に他の選択肢名が含まれているため、選んだ「{reply}」の下書きが 0 件になりました。見出しを選択肢ごとに揃えて項目を出し直すと通ります。")
    if any(o["action"] == "external_post" and o["kind"] == "reply" for o in ops_raw) and (not delimited or not all_raw_drafts[0]):
        _fail(f"{doc} のスレッド返信（kind: 'reply'）には detail に --- 返信 --- … --- の区切り節で返信本文を書いて項目を出し直すと通ります。")
    mapped_idx = draft_idx if (len(labeled) >= 2 and len(labeled) == len(draft_idx)) else (gh_req_idx if (len(labeled) >= 2 and len(labeled) == len(gh_req_idx)) else req_idx)
    if len(gh_req_idx) >= 2 and len(labeled) not in (len(gh_req_idx), len(req_idx), len(draft_idx)):
        _fail(f"{doc} の選んだ「{reply}」には GitHub の投稿・返信が {len(gh_req_idx)} 件ありますが、detail の見出し付き区切り節が {len(labeled)} 節しかありません。操作ごとに見出し節（--- 見出し ---）を揃えて項目を出し直すと通ります。")
    if len(labeled) >= 2 and mapped_idx and len(labeled) != len(mapped_idx):
        _fail(f"{doc} の detail に下書きの節が {len(labeled)} つあり、選んだ「{reply}」の投稿・返信 {len(req_idx)} 件とどれが対応するか決まりません。節の見出し（--- の行）に選択肢の文字列を書くか、選択肢ごとに項目を分けると通ります。")
    per_op = len(labeled) >= 2 and len(labeled) == len(mapped_idx)
    if per_op and any(i in req_idx and not _raw_drafts_of([labeled[pos]], True)[0] for pos, i in enumerate(mapped_idx)):
        _fail(f"{doc} の detail の区切り節に本文が空の節があります。すべての投稿・返信節に本文を入れて項目を出し直すと通ります。")
    ops: List[Obj] = []
    for i, o in enumerate(ops_raw):
        if per_op and i in mapped_idx:
            sec_i = [labeled[mapped_idx.index(i)]]
            raw_drafts, raw_pairs = _raw_drafts_of(sec_i, True)
        elif (
            (o["action"] == "deploy" and not delimited)
            or (o["action"] == "external_post" and o["kind"] in NO_DRAFT_KINDS)
            or (o["action"] == "external_post" and o["kind"] in ("approve", "close") and (not delimited or not all_raw_drafts[0] or (req_idx and len(eff_secs) <= len(req_idx))))
        ):
            raw_drafts, raw_pairs = [], []
        else:
            raw_drafts, raw_pairs = all_raw_drafts
        op: Obj = dict(o, n=i + 1, key=norm_target(o["target"], o["action"]), state=PENDING,
                                     rawDrafts=raw_drafts, rawPairs=raw_pairs,
                                     title="" if len(ops_raw) > 1 else _ws(item.get("title")))
        if o["action"] == "merge":
            _merge_op_fields(op, item, entry, pr_meta_fetcher, diff_checker=diff_checker)
        ops.append(op)
    rid = hashlib.sha256("\0".join([doc] + rid_reply).encode("utf-8")).hexdigest()[:16]
    adir = approval_dir()
    path = os.path.join(adir, f"{rid}.json")
    with _lock(adir):
        if os.path.isfile(path[: -len(".json")] + ".used"):
            _fail(f"{doc} のこの返事は、使い終わったか項目の書き換え・取り消しで失効しています。もう一度行うなら、ボードで選び直してもらうと通ります。")
        if not os.path.isfile(path):
            rec_data: Obj = {"id": rid, "item": doc, "reply": rid_reply, "digest": item_digest(item), "createdAt": time.time(), "ops": ops}
            if str(item.get("url") or "").strip():
                rec_data["url"] = str(item.get("url") or "").strip()
            if note:
                rec_data["evidenceNote"] = note
            prior_notes: List[str] = []
            for rep_e in (item.get("replies") or []) if isinstance(item.get("replies"), list) else []:
                if isinstance(rep_e, dict):
                    pn = str(rep_e.get("replyNote") or "").strip()
                    if pn and pn != note and pn not in prior_notes:
                        prior_notes.append(pn)
            if prior_notes:
                rec_data["priorEvidenceNotes"] = prior_notes
            _write(path, rec_data)
        rec = next((r for p, r in _records(adir) if p == path), {"ops": ops})
    out: Obj = {"granted": rid, "item": doc, "ops": [{k: op.get(k) for k in ("n", "action", "target", "kind", "value", "when", "state", "command") if op.get(k)} for op in rec["ops"]]}  # type: ignore[union-attr]
    if note:
        out["replyNote"] = note
    print(json.dumps(out, ensure_ascii=False))
    return 0


# ---- 停止ゲートからの照合と、実行状態の遷移 ----

def _transcript_outcome(tp: str, tool_use_id: str) -> str:
    """別の実行が使った tool_use の結果: executed / pretool_blocked / none。"""
    if not tp or not tool_use_id or not os.path.isfile(tp):
        return "none"
    try:
        with open(tp, encoding="utf-8", errors="replace") as f:
            for line in f:
                if tool_use_id not in line or '"tool_result"' not in line:
                    continue
                try:
                    e = json.loads(line)
                except ValueError:
                    continue
                for blk in ((e.get("message") or {}).get("content") or []) if isinstance(e, dict) else []:
                    if isinstance(blk, dict) and blk.get("type") == "tool_result" and blk.get("tool_use_id") == tool_use_id:
                        txt = blk.get("content") if isinstance(blk.get("content"), str) else json.dumps(blk.get("content"), ensure_ascii=False)
                        if not blk.get("is_error"):
                            return "executed"
                        if txt.lstrip().startswith("PreToolUse:"):
                            return "pretool_blocked"
    except OSError:
        pass
    return "none"


def _merge_check(op: Obj, cmd_sha: str, fetchers: Obj, deadline: float) -> Optional[str]:
    """マージの現在の head・base・--match-head-commit を確かめる（base 取り込みで head が進んだ場合は 3-dot 正規化 diff 不変＋CI 緑を要求）。"""
    op_sha = str(op.get("headSha") or "").lower()
    if not FULL_HEX_OID_RE.fullmatch(op_sha):
        return f"{op['key']} の承認記録に有効な head SHA がありません。state に SHA を入れて項目を出し直し、選んでもらうと通ります。"
    owner, repo, num = SLUG_NUM_RE.fullmatch(str(op["key"])).groups()  # type: ignore[union-attr]
    meta_f, ci_f, diff_f = fetchers.get("meta"), fetchers.get("ci"), fetchers.get("diff_ok")
    rem = lambda: max(0.2, deadline - time.monotonic())
    meta = meta_f(owner, repo, num, timeout=min(4.0, rem())) if callable(meta_f) else {}
    head = str((meta or {}).get("headSha") or "").lower()
    if not head:
        return f"GitHub から {op['key']} の現在の head を読めませんでした。通信を確かめて同じコマンドを再実行すると通ります。"
    if op.get("baseRef") and meta.get("baseRef") and str(meta["baseRef"]) != str(op["baseRef"]):
        return f"{op['key']} のマージ先（{meta['baseRef']}）がボードで選んだ時点（{op['baseRef']}）と違います。項目を出し直して選び直してもらうと通ります。"
    if cmd_sha != head:
        return f"--match-head-commit（{cmd_sha[:12]}）が {op['key']} の現在の head（{head[:12]}）と違います。現在の head（{head}）を指定するか `yt.py exec` で実行すると通ります。"
    if head != op_sha:
        bref = str(op.get("baseRef") or meta.get("baseRef") or "")
        bsha = str(meta.get("baseSha") or "")
        if not (callable(diff_f) and bref and diff_f(owner, repo, num, bref, op_sha, head, timeout=min(5.0, rem()), base_sha=bsha) is True):
            return f"{op['key']} の現在の head（{head[:12]}）がボードで選んだ時点（{op_sha[:12]}）から変わっています（base 取り込み以外の差分変化）。最新の state で項目を出し直して選び直してもらうと通ります。"
        if not (callable(ci_f) and ci_f(owner, repo, num, timeout=min(4.0, rem())) is True):
            return f"{op['key']} は base 取り込み後の head（{head[:12]}）で CI がまだ緑ではありません。必須チェック・plan がすべて緑になってから同じコマンドを再実行すると通ります。"
    if op.get("when") == "ci-green" and not (callable(ci_f) and ci_f(owner, repo, num, timeout=min(4.0, rem())) is True):
        return f"{op['key']} の CI がまだ緑ではありません（夜間委任の条件）。CI が通ってから同じコマンドを再実行すると通ります。"
    return None


def _aws_resource_one_matches(got: str, approved: Set[str]) -> bool:
    if got in approved:
        return True
    if got.startswith("s3://"):
        rest = got[5:]
        bkt = rest.split("/", 1)[0]
        for v in approved:
            if v == bkt or v == f"s3://{bkt}":
                return True
            if v.startswith("s3://") and v.endswith("/") and got.startswith(v):
                return True
        return False
    if "/" in got and not got.startswith("arn:aws"):
        c_part, s_part = got.split("/", 1)
        if c_part in approved and s_part in approved:
            return True
    if got.startswith("arn:aws") and got.count(":") >= 5:
        res_part = got.split(":", 5)[5]
        cands = {res_part.rsplit("/", 1)[-1], res_part.rsplit(":", 1)[-1]}
        if res_part.startswith("stack/") and res_part.count("/") >= 2:
            cands.add(res_part.split("/", 2)[1])
        return bool(cands & approved)
    return False


def _aws_account_matches(op_key: str, hit: Obj) -> bool:
    if not op_key.startswith("aws:"):
        return False
    want = op_key[4:]
    prof = str(hit.get("awsProfile") or "default")
    prof_acct = str(hit.get("awsProfileAccount") or "")
    arn_accts = [str(a) for a in (hit.get("awsArnAccounts") or []) if str(a)]
    if re.fullmatch(r"\d{12}", want):
        if prof_acct and prof_acct != want:
            return False
        if any(a != want for a in arn_accts):
            return False
        return bool(prof_acct == want or prof == want or (prof == "default" and arn_accts))
    if prof != want:
        return False
    if prof_acct and any(a != prof_acct for a in arn_accts):
        return False
    return True


def _aws_scope_matches(op: Obj, hit: Obj) -> Tuple[bool, str]:
    """AWS 範囲束縛（action=deploy, kind=aws-delete|aws-deploy）のアカウント・種類・対象リソースを検証する。"""
    op_kind = str(op.get("kind") or "")
    hit_kind = str(hit.get("postKind") or "")
    if op_kind != hit_kind:
        return False, f"操作の種類（{hit_kind or 'deploy'}）が承認（{op_kind}）と違います"
    if not _aws_account_matches(str(op.get("key") or ""), hit):
        return False, f"AWS アカウント／プロファイル（{hit.get('awsProfile') or 'default'}）が承認（{op.get('target')}）と違います"
    got_res = [str(r).strip() for r in (hit.get("awsResources") or []) if str(r).strip()]
    approved = {x.strip() for x in str(op.get("value") or "").split(",") if x.strip()}
    if not got_res or not approved:
        return False, "対象リソースを特定できません"
    outside = [r for r in got_res if not _aws_resource_one_matches(r, approved)]
    if outside:
        return False, f"対象リソース（{', '.join(outside)}）が承認された範囲（{op.get('value')}）の外です"
    return True, ""


def _op_satisfied_for_close(o: Obj) -> bool:
    if o.get("action") == "config_edit":
        return True
    if o.get("action") == "deploy" and o.get("kind") in DEPLOY_KINDS:
        return o.get("state") == DONE or int(o.get("runCount") or 0) >= 1
    return o.get("state") == DONE


def gate(hit: Obj, inv: str, tool_use_id: str, transcript_path: str, fetchers: Optional[Obj] = None, deadline: Optional[float] = None) -> Tuple[str, str]:
    """停止ゲートが読んだ操作 1 つを記録と照らし、('allow'|'deny'|'ask', 理由) を返す。allow のときは操作を実行中にする。"""
    adir, dl, fetchers = approval_dir(), deadline or time.monotonic() + 7.0, fetchers or {}
    action, kind, parts = str(hit["action"]), str(hit.get("postKind") or ""), hit.get("postParts")
    keys = {norm_target(str(t), action) for t in hit.get("targets") or []}
    merge = [json.loads(t[len("pr-merge-v1:"):]) for t in hit.get("targets") or [] if str(t).startswith("pr-merge-v1:")] if action == "merge" else []
    if merge:
        keys = {m[0] for m in merge}
    snap, snap_mtime = _snapshot()
    cands, near, last_reason = [], "", ""
    for p, rec in list(_records(adir)):
        if not _still_valid(rec, snap, snap_mtime):
            continue
        reply_live = not (snap is not None and isinstance(snap.get(str(rec.get("item"))), dict) and not _unhandled(snap[str(rec.get("item"))]))  # type: ignore[index]
        for op in rec["ops"]:
            if op.get("action") != action:
                continue
            op_kind = str(op.get("kind") or "")
            if action == "deploy" and (op_kind in DEPLOY_KINDS or kind in DEPLOY_KINDS):
                if op_kind not in DEPLOY_KINDS or not reply_live:
                    continue
                ok_aws, why_aws = _aws_scope_matches(op, hit)
                if not ok_aws:
                    if kind in DEPLOY_KINDS:
                        near = near or f"ボード項目 {rec['item']} の AWS 承認（{op_kind}: {op.get('target')} / {op.get('value')}）の範囲外です（{why_aws}）"
                    continue
                cands.append((p, int(op["n"])))
                continue
            if op.get("key") not in keys:
                continue
            if not _kind_value_matches(op, kind, parts if isinstance(parts, list) else None):
                if op.get("kind") == "close" and kind == "post" and op.get("state") in (PENDING, RUNNING):
                    near = near or (
                        f"ボード項目 {rec['item']} の承認は close のみです（独立したコメント投稿は別束縛）。"
                        "GitHub の Issue / PR は `yt.py exec` または `gh issue/pr close --comment` なら現在の close 承認 1 回で理由コメント付きで閉じられます"
                        "（Linear のメンションなし新規記録コメントは承認不要）"
                    )
                else:
                    near = near or f"ボード項目 {rec['item']} の承認（{op.get('kind') or action}）と、種類か値が違います"
                continue
            if merge and op.get("state") in (PENDING, RUNNING):
                why = _merge_check(op, next(m[1] for m in merge if m[0] == op["key"]), fetchers, dl)
                if why:
                    last_reason = why
                    continue
            cands.append((p, int(op["n"])))
    blocked = ""
    if cands:
        try:
            with _lock(adir, deadline=dl):
                for p, n in cands:
                    try:
                        with open(p, encoding="utf-8") as f:
                            rec = json.load(f)
                    except (OSError, ValueError):
                        continue
                    if rec.get("revoked"):
                        continue
                    op = rec["ops"][n - 1]
                    st = op.get("state")
                    # AWS 範囲束縛は返事が有効なあいだ承認範囲内の複数操作を回数・順序制限なしで通す（成功回数 runCount は PostToolUse で加算）
                    if op.get("action") == "deploy" and op.get("kind") in DEPLOY_KINDS:
                        if st == DONE:
                            blocked = blocked or f"ボード項目 {rec['item']} の操作 {n} は完了済みです。もう一度行うなら項目を出し直して選んでもらうと通ります。"
                            continue
                        act_invs = [str(x) for x in (op.get("activeInvs") or []) if str(x)]
                        if inv and inv not in act_invs:
                            act_invs.append(inv)
                        op["activeInvs"] = act_invs
                        op["lastAt"] = time.time()
                        _write(p, rec)
                        return "allow", f"ボード項目 {rec['item']} の AWS 範囲承認（操作 {n}）で実行します。"
                    # 閉じる操作（kind=close）は、同じ選択肢の前の操作（起票など）がすべて済んでから実行する
                    first = next((o for o in rec["ops"][: n - 1] if not _op_satisfied_for_close(o)), None) if op.get("kind") == "close" else None
                    if first is not None and st == PENDING:
                        blocked = blocked or (f"ボード項目 {rec['item']} の操作 {n} の前に、操作 {first['n']}（{first['action']} {first['target']}）が{'未実行' if first.get('state') == PENDING else '実行中か結果不明'}です。"
                                              "前の操作を済ませてから実行すると通ります（結果不明なら送信先を読み直して `yt.py approval resolve` を実行）。")
                        continue
                    if st == RUNNING and op.get("inv") != inv:
                        out = _transcript_outcome(str(op.get("tp") or ""), str(op.get("tu") or ""))
                        st = PENDING if out == "pretool_blocked" else (DONE if out == "executed" else RUNNING)
                        op["state"] = st
                        _write(p, rec)
                    if st == PENDING or (st == RUNNING and op.get("inv") == inv):
                        op.update(state=RUNNING, inv=inv, tu=tool_use_id, tp=transcript_path, at=time.time())
                        _write(p, rec)
                        return "allow", f"ボード項目 {rec['item']} の承認（操作 {n}）で実行します。"
                    if st in (RUNNING, UNKNOWN):
                        blocked = (f"ボード項目 {rec['item']} の操作 {n} は別の実行が使用中か結果不明です。送信先を読み直し、未実行なら "
                                   f"`yt.py approval resolve {rec['id']} --op {n} --not-done`、実行済みなら `--done` を実行すると通ります（使用中なら終わるのを待つ）。")
                    elif not blocked:
                        blocked = f"ボード項目 {rec['item']} の操作 {n} は実行済みです（承認は 1 回きり）。もう一度行うなら項目を出し直して選んでもらうと通ります。"
        except TimeoutError:
            blocked = "承認記録のロックを取れませんでした。少し待って同じコマンドを再実行すると通ります。"
    if blocked:
        return "deny", blocked
    if last_reason or near:
        return "deny", (last_reason or near + "。ボードで選んだ種類・値のとおりに直すか、項目を出し直して選び直してもらうと通ります。")
    tgt = str(hit.get("displayHint") or next(iter(sorted(keys)), "<対象>"))
    bind = {"action": action, "target": tgt}
    if action == "external_post" and kind not in ("", "post", "opaque"):
        bind["kind"] = kind
    elif action == "deploy" and kind in DEPLOY_KINDS:
        bind["kind"] = kind
        aws_res = [str(r) for r in (hit.get("awsResources") or []) if str(r)]
        bind["value"] = ",".join(aws_res) if aws_res else "<対象リソース名またはARN>"
    if kind in ("label", "reviewer", "reply") and parts:
        bind["value"] = ",".join(map(str, parts))
    return "ask", ((near + "。") if near else f"{hit.get('label') or action}（{tgt}）はボードで選ばれていません。") + (
        f"ボードの TODO に choiceBindings {json.dumps(bind, ensure_ascii=False)} の選択肢を載せ、選んで保存されたら `{GRANT}` で通ります（人がその場で許可するならこの確認で Yes）。")


def finish(inv: str, outcome: str, deadline: Optional[float] = None) -> int:
    """PostToolUse / PostToolUseFailure: 実行中の操作を done / pending / unknown にする。"""
    adir, n = approval_dir(), 0
    if not inv or not os.path.isdir(adir):
        return 0
    try:
        with _lock(adir, deadline=deadline or time.monotonic() + 5.0):
            for p, rec in _records(adir):
                changed = False
                for op in rec["ops"]:
                    if op.get("state") == RUNNING and op.get("inv") == inv:
                        op["state"] = outcome
                        n += 1
                        changed = True
                    elif op.get("action") == "deploy" and op.get("kind") in DEPLOY_KINDS and inv in (op.get("activeInvs") or []):
                        op["activeInvs"] = [x for x in (op.get("activeInvs") or []) if x != inv]
                        if outcome == DONE:
                            op["runCount"] = int(op.get("runCount") or 0) + 1
                        n += 1
                        changed = True
                if changed:
                    _write(p, rec)
    except TimeoutError:
        return n
    return n


def config_edit_approved(paths: List[str]) -> bool:
    """config_edit の記録（返事が有効なあいだ）が、編集するパスをすべて覆うか。"""
    snap, mt = _snapshot()
    live = lambda rec: _still_valid(rec, snap, mt) and not (snap is not None and isinstance(snap.get(str(rec.get("item"))), dict) and not _unhandled(snap[str(rec.get("item"))]))  # type: ignore[index]
    roots = [str(op["key"]) for _p, rec in _records(approval_dir()) if live(rec) for op in rec["ops"] if op.get("action") == "config_edit"]
    want = [os.path.normcase(os.path.realpath(p)) for p in paths]
    return bool(want) and all(any(w == r or w.startswith(r.rstrip(os.sep) + os.sep) for r in roots) for w in want)


def resolved_log_path() -> str:
    base = os.environ.get("YOUR_TURN_STATE_DIR") or (
        os.path.dirname(os.path.abspath(os.environ["YOUR_TURN_APPROVAL_DIR"]))
        if os.environ.get("YOUR_TURN_APPROVAL_DIR")
        else state_dir()
    )
    return os.path.join(base, "resolved-approvals.jsonl")


def _append_resolved_log(record_id: str, rec: Obj, op_num: int, op: Obj, prev_state: str, evidence: str) -> None:
    """approval resolve --done の記録と根拠を、承認記録ファイルの失効・削除後も振り返りで確認できるよう JSONL に追記する。"""
    log_p = resolved_log_path()
    os.makedirs(os.path.dirname(log_p) or ".", mode=0o700, exist_ok=True)
    entry: Obj = {
        "resolvedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "record": record_id,
        "item": str(rec.get("item") or ""),
        "op": op_num,
        "prevState": prev_state,
        "action": str(op.get("action") or ""),
        "kind": str(op.get("kind") or ""),
        "target": str(op.get("target") or ""),
        "evidence": evidence,
    }
    line = (json.dumps(entry, ensure_ascii=False) + "\n").encode("utf-8")
    fd = os.open(log_p, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NONBLOCK, 0o600)
    try:
        if stat.S_ISREG(os.fstat(fd).st_mode):
            os.fchmod(fd, 0o600)
            os.write(fd, line)
    finally:
        os.close(fd)


def cmd_resolve(args: argparse.Namespace) -> int:
    p = os.path.join(approval_dir(), f"{args.record}.json")
    ev = str(getattr(args, "evidence", "") or "").strip()
    with _lock(approval_dir()):
        rec = next((r for q, r in _records(approval_dir()) if q == p), None)
        if rec is None or not 1 <= args.op <= len(rec["ops"]):
            _fail(f"承認記録 {args.record} の操作 {args.op} がありません。`yt.py approval status` で記録と操作の番号を確かめると通ります。")
        op = rec["ops"][args.op - 1]
        st_cur = op.get("state")
        if args.done and st_cur == PENDING:
            if not ev:
                _fail(f"操作 {args.op} は pending です。フックを通らず外部で済ませた操作を --done にするときは、送信先で確認した根拠（URL など）を `--evidence <根拠>` で添えてください。")
        elif st_cur not in (RUNNING, UNKNOWN):
            _fail(f"操作 {args.op} は {st_cur} です。resolve は実行中・結果不明の操作、または `--done --evidence <根拠>` つきの pending 操作にだけ使えます。")
        if st_cur == RUNNING and args.not_done:
            out = _transcript_outcome(str(op.get("tp") or ""), str(op.get("tu") or ""))
            if out == "executed" or (out == "none" and time.time() - float(op.get("at") or 0) < STALE_RUNNING_SECONDS):
                _fail(f"操作 {args.op} は{'実行済みの記録があります' if out == 'executed' else 'まだ実行中の可能性があります'}。"
                      f"{'送信先で結果を確かめて --done にする' if out == 'executed' else '実行が終わるのを待つ（' + str(STALE_RUNNING_SECONDS // 60) + ' 分たっても結果が無ければ --not-done を受け付ける）'}と通ります。")
        op["state"] = DONE if args.done else PENDING
        if args.done and ev:
            op["resolvedEvidence"] = ev
        _write(p, rec)
        if args.done:
            _append_resolved_log(args.record, rec, args.op, op, str(st_cur or ""), ev)
    res: Obj = {"record": args.record, "op": args.op, "state": op["state"]}
    if args.done and ev:
        res["evidence"] = ev
    print(json.dumps(res, ensure_ascii=False))
    return 0


def main(argv: Optional[List[str]] = None, pr_meta_fetcher: PrMetaFetcher = None, diff_checker: DiffChecker = None) -> int:
    p = argparse.ArgumentParser(prog="yt.py approval", description="ボードの返事から 1 回きりの承認記録を作り、実行状態を見る・直す")
    sub = p.add_subparsers(dest="cmd", required=True)
    gr = sub.add_parser("grant", help="ボードの返事（選んだ選択肢に束縛された全操作）を記録にする")
    gr.add_argument("--from-board", required=True, help="read_db で書き出した項目の JSON ファイルまたは書き出しフォルダ")
    gr.add_argument("--board-item", default="", help="書き出しフォルダから選ぶ項目 ID")
    sub.add_parser("status", help="記録と操作ごとの状態を出す")
    rs = sub.add_parser("resolve", help="実行中・結果不明（または外部で完了確認済みの pending）操作を、送信先を読み直した結果で直す")
    rs.add_argument("record")
    rs.add_argument("--op", type=int, required=True)
    rs.add_argument("--evidence", default="", help="pending の操作を --done にするときに必須の確認根拠（URL など）")
    g = rs.add_mutually_exclusive_group(required=True)
    g.add_argument("--done", action="store_true")
    g.add_argument("--not-done", action="store_true")
    rv = sub.add_parser("revoke", help="項目の記録を消す")
    rv.add_argument("--doc-id", action="append", default=[])
    args = p.parse_args(argv)
    if args.cmd == "grant":
        return cmd_grant(args, pr_meta_fetcher=pr_meta_fetcher, diff_checker=diff_checker)
    if args.cmd == "resolve":
        return cmd_resolve(args)
    if args.cmd == "revoke":
        print(json.dumps({"revoked": revoke_records(doc_ids=args.doc_id)}, ensure_ascii=False))
        return 0
    for _p, rec in _records(approval_dir()):
        print(json.dumps({"record": rec.get("id"), "item": rec.get("item"), "ops": [f"{op['n']}:{op['action']} {op['target']} {op.get('state')}" for op in rec["ops"]]}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
