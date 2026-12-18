#!/usr/bin/env python3
"""振り返りの材料を、Claude Code のセッションの記録から、毎回同じ数え方で集める。

使い方:
  collect.py [--since YYYY-MM-DD] --out <書き出すフォルダ> [--board <フォルダ> ...] [--skills <フォルダ>]
  collect.py --replies-only [--since YYYY-MM-DD] --board <フォルダ> [--board <フォルダ> ...] --out <書き出すフォルダ>

標準出力に、数えた結果を Markdown で出す（--replies-only のときは replies.jsonl だけを書き出して件数を 1 行で出す）。
<書き出すフォルダ> には、次のファイルを書く。会話や返事の中身を含むので、書き出すフォルダはリポジトリの外にする。
- messages.jsonl: 人が打った発言を 1 行 1 件（読む手順で、訂正かどうかを判定するのに使う。--replies-only では書かない）
- replies.jsonl: YOUR TURN!!! の返事を 1 行 1 件。項目の ID と repliedAt が同じものは 1 件にする。
  返事の履歴（replies）または単発返事の項目に detail・choices・state があれば保持し、doneBy、おすすめの答え（recommended）、
  おすすめの答えを選んだか（adopted。補足の中身は見ない）を出す。url と work は、戻す PR を探すのに使う。
  拾う元は 2 つある。--board に渡したフォルダ（Artifact の read_db に out_dir を付けて、collection items と
  archive を書き出したもの）と、セッションが out_dir を付けずに read_db で読んだ結果である。
  項目の返事の履歴（replies）と、最新の返事（reply・replyNote・repliedAt）の両方を拾う。

スキルを使った跡は、次の 3 つから数える。サブエージェントの記録（subagents/ の下）は、本体と分けて数える。
- Skill ツールの呼び出し（Plugin 名前空間 your-turn:board 等を含む）
- スキルのファイル（SKILL.md、references/、playbooks/）の読み込み。Read ツールと、Bash の cat・sed・head など
- ほかのセッションとエージェントへの依頼文（create_session、start_session、send_message、Agent）に書いたスキルの名前
"""
import argparse
import collections
import datetime
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile

from yt.config import state_dir as _default_state_dir

EXCLUDED_REPLIES = {"already done", "済んだ"}


def is_excluded_reply(r):
    """振り返り集計対象外のクイック終了返事（Already done / 済んだ）か。"""
    return str((r or {}).get("reply") or "").strip().lower() in EXCLUDED_REPLIES


def compute_ask_version(detail, choices=None, choice_bindings=None):
    """質問内容（detail / choices / choiceBindings）から決定的な短い版ハッシュ（12桁）を算出する。"""
    d_norm = str(detail or "").replace("\r\n", "\n").replace("\r", "\n").strip()
    c_norm = [str(c) for c in (choices or []) if isinstance(c, str) and c]
    cb_norm = choice_bindings if isinstance(choice_bindings, dict) and choice_bindings else None
    if not d_norm and not c_norm and cb_norm is None:
        return ""
    payload = {"detail": d_norm, "choices": c_norm}
    if cb_norm is not None:
        payload["choiceBindings"] = cb_norm
    raw = json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()[:12]

REMINDER = re.compile(
    r"<(system-reminder|artifact-view-context|command-message|command-name|command-args|local-command-stdout)\b[^>]*>.*?</\1>",
    re.S,
)
READERS = {"cat", "sed", "head", "tail", "less", "more", "bat", "nl", "view"}
SKILL_FILE = re.compile(r"(?:^|[\s'\"/=])([a-z0-9-]+)/(SKILL\.md|(?:references|playbooks)/[^\s'\"|;&)<>]+\.md)")
DELEGATE = ("create_session", "start_session", "send_message")
DEFAULT_SKILLS = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "skills"))
LEGACY_SKILL_MAP = {
    "flow-board": "board",
    "flow-build": "work",
    "flow-decide": "work",
    "flow-pr-fix": "work",
    "flow-pr-review": "review",
    "flow-retro": "retro",
}


def normalize_own_skill(raw_name, own_set):
    """自プラグイン（your-turn: または無印）のスキル名（旧名を含む）を現行スキル名へ正規化する。他プラグインは None。"""
    if not isinstance(raw_name, str) or not raw_name:
        return None
    if ":" in raw_name:
        ns, _, short = raw_name.partition(":")
        if ns != "your-turn":
            return None
        mapped = LEGACY_SKILL_MAP.get(short, short)
        return mapped if mapped in own_set else None
    mapped = LEGACY_SKILL_MAP.get(raw_name, raw_name)
    return mapped if mapped in own_set else None


def text_of(content):
    """発言の本文。ツールの結果だけの発言は None。"""
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return None
    if any(isinstance(x, dict) and x.get("type") == "tool_result" for x in content):
        return None
    return "\n".join(x.get("text", "") for x in content if isinstance(x, dict) and x.get("type") == "text")


def typed_by_human(d):
    origin = d.get("origin")
    kind = origin.get("kind") if isinstance(origin, dict) else None
    return kind == "human" and not d.get("textNotTyped") and not d.get("isMeta") and not d.get("isSidechain")


NS_SKILL_RE = re.compile(r"(?<![A-Za-z0-9_/-])([a-z0-9-]+):([a-z0-9-]+)(?![a-z0-9-])")


def _is_external_plugin_cache(path_str):
    """plugins/cache/<marketplace>/<plugin>/<ver>/skills/ 形式等で他プラグイン配下なら True。"""
    m = re.search(r"/plugins/cache/(.+?)/skills/", path_str)
    if not m:
        return False
    segs = [s for s in m.group(1).strip("/").split("/") if s]
    if len(segs) >= 3:
        plugin_name = segs[1]
    elif len(segs) >= 1:
        plugin_name = segs[0]
    else:
        return False
    return plugin_name != "your-turn"


