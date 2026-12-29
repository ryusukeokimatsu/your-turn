"""作業のセッションへ渡す依頼文を組み立てる（board brief）。

使い方:
  board.py brief [dispatch] --spec <ファイル|-> [--item <項目の ID>]
      作業のセッションを立てる依頼文を出す。spec は {"purpose","target","playbook","deliverable",
      "constraints","worktree","notes"} の JSON。playbook（作業のセッションに渡す手順の名前。1 行）は省ける。
      --item を付けたときは、完了・判断待ち・外部待ちの結果を書き込む担当ボード項目の ID を依頼文に埋める。
      「作業のセッションの決まり」は同梱の worker.md から埋める。
"""
import json
import os
import sys

from yt.config import profile_legacy_notice, profile_stop_lines

SPEC_KEYS = {"purpose", "target", "playbook", "deliverable", "constraints", "worktree", "notes"}
_WORKER_MD = os.path.abspath(
    os.path.join(os.path.dirname(__file__), "..", "..", "skills", "board", "worker.md")
)


def _fail(msg: str):
    sys.exit(f"board brief: {msg}")


def _check_item_id(item_id) -> str:
    if item_id is None:
        return ""
    s = str(item_id).strip()
    if not s or os.path.basename(s) != s or s.startswith((".", "_")):
        _fail(f"--item（{item_id!r}）には有効なボード項目の ID を指定する")
    return s


def worker_rules() -> str:
    """worker.md の箇条書き（冒頭の説明と出典を除く）を、そのまま返す。"""
    try:
        with open(_WORKER_MD, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except OSError as e:
        _fail(f"{_WORKER_MD} を読めない（{e}）")
    out, started = [], False
    for ln in lines:
        if not started:
            if ln.startswith("- "):
                started = True
            else:
                continue
        if ln.startswith("出典:"):
            break
        out.append(ln)
    while out and not out[-1].strip():
        out.pop()
    if not out:
        _fail(f"{_WORKER_MD} に箇条書きが無い")
    return "\n".join(out)


def _load_spec(path: str) -> dict:
    try:
        raw = sys.stdin.read() if path == "-" else open(path, encoding="utf-8").read()
        spec = json.loads(raw)
    except (OSError, ValueError) as e:
        _fail(f"--spec を JSON として読めない（{e}）")
    if not isinstance(spec, dict):
        _fail("--spec は JSON のオブジェクトで書く")
    unknown = sorted(set(spec) - SPEC_KEYS)
    if unknown:
        _fail(f"--spec に知らない欄 {', '.join(unknown)} がある（黙って落とさないため止めた）。補足・書き出しのパス・前回の要約は notes に入れる")
    for k in ("purpose", "target", "deliverable"):
        v = spec.get(k)
        if not isinstance(v, str) or not v.strip():
            _fail(f"--spec の {k} を空でない文字列で書く")
    pb = spec.get("playbook", "")
    if not isinstance(pb, str) or "\n" in pb or "\r" in pb:
        _fail(f"--spec の playbook は、作業のセッションに渡す手順の名前を改行の無い 1 行の文字列で書く（{pb!r}）")
    c = spec.get("constraints", "")
    if not isinstance(c, str):
        _fail("--spec の constraints は文字列で書く")
    if not isinstance(spec.get("notes", ""), str):
        _fail("--spec の notes は文字列で書く")
    if not isinstance(spec.get("worktree", False), bool):
        _fail("--spec の worktree は true / false で書く")
    return spec


def brief_dispatch(spec: dict, item_id=None) -> str:
    checked_item = _check_item_id(item_id)
    lines = [
        f"目的: {spec['purpose'].strip()}",
        f"対象: {spec['target'].strip()}",
    ]
    playbook = (spec.get("playbook") or "").strip()
    if playbook:
        lines.append(f"手順: {playbook} に従って進める")
    if checked_item:
        report_line = (
            f"報告先: ボードの項目 {checked_item}"
            f"（終わったとき・質問で止まるとき・ユーザーの判断が要るようになったときは、この項目を TODO"
            f"［外部待ちに入ったときは待つ対象の URL か ID を waitFor に入れた WAITING］に更新して終える。"
            f"boardStore へ書くときは board apply --item {checked_item} を使う。ボードを直接書けない環境では呼び出し元に結果を返す）"
        )
    else:
        report_line = (
            "報告先: 終わったとき・質問で止まるとき・ユーザーの判断が要るようになったときは、"
            "呼び出し元に結果を返す（ボードを書ける環境では該当項目を更新する）"
        )
    lines += [
        f"終わりの形: {spec['deliverable'].strip()}",
        f"承認済みの範囲と制約: {(spec.get('constraints') or '').strip() or 'なし'}",
        report_line,
    ]
    legacy = profile_legacy_notice()
    if legacy:
        _fail(f"{legacy}。書き直してから、もう一度実行する")
    stop_lines = profile_stop_lines()
    if stop_lines:
        # 利用者が決めた止まる所の足し引きを、子セッションが既定の決まりで止まり直さない・進めすぎないよう、そのまま埋める
        lines.append(
            "止まる所の足し引き（利用者が profile.md に書いたもの。作業のセッションの決まりの「止まる 4 条件」「PR に push する作業」「ユーザーが決める操作」より先に従う。"
            "「聞かずに進める」の行は、操作と範囲の両方が読み取れるものだけを有効とし、その操作に限り聞かずに行って行ったことを報告する。"
            "「先に聞く」の行の操作は、行う前にボードで聞く。当てはまるか迷う操作は聞く）:"
        )
        lines.extend(f"    {ln}" for ln in stop_lines)
    if spec.get("worktree"):
        lines.append("別の作業ツリー（git worktree など）で作業する")
    if (spec.get("notes") or "").strip():
        lines.append(f"補足: {spec['notes'].strip()}")
    return "\n".join(lines) + "\n\n## 作業のセッションの決まり\n" + worker_rules()


def main_brief(args) -> None:
    if not args.spec:
        _fail("brief dispatch には --spec を書く")
    print(brief_dispatch(_load_spec(args.spec), getattr(args, "item", None)))
