"""振り返りの材料（retro insights / record / watch）。判断履歴から読む記録の一覧、振り返りの位置（retro-state.json）、ガードレール・文書ルールの台帳。"""
import argparse
import datetime
import fcntl
import json
import os
import re
import sys
from typing import Any, Dict, List, Optional, Tuple

from yt.decisions import (
    ISO_DATE_RE,
    NON_BOARD_KINDS,
    NON_BOARD_SOURCES,
    VALID_STOP_REASON_VALUES,
    _resolve_state_dir,
    classify_outcome,
    load_decisions,
    load_non_board_decisions,
    record_non_board_decision,
    row_kind,
    sync_board_decisions,
)
from yt.stop_log import summarize_stop_log
from yt.util import iso_ge, iso_gt, iso_max, parse_iso_utc, parse_tz_arg, save_json_atomic

STOP_LOG_SIGNAL_RE = re.compile(r"^stop-log:([A-Za-z0-9._:-]+)$")
BUILTIN_STOP_LOG_HOOKS = ("board-guard",)


def _normalize_stop_log_hook(hk_name: str) -> str:
    s = (hk_name or "").strip()
    if s in BUILTIN_STOP_LOG_HOOKS:
        return f"your-turn:{s}"
    return s


def load_retro_state(out_dir: Optional[str] = None) -> Dict[str, Any]:
    sdir = _resolve_state_dir(out_dir)
    path = os.path.join(sdir, "retro-state.json")
    if not os.path.isfile(path):
        return {}
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def _load_retro_state_strict(sdir: str) -> Dict[str, Any]:
    path = os.path.join(sdir, "retro-state.json")
    if not os.path.lexists(path):
        return {}
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError) as e:
        raise RuntimeError(f"retro-state.json を読み込めないため更新を中止しました: {path} ({e})") from e
    if not isinstance(data, dict):
        raise RuntimeError(f"retro-state.json が JSON オブジェクトではないため更新を中止しました: {path}")
    return data


def _merge_retro_state_fields(
    cur: Dict[str, Any],
    last_retro_at: str = "",
    summarized_keys: Optional[List[str]] = None,
) -> Dict[str, Any]:
    updated = dict(cur)
    existing_cursor = str(updated.get("last_retro_at") or "").strip()
    if last_retro_at:
        updated["last_retro_at"] = iso_max(existing_cursor, last_retro_at)
    if summarized_keys is not None:
        merged_keys = {str(k) for k in (updated.get("summarized_keys") or []) if isinstance(k, str) and k}
        merged_keys.update(str(k) for k in summarized_keys if str(k))
        updated["summarized_keys"] = sorted(merged_keys)
    return updated


def _write_retro_state_unlocked(sdir: str, data: Dict[str, Any]) -> None:
    path = os.path.join(sdir, "retro-state.json")
    save_json_atomic(path, data, indent=2, newline=True)


def save_retro_state(
    last_retro_at: str,
    summarized_keys: Optional[List[str]] = None,
    out_dir: Optional[str] = None,
) -> None:
    sdir = _resolve_state_dir(out_dir)
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    lock_path = os.path.join(sdir, ".decisions.lock")
    with open(lock_path, "a+", encoding="utf-8") as lock_f:
        fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
        try:
            cur = _load_retro_state_strict(sdir)
            updated = _merge_retro_state_fields(
                cur,
                last_retro_at=last_retro_at,
                summarized_keys=summarized_keys,
            )
            _write_retro_state_unlocked(sdir, updated)
        finally:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)


def _decision_key(row: Dict[str, Any]) -> str:
    return f"{row.get('id') or ''}\0{row.get('repliedAt') or ''}"


def _select_unsummarized(
    all_rows: List[Dict[str, Any]],
    state: Dict[str, Any],
) -> Tuple[List[Dict[str, Any]], str]:
    if not isinstance(state.get("summarized_keys"), list):
        return list(all_rows), "全期間"
    existing_keys = {str(k) for k in state["summarized_keys"] if isinstance(k, str)}
    cursor = str(state.get("last_retro_at") or "").strip()
    rows = [r for r in all_rows if _decision_key(r) not in existing_keys]
    return rows, f"前回以降（未集計・前回末尾 {cursor}）" if cursor else "前回以降（未集計）"


