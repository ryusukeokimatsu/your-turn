"""Immutable append-only Decision Trace (decisions-YYYY-MM.jsonl) and retro cursor."""
import argparse
import datetime
import fcntl
import glob
import json
import os
import re
import sys
import tempfile
from typing import Any, Dict, List, Optional, Set, Tuple

from yt.config import config_paths, state_dir
from yt.retro_collect import exported_replies

EXCLUDED_REPLIES = {"already done", "済んだ"}
ISO_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}")
FENCE_RE = re.compile(r"^ {0,3}(```|~~~)")
DEFAULT_NUDGE_MIN_DECISIONS = 20
DEFAULT_NUDGE_MIN_DAYS = 14
NUDGE_DISABLE_VALUES = {"なし", "none", "off", "false", "disable", "disabled", "無効", "しない", "使わない", "no"}
NUDGE_DEFAULT_VALUES = {"既定", "デフォルト", "標準", "default", "auto"}


def _resolve_state_dir(override: Optional[str] = None) -> str:
    if override:
        return os.path.expanduser(override)
    return state_dir()


def _decisions_glob(sdir: str) -> List[str]:
    return sorted(glob.glob(os.path.join(sdir, "decisions-*.jsonl")))


def _existing_keys(sdir: str) -> Set[Tuple[str, str]]:
    keys: Set[Tuple[str, str]] = set()
    for path in _decisions_glob(sdir):
        try:
            with open(path, encoding="utf-8") as f:
                for line in f:
                    if not line.strip():
                        continue
                    try:
                        obj = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(obj, dict):
                        did = str(obj.get("id") or "").strip()
                        rat = str(obj.get("repliedAt") or "").strip()
                        if did and rat:
                            keys.add((did, rat))
        except OSError:
            continue
    return keys


def _month_key(replied_at: str) -> str:
    if len(replied_at) >= 7 and ISO_DATE_RE.match(replied_at):
        return replied_at[:7]
    return "unknown"


def _parse_iso_utc(raw: str) -> Optional[datetime.datetime]:
    s = (raw or "").strip()
    if not s:
        return None
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", s):
        s = s + "T00:00:00+00:00"
    elif s.endswith(("Z", "z")):
        s = s[:-1] + "+00:00"
    try:
        dt = datetime.datetime.fromisoformat(s)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.timezone.utc)
        return dt.astimezone(datetime.timezone.utc)
    except (ValueError, OverflowError):
        return None


def _ts_gt(a: str, b: str) -> bool:
    da, db = _parse_iso_utc(a), _parse_iso_utc(b)
    if da is not None and db is not None:
        return da > db
    return a > b


def _ts_ge(a: str, b: str) -> bool:
    da, db = _parse_iso_utc(a), _parse_iso_utc(b)
    if da is not None and db is not None:
        return da >= db
    return a >= b


def _ts_max(a: str, b: str) -> str:
    if not a:
        return b
    if not b:
        return a
    da, db = _parse_iso_utc(a), _parse_iso_utc(b)
    if da is not None and db is not None:
        return a if da >= db else b
    if da is not None:
        return a
    if db is not None:
        return b
    return a if a >= b else b