def extract_skill_files(path_str, own_set):
    """Read / Bash で読まれたパスから、自プラグイン所属の <正規化スキル>/<ファイル> のみを返す。"""
    if _is_external_plugin_cache(path_str):
        return []
    known = own_set | set(LEGACY_SKILL_MAP)
    out = []
    for m in SKILL_FILE.finditer(path_str):
        raw_skill = m.group(1)
        if raw_skill not in known:
            continue
        if _is_external_plugin_cache(path_str[:m.end()]):
            continue
        mapped = LEGACY_SKILL_MAP.get(raw_skill, raw_skill)
        rel = m.group(2)
        if any(ch in rel for ch in "$*?{}") or ".." in rel.split("/"):
            continue
        if mapped in own_set:
            out.append(mapped + "/" + rel)
    return out


def bash_reads(command, own):
    """Bash のコマンドのうち、READERS で始まる部分が読むスキルのファイルを、<スキル>/<ファイル> で返す。"""
    own_set = set(own)
    found = []
    for part in re.split(r"\|\||&&|[|;\n]", command):
        words = part.split()
        if not words or os.path.basename(words[0]) not in READERS:
            continue
        found.extend(extract_skill_files(part, own_set))
    return found


def delegated_skills(name, inp, own):
    """依頼文に名前を書いたスキル。他プラグインと英語一般語を除き、1 つの依頼文で同じスキルは 1 回にする。"""
    if name != "Agent" and not name.endswith(DELEGATE):
        return set()
    own_set = set(own)
    text = " ".join(str(inp.get(k) or "") for k in ("prompt", "message", "description"))
    out = set()
    for m in NS_SKILL_RE.finditer(text):
        ns, short = m.group(1), m.group(2)
        if ns == "your-turn":
            mapped = LEGACY_SKILL_MAP.get(short, short)
            if mapped in own_set:
                out.add(mapped)
    cleaned = NS_SKILL_RE.sub(" ", text)
    for f in extract_skill_files(cleaned, own_set):
        out.add(f.split("/")[0])
    for leg, mapped in LEGACY_SKILL_MAP.items():
        if mapped in own_set and re.search(r"(?<![a-z0-9-])" + re.escape(leg) + r"(?![a-z0-9-])", cleaned):
            out.add(mapped)
    for s in own_set:
        if re.search(
            r"(?<![a-z0-9-])`?" + re.escape(s) + r"`?\s*(?:スキル|skill\b)"
            r"|(?:スキル|skill)\s*[:：]?\s*`?" + re.escape(s) + r"`?(?![a-z0-9-])",
            cleaned,
            re.I,
        ):
            out.add(s)
    return out


ISO_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}")


def _clean_str(v):
    if isinstance(v, str):
        return v
    if v is None or isinstance(v, (bool, list, dict)):
        return ""
    return str(v)


def _extract_link_urls(raw_links):
    if not isinstance(raw_links, list):
        return []
    out = []
    for entry in raw_links:
        u = entry.get("url") if isinstance(entry, dict) else entry
        if isinstance(u, str) and u.strip():
            out.append(u.strip())
    return out[:20]


def merge_reply(replies, r):
    """同一 (id, repliedAt) の返事が複数経路（read_db と --board 等）から届いたとき、欠けている欄を補完統合する。"""
    key = (r["id"], r["repliedAt"])
    cur = replies.get(key)
    if cur is None:
        replies[key] = dict(r)
        return
    cur_v = int(cur.get("schemaVersion") or 1)
    r_v = int(r.get("schemaVersion") or 1)
    if (r.get("recommended") and (not cur.get("recommended") or r_v >= cur_v)) or (r_v > cur_v):
        for k in ("detail", "choices", "state", "recommended", "recommendedChoice", "recommendedStatus", "adopted", "schemaVersion", "replyId", "askVersion", "stopReason", "domain"):
            if r.get(k) or k == "adopted":
                cur[k] = r[k]
        if isinstance(r.get("stopReasonExplicit"), bool):
            cur["stopReasonExplicit"] = r["stopReasonExplicit"]
    for k in ("title", "url", "work", "state", "doneBy", "detail", "choices", "links", "reply", "replyNote", "recommendedChoice", "recommendedStatus", "schemaVersion", "replyId", "askVersion", "stopReason", "domain"):
        if not cur.get(k) and r.get(k):
            cur[k] = r[k]
    if "stopReasonExplicit" not in cur and isinstance(r.get("stopReasonExplicit"), bool):
        cur["stopReasonExplicit"] = r["stopReasonExplicit"]


