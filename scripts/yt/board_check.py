#!/usr/bin/env python3
"""YOUR TURN!!! の項目を、収集した対象一覧・手元のメモ・収集レシートとローカルで突き合わせる。

使い方:
  yt check missing --board <フォルダ> [--targets <ファイル>] [--notes <フォルダ> ...] [--changes <変更 JSON>] [--receipt <レシート JSON>] [--expected-sources <カンマ区切り>]
      集めた対象（--targets または --issues の 1 行 1 件ファイル、先頭トークンが URL または ID）、
      メモの「次にすること」（Next actions）の未完了チェック項目、および収集レシートの未確認発生源のうち、
      ボード（--changes 重ね合わせ後）のどの項目にも載っていないものを挙げる。

待ちの項目のローカル照合（yt board pending --plan の waiting が使う）:
  done_sections
      ボード JSON だけで決定的に分かる待ち・保留の変化を挙げる:
      - waitFor に書いた日付（YYYY-MM-DD）がすべて今日より前の WAITING 項目
      - waitFor に書いた別のボード項目 ID が DONE またはアーカイブ済み（ボード不在）の WAITING 項目
      - waitFor または session 欄でセッション完了を待っており状態確認が必要な WAITING 項目
      - 保留開始から 14 日以上経過した長期保留の ON HOLD 項目
      - セッションが紐づいており状態確認が必要な ON HOLD 項目
"""
import argparse
import datetime
import glob
import json
import os
import re
import sys

from yt.board_guard import BOARD_TODO_ID_RE, apply_update_patch, specific_target_url
from yt.util import iter_board_docs, parse_iso

DATE = re.compile(r"(?<!\d)(\d{4}-\d{2}-\d{2})(?!\d)")
TRACKER_ID = re.compile(r"(?<![A-Za-z0-9])[A-Z][A-Z0-9]*-\d+(?!\d)")
REPO_NUM_ID = re.compile(r"(?<![A-Za-z0-9_./-])([A-Za-z0-9][A-Za-z0-9-]*)/([A-Za-z0-9_.-]+)#(\d+)(?![A-Za-z0-9])")
BOARD_ITEM_ID = re.compile(r"(?<![^\s,、。()（）「」『』\[\]\"'`])(" + BOARD_TODO_ID_RE.pattern + r")(?![^\s,、。()（）「」『』\[\]\"'`])")
SESSION_ID_RE = re.compile(r"(?<![A-Za-z0-9_-])(session_[A-Za-z0-9_-]+)(?![A-Za-z0-9_-])")
SESSION_WAIT_RE = re.compile(r"セッション|session", re.I)
HOLD_STALE_DAYS = 14


def canonical_source_key(name: str) -> str:
    return re.sub(r"\s+", " ", str(name or "").strip().lower())


def load_board(folder):
    """{項目の ID: (項目, 項目を文字列にしたもの)}（_receipt 等の内部メタ文書は除く）"""
    return {
        doc_id: (item, json.dumps(item, ensure_ascii=False))
        for doc_id, item, _ in iter_board_docs(folder)
        if not doc_id.startswith("_")
    }


def load_receipt(folder):
    """収集レシート（_receipt.json）があれば辞書で返す。無ければ None。"""
    for doc_id, item, _ in iter_board_docs(folder):
        if doc_id == "_receipt":
            return item
    return None


def on_board(board, item_ids, needle_re):
    return any(i in item_ids or needle_re.search(text) for i, (_, text) in board.items())