def sync_board_decisions(board_dirs: List[str], out_dir: Optional[str] = None) -> int:
    """Append unseen board decisions (excluding Already done / 済んだ) into decisions-YYYY-MM.jsonl."""
    sdir = _resolve_state_dir(out_dir)
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    collected: Dict[Tuple[str, str], Dict[str, Any]] = {}
    for folder in board_dirs:
        if not folder or not os.path.isdir(folder):
            continue
        for r in exported_replies(folder):
            reply_s = str(r.get("reply") or "").strip()
            if reply_s.lower() in EXCLUDED_REPLIES:
                continue
            key = (str(r.get("id") or "").strip(), str(r.get("repliedAt") or "").strip())
            if not key[0] or not key[1]:
                continue
            if key not in collected:
                collected[key] = r

    if not collected:
        return 0

    now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    lock_path = os.path.join(sdir, ".decisions.lock")
    appended = 0
    with open(lock_path, "a+", encoding="utf-8") as lock_f:
        fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
        try:
            seen = _existing_keys(sdir)
            by_month: Dict[str, List[Dict[str, Any]]] = {}
            for key, r in sorted(collected.items(), key=lambda kv: (kv[1]["repliedAt"], kv[0][0])):
                if key in seen:
                    continue
                seen.add(key)
                rec = {
                    "id": key[0],
                    "repliedAt": key[1],
                    "reply": str(r.get("reply") or ""),
                    "replyNote": str(r.get("replyNote") or ""),
                    "recommended": str(r.get("recommended") or ""),
                    "adopted": bool(r.get("adopted")),
                    "title": str(r.get("title") or ""),
                    "url": str(r.get("url") or ""),
                    "work": str(r.get("work") or ""),
                    "state": str(r.get("state") or ""),
                    "doneBy": str(r.get("doneBy") or ""),
                    "source": "board",
                    "recordedAt": now_iso,
                }
                by_month.setdefault(_month_key(key[1]), []).append(rec)

            for ym, rows in sorted(by_month.items()):
                path = os.path.join(sdir, f"decisions-{ym}.jsonl")
                with open(path, "a", encoding="utf-8") as f:
                    for rec in rows:
                        f.write(json.dumps(rec, ensure_ascii=False) + "\n")
                        appended += 1
                    f.flush()
                    os.fsync(f.fileno())
                os.chmod(path, 0o600)
        finally:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)
    return appended


def load_decisions(out_dir: Optional[str] = None) -> List[Dict[str, Any]]:
    sdir = _resolve_state_dir(out_dir)
    if not os.path.isdir(sdir):
        return []
    rows: List[Dict[str, Any]] = []
    seen: Set[Tuple[str, str]] = set()
    for path in _decisions_glob(sdir):
        try:
            with open(path, encoding="utf-8") as f:
                for line in f:
                    if not line.strip():
                        continue
                    try:
                        obj = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(obj, dict):
                        continue
                    key = (str(obj.get("id") or ""), str(obj.get("repliedAt") or ""))
                    if key[0] and key[1] and key not in seen:
                        seen.add(key)
                        rows.append(obj)
        except OSError:
            continue
    rows.sort(key=lambda x: (str(x.get("repliedAt") or ""), str(x.get("id") or "")))
    return rows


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
    last_run_at: Optional[str] = None,
    last_nudged_at: Optional[str] = None,
) -> Dict[str, Any]:
    updated = dict(cur)
    existing_cursor = str(updated.get("last_retro_at") or "").strip()
    if last_retro_at:
        updated["last_retro_at"] = _ts_max(existing_cursor, last_retro_at)
    if last_run_at:
        existing_run = str(updated.get("last_run_at") or "").strip()
        updated["last_run_at"] = _ts_max(existing_run, last_run_at)
    if last_nudged_at:
        existing_nudged = str(updated.get("last_nudged_at") or "").strip()
        updated["last_nudged_at"] = _ts_max(existing_nudged, last_nudged_at)
    if summarized_keys is not None:
        merged_keys = {str(k) for k in (updated.get("summarized_keys") or []) if isinstance(k, str) and k}
        merged_keys.update(str(k) for k in summarized_keys if str(k))
        updated["summarized_keys"] = sorted(merged_keys)
    return updated


def _write_retro_state_unlocked(sdir: str, data: Dict[str, Any]) -> None:
    path = os.path.join(sdir, "retro-state.json")
    fd, tmp = tempfile.mkstemp(prefix=".retro-state.", suffix=".tmp", dir=sdir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
            f.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def save_retro_state(
    last_retro_at: str,
    summarized_keys: Optional[List[str]] = None,
    out_dir: Optional[str] = None,
    last_run_at: Optional[str] = None,
    last_nudged_at: Optional[str] = None,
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
                last_run_at=last_run_at,
                last_nudged_at=last_nudged_at,
            )
            _write_retro_state_unlocked(sdir, updated)
        finally:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)


def _decision_key(row: Dict[str, Any]) -> str:
    return f"{row.get('id') or ''}\0{row.get('repliedAt') or ''}"


def _strip_parens(text: str) -> str:
    prev = None
    cur = text
    while prev != cur:
        prev = cur
        cur = re.sub(r"（[^（）]*）|\([^()]*\)", "", cur)
    return cur


