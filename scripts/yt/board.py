#!/usr/bin/env python3
"""YOUR TURN!!! の項目を、書き出したフォルダから読み、窓口が毎回する定形の処理を行う。board の手順から呼ぶ。

使い方:
  board.py pending --board <フォルダ>
      まだ進めていない返事を、古い順に 1 行 1 件で出す。列は、項目の ID、repliedAt、選んだ答え、補足、
      返事をしたときの state。補足の改行は「⏎」にする。
      進めていない返事は、repliedAt があり、handledAt がそれより前か、無い項目の返事である。
      履歴（replies）のうち repliedAt が handledAt より後のものを出し、履歴の無い項目は reply・replyNote を出す。
  board.py waiting --board <フォルダ>
      WAITING の項目を、1 行 1 件（項目の ID、ask、waitFor）で出す。updatedAt の新しい順。
  board.py writes --board <フォルダ> --changes <ファイル> [--now <ISO 8601>]
      項目ごとの変更から、Artifact の write_db（db_op: batch）に渡す writes の JSON を、標準出力に出す。
      書き出しにある項目は update で書く。返事の欄（reply、replyNote、repliedAt、replies）と手で並べた位置（userAfter、userMovedAt）と、変更に書かない
      source・state・work・url・title は、書き込みに入れないので、いまの値のまま残る（書き出したあとに届いた
      返事を消さないため）。column か ask が書き出しの値から変わるときは、CLEAR の欄（choices、links、waitFor、
      detail、hold、doneBy、rank、rankReason）を、変更に書かなければ空にする（前の聞き方の欄を残さないため）。ただし、
      column も waitFor も書かなければ、waitFor は書き込まない（今の値が残る）。column も ask も変わらなければ、
      変更に書いた欄だけを書き込む。書き出しに無い ID は、set で新しく作る。
      updatedAt は --now（無ければ今の時刻）。ただし、既存の項目に rank と rankReason（TODO の並べる順と、その理由）
      だけを書く変更では、updatedAt を書き込まない（並べ直しで、待っている長さの目安を消さないため）。
      rank は数か null、rankReason は改行の無い 1 行で、rank を書くときは rankReason も書く。ユーザーが
      手で並べた位置は、返事の欄と同じく書き込みに入れない。
      変更のファイルは {"<項目の ID>": {"column": ..., "ask": ..., ...}, ...} の JSON である。
      変更の "handled" は、書き込む欄ではなく指示である。true なら、書き出したときの項目の repliedAt を
      handledAt に入れる。文字列なら、その値を handledAt に入れる。無ければ、書き出したときの
      handledAt（新しい項目は空の文字列）を入れる（board-guard が handledAt の無い書き込みを止めるため）。進めた返事を読んだのと同じ書き出しを
      --board に渡す（あとから書き出し直すと、そのあいだに届いた返事を、進めたものと取り違える）。
  board.py receipt --board <フォルダ> --sources <ファイル> [--now <ISO 8601>]
      収集の証跡（レシート: どの発生源をいつ確認し、何件見つけ、何件載せたか、未確認の理由は何か）を、
      ボードの _receipt 文書として書き出す JSON を出力する。

<フォルダ> は、Artifact の read_db（collection items）に out_dir を付けて書き出したフォルダである。
中の .json を 1 件 1 項目として読み、ファイル名を項目の ID とする。
"""
import argparse
import datetime
import glob
import json
import math
import os
import re
import sys
import time
from typing import Optional

_SCRIPTS_DIR = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from yt.approval import strip_tombstones_dict, validate_item_choice_bindings_scope
from yt.board_guard import _parse_iso_epoch, iso_ge, iso_gt, save_board_snapshot_for_guard, validate_write_docs
from yt.config import config_paths, resolve_board_id
from yt.decisions import sync_board_decisions
from yt.retro_collect import compute_ask_version
from yt.pr_checklist import (
    PrBodyFetcher,
    extract_item_pr_refs,
    extract_unchecked_items,
    fetch_pr_body,
    github_pack_enabled,
    unchecked_digest,
)

CLEAR = {"choices": [], "links": [], "waitFor": "", "detail": "", "hold": False, "holdAt": "", "doneBy": "",
         "doneReason": "", "doneUncheckedDigest": "", "donePrUrls": [], "doneUndo": None,
         "rank": None, "rankReason": "", "pair": None,
         "stopReason": "", "choiceBindings": None, "recommendedChoice": "", "askVersion": ""}
