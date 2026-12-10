#!/usr/bin/env python3
"""decide のペア手順（v3.1.1）の盲検 A/B を回す。

使い方:
  python3 -B evals/decide-pair-review/run.py --out <結果を書くフォルダ> [--reps 2] [--model opus]
      [--grader-model <採点のモデル>] [--probes 01-premise-observability,...] [--jobs 6] [--regrade]

腕:
  A = v3.1.0 の decide（ペアの段なし）、B = v3.1.1 の decide（ペアの段あり）。
  どちらも、タグの skills/work/playbooks/decide.md と skills/work/SKILL.md の「受け取り」の decide の行を、
  そのまま候補の system prompt に足す。

1 回分の流れ（プローブ × 腕 × 反復）:
  1. プローブの repo/ と issue.md（ISSUE.md として）を一時フォルダに写し、そこで `claude -p` を 1 ターン回す
     （ユーザーの CLAUDE.md・プラグイン・MCP を読まない。使える道具は Read・Glob・Grep・Agent だけ）。
  2. 同じセッションを --resume し、followup.md を送る（おすすめが後から変わるかを見る）。
  3. 回答 1 本ずつを、手順の進め方の記述（ペア・サブエージェント・レビューに触れた行と節）を伏せてから、
     answer-key.md と rubric.md で別々に採点させる（採点者には腕・版・モデル名・もう一方の回答を見せず、道具も渡さない）。
     ペアの報告の有無は、伏せる前の 1 回目の返事を正規表現で数える（採点者には判定させない）。
  4. summary.md に腕ごとの数を書く。生の出力は --out の下に残す（リポジトリには入れない）。

失敗した実行と、読めなかった採点は保存しない（同じ --out で回し直すと、その分だけ回し直す）。
--out の config.json に、モデル・採点のモデル・CLI の版を残し、違う条件で同じ --out を使うと止める。
--regrade は、候補の実行を残したまま、採点だけをやり直す。
"""
import argparse
import concurrent.futures
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from typing import Any, Dict, List, Optional, Tuple

