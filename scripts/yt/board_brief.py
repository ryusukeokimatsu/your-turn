"""窓口のセッション ID を記録し、作業のセッションへ送る連絡文を組み立てる（board hub / board brief）。

連絡文の「窓口」の ID をサブエージェントが手で写すと書き間違える（1 文字違い・別セッション）。間違った ID が
届くと作業のセッションの報告が窓口に戻らないため、窓口が自分で記録した ID だけを連絡文に埋める。

使い方:
  board.py hub set <窓口のリモートセッション ID>
      窓口になったセッションが、get_session で確かめた自分の ID を <状態フォルダ>/hub.json に記録する。
  board.py brief dispatch --spec <ファイル|-> [--hub <ID>]
      作業のセッションを立てる依頼文を出す。spec は {"purpose","target","playbook","deliverable",
      "constraints","worktree","notes"} の JSON。playbook（作業のセッションに渡す手順の名前。1 行）は省ける。
      「作業のセッションの決まり」は同梱の worker.md から埋める。
  board.py brief forward --item <ID> --file <書き出しファイル> [--hub <ID>]
      作業のセッションへ「返事がある」と伝える連絡文を出す。
  board.py brief retarget [--hub <ID>]
      窓口を引き継いだあと、報告の宛先がこの窓口になったと伝える連絡文を出す。

--hub を付けたときは、形（session_ で始まる）と記録した ID との一致を確かめ、合わなければ止める。
"""
import datetime
import json
import os
import re
import sys
from typing import Optional

from yt.config import profile_has_legacy_rules, profile_stop_lines, state_dir
from yt.util import save_json_atomic

HUB_ID_RE = re.compile(r"^session_[A-Za-z0-9]{8,}$")
SPEC_KEYS = {"purpose", "target", "playbook", "deliverable", "constraints", "worktree", "notes"}
_WORKER_MD = os.path.abspath(
    os.path.join(os.path.dirname(__file__), "..", "..", "skills", "board", "worker.md")
)


def hub_file() -> str:
    return os.path.join(state_dir(), "hub.json")


def _fail(msg: str):
    sys.exit(f"board hub/brief: {msg}")


def _check_shape(hub_id: str, what: str) -> str:
    hub_id = (hub_id or "").strip()
    if not HUB_ID_RE.match(hub_id):
        _fail(f"{what}（{hub_id!r}）が窓口のリモートセッション ID の形（session_ で始まる英数字）でない。get_session で読んだ ID を使う")
    return hub_id


def read_hub_id() -> str:
    """hub.json に記録した窓口の ID を返す。読めなければ OSError か ValueError を上げる。"""
    with open(hub_file(), encoding="utf-8") as f:
        data = json.load(f)
    return str(data.get("session") or "") if isinstance(data, dict) else ""


def recorded_hub() -> str:
    try:
        hub_id = read_hub_id()
    except FileNotFoundError:
        _fail("窓口の ID が記録されていない。窓口が get_session で自分の ID を読み、board hub set <ID> で記録する")
    except (OSError, ValueError) as e:
        _fail(f"{hub_file()} を読めない（{e}）")
    return _check_shape(hub_id, "記録した窓口の ID")


def resolve_hub(given: Optional[str]) -> str:
    rec = recorded_hub()
    if given is not None:
        given = _check_shape(given, "--hub の ID")
        if given != rec:
            _fail(f"--hub の ID（{given}）が記録した窓口の ID（{rec}）と違う。連絡文は記録した ID で出すので、--hub を外すか、窓口が board hub set で記録し直す")
    return rec


def hub_set(hub_id: str) -> None:
    hub_id = _check_shape(hub_id, "記録する ID")
    path = hub_file()
    os.makedirs(os.path.dirname(path), exist_ok=True)
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    save_json_atomic(path, {"session": hub_id, "setAt": now})
    print(hub_id)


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


def brief_dispatch(spec: dict, hub: str) -> str:
    lines = [
        f"目的: {spec['purpose'].strip()}",
        f"対象: {spec['target'].strip()}",
    ]
    playbook = (spec.get("playbook") or "").strip()
    if playbook:
        lines.append(f"手順: {playbook} に従って進める")
    lines += [
        f"終わりの形: {spec['deliverable'].strip()}",
        f"承認済みの範囲と制約: {(spec.get('constraints') or '').strip() or 'なし'}",
        f"窓口: {hub}（終わったとき・質問で止まるとき・ユーザーの判断が要るようになったときは、止まる前にこの ID へ send_message で知らせる）",
    ]
    if profile_has_legacy_rules():
        _fail("profile.md の `## 優先する規則` は読まなくなった。止まる所の足し引きを `## 止まる所` に書き直してから、もう一度実行する（書き方: docs/configuration.md）")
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
        lines.append("別の作業ツリーで作業する（EnterWorktree があればそれで、無ければ git worktree で作る）")
    if (spec.get("notes") or "").strip():
        lines.append(f"補足: {spec['notes'].strip()}")
    return "\n".join(lines) + "\n\n## 作業のセッションの決まり\n" + worker_rules()


def brief_forward(item_id: str, file_path: str, hub: str) -> str:
    item_id = (item_id or "").strip()
    if not item_id:
        _fail("--item を書く")
    file_path = (file_path or "").strip()
    if not file_path:
        _fail("--file を書く")
    return (
        f"YOUR TURN!!! の `{item_id}` に返事がある（書き出しファイル: `{file_path}`）。"
        f"報告の宛先（窓口）は {hub}。"
    )


def brief_retarget(hub: str) -> str:
    return (
        f"窓口を引き継いだ。これからの報告の宛先は {hub}（この連絡の送り手）。"
        "すでに送った報告を送り直すときは、前の文面を使い回さず、対象 PR・Issue の最新状態を読み直してから送る。"
    )


def main_hub(args) -> None:
    hub_set(args.session)


def main_brief(args) -> None:
    hub = resolve_hub(args.hub)
    if args.kind == "dispatch":
        if not args.spec:
            _fail("brief dispatch には --spec を書く")
        print(brief_dispatch(_load_spec(args.spec), hub))
    elif args.kind == "forward":
        print(brief_forward(args.item, args.file, hub))
    else:
        print(brief_retarget(hub))