def _select_unsummarized(
    all_rows: List[Dict[str, Any]],
    state: Dict[str, Any],
) -> Tuple[List[Dict[str, Any]], str]:
    existing_keys = {str(k) for k in (state.get("summarized_keys") or []) if isinstance(k, str)}
    has_summarized_keys = "summarized_keys" in state and isinstance(state.get("summarized_keys"), list)
    cursor = str(state.get("last_retro_at") or "").strip()
    if has_summarized_keys:
        rows = [r for r in all_rows if _decision_key(r) not in existing_keys]
        label = f"前回以降（未集計・前回末尾 {cursor}）" if cursor else "前回以降（未集計）"
    else:
        rows = [
            r for r in all_rows
            if not cursor or _ts_gt(str(r.get("repliedAt") or ""), cursor)
        ]
        label = f"{cursor} より後" if cursor else "全期間"
    return rows, label


def load_nudge_config(profile_path: Optional[str] = None) -> Tuple[bool, int, int]:
    """profile.md の `- 振り返りの促し:` / `- Retro nudge:` を読み取り `(enabled, min_decisions, min_days)` を返す。"""
    p = os.path.expanduser(profile_path) if profile_path is not None else config_paths()[2]
    if not p or not os.path.isfile(p):
        return True, DEFAULT_NUDGE_MIN_DECISIONS, DEFAULT_NUDGE_MIN_DAYS

    fence: Optional[Tuple[str, int]] = None
    raw_val: Optional[str] = None
    with open(p, encoding="utf-8", errors="ignore") as f:
        for line in f:
            s = line.rstrip("\r\n")
            if fence is not None:
                m_close = re.match(r"^ {0,3}(`{3,}|~{3,})[ \t]*$", s)
                if m_close and m_close.group(1)[0] == fence[0] and len(m_close.group(1)) >= fence[1]:
                    fence = None
                continue
            m_open = re.match(r"^ {0,3}(`{3,}|~{3,})(.*)$", s)
            if m_open:
                f_marker, f_info = m_open.group(1), m_open.group(2)
                if not (f_marker[0] == "`" and "`" in f_info):
                    fence = (f_marker[0], len(f_marker))
                    continue
            m = re.match(
                r"^[ \t]*-[ \t]*(?:\*\*)?(?:振り返りの促し|Retro nudge)(?:\*\*)?[ \t]*[:：][ \t]*(.*)$",
                s,
                re.I,
            )
            if m:
                raw_val = m.group(1).strip()

    if raw_val is None:
        return True, DEFAULT_NUDGE_MIN_DECISIONS, DEFAULT_NUDGE_MIN_DAYS

    head = _strip_parens(raw_val).strip()
    head_clean = head.strip("`\"' ").lower()
    if head_clean in NUDGE_DISABLE_VALUES:
        return False, DEFAULT_NUDGE_MIN_DECISIONS, DEFAULT_NUDGE_MIN_DAYS
    if not head_clean or head_clean in NUDGE_DEFAULT_VALUES:
        return True, DEFAULT_NUDGE_MIN_DECISIONS, DEFAULT_NUDGE_MIN_DAYS

    min_decisions = DEFAULT_NUDGE_MIN_DECISIONS
    min_days = DEFAULT_NUDGE_MIN_DAYS
    mc = re.search(r"(?<![A-Za-z0-9_.\-+])([1-9]\d*)\s*(?:件|decisions?|items?)(?![A-Za-z0-9_])", head, re.I)
    if mc:
        min_decisions = int(mc.group(1))
    md = re.search(r"(?<![A-Za-z0-9_.\-+])([1-9]\d*)\s*(?:日|days?|d(?![A-Za-z]))", head, re.I)
    if md:
        min_days = int(md.group(1))
    return True, min_decisions, min_days


