"""PreToolUse(Artifact) フック: ボードの返事欄保護・根拠・下書き・waitFor を検証する。"""
import datetime
import hashlib
import json
import os
import re
import sys
import tempfile
import time
from typing import Any, Dict, List, Optional

from yt.approval import (
    SLUG_ONLY_RE,
    choice_bindings_has_action,
    expand_choice_binding_ops,
    is_delete_tombstone,
    is_literal_delete_marker,
    strip_tombstones_dict,
    norm_target,
    validate_item_choice_bindings_scope,
)
from yt.drafts import _draft_sections, op_drafts
from yt.config import board_guard_state_dir, board_items_cache_path, decide_pair_mode, resolve_board_id

SKEW_SECONDS = 120
FORBIDDEN_USER_FIELDS = ("reply", "replyNote", "repliedAt", "replies", "replyId", "userAfter", "userMovedAt")
HEADING_PREFIX = r"(?:^|\n)[ \t>]*(?:(?:#{1,6}|[-*+]|\d+[.)])[ \t]+)?[*_]{0,3}"
RECOMMEND_RE = re.compile(
    HEADING_PREFIX + r"(?:おすすめ|推奨|(?i:recommended|recommendation))[*_]{0,3}(?:[ \t]*[:：]|[ \t]*\n(?:[ \t]*\n)*[ \t]*[^\n#\s])"
)
SOURCE_RE = re.compile(
    HEADING_PREFIX + r"(?:読んだもの|原典|出典|(?i:sources?))[*_]{0,3}[ \t]*[:：][ \t]*[^\n\s]"
)
URL_STRIP_RE = re.compile(r"<?https?://[^\s<>\"']+>?")
EVIDENCE_RE = re.compile(
    HEADING_PREFIX + r"(?:根拠|事実|理由|確認(?:結果)?|(?i:evidence|facts?|reasons?|basis))[*_]{0,3}[ \t]*[:：][ \t]*[^\n\s]"
    r"|(?<![A-Za-z0-9])#[0-9]+\b"
    r"|(?<![A-Za-z0-9])[A-Z][A-Z0-9]*-[0-9]+\b"
    r"|[A-Za-z0-9_.-]+\.[A-Za-z0-9_]+:[0-9]+\b"
    r"|(?:[0-9]+行目?|\b[Ll](?:ine)?\s*#?\s*[0-9]+\b)"
    r"|`[^`\n]+`"
)
# decide（work の playbooks/decide.md 手順 4）の項目は、「残す先:」の行で見分ける。build や PR の項目には書かない行。
# ボードが箇条書きとして出す「・」も、行の頭の印として読む（board.html）
# 空白は、ボード（board.html の REC_LINE_RE）がおすすめの行として読む空白にそろえる（全角空白など）。
# 大文字・小文字を無視する照合は ASCII に限る（点のない ı を i と読まない。board.html の /i と同じ）。
DECIDE_WS = r"[ \t\x1f\u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]"
DECIDE_PREFIX = r"(?:^|\n)(?:" + DECIDE_WS + r"|>)*(?:(?:#{1,6}|[-*+・]|\d+[.)])" + DECIDE_WS + r"*)?[*_`]{0,3}"
DECIDE_RECOMMEND_RE = re.compile(
    DECIDE_PREFIX + r"(?:おすすめ|推奨|(?i:recommended|recommendation))(?:[*_`]|" + DECIDE_WS + r")*[:：][*_`]{0,3}", re.ASCII
)
DECIDE_MARKER_RE = re.compile(
    DECIDE_PREFIX + r"(?:残す先|(?i:record(?:ed)? (?:to|in)|write[- ]?back to))(?:[*_`]|" + DECIDE_WS + r")*[:：][*_`]{0,3}", re.ASCII
)
# decide の「ペア:」は、決まった形の 1 行だけを読む（複数行の Markdown は切り分けない）。
#   ペア: 相手=<当てた相手> / 採否=<指摘ごとの採否か「指摘なし」>
#   ペア: 相手=<代わりに当てた相手> / 採否=<…> / 呼べなかった=<呼べなかった外部モデルと理由>
#   ペア: 対象外=<事実を確かめる Issue など、当てない理由>
# 英語では Pair: peer=… / verdict=… / unreached=… と Pair: exempt=…。
# 欄名は、頭の語に合わせて日本語か英語のどちらかにそろえる（混ぜたら止める）。
# 欄の区切りは、前後に空白のある「 / 」と、そのあとの欄名と「=」。値の中の「/」（reports/verdict=old.json など）は値の一部になる。
PAIR_LINE_RE = re.compile(r"^[ \t]*(?:[-*・][ \t]*)?(?P<label>ペア|(?i:pair))[ \t]*[:：][ \t]*(?P<rest>[^\n]*)$", re.M | re.ASCII)
PAIR_KEYS = {
    "ja": ("相手", "採否", "呼べなかった", "対象外"),
    "en": ("peer", "verdict", "unreached", "exempt"),
}
PAIR_KEY_RE = re.compile(r"(?:^|[ \t]+/[ \t]+)(相手|採否|呼べなかった|対象外|(?i:peer|verdict|unreached|exempt))[ \t]*=", re.ASCII)
# 欄の並びは、この 3 つのどれかだけ（重複・順番違い・欠けは形が違う）
PAIR_SHAPES = ((0, 1), (0, 1, 2), (3,))
# 相手に書いても、当てたことにならない値
PAIR_NO_PEER_RE = re.compile(r"^(?:なし|無し|自分|自分自身|-|ー|(?i:none|self|n/a))?$")
# 呼べなかった相手は、相手= ではなく呼べなかった= に書く
PAIR_UNREACHED_RE = re.compile(r"呼べ(?:なかった|ず|ない)|使えなかった|(?i:unavailable|could not|couldn't)")
PAIR_VERDICT_RE = re.compile(
    r"採用|不採用|採る|採らない|採った|採らなかった|反映|退け|直した|直さない|指摘(?:は)?(?:なし|無し|ゼロ|0 ?件)"
    r"|(?i:\b(?:accepted|adopted|applied|rejected|declined|dismissed|no findings)\b)"
)
BOARD_TODO_ID_RE = re.compile(
    r"(?<![A-Za-z0-9_-])(?:pr|issue|slack|note|chat)-[^\s/()（）「」『』、。,:：;；\"']+"
)
WAIT_TARGET_RE = re.compile(
    r"https?://|(?<![A-Za-z0-9])[A-Z][A-Z0-9]*-[0-9]+|(?<![A-Za-z0-9_./-])[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+#[0-9]+(?:[^A-Za-z0-9]|$)|session_[A-Za-z0-9]|[0-9]{4}-[0-9]{2}-[0-9]{2}"
    r"|(?<![A-Za-z0-9_-])(?:pr|issue|slack|note|chat)-[^\s/()（）「」『』、。,:：;；\"']+"
)
USER_WAIT_RE = re.compile(
    r"(?:あなた|ユーザー|本人)(?:が|の(?:判断|回答|返事|承認|確認|操作|入力|レビュー)|からの(?:判断|回答|返事|承認|確認|連絡)|を待|[にへ](?:聞|確認)|自身を待)"
    r"|[Tt]he user(?:'s)?\s+(?:reply|decision|approval|confirm|input|review|action)"
    r"|[Yy]ou(?:r)?\s+(?:reply|decision|approval|input|review|action)"
)
POST_ASK_RE = re.compile(
    r"(投稿して|送信して|返信して|送って|(レビュー|コメント|文面|案内文)を?(出す|投稿|送信|返信)"
    r"|Slack.*(投稿|送信|返信)|Chatwork.*(投稿|送信|返信)"
    r"|[Pp]ost (this|the|a|comment|review|message)"
    r"|[Ss]end (this|the|a|message|reply)"
    r"|[Ss]ubmit.*(comment|review|message))"
)
BOT_REPLY_ASK_RE = re.compile(r"bot[の\s]*(?:コメント|指摘).*対応")
# 選ぶと窓口が外への操作（停止ゲートで止まる起票・投稿・マージ・クローズ）を行う選択肢
EXTERNAL_CHOICE_RE = re.compile(
    r"起票|[Ii]ssue\s*を?\s*(?:立て|作|起こ)|投稿|送る|送信|送って|返信|コメント(?:する|して|を(?:書|付|残|返|投稿|送))"
    r"|マージ|閉じ(?:る|て)|クローズ|(?<![A-Za-z-])(?i:close|merge|post|send)(?![A-Za-z-])"
)
MERGE_CHOICE_RE = re.compile(r"マージ|(?<![A-Za-z-])(?i:merge)(?![A-Za-z-])")
CLOSE_CHOICE_RE = re.compile(r"閉じ(?:る|て)|クローズ|(?<![A-Za-z-])(?i:close)(?![A-Za-z-])")
# 操作そのものではない選択肢: ユーザー自身の操作の報告（「送った」）、しない・待つ（「マージしない」「見送る」「マージ待ち」「返信不要」）、
# 「自分で投稿する」、操作の前後の別の作業や決め（「マージ後に確認する」「送る前に見せて」「閉じるか決める」「返信案を作って」「クローズ候補を見る」）
USER_REPORT_CHOICE_RE = re.compile(r"(?:た|だ|済み|ずみ|ない|ず|待つ|後)$|見送|自分で|待ち|不要|前に|後[にでの]|か(?:どうか)?(?:後で)?決め|候補|(?:文|案)を")
TRAILING_NOTE_RE = re.compile(r"\s*[（(][^（）()]*[)）]\s*$")
PATH_ONLY_DETAIL_RE = re.compile(
    r"^(?:[^\n]{0,24}[:：][ \t]*)?(?:(?:~|\./|\.\./|/[A-Za-z0-9._-]+/)[ A-Za-z0-9._/-]*|[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)+\.(?:md|txt|json|ya?ml|html))$"
)
FRAC_SEC_RE = re.compile(r"\.([0-9]+)")
NAIVE_ISO_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?$")