def target_on_board(board, token: str) -> bool:
    """URL・owner/repo#N・課題キー・項目 ID のいずれかの先頭トークンがボード上に載っているかを判定する。"""
    s = (token or "").strip()
    if not s:
        return True
    if s in board:
        return True
    if re.match(r"^https?://", s, re.I):
        tu = specific_target_url(s)
        cand_ids = set()
        m_url = re.match(r"^https?://[^/\s?#]+/([^/\s?#]+)/([^/\s?#]+)/(?:pull|pulls|issues?|merge_requests)/(\d+)(?:$|[/?#])", s, re.I)
        if m_url:
            o, r, num = m_url.groups()
            cand_ids.update({f"pr-{o}-{r}-{num}", f"pr-{r}-{num}", f"issue-{o}-{r}-{num}", f"issue-{r}-{num}"})
        needle = re.compile(re.escape(s.rstrip("/")) + r"(?![A-Za-z0-9_/-])")
        if on_board(board, cand_ids, needle):
            return True
        if tu and any(specific_target_url(it.get("url")) == tu for it, _ in board.values()):
            return True
        return False
    m_repo = REPO_NUM_ID.fullmatch(s)
    if m_repo:
        owner, repo, num = m_repo.groups()
        ids = {f"issue-{owner}-{repo}-{num}", f"pr-{owner}-{repo}-{num}"}
        needle = re.compile(
            r"(?:(?<![A-Za-z0-9_./-])" + re.escape(s) + r"(?![A-Za-z0-9])|"
            r"/" + re.escape(owner) + r"/" + re.escape(repo) + r"/(?:issues?|pulls?|merge_requests)/" + re.escape(num) + r"(?!\d))"
        )
        return on_board(board, ids, needle)
    return on_board(board, {s, f"issue-{s}"}, re.compile(r"(?<![A-Za-z0-9])" + re.escape(s) + r"(?!\d)"))


def extract_issue_ids(text: str):
    return TRACKER_ID.findall(text) + [f"{m.group(1)}/{m.group(2)}#{m.group(3)}" for m in REPO_NUM_ID.finditer(text)]


def unchecked_notes(folders):
    """メモの「次にすること」の付いていない項目を (パス, 行番号, 文) で返す。archive の中は読まない。"""
    for folder in folders:
        expanded = os.path.expanduser(folder)
        if not os.path.isdir(expanded):
            continue
        for path in sorted(glob.glob(os.path.join(expanded, "**", "*.md"), recursive=True)):
            if "archive" in os.path.relpath(path, expanded).split(os.sep):
                continue
            try:
                with open(path, encoding="utf-8") as f:
                    lines = f.read().splitlines()
            except OSError:
                continue
            inside = False
            for idx, line in enumerate(lines, 1):
                if re.match(r"#+\s", line):
                    inside = re.match(r"#+\s*(?:次にすること|Next actions?)\s*$", line, re.I) is not None
                    continue
                m = re.match(r"\s*[-*]\s+\[ \]\s+(.*)", line)
                if inside and m:
                    yield path, idx + 1, m.group(1).strip()


def note_on_board(board, path, text):
    stem = os.path.splitext(os.path.basename(path))[0]
    if any(i.startswith(f"note-{stem}") or f"{stem}.md" in t for i, (_, t) in board.items()):
        return True
    if any(re.search(r"(?<![A-Za-z0-9_-])" + re.escape(i) + r"(?![A-Za-z0-9_-])", text) for i in board):
        return True
    return any(target_on_board(board, x) for x in extract_issue_ids(text))


def _overlay_changes(board, changes_path):
    """書き込み予定の変更 JSON（{"<id>": {...}}）を board.writes と同じ CLEAR 規則でメモリ上の board へ重ねて返す。"""
    if not changes_path:
        return board
    try:
        with open(changes_path, encoding="utf-8") as f:
            changes = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit(f"変更のファイルを読めない: {e}")
    if not isinstance(changes, dict) or not all(isinstance(v, dict) for v in changes.values()):
        sys.exit('変更のファイルは {"<項目の ID>": {欄: 値}} の形で書く')
    from yt.board import CLEAR, FORBIDDEN, _coalesce_duplicate_new_items

    raw_board_dicts = {k: v[0] for k, v in board.items() if isinstance(v, tuple) and v and isinstance(v[0], dict)}
    changes = _coalesce_duplicate_new_items(raw_board_dicts, changes, quiet=True)
    merged = dict(board)
    for item_id, patch in changes.items():
        if str(item_id).startswith("_"):
            continue
        cleaned = {k: v for k, v in patch.items() if k not in FORBIDDEN}
        old = merged[item_id][0] if item_id in merged else None
        if old is not None:
            cur = dict(old)
            moved = any(k in patch and patch[k] != old.get(k) for k in ("column", "ask"))
            if moved:
                keep_wait_for = "column" not in patch and "waitFor" not in patch
                for ck, cv in CLEAR.items():
                    if keep_wait_for and ck == "waitFor":
                        continue
                    cur[ck] = cv
            cur = apply_update_patch(cur, cleaned)
        else:
            cur = apply_update_patch({}, cleaned)
        merged[item_id] = (cur, json.dumps(cur, ensure_ascii=False))
    return merged