# userAfter と userMovedAt は、ユーザーがページで TODO を手で並べ替えた位置。Claude の順番（rank）より先に使うので、Claude は書かない。
FORBIDDEN = {"handled", "forwarded", "forwardedAt", "reply", "replyNote", "repliedAt", "replies", "replyId", "askVersion", "userAfter", "userMovedAt"}
VALID_STOP_REASONS = {"", "irreversible", "external", "policy", "routine"}
# 並べる順だけの欄。これだけを書く変更では updatedAt を変えない（updatedAt は中身を書いた日時で、待っている長さの目安に使う）。
ORDER_ONLY = {"rank", "rankReason"}


def check_rank(item_id, change):
    """rank は数か null、rankReason は改行の無い 1 行で、rank を書くときは空にしない。"""
    if "rank" in change:
        r = change["rank"]
        if r is not None and (isinstance(r, bool) or not isinstance(r, (int, float)) or not math.isfinite(r)):
            sys.exit(f"{item_id}: rank は有限の数か null で書く（{r!r}）")
        if r is not None and not str(change.get("rankReason") or "").strip():
            sys.exit(f"{item_id}: rank を書くときは、どの事実で上にしたかを rankReason に 1 行で書く")
    if "rankReason" in change:
        reason = change["rankReason"]
        if not isinstance(reason, str) or "\n" in reason or "\r" in reason:
            sys.exit(f"{item_id}: rankReason は改行の無い 1 行の文字列で書く")


def _walk_json_files(folder):
    if not folder or not os.path.isdir(folder):
        sys.exit(f"{folder}: ボードのフォルダが見つからない。read_db で書き出し直す")
    found = []

    def _onerror(err):
        raise err

    try:
        for root, dirs, files in os.walk(folder, onerror=_onerror):
            dirs.sort()
            for fn in sorted(files):
                if fn.endswith(".json"):
                    found.append(os.path.join(root, fn))
    except OSError as e:
        sys.exit(f"{folder}: ボードのフォルダを読めない（{e}）。read_db で書き出し直す")
    found.sort()
    return found


def _iso_sort_key(val):
    s = str(val or "")
    ep = _parse_iso_epoch(s)
    return (0 if ep is not None else 1, ep if ep is not None else 0.0, s)


def _load_board_with_paths(folder):
    items = {}
    paths = {}
    for path in _walk_json_files(folder):
        try:
            with open(path, encoding="utf-8") as f:
                item = json.load(f)
        except (OSError, ValueError) as e:
            # 読めない項目を飛ばすと、その ID の書き込みが set になり、保存済みの返事を消す。止めて読み直させる。
            sys.exit(f"{path}: 読めない（{e}）。read_db で書き出し直す")
        if not isinstance(item, dict):
            sys.exit(f"{path}: JSON のルートがオブジェクトではない。read_db で書き出し直す")
        if isinstance(item.get("data"), dict):
            item = item["data"]
        item_id = os.path.splitext(os.path.basename(path))[0]
        items[item_id] = item
        paths[item_id] = os.path.abspath(path)
    if os.path.isfile(config_paths()[0]) or os.environ.get("BOARD_GUARD_BOARD_ID") or os.environ.get("BOARD_GUARD_STATE_DIR"):
        bid = resolve_board_id()
        if bid:
            save_board_snapshot_for_guard(items, bid)
    return items, paths


def load_board(folder):
    items, _ = _load_board_with_paths(folder)
    return items


def one_line(s):
    return str(s or "").replace("\r\n", "\n").replace("\n", "⏎").replace("\t", " ")


def unhandled(item):
    """進めていない返事を、古い順に [{repliedAt, reply, replyNote, state}] で返す。"""
    at, done = str(item.get("repliedAt") or ""), str(item.get("handledAt") or "")
    if not at or (done and iso_ge(done, at)):
        return []
    history = [
        h for h in item.get("replies") or []
        if isinstance(h, dict) and str(h.get("repliedAt") or "") and (not done or iso_gt(str(h.get("repliedAt") or ""), done))
    ]
    if history:
        return sorted(
            history,
            key=lambda h: (
                _parse_iso_epoch(h.get("repliedAt")) if _parse_iso_epoch(h.get("repliedAt")) is not None else float("inf"),
                str(h.get("repliedAt") or ""),
            ),
        )
    return [{"repliedAt": at, "reply": item.get("reply", ""), "replyNote": item.get("replyNote", ""),
             "state": item.get("state", "")}]


def _best_effort_sync_decisions(board_dir: str) -> None:
    if not (os.path.isfile(config_paths()[0]) or os.environ.get("YOUR_TURN_STATE_DIR")):
        return
    try:
        sync_board_decisions([board_dir])
    except Exception:
        pass


def _revoke_undone_approvals(board: dict, board_dir: str = "") -> None:
    """Undo・再回答・削除された返事に紐づく未消費承認トークンを自動失効する。"""
    if not board and not board_dir:
        return
    try:
        from yt.approval import revoke_records

        state_map = {
            str(doc_id): (str(d.get("repliedAt") or "").strip(), str(d.get("replyId") or "").strip())
            for doc_id, d in (board or {}).items()
            if isinstance(d, dict)
        }
        revoke_records(active_reply_state_by_doc=state_map, board_item_dir=board_dir or None)
    except Exception:
        pass