def _norm_frac_sec(m: re.Match) -> str:
    # Python 3.9/3.10 の fromisoformat 互換のため小数秒を 6 桁（マイクロ秒）に正規化して精度を保つ
    return "." + m.group(1)[:6].ljust(6, "0")


def _parse_iso_epoch(val: Any) -> Optional[float]:
    if not isinstance(val, str) or not val:
        return None
    s = FRAC_SEC_RE.sub(_norm_frac_sec, val.strip(), count=1)
    if s.endswith(("Z", "z")):
        s = s[:-1] + "+00:00"
    elif NAIVE_ISO_RE.match(s):
        s = s + "+00:00"
    try:
        dt = datetime.datetime.fromisoformat(s)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    return dt.timestamp()


def iso_ge(a: str, b: str) -> bool:
    ea, eb = _parse_iso_epoch(a), _parse_iso_epoch(b)
    if ea is not None and eb is not None:
        return ea >= eb
    return a >= b


def iso_gt(a: str, b: str) -> bool:
    ea, eb = _parse_iso_epoch(a), _parse_iso_epoch(b)
    if ea is not None and eb is not None:
        return ea > eb
    return a > b


def _deny(reason: str) -> None:
    out = {
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": reason,
        }
    }
    print(json.dumps(out, ensure_ascii=False))


def _load_docs(tool: Dict[str, Any]) -> List[Dict[str, Any]]:
    raw_writes = (
        tool.get("writes")
        if tool.get("db_op") == "batch"
        else [
            {
                "op": tool.get("db_op"),
                "collection": tool.get("collection"),
                "doc_id": tool.get("doc_id"),
                "data": tool.get("data"),
                "file_path": tool.get("file_path"),
            }
        ]
    )
    if not isinstance(raw_writes, list):
        return []
    docs: List[Dict[str, Any]] = []
    for w in raw_writes:
        if not isinstance(w, dict) or w.get("collection") != "items":
            continue
        op = w.get("op")
        if op not in ("set", "update"):
            continue
        data = w.get("data")
        if not isinstance(data, dict):
            fpath = w.get("file_path")
            if fpath is None or fpath == "":
                continue
            if not isinstance(fpath, str):
                raise ValueError("write_db file_path must be a string")
            exp_path = os.path.expanduser(fpath)
            if not os.path.isfile(exp_path):
                raise ValueError(f"write_db file_path not found: {fpath}")
            with open(exp_path, encoding="utf-8") as fp_obj:
                loaded = json.load(fp_obj)
            if not isinstance(loaded, dict):
                raise ValueError(f"write_db file_path must contain a JSON object: {fpath}")
            data = loaded
        docs.append({"doc_id": str(w.get("doc_id") or ""), "op": op, "data": data})
    return docs


