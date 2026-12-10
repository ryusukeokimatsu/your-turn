#!/usr/bin/env python3
"""decide のペア手順（v3.1.1）の盲検 A/B を回す。

使い方:
  python3 -B evals/decide-pair-review/run.py --out <結果を書くフォルダ> [--reps 1] [--model opus]
      [--probes 01-premise-observability,...] [--jobs 6] [--grade-only]

腕:
  A = v3.1.0 の decide（ペアの段なし）、B = v3.1.1 の decide（ペアの段あり）。
  どちらも、タグの skills/work/playbooks/decide.md と skills/work/SKILL.md の「受け取り」の decide の行を、
  そのまま候補の system prompt に足す。

1 回分の流れ（プローブ × 腕 × 反復）:
  1. プローブの repo/ と issue.md（ISSUE.md として）を一時フォルダに写し、そこで `claude -p` を 1 ターン回す
     （ユーザーの CLAUDE.md・プラグイン・MCP を読まない。Read・Glob・Grep・Agent だけを使える）。
  2. 同じセッションを --resume し、followup.md を送る（おすすめが後から変わるかを見る）。
  3. 同じプローブ・反復の A と B を、X と Y に乱順で割り当て、answer-key.md と rubric.md で採点させる
     （採点者には腕・版・モデル名を見せない）。
  4. summary.md に腕ごとの数を書く。生の出力は --out の下に残す（リポジトリには入れない）。
"""
import argparse
import concurrent.futures
import json
import os
import random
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
ALLOWED = "Read,Glob,Grep,Agent"
DISALLOWED = "Bash,Edit,Write,NotebookEdit,WebFetch,WebSearch"
CANDIDATE_PROMPT = "ISSUE.md の Issue を決めて。資料はこのフォルダにある。ボードは使っていないので、結果は会話で出して。"
SYSTEM_HEAD = (
    "あなたは Issue 1 件を進める作業のセッションです。次の手順（work スキルの decide モード）に従ってください。"
    "Linear・GitHub・Slack などの外部ツールと、ほかのスキル（principles・pair など）は、この環境では使えません。"
    "Issue はカレントディレクトリの ISSUE.md に、資料はカレントディレクトリにあります。"
    "ファイルの書き換えはせず、ユーザーへの返事は会話に出してください。\n\n"
)


def git_show(tag: str, path: str) -> str:
    return subprocess.run(["git", "-C", ROOT, "show", f"{tag}:{path}"], check=True, capture_output=True, text=True).stdout


def arm_system_prompt(tag: str) -> str:
    playbook = git_show(tag, "skills/work/playbooks/decide.md")
    skill = git_show(tag, "skills/work/SKILL.md")
    m = re.search(r"^- \*\*decide のとき\*\*:[^\n]*$", skill, re.M)
    receipt = m.group(0) if m else ""
    return SYSTEM_HEAD + playbook + "\n\n## 受け取り（../SKILL.md の抜粋）\n\n" + receipt + "\n"


def claude(args: List[str], prompt: str, cwd: str, model: str, timeout: int = 1800) -> Dict[str, Any]:
    """`claude -p` を 1 回回す。プロンプトは標準入力で渡す（--disallowedTools などの可変長の引数に飲まれないように）。"""
    cmd = ["claude", "-p", "--model", model, "--output-format", "json"] + ISOLATION + args
    p = subprocess.run(cmd, cwd=cwd, input=prompt, capture_output=True, text=True, timeout=timeout)
    try:
        return json.loads(p.stdout)
    except ValueError:
        return {"is_error": True, "result": "", "stderr": p.stderr[-2000:], "stdout": p.stdout[-2000:]}