def doc_replies(doc_id, data):
    """1 つの項目の返事。履歴（replies）と、最新の返事（reply・replyNote・repliedAt）を合わせて返す。"""
    doc_id = _clean_str(doc_id).strip()
    if not doc_id or doc_id.startswith("_") or not isinstance(data, dict):
        return []
    history = [h for h in data.get("replies") or [] if isinstance(h, dict)]
    undone_ats = set()
    undone_ids = set()
    for u in data.get("undoneReplies") or []:
        if isinstance(u, dict):
            u_at = _clean_str(u.get("repliedAt")).strip()
            u_id = _clean_str(u.get("replyId")).strip()
            if u_at:
                undone_ats.add(u_at)
            if u_id:
                undone_ids.add(u_id)
    done_by = _clean_str(data.get("doneBy"))
    handled_at = _clean_str(data.get("handledAt")).strip()
    out = []
    seen_at = set()
    candidates = [(h, True) for h in history] + [(data, False)]
    for h, in_history in candidates:
        raw_at = h.get("repliedAt")
        if not isinstance(raw_at, str):
            continue
        ra = raw_at.strip()
        if not ISO_DATE_RE.match(ra):
            continue
        reply_id_cand = _clean_str(h.get("replyId")).strip()
        if ra in undone_ats or (reply_id_cand and reply_id_cand in undone_ids):
            continue
        if not in_history and ra in seen_at:
            continue
        reply_s = _clean_str(h.get("reply"))
        note_s = _clean_str(h.get("replyNote"))
        if not (reply_s or note_s):
            continue
        if in_history:
            seen_at.add(ra)
        keep_snapshot = in_history or not history
        detail = _clean_str(h.get("detail")) if keep_snapshot else ""
        choices = [c for c in (h.get("choices") or []) if isinstance(c, str)] if keep_snapshot else []
        state = _clean_str(h.get("state")) if keep_snapshot else ""
        reply_id = _clean_str(h.get("replyId")).strip()
        unmoved_single = (
            not history
            and (_clean_str(data.get("column")) or "you") == "you"
            and (not handled_at or _iso_gt(ra, handled_at))
        )
        ask_ver = _clean_str(h.get("askVersion")).strip() if keep_snapshot else ""
        if not ask_ver and (in_history or unmoved_single) and (detail or choices):
            ask_ver = compute_ask_version(detail, choices)
        same_current_ask = unmoved_single or bool(
            ask_ver and ask_ver == compute_ask_version(str(data.get("detail") or ""), data.get("choices") or [])
        )
        stop_reason = _clean_str(h.get("stopReason")).strip() if keep_snapshot else ""
        if not stop_reason and same_current_ask:
            stop_reason = _clean_str(data.get("stopReason")).strip()
        domain_val = _clean_str(h.get("domain")).strip() if keep_snapshot else ""
        if not domain_val and same_current_ask:
            domain_val = _clean_str(data.get("domain")).strip()
        rc_hint = _clean_str(h.get("recommendedChoice")) if in_history else _clean_str(data.get("recommendedChoice"))
        if in_history or unmoved_single:
            rec, rec_status = extract_recommendation(detail, choices, recommended_choice=rc_hint)
        else:
            rec, rec_status = "", ("missing_detail" if not detail else "absent")
        rec_out = {"id": doc_id, "repliedAt": ra, "reply": reply_s,
                   "replyNote": note_s, "title": _clean_str(data.get("title")),
                   "url": _clean_str(data.get("url")), "work": _clean_str(data.get("work")),
                   "state": state, "doneBy": done_by,
                   "detail": detail, "choices": choices, "recommended": rec,
                   "recommendedStatus": rec_status,
                   "adopted": bool(rec) and reply_s == rec}
        if rc_hint and (in_history or unmoved_single):
            rec_out["recommendedChoice"] = rc_hint
        if reply_id:
            rec_out["replyId"] = reply_id
        if ask_ver:
            rec_out["askVersion"] = ask_ver
        if stop_reason:
            rec_out["stopReason"] = stop_reason
        if domain_val:
            rec_out["domain"] = domain_val
        cb_legacy = h.get("choiceBindings") if keep_snapshot else None
        if not isinstance(cb_legacy, dict) and same_current_ask:
            cb_legacy = data.get("choiceBindings")
        if isinstance(cb_legacy, dict) and cb_legacy:
            rec_out["choiceBindings"] = cb_legacy
        links_u = _extract_link_urls(h.get("links") if in_history else None) or _extract_link_urls(data.get("links"))
        if links_u:
            rec_out["links"] = links_u
        out.append(rec_out)
    return out


def _parse_iso_utc(raw: str) -> "datetime.datetime | None":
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


def _iso_gt(a: str, b: str) -> bool:
    da, db = _parse_iso_utc(a), _parse_iso_utc(b)
    if da is not None and db is not None:
        return da > db
    return a > b


_CIRCLED_MAP = str.maketrans("①②③④⑤⑥⑦⑧⑨", "123456789")
_CHOICE_KEY_RE = re.compile(
    r"^\s*(?:案\s*|Option\s+|Choice\s+)?([A-Za-z][0-9①-⑨]?|[0-9]|[①-⑨])(?:\s*[:：.)）】、（(\s]|$)",
    re.I,
)
_REC_KEY_RE = re.compile(
    r"^\s*(?:[「『（(])?(?:"
    r"(?:案\s*|Option\s+|Choice\s+)([A-Za-z][0-9①-⑨]?|[0-9]|[①-⑨])(?:\s*[:：.)）】、\s「（(]|に|を|$)"
    r"|([A-Za-z][0-9①-⑨]?|[0-9]|[①-⑨])(?:\s*[:：.)）】、（(]|に|を|案|$)"
    r")",
    re.I,
)
_REC_KEY_SPACE_RE = re.compile(
    r"^\s*(?:[「『（(])?(?:案\s*|[Oo]ption\s+|[Cc]hoice\s+)?([A-Z][0-9①-⑨]?|[0-9]|[①-⑨])\s+(?![a-z])"
)
_REC_KEY_WA_RE = re.compile(r"^\s*([A-Z])\s*は\s*([0-9①-⑨])")
_EXPLICIT_NONE_RE = re.compile(
    r"^\s*[*_`「『（(]*\s*(?:なし|無し|特になし|おすすめなし|推奨なし|none|n/a|no recommendation)(?:[\s（(。、.,:：\-—*`」』）)]|$)",
    re.I,
)
_NEGATIVE_REC_RE = re.compile(
    r"^\s*[*_`「『（(]*(?:なし|無し|見送|やらない|保留|スキップ|none|skip|defer|won'?t)",
    re.I,
)
_PARENS_RE = re.compile(r"[（(][^（）()]*[）)]")
_REASON_SPLIT_RE = re.compile(r"(?:[。\n]\s*(?:根拠|理由|背景|注意|補足|Reason|Because|Note)\s*[:：]|(?:\s+(?:根拠|理由)\s*[:：]))", re.I)


