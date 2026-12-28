"""窓口のセッション ID を記録し、作業のセッションへ送る連絡文を組み立てる（board hub / board brief）。

連絡文の「窓口」の ID をサブエージェントが手で写すと書き間違える（1 文字違い・別セッション）。間違った ID が
届くと作業のセッションの報告が窓口に戻らないため、窓口が自分で記録した ID だけを連絡文に埋める。

使い方:
  board.py hub set <窓口のリモートセッション ID>
      窓口になったセッションが、get_session で確かめた自分の ID を <状態フォルダ>/hub.json に記録する。
  board.py hub show
      記録した窓口の ID を 1 行で出す（記録が無ければ止まる）。
  board.py brief dispatch --spec <ファイル|-> [--hub <ID>]
      作業のセッションを立てる依頼文を出す。spec は {"purpose","target","playbook","deliverable",
      "constraints","worktree","notes"} の JSON。「作業のセッションの決まり」は同梱の worker.md から埋める。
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

from yt.config import NO_ASK_OPS_KEY, ROUTINE_POST_OPS_KEY, profile_no_ask_ops, profile_routine_post_ops, state_dir

HUB_ID_RE = re.compile(r"^session_[A-Za-z0-9]{8,}$")
PLAYBOOKS = ("build", "decide", "pr-fix")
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


def recorded_hub() -> str:
    try:
        with open(hub_file(), encoding="utf-8") as f:
            data = json.load(f)
    except FileNotFoundError:
        _fail("窓口の ID が記録されていない。窓口が get_session で自分の ID を読み、board hub set <ID> で記録する")
    except (OSError, ValueError) as e:
        _fail(f"{hub_file()} を読めない（{e}）")
    hub_id = data.get("session") if isinstance(data, dict) else None
    return _check_shape(str(hub_id or ""), "記録した窓口の ID")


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
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump({"session": hub_id, "setAt": now}, f, ensure_ascii=False)
    os.replace(tmp, path)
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
    if spec.get("playbook") not in PLAYBOOKS:
        _fail(f"--spec の playbook は {' / '.join(PLAYBOOKS)} のどれかで書く（{spec.get('playbook')!r}）")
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
        f"対象: {spec['target'].strip()}。work スキル（{spec['playbook']}）に従って進める",
        f"終わりの形: {spec['deliverable'].strip()}",
        f"承認済みの範囲と制約: {(spec.get('constraints') or '').strip() or 'なし'}",
        f"窓口: {hub}（終わったとき・質問で止まるとき・ユーザーの判断が要るようになったときは、止まる前にこの ID へ send_message で知らせる）",
    ]
    routine_ops = profile_routine_post_ops()
    if routine_ops:
        # 「人への投稿」の一律禁止で、優先規則が AI 実行を許した定型操作まで落とさないため、該当箇所をそのまま埋める
        lines.append(
            f"{ROUTINE_POST_OPS_KEY}（作業のセッションの決まりの「ユーザーが決める操作」に代えて、次の操作は人への投稿の禁止の対象外とし、"
            "定めた手順のなかで承認を待たずに行う。行ったら報告に「定型操作: 済み」と、行えなかったら理由を書く。これ以外の投稿は今までどおり止まる）:"
        )
        lines.extend(f"    - {op}" for op in routine_ops)
    no_ask_ops = profile_no_ask_ops()
    if no_ask_ops:
        # 利用者が決めた「聞かずに進めてよい操作」を、子セッションが 4 条件・マージ前の停止・承認待ちで止まり直さないよう、該当箇所をそのまま埋める
        lines.append(
            f"{NO_ASK_OPS_KEY}（作業のセッションの決まりの「止まる 4 条件」「PR に push する作業」「ユーザーが決める操作」に代えて、次の操作に限り、聞かずに行って行ったことを報告する。"
            "操作と範囲の両方が読み取れる行だけを有効とし、当てはまるか迷う操作は作業のセッションの決まりに戻して聞く）:"
        )
        lines.extend(f"    - {op}" for op in no_ask_ops)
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
    if args.hub_cmd == "set":
        hub_set(args.session)
    else:
        print(recorded_hub())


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