def _has_https_link(links: Any) -> bool:
    if not isinstance(links, list):
        return False
    for entry in links:
        u = entry.get("url") if isinstance(entry, dict) else entry
        if isinstance(u, str) and re.match(r"^https://[^\s]", u):
            return True
    return False


def _unbound_external_choices(doc_id: str, choices: Any, cb_val: Any, work_val: Any) -> str:
    """外への操作を名指す選択肢に choiceBindings が無ければ、付ける束縛の例を添えた理由を返す。

    束縛が無いと、ユーザーがボードで選んでも approval grant が操作に結びつかず、停止ゲートの確認が出る。
    作業のセッションへ回す選択肢（choiceWork）と、ユーザー自身の操作の報告・しない選択肢は対象外。
    """
    if not isinstance(choices, list):
        return ""
    bound = set(strip_tombstones_dict(cb_val)) | set(strip_tombstones_dict(work_val))
    missing = []
    for c in choices:
        if not isinstance(c, str) or c in bound:
            continue
        core = TRAILING_NOTE_RE.sub("", c).strip()
        if EXTERNAL_CHOICE_RE.search(core) and not USER_REPORT_CHOICE_RE.search(core) and not BOT_REPLY_ASK_RE.search(core):
            missing.append(c)
    if not missing:
        return ""
    examples = []
    for c in missing:
        if MERGE_CHOICE_RE.search(c):
            ex = {"action": "merge", "target": "owner/repo#番号"}
        elif CLOSE_CHOICE_RE.search(c):
            ex = {"action": "external_post", "kind": "close", "target": "owner/repo#番号 か Linear の ID", "value": "移す状態（Linear のみ）"}
        else:
            ex = {"action": "external_post", "target": "owner/repo#番号・linear-team:<KEY>・チャンネル ID のどれか"}
        examples.append(f"{json.dumps(c, ensure_ascii=False)}: {json.dumps(ex, ensure_ascii=False)}")
    return (
        f"- {doc_id}: 外への操作を行う選択肢（{'・'.join(missing)}）に choiceBindings が無い。"
        "束縛が無いと、ユーザーがボードで選んでも approval grant が操作に結びつかず、停止ゲートの確認が出る。"
        f"choiceBindings に {{{', '.join(examples)}}} の形で書き、target を項目の url・links・本文の対象と合わせる"
        "（board の references/items.md の「選択肢とおすすめ」。作業のセッションで進めるなら choiceWork、ユーザー自身が行う操作なら「自分で…」「…した」の選択肢にする）"
    )


# 投稿の文面に付けがちな見出し。停止ゲートは区切りの中の 1 行目を件名、空行のあとを本文として読むため、見出しも文面の一部になる
POST_DRAFT_HEADING_RE = re.compile(r"^[#*_+・\s-]*(?:タイトル|件名|題名|本文|説明|title|subject|body|description)[*_]*\s*[:：]", re.I)


def _post_draft_problem(doc_id: str, item: Dict[str, Any]) -> str:
    """起票・コメントの承認つき選択肢（external_post の kind post）ごとに、approval grant と同じ割り当てで文面を取り出し、停止ゲートで通らない形なら理由を返す。"""
    choices = item.get("choices") if isinstance(item.get("choices"), list) else []
    detail = str(item.get("detail") or "")
    why = ""
    for reply, b in strip_tombstones_dict(item.get("choiceBindings")).items():
        ops = expand_choice_binding_ops(b) or []
        if not any(op["action"] == "external_post" and op["kind"] == "post" for op in ops):
            continue
        per = op_drafts(doc_id, detail, choices, reply, ops)
        if isinstance(per, str):
            why = per
            break
        seen: List[Any] = []
        secs, delimited = _draft_sections(detail)[:2]
        # 件名の行の次に空行を置かずに本文を続けると、停止ゲートは件名の段落ごと 1 行の件名として読む
        title_runs_on = any(re.search(r"\n\s*\n", x.strip()) and "\n" in re.split(r"\n\s*\n", x.strip(), maxsplit=1)[0] for x in secs)
        for op, ent in zip(ops, per):
            if op["action"] != "external_post" or op["kind"] != "post":
                continue
            drafts, pairs = ent
            key = norm_target(op["target"], op["action"])
            creates = key.startswith("linear-team:") or bool(SLUG_ONLY_RE.fullmatch(key))
            heads = [x for p in pairs[:1] for x in p] if (creates and pairs) else drafts[:1]
            # 起票は区切りの中に件名と本文の組を求める（停止ゲートは項目の題名を件名に使う読み方も受け付けるが、窓口はそれを狙って書かない。
            # 区切りが無いと、起票先の根拠の行などが件名に混ざる）
            if not drafts:
                why = f"「{reply}」の文面が取り出せない"
            elif creates and (not pairs or not delimited):
                why = f"「{reply}」は起票なのに、`---` 区切りの中から件名と本文の組が取り出せない"
            elif creates and title_runs_on:
                why = f"「{reply}」の起票で、件名の行のあとに空行が無く本文が続いている"
            elif any(ent is e and (creates or c) for e, c in seen):
                why = f"「{reply}」の起票とほかの投稿が、投稿ごとの節（--- 起票 1 --- など）が足りず同じ文面を使う"
            elif any(POST_DRAFT_HEADING_RE.match(x) for x in heads):
                why = f"「{reply}」の件名か本文が「タイトル:」「本文:」のような見出しで始まっている"
            if why:
                break
            seen.append((ent, creates))
        if why:
            break
    if not why:
        return ""
    return (
        f"投稿の承認つき選択肢の文面が停止ゲートの読み方と合わない（{why}）。ボードで選ばれても停止ゲートが「種類か文面が違う」で止める。"
        "detail の `---` 区切りの中に、1 行目に件名、空行、そのあとに本文を見出しなしで書く。"
        "例: 「--- 起票 ---」「<件名の 1 行>」「（空行）」「<本文>」「---」の 5 行（コメント・Slack は本文だけ）"
    )