def _classify_route(item, pending_replies):
    if str(item.get("session") or "").strip():
        return "forward_session"
    latest = pending_replies[-1] if pending_replies else {}
    rep = str(latest.get("reply") or "").strip()
    note = str(latest.get("replyNote") or "").strip()
    if rep == "やらない" and not note:
        return "close_only"
    if rep == "あとで" and not note:
        return "hold"
    return "handle_in_hub"


def _is_forwarded(item, pending_replies):
    fwd = str(item.get("forwardedAt") or "")
    if not fwd or not pending_replies:
        return False
    latest_at = str(pending_replies[-1].get("repliedAt") or item.get("repliedAt") or "")
    return bool(latest_at) and iso_ge(fwd, latest_at)


def _inspect_session_health(session_log: str = ""):
    """現在の窓口セッション記録（--session-log / CLAUDE_TRANSCRIPT_PATH / CLAUDE_SESSION_ID）から応答数・コンパクション発生を軽量計測する。"""
    target = os.path.expanduser(session_log) if session_log else ""
    if not target:
        env_tp = os.environ.get("CLAUDE_TRANSCRIPT_PATH", "").strip()
        if env_tp:
            target = os.path.expanduser(env_tp)
    if not target:
        sid = os.environ.get("CLAUDE_SESSION_ID", "").strip()
        if sid and re.fullmatch(r"[A-Za-z0-9_.-]+", sid):
            proj_root = os.path.expanduser("~/.claude/projects")
            hits = glob.glob(os.path.join(proj_root, "*", f"{sid}.jsonl"))
            if hits:
                target = hits[0]
    if not target or not os.path.isfile(target):
        return None
    seen_turns = set()
    anon_turns = 0
    compactions = 0
    compact_summaries = 0
    try:
        with open(target, encoding="utf-8", errors="replace") as f:
            for line in f:
                if '"assistant"' in line:
                    try:
                        d = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(d, dict) or d.get("type") != "assistant" or d.get("isSidechain"):
                        continue
                    msg = d.get("message") if isinstance(d.get("message"), dict) else {}
                    turn_key = msg.get("id") or d.get("requestId") or d.get("uuid")
                    if isinstance(turn_key, str) and turn_key:
                        seen_turns.add(turn_key)
                    else:
                        anon_turns += 1
                elif '"compact_boundary"' in line or '"isCompactSummary"' in line:
                    try:
                        d = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(d, dict):
                        continue
                    if d.get("type") == "system" and d.get("subtype") == "compact_boundary":
                        compactions += 1
                    elif d.get("isCompactSummary") is True and not d.get("isSidechain"):
                        compact_summaries += 1
    except OSError:
        return None
    if compactions == 0 and compact_summaries > 0:
        compactions = compact_summaries
    turns = len(seen_turns) + anon_turns
    rotate = compactions >= 1
    res = {"turns": turns, "compactions": compactions, "rotateRecommended": rotate}
    if rotate:
        res["message"] = (
            f"この窓口セッションでコンパクション（{compactions} 回）が発生しています。"
            "このラウンドのボード反映完了後に switch.md に従って新しいセッションへ窓口を引き継いでください（`窓口を引き継いで <このセッションID>`）。"
        )
    return res