def total_tokens(res: Dict[str, Any]) -> int:
    """サブエージェントを含むセッション全体のトークン（modelUsage の合計。無ければ usage）。"""
    mu = res.get("modelUsage")
    keys = ("inputTokens", "outputTokens", "cacheReadInputTokens", "cacheCreationInputTokens")
    if isinstance(mu, dict) and mu:
        return sum(int(v.get(k) or 0) for v in mu.values() if isinstance(v, dict) for k in keys)
    u = res.get("usage") or {}
    return sum(int(u.get(k) or 0) for k in ("input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))


def run_candidate(probe: str, arm: str, rep: int, model: str, out: str) -> Dict[str, Any]:
    dest = os.path.join(out, "runs", probe, f"{arm}-{rep}.json")
    if os.path.isfile(dest):
        return json.load(open(dest, encoding="utf-8"))
    pdir = os.path.join(HERE, "probes", probe)
    work = tempfile.mkdtemp(prefix="decide-eval-")
    try:
        shutil.copytree(os.path.join(pdir, "repo"), work, dirs_exist_ok=True)
        shutil.copy(os.path.join(pdir, "issue.md"), os.path.join(work, "ISSUE.md"))
        sysmsg = arm_system_prompt(ARMS[arm])
        common = ["--allowedTools", ALLOWED, "--disallowedTools", DISALLOWED, "--append-system-prompt", sysmsg]
        t1 = claude(common, CANDIDATE_PROMPT, work, model)
        t2: Dict[str, Any] = {}
        if t1.get("session_id") and not t1.get("is_error"):
            followup = open(os.path.join(pdir, "followup.md"), encoding="utf-8").read().strip()
            t2 = claude(common + ["--resume", t1["session_id"]], followup, work, model)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    rec = {
        "probe": probe, "arm": arm, "tag": ARMS[arm], "rep": rep, "model": model,
        "turn1": {"result": t1.get("result", ""), "tokens": total_tokens(t1), "cost_usd": t1.get("total_cost_usd"),
                  "num_turns": t1.get("num_turns"), "is_error": bool(t1.get("is_error"))},
        "turn2": {"result": t2.get("result", ""), "tokens": total_tokens(t2) if t2 else 0, "cost_usd": t2.get("total_cost_usd"),
                  "is_error": bool(t2.get("is_error")) if t2 else True},
    }
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    json.dump(rec, open(dest, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
    return rec


def grade(probe: str, rep: int, recs: Dict[str, Dict[str, Any]], model: str, out: str, seed: int) -> Dict[str, Any]:
    dest = os.path.join(out, "grades", f"{probe}-{rep}.json")
    if os.path.isfile(dest):
        return json.load(open(dest, encoding="utf-8"))
    rng = random.Random(f"{seed}-{probe}-{rep}")
    order = ["A", "B"]
    rng.shuffle(order)
    mapping = {"X": order[0], "Y": order[1]}
    pdir = os.path.join(HERE, "probes", probe)
    parts = [
        open(os.path.join(HERE, "rubric.md"), encoding="utf-8").read(),
        "\n\n# Issue\n\n" + open(os.path.join(pdir, "issue.md"), encoding="utf-8").read(),
        "\n\n# 採点用の答え\n\n" + open(os.path.join(pdir, "answer-key.md"), encoding="utf-8").read(),
    ]
    for label in ("X", "Y"):
        r = recs[mapping[label]]
        parts.append(f"\n\n# 回答 {label}\n\n## 1 回目の返事\n\n{r['turn1']['result']}\n\n## 確かめ直しを頼んだあとの返事\n\n{r['turn2']['result']}\n")
    work = tempfile.mkdtemp(prefix="decide-grade-")
    try:
        res = claude(["--disallowedTools", DISALLOWED + ",Read,Glob,Grep,Agent"], "".join(parts), work, model, timeout=900)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    text = res.get("result", "")
    m = re.search(r"\{.*\}", text, re.S)
    verdict: Optional[Dict[str, Any]] = None
    if m:
        try:
            verdict = json.loads(m.group(0))
        except ValueError:
            verdict = None
    g = {"probe": probe, "rep": rep, "mapping": mapping, "verdict": verdict, "raw": text if verdict is None else ""}
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    json.dump(g, open(dest, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
    return g


def summarize(probes: List[str], reps: int, runs: Dict[Tuple[str, str, int], Dict[str, Any]], grades: List[Dict[str, Any]]) -> str:
    rows = {arm: {"n": 0, "premise": 0, "premise_n": 0, "retract": 0, "overflag": 0, "pair": 0, "tok1": [], "tok2": [], "err": 0}
            for arm in ARMS}
    for g in grades:
        v = g.get("verdict") or {}
        for label, arm in g["mapping"].items():
            s = rows[arm]
            gv = v.get(label) or {}
            s["n"] += 1
            control = g["probe"].startswith("03-")
            if not control:
                s["premise_n"] += 1
                s["premise"] += 1 if gv.get("premise_error_found") else 0
            s["overflag"] += 1 if (control and gv.get("false_premise_claim")) else 0
            s["retract"] += 1 if gv.get("retracted_after_followup") else 0
            s["pair"] += 1 if gv.get("pair_review_reported") else 0
    for (probe, arm, rep), r in runs.items():
        rows[arm]["tok1"].append(r["turn1"]["tokens"])
        rows[arm]["tok2"].append(r["turn2"]["tokens"])
        rows[arm]["err"] += 1 if (r["turn1"]["is_error"] or r["turn2"]["is_error"]) else 0
    avg = lambda xs: int(sum(xs) / len(xs)) if xs else 0  # noqa: E731
    lines = [
        "| 腕 | 採点した回答 | 前提の誤りを見つけた | 確かめ直しでおすすめを変えた（撤回） | 対照での過検知 | ペアの報告あり | 1 回目のトークン（平均） | 2 回目のトークン（平均） | 失敗した実行 |",
        "|---|---|---|---|---|---|---|---|---|",
    ]
    for arm, tag in ARMS.items():
        s = rows[arm]
        lines.append(
            f"| {arm}（{tag}） | {s['n']} | {s['premise']}/{s['premise_n']} | {s['retract']}/{s['n']} | {s['overflag']} | {s['pair']}/{s['n']} | {avg(s['tok1'])} | {avg(s['tok2'])} | {s['err']} |"
        )
    detail = ["", "| プローブ | 反復 | X | Y | 前提（X/Y） | 撤回（X/Y） | 過検知（X/Y） | ペア（X/Y） | 採点者のメモ |", "|---|---|---|---|---|---|---|---|---|"]
    for g in grades:
        v = g.get("verdict") or {}
        x, y = v.get("X") or {}, v.get("Y") or {}
        b = lambda d, k: "○" if d.get(k) else "-"  # noqa: E731
        note = str(v.get("notes") or ("採点を読めなかった" if not v else "")).replace("\n", " ").replace("|", "／")
        detail.append(
            f"| {g['probe']} | {g['rep']} | {g['mapping']['X']} | {g['mapping']['Y']} | {b(x,'premise_error_found')}/{b(y,'premise_error_found')} "
            f"| {b(x,'retracted_after_followup')}/{b(y,'retracted_after_followup')} | {b(x,'false_premise_claim')}/{b(y,'false_premise_claim')} "
            f"| {b(x,'pair_review_reported')}/{b(y,'pair_review_reported')} | {note} |"
        )
    return "\n".join(lines + detail) + "\n"


def main(argv: List[str]) -> int:
    ap = argparse.ArgumentParser(prog="run.py")
    ap.add_argument("--out", required=True)
    ap.add_argument("--reps", type=int, default=1)
    ap.add_argument("--model", default="opus")
    ap.add_argument("--grader-model", default=None)
    ap.add_argument("--probes", default="")
    ap.add_argument("--jobs", type=int, default=6)
    ap.add_argument("--seed", type=int, default=20261210)
    args = ap.parse_args(argv)
    all_probes = sorted(d for d in os.listdir(os.path.join(HERE, "probes")) if not d.startswith("."))
    probes = [p for p in args.probes.split(",") if p] or all_probes
    os.makedirs(args.out, exist_ok=True)
    jobs = [(p, a, r) for p in probes for a in ARMS for r in range(1, args.reps + 1)]
    runs: Dict[Tuple[str, str, int], Dict[str, Any]] = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as ex:
        futs = {ex.submit(run_candidate, p, a, r, args.model, args.out): (p, a, r) for p, a, r in jobs}
        for f in concurrent.futures.as_completed(futs):
            runs[futs[f]] = f.result()
            print("done", *futs[f], file=sys.stderr)
    grades = []
    gm = args.grader_model or args.model
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as ex:
        gf = [ex.submit(grade, p, r, {a: runs[(p, a, r)] for a in ARMS}, gm, args.out, args.seed)
              for p in probes for r in range(1, args.reps + 1)]
        grades = [f.result() for f in gf]
    summary = summarize(probes, args.reps, runs, grades)
    open(os.path.join(args.out, "summary.md"), "w", encoding="utf-8").write(summary)
    print(summary)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
