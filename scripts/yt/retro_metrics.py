#!/usr/bin/env python3
"""仕事の回し方の物差しを、Claude Code のセッションの記録から、1 日ずつ同じ数え方で数える。

使い方: metrics.py --day YYYY-MM-DD [--tz +09:00] [--until <UTC の時刻>] [--window <セッション ID> ...] [--projects <フォルダ>]

仕組みを変えたあとに、変える前の日と同じ数え方で比べ、残すか戻すかを決めるのに使う（retro の手順 5）。
標準出力に Markdown で出す。会話の中身は出さない。

数え方:
- 応答: API の 1 回の応答。記録には 1 つの応答が何行にも分かれて入るので、message.id で 1 つにまとめる。
  ファイルをまたいで同じ応答があっても 1 回に数える。usage が 0 の応答（API の失敗など）は数えない。
- 文脈: 応答の usage の input_tokens・cache_read_input_tokens・cache_creation_input_tokens の和。
- 読み直し: 応答の cache_read_input_tokens。1 日の合計は、本体とサブエージェントのすべての応答の和。
- サブエージェントの応答: subagents/ の下の記録と、isSidechain の応答。安いモデルは、model に sonnet か haiku を含むもの。
- 窓口: YOUR TURN!!! を集めるセッション。人が打った発言に、集める合図（COLLECT）があるセッションか、
  --window で渡したセッション。サブエージェントは含めない。
- 回: 窓口に届いた 1 つのメッセージ（人の発言、ほかのセッションからの報告、タスクの知らせ）から、
  次のメッセージまでの応答。始めのメッセージで、集める回・返事の回・報告の回・そのほかに分ける。
- 回の増え方: その回の最後の応答の文脈から、前の回の最後の応答の文脈を引いたもの。セッションの最初の回は、
  その回の最初の応答の文脈から測る。回の途中で自動の要約（compact_boundary）があった回は、増え方に数えない。
- 日: --tz の時刻での日付。回は、始めのメッセージの日に数える。
"""
import argparse
import collections
import glob
import json
import os
import re
import sys
from datetime import datetime, timedelta, timezone

from yt.config import resolve_board_id

REMINDER = re.compile(
    r"<(system-reminder|artifact-view-context|command-message|command-name|command-args|local-command-stdout)\b[^>]*>.*?</\1>",
    re.S,
)
# 集める回と返事の回の合図。board の description の起動の言葉に合わせる
COLLECT = re.compile(r"さあ.{0,8}(やる|やろ)|今日やること|窓口を引き継いで|ボードを更新|今どうなって")
REPLY = re.compile(r"答えた|返事した|\b(?:replied|answered)\b", re.I)
BOARD_SKILLS = {"board", "your-turn:board", "flow-board", "your-turn:flow-board"}
KINDS = ("集める", "返事", "報告", "そのほか")


def context_of(usage):
    return sum(usage.get(k) or 0 for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))


def human_text(d):
    """人が打った発言の本文。人の発言でなければ（システム自動注入のみの行を含め）None。"""
    origin = d.get("origin")
    if not isinstance(origin, dict) or origin.get("kind") != "human" or d.get("isMeta") or d.get("isSidechain"):
        return None
    content = (d.get("message") or {}).get("content")
    if isinstance(content, list):
        if any(isinstance(x, dict) and x.get("type") == "tool_result" for x in content):
            return None
        content = "\n".join(x.get("text", "") for x in content if isinstance(x, dict) and x.get("type") == "text")
    if not isinstance(content, str):
        return None
    cleaned = REMINDER.sub("", content).strip()
    return cleaned if cleaned else None


def incoming_kind(d):
    """窓口に届いたメッセージの種類。届いたメッセージでなければ None。"""
    text = human_text(d)
    if text is not None:
        if COLLECT.search(text):
            return "集める"
        if REPLY.search(text):
            return "返事"
        return "そのほか"
    origin = d.get("origin")
    kind = origin.get("kind") if isinstance(origin, dict) else None
    if d.get("type") == "user" and kind in ("peer", "task-notification") and not d.get("isSidechain"):
        return "報告"
    return None


def parse_ts(ts):
    """記録の時刻を、時差付きの日時にする。時差の無い時刻は UTC とみなす。読めなければ None。"""
    try:
        t = datetime.fromisoformat(ts.replace("Z", "+00:00"))
    except ValueError:
        return None
    return t if t.tzinfo else t.replace(tzinfo=timezone.utc)


def local_day(ts, tz):
    t = parse_ts(ts)
    return t.astimezone(tz).strftime("%Y-%m-%d") if t else ""