def pending(args):
    _best_effort_sync_decisions(args.board)
    items_map, paths_map = _load_board_with_paths(args.board)
    _revoke_undone_approvals(items_map, args.board)
    if getattr(args, "plan", False):
        include_forwarded = getattr(args, "include_forwarded", False)
        plan_items = []
        already_forwarded = []
        on_hold_count = 0
        on_hold_sessions = []
        summary = {"forward_session": 0, "close_only": 0, "hold": 0, "handle_in_hub": 0}
        for item_id, item in items_map.items():
            if item_id.startswith("_"):
                continue
            uh = unhandled(item)
            if (item.get("column") or "you") == "you" and bool(item.get("hold")) and not uh:
                on_hold_count += 1
                h_sids = set(re.findall(r"session_[A-Za-z0-9_-]+", str(item.get("waitFor") or "")))
                hold_sess = str(item.get("session") or "").strip()
                if hold_sess:
                    h_sids.add(hold_sess)
                for hs in sorted(h_sids):
                    on_hold_sessions.append({
                        "id": item_id,
                        "session": hs,
                        "title": str(item.get("title") or ""),
                        "holdAt": str(item.get("holdAt") or ""),
                        "updatedAt": str(item.get("updatedAt") or ""),
                    })
            if not uh:
                continue
            route = _classify_route(item, uh)
            forwarded = _is_forwarded(item, uh)
            if forwarded and not include_forwarded:
                already_forwarded.append({
                    "id": item_id,
                    "session": str(item.get("session") or ""),
                    "repliedAt": str(uh[-1].get("repliedAt") or ""),
                    "forwardedAt": str(item.get("forwardedAt") or ""),
                })
                continue
            summary[route] += 1
            detail_full = str(item.get("detail") or "")
            cb_raw = item.get("choiceBindings")
            has_ext_post = isinstance(cb_raw, dict) and any(
                isinstance(v, dict) and v.get("action") == "external_post" for v in cb_raw.values()
            )
            full_detail = getattr(args, "full_detail", False) or has_ext_post
            detail_limit = 600
            detail_out = detail_full if (full_detail or len(detail_full) <= detail_limit) else (detail_full[:detail_limit] + "…")
            plan_entry = {
                "id": item_id,
                "firstRepliedAt": str(uh[0].get("repliedAt") or ""),
                "title": str(item.get("title") or ""),
                "session": str(item.get("session") or ""),
                "url": str(item.get("url") or ""),
                "work": str(item.get("work") or ""),
                "state": str(item.get("state") or ""),
                "ask": str(item.get("ask") or ""),
                "choices": item.get("choices") if isinstance(item.get("choices"), list) else [],
                "recommendedChoice": str(item.get("recommendedChoice") or ""),
                "detail": detail_out,
                "file": paths_map.get(item_id, ""),
                "route": route,
                "forwarded": forwarded,
                "replies": [
                    {
                        "repliedAt": str(h.get("repliedAt") or ""),
                        "reply": str(h.get("reply") or ""),
                        "replyNote": str(h.get("replyNote") or ""),
                        "state": str(h.get("state") or ""),
                    }
                    for h in uh
                ],
            }
            if isinstance(item.get("choiceBindings"), dict) and item.get("choiceBindings"):
                plan_entry["choiceBindings"] = item["choiceBindings"]
            if not full_detail and len(detail_full) > detail_limit:
                plan_entry["detailTruncated"] = True
            plan_items.append(plan_entry)
        plan_items.sort(key=lambda x: (_iso_sort_key(x["firstRepliedAt"]), x["id"]))
        for entry in plan_items:
            entry.pop("firstRepliedAt", None)
        already_forwarded.sort(key=lambda x: (_iso_sort_key(x["repliedAt"]), x["id"]))
        on_hold_sessions.sort(key=lambda x: (_iso_sort_key(x.get("holdAt") or x.get("updatedAt") or ""), x["id"]))
        manifest = {
            "count": len(plan_items),
            "alreadyForwardedCount": len(already_forwarded),
            "alreadyForwarded": already_forwarded,
            "onHoldCount": on_hold_count,
            "onHoldSessions": on_hold_sessions,
            "summary": summary,
            "items": plan_items,
        }
        sess_health = _inspect_session_health(getattr(args, "session_log", ""))
        if sess_health is not None:
            manifest["sessionHealth"] = sess_health
        json.dump(manifest, sys.stdout, ensure_ascii=False, indent=2)
        print()
        return

    rows = []
    for item_id, item in items_map.items():
        if item_id.startswith("_"):
            continue
        for h in unhandled(item):
            rows.append((str(h.get("repliedAt")), item_id, h))
    for at, item_id, h in sorted(rows, key=lambda r: (_iso_sort_key(r[0]), r[1])):
        print("\t".join([item_id, at, one_line(h.get("reply")), one_line(h.get("replyNote")), one_line(h.get("state"))]))
    if not rows:
        print("進めていない返事はない")


def waiting(args):
    rows = [(str(item.get("updatedAt") or ""), item_id, item) for item_id, item in load_board(args.board).items()
            if not item_id.startswith("_") and item.get("column") == "waiting"]
    for _, item_id, item in sorted(rows, reverse=True):
        print("\t".join([item_id, one_line(item.get("ask")), one_line(item.get("waitFor"))]))
    if not rows:
        print("WAITING の項目はない")