def main_record(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt retro record")
    p.add_argument("--kind", required=True, choices=NON_BOARD_KINDS, help="記録種別 (agreed / failed_autonomy / other_decision)")
    p.add_argument("--title", required=True, help="合意・失敗・判断の短い要約")
    p.add_argument("--id", default="", help="任意の識別子（省略時は時刻と内容から自動生成）")
    p.add_argument("--stop-reason", default="", help=f"停止理由 ({', '.join(VALID_STOP_REASON_VALUES)})")
    p.add_argument("--url", default="", help="関連する PR / Issue / チャットの URL")
    p.add_argument("--source", default="chat", choices=NON_BOARD_SOURCES, help="記録経路 (chat / retro)")
    p.add_argument("--at", default="", help="発生日時（YYYY-MM-DD または ISO8601。省略時は現在 UTC）")
    p.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")
    args = p.parse_args(argv)
    try:
        res = record_non_board_decision(
            kind=args.kind,
            title=args.title,
            item_id=args.id,
            stop_reason=args.stop_reason,
            url=args.url,
            source=args.source,
            at_iso=args.at,
            out_dir=args.state_dir or None,
        )
    except ValueError as e:
        print(str(e), file=sys.stderr)
        return 2
    print(json.dumps(res, ensure_ascii=False))
    return 0


def _summarize_non_board(nb_rows: List[Dict[str, Any]]) -> Dict[str, Any]:
    counts = {k: 0 for k in NON_BOARD_KINDS}
    items: List[Dict[str, Any]] = []
    for r in nb_rows:
        k = row_kind(r)
        if k in counts:
            counts[k] += 1
        items.append(
            {
                "id": str(r.get("id") or ""),
                "kind": k,
                "repliedAt": str(r.get("repliedAt") or ""),
                "stopReason": str(r.get("stopReason") or ""),
                "title": str(r.get("title") or ""),
                "note": str(r.get("replyNote") or ""),
                "url": str(r.get("url") or ""),
                "source": str(r.get("source") or ""),
            }
        )
    return {
        "total": len(nb_rows),
        "agreed": counts["agreed"],
        "failedAutonomy": counts["failed_autonomy"],
        "otherDecision": counts["other_decision"],
        "items": items,
    }


def build_insights(
    rows: List[Dict[str, Any]],
    non_board_rows: Optional[List[Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """判断履歴から、振り返りで読む記録（修正して採用・別案・補足メモ付きの返事と、ボード外の記録）の一覧を作る。"""
    reading: List[Dict[str, Any]] = []
    for r in rows:
        out = classify_outcome(r)
        note = str(r.get("replyNote") or "").strip()
        if out in ("adopted_modified", "rejected") or note:
            reading.append(
                {
                    "id": str(r.get("id") or ""),
                    "repliedAt": str(r.get("repliedAt") or ""),
                    "stopReason": str(r.get("stopReason") or ""),
                    "outcome": out,
                    "recommended": str(r.get("recommended") or ""),
                    "reply": str(r.get("reply") or ""),
                    "replyNote": note,
                }
            )
    return {
        "total": len(rows),
        "steeringExamples": reading,
        "nonBoard": _summarize_non_board(list(non_board_rows or [])),
    }


def _emit_json_out(target: str, payload: Dict[str, Any]) -> None:
    dumped = json.dumps(payload, ensure_ascii=False, indent=2) + "\n"
    if target == "-":
        sys.stdout.write(dumped)
    else:
        out_p = os.path.abspath(os.path.expanduser(target))
        os.makedirs(os.path.dirname(out_p) or ".", exist_ok=True)
        with open(out_p, "w", encoding="utf-8") as f:
            f.write(dumped)


def _clip(text: Any, limit: int) -> str:
    one = " ".join(str(text or "").split())
    return one if len(one) <= limit else one[: limit - 1] + "…"


def main_insights(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt retro insights")
    p.add_argument("--since", default="", help="この日時以降の判断を対象にする（YYYY-MM-DD または ISO8601）")
    p.add_argument("--since-cursor", action="store_true", help="前回振り返り（retro-state.json）以降の未読の判断だけを対象にする")
    p.add_argument("--tz", default="", help="--since が YYYY-MM-DD のときの日付境界時差（例: +09:00。省くと実行環境の時差）")
    p.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")
    p.add_argument("--board", action="append", default=[], help="先に判断履歴へ同期するボード書き出しディレクトリ（複数指定可）")
    p.add_argument("--update-cursor", action="store_true", help="対象期間の履歴を振り返り済みとして retro-state.json に記録する")
    p.add_argument("--now", default=None, help="基準日時の上書き（YYYY-MM-DD または ISO8601）")
    p.add_argument("--json", dest="json_out", nargs="?", const="-", default="", help="JSON を出力する（引数省略または - で標準出力、パス指定でファイル出力）")
    args = p.parse_args(argv)

    sdir = _resolve_state_dir(args.state_dir or None)
    synced_count: Optional[int] = None
    if args.board:
        board_dirs = [os.path.expanduser(str(b)) for b in args.board]
        for bdir in board_dirs:
            if not bdir or not os.path.isdir(bdir):
                print(f"--board のディレクトリが存在しません: {bdir}", file=sys.stderr)
                return 2
        synced_count = sync_board_decisions(board_dirs, out_dir=sdir)

    if args.since and args.since_cursor:
        print("--since と --since-cursor は同時に指定できません", file=sys.stderr)
        return 2
    since = (args.since or "").strip()
    if since:
        if re.fullmatch(r"\d{4}-\d{2}-\d{2}", since):
            try:
                datetime.date.fromisoformat(since)
            except ValueError:
                print(f"--since は実在する YYYY-MM-DD（または ISO8601）で指定してください: {since}", file=sys.stderr)
                return 2
        elif not ISO_DATE_RE.match(since) or parse_iso_utc(since) is None:
            print(f"--since は実在する YYYY-MM-DD（または ISO8601）で指定してください: {since}", file=sys.stderr)
            return 2
    if args.now is not None:
        now_dt = parse_iso_utc(args.now) if str(args.now).strip() else None
        if now_dt is None:
            print(f"--now の形式が不正です: {args.now}", file=sys.stderr)
            return 2
    else:
        now_dt = datetime.datetime.now(datetime.timezone.utc)
    tz = parse_tz_arg(args.tz)

    all_rows = load_decisions(sdir)
    all_nb_rows = load_non_board_decisions(sdir)
    as_of_rows = all_rows
    nb_as_of = all_nb_rows
    if args.now is not None:
        now_iso = now_dt.strftime("%Y-%m-%dT%H:%M:%SZ")
        as_of_rows = [
            r for r in all_rows
            if not str(r.get("repliedAt") or "") or not iso_gt(str(r.get("repliedAt") or ""), now_iso)
        ]
        nb_as_of = [
            r for r in all_nb_rows
            if not str(r.get("repliedAt") or "") or not iso_gt(str(r.get("repliedAt") or ""), now_iso)
        ]

    state = load_retro_state(out_dir=sdir)
    if since:
        if re.fullmatch(r"\d{4}-\d{2}-\d{2}", since):
            since_day = datetime.datetime.combine(datetime.date.fromisoformat(since), datetime.time(), tzinfo=tz)
            since_cmp = since_day.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        else:
            since_cmp = since
        rows = [r for r in as_of_rows if iso_ge(str(r.get("repliedAt") or ""), since_cmp)]
        nb_rows = [r for r in nb_as_of if iso_ge(str(r.get("repliedAt") or ""), since_cmp)]
        window_label = f"{since} 以降"
    elif args.since_cursor:
        rows, window_label = _select_unsummarized(as_of_rows, state)
        nb_rows, _ = _select_unsummarized(nb_as_of, state)
    else:
        rows = as_of_rows
        nb_rows = nb_as_of
        window_label = "全期間"

    res = build_insights(rows, non_board_rows=nb_rows)
    res["window"] = window_label
    if synced_count is not None:
        res["synced"] = synced_count
    raw_watches = state.get("watches") if isinstance(state.get("watches"), list) else []
    eff_stop_log = "" if os.environ.get("STOP_LOG_FILE") else os.path.join(sdir, "stop-log.jsonl")
    res["watches"] = evaluate_watches(
        raw_watches,
        now_dt=now_dt if args.now is not None else None,
        stop_log_path=eff_stop_log,
    )

    if args.json_out and args.json_out != "-":
        try:
            _emit_json_out(args.json_out, res)
        except OSError as e:
            print(str(e), file=sys.stderr)
            return 1

    if args.update_cursor:
        try:
            merged_keys = {str(k) for k in (state.get("summarized_keys") or []) if isinstance(k, str)}
            cursor = str(state.get("last_retro_at") or "").strip()
            merged_keys.update(_decision_key(r) for r in rows)
            merged_keys.update(_decision_key(r) for r in nb_rows)
            new_cursor = cursor
            for r in list(rows) + list(nb_rows):
                new_cursor = iso_max(new_cursor, str(r.get("repliedAt") or ""))
            save_retro_state(new_cursor, summarized_keys=sorted(merged_keys), out_dir=sdir)
        except RuntimeError as e:
            print(str(e), file=sys.stderr)
            return 1

    if args.json_out == "-":
        _emit_json_out("-", res)
    elif not args.json_out:
        reading = res["steeringExamples"]
        nb = res["nonBoard"]
        lines = [f"# 振り返りで読む記録（期間: {window_label} / ボードの返事: {res['total']} 件）", ""]
        lines.append(f"## 1. 修正して採用・別案・補足メモ付きの返事（{len(reading)} 件）")
        if reading:
            for ex in reading:
                note_s = f" / メモ `{_clip(ex['replyNote'], 160)}`" if ex["replyNote"] else ""
                sr_s = f"`{ex['stopReason']}`, " if ex["stopReason"] else ""
                lines.append(
                    f"- {ex['id']} ({ex['repliedAt'][:10]}, {sr_s}`{ex['outcome']}`): "
                    f"おすすめ `{_clip(ex['recommended'], 60)}` → 返事 `{_clip(ex['reply'], 60)}`{note_s}"
                )
        else:
            lines.append("- （該当なし）")
        lines.append("")
        lines.append(
            f"## 2. ボード外の記録（{nb['total']} 件: 合意 `agreed` {nb['agreed']} 件 / 自律実行の失敗 `failed_autonomy` {nb['failedAutonomy']} 件 / その他の判断 `other_decision` {nb['otherDecision']} 件）"
        )
        if nb["items"]:
            for it in nb["items"]:
                note_s = f" / メモ `{_clip(it['note'], 160)}`" if it["note"] else ""
                lines.append(
                    f"- {it['id']} ({it['repliedAt'][:10]}, `{it['kind']}`): {_clip(it['title'], 80)}{note_s}"
                )
        else:
            lines.append("- （該当なし）")
        ws = res.get("watches") or []
        if ws:
            lines.append("")
            lines.append(f"## 3. ガードレール・文書ルールの台帳（active: {len(ws)} 件）")
            for w in ws:
                since_disp = str(w.get("since") or "")[:10]
                sig = str(w.get("signal") or "manual")
                tgt = f" / 置き場 `{w['target']}`" if w.get("target") else ""
                if not sig.startswith("stop-log:"):
                    lines.append(
                        f"- ⏳ `{w['id']}`（{w['label']} / {since_disp} 以降{tgt}）: 手動点検対象（機械計測 `unknown` — 振り返り時に要否を確認）"
                    )
                    continue
                hk_name = str(w.get("hook") or sig.split(":", 1)[1])
                if w.get("evaluation") == "unknown":
                    lines.append(
                        f"- ⏳ `{w['id']}`（{w['label']} / {since_disp} 以降 / `{hk_name}`{tgt}）: 停止ログ未生成・読取不可（機械計測 `unknown` — 廃止候補には入れません）"
                    )
                    continue
                fire_n = int(w.get("fireCount") or 0)
                if fire_n == 0:
                    lines.append(
                        f"- ⚪ `{w['id']}`（{w['label']} / {since_disp} 以降 / `{hk_name}`{tgt}）: 発火 0 件 → 不要化・廃止候補の点検対象"
                    )
                else:
                    lines.append(
                        f"- 🛡️ `{w['id']}`（{w['label']} / {since_disp} 以降 / `{hk_name}`{tgt}）: 発火 {fire_n} 件（稼働中・高頻度なら上流設計への押し下げも検討）"
                    )
        print("\n".join(lines))
    return 0


WATCH_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")


def _normalize_watch_since(raw: str) -> str:
    s = str(raw or "").strip()
    if not s:
        return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", s):
        try:
            datetime.date.fromisoformat(s)
        except ValueError:
            return ""
        return f"{s}T00:00:00Z"
    dt = parse_iso_utc(s)
    if dt is None:
        return ""
    return dt.strftime("%Y-%m-%dT%H:%M:%SZ")


def _watch_signal(w: Dict[str, Any]) -> str:
    """台帳項目の signal を返す。stop-log:<hook> 以外は manual として扱う。"""
    sig = str(w.get("signal") or "").strip()
    return sig if STOP_LOG_SIGNAL_RE.fullmatch(sig) else "manual"


def evaluate_watches(
    watches: List[Dict[str, Any]],
    now_dt: Optional[datetime.datetime] = None,
    stop_log_path: str = "",
) -> List[Dict[str, Any]]:
    """active な台帳項目を返す。stop-log:<hook> はフックの発火件数を数え、それ以外は機械計測なし（unknown）とする。"""
    now_iso = now_dt.strftime("%Y-%m-%dT%H:%M:%SZ") if now_dt is not None else ""
    results: List[Dict[str, Any]] = []
    for w in watches:
        if not isinstance(w, dict) or str(w.get("status") or "active") != "active":
            continue
        wid = str(w.get("id") or "").strip()
        sig = _watch_signal(w)
        since_s = str(w.get("since") or "").strip()
        if not wid or not since_s:
            continue
        base = {
            "id": wid,
            "label": str(w.get("label") or wid),
            "target": str(w.get("target") or "").strip(),
            "since": since_s,
        }
        m_sl = STOP_LOG_SIGNAL_RE.fullmatch(sig)
        if not m_sl:
            results.append({**base, "signal": "manual", "evaluation": "unknown"})
            continue
        from yt.stop_log import stop_log_available

        hk_name = m_sl.group(1)
        if not stop_log_available(stop_log_path):
            results.append({**base, "signal": sig, "hook": hk_name, "evaluation": "unknown"})
            continue
        sl_counts = summarize_stop_log(since_iso=since_s, log_path=stop_log_path, until_iso=now_iso)
        canon_hk = _normalize_stop_log_hook(hk_name)
        fire_n = int(sl_counts.get(canon_hk, 0))
        if canon_hk != hk_name:
            fire_n += int(sl_counts.get(hk_name, 0))
        results.append({**base, "signal": sig, "hook": canon_hk, "fireCount": fire_n, "zeroFire": fire_n == 0})
    return results


def main_watch(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt retro watch")
    sub = p.add_subparsers(dest="watch_cmd", required=True)

    p_add = sub.add_parser("add", help="追加したガードレール・文書ルールを台帳に登録する")
    p_add.add_argument("--id", required=True, help="監視 ID（英数字と ._- のみ）")
    p_add.add_argument("--label", required=True, help="対象ルールの短い説明")
    p_add.add_argument("--signal", default="manual", help="観測信号: manual（既定: 機械計測なし・振り返りで要否を確認）/ stop-log:<hook>（フックの発火件数）")
    p_add.add_argument("--target", default="", help="ガードレールの置き場パスや URL（見直し・廃止提案の参照先）")
    p_add.add_argument("--since", default="", help="ルール導入日時（YYYY-MM-DD または ISO8601。省略時は現在 UTC）")
    p_add.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")

    p_list = sub.add_parser("list", help="台帳の一覧を表示する")
    p_list.add_argument("--all", action="store_true", help="closed 済みも含めて表示する")
    p_list.add_argument("--json", action="store_true", help="JSON 形式で出力する")
    p_list.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")

    p_close = sub.add_parser("close", help="機械化完了または撤去した項目を閉じる")
    p_close.add_argument("id", help="閉じる監視 ID")
    p_close.add_argument("--reason", default="", help="終了理由（機械化先 PR・フック名・撤去理由など）")
    p_close.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")

    args = p.parse_args(argv)
    sdir = _resolve_state_dir(args.state_dir or None)

    if args.watch_cmd == "list":
        state = load_retro_state(out_dir=sdir)
        watches = state.get("watches") if isinstance(state.get("watches"), list) else []
        shown = [w for w in watches if isinstance(w, dict) and (args.all or str(w.get("status") or "active") == "active")]
        if args.json:
            listed = [{**w, "signal": _watch_signal(w)} for w in shown]
            print(json.dumps(listed, ensure_ascii=False, indent=2))
            return 0
        if not shown:
            print("登録済みの監視ルールはありません")
            return 0
        for w in shown:
            st = str(w.get("status") or "active")
            sig_s = _watch_signal(w)
            sig_part = f" signal={sig_s}" if sig_s != "manual" else ""
            tgt_part = f" target={w['target']}" if w.get("target") else ""
            rsn = f" reason={w['closedReason']}" if w.get("closedReason") else ""
            print(f"- [{st}] {w.get('id')}: {w.get('label')} (since={w.get('since')}{sig_part}{tgt_part}{rsn})")
        return 0

    if args.watch_cmd == "add":
        wid = str(args.id).strip()
        if not WATCH_ID_RE.fullmatch(wid):
            print(f"--id は英数字先頭・英数字と ._- のみ 64 文字以内で指定してください: {wid}", file=sys.stderr)
            return 2
        if not str(args.label or "").strip():
            print("--label は空にできません", file=sys.stderr)
            return 2
        sig = str(args.signal or "manual").strip()
        if sig != "manual" and not STOP_LOG_SIGNAL_RE.fullmatch(sig):
            print(
                f"--signal は manual / stop-log:<hook> のいずれかで指定してください: {sig}",
                file=sys.stderr,
            )
            return 2
        if sig.startswith("stop-log:"):
            sig = "stop-log:" + _normalize_stop_log_hook(sig[len("stop-log:"):])
        since_iso = _normalize_watch_since(args.since)
        if not since_iso:
            print(f"--since の形式が不正です: {args.since}", file=sys.stderr)
            return 2

        entry = {
            "id": wid,
            "label": str(args.label).strip(),
            "signal": sig,
            "target": str(args.target or "").strip(),
            "since": since_iso,
            "status": "active",
            "closedAt": "",
            "closedReason": "",
        }
        os.makedirs(sdir, mode=0o700, exist_ok=True)
        lock_path = os.path.join(sdir, ".decisions.lock")
        with open(lock_path, "a+", encoding="utf-8") as lock_f:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
            try:
                try:
                    cur = _load_retro_state_strict(sdir)
                except RuntimeError as e:
                    print(str(e), file=sys.stderr)
                    return 1
                watches = list(cur.get("watches") or []) if isinstance(cur.get("watches"), list) else []
                if any(isinstance(w, dict) and str(w.get("id") or "") == wid for w in watches):
                    print(f"同じ id の監視ルールが既に存在します（別 ID を指定してください）: {wid}", file=sys.stderr)
                    return 2
                watches.append(entry)
                cur["watches"] = watches
                _write_retro_state_unlocked(sdir, cur)
            finally:
                fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)
        print(json.dumps(entry, ensure_ascii=False))
        return 0

    if args.watch_cmd == "close":
        wid = str(args.id).strip()
        now_s = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        os.makedirs(sdir, mode=0o700, exist_ok=True)
        lock_path = os.path.join(sdir, ".decisions.lock")
        with open(lock_path, "a+", encoding="utf-8") as lock_f:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
            try:
                try:
                    cur = _load_retro_state_strict(sdir)
                except RuntimeError as e:
                    print(str(e), file=sys.stderr)
                    return 1
                watches = list(cur.get("watches") or []) if isinstance(cur.get("watches"), list) else []
                found_w = None
                for w in watches:
                    if isinstance(w, dict) and str(w.get("id") or "") == wid:
                        if str(w.get("status") or "active") == "closed":
                            print(f"監視ルールは既に closed です: {wid}", file=sys.stderr)
                            return 2
                        w["status"] = "closed"
                        w["closedAt"] = now_s
                        w["closedReason"] = str(args.reason or "").strip()
                        found_w = w
                        break
                if found_w is None:
                    print(f"監視ルールが見つかりません: {wid}", file=sys.stderr)
                    return 2
                cur["watches"] = watches
                _write_retro_state_unlocked(sdir, cur)
            finally:
                fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)
        print(json.dumps(found_w, ensure_ascii=False))
        return 0
    return 2