def _norm_choice_key(raw: str) -> str:
    return raw.translate(_CIRCLED_MAP).upper()


def _strip_parens(text: str) -> str:
    prev = None
    cur = text
    while cur != prev:
        prev = cur
        cur = _PARENS_RE.sub("", cur)
    return re.sub(r"\s+", " ", cur).strip()


def extract_recommendation(detail, choices, recommended_choice=""):
    """recommendedChoice（上流構造化欄）または detail と choices から (recommended_choice, status) を返す。
    status:
      - resolved: choices の 1 つに一意解決
      - explicit_none: 「おすすめ: なし」等の明示的な推奨なし
      - absent: detail はあるがおすすめ見出し自体がない（報告・事実確認等）
      - missing_detail: detail が空で判定不能
      - unmatched: おすすめ見出しはあるがどの選択肢にも一意解決できない（真の計器異常）
    """
    valid_choices = [c for c in (choices or []) if isinstance(c, str) and c]
    rc_s = str(recommended_choice or "").strip()
    if rc_s and rc_s in valid_choices:
        return rc_s, "resolved"
    detail_s = detail if isinstance(detail, str) else ""
    if not detail_s.strip():
        return "", "missing_detail"
    lines = detail_s.splitlines()
    found_heading = False
    explicit_none_seen = False
    for idx, line in enumerate(lines):
        m = re.match(
            r"^\s*(?:>\s*)*(?:(?:#{1,6}|[-*+]|\d+[.)])\s+)?[*_]{0,3}(?:おすすめ|推奨|Recommended|Recommendation)[*_]{0,3}\s*(?::|：)(.*)$",
            line,
            re.I,
        )
        rest = ""
        if m:
            rest = m.group(1)
        else:
            mh = re.match(
                r"^\s*(?:>\s*)*(?:(?:#{1,6}|[-*+]|\d+[.)])\s+)?[*_]{0,3}(?:おすすめ|推奨|Recommended|Recommendation)[*_]{0,3}\s*$",
                line,
                re.I,
            )
            if not mh:
                continue
        found_heading = True
        if not rest.strip():
            for nxt in lines[idx + 1 :]:
                s = nxt.strip()
                if not s:
                    continue
                if re.match(r"^#{1,6}\s", s):
                    break
                rest = nxt
                break
        rest_s = rest.strip()
        if not rest_s:
            continue
        # Stage 0: 明示的な「おすすめ: なし」
        if _EXPLICIT_NONE_RE.match(rest_s):
            explicit_none_seen = True
            continue
        if not valid_choices:
            continue
        # Stage 1: 完全部分一致（既存互換）
        hits = [(rest.find(c), -len(c), c) for c in valid_choices if c in rest]
        if hits:
            return min(hits)[2], "resolved"
        # 根拠・理由の後ろを除いた推奨主張文
        claim = _REASON_SPLIT_RE.split(rest_s, maxsplit=1)[0].strip()
        claim_first = claim.split("。", 1)[0].strip() or claim
        claim_core = _strip_parens(claim_first)
        # Stage 2: 括弧除去コア一致（唯一 1 件に決まるときのみ）
        if len(claim_core) >= 2:
            exact_core = [c for c in valid_choices if _strip_parens(c) == claim_core]
            if len(exact_core) == 1:
                return exact_core[0], "resolved"
        if len(claim_core) >= 3:
            core_matches = []
            for c in valid_choices:
                cc = _strip_parens(c)
                if len(cc) >= 3 and (cc in claim_core or claim_core in cc):
                    core_matches.append(c)
            if len(core_matches) == 1:
                return core_matches[0], "resolved"
        # Stage 3: 先頭キー照合（「A は②」や、choices が 2 件以上キー付きなら「A 見送り」も許可）
        keyed_choices = []
        for c in valid_choices:
            ck = _CHOICE_KEY_RE.match(c)
            if ck:
                keyed_choices.append((_norm_choice_key(ck.group(1)), c))
        wa_m = _REC_KEY_WA_RE.match(rest_s)
        if wa_m and keyed_choices:
            want_wa = _norm_choice_key(wa_m.group(1) + wa_m.group(2))
            wa_matches = [c for k, c in keyed_choices if k == want_wa]
            if len(wa_matches) == 1:
                return wa_matches[0], "resolved"
        rk = _REC_KEY_RE.match(rest_s)
        if not rk and len(keyed_choices) >= 2:
            rk = _REC_KEY_SPACE_RE.match(rest_s)
        if rk:
            want_key = _norm_choice_key(rk.group(1) or (rk.group(2) if rk.lastindex and rk.lastindex >= 2 else ""))
            key_matches = [c for k, c in keyed_choices if k == want_key]
            if len(key_matches) == 1:
                return key_matches[0], "resolved"
        # Stage 4: 単一選択肢かつ肯定的な推奨主張（完了確認・承認ボタン等）
        if len(valid_choices) == 1 and not _NEGATIVE_REC_RE.match(claim):
            return valid_choices[0], "resolved"
    if not found_heading:
        return "", "absent"
    if explicit_none_seen:
        return "", "explicit_none"
    return "", "unmatched"