def _is_board_tool_use(item, board_id):
    if not isinstance(item, dict) or item.get("type") != "tool_use":
        return False
    name = item.get("name") or ""
    inp = item.get("input") or {}
    if not isinstance(inp, dict):
        return False
    if name == "Skill":
        return str(inp.get("skill") or "").strip() in BOARD_SKILLS
    if name == "Artifact" and inp.get("action") in ("read_db", "write_db"):
        url = str(inp.get("url") or "")
        if board_id and url:
            return board_id in url
        if inp.get("collection") == "items":
            return True
        writes = inp.get("writes")
        return isinstance(writes, list) and any(isinstance(w, dict) and w.get("collection") == "items" for w in writes)
    return False


def read_session(path, tz, until=None, board_id=""):
    """1 つの記録を読み、応答と、届いたメッセージと、要約の位置を順に返す。side はサブエージェントの応答。"""
    events = []  # ("resp", id, day, context, cache_read, model, side) / ("in", kind, day) / ("compact",) / ("window",) / ("tool", day, tid, name)
    seen = {}
    seen_tools = set()
    has_window_marker = False
    with open(path, errors="ignore") as f:
        for line in f:
            try:
                d = json.loads(line)
            except ValueError:
                continue
            ts = d.get("timestamp") or ""
            # 記録は時刻の順とは限らないので、境界より後の行だけを読み飛ばす。時刻は日時として比べる。
            if until:
                t = parse_ts(ts)
                if t is not None and t > until:
                    continue
            if d.get("type") == "system" and d.get("subtype") == "compact_boundary":
                events.append(("compact",))
                continue
            kind = incoming_kind(d)
            if kind:
                events.append(("in", kind, local_day(ts, tz)))
                continue
            msg = d.get("message") or {}
            if d.get("type") != "assistant":
                continue
            content = msg.get("content")
            if not d.get("isSidechain") and isinstance(content, list):
                if not has_window_marker and any(_is_board_tool_use(x, board_id) for x in content):
                    events.append(("window",))
                    has_window_marker = True
                day = local_day(ts, tz)
                for idx, x in enumerate(content):
                    if not isinstance(x, dict) or x.get("type") != "tool_use":
                        continue
                    tname = x.get("name") or ""
                    if tname not in ("Bash", "Artifact"):
                        continue
                    tid = str(x.get("id") or "") or f"{msg.get('id') or d.get('uuid') or ts}:{idx}:{tname}"
                    if tid not in seen_tools:
                        seen_tools.add(tid)
                        events.append(("tool", day, tid, tname))
            if not isinstance(msg.get("usage"), dict):
                continue
            rid = msg.get("id") or d.get("requestId") or d.get("uuid")
            u = msg["usage"]
            # API の失敗などで Claude Code が書いた応答は、usage が 0 で、文脈を表さない
            if rid in seen or context_of(u) == 0:
                continue
            seen[rid] = True
            events.append(("resp", rid, local_day(ts, tz), context_of(u), u.get("cache_read_input_tokens") or 0,
                           msg.get("model") or "", bool(d.get("isSidechain"))))
    return events


def turns_of(events, seen):
    """届いたメッセージごとの回。各回は {kind, day, responses, read, start, end, growth, compacted, copied}。
    seen は、ほかの窓口の記録で数えた応答の ID の集まりで、この記録の応答を足していく。seen にある応答は、
    文脈の基準には使うが、回の応答数と読み直しには数えない。その応答しか無い回は copied にする（再開した
    セッションの記録が、前の会話を写して持つため）。"""
    turns, cur, prev_end = [], None, None
    for e in events:
        if e[0] == "in":
            if cur and cur["end"] is not None:
                prev_end = cur["end"]
            cur = {"kind": e[1], "day": e[2], "responses": 0, "read": 0, "start": None, "end": None,
                   "base": prev_end, "compacted": False, "copied": False}
            turns.append(cur)
        elif e[0] == "compact":
            if cur:
                cur["compacted"] = True
                # 要約の前の終わりを、次の回の基準にしない。要約のあとに応答があれば、その応答で end が入り直す。
                cur["end"] = None
            prev_end = None
        elif e[0] == "resp" and not e[6] and cur:
            if e[1] in seen:
                cur["copied"] = True
            else:
                seen.add(e[1])
                cur["responses"] += 1
                cur["read"] += e[4]
            if cur["start"] is None:
                cur["start"] = e[3]
            cur["end"] = e[3]
    for t in turns:
        base = t["base"] if t["base"] is not None else t["start"]
        t["growth"] = None if t["compacted"] or t["end"] is None else t["end"] - base
    return [t for t in turns if not (t["copied"] and not t["responses"])]