def _pair_fields(label: str, rest: str) -> Optional[Dict[int, str]]:
    """「ペア:」の後ろを欄に分ける。決まった並びで、どの欄も空でなければ {欄の番号: 値} を返す。"""
    keys = PAIR_KEYS["ja" if label == "ペア" else "en"]
    marks = list(PAIR_KEY_RE.finditer(rest))
    # 最初の欄は行の頭から始まる（「ペア: / 相手=…」のような余分な区切りは止める）
    if not marks or marks[0].start() != 0:
        return None
    names = [m.group(1) if label == "ペア" else m.group(1).lower() for m in marks]
    # 頭の語と違う言語の欄名が 1 つでもあれば止める
    if any(n not in keys for n in names):
        return None
    order = tuple(keys.index(n) for n in names)
    if order not in PAIR_SHAPES:
        return None
    fields: Dict[int, str] = {}
    for i, m in enumerate(marks):
        end = marks[i + 1].start() if i + 1 < len(marks) else len(rest)
        value = rest[m.end():end].strip()
        if not value:
            return None
        fields[order[i]] = value
    return fields


def is_valid_pair_obj(pair: Any) -> bool:
    """構造化 pair 欄（{peer, verdict[, unreached]} または {exempt}）が妥当かを検証する。"""
    if not isinstance(pair, dict) or not pair:
        return False
    keys = set(pair.keys())
    if keys == {"exempt"}:
        val = pair.get("exempt")
        return isinstance(val, str) and bool(val.strip())
    if keys in ({"peer", "verdict"}, {"peer", "verdict", "unreached"}):
        peer = pair.get("peer")
        verdict = pair.get("verdict")
        if not isinstance(peer, str) or not peer.strip():
            return False
        if not isinstance(verdict, str) or not verdict.strip():
            return False
        if PAIR_NO_PEER_RE.match(peer.strip()) or PAIR_UNREACHED_RE.search(peer):
            return False
        if not PAIR_VERDICT_RE.search(verdict):
            return False
        if "unreached" in pair:
            unr = pair.get("unreached")
            if not isinstance(unr, str) or not unr.strip():
                return False
        return True
    return False


def _pair_reported(detail: str) -> bool:
    """decide の「ペア:」が決まった形の 1 行で書かれ、相手と採否（または対象外の理由）があるか。"""
    for m in PAIR_LINE_RE.finditer(detail.replace("\r\n", "\n")):
        fields = _pair_fields(m.group("label"), m.group("rest"))
        if fields is None:
            continue
        if 3 in fields:
            return True
        peer = fields[0]
        if not PAIR_NO_PEER_RE.match(peer) and not PAIR_UNREACHED_RE.search(peer) and PAIR_VERDICT_RE.search(fields[1]):
            return True
    return False


def _has_delete_tombstone_recursive(val: Any) -> bool:
    if is_literal_delete_marker(val):
        return True
    if isinstance(val, dict):
        return any(_has_delete_tombstone_recursive(v) for v in val.values())
    if isinstance(val, list):
        return any(_has_delete_tombstone_recursive(x) for x in val)
    return False


def apply_update_patch(old_item: Optional[Dict[str, Any]], patch: Dict[str, Any]) -> Dict[str, Any]:
    """Artifact write_db(op=update) の再帰的辞書マージと {"__delete__": true} キー削除を再現する。"""
    out: Dict[str, Any] = dict(old_item) if isinstance(old_item, dict) else {}
    for k, v in patch.items():
        if is_literal_delete_marker(v):
            out.pop(k, None)
        elif isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = apply_update_patch(out[k], v)
        elif isinstance(v, dict):
            out[k] = apply_update_patch({}, v)
        else:
            out[k] = v
    return out