def _evaluate_nudge_with_state(
    state: Dict[str, Any],
    all_rows: List[Dict[str, Any]],
    now_dt: datetime.datetime,
    enabled: bool,
    min_decisions: int,
    min_days: int,
) -> Dict[str, Any]:
    rows, _ = _select_unsummarized(all_rows, state)
    unsummarized = len(rows)
    non_adopted = sum(1 for r in rows if str(r.get("recommended") or "").strip() and not r.get("adopted"))

    candidates: List[Tuple[datetime.datetime, str, str]] = []
    for key in ("last_run_at", "last_retro_at", "last_nudged_at"):
        ts = str(state.get(key) or "").strip()
        if ts:
            dt_val = _parse_iso_utc(ts)
            if dt_val is not None:
                candidates.append((dt_val, ts, key))

    anchor_dt: Optional[datetime.datetime] = None
    anchor_at = ""
    anchor_source = ""
    if candidates:
        anchor_dt, anchor_at, anchor_source = max(
            candidates,
            key=lambda x: (x[0], 1 if x[2] == "last_nudged_at" else 0),
        )
    else:
        oldest_pair: Optional[Tuple[datetime.datetime, str]] = None
        for r in rows:
            rat = str(r.get("repliedAt") or "").strip()
            dt_r = _parse_iso_utc(rat)
            if dt_r is not None and (oldest_pair is None or dt_r < oldest_pair[0]):
                oldest_pair = (dt_r, rat)
        if oldest_pair is not None:
            anchor_dt, anchor_at = oldest_pair
            anchor_source = "oldest_unsummarized"

    elapsed_days: Optional[int] = None
    if anchor_dt is not None:
        elapsed_days = max(0, int((now_dt - anchor_dt).total_seconds() // 86400))

    should_nudge = False
    if not enabled:
        reason = "disabled"
    elif unsummarized < min_decisions:
        reason = "below_decision_threshold"
    elif elapsed_days is None:
        reason = "no_anchor_timestamp"
    elif elapsed_days < min_days:
        reason = "below_day_threshold"
    else:
        should_nudge = True
        reason = "threshold_met"

    message = (
        f"振り返りの目安: 未集計の判断が {unsummarized} 件（うち推奨非採用 {non_adopted} 件、{elapsed_days} 日経過）溜まっています。必要なら /your-turn:retro を実行してください"
        if should_nudge
        else ""
    )

    return {
        "shouldNudge": should_nudge,
        "reason": reason,
        "enabled": enabled,
        "minDecisions": min_decisions,
        "minDays": min_days,
        "unsummarized": unsummarized,
        "nonAdopted": non_adopted,
        "elapsedDays": elapsed_days,
        "anchorAt": anchor_at,
        "anchorSource": anchor_source,
        "recorded": False,
        "message": message,
    }


def evaluate_retro_nudge(
    state_dir_override: Optional[str] = None,
    profile_path: Optional[str] = None,
    now_iso: Optional[str] = None,
    record: bool = False,
) -> Dict[str, Any]:
    if now_iso is not None:
        if not str(now_iso).strip():
            raise ValueError("--now に空文字列は指定できません")
        now_dt = _parse_iso_utc(now_iso)
        if now_dt is None:
            raise ValueError(f"--now の日時形式が不正です: {now_iso}")
    else:
        now_dt = datetime.datetime.now(datetime.timezone.utc)
    now_str = now_dt.strftime("%Y-%m-%dT%H:%M:%SZ")

    sdir = _resolve_state_dir(state_dir_override)
    enabled, min_decisions, min_days = load_nudge_config(profile_path)
    all_rows = load_decisions(out_dir=sdir)

    if not record:
        state = load_retro_state(out_dir=sdir)
        return _evaluate_nudge_with_state(state, all_rows, now_dt, enabled, min_decisions, min_days)

    os.makedirs(sdir, mode=0o700, exist_ok=True)
    lock_path = os.path.join(sdir, ".decisions.lock")
    with open(lock_path, "a+", encoding="utf-8") as lock_f:
        fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
        try:
            state = _load_retro_state_strict(sdir)
            res = _evaluate_nudge_with_state(state, all_rows, now_dt, enabled, min_decisions, min_days)
            if res["shouldNudge"]:
                updated = _merge_retro_state_fields(state, last_nudged_at=now_str)
                _write_retro_state_unlocked(sdir, updated)
                res["recorded"] = True
            return res
        finally:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)


def main_sync(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt retro sync-decisions")
    p.add_argument("--board", action="append", required=True, help="読み取るボード書き出しディレクトリ")
    p.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")
    args = p.parse_args(argv)
    n = sync_board_decisions(list(args.board or []), out_dir=args.state_dir or None)
    print(json.dumps({"synced": n}, ensure_ascii=False))
    return 0


def main_summary(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt retro summary")
    p.add_argument("--since", default="", help="集計開始日時（YYYY-MM-DD または ISO8601。省略時は retro-state.json）")
    p.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")
    p.add_argument("--update-cursor", action="store_true", help="集計済み履歴を retro-state.json に記録する")
    p.add_argument("--json", action="store_true", help="JSON 形式で出力する")
    args = p.parse_args(argv)

    sdir = _resolve_state_dir(args.state_dir or None)
    state = load_retro_state(out_dir=sdir)
    all_rows = load_decisions(out_dir=sdir)
    since = (args.since or "").strip()
    existing_keys = set(str(k) for k in (state.get("summarized_keys") or []) if isinstance(k, str))
    has_summarized_keys = "summarized_keys" in state and isinstance(state.get("summarized_keys"), list)
    cursor = str(state.get("last_retro_at") or "").strip()

    if since:
        if not ISO_DATE_RE.match(since) or _parse_iso_utc(since) is None:
            sys.exit("--since は有効な YYYY-MM-DD（または ISO8601）で指定してください")
        rows = [
            r for r in all_rows
            if _ts_ge(str(r.get("repliedAt") or ""), since)
        ]
        window_label = f"{since} 以降"
    else:
        rows, window_label = _select_unsummarized(all_rows, state)

    with_rec = [r for r in rows if str(r.get("recommended") or "").strip()]
    adopted = [r for r in with_rec if r.get("adopted")]
    rejected = [r for r in with_rec if not r.get("adopted")]
    rate = (len(adopted) / len(with_rec) * 100.0) if with_rec else 0.0

    if args.update_cursor:
        merged_keys = set(existing_keys)
        if cursor and not has_summarized_keys:
            for r in all_rows:
                if not _ts_gt(str(r.get("repliedAt") or ""), cursor):
                    merged_keys.add(_decision_key(r))
        merged_keys.update(_decision_key(r) for r in rows)
        new_cursor = cursor
        for r in rows:
            new_cursor = _ts_max(new_cursor, str(r.get("repliedAt") or ""))
        run_now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        save_retro_state(new_cursor, summarized_keys=sorted(merged_keys), out_dir=sdir, last_run_at=run_now)

    if args.json:
        print(
            json.dumps(
                {
                    "window": window_label,
                    "total": len(rows),
                    "withRecommendation": len(with_rec),
                    "adopted": len(adopted),
                    "rejected": len(rejected),
                    "adoptionRate": round(rate, 1) if with_rec else None,
                    "nonAdopted": [
                        {
                            "id": r.get("id"),
                            "repliedAt": r.get("repliedAt"),
                            "recommended": r.get("recommended"),
                            "reply": r.get("reply"),
                        }
                        for r in rejected
                    ],
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0

    lines = [
        f"# 判断履歴サマリ（{window_label}）",
        f"- 判断件数: {len(rows)} 件",
        f"- おすすめ付き: {len(with_rec)} 件",
    ]
    if with_rec:
        lines.append(f"- おすすめ採用: {len(adopted)}/{len(with_rec)} 件（{rate:.1f}%）")
    else:
        lines.append("- おすすめ採用: 0 件（母数なし）")
    if rejected:
        lines.append("- 非採用の内訳:")
        for r in rejected:
            lines.append(
                f"  - {r.get('id')} ({r.get('repliedAt')}): おすすめ `{r.get('recommended')}` → 選択 `{r.get('reply') or r.get('replyNote')}`"
            )
    print("\n".join(lines))
    return 0


def main_nudge(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt retro nudge")
    p.add_argument("--profile", default=None, help="profile.md パスの上書き")
    p.add_argument("--state-dir", default="", help="decisions JSONL 保存先ディレクトリの上書き")
    p.add_argument("--now", default=None, help="現在日時の上書き（YYYY-MM-DD または ISO8601）")
    p.add_argument("--record", action="store_true", help="通知した場合に last_nudged_at を retro-state.json に記録する")
    p.add_argument("--json", action="store_true", help="JSON 形式で出力する")
    args = p.parse_args(argv)

    try:
        res = evaluate_retro_nudge(
            state_dir_override=args.state_dir or None,
            profile_path=args.profile,
            now_iso=args.now,
            record=args.record,
        )
    except ValueError as e:
        print(str(e), file=sys.stderr)
        return 2
    except RuntimeError as e:
        print(str(e), file=sys.stderr)
        return 1

    if args.json:
        print(json.dumps(res, ensure_ascii=False, indent=2))
        return 0
    if res["shouldNudge"]:
        print(res["message"])
    return 0