def _check_board_freshness(folder: str, changes: dict, max_age_minutes: float) -> None:
    """変更対象に含まれる既存項目の書き出し mtime が古すぎるときは上書き事故を防ぐため止める。"""
    if max_age_minutes <= 0:
        return
    all_paths = glob.glob(os.path.join(folder, "**", "*.json"), recursive=True)
    if not all_paths:
        return
    by_id = {os.path.splitext(os.path.basename(p))[0]: p for p in all_paths}
    target_paths = [by_id[iid] for iid in changes if iid in by_id]
    if not target_paths:
        return
    try:
        oldest_mtime = min(os.path.getmtime(p) for p in target_paths)
    except OSError:
        return
    age_minutes = (time.time() - oldest_mtime) / 60.0
    if age_minutes > max_age_minutes:
        sys.exit(
            f"{folder}: 変更対象項目の書き出しが {age_minutes:.1f} 分前の古いものです（上限 {max_age_minutes:g} 分）。"
            "処理済み返事の巻き戻りを防ぐため、read_db で書き出し直してから再実行してください"
            "（返事対応時は board pending で新しい返事を確認するか handled に進めた返事の repliedAt 文字列を指定。"
            "意図的に古い書き出しを使うときは --max-age-minutes 0 を指定）"
        )


def _check_pr_unchecked_before_done(
    item_id: str,
    merged_item: dict,
    change: dict,
    pr_body_fetcher: PrBodyFetcher = None,
) -> tuple:
    """column=done への遷移時、紐づく PR 本文の未チェック項目（- [ ]）を検査する。
    (digest_or_None, pr_urls_list) を返す。
    未チェックあり or PR 本文取得失敗で doneReason が無ければ fail-closed で sys.exit する。
    取得失敗が 1 件でもあるときは doneUncheckedDigest を記録せず、次回 check done での再確認対象に残す。
    """
    if change.get("doneBy") == "user" or merged_item.get("doneBy") == "user":
        return None, []
    pr_refs = extract_item_pr_refs(merged_item)
    if not pr_refs or not github_pack_enabled():
        return None, []
    pr_urls = [f"https://github.com/{o}/{r}/pull/{n}" for o, r, n in pr_refs]
    raw_reason = change.get("doneReason")
    has_reason = isinstance(raw_reason, str) and bool(raw_reason.strip())
    if "doneReason" in change and not has_reason:
        sys.exit(f"{item_id}: doneReason は空でない理由の文字列で書いてください")
    fetcher = pr_body_fetcher or fetch_pr_body
    all_unchecked = []
    unchecked_details = []
    failed_urls = []
    for owner, repo, num in pr_refs:
        url = f"https://github.com/{owner}/{repo}/pull/{num}"
        body = fetcher(owner, repo, num)
        if body is None:
            failed_urls.append(url)
            continue
        items = extract_unchecked_items(body)
        if items:
            all_unchecked.extend(items)
            sample = " / ".join(items[:3]) + (f" ほか {len(items) - 3} 件" if len(items) > 3 else "")
            unchecked_details.append(f"  - {url} ({len(items)} 件): {sample}")
    if failed_urls and not has_reason:
        sys.exit(
            f"{item_id}: DONE に移す前に PR 本文の未チェック項目を確認できませんでした（取得失敗: {', '.join(failed_urls)}）。"
            '再試行するか WAITING に残してください。意図的に未確認のまま完了する場合は "doneReason": "<理由>" を指定してください'
        )
    if unchecked_details and not has_reason:
        sys.exit(
            f"{item_id}: 紐づく PR 本文に未チェックの確認項目（- [ ]）が残っているため DONE にできません:\n"
            + "\n".join(unchecked_details)
            + '\n前提待ちの確認なら column: "waiting" と waitFor（残った確認内容と前提）にして残してください。'
            'テンプレートの選択外項目など意図的に残して完了する場合は "doneReason": "<理由>" を指定してください'
        )
    if has_reason and all_unchecked and not failed_urls:
        return unchecked_digest(all_unchecked), pr_urls
    return None, pr_urls