def is_window(path, events):
    return any((e[0] == "in" and e[1] == "集める") or e[0] == "window" for e in events)


def man(n):
    """トークン数を、万の単位で 1 桁の小数にする。"""
    return f"{n / 10000:.1f} 万"


def _fmt_budget_exceeded(val, limit):
    """比較結果（val > limit）と表示文字列の丸め矛盾（例: 2.0 > 2.0）を防ぐ。"""
    for digits in (2, 3, 4):
        sv = f"{val:.{digits}f}"
        sl = f"{limit:.{digits}f}"
        if sv != sl:
            return f"{sv} > 上限 {sl}"
    return f"{val:.6f} > 上限 {limit:.2f}"


def main(argv=None):
    p = argparse.ArgumentParser()
    p.add_argument("--day", required=True, help="数える日。YYYY-MM-DD（--tz の時刻で）")
    p.add_argument("--tz", default="+09:00", help="日を区切る時差。既定は +09:00")
    p.add_argument("--projects", default=os.path.expanduser("~/.claude/projects"))
    p.add_argument("--until", default="", help="この時刻（UTC の ISO 8601。例 2026-12-01T09:40:00Z）より後の記録を読まない。前に数えた値を出し直すときに使う")
    p.add_argument("--window", action="append", default=[], help="窓口として数えるセッション ID。複数を渡せる")
    p.add_argument("--max-reply-responses", type=float, default=6.0, help="「答えた」1 回あたり応答数の予算上限（既定 6.0）")
    p.add_argument("--max-bash-per-turn", type=float, default=3.0, help="窓口 1 メッセージあたり Bash 呼び出し数の予算上限（既定 3.0）")
    p.add_argument("--max-artifact-per-turn", type=float, default=2.0, help="窓口 1 メッセージあたり Artifact 呼び出し数の予算上限（既定 2.0）")
    p.add_argument("--strict-cost", action="store_true", help="コスト予算超過時に終了コード 1 を返す")
    a = p.parse_args(argv)
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", a.day):
        sys.exit("--day は YYYY-MM-DD で書く")
    m = re.fullmatch(r"([+-])(\d{2}):(\d{2})", a.tz)
    if not m:
        sys.exit("--tz は +09:00 の形で書く")
    sign = 1 if m.group(1) == "+" else -1
    tz = timezone(sign * timedelta(hours=int(m.group(2)), minutes=int(m.group(3))))

    total_read, counted = 0, set()
    sub_models = collections.Counter()
    windows = []
    until = parse_ts(a.until) if a.until else None
    if a.until and (until is None or not re.search(r"(Z|[+-]\d\d:?\d\d)$", a.until)):
        sys.exit(f"--until は、Z か +09:00 のような時差の付いた時刻で渡す: {a.until}")
    board_id = resolve_board_id()
    for path in sorted(glob.glob(os.path.join(a.projects, "**", "*.jsonl"), recursive=True)):
        events = read_session(path, tz, until, board_id=board_id)
        for e in events:
            if e[0] == "resp" and e[2] == a.day and e[1] not in counted:
                counted.add(e[1])
                total_read += e[4]
                if e[6] or "subagents" in path.split(os.sep):
                    sub_models["安いモデル" if re.search(r"sonnet|haiku", e[5]) else "それ以外"] += 1
        if "subagents" in path.split(os.sep):
            continue
        sid = os.path.splitext(os.path.basename(path))[0]
        if sid in a.window or is_window(path, events):
            resp = [e for e in events if e[0] == "resp" and not e[6] and e[2] == a.day]
            if resp:
                windows.append((sid, events, resp))

    # 同じ応答が複数の窓口の記録に入っていても、1 回に数える。
    win_by_id = {}
    for _, _, resp in windows:
        for e in resp:
            win_by_id.setdefault(e[1], e[4])
    win_read = sum(win_by_id.values())
    win_resp_count = len(win_by_id)
    subs = sum(sub_models.values())
    other_main_count = max(0, len(counted) - win_resp_count - subs)
    print(f"# 物差し（{a.day}、UTC{a.tz}）\n")
    print(
        f"- 1 日の読み直しの合計: {man(total_read)}トークン（応答 {len(counted)} 回。本体: 窓口 {win_resp_count} 回・他セッション {other_main_count} 回 / サブエージェント {subs} 回）"
    )
    share = f"{win_read * 100 // total_read}%" if total_read else "-"
    print(f"- うち窓口: {man(win_read)}トークン（{share}）")
    cheap = f"{sub_models['安いモデル'] * 100 // subs}%" if subs else "-"
    print(f"- サブエージェントの応答: {subs} 回（うち sonnet・haiku {cheap}）")

    print("\n## 窓口\n\n| セッション | 応答 | 1 応答あたりの文脈 | 初回応答の文脈 | 最大の文脈 | 要約回数 |\n|---|---|---|---|---|---|")
    all_turns, seen = [], set()
    for sid, events, resp in windows:
        ctx = [e[3] for e in resp]
        compacts = sum(1 for e in events if e[0] == "compact")
        print(f"| {sid[:8]} | {len(resp)} | {man(sum(ctx) // len(ctx))} | {man(ctx[0])} | {man(max(ctx))} | {compacts} |")
        all_turns += [t for t in turns_of(events, seen) if t["day"] == a.day]
    if not windows:
        print("| （窓口なし） | | | | | |")

    # 分子と分母を同じ回から数える（回は、始めのメッセージの日に数える）。
    per_in = man(sum(t["read"] for t in all_turns) // len(all_turns)) if all_turns else "-"
    print(f"\n- 窓口に届いたメッセージ 1 件あたりの読み直し: {per_in}トークン（{len(all_turns)} 件。当日開始の回のみ集計するため、日をまたぐ回やメッセージ外の応答を含む上の窓口合計とは差が出ることがある）")
    replies = [t for t in all_turns if t["kind"] == "返事"]
    per_reply = f"{sum(t['responses'] for t in replies) / len(replies):.1f}" if replies else "-"
    print(f"- 「答えた」1 回あたりの応答数: {per_reply}（{len(replies)} 回。その回の応答だけを数え、続いて届いた報告の回は含めない）")

    print("\n## 窓口の文脈の増え方（1 回あたり）\n\n| 回の種類 | 回数 | 平均の増え方 | 最大の増え方 | 平均の応答数 | 平均の読み直し |\n|---|---|---|---|---|---|")
    for kind in KINDS:
        ts = [t for t in all_turns if t["kind"] == kind]
        grown = [t["growth"] for t in ts if t["growth"] is not None]
        if not ts:
            continue
        avg = man(sum(grown) // len(grown)) if grown else "-"
        top = man(max(grown)) if grown else "-"
        print(f"| {kind} | {len(ts)} | {avg} | {top} | {sum(t['responses'] for t in ts) / len(ts):.1f} | {man(sum(t['read'] for t in ts) // len(ts))} |")
    win_tools_seen = {}
    for _, evs, _ in windows:
        for e in evs:
            if e[0] == "tool" and e[1] == a.day:
                win_tools_seen.setdefault(e[2], e[3])
    win_bash = sum(1 for t in win_tools_seen.values() if t == "Bash")
    win_art = sum(1 for t in win_tools_seen.values() if t == "Artifact")
    if all_turns:
        bash_per_turn = win_bash / len(all_turns)
        art_per_turn = win_art / len(all_turns)
        print(f"- 窓口のツール呼び出し（1 メッセージあたり）: Bash {bash_per_turn:.2f} 回（計 {win_bash} 回）・Artifact {art_per_turn:.2f} 回（計 {win_art} 回）")
    else:
        bash_per_turn = 0.0
        art_per_turn = 0.0

    skipped = sum(1 for t in all_turns if t["compacted"])
    if skipped:
        print(f"\n自動の要約を挟んだメッセージ {skipped} 件は、増え方に数えていない（要約発生の延べ回数とは異なる）。")

    cost_warnings = []
    if replies:
        avg_reply_resp = sum(t["responses"] for t in replies) / len(replies)
        if avg_reply_resp > a.max_reply_responses:
            cost_warnings.append(
                f"「答えた」1 回あたりの応答数が予算超過（{_fmt_budget_exceeded(avg_reply_resp, a.max_reply_responses)}）。`board pending --plan`・空のサブエージェント並列委譲・`write_db(batch)` 1 回集約を確認してください"
            )
    if all_turns and bash_per_turn > a.max_bash_per_turn:
        cost_warnings.append(
            f"窓口の 1 メッセージあたり Bash 回数が予算超過（{_fmt_budget_exceeded(bash_per_turn, a.max_bash_per_turn)}、計 {win_bash} 回）。PR 操作・調査のサブエージェント委譲を確認してください"
        )
    if all_turns and art_per_turn > a.max_artifact_per_turn:
        cost_warnings.append(
            f"窓口の 1 メッセージあたり Artifact 回数が予算超過（{_fmt_budget_exceeded(art_per_turn, a.max_artifact_per_turn)}、計 {win_art} 回）。先頭 read_db 1 回・末尾 write_db(batch) 1 回への集約を確認してください"
        )
    if cost_warnings:
        print("\n## コスト予算警告\n")
        for w in cost_warnings:
            print(f"- ⚠️ {w}")
        if a.strict_cost:
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