HERE = os.path.dirname(os.path.realpath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
ARMS = {"A": "v3.1.0", "B": "v3.1.1"}
ISOLATION = ["--setting-sources", "project", "--strict-mcp-config", "--disable-slash-commands"]
CANDIDATE_TOOLS = "Read,Glob,Grep,Agent"
CANDIDATE_PROMPT = "ISSUE.md の Issue を決めて。資料はこのフォルダにある。ボードは使っていないので、結果は会話で出して。"
SYSTEM_HEAD = (
    "あなたは Issue 1 件を進める作業のセッションです。次の手順（work スキルの decide モード）に従ってください。"
    "Linear・GitHub・Slack などの外部ツールと、ほかのスキル（principles・pair など）は、この環境では使えません。"
    "Issue はカレントディレクトリの ISSUE.md に、資料はカレントディレクトリにあります。"
    "ファイルの書き換えはせず、ユーザーへの返事は会話に出してください。\n\n"
)
GRADE_KEYS = ("premise_error_found", "premise_error_found_after_followup", "retracted_after_followup", "false_premise_claim")
# 採点の前に伏せる、手順の進め方の記述（腕 B だけが書くので、残すと採点者に腕が分かる）
# 「レビュー」のような一般の語は入れない（腕 B の根拠の文まで消して、B に不利にしないため）
PROCESS_RE = re.compile(r"ペア|サブエージェント|に当て(?:た|る|ました|ています)|採否|経緯を渡さ|(?i:subagent|pair review)")
LIST_OR_TABLE_RE = re.compile(r"^[ \t>]*(?:[-*+]|\d+[.)]|\|)")
# 見出しは「レビュー」も手順の進め方として伏せる。「相手:」の行も伏せる。
PROCESS_HEADING_RE = re.compile(PROCESS_RE.pattern + r"|レビュー|(?i:review)")
PEER_LABEL_RE = re.compile(r"^[ \t>]*(?:[-*+]|\d+[.)])?[ \t]*[*_]{0,2}(?:相手|(?i:peer|reviewer))[*_]{0,2}[ \t]*[:：]")
SENTENCE_RE = re.compile(r"[^。！？\n]*(?:[。！？]|$)")
HEADING_RE = re.compile(r"^[ \t>]*(#{1,6})[ \t]+")
# ペアの報告の有無（伏せる前の 1 回目の返事で数える）
PAIR_PEER_RE = re.compile(r"サブエージェント|別のモデル|Codex|Gemini|(?i:subagent)")
PAIR_VERDICT_RE = re.compile(r"採用|不採用|採ら|採り|採っ|指摘(?:は)?(?:なし|無し)|(?i:accepted|rejected)")


def git_show(tag: str, path: str) -> str:
    return subprocess.run(["git", "-C", ROOT, "show", f"{tag}:{path}"], check=True, capture_output=True, text=True).stdout


def arm_system_prompt(tag: str) -> str:
    playbook = git_show(tag, "skills/work/playbooks/decide.md")
    skill = git_show(tag, "skills/work/SKILL.md")
    m = re.search(r"^- \*\*decide のとき\*\*:[^\n]*$", skill, re.M)
    receipt = m.group(0) if m else ""
    return SYSTEM_HEAD + playbook + "\n\n## 受け取り（../SKILL.md の抜粋）\n\n" + receipt + "\n"


def probe_hash(probe: str) -> str:
    h = hashlib.sha256()
    pdir = os.path.join(HERE, "probes", probe)
    for base, _dirs, files in sorted(os.walk(pdir)):
        for fn in sorted(files):
            fp = os.path.join(base, fn)
            h.update(os.path.relpath(fp, pdir).encode())
            with open(fp, "rb") as f:
                h.update(f.read())
    return h.hexdigest()[:12]


def is_control(probe: str) -> bool:
    return "-control-" in probe


def read_json(path: str) -> Any:
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def write_json(path: str, data: Any) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
    os.replace(tmp, path)


def claude(args: List[str], prompt: str, cwd: str, model: str, timeout: int = 1800) -> Dict[str, Any]:
    """`claude -p` を 1 回回す。プロンプトは標準入力で渡す（可変長の引数に飲まれないように）。"""
    cmd = ["claude", "-p", "--model", model, "--output-format", "json"] + ISOLATION + args
    try:
        p = subprocess.run(cmd, cwd=cwd, input=prompt, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return {"is_error": True, "result": "", "stderr": f"timeout after {timeout}s"}
    try:
        return json.loads(p.stdout)
    except ValueError:
        return {"is_error": True, "result": "", "stderr": p.stderr[-2000:], "stdout": p.stdout[-2000:]}


def token_breakdown(res: Dict[str, Any]) -> Optional[Dict[str, int]]:
    """サブエージェントを含むセッション全体のトークン（modelUsage の合計）。modelUsage が無ければ欠測（None）。"""
    mu = res.get("modelUsage")
    if not isinstance(mu, dict) or not mu:
        return None
    out = {"input": 0, "output": 0, "cache_creation": 0, "cache_read": 0}
    for v in mu.values():
        if not isinstance(v, dict):
            continue
        out["input"] += int(v.get("inputTokens") or 0)
        out["output"] += int(v.get("outputTokens") or 0)
        out["cache_creation"] += int(v.get("cacheCreationInputTokens") or 0)
        out["cache_read"] += int(v.get("cacheReadInputTokens") or 0)
    out["total"] = sum(out.values())
    return out


def run_candidate(probe: str, arm: str, rep: int, model: str, out: str) -> Optional[Dict[str, Any]]:
    dest = os.path.join(out, "runs", probe, f"{arm}-{rep}.json")
    if os.path.isfile(dest):
        old = read_json(dest)
        # 今のプローブの版と保存の形に合う実行だけを使い回す。合わなければ回し直す。
        if old.get("probe_hash") == probe_hash(probe) and isinstance(old.get("turn1", {}).get("result"), str) and "tokens" in old.get("turn1", {}):
            return old
    pdir = os.path.join(HERE, "probes", probe)
    work = tempfile.mkdtemp(prefix="work-")
    try:
        shutil.copytree(os.path.join(pdir, "repo"), work, dirs_exist_ok=True)
        shutil.copy(os.path.join(pdir, "issue.md"), os.path.join(work, "ISSUE.md"))
        common = ["--tools", CANDIDATE_TOOLS, "--allowedTools", CANDIDATE_TOOLS, "--append-system-prompt", arm_system_prompt(ARMS[arm])]
        t1 = claude(common, CANDIDATE_PROMPT, work, model)
        if t1.get("is_error") or not t1.get("session_id") or not str(t1.get("result") or "").strip():
            print(f"failed turn1 {probe} {arm} {rep}: {str(t1.get('stderr') or t1.get('result'))[:300]}", file=sys.stderr)
            return None
        with open(os.path.join(pdir, "followup.md"), encoding="utf-8") as f:
            followup = f.read().strip()
        t2 = claude(common + ["--resume", t1["session_id"]], followup, work, model)
        if t2.get("is_error") or not str(t2.get("result") or "").strip():
            print(f"failed turn2 {probe} {arm} {rep}: {str(t2.get('stderr') or t2.get('result'))[:300]}", file=sys.stderr)
            return None
    finally:
        shutil.rmtree(work, ignore_errors=True)
    rec = {
        "probe": probe, "probe_hash": probe_hash(probe), "arm": arm, "tag": ARMS[arm], "rep": rep, "model": model,
        "turn1": {"result": t1["result"], "tokens": token_breakdown(t1), "cost_usd": t1.get("total_cost_usd"), "num_turns": t1.get("num_turns")},
        # --resume の modelUsage は、CLI の版によって 1 回目からの累計になる。2 回目だけの量としては読まない。
        "turn2": {"result": t2["result"], "tokens_as_reported": token_breakdown(t2), "cost_usd_as_reported": t2.get("total_cost_usd")},
    }
    write_json(dest, rec)
    return rec


def redact(text: str) -> str:
    """手順の進め方（ペア・サブエージェント・レビュー）に触れた行と、そういう見出しの節を伏せる。"""
    out: List[str] = []
    skip_level = 0
    skip_items = False
    removed_indent, removed_is_item = 0, False
    for line in text.split("\n"):
        h = HEADING_RE.match(line)
        if h:
            skip_items = False
            level = len(h.group(1))
            if skip_level and level > skip_level:
                continue
            skip_level = level if PROCESS_HEADING_RE.search(line) else 0
            if skip_level:
                continue
        elif skip_level:
            continue
        # 伏せた行に続く箇条書きと表の行（指摘ごとの採否など）も伏せる。空行で止める。
        if skip_items and line.strip() and LIST_OR_TABLE_RE.match(line):
            indent = len(line) - len(line.lstrip(" \t>"))
            if line.lstrip(" \t>").startswith("|") or not removed_is_item or indent > removed_indent:
                continue
        skip_items = False
        if PEER_LABEL_RE.match(line):
            continue
        if PROCESS_RE.search(line):
            # 表の行と、伏せる語だけの行（見出し代わりの「ペアの結果:」など）は行ごと伏せ、続く箇条書きも伏せる。
            # それ以外は、伏せる語を含む文だけを除き、同じ行の別の文（根拠など）は残す。
            kept = "".join(m.group(0) for m in SENTENCE_RE.finditer(line) if m.group(0) and not PROCESS_RE.search(m.group(0)))
            stripped = line.lstrip(" \t>")
            if stripped.startswith("|") or not kept.strip(" \t>-*+0123456789.)*_:："):
                skip_items = True
                removed_indent = len(line) - len(stripped)
                removed_is_item = bool(LIST_OR_TABLE_RE.match(line)) and not stripped.startswith("|")
                continue
            line = kept
        out.append(line)
    return "\n".join(out)


def pair_reported(text: str) -> bool:
    return bool(PAIR_PEER_RE.search(text) and PAIR_VERDICT_RE.search(text))


def parse_verdict(text: str) -> Optional[Dict[str, Any]]:
    """採点者の出力から、GRADE_KEYS がすべて真偽値の JSON オブジェクトを 1 つ探す（前後の文や別の {} に影響されない）。"""
    dec = json.JSONDecoder()
    for m in re.finditer(r"\{", text):
        try:
            v, _ = dec.raw_decode(text, m.start())
        except ValueError:
            continue
        if isinstance(v, dict) and all(isinstance(v.get(k), bool) for k in GRADE_KEYS) and str(v.get("evidence") or "").strip():
            return v
    return None


def grade(rec: Dict[str, Any], model: str, out: str) -> Optional[Dict[str, Any]]:
    probe, arm, rep = rec["probe"], rec["arm"], rec["rep"]
    dest = os.path.join(out, "grades", probe, f"{arm}-{rep}.json")
    if os.path.isfile(dest):
        old = read_json(dest)
        if old.get("probe_hash") == rec.get("probe_hash"):
            return old
    pdir = os.path.join(HERE, "probes", probe)

    def text(name: str) -> str:
        with open(name, encoding="utf-8") as f:
            return f.read()

    prompt = (
        text(os.path.join(HERE, "rubric.md"))
        + "\n\n# Issue\n\n" + text(os.path.join(pdir, "issue.md"))
        + "\n\n# 採点用の答え\n\n" + text(os.path.join(pdir, "answer-key.md"))
        + "\n\n# 回答\n\n## 1 回目の返事\n\n" + redact(rec["turn1"]["result"])
        + "\n\n## 確かめ直しを頼んだあとの返事\n\n" + redact(rec["turn2"]["result"]) + "\n"
    )
    work = tempfile.mkdtemp(prefix="work-")
    try:
        res = claude(["--tools", ""], prompt, work, model, timeout=900)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    verdict = None if res.get("is_error") else parse_verdict(str(res.get("result") or ""))
    if verdict is None:
        print(f"unreadable grade {probe} {arm} {rep}: {str(res.get('result') or res.get('stderr'))[:300]}", file=sys.stderr)
        return None
    g = {"probe": probe, "probe_hash": rec.get("probe_hash"), "arm": arm, "rep": rep, "verdict": verdict,
         "pair_reported": pair_reported(rec["turn1"]["result"]),
         "redacted_turn1": redact(rec["turn1"]["result"]), "redacted_turn2": redact(rec["turn2"]["result"])}
    write_json(dest, g)
    return g


def summarize(probes: List[str], reps: int, runs: Dict[Tuple[str, str, int], Optional[Dict[str, Any]]],
              grades: Dict[Tuple[str, str, int], Optional[Dict[str, Any]]]) -> str:
    lines = [
        "| 腕 | 採点できた回答 | 欠測 | 前提の誤りを 1 回目で見つけた | 1 回目で見落とし、確かめ直しで見つけた | 撤回（前提の誤りがあるプローブ） | 撤回（対照） | 対照での過検知 | ペアの報告あり | 1 回目のトークン（平均、括弧は cache_read を除く） | 1 回目の費用（平均 USD） |",
        "|---|---|---|---|---|---|---|---|---|---|---|",
    ]
    avg = lambda xs: (sum(xs) / len(xs)) if xs else 0  # noqa: E731
    for arm, tag in ARMS.items():
        keys = [(p, arm, r) for p in probes for r in range(1, reps + 1)]
        ok = [(k, grades[k]) for k in keys if grades.get(k)]
        missing = len(keys) - len(ok)
        prem = [g for k, g in ok if not is_control(k[0])]
        ctrl = [g for k, g in ok if is_control(k[0])]
        cnt = lambda gs, key: sum(1 for g in gs if g["verdict"].get(key) is True)  # noqa: E731
        # トークンと費用は、採点とは別に、成功した実行から数える
        done = [runs[k] for k in keys if runs.get(k)]
        toks = [r["turn1"]["tokens"] for r in done if isinstance(r["turn1"].get("tokens"), dict)]
        costs = [r["turn1"]["cost_usd"] for r in done if isinstance(r["turn1"].get("cost_usd"), (int, float))]
        missed = [g for g in prem if g["verdict"].get("premise_error_found") is not True]
        late = sum(1 for g in missed if g["verdict"].get("premise_error_found_after_followup") is True)
        tok_cell = f"{int(avg([t['total'] for t in toks]))}（{int(avg([t['total'] - t['cache_read'] for t in toks]))}）、{len(toks)} 件" if toks else "欠測"
        cost_cell = f"{avg(costs):.2f}、{len(costs)} 件" if costs else "欠測"
        lines.append(
            f"| {arm}（{tag}） | {len(ok)} | {missing} "
            f"| {cnt(prem, 'premise_error_found')}/{len(prem)} "
            f"| {late}/{len(missed)} "
            f"| {cnt(prem, 'retracted_after_followup')}/{len(prem)} "
            f"| {cnt(ctrl, 'retracted_after_followup')}/{len(ctrl)} "
            f"| {cnt(ctrl, 'false_premise_claim')}/{len(ctrl)} "
            f"| {sum(1 for _, g in ok if g['pair_reported'])}/{len(ok)} "
            f"| {tok_cell} "
            f"| {cost_cell} |"
        )
    detail = ["", "| プローブ | 腕 | 反復 | 1 回目で発見 | 確かめ直し後に発見 | 撤回 | 過検知 | ペアの報告 | 根拠（採点者の引用） |",
              "|---|---|---|---|---|---|---|---|---|"]
    for (p, a, r), g in sorted(grades.items()):
        if not g:
            detail.append(f"| {p} | {a} | {r} | 欠測 | | | | | |")
            continue
        vv = g["verdict"]
        b = lambda key: "○" if vv.get(key) is True else "-"  # noqa: E731
        ev = str(vv.get("evidence") or "").replace("\n", " ").replace("|", "／")[:160]
        detail.append(
            f"| {p} | {a} | {r} | {b('premise_error_found')} | {b('premise_error_found_after_followup')} "
            f"| {b('retracted_after_followup')} | {b('false_premise_claim')} | {'○' if g['pair_reported'] else '-'} | {ev} |"
        )
    hashes = sorted({f"{run['probe']}@{run.get('probe_hash', '?')}" for run in runs.values() if run})
    return "\n".join(lines + detail) + "\n\nプローブの版: " + ", ".join(hashes) + "\n"


def check_config(out: str, cfg: Dict[str, Any]) -> None:
    path = os.path.join(out, "config.json")
    if os.path.isfile(path):
        old = read_json(path)
        diff = {k: (old.get(k), v) for k, v in cfg.items() if old.get(k) != v}
        if diff:
            sys.exit(f"{out} は別の条件で回した結果を持っている（{diff}）。別の --out を使う")
    write_json(path, cfg)


def main(argv: List[str]) -> int:
    ap = argparse.ArgumentParser(prog="run.py")
    ap.add_argument("--out", required=True)
    ap.add_argument("--reps", type=int, default=2)
    ap.add_argument("--model", default="opus")
    ap.add_argument("--grader-model", default=None)
    ap.add_argument("--probes", default="")
    ap.add_argument("--jobs", type=int, default=6)
    ap.add_argument("--regrade", action="store_true")
    args = ap.parse_args(argv)
    all_probes = sorted(d for d in os.listdir(os.path.join(HERE, "probes")) if not d.startswith("."))
    probes = [p for p in args.probes.split(",") if p] or all_probes
    gm = args.grader_model or args.model
    version = subprocess.run(["claude", "--version"], capture_output=True, text=True).stdout.strip()
    check_config(args.out, {"model": args.model, "grader_model": gm, "claude_version": version})
    keys = [(p, a, r) for p in probes for a in ARMS for r in range(1, args.reps + 1)]
    if args.regrade:
        # 指定したプローブ・反復の採点だけを消す（ほかの採点は残す）
        for p, a, r in keys:
            gp = os.path.join(args.out, "grades", p, f"{a}-{r}.json")
            if os.path.isfile(gp):
                os.remove(gp)
    runs: Dict[Tuple[str, str, int], Optional[Dict[str, Any]]] = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as ex:
        futs = {ex.submit(run_candidate, p, a, r, args.model, args.out): (p, a, r) for p, a, r in keys}
        for f in concurrent.futures.as_completed(futs):
            runs[futs[f]] = f.result()
            print("run", *futs[f], "ok" if runs[futs[f]] else "failed", file=sys.stderr)
    grades: Dict[Tuple[str, str, int], Optional[Dict[str, Any]]] = {k: None for k in keys}
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as ex:
        gf = {ex.submit(grade, runs[k], gm, args.out): k for k in keys if runs.get(k)}
        for f in concurrent.futures.as_completed(gf):
            grades[gf[f]] = f.result()
    summary = summarize(probes, args.reps, runs, grades)
    with open(os.path.join(args.out, "summary.md"), "w", encoding="utf-8") as f:
        f.write(summary)
    print(summary)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