def writes(args, pr_body_fetcher: PrBodyFetcher = None):
    _best_effort_sync_decisions(args.board)
    board = load_board(args.board)
    try:
        if args.changes == "-":
            changes = json.load(sys.stdin)
        else:
            with open(args.changes, encoding="utf-8") as f:
                changes = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit(f"変更のファイルを読めない: {e}")
    if not isinstance(changes, dict) or not all(isinstance(v, dict) for v in changes.values()):
        sys.exit('変更のファイルは {"<項目の ID>": {欄: 値}} の形で書く')
    _check_board_freshness(args.board, changes, getattr(args, "max_age_minutes", 30.0))
    now = args.now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    out = []
    for item_id, change in changes.items():
        if "handledAt" in change:
            sys.exit(f"{item_id}: handledAt は直接書かず handled を使う")
        if "forwardedAt" in change:
            sys.exit(f"{item_id}: forwardedAt は直接書かず forwarded を使う")
        if "forwarded" in change and "handled" in change:
            sys.exit(
                f"{item_id}: forwarded と handled は同時に指定できません。"
                "作業セッションへ中継した返事は handled を付けず forwarded: true のみ指定し、"
                "作業セッションの完了・差し戻し報告を受けたあとの更新で handled を付けてください"
            )
        old = board.get(item_id)
        if old is not None:
            old_replied = str(old.get("repliedAt") or "")
            old_handled = str(old.get("handledAt") or "")
            has_unhandled = bool(old_replied) and (not old_handled or iso_gt(old_replied, old_handled))
            old_cb_raw = old.get("choiceBindings")
            old_has_ext_post = isinstance(old_cb_raw, dict) and any(
                isinstance(v, dict) and v.get("action") == "external_post" for v in old_cb_raw.values()
            )
            guarded_keys = ("column", "ask", "choices", "choiceBindings", "detail") if old_has_ext_post else (
                "column", "ask", "choices", "choiceBindings"
            )
            changed_q_or_col = any(
                k in change and change[k] != old.get(k)
                for k in guarded_keys
            )
            handled_val = change.get("handled")
            has_valid_handled = (handled_val is True) or (isinstance(handled_val, str) and bool(handled_val.strip()))
            if has_unhandled and changed_q_or_col and not has_valid_handled:
                sys.exit(
                    f"{item_id}: 未処理の返事（repliedAt: {old_replied}）が残っている項目の {'/'.join(guarded_keys)} は handled 無しで変えられません。"
                    f'この返事を踏まえた更新・聞き直しなら "handled": "{old_replied}"（または "handled": true）を指定してください'
                )
        moved = old is not None and any(k in change and change[k] != old.get(k) for k in ("column", "ask"))
        # 列か ask が変わるときに既存 detail を意図せず空で潰す事故を防ぐ（done 移行と明示 detail: "" は許可）
        if (
            moved
            and "detail" not in change
            and str(old.get("detail") or "").strip()
            and change.get("column") != "done"
        ):
            sys.exit(
                f"{item_id}: column または ask を変える変更に detail がありません（既存の detail が空で消えます）。"
                '引き継ぐ本文を detail に書くか、意図的に空にするときは "detail": "" を明示してください'
            )
        # 列か ask が変わるときだけ、前の聞き方の欄を空にする。どちらも変わらなければ、指定した欄だけを書く
        # （ユーザーが付けた hold などを、関係の無い書き込みで消さないため）
        cleaned = {k: v for k, v in change.items() if k not in FORBIDDEN}
        if not cleaned and "handled" not in change and "forwarded" not in change:
            continue
        check_rank(item_id, cleaned)
        if "stopReason" in cleaned:
            sr_val = cleaned["stopReason"]
            if not isinstance(sr_val, str) or sr_val not in VALID_STOP_REASONS:
                sys.exit(f"{item_id}: stopReason は irreversible / external / policy / routine（または空文字）で書く（{sr_val!r}）")
        eff_cb = cleaned["choiceBindings"] if "choiceBindings" in cleaned else (None if moved else (old or {}).get("choiceBindings"))
        eff_choices = cleaned.get("choices") if "choices" in cleaned else (None if moved else (old or {}).get("choices"))
        if eff_cb is not None and ("choiceBindings" in cleaned or "choices" in cleaned or "url" in cleaned or "repo" in cleaned):
            preview_item = dict(old or {})
            if moved:
                for ck, cv in CLEAR.items():
                    preview_item[ck] = cv
            preview_item.update(cleaned)
            cb_err = validate_item_choice_bindings_scope(
                item_id,
                preview_item,
                eff_cb,
                choices=eff_choices,
                require_choices=True,
                scope_known=True,
            )
            if cb_err:
                sys.exit(f"{item_id}: {cb_err}")
        if "recommendedChoice" in cleaned and cleaned["recommendedChoice"] is not None:
            if not isinstance(cleaned["recommendedChoice"], str):
                sys.exit(f"{item_id}: recommendedChoice は文字列または null で書く")
        detail_changed = "detail" in cleaned
        if "recommendedChoice" in cleaned:
            eff_rec = cleaned["recommendedChoice"]
        elif moved or detail_changed:
            eff_rec = ""
        else:
            eff_rec = (old or {}).get("recommendedChoice", "")
        valid_ch = [str(c) for c in (eff_choices or []) if isinstance(c, str) and c]
        if eff_rec and ("recommendedChoice" in cleaned or "choices" in cleaned):
            if not valid_ch or eff_rec not in valid_ch:
                sys.exit(f"{item_id}: recommendedChoice（{eff_rec!r}）が choices に含まれていません")
        if not eff_rec and "recommendedChoice" not in cleaned:
            eff_detail_for_rec = cleaned["detail"] if detail_changed else ("" if moved else (old or {}).get("detail", ""))
            auto_rec = ""
            if valid_ch and isinstance(eff_detail_for_rec, str) and eff_detail_for_rec:
                from yt.retro_collect import extract_recommendation

                cand_rec, auto_status = extract_recommendation(eff_detail_for_rec, valid_ch)
                if auto_status == "resolved" and cand_rec:
                    auto_rec = cand_rec
            if auto_rec:
                cleaned["recommendedChoice"] = auto_rec
            elif detail_changed and not moved and (old or {}).get("recommendedChoice"):
                cleaned["recommendedChoice"] = ""
        # 並べる順（ORDER_ONLY）または配送済み印（forwarded）だけの更新では updatedAt を変えない（待っている長さの目安を保つため）。
        keep_updated_at = old is not None and set(cleaned) <= ORDER_ONLY and "handled" not in change
        data = dict(CLEAR) if moved else {}
        data.update(cleaned)
        old = old or {}
        if change.get("hold") is True and not old.get("hold") and "holdAt" not in cleaned:
            data["holdAt"] = now
        elif change.get("hold") is False and "holdAt" not in cleaned:
            data["holdAt"] = ""
        if item_id in board:
            for nested_k in ("choiceBindings", "pair"):
                old_nested = old.get(nested_k)
                new_nested = data.get(nested_k)
                if isinstance(old_nested, dict) and isinstance(new_nested, dict):
                    patched_nested = dict(new_nested)
                    for old_subk in old_nested:
                        if old_subk not in patched_nested:
                            patched_nested[old_subk] = {"__delete__": True}
                    data[nested_k] = patched_nested
        # 列を変えない書き込みでは、waitFor を空にしない。列は書き込まない（書き出しのあとにユーザーが変えた列を戻さないため）。
        # 新規作成（set）で column が省略されたときは、空でない waitFor があれば waiting、無ければ you を補い空の waitFor は落とす。
        if "column" not in change:
            if item_id not in board:
                raw_wait = change.get("waitFor")
                has_wait = isinstance(raw_wait, str) and bool(raw_wait.strip())
                data["column"] = "waiting" if has_wait else "you"
                if not has_wait and (raw_wait is None or isinstance(raw_wait, str)):
                    data.pop("waitFor", None)
            elif "waitFor" not in change:
                data.pop("waitFor", None)
        handled = change.get("handled")
        if handled is True:
            if not old.get("repliedAt"):
                sys.exit(f"{item_id}: handled が true だが、書き出しに repliedAt が無い")
            data["handledAt"] = old["repliedAt"]
        elif isinstance(handled, str):
            data["handledAt"] = handled
        elif not keep_updated_at or "forwarded" in change:
            # 進めた返事が無いときは、いまの handledAt（新しい項目は空）を入れる。board-guard は、ask・column・choices を
            # 書くのに handledAt の無い書き込みを止めるため。rank / rankReason のみの更新（keep_updated_at）では
            # handledAt を書かず、他セッションが先に進めた handledAt を古い値で巻き戻さない。
            data["handledAt"] = old.get("handledAt") or ""
        if "forwarded" in change:
            forwarded = change.get("forwarded")
            if forwarded is not True:
                sys.exit(f"{item_id}: forwarded は true のみ指定できる（書き出しの repliedAt を forwardedAt へ転写する）")
            old_replied_s = str(old.get("repliedAt") or "")
            old_handled_s = str(old.get("handledAt") or "")
            if item_id not in board or not old_replied_s:
                sys.exit(f"{item_id}: forwarded が true だが、書き出しに repliedAt が無い")
            if old_handled_s and iso_ge(old_handled_s, old_replied_s):
                sys.exit(f"{item_id}: forwarded が true だが、書き出しに未処理の返事（repliedAt > handledAt）が無い")
            data["forwardedAt"] = old_replied_s
        elif old:
            old_fwd_s = str(old.get("forwardedAt") or "")
            has_handled_adv = handled is True or (isinstance(handled, str) and bool(handled.strip()))
            if old_fwd_s and ((has_handled_adv and iso_ge(str(data.get("handledAt") or ""), old_fwd_s)) or change.get("column") == "done"):
                data["forwardedAt"] = ""
        # DONE のまま ask だけ更新するときは doneReason / doneUncheckedDigest / donePrUrls を CLEAR で消さない
        staying_done = old.get("column") == "done" and change.get("column", "done") == "done"
        if staying_done and moved:
            for dk in ("doneReason", "doneUncheckedDigest", "donePrUrls"):
                if dk not in cleaned:
                    data.pop(dk, None)
        if change.get("column") == "done" and old.get("column") != "done":
            # CLEAR が links を空にする前の old + cleaned から紐づく PR を抽出する
            merged_for_done = dict(old)
            merged_for_done.update(cleaned)
            digest, pr_urls = _check_pr_unchecked_before_done(item_id, merged_for_done, change, pr_body_fetcher=pr_body_fetcher)
            if digest:
                data["doneUncheckedDigest"] = digest
            if pr_urls:
                data["donePrUrls"] = pr_urls
        if not keep_updated_at:
            data["updatedAt"] = now
            eff_col = data.get("column") or old.get("column") or "you"
            if eff_col == "you" and (
                item_id not in board
                or moved
                or any(k in cleaned for k in ("detail", "choices", "choiceBindings"))
            ):
                eff_detail = data["detail"] if "detail" in data else old.get("detail", "")
                eff_choices = data["choices"] if "choices" in data else old.get("choices", [])
                eff_cb_raw = data["choiceBindings"] if "choiceBindings" in data else old.get("choiceBindings")
                eff_cb_clean = strip_tombstones_dict(eff_cb_raw) if isinstance(eff_cb_raw, dict) else eff_cb_raw
                data["askVersion"] = compute_ask_version(eff_detail, eff_choices, eff_cb_clean)
        op = "update" if item_id in board else "set"
        out.append({"op": op, "collection": "items", "doc_id": item_id, "data": data})
    if out:
        now_ep = _parse_iso_epoch(now) if args.now else None
        existing_items = {k: v for k, v in board.items() if isinstance(v, dict)}
        reply_lines, hard_problems, soft_problems = validate_write_docs(
            out, now_epoch=now_ep, existing_items=existing_items
        )
        if reply_lines or hard_problems:
            sys.exit(
                "board-guard 事前検査で書き込みを止めました（Artifact 書き込み前に内容を修正してください）:\n"
                + "\n".join(reply_lines + hard_problems)
            )
        if soft_problems:
            print(
                "board-guard 事前警告（このまま write_db すると初回 deny されます）:\n"
                + "\n".join(soft_problems),
                file=sys.stderr,
            )
    sess_health = _inspect_session_health()
    if sess_health and sess_health.get("rotateRecommended"):
        print(f"⚠️ {sess_health['message']}", file=sys.stderr)
    json.dump(out, sys.stdout, ensure_ascii=False, indent=1)
    print()