def recommended(detail, choices):
    """detail の「おすすめ」（推奨・Recommended・Recommendation）の行が挙げる答え。行の中でいちばん前に出る答えを、同じ位置なら長いほうを取る。"""
    rec, _ = extract_recommendation(detail, choices)
    return rec


def coalesce_replies(rows, window_sec=900, reclick_sec=180):
    """同一 id の短時間重複返事（連打・再保存・直後の押し直し）を最新 1 件へ統合する。"""
    if not rows:
        return []
    indexed = list(enumerate(rows))

    def _sort_key(item):
        idx, r = item
        dt = _parse_iso_utc(str(r.get("repliedAt") or ""))
        return (str(r.get("id") or ""), dt.timestamp() if dt is not None else float(idx), idx)

    indexed.sort(key=_sort_key)
    kept = []
    for _, r in indexed:
        if not kept:
            kept.append(r)
            continue
        prev = kept[-1]
        if str(prev.get("id") or "") != str(r.get("id") or ""):
            kept.append(r)
            continue
        prev_state = str(prev.get("state") or "").strip()
        cur_state = str(r.get("state") or "").strip()
        same_state = (not prev_state) or (not cur_state) or (prev_state == cur_state)
        prev_av = str(prev.get("askVersion") or "").strip()
        cur_av = str(r.get("askVersion") or "").strip()
        same_ask = (not prev_av) or (not cur_av) or (prev_av == cur_av)
        dt_prev = _parse_iso_utc(str(prev.get("repliedAt") or ""))
        dt_cur = _parse_iso_utc(str(r.get("repliedAt") or ""))
        if not same_state or not same_ask or dt_prev is None or dt_cur is None:
            kept.append(r)
            continue
        delta = (dt_cur - dt_prev).total_seconds()
        same_reply = str(prev.get("reply") or "").strip() == str(r.get("reply") or "").strip()
        if (same_reply and 0 <= delta <= window_sec) or (0 <= delta <= reclick_sec):
            # 最新側を優先しつつ、欠けているメタデータは前レコードから補完する
            merged = dict(r)
            for k in ("title", "url", "work", "state", "detail", "choices", "links", "recommended", "recommendedChoice", "recommendedStatus", "stopReason", "domain", "askVersion", "replyId"):
                if not merged.get(k) and prev.get(k):
                    merged[k] = prev[k]
            if "stopReasonExplicit" not in merged and isinstance(prev.get("stopReasonExplicit"), bool):
                merged["stopReasonExplicit"] = prev["stopReasonExplicit"]
            if merged.get("recommended"):
                merged["adopted"] = str(merged.get("reply") or "") == str(merged.get("recommended") or "")
            kept[-1] = merged
        else:
            kept.append(r)
    kept.sort(key=_reply_sort_key)
    return kept


def exported_replies(folder, strict=False, undone_ats=None, undone_ids=None):
    """read_db の out_dir で書き出したフォルダの、項目の返事。ファイル名を項目の ID とする。"""
    if strict:
        if not folder or not os.path.isdir(folder):
            sys.exit(f"{folder}: ボードのフォルダが見つからない")
        paths = []

        def _onerror(err):
            raise err

        try:
            for root, dirs, files in os.walk(folder, onerror=_onerror):
                dirs.sort()
                for fn in sorted(files):
                    if fn.endswith(".json"):
                        paths.append(os.path.join(root, fn))
        except OSError as e:
            sys.exit(f"{folder}: ボードのフォルダを読めない（{e}）")
        paths.sort()
    else:
        paths = sorted(glob.glob(os.path.join(folder, "**", "*.json"), recursive=True))
    out = []
    for path in paths:
        doc_id = os.path.splitext(os.path.basename(path))[0]
        if doc_id.startswith("_"):
            continue
        try:
            with open(path, encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError) as e:
            if strict:
                sys.exit(f"{path}: 読めない（{e}）")
            continue
        if not isinstance(data, dict):
            if strict:
                sys.exit(f"{path}: JSON のルートがオブジェクトではない")
            continue
        data = data.get("data") if isinstance(data.get("data"), dict) else data
        _record_doc_undone(doc_id, data, undone_ats, undone_ids)
        out += doc_replies(doc_id, data)
    return out


def _record_doc_undone(doc_id, data, undone_ats, undone_ids):
    if undone_ats is None and undone_ids is None:
        return
    if not doc_id or doc_id.startswith("_") or not isinstance(data, dict):
        return
    for u in data.get("undoneReplies") or []:
        if not isinstance(u, dict):
            continue
        u_at = _clean_str(u.get("repliedAt")).strip()
        u_id = _clean_str(u.get("replyId")).strip()
        if u_at and undone_ats is not None:
            undone_ats.add((doc_id, u_at))
        if u_id and undone_ids is not None:
            undone_ids.add((doc_id, u_id))


def board_replies(content, result, undone_ats=None, undone_ids=None):
    """read_db の結果に入った文書のうち、返事のあるもの。"""
    docs = []
    db = result.get("db_read") if isinstance(result, dict) else None
    if isinstance(db, dict):
        docs += [x for x in db.get("docs") or [] if isinstance(x, dict)]
    texts = [content] if isinstance(content, str) else [
        x.get("text", "") for x in content or [] if isinstance(x, dict) and x.get("type") == "text"]
    for t in texts:
        for line in t.splitlines():
            if line.startswith("{") and ("repliedAt" in line or "undoneReplies" in line):
                try:
                    docs.append(json.loads(line))
                except ValueError:
                    pass
    out = []
    for doc in docs:
        if not isinstance(doc, dict):
            continue
        raw_id = doc.get("id")
        doc_id = raw_id.strip() if isinstance(raw_id, str) else ""
        if not doc_id or doc_id.startswith("_"):
            continue
        data = doc.get("data") if isinstance(doc.get("data"), dict) else {}
        _record_doc_undone(doc_id, data, undone_ats, undone_ids)
        out += doc_replies(doc_id, data)
    return out


