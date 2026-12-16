"""投稿の承認の下書きを detail から取り出す読み方。停止ゲートの記録（approval grant）と、ボードの書き込みの検査（board_guard）が同じものを使う。"""
import re
from typing import Dict, List, Tuple

_META_LINE_RE = re.compile(
    r"^\s*(?:[-*+・]\s*)?[*_`]{0,3}(?:おすすめ|推奨|根拠|事実|理由|読んだもの|原典|出典|リスク|証明の階段|確認済み|残す先|ペア|つながり"
    r"|(?i:recommended|recommendation|evidence|facts?|reasons?|basis|sources?|risk|proof|cleared|record(?:ed)? (?:to|in)|write[- ]?back to|pair))\b[^:\n：]*[:：]"
)
_DELIM_RE = re.compile(r"^\s*-{3,}(?:\s+[^|\n]*)?\s*$")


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
        return ["\n".join(kept[lbl[0] + 1 : end]).strip()], True, [], []
    if len(d_idx) >= 2:
        return ["\n".join(kept[d_idx[0] + 1 : d_idx[-1]]).strip()], True, [], []
    return ["\n".join(kept).strip()], False, [], []


def _drafts_of(secs: List[str], delimited: bool) -> Tuple[List[str], List[List[str]]]:
    blocks: List[str] = []
    pairs: List[List[str]] = []
    for sec in secs:
        parts = [sec] + ([] if delimited else re.split(r"\n\s*\n", sec))
        blocks.extend(b for b in (_ws(p) for p in parts) if b and b not in blocks)
        sp = re.split(r"\n\s*\n", sec.strip(), maxsplit=1)
        sp = sp if len(sp) == 2 else sec.strip().split("\n", 1)
        if len(sp) == 2 and _ws(sp[0]) and _ws(sp[1]):
            pairs.append([_ws(sp[0]), _ws(sp[1])])
    return blocks, pairs


def op_drafts(doc: str, detail: str, choices: list, reply: str, ops_raw: List[Dict[str, str]]) -> object:
    """操作ごとの文面（drafts, pairs）。節と投稿の対応が決まらなければ理由。"""
    secs, delimited, labeled, labels = _draft_sections(detail)
    all_drafts = _drafts_of(secs, delimited)
    post_idx = [i for i, o in enumerate(ops_raw) if o["action"] == "external_post" and o["kind"] == "post"]
    # 見出しに選択肢の文字列を書いた節があれば、選んだ選択肢の節だけを文面にする（ほかの選択肢の下書きは使わない）
    other = [str(c).strip() for c in choices if str(c).strip() and str(c).strip() != reply]
    mine = [sec for lb, sec in zip(labels, labeled) if _ws(reply) and _ws(reply) in _ws(lb)]
    if any(any(_ws(c) in _ws(lb) for c in other) for lb in labels) or mine:
        labeled, all_drafts = mine, _drafts_of(mine, True)
    if len(labeled) >= 2 and post_idx and len(labeled) != len(post_idx):
        return f"{doc} の detail に下書きの節が {len(labeled)} つあり、選んだ「{reply}」の投稿 {len(post_idx)} 件とどれが対応するか決まりません。節の見出し（--- の行）に選択肢の文字列を書くか、選択肢ごとに項目を分けると通ります。"
    per_op = len(labeled) >= 2 and len(labeled) == len(post_idx)
    return [_drafts_of([labeled[post_idx.index(i)]], True) if (per_op and i in post_idx) else all_drafts for i in range(len(ops_raw))]