def receipt(args):
    board = load_board(args.board)
    try:
        if args.sources == "-":
            sources = json.load(sys.stdin)
        else:
            with open(args.sources, encoding="utf-8") as f:
                sources = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit(f"レシートのファイルを読めない: {e}")
    if not isinstance(sources, list):
        sys.exit("レシートの sources は配列で書く")
    now = args.now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    norm_sources = []
    for s in sources:
        if not isinstance(s, dict) or not str(s.get("name") or "").strip():
            sys.exit("レシートの各要素には空でない name が必要")
        st = str(s.get("status") or "ok")
        if st not in ("ok", "unverified", "skipped"):
            sys.exit(f"レシートの status が不正: {st}（ok / unverified / skipped のみ）")
        found = int(s.get("found") or 0)
        placed = int(s.get("placed") or 0)
        if found < 0 or placed < 0:
            sys.exit("found / placed は 0 以上の整数で書く")
        norm_sources.append({
            "name": str(s["name"]).strip(),
            "status": st,
            "checkedAt": str(s.get("checkedAt") or now),
            "found": found,
            "placed": placed,
            "reason": str(s.get("reason") or "").strip(),
        })
    data = {"sources": norm_sources, "updatedAt": now}
    op = "update" if "_receipt" in board else "set"
    json.dump([{"op": op, "collection": "items", "doc_id": "_receipt", "data": data}], sys.stdout, ensure_ascii=False, indent=1)
    print()


