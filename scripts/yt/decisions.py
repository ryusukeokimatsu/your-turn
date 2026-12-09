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

from yt.config import state_dir
from yt.retro_collect import exported_replies

EXCLUDED_REPLIES = {"already done", "済んだ"}
ISO_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}")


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
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    return dt.astimezone(datetime.timezone.utc)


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
    return a if _ts_ge(a, b) else b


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


def save_retro_state(
    last_retro_at: str,
    summarized_keys: Optional[List[str]] = None,
    out_dir: Optional[str] = None,
    last_run_at: Optional[str] = None,
) -> None:
    sdir = _resolve_state_dir(out_dir)
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    path = os.path.join(sdir, "retro-state.json")
    lock_path = os.path.join(sdir, ".decisions.lock")
    with open(lock_path, "a+", encoding="utf-8") as lock_f:
        fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
        try:
            cur = load_retro_state(out_dir=sdir)
            existing_cursor = str(cur.get("last_retro_at") or "").strip()
            if last_retro_at:
                cur["last_retro_at"] = _ts_max(existing_cursor, last_retro_at)
            if last_run_at:
                existing_run = str(cur.get("last_run_at") or "").strip()
                cur["last_run_at"] = _ts_max(existing_run, last_run_at)
            if summarized_keys is not None:
                merged_keys = {str(k) for k in (cur.get("summarized_keys") or []) if isinstance(k, str) and k}
                merged_keys.update(str(k) for k in summarized_keys if str(k))
                cur["summarized_keys"] = sorted(merged_keys)
            fd, tmp = tempfile.mkstemp(prefix=".retro-state.", suffix=".tmp", dir=sdir)
            try:
                with os.fdopen(fd, "w", encoding="utf-8") as f:
                    json.dump(cur, f, ensure_ascii=False, indent=2)
                    f.write("\n")
                os.chmod(tmp, 0o600)
                os.replace(tmp, path)
            except Exception:
                if os.path.exists(tmp):
                    os.unlink(tmp)
                raise
        finally:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)


def _decision_key(row: Dict[str, Any]) -> str:
    return f"{row.get('id') or ''}\0{row.get('repliedAt') or ''}"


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
        if not ISO_DATE_RE.match(since):
            sys.exit("--since は YYYY-MM-DD（または ISO8601）で指定してください")
        rows = [
            r for r in all_rows
            if _ts_ge(str(r.get("repliedAt") or ""), since)
        ]
        window_label = f"{since} 以降"
    elif has_summarized_keys:
        rows = [r for r in all_rows if _decision_key(r) not in existing_keys]
        window_label = f"前回以降（未集計・前回末尾 {cursor}）" if cursor else "前回以降（未集計）"
    else:
        rows = [
            r for r in all_rows
            if not cursor or _ts_gt(str(r.get("repliedAt") or ""), cursor)
        ]
        window_label = f"{cursor} より後" if cursor else "全期間"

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