def table(title, counters, where):
    print(f"\n## {title}\n\n| 名前 | 本体 | サブエージェント |\n|---|---|---|")
    names = set(counters["main"]) | set(counters["sub"])
    for n in sorted(names, key=lambda n: (-counters["main"][n] - counters["sub"][n], n)):
        print(f"| {n} | {counters['main'][n]} | {counters['sub'][n]} |")
    if where:
        print(f"\n{where}")


def count_skill_commits(skills_dir, since, tz_str=""):
    """スキルのフォルダが git 管理下にあれば、そのフォルダのコミット数を返す。無ければ None。"""
    real = os.path.realpath(skills_dir)
    if not os.path.isdir(real):
        return None
    r = subprocess.run(["git", "-C", real, "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    repo = r.stdout.strip() if r.returncode == 0 else ""
    if not repo:
        return None
    rel = os.path.relpath(real, os.path.realpath(repo))
    cmd = ["git", "-C", repo, "log"]
    if since:
        q_since = _qualify_since_with_tz(str(since), tz_str)
        since_arg = f"{q_since}T00:00:00Z" if re.fullmatch(r"\d{4}-\d{2}-\d{2}", q_since) else q_since
        cmd += ["--since", since_arg]
    cmd.append("--oneline")
    if rel != ".":
        cmd += ["--", rel]
    log = subprocess.run(cmd, capture_output=True, text=True)
    return len(log.stdout.splitlines()) if log.returncode == 0 else None


def _decisions_replies_with_undone(state_dir: str):
    """状態フォルダの decisions-*.jsonl から (返事リスト, 取消済み (id, repliedAt), 取消済み (id, replyId)) を返す。"""
    sdir = os.path.expanduser(state_dir) if state_dir else _default_state_dir()
    if not sdir or not os.path.isdir(sdir):
        return [], set(), set()
    by_key = {}
    undone_ats = set()
    undone_ids = set()
    for path in sorted(glob.glob(os.path.join(sdir, "decisions-*.jsonl"))):
        try:
            with open(path, encoding="utf-8", errors="ignore") as f:
                for line in f:
                    if not line.strip():
                        continue
                    try:
                        d = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(d, dict):
                        continue
                    did = _clean_str(d.get("id")).strip()
                    ra = _clean_str(d.get("repliedAt")).strip()
                    if not did or did.startswith("_") or not ISO_DATE_RE.match(ra):
                        continue
                    if d.get("undone") is True:
                        by_key.pop((did, ra), None)
                        undone_ats.add((did, ra))
                        u_rid = _clean_str(d.get("replyId")).strip()
                        if u_rid:
                            undone_ids.add((did, u_rid))
                        continue
                    if str(d.get("kind") or "board_reply").strip() != "board_reply":
                        continue
                    reply_s = _clean_str(d.get("reply"))
                    note_s = _clean_str(d.get("replyNote"))
                    if not (reply_s or note_s):
                        continue
                    rec = _clean_str(d.get("recommended"))
                    adopted = bool(d.get("adopted")) if isinstance(d.get("adopted"), bool) else (bool(rec) and reply_s == rec)
                    rec_row = {
                        "id": did,
                        "repliedAt": ra,
                        "reply": reply_s,
                        "replyNote": note_s,
                        "title": _clean_str(d.get("title")),
                        "url": _clean_str(d.get("url")),
                        "work": _clean_str(d.get("work")),
                        "state": _clean_str(d.get("state")),
                        "doneBy": _clean_str(d.get("doneBy")),
                        "detail": _clean_str(d.get("detail")),
                        "choices": [c for c in (d.get("choices") or []) if isinstance(c, str)],
                        "recommended": rec,
                        "recommendedStatus": _clean_str(d.get("recommendedStatus")),
                        "schemaVersion": int(d.get("schemaVersion") or 1),
                        "adopted": adopted,
                    }
                    for extra_k in ("domain", "stopReason", "askVersion", "replyId"):
                        ev = _clean_str(d.get(extra_k)).strip()
                        if ev:
                            rec_row[extra_k] = ev
                    if isinstance(d.get("stopReasonExplicit"), bool):
                        rec_row["stopReasonExplicit"] = d["stopReasonExplicit"]
                    links_u = _extract_link_urls(d.get("links"))
                    if links_u:
                        rec_row["links"] = links_u
                    merge_reply(by_key, rec_row)
        except OSError:
            continue
    return list(by_key.values()), undone_ats, undone_ids


def decisions_replies(state_dir: str):
    """状態フォルダの decisions-*.jsonl（追記専用の判断履歴）から返事レコードを読む。"""
    rows, _, _ = _decisions_replies_with_undone(state_dir)
    return rows


TZ_OFFSET_RE = re.compile(r"^(?:Z|[+-]\d{2}:\d{2})$")


def _qualify_since_with_tz(since: str, tz_str: str = "") -> str:
    s = (since or "").strip()
    if not s or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", s):
        return s
    tz = (tz_str or "").strip()
    if not tz or tz in ("Z", "+00:00", "-00:00"):
        return s
    return f"{s}T00:00:00{tz}"


def _since_match(replied_at: str, since: str, tz_str: str = "") -> bool:
    if not since:
        return True
    q_since = _qualify_since_with_tz(since, tz_str)
    dt = _parse_iso_utc(replied_at)
    since_dt = _parse_iso_utc(q_since)
    if dt is not None and since_dt is not None:
        return dt >= since_dt
    return replied_at[:10] >= since


def _reply_sort_key(r):
    ra = str(r.get("repliedAt") or "")
    dt = _parse_iso_utc(ra)
    return (dt.timestamp() if dt is not None else float("inf"), ra, str(r.get("id") or ""))


def main(argv=None):
    p = argparse.ArgumentParser()
    p.add_argument("--since", default="", help="この日以降の記録を数える。YYYY-MM-DD（省略時は全期間）")
    p.add_argument("--tz", default="+00:00", help="--since の日付境界の時差（例: +09:00、既定 +00:00）")
    p.add_argument("--out", required=True, help="messages.jsonl と replies.jsonl を書き出すフォルダ")
    p.add_argument("--projects", default=os.path.expanduser("~/.claude/projects"))
    p.add_argument("--skills", default=DEFAULT_SKILLS)
    p.add_argument("--board", action="append", default=[],
                   help="read_db の out_dir で書き出したボードのフォルダ（items、archive）。複数を渡せる")
    p.add_argument("--state-dir", default="",
                   help="判断履歴 decisions-*.jsonl を読む状態フォルダ（省略時は既定の your-turn 状態フォルダ）")
    p.add_argument("--replies-only", action="store_true",
                   help="--board から replies.jsonl だけを書き出す（セッション記録の走査と集計出力を行わない）")
    p.add_argument("--digest", default="",
                   help="calibration-digest.json から過去期間の推移も読み戻す場合に指定")
    a = p.parse_args(argv)
    if a.since and not re.fullmatch(r"\d{4}-\d{2}-\d{2}", a.since):
        sys.exit("--since は YYYY-MM-DD で書く")
    if a.tz and not TZ_OFFSET_RE.fullmatch(a.tz.strip()):
        sys.exit("--tz は +09:00 または Z の形で書く")
    if a.replies_only and not a.board:
        sys.exit("--replies-only には --board を 1 つ以上指定する")
    sdir = os.path.expanduser(a.state_dir) if a.state_dir else _default_state_dir()

    dec_rows, undone_ats, undone_ids = _decisions_replies_with_undone(sdir)
    replies = {}
    if a.replies_only:
        for folder in a.board:
            for r in exported_replies(folder, strict=True, undone_ats=undone_ats, undone_ids=undone_ids):
                if _since_match(r["repliedAt"], a.since, a.tz):
                    merge_reply(replies, r)
        for k in list(replies.keys()):
            r_id = str(replies[k].get("replyId") or "").strip()
            if k in undone_ats or (r_id and (k[0], r_id) in undone_ids):
                replies.pop(k, None)
        os.makedirs(a.out, exist_ok=True)
        out_path = os.path.join(a.out, "replies.jsonl")
        fd, tmp_path = tempfile.mkstemp(dir=a.out, prefix=".replies.", suffix=".tmp")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                for r in sorted(replies.values(), key=_reply_sort_key):
                    f.write(json.dumps(r, ensure_ascii=False) + "\n")
                f.flush()
                os.fsync(f.fileno())
            os.replace(tmp_path, out_path)
        except Exception:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
            raise
        print(f"返事履歴書き出し完了: {out_path}（{len(replies)} 件）")
        return

    skills_dir = os.path.expanduser(a.skills)
    own = sorted(n for n in os.listdir(skills_dir)
                 if os.path.isfile(os.path.join(skills_dir, n, "SKILL.md"))) if os.path.isdir(skills_dir) else []
    own_set = set(own)
    new = lambda: {"main": collections.Counter(), "sub": collections.Counter()}  # noqa: E731
    skill_calls, skill_reads, delegated, used_in = new(), new(), new(), new()
    per_day = collections.Counter()
    sessions = set()
    messages = []

    for path in sorted(glob.glob(os.path.join(a.projects, "**", "*.jsonl"), recursive=True)):
        where = "sub" if "subagents" in path.split(os.sep) else "main"
        last_assistant = ""
        read_db_calls = set()
        used = set()
        with open(path, errors="ignore") as f:
            for line in f:
                try:
                    d = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(d, dict):
                    continue
                raw_ts = d.get("timestamp")
                ts = raw_ts.strip() if isinstance(raw_ts, str) else ""
                ts_has_date = bool(ISO_DATE_RE.match(ts))
                msg = d.get("message") or {}
                content = msg.get("content")
                if d.get("type") == "assistant" and isinstance(content, list):
                    for x in content:
                        if not isinstance(x, dict):
                            continue
                        if x.get("type") == "text":
                            last_assistant = x.get("text", "")
                        if x.get("type") != "tool_use" or (a.since and (not ts_has_date or not _since_match(ts, a.since, a.tz))):
                            continue
                        name, inp = x.get("name") or "", x.get("input") or {}
                        if name == "Skill" and inp.get("skill"):
                            mapped = normalize_own_skill(inp["skill"], own_set)
                            if mapped is not None:
                                skill_calls[where][mapped] += 1
                                used.add(mapped)
                        files = []
                        if name == "Read":
                            files.extend(extract_skill_files(inp.get("file_path") or "", own_set))
                        if name == "Bash":
                            files += bash_reads(inp.get("command") or "", own_set)
                        for file in files:
                            skill_reads[where][file] += 1
                            if file.endswith("/SKILL.md"):
                                used.add(file.split("/")[0])
                        for s in delegated_skills(name, inp, own_set):
                            delegated[where][s] += 1
                        if name == "Artifact" and inp.get("action") == "read_db" and not inp.get("out_dir"):
                            read_db_calls.add(x.get("id"))
                elif d.get("type") == "user" and isinstance(content, list) and read_db_calls:
                    for x in content:
                        if isinstance(x, dict) and x.get("type") == "tool_result" and x.get("tool_use_id") in read_db_calls:
                            for r in board_replies(x.get("content"), d.get("toolUseResult"), undone_ats=undone_ats, undone_ids=undone_ids):
                                if _since_match(r["repliedAt"], a.since, a.tz):
                                    merge_reply(replies, r)
                if d.get("type") == "user" and (not a.since or (ts_has_date and _since_match(ts, a.since, a.tz))) and typed_by_human(d):
                    text = text_of(content)
                    text = REMINDER.sub("", text or "").strip()
                    if not text:
                        continue
                    if ts_has_date:
                        per_day[ts[:10]] += 1
                    sessions.add(path)
                    messages.append({
                        "time": ts,
                        "session": os.path.relpath(path, a.projects),
                        "before": last_assistant[-200:],
                        "text": text,
                    })
        for s in used & set(own):
            used_in[where][s] += 1

    for folder in a.board:
        for r in exported_replies(folder, undone_ats=undone_ats, undone_ids=undone_ids):
            if _since_match(r["repliedAt"], a.since, a.tz):
                merge_reply(replies, r)
    for r in dec_rows:
        if _since_match(r["repliedAt"], a.since, a.tz):
            merge_reply(replies, r)
    for k in list(replies.keys()):
        r_id = str(replies[k].get("replyId") or "").strip()
        if k in undone_ats or (r_id and (k[0], r_id) in undone_ids):
            replies.pop(k, None)

    final_replies = [
        r for r in coalesce_replies(sorted(replies.values(), key=_reply_sort_key))
        if not is_excluded_reply(r)
    ]

    os.makedirs(a.out, exist_ok=True)
    messages.sort(key=lambda m: m["time"])
    with open(os.path.join(a.out, "messages.jsonl"), "w") as f:
        for m in messages:
            f.write(json.dumps(m, ensure_ascii=False) + "\n")
    with open(os.path.join(a.out, "replies.jsonl"), "w") as f:
        for r in final_replies:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")

    changes = count_skill_commits(skills_dir, a.since, a.tz)
    noted = sum(1 for r in final_replies if r["replyNote"])
    tz_s = (a.tz or "").strip()
    tz_label = "UTC" if (not tz_s or tz_s in ("Z", "+00:00", "-00:00")) else f"UTC{tz_s}"
    period_label = f"{a.since} 以降、{tz_label}" if a.since else f"全期間、{tz_label}"
    print(f"# 数えた結果（{period_label}）\n")
    print(f"- 人が打った発言: {len(messages)} 件（セッション {len(sessions)} 本）")
    if changes is not None:
        print(f"- スキルを変えたコミット: {changes} 件")
    from yt.decisions import classify_outcome

    outcome_counts = collections.Counter(classify_outcome(r) for r in final_replies)
    clean_n = outcome_counts["adopted_clean"]
    mod_n = outcome_counts["adopted_modified"]
    eval_n = clean_n + mod_n + outcome_counts["rejected"]
    print(f"- ボードの返事（--board と、記録の read_db から）: {len(final_replies)} 件（うち補足のあるもの {noted} 件）")
    print(
        f"- おすすめ採用の返事: {clean_n + mod_n} 件（無修正 {clean_n} 件 / 条件付き {mod_n} 件、"
        f"推奨あり評価対象 {eval_n} 件のうち。※見送り {outcome_counts['deferred']} 件・未解決 {outcome_counts['unresolved_choice']} 件は別集計）"
    )
    print(f"- 発言の一覧: {os.path.join(a.out, 'messages.jsonl')}")
    print(f"- 返事の一覧: {os.path.join(a.out, 'replies.jsonl')}\n")
    print("## 日ごとの発言\n\n| 日 | 発言 |\n|---|---|")
    for day in sorted(per_day):
        print(f"| {day} | {per_day[day]} |")
    table("スキルを使ったセッション（Skill ツールか、SKILL.md の読み込みがあったもの）", used_in, "")
    never = [n for n in own if used_in["main"][n] + used_in["sub"][n] == 0]
    print(f"\n使った跡の無いスキル: {'、'.join(never) if never else 'なし'}")
    table("スキルの呼び出し（Skill ツール）", skill_calls, "")
    table("依頼文に名前を書いたスキル（create_session・start_session・send_message・Agent）", delegated, "")
    table("スキルのファイルの読み込み（Read ツールと Bash）", skill_reads, "")
    if a.digest and os.path.isfile(os.path.expanduser(a.digest)):
        try:
            with open(os.path.expanduser(a.digest), encoding="utf-8") as df:
                dg = json.load(df)
            periods = dg.get("periods") if isinstance(dg, dict) else None
            if isinstance(periods, list) and periods:
                print("\n## 較正ダイジェストの過去推移\n\n| 期間 | 採用率 | 撤回率 | 外した仕組み |\n|---|---|---|---|")
                for per in periods:
                    ov = per.get("overall") or {}
                    ar = f"{ov['adoptionRate']:.1%}" if ov.get("adoptionRate") is not None else "-"
                    rr = "unknown" if ov.get("reversalVerified") is False else (f"{ov['reversalRate']:.1%}" if ov.get("reversalRate") is not None else "-")
                    pruned = "、".join(per.get("prunedMechanisms") or []) or "なし"
                    print(f"| {per.get('period')} | {ar} | {rr} | {pruned} |")
        except (OSError, ValueError):
            pass


if __name__ == "__main__":
    main()