def main(argv=None):
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    pp = sub.add_parser("pending")
    pp.add_argument("--board", required=True)
    pp.add_argument("--plan", action="store_true", help="項目ごとのルーティング・session・url・state・choices・detail・ファイルパスを含む JSON マニフェストを出力する")
    pp.add_argument("--include-forwarded", action="store_true", help="--plan 時に配送済み（forwardedAt >= repliedAt）の項目も items に含める")
    pp.add_argument("--full-detail", action="store_true", help="--plan 時に detail を省略せず全文出力する")
    pp.add_argument("--session-log", default="", help="--plan 時に指定したセッション JSONL のコンパクション発生有無（応答数も集計）から交代推奨を判定する")
    sub.add_parser("waiting").add_argument("--board", required=True)
    w = sub.add_parser("writes")
    w.add_argument("--board", required=True)
    w.add_argument("--changes", required=True)
    w.add_argument("--now", default="")
    w.add_argument("--max-age-minutes", type=float, default=30.0)
    rc = sub.add_parser("receipt")
    rc.add_argument("--board", required=True)
    rc.add_argument("--sources", required=True)
    rc.add_argument("--now", default="")
    a = p.parse_args(argv)
    {"pending": pending, "waiting": waiting, "writes": writes, "receipt": receipt}[a.cmd](a)


if __name__ == "__main__":
    main()