def save_board_snapshot_for_guard(items_map: Dict[str, Any], board_id: str = "") -> None:
    """read_db 書き出しを読んだ時点のボード項目スナップショットを保存し、直 write_db(update) の不整合検知に使う。"""
    bid = (board_id or resolve_board_id()).strip()
    if not bid or not isinstance(items_map, dict):
        return
    snap_path = board_items_cache_path(bid)
    clean = {
        str(k): v
        for k, v in items_map.items()
        if isinstance(k, str) and k and not k.startswith("_") and isinstance(v, dict)
    }
    parent = os.path.dirname(snap_path)
    try:
        os.makedirs(parent, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=".board-snap.", suffix=".tmp", dir=parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(clean, f, ensure_ascii=False)
            os.replace(tmp, snap_path)
        except Exception:
            if os.path.exists(tmp):
                os.unlink(tmp)
    except OSError:
        pass


def load_board_snapshot_for_guard(board_id: str = "") -> Optional[Dict[str, Dict[str, Any]]]:
    bid = (board_id or resolve_board_id()).strip()
    if not bid:
        return None
    snap_path = board_items_cache_path(bid)
    if not os.path.isfile(snap_path):
        return None
    try:
        with open(snap_path, encoding="utf-8") as f:
            raw = json.load(f)
        if isinstance(raw, dict):
            return {str(k): v for k, v in raw.items() if isinstance(k, str) and isinstance(v, dict)}
    except (OSError, ValueError):
        return None
    return None


def update_board_snapshot_for_guard(docs: List[Dict[str, Any]], board_id: str = "") -> None:
    bid = (board_id or resolve_board_id()).strip()
    if not bid:
        return
    cur = load_board_snapshot_for_guard(bid)
    if cur is None:
        return
    for entry in docs:
        doc_id = str(entry.get("doc_id") or "").strip()
        if not doc_id or doc_id.startswith("_"):
            continue
        d = entry.get("data")
        if not isinstance(d, dict):
            continue
        if entry.get("op") == "set":
            cur[doc_id] = dict(d)
        elif entry.get("op") == "update":
            cur[doc_id] = apply_update_patch(cur.get(doc_id), d)
    save_board_snapshot_for_guard(cur, bid)


def validate_write_docs(
    docs: List[Dict[str, Any]],
    now_epoch: Optional[float] = None,
    existing_items: Optional[Dict[str, Dict[str, Any]]] = None,
) -> tuple:
    """書き込みドキュメント一覧を検証し (reply_lines, hard_problems, soft_problems) を返す。"""
    reply_lines: List[str] = []
    for entry in docs:
        doc_id = entry["doc_id"]
        d = entry["data"]
        if any(k in d for k in FORBIDDEN_USER_FIELDS):
            reply_lines.append(
                f"- {doc_id}: ユーザーが書く欄（返事の reply・replyNote・repliedAt・replies か、手で並べた userAfter・userMovedAt）を書いている。どれもユーザーがページで保存する。書き込みから外す（今ある項目は update で書く。board の scripts/yt.py board writes）"
            )
    if reply_lines:
        return reply_lines, [], []

    limit = int(time.time() if now_epoch is None else now_epoch) + SKEW_SECONDS
    hard_problems: List[str] = []
    batch_ts: Dict[str, Dict[str, str]] = {}
    working_existing: Optional[Dict[str, Dict[str, Any]]] = (
        dict(existing_items) if existing_items is not None else None
    )
    for entry in docs:
        doc_id = entry["doc_id"]
        d = entry["data"]
        if entry["op"] == "set" and _has_delete_tombstone_recursive(d):
            hard_problems.append(
                f"- {doc_id}: op=set の書き込みには削除指定 {{\"__delete__\": true}} を使えません（Artifact write_db が拒否するため、不要なキーは最初から省いて書いてください）"
            )
        if doc_id == "_receipt":
            continue
        if entry["op"] == "set" and isinstance(working_existing, dict) and doc_id in working_existing:
            hard_problems.append(
                f"- {doc_id}: 既存のボード項目に対して op=set（全置換）を使うと保存済みの返事履歴や手並べ位置が消えます。op=update（scripts/yt.py board writes）で書き換えてください"
            )
        if "detail" in d and d["detail"] is not None and not isinstance(d["detail"], str):
            hard_problems.append(f"- {doc_id}: detail は文字列で書いてください")
        for k in ("updatedAt", "handledAt", "forwardedAt", "holdAt"):
            ep = _parse_iso_epoch(d.get(k))
            if ep is not None and ep > limit:
                hard_problems.append(
                    f"- {doc_id}: {k} が今より先の時刻（{d[k]}）。先の時刻を入れるとユーザーの返事が処理済みに化けるため通しません。date -u で読んだ今の時刻か、進めた返事の repliedAt を入れる"
                )
        state = batch_ts.setdefault(doc_id, {"forwardedAt": "", "handledAt": ""})
        if "forwardedAt" in d:
            state["forwardedAt"] = str(d.get("forwardedAt") or "").strip() if isinstance(d.get("forwardedAt"), str) else ""
        if "handledAt" in d:
            state["handledAt"] = str(d.get("handledAt") or "").strip() if isinstance(d.get("handledAt"), str) else ""
        fwd_s = state["forwardedAt"]
        hnd_s = state["handledAt"]
        if fwd_s and hnd_s and iso_ge(hnd_s, fwd_s):
            hard_problems.append(
                f"- {doc_id}: forwardedAt（{fwd_s}）と handledAt（{hnd_s}）を同時に同じ時刻以上で書いている。"
                "作業セッションへ中継した返事は handled を付けず forwarded: true のみ指定する（同時に書くとボード上で未回答 TODO に戻って見える）"
            )
        old_item = working_existing.get(doc_id) if (working_existing is not None and entry["op"] == "update") else None
        col = d.get("column") if d.get("column") is not None else (old_item.get("column") if isinstance(old_item, dict) and old_item.get("column") is not None else "you")
        detail = d.get("detail")
        wait_for_raw = d["waitFor"] if "waitFor" in d else (old_item.get("waitFor") if isinstance(old_item, dict) else None)
        wait_for_str = str(wait_for_raw or "").strip() if wait_for_raw is not None else ""
        eff_links = d["links"] if "links" in d else (old_item.get("links") if isinstance(old_item, dict) else None)
        if col == "you" and len(wait_for_str) == 0 and isinstance(detail, str) and RECOMMEND_RE.search(detail):
            has_source = bool(SOURCE_RE.search(detail)) or _has_https_link(eff_links)
            detail_no_urls = URL_STRIP_RE.sub("", detail)
            has_evidence = bool(EVIDENCE_RE.search(detail_no_urls))
            if not (has_source and has_evidence):
                hard_problems.append(
                    f"- {doc_id}: detail におすすめがあるのに、原典（読んだもの / Sources / links）と具体的な根拠（ファイル:行・PR/Issue番号・コマンド出力・根拠: …）の両方が揃っていない。links に URL を置くだけでも通らないため、detail に確認した原典と具体的根拠を書く"
                )
        if isinstance(old_item, dict):
            old_rep_s = str(old_item.get("repliedAt") or "").strip()
            old_hnd_s = str(old_item.get("handledAt") or "").strip()
            if old_rep_s and (not old_hnd_s or iso_gt(old_rep_s, old_hnd_s)):
                old_cb_d = old_item.get("choiceBindings")
                old_ask_s = old_item.get("ask")
                old_is_ext_post = choice_bindings_has_action(old_cb_d, "external_post") or (
                    isinstance(old_ask_s, str)
                    and bool(POST_ASK_RE.search(old_ask_s))
                    and not bool(BOT_REPLY_ASK_RE.search(old_ask_s))
                )
                g_keys = ("column", "ask", "choices", "choiceBindings", "detail") if old_is_ext_post else (
                    "column", "ask", "choices", "choiceBindings"
                )
                changed_protected_q = any(k in d and d[k] != old_item.get(k) for k in g_keys)
                new_hnd_s = str(d.get("handledAt") or "").strip() if isinstance(d.get("handledAt"), str) else ""
                must_full_handle = old_is_ext_post or ("choiceBindings" in d and d["choiceBindings"] != old_item.get("choiceBindings"))
                if must_full_handle:
                    hnd_ok = bool(new_hnd_s) and iso_ge(new_hnd_s, old_rep_s)
                else:
                    hnd_ok = bool(new_hnd_s) and (not old_hnd_s or iso_gt(new_hnd_s, old_hnd_s))
                if changed_protected_q and not hnd_ok:
                    hard_problems.append(
                        f"- {doc_id}: 未処理の返事（repliedAt: {old_rep_s}）が残っている項目の {'・'.join(g_keys)} を handledAt の進行なしで書き換えると、古い返事が新しい内容への承認に誤用されます。handledAt に進めた返事の repliedAt を指定してください"
                    )
        eff_item = apply_update_patch(old_item, d) if entry["op"] == "update" else dict(d)
        choices_known = ("choices" in d) or isinstance(old_item, dict) or (entry["op"] == "set")
        eff_choices_raw = d["choices"] if "choices" in d else (old_item.get("choices") if isinstance(old_item, dict) else None)
        valid_ch = [str(c) for c in (eff_choices_raw or []) if isinstance(c, str) and c] if isinstance(eff_choices_raw, list) else []
        detail_updated_without_rec = ("detail" in d) and ("recommendedChoice" not in d)
        eff_rec_choice = (
            d["recommendedChoice"]
            if "recommendedChoice" in d
            else ("" if detail_updated_without_rec else (old_item.get("recommendedChoice") if isinstance(old_item, dict) else None))
        )
        if "recommendedChoice" in d and d["recommendedChoice"] is not None:
            if not isinstance(d["recommendedChoice"], str):
                hard_problems.append(f"- {doc_id}: recommendedChoice は文字列または null で書いてください")
        if isinstance(eff_rec_choice, str) and eff_rec_choice and choices_known and ("recommendedChoice" in d or "choices" in d):
            if not valid_ch or eff_rec_choice not in valid_ch:
                hard_problems.append(
                    f"- {doc_id}: recommendedChoice（{eff_rec_choice!r}）が choices に含まれていません。choices のいずれかの文字列をそのまま指定してください"
                )
        had_cb_tombstones = (
            entry["op"] == "update"
            and isinstance(d.get("choiceBindings"), dict)
            and bool(d["choiceBindings"])
            and any(is_delete_tombstone(v) for v in d["choiceBindings"].values())
        )
        if "choiceBindings" in d and d["choiceBindings"] is not None:
            if not isinstance(d["choiceBindings"], dict) or not d["choiceBindings"]:
                hard_problems.append(f"- {doc_id}: choiceBindings は空でないオブジェクト（または null）で指定してください")
        eff_cb = eff_item.get("choiceBindings")
        if (
            eff_cb is not None
            and not ("choiceBindings" in d and (not isinstance(d["choiceBindings"], dict) or not d["choiceBindings"]))
            and (entry["op"] == "set" or any(k in d for k in ("choiceBindings", "choices", "url", "repo", "links", "work")))
        ):
            if not choices_known and strip_tombstones_dict(eff_cb):
                hard_problems.append(
                    f"- {doc_id}: choiceBindings を更新するときは、整合検証と古いキー残存防止のため choices も同じ書き込みに含めるか scripts/yt.py board writes を使ってください"
                )
            else:
                scope_known = (
                    entry["op"] == "set"
                    or isinstance(old_item, dict)
                    or any(k in d for k in ("url", "repo", "links", "work"))
                )
                cb_err = validate_item_choice_bindings_scope(
                    doc_id,
                    eff_item,
                    eff_cb,
                    choices=eff_choices_raw,
                    require_choices=True,
                    allow_all_deleted=had_cb_tombstones,
                    scope_known=scope_known,
                )
                if cb_err:
                    hard_problems.append(f"- {doc_id}: {cb_err}")
        if (
            eff_item.get("column") not in ("waiting", "done")
            # 今の項目が分からない update（スナップショットが無い生の write_db）は、保存済みの束縛と列を知らないので判定しない
            and (entry["op"] == "set" or isinstance(old_item, dict))
            and any(k in d for k in ("choices", "choiceBindings", "choiceWork", "column"))
        ):
            problem = _unbound_external_choices(doc_id, eff_item.get("choices"), eff_cb, eff_item.get("choiceWork"))
            if problem:
                hard_problems.append(problem)
        rec_col = d["column"] if "column" in d else (old_item.get("column") if isinstance(old_item, dict) else ("you" if entry["op"] == "set" else None))
        rec_detail = d["detail"] if "detail" in d else (old_item.get("detail") if isinstance(old_item, dict) else None)
        rec_wait = d["waitFor"] if "waitFor" in d else (old_item.get("waitFor") if isinstance(old_item, dict) else "")
        rec_wait_s = str(rec_wait or "").strip() if rec_wait is not None else ""
        if (
            rec_col == "you"
            and len(rec_wait_s) == 0
            and valid_ch
            and isinstance(rec_detail, str)
            and RECOMMEND_RE.search(rec_detail)
            and (entry["op"] == "set" or any(k in d for k in ("detail", "choices", "recommendedChoice", "column")))
        ):
            from yt.retro_collect import extract_recommendation

            _, rec_status = extract_recommendation(
                rec_detail,
                valid_ch,
                recommended_choice=eff_rec_choice if isinstance(eff_rec_choice, str) else "",
            )
            if rec_status == "unmatched":
                hard_problems.append(
                    f"- {doc_id}: detail におすすめがあるのに choices のどれとも一意に一致せず、recommendedChoice も未指定です。recommendedChoice に choices のいずれかの文字列をそのまま指定してください"
                )
        had_pair_tombstones = (
            entry["op"] == "update"
            and isinstance(d.get("pair"), dict)
            and bool(d["pair"])
            and any(is_delete_tombstone(v) for v in d["pair"].values())
        )
        eff_pair_val = eff_item.get("pair") if entry["op"] == "update" else d.get("pair")
        if "pair" in d and d["pair"] is not None:
            if not isinstance(d["pair"], dict) or not d["pair"]:
                hard_problems.append(
                    f"- {doc_id}: pair 欄の形式が不正です。{{\"peer\": \"<当てた相手>\", \"verdict\": \"<採否・指摘なし>\"}}（必要時 \"unreached\" を追加）または {{\"exempt\": \"<対象外理由>\"}}（消すときは null）で書いてください"
                )
            elif not (had_pair_tombstones and eff_pair_val == {}) and not is_valid_pair_obj(eff_pair_val):
                hard_problems.append(
                    f"- {doc_id}: pair 欄の形式が不正です。{{\"peer\": \"<当てた相手>\", \"verdict\": \"<採否・指摘なし>\"}}（必要時 \"unreached\" を追加）または {{\"exempt\": \"<対象外理由>\"}}（消すときは null）で書いてください"
                )
        # decide のペアの欄は、TODO に出ると分かる書き込み（column に you を書いたか、列を書かずに新しく作る set）なら、
        # waitFor が残っていても見る。列を書かない update は、今の列が WAITING かもしれないので見ない。
        # existing_items が渡された事前検査では、detail / pair / column / ask のいずれかを触る update について
        # 既存値と今回更新を重ねた実効値で判定する（detail のみ部分更新で既存 pair を誤ブロックせず、pair: null 単独消去も止める）。
        # ボード（board.html の colOf）は、waiting・done 以外の列（null や知らない値を含む）を TODO に出す。
        if isinstance(old_item, dict):
            touches_decide = any(k in d for k in ("detail", "pair", "column", "ask"))
            eff_col = eff_item.get("column")
            eff_detail = eff_item.get("detail")
            eff_pair = None if eff_pair_val == {} else eff_pair_val
            decide_todo = touches_decide and (eff_col not in ("waiting", "done"))
        else:
            eff_detail = detail
            eff_pair = None if eff_pair_val == {} else eff_pair_val
            if "column" in d:
                decide_todo = d.get("column") not in ("waiting", "done")
            else:
                decide_todo = entry["op"] == "set"
        if decide_todo and decide_pair_mode() != "off" and isinstance(eff_detail, str) and (RECOMMEND_RE.search(eff_detail) or DECIDE_RECOMMEND_RE.search(eff_detail)):
            has_valid_pair = is_valid_pair_obj(eff_pair) or _pair_reported(eff_detail)
            if DECIDE_MARKER_RE.search(eff_detail) and not has_valid_pair:
                hard_problems.append(
                    f"- {doc_id}: decide のおすすめ（「残す先:」のある項目）なのに、pair 欄（または従来の「ペア:」1 行）が無い。pair 欄に {{\"peer\": \"<当てた相手>\", \"verdict\": \"<指摘ごとの採否か『指摘なし』>\"}}（呼べなかった相手があれば \"unreached\" を追加、事実確認のみなら {{\"exempt\": \"事実を確かめる Issue\"}}）を書いてください（work の playbooks/decide.md 手順 3・4）"
                )
        has_ext_post_cb = choice_bindings_has_action(eff_cb, "external_post")
        if isinstance(old_item, dict):
            eff_col_post = eff_item.get("column") if eff_item.get("column") is not None else "you"
            eff_ask_post = eff_item.get("ask")
            is_post_ask = (
                isinstance(eff_ask_post, str)
                and bool(POST_ASK_RE.search(eff_ask_post))
                and not bool(BOT_REPLY_ASK_RE.search(eff_ask_post))
            )
            touches_post = any(k in d for k in ("ask", "detail", "choiceBindings", "column"))
            if touches_post and eff_col_post not in ("waiting", "done") and (is_post_ask or has_ext_post_cb):
                raw_ed = eff_item.get("detail")
                eff_body = raw_ed.strip() if isinstance(raw_ed, str) else ""
                if len(eff_body) == 0 or bool(PATH_ONLY_DETAIL_RE.match(eff_body)):
                    hard_problems.append(
                        f"- {doc_id}: 外部投稿の承認を求める項目なのに、detail に投稿する文面そのものが入っていない（未指定・空・またはファイルパス参照のみ）。ユーザーはボードだけを見て承認するため、投稿文全文を detail に入れる（board の「項目の書き方」）"
                    )
        else:
            ask = d.get("ask")
            is_post_ask = (
                "ask" in d
                and isinstance(ask, str)
                and bool(POST_ASK_RE.search(ask))
                and not bool(BOT_REPLY_ASK_RE.search(ask))
            )
            implied_waiting_update = entry["op"] == "update" and ("column" not in d) and len(wait_for_str) > 0
            if col not in ("waiting", "done") and not implied_waiting_update and (is_post_ask or ("choiceBindings" in d and has_ext_post_cb)):
                raw_dd = d.get("detail")
                body = raw_dd.strip() if isinstance(raw_dd, str) else ""
                if ("detail" not in d) or len(body) == 0 or bool(PATH_ONLY_DETAIL_RE.match(body)):
                    hard_problems.append(
                        f"- {doc_id}: 外部投稿の承認を求める項目なのに、detail に投稿する文面そのものが入っていない（未指定・空・またはファイルパス参照のみ）。ユーザーはボードだけを見て承認するため、投稿文全文を detail に入れる（board の「項目の書き方」）"
                    )
        eff_col_pd = eff_item.get("column") if eff_item.get("column") is not None else "you"
        # 今の項目が分からない update（スナップショットの無い直の write_db）で detail か column を書かないときは、文面か列が分からないので見ない
        unknown_pd = entry["op"] == "update" and old_item is None and ("detail" not in d or "column" not in d)
        if eff_col_pd not in ("waiting", "done") and not unknown_pd and (
            entry["op"] == "set" or any(k in d for k in ("detail", "choiceBindings", "choices", "column", "ask"))
        ):
            pd_err = _post_draft_problem(doc_id, eff_item)
            if pd_err:
                hard_problems.append(f"- {doc_id}: {pd_err}")
        if working_existing is not None:
            working_existing[doc_id] = eff_item

    if hard_problems:
        return [], hard_problems, []

    problems: List[str] = []
    for entry in docs:
        doc_id = entry["doc_id"]
        op = entry["op"]
        d = entry["data"]
        if doc_id == "_receipt":
            if "sources" not in d or not isinstance(d.get("sources"), list):
                problems.append("- _receipt: sources 配列が無い（scripts/yt.py board receipt で生成する）")
        else:
            if any(k in d for k in ("ask", "column", "choices", "choiceBindings")) and "handledAt" not in d:
                problems.append(
                    f"- {doc_id}: ask・column・choices・choiceBindings を書き換えるのに handledAt が無い。項目を読み直し、進めた返事があればその repliedAt を、無ければ読んだ handledAt（無ければ \"\"）を入れる"
                )
            col_val = d.get("column") if d.get("column") is not None else ""
            is_waiting = (col_val == "waiting") or ("column" not in d and "waitFor" in d)
            if is_waiting and (op == "set" or "waitFor" in d):
                wf = d.get("waitFor")
                if not isinstance(wf, str) or not WAIT_TARGET_RE.search(wf):
                    wf_disp = "" if wf is None else str(wf)
                    problems.append(
                        f"- {doc_id}: waitFor に読み直せる対象が無い（{wf_disp}）。待つ PR・Issue の URL か ID、作業のセッションの ID、会議や計測日なら日付（YYYY-MM-DD）と、それに何が起きたら動かすかを書く。待ちでない項目の waitFor を空にするときは、column も書く。レビューを待つなら、PR に依頼先が入っていることを確かめる（board の「項目の書き方」）"
                    )
                elif USER_WAIT_RE.search(wf) and not BOARD_TODO_ID_RE.search(wf):
                    problems.append(
                        f"- {doc_id}: waitFor がユーザー自身を待っているのに TODO 項目の ID が無い（{wf}）。ユーザーの判断や操作で動く項目は TODO に置くか、対応する TODO の項目 ID（pr-... / issue-... / note-... / chat-... 等）を waitFor に書く（board の「項目の書き方」）"
                    )
    return [], [], problems


def _revoke_stale_approvals(docs: List[Dict[str, Any]]) -> None:
    """write_db が許可される直前に、質問・本文・選択肢・束縛を書き換える（または消す）項目の承認記録を消す。"""
    doc_ids = [
        str(e.get("doc_id") or "") for e in docs
        if e.get("doc_id") != "_receipt" and (e.get("op") == "delete" or (isinstance(e.get("data"), dict) and any(k in e["data"] for k in ("ask", "detail", "choices", "choiceBindings"))))
    ]
    if doc_ids:
        try:
            from yt.approval import revoke_records

            revoke_records(doc_ids=doc_ids)
        except Exception:
            pass


def run() -> int:
    raw = sys.stdin.read()
    if not raw.strip():
        sys.stderr.write("board-guard internal error: empty hook payload\n")
        return 1
    payload = json.loads(raw)
    if not isinstance(payload, dict):
        sys.stderr.write("board-guard internal error: hook payload must be a JSON object\n")
        return 1
    session = str(payload.get("session_id") or "")
    tool = payload.get("tool_input")
    if not isinstance(tool, dict) or tool.get("action") != "write_db":
        return 0

    board_id = resolve_board_id()
    if not board_id or board_id not in str(tool.get("url") or ""):
        return 0

    docs = _load_docs(tool)
    if not docs:
        return 0

    existing_items = load_board_snapshot_for_guard(board_id)
    reply_lines, hard_problems, problems = validate_write_docs(docs, existing_items=existing_items)
    if reply_lines:
        _deny(
            "YOUR TURN!!! への書き込みを止めました（board の「項目の書き方」）。\n"
            + "\n".join(reply_lines)
        )
        return 0

    if hard_problems:
        _deny(
            "YOUR TURN!!! への書き込みを止めました（停止ルール・返事保全に関わる違反のため、再試行してもそのままでは通りません）。\n"
            + "\n".join(hard_problems)
            + "\n内容を直してから書き込み直してください。"
        )
        return 0

    if not problems:
        _revoke_stale_approvals(docs)
        return 0

    state_dir = board_guard_state_dir()
    os.makedirs(state_dir, exist_ok=True)
    cutoff = time.time() - 14 * 86400
    try:
        for fn in os.listdir(state_dir):
            fp = os.path.join(state_dir, fn)
            if fn.endswith(".denied") and not os.path.islink(fp) and os.path.isfile(fp):
                try:
                    if os.path.getmtime(fp) < cutoff:
                        os.unlink(fp)
                except OSError:
                    pass
    except OSError:
        pass

    digest = hashlib.sha256(
        json.dumps(tool, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    ).hexdigest()
    safe_session = (
        session
        if re.fullmatch(r"[A-Za-z0-9_-]+", session)
        else (f"h_{hashlib.sha256(session.encode('utf-8')).hexdigest()[:16]}" if session else "_anon")
    )
    denied_path = os.path.join(state_dir, f"{safe_session}.denied")
    try:
        if os.path.isfile(denied_path):
            with open(denied_path, encoding="utf-8", errors="ignore") as f:
                if digest in f.read().splitlines():
                    _revoke_stale_approvals(docs)
                    return 0
    except OSError:
        pass
    try:
        with open(denied_path, "a", encoding="utf-8") as f:
            f.write(digest + "\n")
    except OSError:
        pass

    _deny(
        "YOUR TURN!!! への書き込みを止めました。このままだと、ユーザーの返事が消えて見えるか、根拠の無いおすすめ、古い返事、済んだ待ちが残ります（board の「項目の書き方」）。\n"
        + "\n".join(problems)
        + "\n直して書き込み直してください。同じ中身でもう一度書くと、止めずに通します。"
    )
    return 0


def main() -> int:
    try:
        return run()
    except Exception as e:
        sys.stderr.write(f"board-guard internal error: {e}\n")
        return 1