def _load_receipt_override(receipt_path):
    """--receipt で渡された今回のレシート JSON（sources 配列 / _receipt 辞書 / board receipt 出力配列）を読む。"""
    try:
        with open(receipt_path, encoding="utf-8") as f:
            raw = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit(f"レシートのファイルを読めない: {e}")
    if isinstance(raw, list):
        if raw and isinstance(raw[0], dict):
            if isinstance(raw[0].get("data"), dict) and isinstance(raw[0]["data"].get("sources"), list):
                return raw[0]["data"]
            fp = raw[0].get("file_path")
            if isinstance(fp, str) and fp.strip() and os.path.isfile(fp):
                try:
                    with open(fp, encoding="utf-8") as ff:
                        fp_data = json.load(ff)
                    if isinstance(fp_data, dict) and isinstance(fp_data.get("sources"), list):
                        return fp_data
                except (OSError, ValueError) as e:
                    sys.exit(f"レシートの file_path を読めない（{fp}）: {e}")
        if all(isinstance(x, dict) and "name" in x for x in raw):
            return {"sources": raw}
        sys.exit("レシート JSON の形式が不正です（sources 配列または board receipt 出力を指定してください）")
    if isinstance(raw, dict):
        if isinstance(raw.get("data"), dict) and isinstance(raw["data"].get("sources"), list):
            return raw["data"]
        if isinstance(raw.get("sources"), list):
            return raw
    sys.exit("レシート JSON の形式が不正です（sources 配列または board receipt 出力を指定してください）")


def missing(args):
    board = _overlay_changes(load_board(args.board), getattr(args, "changes", ""))
    found, failed = [], []

    target_files = getattr(args, "targets", None) or []
    if not target_files:
        failed.append("対象一覧（--targets が無いので見ていない）")
    for tfile in target_files:
        try:
            with open(tfile, encoding="utf-8") as f:
                for raw in f:
                    line = raw.strip()
                    if not line or line.startswith("#"):
                        continue
                    head = line.split()[0]
                    if not target_on_board(board, head):
                        found.append(f"- 収集対象: {line}")
        except OSError:
            failed.append(f"収集対象（{tfile} を読めない）")

    for path, n, text in unchecked_notes(args.notes or []):
        if not note_on_board(board, path, text):
            found.append(f"- メモ: {path}:{n} {text}")

    receipt_override = getattr(args, "receipt", "")
    receipt_doc = _load_receipt_override(receipt_override) if receipt_override else load_receipt(args.board)
    seen_sources = {}
    if isinstance(receipt_doc, dict) and isinstance(receipt_doc.get("sources"), list):
        for s in receipt_doc["sources"]:
            if not isinstance(s, dict):
                continue
            sname = str(s.get("name") or "").strip()
            if not sname:
                continue
            canon = canonical_source_key(sname)
            seen_sources[canon] = s
            first_word = canon.split(" ", 1)[0]
            if first_word:
                seen_sources.setdefault(first_word, s)
            if s.get("status") == "unverified":
                reason = str(s.get("reason") or "連携切れ・取得失敗").strip()
                msg = f"未確認の発生源: {sname}（{reason}）"
                found.append(f"- {msg}")
                failed.append(msg)

    expected = [x.strip() for x in (args.expected_sources or "").split(",") if x.strip()]
    for exp in expected:
        ec = canonical_source_key(exp)
        if ec not in seen_sources:
            msg = f"未確認の発生源: {exp}（収集レシートに記録なし）"
            found.append(f"- {msg}")
            failed.append(msg)

    print("## ボードに無い対象")
    print("\n".join(found) if found else "なし")
    print("\n## 取得できなかったもの")
    print("\n".join(f"- {x}" for x in failed) if failed else "なし")


def _latest_hold_touch(item):
    best = None
    for k in ("holdAt", "updatedAt", "repliedAt", "handledAt"):
        dt = parse_iso(item.get(k, ""))
        if dt is not None and (best is None or dt > best):
            best = dt
    return best


def _hold_start_for_stale(item):
    dt_hold = parse_iso(item.get("holdAt", ""))
    return dt_hold if dt_hold is not None else _latest_hold_touch(item)


def done_sections(board, today=""):
    """[(見出し, 行の一覧)]。ボード JSON だけで決定的に分かる待ち・保留の見直し対象を返す。"""
    today = (today or "").strip() or datetime.date.today().isoformat()
    try:
        today_date = datetime.date.fromisoformat(today)
    except ValueError:
        sys.exit(f"--today は有効な YYYY-MM-DD で指定してください（{today!r}）")
    dated, item_done, session_check = [], [], []
    hold_stale, hold_sessions = [], []
    for item_id, (item, _) in sorted(board.items()):
        col = item.get("column") or "you"
        if col == "done":
            continue
        if col == "you" and bool(item.get("hold")):
            last_dt = _hold_start_for_stale(item)
            if last_dt is not None:
                age_days = (today_date - last_dt.date()).days
                if age_days >= HOLD_STALE_DAYS:
                    hold_stale.append(f"- {item_id}: {last_dt.date().isoformat()} から {age_days} 日経過")
            h_sids = set(SESSION_ID_RE.findall(str(item.get("waitFor") or "")))
            raw_hs = str(item.get("session") or "").strip()
            if raw_hs:
                h_sids.add(raw_hs)
            if h_sids:
                hold_sessions.append(f"- {item_id}: {', '.join(sorted(h_sids))}")
            continue
        if col != "waiting":
            continue
        wait_for = str(item.get("waitFor", ""))
        dates = DATE.findall(wait_for)
        if dates and max(dates) < today:
            dated.append(f"- {item_id}: {max(dates)} を過ぎた（{wait_for}）")
        for ref_id in sorted({m.group(1) for m in BOARD_ITEM_ID.finditer(wait_for)}):
            if ref_id == item_id:
                continue
            ref_entry = board.get(ref_id)
            if ref_entry is None:
                item_done.append(f"- {item_id}: 参照先 {ref_id} がアーカイブ済みまたは不在（{wait_for}）")
            elif (ref_entry[0].get("column") or "you") == "done":
                item_done.append(f"- {item_id}: 参照先 {ref_id} が DONE（{wait_for}）")
        sess_ids = sorted({m.group(1) for m in SESSION_ID_RE.finditer(wait_for)})
        if sess_ids:
            session_check.append(f"- {item_id}: {', '.join(sess_ids)}（{wait_for}）")
        elif item.get("session") and SESSION_WAIT_RE.search(wait_for):
            session_check.append(f"- {item_id}: {item['session']}（{wait_for}）")

    return [
        ("日付を過ぎた待ちの項目", dated),
        ("参照先の項目が終わった待ちの項目", item_done),
        ("セッション状態の確認が必要な待ちの項目", session_check),
        ("長期保留（見直し対象）の ON HOLD の項目", hold_stale),
        ("セッション状態の確認が必要な ON HOLD の項目", hold_sessions),
    ]


def main(argv=None) -> int:
    p = argparse.ArgumentParser(prog="yt check")
    sub = p.add_subparsers(dest="cmd", required=True)
    m = sub.add_parser("missing")
    m.add_argument("--board", required=True)
    m.add_argument("--changes", default="")
    m.add_argument("--receipt", default="")
    m.add_argument("--targets", "--issues", dest="targets", action="append", default=[], help="収集した対象一覧ファイル（1 行 1 件、先頭が URL または ID。複数指定可）")
    m.add_argument("--notes", action="append")
    m.add_argument("--expected-sources", default="")
    args = p.parse_args(argv)
    if not os.path.isdir(args.board):
        sys.exit(f"ボードのフォルダが無い: {args.board}")
    missing(args)
    return 0


if __name__ == "__main__":
    sys.exit(main())
