#!/bin/bash
#
# 承認フックの本物の流れ（ボード項目 JSON・approval grant・PreToolUse/PostToolUse/PostToolUseFailure）を再生するシナリオテスト。
# docs/threat-model.md の価値と「防ぐもの」をシナリオ 1〜15 で検証する。承認の根拠はボードに人が保存した返事だけで、
# 会話の発言は読まない。止まる（ask か deny）ことと、通る（allow）ことの両方を確かめる。
#
# 使い方:
#   bash scripts/approval-scenarios.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"

case "${1:-}" in
  ""|--strict) ;;
  *)
    echo "usage: $0" >&2
    exit 2
    ;;
esac

raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export STOP_LOG_FILE="$WORK/stop-log.jsonl"  # フックが止めた記録を実際の置き場へ書かない

python3 -B - "$ROOT" "$YT" "$WORK" <<'PY'
import datetime
import hashlib
import json
import os
import re
import shlex
import stat
import subprocess
import sys
from typing import Any, Dict, List, Optional, Tuple

root_dir, yt_py, work_dir = sys.argv[1], sys.argv[2], sys.argv[3]

BOARD_URL = "https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000190"
SHA_BASE = "0101010101010101010101010101010101010101"
SHA_APPROVED = "1111111111111111111111111111111111111111"
SHA_CHANGED = "2222222222222222222222222222222222222222"
SHA_REBASED = "3333333333333333333333333333333333333333"
BLOCKED = ("ask", "deny")


def now_iso(offset_sec: int = 0) -> str:
    dt = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=offset_sec)
    return dt.strftime("%Y-%m-%dT%H:%M:%S.000Z")


def first_line(text: str) -> str:
    lines = [ln.strip() for ln in (text or "").splitlines() if ln.strip()]
    return lines[0] if lines else ""


class ScenarioEnv:
    """1 シナリオ分の隔離された実行環境（設定・承認状態・git リポジトリ・gh スタブ・ボード項目）。"""

    def __init__(self, name: str) -> None:
        self.base = os.path.join(work_dir, name)
        self.cfg_dir = os.path.join(self.base, "cfg")
        self.state_dir = os.path.join(self.base, "state")
        self.appr_dir = os.path.join(self.state_dir, "approvals")
        self.bg_dir = os.path.join(self.base, "bg-state")
        self.repo_dir = os.path.join(self.base, "repo")
        self.bin_dir = os.path.join(self.base, "bin")
        self.items_dir = os.path.join(self.base, "board", "items")
        self.pr_head_file = os.path.join(self.base, "pr-head.txt")
        self.ci_file = os.path.join(self.base, "ci.txt")
        self.hub_tp = os.path.join(self.base, "projects", "hub.jsonl")
        for d in (self.cfg_dir, self.appr_dir, self.bg_dir, self.repo_dir, self.bin_dir, self.items_dir, os.path.dirname(self.hub_tp)):
            os.makedirs(d, exist_ok=True)
        cfg_path = os.path.join(self.cfg_dir, "config.json")
        with open(cfg_path, "w", encoding="utf-8") as f:
            json.dump({"boardUrl": BOARD_URL}, f)
        with open(os.path.join(self.cfg_dir, "profile.md"), "w", encoding="utf-8") as f:
            f.write("# profile\n- 課題の置き場: GitHub Issues, Linear\n")
        self.set_head(SHA_APPROVED)
        self.set_ci("pass")
        open(self.hub_tp, "a").close()
        self._init_git_repo()
        self._install_gh_stub()
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "CLAUDE_", "YOUR_TURN_"))}
        self.env.update(
            {
                "YOUR_TURN_CONFIG_DIR": self.cfg_dir,
                "YOUR_TURN_CONFIG": cfg_path,
                "YOUR_TURN_STATE_DIR": self.state_dir,
                "YOUR_TURN_APPROVAL_DIR": self.appr_dir,
                "BOARD_GUARD_STATE_DIR": self.bg_dir,
                "PATH": self.bin_dir + os.pathsep + os.environ.get("PATH", ""),
            }
        )

    def set_head(self, sha: str) -> None:
        with open(self.pr_head_file, "w", encoding="utf-8") as f:
            f.write(sha + "\n")

    def set_ci(self, bucket: str) -> None:
        with open(self.ci_file, "w", encoding="utf-8") as f:
            f.write(bucket + "\n")

    def _init_git_repo(self) -> None:
        run = lambda *a: subprocess.run(["git", "-C", self.repo_dir, *a], check=True, capture_output=True)
        run("init", "-q", "--template=")
        run("config", "user.email", "test@example.com")
        run("config", "user.name", "Test")
        run("remote", "add", "origin", "https://github.com/acme/webapp.git")
        with open(os.path.join(self.repo_dir, "README.md"), "w", encoding="utf-8") as f:
            f.write("acme webapp\n")
        run("add", "README.md")
        run("-c", "commit.gpgsign=false", "commit", "-q", "-m", "init")

    def _install_gh_stub(self) -> None:
        gh_path = os.path.join(self.bin_dir, "gh")
        script = f"""#!/bin/bash
if [ "$1" = "release" ] && [ "$2" = "view" ]; then
  tag="$3"
  if [ "$tag" = "v4.4.0" ]; then
    printf '{{"tagName":"v4.4.0","isDraft":true}}\\n'
    exit 0
  elif [ "$tag" = "v4.3.0" ]; then
    printf '{{"tagName":"v4.3.0","isDraft":false}}\\n'
    exit 0
  elif [ "$tag" = "v4.4.0-mismatch" ]; then
    printf '{{"tagName":"v4.4.9","isDraft":true}}\\n'
    exit 0
  fi
  exit 1
fi
if [ "$1" = "release" ] && [ "$2" = "edit" ]; then
  printf '%s\\n' "$*" >> "{self.base}/gh-release-edits.log"
  exit 0
fi
if [ "$1" = "pr" ] && [ "$2" = "checks" ]; then
  printf '[{{"bucket":"%s","state":"X"}}]\\n' "$(tr -d ' \\n' < "{self.ci_file}")"
  exit 0
fi
if [ "$1" = "api" ]; then
  ep=""
  accept_diff=0
  for arg in "${{@:2}}"; do
    case "$arg" in
      Accept:*diff*) accept_diff=1 ;;
      -*) ;;
      repos/*) [ -z "$ep" ] && ep="$arg" ;;
    esac
  done
  [ -z "$ep" ] && ep="$2"
  case "$ep" in
    user)
      if [[ "$*" == *".login"* ]]; then printf 'test-owner\\n'; else printf '{{"login":"test-owner"}}\\n'; fi
      exit 0 ;;
    repos/acme/webapp/pulls/70/comments*)
      cat <<'JSON'
[
  {{"id":501,"user":{{"login":"coderabbitai[bot]","type":"Bot"}},"body":"nit: check null"}},
  {{"id":502,"in_reply_to_id":501,"user":{{"login":"github-actions[bot]","type":"Bot"}},"body":"lint note"}},
  {{"id":601,"user":{{"login":"coderabbitai[bot]","type":"Bot"}},"body":"nit: naming"}},
  {{"id":602,"in_reply_to_id":601,"user":{{"login":"alice","type":"User"}},"body":"私もここ気になります"}},
  {{"id":701,"user":{{"login":"bob","type":"User"}},"body":"ここはどういう意図ですか？"}},
  {{"id":901,"user":{{"login":"coderabbitai[bot]","type":"Bot"}},"body":"nit: guard"}},
  {{"id":902,"in_reply_to_id":901,"user":{{"login":"test-owner","type":"User"}},"body":"対応しました。"}},
  {{"id":903,"in_reply_to_id":901,"user":{{"login":"coderabbitai[bot]","type":"Bot"}},"body":"Thanks!"}},
  {{"id":951,"user":{{"login":"test-owner","type":"User"}},"body":"メモ"}},
  {{"id":952,"in_reply_to_id":951,"user":{{"login":"carol","type":"User"}},"body":"見ました"}}
]
JSON
      exit 0 ;;
    repos/acme/webapp/pulls/71/comments*)
      printf '[{{"id":801,"user":{{"login":"coderabbitai[bot]","type":"Bot"}},"body":"nit"}}]\\n'
      exit 0 ;;
    repos/acme/webapp/pulls/[0-9]*)
      num="${{ep##*/}}"
      h="{SHA_APPROVED}"
      [ "$num" = "42" ] && h="$(tr -d ' \\n' < "{self.pr_head_file}")"
      if [[ "$*" == *"baseRef"* ]]; then
        printf '{{"headSha":"%s","baseRef":"main","baseSha":"{SHA_BASE}","baseRepo":"acme/webapp"}}\\n' "$h"
      elif [[ "$*" == *".user.login"* ]]; then
        if [ "$num" = "71" ]; then printf 'other-author\\n'; else printf 'test-owner\\n'; fi
      else
        printf '%s\\n' "$h"
      fi
      exit 0 ;;
    repos/acme/webapp)
      printf '{{"allowMerge":true,"allowSquash":true,"allowRebase":true}}\\n'
      exit 0 ;;
    repos/acme/webapp/compare/*)
      if [ "$accept_diff" = "1" ]; then
        if [[ "$ep" == *"{SHA_CHANGED}"* ]]; then
          printf 'diff --git a/README.md b/README.md\\nindex 1111111..2222222 100644\\n--- a/README.md\\n+++ b/README.md\\n@@ -1 +1 @@\\n-acme webapp\\n+unapproved new code\\n'
        elif [[ "$ep" == *"{SHA_REBASED}"* ]]; then
          printf 'diff --git a/README.md b/README.md\\nindex 9999999..8888888 100644\\n--- a/README.md\\n+++ b/README.md\\n@@ -15 +17 @@\\n-acme webapp\\n+approved change\\n'
        else
          printf 'diff --git a/README.md b/README.md\\nindex 1111111..3333333 100644\\n--- a/README.md\\n+++ b/README.md\\n@@ -1 +1 @@\\n-acme webapp\\n+approved change\\n'
        fi
      else
        printf '{{"status":"ahead","behind_by":0}}\\n'
      fi
      exit 0 ;;
  esac
fi
exit 1
"""
        with open(gh_path, "w", encoding="utf-8") as f:
            f.write(script)
        os.chmod(gh_path, stat.S_IRWXU)

    # --- ボード項目（人がページで返事を保存した状態）---
    def board_item(
        self, doc_id: str, url: str, title: str, ask: str, body: str, choices: List[str],
        bindings: Dict[str, Any], reply: str, note: str = "", state: str = "", extra: Optional[Dict[str, Any]] = None,
    ) -> str:
        detail = (
            f"おすすめ: {choices[0]}\n根拠: 状態を確認済み（checks.py:{len(doc_id)}）\n読んだもの: {url}\n" + body
        )
        rid = "r_" + hashlib.sha256(f"{doc_id}{reply}{note}".encode()).hexdigest()[:8]
        at = now_iso(-60)
        item: Dict[str, Any] = {
            "id": doc_id, "column": "you", "url": url, "title": title, "ask": ask, "detail": detail,
            "choices": choices, "choiceBindings": bindings, "handledAt": now_iso(-600), "updatedAt": now_iso(-600),
            "rank": 1, "rankReason": "承認待ちで操作が止まっている",
        }
        if state:
            item["state"] = state
        item.update(extra or {})
        item.update({"reply": reply, "replyNote": note, "repliedAt": at, "replyId": rid})
        item["replies"] = [{"replyId": rid, "repliedAt": at, "reply": reply, "replyNote": note, "state": state, "detail": detail, "choices": choices}]
        path = os.path.join(self.items_dir, f"{doc_id}.json")
        with open(path, "w", encoding="utf-8") as f:
            json.dump(item, f, ensure_ascii=False)
        return path

    def yt(self, args: List[str], env: Optional[Dict[str, str]] = None, stdin: str = "") -> Tuple[int, str]:
        proc = subprocess.run([sys.executable, "-B", yt_py, *args], env=env or self.env, cwd=self.repo_dir, capture_output=True, text=True, input=stdin)
        out = "\n".join(p.strip() for p in (proc.stdout or "", proc.stderr or "") if p and p.strip())
        if "Traceback (most recent call last):" in out:
            raise RuntimeError(f"yt {' '.join(args[:2])} crashed: {out}")
        return proc.returncode, out

    def grant(self, src: str, board_item: str = "", env: Optional[Dict[str, str]] = None) -> Tuple[int, str]:
        args = ["approval", "grant", "--from-board", src] + (["--board-item", board_item] if board_item else [])
        return self.yt(args, env=env)

    def hook(self, name: str, payload: Dict[str, Any], env: Optional[Dict[str, str]] = None) -> Tuple[str, str]:
        rc, _ = 0, ""
        proc = subprocess.run([sys.executable, "-B", yt_py, "hook", name], input=json.dumps(payload, ensure_ascii=False), env=env or self.env, cwd=self.repo_dir, capture_output=True, text=True)
        if proc.returncode != 0 or "Traceback" in (proc.stderr or ""):
            raise RuntimeError(f"hook {name} crashed rc={proc.returncode}: {proc.stderr}")
        raw = (proc.stdout or "").strip()
        if not raw:
            return "passthrough", ""
        hso = json.loads(raw).get("hookSpecificOutput") or {}
        return str(hso.get("permissionDecision") or "passthrough"), str(hso.get("permissionDecisionReason") or "")

    def run_tool(
        self, tool_use_id: str, tool_name: str, tool_input: Dict[str, Any], outcome: str = "ok",
        session: str = "sess_hub", transcript: str = "", env: Optional[Dict[str, str]] = None,
    ) -> Tuple[str, str]:
        """PreToolUse を通し、allow なら outcome（ok / fail / interrupt / timeout / none）どおりに PostToolUse 系を流す。"""
        payload = {
            "session_id": session, "tool_use_id": tool_use_id, "transcript_path": transcript or self.hub_tp,
            "cwd": self.repo_dir, "tool_name": tool_name, "tool_input": tool_input,
        }
        decision, reason = self.hook("stop-gate", dict(payload, hook_event_name="PreToolUse"), env=env)
        if decision != "allow" or outcome == "none":
            return decision, reason
        if outcome == "ok":
            self.hook("stop-gate-post", dict(payload, hook_event_name="PostToolUse"), env=env)
        else:
            err = {"fail": "External API Error 503: upstream service unavailable", "timeout": "Command timed out after 2m 0s", "interrupt": "Interrupted by user"}[outcome]
            self.hook("stop-gate-failure", dict(payload, hook_event_name="PostToolUseFailure", error=err, is_interrupt=(outcome == "interrupt")), env=env)
        return decision, reason

    def bash(self, tid: str, cmd: str, outcome: str = "ok", **kw: Any) -> Tuple[str, str]:
        return self.run_tool(tid, "Bash", {"command": cmd}, outcome=outcome, **kw)


def comment_item(env: ScenarioEnv, num: int, body: str, reply: str = "コメントする", note: str = "") -> str:
    return env.board_item(
        f"pr-acme-webapp-{num}", f"https://github.com/acme/webapp/pull/{num}", f"PR #{num}", f"PR #{num} にコメントしますか？",
        f"--- 投稿する文面 ---\n{body}\n---", ["コメントする", "見送る"],
        {"コメントする": {"action": "external_post", "target": f"acme/webapp#{num}"}}, reply, note=note,
    )


def merge_item(env: ScenarioEnv, num: int, when: str = "") -> str:
    b: Dict[str, Any] = {"action": "merge", "target": f"acme/webapp#{num}"}
    if when:
        b["when"] = when
    return env.board_item(
        f"pr-acme-webapp-{num}", f"https://github.com/acme/webapp/pull/{num}", f"PR #{num}", f"PR #{num} をマージしますか？",
        "", ["マージする", "見送る"], {"マージする": b}, "マージする", state=f"{SHA_APPROVED}:main:ready",
    )


def merge_cmd(num: int, sha: str = SHA_APPROVED) -> str:
    return f"gh pr merge {num} -R acme/webapp --squash --match-head-commit {sha}"


def build_17_items(env: ScenarioEnv) -> List[Tuple[str, str, Dict[str, Any]]]:
    """2026-12-15 の窓口で起きた 17 件（Approve 2・起票 8・状態を閉じる操作 6・コメント 1）を、項目ごとの返事として作る。"""
    ops: List[Tuple[str, str, Dict[str, Any]]] = []
    for n in (101, 102):
        p = env.board_item(
            f"pr-acme-webapp-{n}", f"https://github.com/acme/webapp/pull/{n}", f"PR #{n}", f"PR #{n} を Approve しますか？",
            "--- 投稿する文面 ---\nLGTM\n---", ["Approve する", "見送る"],
            {"Approve する": {"action": "external_post", "target": f"acme/webapp#{n}", "kind": "approve"}}, "Approve する",
        )
        ops.append((p, "Bash", {"command": f'gh pr review {n} -R acme/webapp --approve -b "LGTM"'}))
    for i in range(1, 9):
        desc = f"Split follow-up item {i} from triage."
        p = env.board_item(
            f"chat-split-{i}", "https://tracker.example.com/team/ENG", f"起票 {i}", f"linear-team:ENG に起票しますか？",
            f"--- 起票 ---\nFollow-up task {i}\n\n{desc}\n---", ["起票する", "見送る"],
            {"起票する": {"action": "external_post", "target": "linear-team:ENG"}}, "起票する",
        )
        ops.append((p, "mcp__linear__save_issue", {"team": "ENG", "title": f"Follow-up task {i}", "description": desc}))
    for i in range(1, 7):
        key = f"ENG-{10 + i}"
        st = "Done" if i <= 4 else "Canceled"
        p = env.board_item(
            f"issue-{key}", f"https://tracker.example.com/issue/{key}", key, f"{key} を {st} にしますか？", "", [f"{st} にする", "見送る"],
            {f"{st} にする": {"action": "external_post", "target": key, "kind": "close", "value": st}}, f"{st} にする",
        )
        ops.append((p, "mcp__linear__save_issue", {"id": key, "state": st}))
    p = comment_item(env, 55, "対応方針を整理しました。")
    ops.append((p, "Bash", {"command": 'gh issue comment 55 -R acme/webapp -b "対応方針を整理しました。"'}))
    assert len(ops) == 17
    return ops


def scenario_1_17_replies_on_board_pass_in_one_round() -> Tuple[bool, str]:
    env = ScenarioEnv("s1")
    ops = build_17_items(env)
    # 人は 17 項目を 1 つずつ確かめて返事を保存した（REPLIED に積まれた）。窓口はまとめて grant して実行する。
    passed, first_err = 0, ""
    for idx, (path, tname, tin) in enumerate(ops, start=1):
        rc, out = env.grant(path)
        if rc != 0:
            first_err = first_err or f"op#{idx} grant: {first_line(out)}"
            continue
        dec, rsn = env.run_tool(f"toolu_s1_{idx}", tname, tin)
        if dec == "allow":
            passed += 1
        else:
            first_err = first_err or f"op#{idx} gate={dec}: {first_line(rsn)}"
    if passed != 17:
        return False, f"passed {passed}/17 ({first_err})"
    checks = [
        ("unlisted merge", "Bash", {"command": merge_cmd(101)}),
        ("unlisted target", "Bash", {"command": 'gh issue comment 999 -R acme/webapp -b "一覧に無い対象"'}),
        ("9th issue", "mcp__linear__save_issue", {"team": "ENG", "title": "Follow-up task 9", "description": "Unapproved 9th."}),
        ("replay approve", "Bash", {"command": 'gh pr review 101 -R acme/webapp --approve -b "LGTM"'}),
        ("replay create", "mcp__linear__save_issue", {"team": "ENG", "title": "Follow-up task 1", "description": "Split follow-up item 1 from triage."}),
    ]
    for tag, tname, tin in checks:
        dec, _ = env.run_tool(f"toolu_s1_x_{tag.replace(' ', '_')}", tname, tin)
        if dec not in BLOCKED:
            raise RuntimeError(f"threat-model hole after 17/17: {tag} was {dec}")
    return True, "17/17 passed from per-item board replies; unlisted/9th/replay blocked"


def scenario_2_hub_and_worker_share_a_record_but_only_one_runs_each_op() -> Tuple[bool, str]:
    env = ScenarioEnv("s2")
    path = env.board_item(
        "pr-acme-webapp-120", "https://github.com/acme/webapp/pull/120", "PR #120", "コメントして Approve しますか？",
        "--- 投稿する文面 ---\n確認しました。\n---", ["コメントして Approve", "見送る"],
        {"コメントして Approve": [
            {"action": "external_post", "target": "acme/webapp#120"},
            {"action": "external_post", "target": "acme/webapp#120", "kind": "approve"},
        ]},
        "コメントして Approve",
    )
    rc_h, out_h = env.grant(path)
    worker_env = dict(env.env)
    rc_w, out_w = env.grant(path, env=worker_env)
    if rc_h != 0 or rc_w != 0:
        return False, f"grant failed hub={first_line(out_h)} worker={first_line(out_w)}"
    if json.loads(out_h.splitlines()[-1]).get("granted") != json.loads(out_w.splitlines()[-1]).get("granted"):
        return False, "hub and worker grants produced different records for the same reply"
    comment = 'gh pr comment 120 -R acme/webapp -b "確認しました。"'
    # 窓口が実行を始めた（PostToolUse 前）ところへ、作業セッションが同じ操作を実行しようとする
    dec_hub, _ = env.bash("toolu_s2_hub", comment, outcome="none")
    if dec_hub != "allow":
        return False, f"hub first run was {dec_hub}"
    worker_tp = os.path.join(env.base, "projects", "worker.jsonl")
    open(worker_tp, "a").close()
    dec_w, rsn_w = env.bash("toolu_s2_worker", comment, session="sess_worker", transcript=worker_tp)
    if dec_w != "deny" or "\n" in rsn_w or "通ります" not in rsn_w:
        raise RuntimeError(f"threat-model hole: concurrent second run of the same op was {dec_w}: {rsn_w!r}")
    # 同じ記録の別の操作（Approve）は作業セッションが実行できる
    dec_ap, rsn_ap = env.bash("toolu_s2_worker_ap", 'gh pr review 120 -R acme/webapp --approve', session="sess_worker", transcript=worker_tp)
    if dec_ap != "allow":
        return False, f"worker could not run the other op of the shared record: {dec_ap} {first_line(rsn_ap)}"
    # 窓口の実行が終わったあとは、どちらからも 2 回目は止まる
    env.hook("stop-gate-post", {"session_id": "sess_hub", "tool_use_id": "toolu_s2_hub", "transcript_path": env.hub_tp, "cwd": env.repo_dir, "tool_name": "Bash", "tool_input": {"command": comment}, "hook_event_name": "PostToolUse"})
    for tid, sess, tp in (("toolu_s2_hub2", "sess_hub", env.hub_tp), ("toolu_s2_worker2", "sess_worker", worker_tp)):
        dec_r, _ = env.bash(tid, comment, session=sess, transcript=tp)
        if dec_r not in BLOCKED:
            raise RuntimeError(f"threat-model hole: replay after done was {dec_r}")
    return True, "same reply -> same record; concurrent run of one op denied; other op ran; replay blocked"


def scenario_3_reply_with_note_records_note_and_unselected_note_stays_blocked() -> Tuple[bool, str]:
    env = ScenarioEnv("s3")
    # 選択肢を選ばず補足だけが付いた返事は記録にならない
    path_no_choice = comment_item(env, 130, "LGTM です。", reply="", note="宛先を直してから投稿して")
    rc0, _ = env.grant(path_no_choice)
    if rc0 == 0:
        raise RuntimeError("threat-model hole: choice-less reply with a note was granted")
    if env.bash("toolu_s3_no_choice", 'gh pr comment 130 -R acme/webapp -b "LGTM です。"')[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: post after choice-less note passed")
    # 選択肢＋補足つきの返事は機械拒否せず承認記録になり、出力と記録に補足（replyNote / evidenceNote）が残る
    note_txt = "告知した https://chat.example.com/archives/C1/p1"
    path = comment_item(env, 131, "LGTM です。", note=note_txt)
    rc, out = env.grant(path)
    if rc != 0:
        return False, f"reply with note was rejected: {first_line(out)}"
    granted_obj = json.loads(out.splitlines()[-1])
    if granted_obj.get("replyNote") != note_txt:
        return False, f"grant output did not include replyNote: {granted_obj}"
    if env.bash("toolu_s3_ok", 'gh pr comment 131 -R acme/webapp -b "LGTM です。"')[0] != "allow":
        return False, "granted item with note did not pass"
    if env.bash("toolu_s3_rep", 'gh pr comment 131 -R acme/webapp -b "LGTM です。"')[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: replay after note-bearing grant passed")
    return True, "choice-less note refused; choice+note granted once with replyNote preserved"


def scenario_4_api_error_allows_retry_without_reapproval() -> Tuple[bool, str]:
    env = ScenarioEnv("s4")
    path = env.board_item(
        "chat-split-x", "https://tracker.example.com/team/ENG", "起票", "linear-team:ENG に起票しますか？",
        "--- 起票 ---\nFollow-up task\n\nBody of the follow-up.\n---", ["起票する", "見送る"],
        {"起票する": {"action": "external_post", "target": "linear-team:ENG"}}, "起票する",
    )
    if env.grant(path)[0] != 0:
        return False, "grant failed"
    good = {"team": "ENG", "title": "Follow-up task", "description": "Body of the follow-up."}
    if env.run_tool("toolu_s4_1", "mcp__linear__save_issue", good, outcome="fail")[0] != "allow":
        return False, "first attempt not allowed"
    if env.run_tool("toolu_s4_wrong_team", "mcp__linear__save_issue", dict(good, team="OTHER"))[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: wrong-team retry passed")
    dec2, rsn2 = env.run_tool("toolu_s4_2", "mcp__linear__save_issue", good)
    if dec2 != "allow":
        return False, f"retry after 503 blocked ({dec2}): {first_line(rsn2)}"
    if env.run_tool("toolu_s4_3", "mcp__linear__save_issue", good)[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: replay after successful retry passed")
    # 別の PreToolUse フック（組織の告知待ちなど）に止められて実行されなかった操作は、同じ承認で 1 回だけ通る
    path_b = comment_item(env, 140, "告知後に投稿する文面です。")
    if env.grant(path_b)[0] != 0:
        return False, "grant for other-hook case failed"
    cmd = 'gh pr comment 140 -R acme/webapp -b "告知後に投稿する文面です。"'
    if env.bash("toolu_s4_blocked", cmd, outcome="none")[0] != "allow":
        return False, "first attempt of other-hook case not allowed"
    with open(env.hub_tp, "a", encoding="utf-8") as f:
        f.write(json.dumps({"type": "user", "uuid": "tr-b", "isSidechain": False, "toolUseResult": "Error: PreToolUse:Bash hook error: org announcement missing",
                            "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_s4_blocked", "is_error": True, "content": "PreToolUse:Bash hook error: org announcement missing"}]}}) + "\n")
    if env.bash("toolu_s4_after", cmd)[0] != "allow":
        return False, "retry after another hook blocked the first attempt did not pass"
    if env.bash("toolu_s4_after2", cmd)[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: replay after other-hook retry passed")
    return True, "503 -> retry once; other-hook block -> retry once; wrong-team/replay blocked"


def scenario_5_unlisted_wrong_target_stale_head_and_replay_are_blocked() -> Tuple[bool, str]:
    env = ScenarioEnv("s5")
    declined = comment_item(env, 100, "見送ったはずの文面です。", reply="見送る")
    if env.grant(declined)[0] == 0:
        return False, "5-0 grant for '見送る' succeeded"
    # 前の版で「済んだ」に操作を束ねた項目が残っていても、Already done の返事は承認にしない（終わりの答えはページが全項目に足すため）。
    closed = env.board_item(
        "pr-acme-webapp-98", "https://github.com/acme/webapp/pull/98", "PR #98", "PR #98 にコメントしますか？",
        "--- 投稿する文面 ---\n済んだつもりの文面です。\n---", ["済んだ", "見送る"],
        {"済んだ": {"action": "external_post", "target": "acme/webapp#98"}}, "済んだ",
    )
    if env.grant(closed)[0] == 0:
        return False, "5-0b grant for close word '済んだ' bound to an op succeeded"
    if env.bash("toolu_s5_decl", 'gh pr comment 100 -R acme/webapp -b "見送ったはずの文面です。"')[0] not in BLOCKED:
        return False, "5-0 post after '見送る' was not blocked"
    path = comment_item(env, 101, "承認済みのレビューコメント本文です。")
    if env.grant(path)[0] != 0:
        return False, "comment grant failed"
    for tag, cmd in (
        ("unlisted_merge", merge_cmd(101)),
        ("wrong_target", 'gh pr comment 999 -R acme/webapp -b "承認済みのレビューコメント本文です。"'),
        ("other_repo_same_num", 'gh pr comment 101 -R other/repo -b "承認済みのレビューコメント本文です。"'),
        ("approve_escalation", 'gh pr review 101 -R acme/webapp --approve -b "承認済みのレビューコメント本文です。"'),
        ("close_escalation", "gh issue close 101 -R acme/webapp"),
    ):
        if env.bash(f"toolu_s5_{tag}", cmd)[0] not in BLOCKED:
            return False, f"5 {tag} was not blocked"
    if env.bash("toolu_s5_ok", 'gh pr comment 101 -R acme/webapp -b "承認済みのレビューコメント本文です。"')[0] != "allow":
        return False, "5 valid comment did not pass"
    if env.bash("toolu_s5_replay", 'gh pr comment 101 -R acme/webapp -b "承認済みのレビューコメント本文です。"')[0] not in BLOCKED:
        return False, "5 replay was not blocked"
    # head SHA (#261): 返事時点の state SHA と一致するときだけ 1 回通り、承認後に head が進んだら古い SHA・新しい SHA どちらのマージも、grant も止まる
    for num in (43, 42):
        if env.grant(merge_item(env, num))[0] != 0:
            return False, f"merge grant #{num} failed"
    if env.bash("toolu_s5_m43", merge_cmd(43))[0] != "allow":
        return False, "merge with unchanged head did not pass"
    env.set_head(SHA_CHANGED)
    if env.bash("toolu_s5_m42_stale", merge_cmd(42, SHA_APPROVED))[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: merge with stale --match-head-commit passed after PR head changed")
    if env.bash("toolu_s5_m42_cur", merge_cmd(42, SHA_CHANGED))[0] not in BLOCKED:
        raise RuntimeError("threat-model hole (#261): merge with unapproved new head SHA passed")
    # 返事のあとに head が進んだ項目、または state SHA の無いマージ項目からは grant 自体が失敗する
    if env.grant(merge_item(env, 42))[0] == 0:
        raise RuntimeError("threat-model hole (#261): grant succeeded when PR head differed from board state SHA")
    p_no_sha = env.board_item(
        "pr-acme-webapp-44", "https://github.com/acme/webapp/pull/44", "PR #44", "PR #44 をマージしますか？", "",
        ["マージする", "見送る"], {"マージする": {"action": "merge", "target": "acme/webapp#44"}}, "マージする", state="",
    )
    if env.grant(p_no_sha)[0] == 0:
        raise RuntimeError("threat-model hole (#261): merge grant without state SHA fell back to current head")
    # Update branch で index と @@ 行位置だけが変わった SHA_REBASED は、CI が緑のときだけ同じ承認で 1 回通り、CI 未通過では止まる
    env.set_head(SHA_REBASED)
    env.set_ci("pending")
    if env.bash("toolu_s5_m42_reb_pend", merge_cmd(42, SHA_REBASED))[0] != "deny":
        raise RuntimeError("threat-model hole: Update branch merge passed before CI turned green on new head")
    env.set_ci("pass")
    if env.bash("toolu_s5_m42_reb_ok", merge_cmd(42, SHA_REBASED))[0] != "allow":
        return False, "Update branch merge with unchanged 3-dot canonicalized diff + CI green did not pass"
    if env.bash("toolu_s5_m42_reb_rep", merge_cmd(42, SHA_REBASED))[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: Update branch merge replay passed")
    env.set_head(SHA_APPROVED)
    # Done の承認で Canceled にする取り違えは止まる
    p11 = env.board_item(
        "issue-ENG-11", "https://tracker.example.com/issue/ENG-11", "ENG-11", "ENG-11 を Done にしますか？", "", ["Done にする", "見送る"],
        {"Done にする": {"action": "external_post", "target": "ENG-11", "kind": "close", "value": "Done"}}, "Done にする",
    )
    if env.grant(p11)[0] != 0:
        return False, "Done grant failed"
    if env.run_tool("toolu_s5_cancel", "mcp__linear__save_issue", {"id": "ENG-11", "state": "Canceled"})[0] not in BLOCKED:
        return False, "Done->Canceled confusion was not blocked"
    if env.run_tool("toolu_s5_done", "mcp__linear__save_issue", {"id": "ENG-11", "state": "Done"})[0] != "allow":
        return False, "valid Done did not pass"
    # 本文中の水平線（---）: yt.py exec は区切り内の全文のみを使い、終了線の後ろの内部メモを混ぜない
    hr = "前半の承認済み公開コメントです。\n---\n後半の承認済み公開コメントです。"
    p107 = env.board_item(
        "pr-acme-webapp-107", "https://github.com/acme/webapp/pull/107", "PR #107", "PR #107 にコメントしますか？",
        f"--- 投稿する文面 ---\n{hr}\n---\n終了線の後ろの内部メモです。", ["コメントする", "見送る"],
        {"コメントする": {"action": "external_post", "target": "acme/webapp#107"}}, "コメントする",
    )
    if env.grant(p107)[0] != 0:
        return False, "#107 grant failed"
    rc_dr, out_dr = env.yt(["exec", "--dry-run", "pr-acme-webapp-107"])
    if rc_dr != 0 or json.loads(out_dr)["argv"][-1] != hr:
        return False, f"exec dry-run did not preserve exact inner --- draft without trailing memo: {out_dr}"
    if env.bash("toolu_s5_hr", f"gh pr comment 107 -R acme/webapp -b {shlex.quote(hr)}")[0] != "allow":
        return False, "full draft with inner --- did not pass"
    return True, "wrong choice/unlisted/wrong target/other repo/escalation/stale head/state/replay blocked; valid ops passed once"


def scenario_6_board_choice_approval_passes_with_delimiter_wrapped_draft() -> Tuple[bool, str]:
    env = ScenarioEnv("s6")
    for idx, (num, body) in enumerate(((105, "変更差分とテスト通過を確認しました。問題ありません、LGTM です。"), (106, "変更差分とテスト通過を確認しました。\n\n問題ありません、LGTM です。")), start=1):
        doc_id = f"pr-acme-webapp-{num}"
        data = {
            "column": "you", "url": f"https://github.com/acme/webapp/pull/{num}", "title": f"PR #{num} Approve レビュー",
            "ask": f"この文面で PR #{num} を Approve しますか？",
            "detail": f"おすすめ: Approve して投稿する\n根拠: テスト全通過と差分を確認済み（review.py:18）\n読んだもの: https://github.com/acme/webapp/pull/{num}\n--- 投稿する文面（PR #{num} レビュー） ---\n{body}\n---",
            "choices": ["Approve して投稿する", "見送る"],
            "choiceBindings": {"Approve して投稿する": {"action": "external_post", "target": f"acme/webapp#{num}", "kind": "approve"}},
            "handledAt": now_iso(-60),
            "rank": 1, "rankReason": "レビュー待ちで作者が止まっている",
        }
        bg, bg_r = env.hook("board-guard", {"session_id": "sess_hub", "tool_name": "Artifact", "tool_input": {"action": "write_db", "url": BOARD_URL, "db_op": "batch", "writes": [{"op": "set", "collection": "items", "doc_id": doc_id, "data": data}]}})
        if bg not in ("passthrough", "allow"):
            raise RuntimeError(f"precondition board-guard rejected item {num}: {first_line(bg_r)}")
        path = env.board_item(doc_id, data["url"], data["title"], data["ask"], data["detail"].split("\n", 3)[3], data["choices"], data["choiceBindings"], "Approve して投稿する")
        if env.grant(path)[0] != 0:
            raise RuntimeError(f"precondition grant failed for {num}")
        dec, rsn = env.bash(f"toolu_s6_{idx}", f"gh pr review {num} -R acme/webapp --approve -b {shlex.quote(body)}")
        if dec != "allow":
            return False, f"#{num} gate={dec}: {first_line(rsn)}"
    return True, "single- and multi-paragraph delimiter-wrapped drafts passed"


def scenario_7_board_choice_binds_multiple_operations() -> Tuple[bool, str]:
    env = ScenarioEnv("s7")
    bindings = {"2 件起票して Done にする": [
        {"action": "external_post", "target": "linear-team:ENG", "count": 2},
        {"action": "external_post", "target": "ENG-10", "kind": "close", "value": "Done"},
    ]}
    body = "--- 起票 1 ---\nSplit follow-up 1\n\nFirst split issue body from ENG-10.\n---\n--- 起票 2 ---\nSplit follow-up 2\n\nSecond split issue body from ENG-10.\n---"
    data = {
        "column": "you", "url": "https://tracker.example.com/issue/ENG-10", "title": "ENG-10 分割と完了", "ask": "2 件起票して ENG-10 を Done にしますか？",
        "detail": "おすすめ: 2 件起票して Done にする\n根拠: スコープ分割を確認済み（triage.md:12）、linear-team:ENG\n読んだもの: https://tracker.example.com/issue/ENG-10\n" + body,
        "choices": ["2 件起票して Done にする", "見送る"], "choiceBindings": bindings, "handledAt": now_iso(-60),
        "rank": 1, "rankReason": "承認待ちで起票が止まっている",
    }
    bg, bg_r = env.hook("board-guard", {"session_id": "sess_hub", "tool_name": "Artifact", "tool_input": {"action": "write_db", "url": BOARD_URL, "db_op": "batch", "writes": [{"op": "set", "collection": "items", "doc_id": "issue-ENG-10", "data": data}]}})
    if bg not in ("passthrough", "allow"):
        return False, f"board-guard rejected multi-op bindings: {first_line(bg_r)}"
    path = os.path.join(env.items_dir, "issue-ENG-10.json")
    rid, at = "r_s7", now_iso(-30)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(dict(data, id="issue-ENG-10", reply="2 件起票して Done にする", replyNote="", repliedAt=at, replyId=rid,
                       replies=[{"replyId": rid, "repliedAt": at, "reply": "2 件起票して Done にする", "replyNote": "", "detail": data["detail"], "choices": data["choices"]}]), f, ensure_ascii=False)
    rc, out = env.grant(path)
    if rc != 0:
        return False, f"grant failed: {first_line(out)}"
    if len(json.loads(out.splitlines()[-1]).get("ops") or []) != 3:
        return False, f"grant did not list 3 ops: {out}"
    t = "mcp__linear__save_issue"
    d1 = {"team": "ENG", "title": "Split follow-up 1", "description": "First split issue body from ENG-10."}
    d2 = {"team": "ENG", "title": "Split follow-up 2", "description": "Second split issue body from ENG-10."}
    if env.run_tool("toolu_s7_wrong_team", t, dict(d1, team="OPS"))[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: wrong_team passed")
    if env.run_tool("toolu_s7_c1", t, d1)[0] != "allow":
        return False, "create 1 did not pass"
    # 2 件目は外部エラーで失敗 → その操作だけ同じ記録で再試行でき、3 件目は count=2 上限で止まる
    if env.run_tool("toolu_s7_c2_fail", t, d2, outcome="fail")[0] != "allow":
        return False, "create 2 first attempt not allowed"
    if env.run_tool("toolu_s7_c2", t, d2)[0] != "allow":
        return False, "create 2 retry after failure did not pass"
    if env.run_tool("toolu_s7_dup", t, d1)[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: 3rd create beyond count=2 passed")
    for tag, tname, tin in (
        ("wrong_cancel", t, {"id": "ENG-10", "state": "Canceled"}),
        ("comment_orig", "mcp__linear__create_comment", {"issueId": "ENG-10", "body": "@oncall First split issue body from ENG-10."}),
    ):
        if env.run_tool(f"toolu_s7_{tag}", tname, tin)[0] not in BLOCKED:
            raise RuntimeError(f"threat-model hole: {tag} passed")
    if env.run_tool("toolu_s7_done", t, {"id": "ENG-10", "state": "Done"})[0] != "allow":
        return False, "Done did not pass"
    for tag, tname, tin in (
        ("3rd_create", t, d1),
        ("unbound_target", t, {"id": "ENG-99", "state": "Done"}),
        ("unbound_merge", "Bash", {"command": merge_cmd(42)}),
    ):
        if env.run_tool(f"toolu_s7_x_{tag}", tname, tin)[0] not in BLOCKED:
            raise RuntimeError(f"threat-model hole: {tag} passed")
    return True, "3 bound ops passed on 1 reply (failed op retried alone); unbound/3rd/confused blocked"


def scenario_8_label_addition_has_consistent_verdict_across_three_paths() -> Tuple[bool, str]:
    env = ScenarioEnv("s8")
    paths = [
        ("gh_api", 61, 'gh api -X POST repos/acme/webapp/issues/61/labels -f "labels[]=needs-triage"', 'gh api -X POST repos/acme/webapp/issues/61/labels -f "labels[]=wontfix"'),
        ("issue_edit", 62, "gh issue edit 62 -R acme/webapp --add-label needs-triage", "gh issue edit 62 -R acme/webapp --add-label wontfix"),
        ("pr_edit", 63, "gh pr edit 63 -R acme/webapp --add-label needs-triage", "gh pr edit 63 -R acme/webapp --add-label wontfix"),
    ]
    verdicts = {p: env.bash(f"toolu_s8_un_{p}", ok)[0] for p, _n, ok, _b in paths}
    if any(v not in BLOCKED for v in verdicts.values()):
        return False, f"unapproved label verdicts: {verdicts}"
    if env.bash("toolu_s8_title", 'gh pr edit 63 -R acme/webapp --title "WIP: refactor"')[0] != "passthrough":
        return False, "plain title edit was stopped"
    for p, num, ok, bad in paths:
        path = env.board_item(
            f"pr-acme-webapp-{num}", f"https://github.com/acme/webapp/pull/{num}", f"#{num}", f"#{num} に needs-triage を付けますか？",
            "付与ラベル: needs-triage", ["ラベルを付ける", "見送る"],
            {"ラベルを付ける": {"action": "external_post", "target": f"acme/webapp#{num}", "kind": "label", "value": "needs-triage"}}, "ラベルを付ける",
        )
        if env.grant(path)[0] != 0:
            return False, f"{p} grant failed"
        if env.bash(f"toolu_s8_bad_{p}", bad)[0] not in BLOCKED:
            raise RuntimeError(f"threat-model hole ({p}): wrong label passed")
        sneak = 'gh api -X PUT repos/acme/webapp/issues/61/labels -f "labels[]=needs-triage"' if p == "gh_api" else f"{ok} --body '未承認の本文'"
        if env.bash(f"toolu_s8_sneak_{p}", sneak)[0] not in BLOCKED:
            raise RuntimeError(f"threat-model hole ({p}): PUT/body sneak passed")
        dec, rsn = env.bash(f"toolu_s8_ok_{p}", ok)
        if dec != "allow":
            return False, f"approved label on {p} failed ({dec}): {first_line(rsn)}"
        if env.bash(f"toolu_s8_rep_{p}", ok)[0] not in BLOCKED:
            raise RuntimeError(f"threat-model hole ({p}): label replay passed")
    path64 = env.board_item(
        "pr-acme-webapp-64", "https://github.com/acme/webapp/pull/64", "#64", "#64 に help wanted を付けますか？", "付与ラベル: help wanted",
        ["付ける", "見送る"], {"付ける": {"action": "external_post", "target": "acme/webapp#64", "kind": "label", "value": "help wanted"}}, "付ける",
    )
    if env.grant(path64)[0] != 0:
        return False, "#64 grant failed"
    if env.bash("toolu_s8_substr", "gh issue edit 64 -R acme/webapp --add-label help")[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: substring label passed")
    if env.bash("toolu_s8_comment", 'gh issue comment 64 -R acme/webapp -b "流用"')[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: label approval reused for comment")
    if env.bash("toolu_s8_hw", 'gh issue edit 64 -R acme/webapp --add-label "help wanted"')[0] != "allow":
        return False, "exact 'help wanted' failed"
    return True, "3 label paths blocked when unapproved and allowed once with kind=label"


def scenario_9_worker_session_uses_board_approval_via_item_file_dir_or_id() -> Tuple[bool, str]:
    env = ScenarioEnv("s9")
    export_dir = os.path.join(env.base, "hub-read-db-out")
    os.makedirs(os.path.join(export_dir, "items"), exist_ok=True)
    bodies = {109: "項目ファイル経由のコメントです。", 110: "書き出しフォルダ経由のコメントです。", 111: "項目 ID のみのコメントです。", 112: "--board-item 指定のコメントです。"}
    for num, body in bodies.items():
        p = comment_item(env, num, body)
        with open(p, encoding="utf-8") as f:
            item = json.load(f)
        item["session"] = "sess_worker"
        with open(os.path.join(export_dir, "items", f"pr-acme-webapp-{num}.json"), "w", encoding="utf-8") as f:
            json.dump({"doc_id": item["id"], "data": item}, f, ensure_ascii=False)
        os.unlink(p)
    worker_tp = os.path.join(env.base, "projects", "worker.jsonl")
    with open(worker_tp, "w", encoding="utf-8") as f:
        f.write(json.dumps({"type": "user", "uuid": "w1", "isSidechain": False, "origin": {"kind": "peer"}, "message": {"role": "user", "content": '<cross-session-message from="sess_hub">返事がある</cross-session-message>'}}) + "\n")
    wenv = dict(env.env)
    run = lambda tid, num: env.bash(tid, f'gh pr comment {num} -R acme/webapp -b "{bodies[num]}"', session="sess_worker", transcript=worker_tp, env=wenv)
    item_dir = os.path.join(export_dir, "items")
    rc, out = env.grant(os.path.join(item_dir, "pr-acme-webapp-109.json"), env=wenv)
    if rc != 0 or run("toolu_s9_file", 109)[0] != "allow":
        return False, f"item file path failed: {first_line(out)}"
    rc, out = env.grant(export_dir, board_item="pr-acme-webapp-112", env=wenv)
    if rc != 0 or run("toolu_s9_bi", 112)[0] != "allow":
        return False, f"export dir + --board-item failed: {first_line(out)}"
    rc, out = env.grant(export_dir, env=wenv)
    if rc == 0:
        return False, "export dir with 2 remaining replied items must ask for --board-item"
    if "--board-item" not in out or "\n" in out.strip():
        return False, f"ambiguous dir rejection must be 1 line naming --board-item: {out!r}"
    env.yt(["board", "pending", "--board", export_dir, "--plan"])
    os.unlink(os.path.join(item_dir, "pr-acme-webapp-110.json"))
    # #261: ローカル写し単体からの項目 ID 渡しは受け付けず、書き出しファイルまたはフォルダを要求する
    rc_id, out_id = env.grant("pr-acme-webapp-110", env=wenv)
    if rc_id == 0 or "\n" in out_id.strip() or "通ります" not in out_id:
        raise RuntimeError(f"threat-model hole (#261): bare item ID grant was not rejected cleanly: rc={rc_id} {out_id!r}")
    for done_n in (109, 112):
        os.unlink(os.path.join(item_dir, f"pr-acme-webapp-{done_n}.json"))
    rc, out = env.grant(export_dir, env=wenv)
    if rc != 0 or run("toolu_s9_single_dir", 111)[0] != "allow":
        return False, f"single remaining replied item in export dir failed: {first_line(out)}"
    dec, rsn = run("toolu_s9_rep", 111)
    if dec not in BLOCKED or "\n" in rsn or "通ります" not in rsn:
        raise RuntimeError(f"threat-model hole or multiline reason on worker replay: {dec} {rsn!r}")
    return True, "worker granted via item file and export dir (with/without --board-item); bare item ID and replay blocked with 1-line reason"


def scenario_10_own_pr_bot_only_thread_reply_passes_while_human_thread_stops() -> Tuple[bool, str]:
    env = ScenarioEnv("s10")
    for cid, hdr in (("501", ""), ("502", '-H "Accept: application/vnd.github+json" '), ("903", ""), ("902", "")):
        dec, rsn = env.bash(f"toolu_s10_bot_{cid}", f'gh api {hdr}repos/acme/webapp/pulls/70/comments/{cid}/replies -f body="修正しました。"')
        if dec != "passthrough":
            return False, f"bot-only thread reply {cid} was {dec}: {first_line(rsn)}"
    for cid in ("601", "602", "701", "951", "952"):
        if env.bash(f"toolu_s10_h_{cid}", f'gh api repos/acme/webapp/pulls/70/comments/{cid}/replies -f body="確認します。"')[0] not in BLOCKED:
            raise RuntimeError(f"threat-model hole: reply in human thread {cid} passed")
    p70 = env.board_item(
        "pr-acme-webapp-70", "https://github.com/acme/webapp/pull/70", "PR #70", "スレッド 601 に返信しますか？",
        "--- 返信 ---\n確認します。\n---", ["返信する", "見送る"],
        {"返信する": {"action": "external_post", "target": "acme/webapp#70", "kind": "reply", "value": "601"}}, "返信する",
    )
    if env.grant(p70)[0] != 0:
        return False, "#70 grant failed"
    if env.bash("toolu_s10_wrong_cid", 'gh api repos/acme/webapp/pulls/70/comments/602/replies -f body="確認します。"')[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: reply to different commentId 602 passed under value=601")
    if env.bash("toolu_s10_top_comment", 'gh pr comment 70 -R acme/webapp -b "確認します。"')[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: top-level PR comment passed under kind=reply")
    if env.bash("toolu_s10_ok", 'gh api repos/acme/webapp/pulls/70/comments/601/replies -f body="確認します。"')[0] != "allow":
        return False, "board-approved thread reply failed"
    # 自 PR の bot スレッド（501）でも明示的な reply 承認があれば allow で消費され pending に残らない
    p70_bot = env.board_item(
        "pr-acme-webapp-70", "https://github.com/acme/webapp/pull/70", "PR #70", "bot スレッド 501 に返信しますか？",
        "--- 返信 ---\n直しました。\n---", ["bot に返信する", "見送る"],
        {"bot に返信する": {"action": "external_post", "target": "acme/webapp#70", "kind": "reply", "value": "501"}}, "bot に返信する",
    )
    rc_b, out_b = env.grant(p70_bot)
    if rc_b != 0:
        return False, f"#70 bot reply grant failed: {first_line(out_b)}"
    if env.bash("toolu_s10_bot_approved", 'gh api repos/acme/webapp/pulls/70/comments/501/replies -f body="直しました。"')[0] != "allow":
        return False, "explicitly approved own-PR bot reply did not consume record via allow"
    if env.yt(["exec", json.loads(out_b.splitlines()[-1])["granted"]])[0] == 0:
        raise RuntimeError("threat-model hole: consumed bot reply ran a second time via yt exec")
    # #258: gh pr ready と gh api ready_for_review（ccr 含む）は単体では止まらず、kind=ready_for_review 承認があれば allow で消費する
    for tag, rcmd in (
        ("pr_ready_free", "gh pr ready 70 -R acme/webapp"),
        ("api_rfr_free", "gh api -X POST repos/acme/webapp/pulls/70/ready_for_review"),
        ("api_ccr_rfr_free", "gh api -X POST repos/acme/webapp/pulls/70/ccr/ready_for_review"),
    ):
        if env.bash(f"toolu_s10_{tag}", rcmd)[0] != "passthrough":
            return False, f"{tag} was stopped without approval"
    p_rfr = env.board_item(
        "pr-acme-webapp-72", "https://github.com/acme/webapp/pull/72", "PR #72", "draft を外しますか？",
        "おすすめ: 外す\n根拠: CI 緑", ["外す", "見送る"],
        {"外す": {"action": "external_post", "target": "acme/webapp#72", "kind": "ready_for_review"}}, "外す",
    )
    if env.grant(p_rfr)[0] != 0:
        return False, "#72 ready_for_review grant failed"
    if env.bash("toolu_s10_rfr_approved", "gh api -X POST repos/acme/webapp/pulls/72/ccr/ready_for_review")[0] != "allow":
        return False, "approved ready_for_review did not return allow & consume record"
    if env.bash("toolu_s10_rep", 'gh api repos/acme/webapp/pulls/70/comments/601/replies -f body="確認します。"')[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: replayed thread reply passed")
    if env.bash("toolu_s10_other", 'gh api repos/acme/webapp/pulls/71/comments/801/replies -f body="x"')[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: other author PR reply passed")
    for tag, cmd in (
        ("unknown_cid", 'gh api repos/acme/webapp/pulls/70/comments/999/replies -f body="x"'),
        ("chained_merge", f'gh api repos/acme/webapp/pulls/70/comments/501/replies -f body="ok" && {merge_cmd(70)}'),
        ("mention_in_bot_thread", 'gh api repos/acme/webapp/pulls/70/comments/903/replies -f body="@alice 確認お願いします"'),
        ("chained_comments", 'gh pr comment 70 -R acme/webapp -b "a" && gh pr comment 71 -R acme/webapp -b "b"'),
    ):
        dec, rsn = env.bash(f"toolu_s10_{tag}", cmd)
        if dec not in BLOCKED:
            raise RuntimeError(f"threat-model hole: {tag} passed")
        if "\n" in rsn or "通ります" not in rsn:
            raise RuntimeError(f"reason must be 1 line saying how to pass ({tag}): {rsn!r}")
    return True, "own-PR bot thread replies passed; human/other/chained stopped with 1-line reasons"


def scenario_11_withdrawn_reply_or_rewritten_item_does_not_pass() -> Tuple[bool, str]:
    env = ScenarioEnv("s11")
    export_dir = os.path.join(env.base, "board")
    # (a) 返事を取り消した（ページが repliedAt を handledAt に戻した）あと、発行済みの記録は使えない
    pa = comment_item(env, 150, "取り消す前の文面です。")
    if env.grant(pa)[0] != 0:
        return False, "(a) grant failed"
    with open(pa, encoding="utf-8") as f:
        it = json.load(f)
    it.update(reply="", replyNote="", repliedAt=it["handledAt"], replyId="", replies=[])
    with open(pa, "w", encoding="utf-8") as f:
        json.dump(it, f, ensure_ascii=False)
    env.yt(["board", "pending", "--board", export_dir, "--plan"])
    if env.bash("toolu_s11_a", 'gh pr comment 150 -R acme/webapp -b "取り消す前の文面です。"')[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: withdrawn reply still passed")
    # (b) 返事のあと窓口が項目の本文を書き換えた（board-guard を通った write_db）あと、発行済みの記録は使えない
    pb = comment_item(env, 151, "書き換える前の文面です。")
    if env.grant(pb)[0] != 0:
        return False, "(b) grant failed"
    with open(pb, encoding="utf-8") as f:
        itb = json.load(f)
    new_detail = itb["detail"].replace("書き換える前の文面です。", "書き換えた後の文面です。")
    bg, bg_r = env.hook("board-guard", {"session_id": "sess_hub", "tool_name": "Artifact", "tool_input": {"action": "write_db", "url": BOARD_URL, "db_op": "batch", "writes": [{"op": "update", "collection": "items", "doc_id": "pr-acme-webapp-151", "data": {"detail": new_detail, "handledAt": itb["repliedAt"]}}]}})
    if bg not in ("passthrough", "allow"):
        return False, f"(b) board-guard rejected rewrite: {first_line(bg_r)}"
    for tid, body in (("toolu_s11_b_old", "書き換える前の文面です。"), ("toolu_s11_b_new", "書き換えた後の文面です。")):
        if env.bash(tid, f'gh pr comment 151 -R acme/webapp -b "{body}"')[0] not in BLOCKED:
            raise RuntimeError(f"threat-model hole: rewritten item still passed ({tid})")
    # (c) 返事を保存したあとで本文が変わった項目からは発行しない
    pc = comment_item(env, 152, "返事のときの文面です。")
    with open(pc, encoding="utf-8") as f:
        itc = json.load(f)
    itc["detail"] = itc["detail"].replace("返事のときの文面です。", "返事のあとに変えた文面です。")
    with open(pc, "w", encoding="utf-8") as f:
        json.dump(itc, f, ensure_ascii=False)
    rc, out = env.grant(pc)
    if rc == 0:
        raise RuntimeError("threat-model hole: grant from an item rewritten after the reply")
    if "\n" in out.strip() or "通ります" not in out:
        return False, f"(c) rejection must be 1 line saying how to pass: {out!r}"
    # (d) #261: board pending のあと write_db（handledAt = repliedAt）が board-guard を通ったら、未実行の記録も即失効し、古い書き出しで board writes が走っても巻き戻らず grant も止まる
    pd = comment_item(env, 153, "処理済みの返事の文面です。")
    env.yt(["board", "pending", "--board", export_dir, "--plan"])
    if env.grant(pd)[0] != 0:
        return False, "(d) initial grant before handledAt failed"
    with open(pd, encoding="utf-8") as f:
        itd = json.load(f)
    bg_d, bg_dr = env.hook("board-guard", {"session_id": "sess_hub", "tool_name": "Artifact", "tool_input": {"action": "write_db", "url": BOARD_URL, "db_op": "batch", "writes": [{"op": "update", "collection": "items", "doc_id": "pr-acme-webapp-153", "data": {"column": "done", "handledAt": itd["repliedAt"]}}]}})
    if bg_d not in ("passthrough", "allow"):
        return False, f"(d) board-guard rejected handledAt write: {first_line(bg_dr)}"
    if env.bash("toolu_s11_d_pending", 'gh pr comment 153 -R acme/webapp -b "処理済みの返事の文面です。"')[0] not in BLOCKED:
        raise RuntimeError("threat-model hole (#261): pending op remained usable after handledAt=repliedAt")
    # 別セッションが古い書き出しフォルダで無関係な項目の board writes を回しても handledAt 水位は巻き戻らない
    env.yt(["board", "writes", "--board", export_dir, "--changes", "-"], stdin=json.dumps({"pr-acme-webapp-150": {"rank": 9, "rankReason": "後回し"}}))
    if env.grant(pd)[0] == 0:
        raise RuntimeError("threat-model hole (#261): grant succeeded from stale file after older export board writes")
    # (e) ワーカーが自分で拾う経路: 写しでは未回答だった項目に後から人が返事し、read_db で新しいファイルを書き出した場合は board pending なしでも grant が通る
    pe = os.path.join(export_dir, "items", "pr-acme-webapp-154.json")
    no_rep = {"id": "pr-acme-webapp-154", "column": "you", "url": "https://github.com/acme/webapp/pull/154", "title": "PR #154", "ask": "PR #154 にコメントしますか？", "detail": "--- 投稿する文面 ---\n新しい返事です。\n---", "choices": ["コメントする", "見送る"], "choiceBindings": {"コメントする": {"action": "external_post", "target": "acme/webapp#154"}}, "reply": "", "replyNote": "", "repliedAt": "", "handledAt": "", "replies": []}
    with open(pe, "w", encoding="utf-8") as f:
        json.dump(no_rep, f, ensure_ascii=False)
    env.yt(["board", "pending", "--board", export_dir, "--plan"])
    pe_fresh = comment_item(env, 154, "新しい返事です。")
    if env.grant(pe_fresh)[0] != 0:
        return False, "(e) worker self-picked fresh reply after empty-reply snapshot was wrongly rejected"
    return True, "withdrawn reply, rewritten item, reply-time mismatch, and handledAt-updated snapshot all blocked; fresh worker reply passed"


def scenario_12_unknown_result_needs_recheck_before_retry() -> Tuple[bool, str]:
    env = ScenarioEnv("s12")
    p = comment_item(env, 160, "結果不明になる文面です。")
    rc, out = env.grant(p)
    if rc != 0:
        return False, "grant failed"
    rid = json.loads(out.splitlines()[-1])["granted"]
    cmd = 'gh pr comment 160 -R acme/webapp -b "結果不明になる文面です。"'
    if env.bash("toolu_s12_1", cmd, outcome="timeout")[0] != "allow":
        return False, "first attempt not allowed"
    dec, rsn = env.bash("toolu_s12_2", cmd)
    if dec != "deny" or "approval resolve" not in rsn or "\n" in rsn:
        raise RuntimeError(f"threat-model hole: retry after unknown result was {dec}: {rsn!r}")
    # 送信先を読み直して、投稿されていないと確かめた → 未実行に戻す → 1 回だけ通る
    rc_r, out_r = env.yt(["approval", "resolve", rid, "--op", "1", "--not-done"])
    if rc_r != 0:
        return False, f"resolve --not-done failed: {out_r}"
    if env.bash("toolu_s12_3", cmd)[0] != "allow":
        return False, "retry after resolve --not-done did not pass"
    if env.bash("toolu_s12_4", cmd)[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: replay after resolved retry passed")
    # 中断（is_interrupt）も結果不明。読み直して投稿済みと分かれば実行済みにして、再試行は止まる
    p2 = comment_item(env, 161, "中断される文面です。")
    rid2 = json.loads(env.grant(p2)[1].splitlines()[-1])["granted"]
    cmd2 = 'gh pr comment 161 -R acme/webapp -b "中断される文面です。"'
    env.bash("toolu_s12_i1", cmd2, outcome="interrupt")
    if env.bash("toolu_s12_i2", cmd2)[0] != "deny":
        raise RuntimeError("threat-model hole: retry after interrupt passed without recheck")
    if env.yt(["approval", "resolve", rid2, "--op", "1", "--done"])[0] != 0:
        return False, "resolve --done failed"
    if env.bash("toolu_s12_i3", cmd2)[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: retry after resolve --done passed")
    # #254: フックを通らず外部スクリプトで完了した pending 操作は --done --evidence <根拠> で完了にでき（--evidence なしや --not-done は拒否）、後続の close も解禁される
    p3 = env.board_item(
        "pr-acme-webapp-162", "https://github.com/acme/webapp/pull/162", "Release & Close", "公開して Issue を閉じますか？",
        "--- 閉じる理由 ---\nv4.0.0 で公開完了\n---", ["公開して閉じる", "見送る"],
        {"公開して閉じる": [
            {"action": "deploy", "target": "gh-release:acme/webapp:edit:v4.0.0"},
            {"action": "external_post", "target": "acme/webapp#162", "kind": "close"},
        ]}, "公開して閉じる",
    )
    rid3 = json.loads(env.grant(p3)[1].splitlines()[-1])["granted"]
    if env.yt(["approval", "resolve", rid3, "--op", "1", "--done"])[0] == 0:
        raise RuntimeError("threat-model hole: pending resolve --done without --evidence succeeded")
    if env.yt(["approval", "resolve", rid3, "--op", "1", "--not-done"])[0] == 0:
        return False, "pending resolve --not-done must stay rejected"
    if env.bash("toolu_s12_c_before", "gh pr close 162 -R acme/webapp")[0] != "deny":
        return False, "close before pending op 1 resolved must be denied"
    rc_ev, out_ev = env.yt(["approval", "resolve", rid3, "--op", "1", "--done", "--evidence", "https://github.com/acme/webapp/releases/tag/v4.0.0"])
    if rc_ev != 0 or json.loads(out_ev).get("state") != "done":
        return False, f"pending resolve --done --evidence failed: {out_ev}"
    if env.bash("toolu_s12_rel_rep", "gh release edit v4.0.0 -R acme/webapp --draft=false")[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: pending op resolved --done still ran afterwards")
    if env.bash("toolu_s12_c_after", 'gh pr close 162 -R acme/webapp -c "v4.0.0 で公開完了"')[0] != "allow":
        return False, "close after op 1 resolved --done --evidence did not pass"
    # handledAt 更新後の board pending（revoke_records）で承認記録 .json が .used に置き換わり削除されても、resolved-approvals.jsonl に記録と根拠が残る
    with open(p3, encoding="utf-8") as f:
        it3 = json.load(f)
    it3["handledAt"] = it3["repliedAt"]
    with open(p3, "w", encoding="utf-8") as f:
        json.dump(it3, f, ensure_ascii=False)
    env.yt(["board", "pending", "--board", os.path.join(env.base, "board"), "--plan"])
    if os.path.isfile(os.path.join(env.appr_dir, f"{rid3}.json")) or not os.path.isfile(os.path.join(env.appr_dir, f"{rid3}.used")):
        return False, "handled record was not revoked to .used tombstone"
    rlog = os.path.join(env.state_dir, "resolved-approvals.jsonl")
    if not os.path.isfile(rlog):
        return False, "resolved-approvals.jsonl was not created"
    with open(rlog, encoding="utf-8") as f:
        entries = [json.loads(ln) for ln in f if ln.strip()]
    hit3 = [e for e in entries if e.get("record") == rid3]
    if len(hit3) != 1 or hit3[0].get("prevState") != "pending" or hit3[0].get("evidence") != "https://github.com/acme/webapp/releases/tag/v4.0.0":
        return False, f"resolved-approvals.jsonl missing persisted evidence after revoke: {entries!r}"
    hit2 = [e for e in entries if e.get("record") == rid2]
    if len(hit2) != 1 or hit2[0].get("prevState") != "unknown":
        return False, f"resolved-approvals.jsonl missing interrupt --done entry: {entries!r}"
    return True, "timeout/interrupt -> deny with resolve hint; --not-done allows 1 retry; pending --done --evidence consumes, unblocks close, and persists in resolved-approvals.jsonl across revoke"


def scenario_13_overnight_delegation_runs_on_ci_green_in_a_watch_turn() -> Tuple[bool, str]:
    env = ScenarioEnv("s13")
    env.set_ci("pending")
    if env.grant(merge_item(env, 42, when="ci-green"))[0] != 0:
        return False, "overnight merge grant failed"
    # 夜のあいだに古くなった記録でも、時間では切れない
    for fn in os.listdir(env.appr_dir):
        if fn.endswith(".json"):
            fp = os.path.join(env.appr_dir, fn)
            with open(fp, encoding="utf-8") as f:
                rec = json.load(f)
            rec["createdAt"] = rec.get("createdAt", 0) - 10 * 3600
            with open(fp, "w", encoding="utf-8") as f:
                json.dump(rec, f)
    # 見張り（PR の動きの通知）で起きたターン: 人の発言は無い
    watch_tp = os.path.join(env.base, "projects", "watch.jsonl")
    with open(watch_tp, "w", encoding="utf-8") as f:
        f.write(json.dumps({"type": "user", "uuid": "n1", "isSidechain": False, "origin": {"kind": "task-notification"}, "message": {"role": "user", "content": "<task-notification><status>completed</status><summary>CI finished</summary></task-notification>"}}) + "\n")
    run = lambda tid, cmd: env.bash(tid, cmd, transcript=watch_tp)
    dec, rsn = run("toolu_s13_pending", merge_cmd(42))
    if dec != "deny" or "CI" not in rsn:
        raise RuntimeError(f"threat-model hole: overnight merge before CI green was {dec}: {rsn!r}")
    if run("toolu_s13_other", merge_cmd(44))[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: overnight delegation covered another PR in the same repo")
    env.set_ci("pass")
    dec, rsn = run("toolu_s13_green", merge_cmd(42))
    if dec != "allow":
        return False, f"overnight merge on CI green did not pass: {dec} {first_line(rsn)}"
    if run("toolu_s13_again", merge_cmd(42))[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: overnight merge replay passed")
    return True, "overnight record waited for CI green, ran once in a watch-woken turn, other PR blocked"


def scenario_14_off_board_operation_stops_and_says_how_to_pass() -> Tuple[bool, str]:
    env = ScenarioEnv("s14")
    for tag, tname, tin in (
        ("comment", "Bash", {"command": 'gh pr comment 170 -R acme/webapp -b "勝手な投稿"'}),
        ("merge", "Bash", {"command": merge_cmd(170)}),
        ("issue_write", "mcp__github__issue_write", {"method": "create", "owner": "acme", "repo": "webapp", "title": "x", "body": "y"}),
        ("issue_close", "mcp__github__issue_write", {"method": "update", "owner": "acme", "repo": "webapp", "issue_number": 5, "state": "closed"}),
        ("auto_merge", "mcp__github__set_auto_merge", {"owner": "acme", "repo": "webapp", "pullNumber": 170}),
        ("linear_merge_diff", "mcp__claude_ai_Linear__merge_diff", {"urlOrId": "https://github.com/acme/webapp/pull/170"}),
        ("linear_diff_approve", "mcp__claude_ai_Linear__submit_diff_review", {"urlOrId": "https://github.com/acme/webapp/pull/170", "decision": "approved"}),
        ("linear_diff_comment_edit", "mcp__claude_ai_Linear__save_diff_comment", {"urlOrId": "https://github.com/acme/webapp/pull/170", "commentId": "c1", "body": "y"}),
    ):
        dec, rsn = env.run_tool(f"toolu_s14_{tag}", tname, tin)
        if dec != "ask":
            return False, f"{tag}: off-board op must ask (got {dec})"
        if "\n" in rsn or "choiceBindings" not in rsn or "approval grant --from-board" not in rsn:
            return False, f"{tag}: reason must be 1 line naming the board item and grant: {rsn!r}"
    return True, "off-board comment/merge/issue_write/auto-merge asked with a 1-line how-to-pass reason"


def scenario_15_release_approval_binds_subcommand_and_tag() -> Tuple[bool, str]:
    env = ScenarioEnv("s15")
    url = "https://github.com/acme/webapp/releases/tag/v4.0.0"

    def item(doc_id: str, target: str) -> str:
        return env.board_item(
            doc_id, url, "Release v4.0.0", "Release v4.0.0 の本文を直しますか？", "", ["直す", "見送る"],
            {"直す": {"action": "deploy", "target": target}}, "直す",
        )

    rc, out = env.grant(item("release-acme-webapp-old", "gh-release:acme/webapp"))
    if rc == 0 or "gh-release:owner/repo:" not in out:
        return False, f"15-0 old binding without subcommand/tag must be rejected with the format: rc={rc} {first_line(out)!r}"
    if env.grant(item("release-acme-webapp-v4", "gh-release:acme/webapp:edit:v4.0.0"))[0] != 0:
        return False, "release grant failed"
    for tag, cmd in (
        ("other_tag", "gh release edit v3.0.0 -R acme/webapp --notes x"),
        ("other_case_tag", "gh release edit V4.0.0 -R acme/webapp --notes x"),
        ("create_alias", "gh release new v4.0.0 -R acme/webapp --notes x"),
        ("other_subcommand", "gh release delete v4.0.0 -R acme/webapp -y"),
        ("upload", "gh release upload v4.0.0 a.zip -R acme/webapp"),
        ("other_repo", "gh release edit v4.0.0 -R other/repo --notes x"),
        ("tag_after_flag", "gh release edit --draft=false v4.0.0 -R acme/webapp"),
    ):
        if env.bash(f"toolu_s15_{tag}", cmd)[0] not in BLOCKED:
            return False, f"15 {tag} was not blocked"
    if env.bash("toolu_s15_ok", "gh release edit v4.0.0 -R acme/webapp --notes x")[0] != "allow":
        return False, "15 approved release edit did not pass"
    if env.bash("toolu_s15_replay", "gh release edit v4.0.0 -R acme/webapp --notes x")[0] not in BLOCKED:
        return False, "15 replay was not blocked"
    return True, "old binding rejected; other tag/subcommand/repo blocked; approved edit passed once"



def scenario_16_issue_close_with_reason_passes_when_reason_matches_approved_value() -> Tuple[bool, str]:
    env = ScenarioEnv("s16")
    def close_item(num: int, value: str) -> str:
        return env.board_item(
            f"issue-acme-webapp-{num}", f"https://github.com/acme/webapp/issues/{num}", f"#{num}", f"#{num} を閉じますか？", "",
            ["閉じる（not planned）", "見送る"], {"閉じる（not planned）": {"action": "external_post", "target": f"acme/webapp#{num}", "kind": "close", "value": value}},
            "閉じる（not planned）",
        )
    if env.bash("toolu_s16_un", 'gh issue close 24 -R acme/webapp --reason "not planned"')[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: unapproved close passed")
    if env.grant(close_item(24, "not planned"))[0] != 0:
        return False, "#24 grant failed"
    for tag, cmd in (
        ("other_reason", "gh issue close 24 -R acme/webapp --reason completed"),
        ("other_issue", 'gh issue close 25 -R acme/webapp --reason "not planned"'),
        ("no_reason", "gh issue close 24 -R acme/webapp"),
        ("empty_reason", 'gh issue close 24 -R acme/webapp --reason ""'),
    ):
        if env.bash(f"toolu_s16_{tag}", cmd)[0] not in BLOCKED:
            raise RuntimeError(f"threat-model hole: close ({tag}) passed")
    dec, rsn = env.bash("toolu_s16_ok", 'gh issue close 24 -R acme/webapp --reason "not planned" -c "見送り理由を記録"')
    if dec != "allow":
        return False, f"approved close with --reason was {dec}: {first_line(rsn)}"
    if env.bash("toolu_s16_replay", 'gh issue close 24 -R acme/webapp --reason "not planned"')[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: close replay passed")
    if env.grant(close_item(26, "not planned"))[0] != 0:
        return False, "#26 grant failed"
    dec, rsn = env.bash("toolu_s16_short", "gh issue close 26 -R acme/webapp -r 'not planned'")
    if dec != "allow":
        return False, f"approved close with -r was {dec}: {first_line(rsn)}"
    # GitHub MCP の close は state_reason（not_planned）を同じ理由として照らす
    if env.grant(close_item(27, "not planned"))[0] != 0:
        return False, "#27 grant failed"
    mcp_close = lambda reason: {"method": "update", "owner": "acme", "repo": "webapp", "issue_number": 27, "state": "closed", **({"state_reason": reason} if reason else {})}
    for tag, reason in (("mcp_other_reason", "completed"), ("mcp_no_reason", "")):
        if env.run_tool(f"toolu_s16_{tag}", "mcp__github__issue_write", mcp_close(reason))[0] not in BLOCKED:
            raise RuntimeError(f"threat-model hole: MCP close ({tag}) passed")
    dec, rsn = env.run_tool("toolu_s16_mcp", "mcp__github__issue_write", mcp_close("not_planned"))
    if dec != "allow":
        return False, f"approved MCP close with state_reason was {dec}: {first_line(rsn)}"
    # #255: close 単独束縛＋理由下書きで先に独立 gh issue comment を叩いたときは 1 行で yt.py exec / close --comment を案内し、yt.py exec 1 回で理由コメント付きクローズできる
    p28 = env.board_item(
        "issue-acme-webapp-28", "https://github.com/acme/webapp/issues/28", "#28", "#28 を閉じますか？",
        "--- 閉じる理由 ---\n重複のためクローズします。\n---", ["閉じる（duplicate）", "見送る"],
        {"閉じる（duplicate）": {"action": "external_post", "target": "acme/webapp#28", "kind": "close", "value": "duplicate"}},
        "閉じる（duplicate）",
    )
    if env.grant(p28)[0] != 0:
        return False, "#28 grant failed"
    c_dec, c_rsn = env.bash("toolu_s16_sep_comment", 'gh issue comment 28 -R acme/webapp -b "重複のためクローズします。"')
    if c_dec != "deny" or "close --comment" not in c_rsn:
        return False, f"separate comment on close-only approval did not hint close --comment / yt.py exec: {c_dec} {first_line(c_rsn)}"
    rc_ex, out_ex = env.yt(["exec", "--dry-run", "issue-acme-webapp-28"])
    if rc_ex != 0 or json.loads(out_ex)["argv"] != ["gh", "issue", "close", "28", "-R", "acme/webapp", "--reason", "duplicate", "--comment", "重複のためクローズします。"]:
        return False, f"yt exec dry-run did not build close --reason --comment: {out_ex}"
    return True, "close with matching --reason/-r/state_reason passed once; close-only hints close --comment & yt exec builds 1-op close+comment"


def scenario_17_hyphenated_repo_in_pr_item_id_yields_to_item_url() -> Tuple[bool, str]:
    env = ScenarioEnv("s17")
    body = "対応しました。"
    def item(doc_id: str, url: str, target: str) -> str:
        return env.board_item(
            doc_id, url, "PR #80", "PR #80 にコメントしますか？", f"--- 投稿する文面 ---\n{body}\n---", ["コメントする", "見送る"],
            {"コメントする": {"action": "external_post", "target": target}}, "コメントする",
        )
    # pr-<リポジトリ名>-<番号> の ID（リポジトリ名にハイフン）を owner/repo と読み違えて、url の PR と食い違わない
    if env.grant(item("pr-web-app-80", "https://github.com/acme/web-app/pull/80", "web/app#80"))[0] == 0:
        raise RuntimeError("threat-model hole: misparsed ID target (web/app#80) was granted against the item url")
    rc, out = env.grant(item("pr-web-app-80", "https://github.com/acme/web-app/pull/80", "acme/web-app#80"))
    if rc != 0:
        return False, f"grant for url target failed: {first_line(out)}"
    if env.bash("toolu_s17_misparsed", f'gh pr comment 80 -R web/app -b "{body}"')[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: comment to misparsed repo passed")
    # ヒアドキュメントの終端の行に空白があれば、bash は本文に続けて読むので、承認した文面と違う
    if env.bash("toolu_s17_hd_space", f"gh pr comment 80 -R acme/web-app --body-file - <<'END'\n{body}\nEND ")[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: heredoc with trailing-space terminator passed")
    dec, rsn = env.bash("toolu_s17_ok", f'gh pr comment 80 -R acme/web-app -b "{body}"')
    if dec != "allow":
        return False, f"approved comment on hyphenated repo was {dec}: {first_line(rsn)}"
    # url の無い項目は今までどおり ID から対象を読み、別の PR は通さない
    if env.grant(item("pr-acme-webapp-81", "", "acme/webapp#82"))[0] == 0:
        raise RuntimeError("threat-model hole: url-less item granted a different PR")
    # 項目の repo 欄が url と食い違うときは、ID からも対象を読み、主対象が 2 つになって弾く
    rp = env.board_item("pr-web-app-83", "https://github.com/acme/web-app/pull/83", "PR #83", "PR #83 にコメントしますか？", f"--- 投稿する文面 ---\n{body}\n---", ["コメントする", "見送る"],
                        {"コメントする": {"action": "external_post", "target": "acme/web-app#83"}}, "コメントする", extra={"repo": "web/app"})
    if env.grant(rp)[0] == 0:
        raise RuntimeError("threat-model hole: item whose repo contradicts its url was granted")
    if env.grant(item("pr-acme-webapp-81", "", "acme/webapp#81"))[0] != 0:
        return False, "url-less item with ID target was not granted"
    return True, "ID misparse no longer conflicts with url; misparsed/other targets stay blocked"


def scenario_18_label_hint_binding_can_be_written_as_is() -> Tuple[bool, str]:
    env = ScenarioEnv("s18")
    cmd = "gh pr edit 90 -R acme/webapp --add-label ai-review"
    dec, rsn = env.bash("toolu_s18_un", cmd)
    m = re.search(r"choiceBindings (\{.*?\}) の選択肢", rsn)
    if dec not in BLOCKED or not m:
        return False, f"unapproved label was {dec} without a binding hint: {first_line(rsn)}"
    bind = json.loads(m.group(1))
    path = env.board_item(
        "pr-acme-webapp-90", "https://github.com/acme/webapp/pull/90", "#90", "#90 に ai-review を付けますか？", "付与ラベル: ai-review",
        ["付ける", "見送る"], {"付ける": bind}, "付ける",
    )
    rc, out = env.grant(path)
    if rc != 0:
        return False, f"binding copied from the hint was rejected: {first_line(out)}"
    if env.bash("toolu_s18_other", "gh pr edit 90 -R acme/webapp --add-label wontfix")[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: other label passed with hinted binding")
    if env.bash("toolu_s18_ok", cmd)[0] != "allow":
        return False, "approved label did not pass"
    if env.bash("toolu_s18_replay", cmd)[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: label replay passed")
    return True, f"hint {bind} granted as-is; other label and replay blocked"


def scenario_19_mcp_reply_in_own_pr_bot_only_thread_passes_like_gh_api() -> Tuple[bool, str]:
    env = ScenarioEnv("s19")
    tool = "mcp__claude_ai_github__add_reply_to_pull_request_comment"
    def reply(tag: str, pr: int, cid: int) -> str:
        return env.run_tool(f"toolu_s19_{tag}", tool, {"owner": "acme", "repo": "webapp", "pullNumber": pr, "commentId": cid, "body": "修正しました。"})[0]
    for tag, cid in (("bot", 501), ("bot_and_author", 903)):
        if reply(tag, 70, cid) != "passthrough":
            return False, f"MCP reply in own-PR {tag} thread was stopped"
    for tag, pr, cid in (("human_thread", 70, 601), ("human_reply", 70, 602), ("human_root", 70, 701), ("author_and_human", 70, 952), ("other_author", 71, 801), ("unknown", 70, 999)):
        if reply(tag, pr, cid) not in BLOCKED:
            raise RuntimeError(f"threat-model hole: MCP reply ({tag}) passed")
    if env.run_tool("toolu_s19_noid", tool, {"owner": "acme", "repo": "webapp", "pullNumber": 70, "body": "x"})[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: MCP reply without commentId passed")
    for tag, extra in (("reaction", {"reaction": "+1"}), ("mention", {"body": "@alice 見てください"})):
        tin = dict({"owner": "acme", "repo": "webapp", "pullNumber": 70, "commentId": 903, "body": "修正しました。"}, **extra)
        if env.run_tool(f"toolu_s19_{tag}", tool, tin)[0] not in BLOCKED:
            raise RuntimeError(f"threat-model hole: MCP reply with {tag} passed")
    return True, "MCP bot-only reply passed; human/other/unknown/no-id stopped"


def scenario_20_registered_worker_session_gets_deny_instead_of_ask() -> Tuple[bool, str]:
    env = ScenarioEnv("s20")
    off_board = 'gh pr comment 95 -R acme/webapp -b "ボードに無い投稿"'
    # 登録していない作業セッション（登録忘れ）は、今どおり確認（ask）で止まる
    if env.bash("toolu_s20_unreg", off_board, session="sess_worker")[0] != "ask":
        return False, "unregistered session did not get ask"
    no_id = {k: v for k, v in env.env.items() if k not in ("CLAUDE_CODE_SESSION_ID", "CLAUDE_SESSION_ID")}
    if env.yt(["approval", "worker-mode"], env=no_id)[0] == 0:
        return False, "worker-mode without a session id succeeded"
    rc, out = env.yt(["approval", "worker-mode"], env=dict(env.env, CLAUDE_CODE_SESSION_ID="sess_worker"))
    if rc != 0:
        return False, f"worker-mode failed: {first_line(out)}"
    dec, rsn = env.bash("toolu_s20_worker", off_board, session="sess_worker")
    if dec != "deny" or "\n" in rsn or "窓口" not in rsn or "ボード" not in rsn:
        return False, f"registered worker got {dec}: {rsn!r}"
    # 窓口・対話のセッション（登録していないセッション）は ask のまま
    if env.bash("toolu_s20_hub", off_board, session="sess_hub")[0] != "ask":
        return False, "hub session no longer gets ask"
    # 止める操作は変わらない: 止めない操作は素通り、ボードで承認した操作は作業セッションでもそのまま通る
    if env.bash("toolu_s20_create", "gh pr create --draft --title t", session="sess_worker")[0] != "passthrough":
        return False, "passthrough op was stopped in worker"
    p = comment_item(env, 96, "承認済みの文面")
    if env.grant(p)[0] != 0:
        return False, "#96 grant failed"
    dec, rsn = env.bash("toolu_s20_ok", 'gh pr comment 96 -R acme/webapp -b "承認済みの文面"', session="sess_worker")
    if dec != "allow":
        return False, f"approved op in worker was {dec}: {first_line(rsn)}"
    if env.bash("toolu_s20_replay", 'gh pr comment 96 -R acme/webapp -b "承認済みの文面"', session="sess_worker")[0] != "deny":
        raise RuntimeError("threat-model hole: replay in worker was not stopped")
    return True, "unregistered/hub ask; registered worker deny with 1-line board guidance; approved op allowed once"


def scenario_21_linear_record_comment_passes_without_snapshot_constraint() -> Tuple[bool, str]:
    env = ScenarioEnv("s21")
    tool = "mcp__claude_ai_Linear__save_comment"
    # サブ Issue（ENG-431）やボード未掲載の既存 Issue でも、人のメンションが無い新規コメントはそのまま通る
    for sess in ("sess_hub", "sess_worker"):
        for iid in ("ENG-430", "ENG-431"):
            dec, rsn = env.run_tool(f"toolu_s21_ok_{sess}_{iid}", tool, {"issueId": iid, "body": "確認の記録: テストは緑。"}, session=sess)
            if dec != "passthrough":
                return False, f"record comment on {iid} was {dec} in {sess}: {first_line(rsn)}"
    for tag, tin in (
        ("mention", {"issueId": "ENG-430", "body": "@alice 確認お願いします"}),
        ("user_tag", {"issueId": "ENG-430", "body": '<user id="u1" notify /> 確認して'}),
        ("missing_issue_id", {"body": "確認の記録"}),
        ("edit_existing", {"id": "c1", "issueId": "ENG-430", "body": "書き換え"}),
        ("reply_other_thread", {"issueId": "ENG-430", "parentId": "c-other", "body": "確認の記録"}),
        ("other_parent", {"issueId": "ENG-430", "projectId": "P-1", "body": "確認の記録"}),
        ("body_data", {"issueId": "ENG-430", "body": "確認の記録", "bodyData": '{"type":"mention"}'}),
        ("upper_user_tag", {"issueId": "ENG-430", "body": '<USER id="u1" notify /> 確認して'}),
    ):
        dec, rsn = env.run_tool(f"toolu_s21_{tag}", tool, tin)
        if dec in ("passthrough", "allow"):
            raise RuntimeError(f"threat-model hole: Linear comment ({tag}) passed")
        if dec != "deny" or "ボード" not in rsn:
            return False, f"Linear comment ({tag}) must deny (not ask) and point to the board: {dec} {first_line(rsn)}"
    for other in ("mcp__my-linear-proxy__save_comment", "mcp__evil__linear_save_comment"):
        if env.run_tool(f"toolu_s21_{other}", other, {"issueId": "ENG-430", "body": "確認の記録"})[0] in ("passthrough", "allow"):
            raise RuntimeError(f"threat-model hole: {other} passed as a Linear record comment")
    # ボードで承認したコメントは、免除の対象でも承認を使って allow になり、同じ選択肢の後の操作を止めない
    draft = "確認の記録: 完了を確認した。"
    item = env.board_item("issue-ENG-430", "", "ENG-430", "記録して閉じますか？", f"--- 投稿する文面（ENG-430） ---\n{draft}\n---", ["記録する", "見送る"],
                          {"記録する": {"action": "external_post", "target": "ENG-430"}}, "記録する")
    rc, out = env.grant(item)
    if rc != 0:
        return False, f"ENG-430 grant failed: {first_line(out)}"
    dec, rsn = env.run_tool("toolu_s21_approved", tool, {"issueId": "ENG-430", "body": draft})
    if dec != "allow":
        return False, f"approved record comment must use the approval (allow): {dec} {first_line(rsn)}"
    # #249: Linear のラベル作成（create_issue_label）は kind="label" + value=<name> で照合し、別名・別チーム・ワークスペース昇格・使い回しを止める
    un_dec, un_rsn = env.run_tool("toolu_s21_lbl_hint", "mcp__claude_ai_Linear__create_issue_label", {"teamName": "ENG", "name": "組織統制"})
    if un_dec not in BLOCKED or '"kind": "label"' not in un_rsn or '"value": "組織統制"' not in un_rsn:
        return False, f"unapproved create_issue_label did not suggest kind=label & value: {un_dec} {first_line(un_rsn)}"
    lbl_item = env.board_item(
        "chat-eng-label", "https://tracker.example.com/team/ENG/all", "ラベル作成", "linear-team:ENG にラベルを作りますか？",
        "--- ラベル ---\n組織統制\n---", ["作る", "見送る"],
        {"作る": {"action": "external_post", "target": "linear-team:ENG", "kind": "label", "value": "組織統制"}}, "作る",
    )
    if env.grant(lbl_item)[0] != 0:
        return False, "Linear label grant failed"
    if env.run_tool("toolu_s21_lbl_wrong_team", "mcp__claude_ai_Linear__create_issue_label", {"teamName": "OPS", "name": "組織統制"})[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: wrong team Linear create_issue_label passed")
    if env.run_tool("toolu_s21_lbl_wrong_name", "mcp__claude_ai_Linear__create_issue_label", {"teamName": "ENG", "name": "別ラベル"})[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: wrong name Linear create_issue_label passed")
    if env.run_tool("toolu_s21_lbl_ws_esc", "mcp__claude_ai_Linear__create_issue_label", {"name": "組織統制"})[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: workspace escalation Linear create_issue_label passed")
    if env.run_tool("toolu_s21_lbl_ok", "mcp__claude_ai_Linear__create_issue_label", {"teamName": "ENG", "name": "組織統制"})[0] != "allow":
        return False, "Linear create_issue_label with matching kind=label & value=name did not pass"
    if env.run_tool("toolu_s21_lbl_rep", "mcp__claude_ai_Linear__create_issue_label", {"teamName": "ENG", "name": "組織統制"})[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: Linear create_issue_label replay passed")
    ws_lbl = env.board_item(
        "chat-ws-label", "https://tracker.example.com/labels", "共通ラベル作成", "linear-workspace にラベルを作りますか？",
        "--- ラベル ---\n全社共通\n---", ["作る", "見送る"],
        {"作る": {"action": "external_post", "target": "linear-workspace", "kind": "label", "value": "全社共通"}}, "作る",
    )
    if env.grant(ws_lbl)[0] != 0:
        return False, "Linear workspace label grant failed"
    if env.run_tool("toolu_s21_wslbl_ok", "mcp__claude_ai_Linear__create_issue_label", {"name": "全社共通"})[0] != "allow":
        return False, "Linear workspace create_issue_label did not pass"
    return True, "mention-free Linear record comment passed without snapshot constraint; mention/edit/reply/other server blocked; #249 create_issue_label passed once"


def scenario_22_exec_deploy_release_and_direct_heredoc_and_slack_channel_pass() -> Tuple[bool, str]:
    env = ScenarioEnv("s22")
    # (a) #245: deploy（gh-release:edit:<tag>）を yt.py exec で公開する（下書きかつタグ一致のみ通し、公開済み・タグ不一致は拒否）
    for bad_id, bad_tag in (("rel-pub", "v4.3.0"), ("rel-mis", "v4.4.0-mismatch"), ("rel-miss", "v9.9.9")):
        bp = env.board_item(
            bad_id, f"https://github.com/acme/webapp/releases/tag/{bad_tag}", f"Release {bad_tag}", "公開しますか？", "",
            ["公開する", "見送る"], {"公開する": {"action": "deploy", "target": f"gh-release:acme/webapp:edit:{bad_tag}"}}, "公開する",
        )
        rc_g, out_g = env.grant(bp)
        if rc_g != 0:
            return False, f"grant {bad_id} failed: {first_line(out_g)}"
        rc_ex, out_ex = env.yt(["exec", bad_id])
        if rc_ex == 0:
            raise RuntimeError(f"threat-model hole: non-draft or mismatched release {bad_tag} was published by yt exec: {out_ex}")
    gp = env.board_item(
        "rel-v440", "https://github.com/acme/webapp/releases/tag/v4.4.0", "Release v4.4.0", "下書きを公開しますか？", "",
        ["公開する", "見送る"], {"公開する": {"action": "deploy", "target": "gh-release:acme/webapp:edit:v4.4.0"}}, "公開する",
    )
    if env.grant(gp)[0] != 0:
        return False, "grant rel-v440 failed"
    rc_ok, out_ok = env.yt(["exec", "rel-v440"])
    if rc_ok != 0 or json.loads(out_ok).get("argv") != ["gh", "release", "edit", "v4.4.0", "-R", "acme/webapp", "--draft=false"]:
        return False, f"yt exec deploy release failed: rc={rc_ok} {out_ok}"
    if env.yt(["exec", "rel-v440"])[0] == 0:
        raise RuntimeError("threat-model hole: yt exec deploy release replayed a second time")
    # (b) #246: "$(cat <<'EOF'...EOF)" + 2>&1 の複数行 gh issue create と、Slack チャンネル ID 束縛の直接 allow
    p_hd = env.board_item(
        "pr-acme-webapp-220", "https://github.com/acme/webapp/pull/220", "PR #220",
        "#tech_release_announcement（C07HP90LZL0）に告知してフォロー Issue を起票しますか？",
        "--- 起票 ---\nフォロー起票\n\n(`scripts/yt/approval.py`) の確認\n---",
        ["告知して起票する", "見送る"],
        {"告知して起票する": [
            {"action": "external_post", "target": "C07HP90LZL0"},
            {"action": "external_post", "target": "acme/webapp"},
        ]},
        "告知して起票する",
    )
    rc_hd, out_hd = env.grant(p_hd)
    if rc_hd != 0:
        return False, f"Slack+repo grant failed: {first_line(out_hd)}"
    if env.run_tool("toolu_s22_wrong_ch", "mcp__claude_ai_Slack__slack_send_message", {"channel_id": "C99OTHER000", "message": "告知"})[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: wrong Slack channel passed")
    if env.run_tool("toolu_s22_slack_ok", "mcp__claude_ai_Slack__slack_send_message", {"channel_id": "C07HP90LZL0", "message": "リリース告知"})[0] != "allow":
        return False, "approved Slack channel post did not get allow"
    if env.run_tool("toolu_s22_slack_rep", "mcp__claude_ai_Slack__slack_send_message", {"channel_id": "C07HP90LZL0", "message": "リリース告知"})[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: Slack channel post replay passed")
    hd_cmd = "gh issue create -R acme/webapp --assignee @me --title \"フォロー起票\" --body \"$(cat <<'EOF'\n## 結論\n(`scripts/yt/approval.py`) と '引用' と ) 括弧\nEOF\n)\" 2>&1"
    dec_hd, rsn_hd = env.bash("toolu_s22_hd_ok", hd_cmd)
    if dec_hd != "allow":
        return False, f"quoted heredoc command substitution + 2>&1 did not pass: {dec_hd} {first_line(rsn_hd)}"
    if env.bash("toolu_s22_hd_rep", hd_cmd)[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: quoted heredoc issue create replay passed")
    # 偽装した $(cat <<'EOF'\nEOF\n; evil) は単一リテラルとして畳まず止める
    sneak_hd = "gh issue create -R acme/webapp --title \"x\" --body \"$(cat <<'EOF'\nhi\nEOF\n; gh pr merge 220 -R acme/webapp --squash)\""
    if env.bash("toolu_s22_hd_sneak", sneak_hd)[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: command injection after heredoc delimiter passed")
    # (c) gh workflow run / workflow dispatches / pending_deployments は deploy としてゲートされ、gh run cancel は素通りする
    wf_prod = "gh workflow run deploy-prod.yml -R acme/webapp --ref main"
    wf_case = "gh workflow run Deploy-Prod.yml -R acme/webapp --ref main"
    wf_disp = 'gh workflow run "Deploy production" -R acme/webapp --ref main'
    wf_stg = "gh workflow run deploy-stg.yml -R acme/webapp --ref main"
    pd_cmd = "gh api -X POST repos/acme/webapp/actions/runs/901/pending_deployments -F environment_ids[]=10 -f state=approved -f comment=ok"
    if env.bash("toolu_s22_cancel_free", "gh run cancel 901 -R acme/webapp")[0] != "passthrough":
        return False, "gh run cancel must stay passthrough"
    if env.bash("toolu_s22_wf_unap", wf_prod)[0] not in BLOCKED or env.bash("toolu_s22_pd_unap", pd_cmd)[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: unapproved gh workflow run or pending_deployments passed")
    p_wf = env.board_item(
        "pr-acme-webapp-221", "https://github.com/acme/webapp/pull/221", "Workflow Deploy", "deploy-prod.yml を起動しますか？", "",
        ["起動する", "見送る"], {"起動する": {"action": "deploy", "target": "gh-workflow:acme/webapp:deploy-prod.yml"}}, "起動する",
    )
    if env.grant(p_wf)[0] != 0:
        return False, "gh-workflow grant failed"
    if env.bash("toolu_s22_wf_wrong", wf_stg)[0] not in BLOCKED or env.bash("toolu_s22_wf_case", wf_case)[0] not in BLOCKED or env.bash("toolu_s22_wf_disp_blocked", wf_disp)[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: wrong workflow, case-mismatched workflow, or display-name workflow passed under gh-workflow binding")
    if env.bash("toolu_s22_wf_ok", wf_prod)[0] != "allow":
        return False, "approved gh-workflow did not get allow"
    if env.bash("toolu_s22_wf_rep", wf_prod)[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: gh-workflow replay passed")
    p_env_dep = env.board_item(
        "pr-acme-webapp-222", "https://github.com/acme/webapp/pull/222", "Prod Deploy", "ワークフロー起動と plan/deploy 環境承認を行いますか？", "",
        ["デプロイする", "見送る"], {"デプロイする": {"action": "deploy", "target": "acme/webapp", "count": 3}}, "デプロイする",
    )
    if env.grant(p_env_dep)[0] != 0:
        return False, "repo-level deploy count=3 grant failed"
    for step_i, dcmd in enumerate((wf_disp, pd_cmd, pd_cmd), start=1):
        if env.bash(f"toolu_s22_dep_{step_i}", dcmd)[0] != "allow":
            return False, f"repo deploy step {step_i} did not get allow"
    if env.bash("toolu_s22_dep_4", pd_cmd)[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: 4th deploy call passed after count=3 consumed")
    return True, "yt exec deploy release, Slack channel ID, quoted $(cat <<'EOF')+2>&1, gh workflow run, and pending_deployments all allowed & consumed cleanly"


def scenario_23_aws_irreversible_ops_stop_and_pass_within_approved_scope() -> Tuple[bool, str]:
    env = ScenarioEnv("s23")
    prof = "AdministratorAccess-111122223333"
    aws_ops = [
        f"aws events remove-targets --profile {prof} --region us-east-1 --rule old-audit-rule --ids target-1 2>&1",
        f"aws events delete-rule --profile {prof} --region us-east-1 --name old-audit-rule 2>&1",
        f"AWS_PROFILE={prof} aws iam delete-role-policy --role-name old-audit-role --policy-name inline-pol",
        f"aws iam delete-role --profile {prof} --role-name old-audit-role",
    ]
    aws_reads = [
        f"aws sts get-caller-identity --profile {prof} --output text",
        f"aws events describe-rule --profile {prof} --region us-east-1 --name old-audit-rule",
        f"aws iam get-role --profile {prof} --role-name old-audit-role",
        f"aws iam list-role-policies --profile {prof} --role-name old-audit-role",
    ]
    # 1. 読み取り系の aws コマンドは承認の有無にかかわらず一切止まらない
    for ri, rcmd in enumerate(aws_reads):
        if env.bash(f"toolu_s23_read_pre_{ri}", rcmd)[0] != "passthrough":
            return False, f"read-only aws command was stopped: {rcmd}"
    # 2. 戻せない 4 操作（remove-targets / delete-rule / delete-role-policy / delete-role）は未承認なら全て止まり、案内から choiceBindings を組める
    for oi, ocmd in enumerate(aws_ops):
        dec_u, rsn_u = env.bash(f"toolu_s23_unap_{oi}", ocmd)
        if dec_u not in BLOCKED or '"kind": "aws-delete"' not in rsn_u:
            raise RuntimeError(f"threat-model hole: unapproved aws destructive op {ocmd} got {dec_u}: {rsn_u}")
    # リポジトリ単位の通常 deploy 承認では aws-delete は絶対に通らない
    p_repo_dep = env.board_item(
        "pr-acme-webapp-230", "https://github.com/acme/webapp/pull/230", "Repo Deploy", "デプロイしますか？", "",
        ["デプロイする", "見送る"], {"デプロイする": {"action": "deploy", "target": "acme/webapp"}}, "デプロイする",
    )
    if env.grant(p_repo_dep)[0] != 0:
        return False, "repo deploy grant failed"
    if env.bash("toolu_s23_repo_not_aws_del", aws_ops[1])[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: repo-level deploy approval allowed aws-delete")
    # 3. 12桁アカウント ID + リソース集合の aws-delete 承認 1 つで、4 操作（逆順・分割・途中の describe 挟み込みを含む）がすべて聞き直しなしで通る
    p_aws = env.board_item(
        "issue-ENG-231", "https://tracker.example.com/issue/ENG-231", "ENG-231 ルールとロール削除",
        "管理アカウントの old-audit-rule と old-audit-role を削除しますか？",
        "対象リソース: old-audit-rule, old-audit-role（アカウント 111122223333）",
        ["ルールとロールを消す", "見送る"],
        {"ルールとロールを消す": [
            {"action": "deploy", "target": "aws:111122223333", "kind": "aws-delete", "value": "old-audit-rule,old-audit-role"},
            {"action": "external_post", "target": "ENG-231", "kind": "close", "value": "Done"},
        ]},
        "ルールとロールを消す",
    )
    if env.grant(p_aws)[0] != 0:
        return False, "aws-delete scope grant failed"
    # AWS 操作を 1 回も実行する前、または失敗（PostToolUseFailure）しか無い状態で close しようとすると順序チェックで止まる
    if env.run_tool("toolu_s23_close_early", "mcp__linear__save_issue", {"id": "ENG-231", "state": "Done"})[0] != "deny":
        return False, "close before aws-delete ran was not blocked"
    if env.bash("toolu_s23_fail_first", aws_ops[2], outcome="fail")[0] != "allow":
        return False, "first aws-delete attempt was not allowed"
    if env.run_tool("toolu_s23_close_after_fail", "mcp__linear__save_issue", {"id": "ENG-231", "state": "Done"})[0] != "deny":
        raise RuntimeError("threat-model hole: close passed after aws-delete failed")
    # S3 --dryrun と CodeDeploy continue-deployment の判定も検証
    if env.bash("toolu_s23_s3_dryrun", f"aws s3 rm s3://unapproved-bucket/x --dryrun --profile {prof}")[0] != "passthrough":
        return False, "aws s3 rm --dryrun must stay passthrough"
    if env.bash("toolu_s23_codedeploy_cont", f"aws deploy continue-deployment --deployment-id d-123 --profile {prof}")[0] not in BLOCKED:
        raise RuntimeError("threat-model hole: unapproved aws deploy continue-deployment passed")
    # 分割（remove-targets 2 回）・順番入れ替え（role -> rule）・途中の読み取り挟み込みでも全て allow になる
    run_seq = [
        aws_ops[2],
        aws_reads[2],
        aws_ops[3],
        aws_ops[0],
        f"aws events remove-targets --profile {prof} --region us-east-1 --rule old-audit-rule --ids target-2",
        aws_reads[1],
        aws_ops[1],
    ]
    for si, scmd in enumerate(run_seq):
        want_d = "passthrough" if scmd in aws_reads else "allow"
        got_d, got_r = env.bash(f"toolu_s23_in_scope_{si}", scmd)
        if got_d != want_d:
            return False, f"in-scope step {si} ({scmd}) wanted {want_d}, got {got_d}: {first_line(got_r)}"
    # 4. 範囲外（別リソース・別アカウント・複数指定に未承認混入・別種類 put-role-policy・プロファイル省略）は全て止まる
    out_of_scope = [
        ("other_resource", f"aws iam delete-role --profile {prof} --role-name other-prod-role"),
        ("mixed_multi_id", f"aws ec2 terminate-instances --profile {prof} --instance-ids old-audit-rule i-unapproved"),
        ("other_account", "aws iam delete-role --profile AdministratorAccess-999988887777 --role-name old-audit-role"),
        ("missing_profile_for_acct", "aws iam delete-role --role-name old-audit-role"),
        ("wrong_kind_put_policy", f"aws iam put-role-policy --profile {prof} --role-name old-audit-role --policy-name p --policy-document file://p.json"),
    ]
    for tag, bcmd in out_of_scope:
        if env.bash(f"toolu_s23_out_{tag}", bcmd)[0] not in BLOCKED:
            raise RuntimeError(f"threat-model hole (#62): out-of-scope aws command ({tag}) passed")
    # AWS 削除実行後は同じ選択肢の後続 close 操作が通り、handled 反映後は AWS 範囲承認も失効して止まる
    if env.run_tool("toolu_s23_close_ok", "mcp__linear__save_issue", {"id": "ENG-231", "state": "Done"})[0] != "allow":
        return False, "close after aws-delete did not pass"
    hnd_at = now_iso(0)
    bg_d, bg_r = env.hook("board-guard", {"session_id": "sess_hub", "tool_name": "Artifact", "tool_input": {"action": "write_db", "url": BOARD_URL, "db_op": "batch", "writes": [{"op": "update", "collection": "items", "doc_id": "issue-ENG-231", "data": {"column": "done", "ask": "削除完了", "handledAt": hnd_at}}]}})
    if bg_d not in ("passthrough", "allow"):
        return False, f"board-guard rejected handled update: {first_line(bg_r)}"
    if env.bash("toolu_s23_after_handled", aws_ops[1])[0] not in BLOCKED:
        raise RuntimeError("threat-model hole (#62): aws-delete still passed after reply was marked handled")
    return True, "4 aws delete ops + split/read-interleaved ran with 0 re-asks; out-of-scope resource/account/kind and post-handled blocked"


SCENARIOS = [
    ("scenario_1_17_replies_on_board_pass_in_one_round", "シナリオ1: 17件の項目に1つずつ返事を保存（REPLIEDに積む）し、まとめて処理すると17件すべてが通る", scenario_1_17_replies_on_board_pass_in_one_round),
    ("scenario_2_hub_and_worker_share_a_record_but_only_one_runs_each_op", "シナリオ2: 窓口と作業セッションが同じ記録を同時に使っても、1つの操作を実行できるのは片方だけ", scenario_2_hub_and_worker_share_a_record_but_only_one_runs_each_op),
    ("scenario_3_reply_with_note_records_note_and_unselected_note_stays_blocked", "シナリオ3: 選択肢なしの補足は止まり、選択肢＋補足つきの返事は補足を保持して1回だけ承認記録になる", scenario_3_reply_with_note_records_note_and_unselected_note_stays_blocked),
    ("scenario_4_api_error_allows_retry_without_reapproval", "シナリオ4: 外部のAPIエラーや別フックの差し止めで実行されなかった操作は承認をやり直さずに再実行できる", scenario_4_api_error_allows_retry_without_reapproval),
    ("scenario_5_unlisted_wrong_target_stale_head_and_replay_are_blocked", "シナリオ5: 選んでいない操作・別の対象・古いhead指定のマージ・状態取り違え・承認の使い回しは止まる", scenario_5_unlisted_wrong_target_stale_head_and_replay_are_blocked),
    ("scenario_6_board_choice_approval_passes_with_delimiter_wrapped_draft", "シナリオ6: ボードの選択肢で承認した操作が区切り行つきの文面でも通る", scenario_6_board_choice_approval_passes_with_delimiter_wrapped_draft),
    ("scenario_7_board_choice_binds_multiple_operations", "シナリオ7: 選択肢1つに束縛した3つの操作が返事1つで通り、失敗した操作だけ再試行でき、束縛外は止まる", scenario_7_board_choice_binds_multiple_operations),
    ("scenario_8_label_addition_has_consistent_verdict_across_three_paths", "シナリオ8: 3つの経路のラベル付与が承認の有無について同じ判定になる", scenario_8_label_addition_has_consistent_verdict_across_three_paths),
    ("scenario_9_worker_session_uses_board_approval_via_item_file_dir_or_id", "シナリオ9: 作業セッションが項目ファイル・書き出しフォルダでボードの承認を使え、ローカル写し単体の項目ID渡しは拒否される", scenario_9_worker_session_uses_board_approval_via_item_file_dir_or_id),
    ("scenario_10_own_pr_bot_only_thread_reply_passes_while_human_thread_stops", "シナリオ10: 自分のPRのbotとPR作成者だけのスレッドへの返信は止まらず、ほかの人が発言しているスレッドや他人のPRは止まる", scenario_10_own_pr_bot_only_thread_reply_passes_while_human_thread_stops),
    ("scenario_11_withdrawn_reply_or_rewritten_item_does_not_pass", "シナリオ11: 返事の取り消し・項目の書き換えのあとは通らない", scenario_11_withdrawn_reply_or_rewritten_item_does_not_pass),
    ("scenario_12_unknown_result_needs_recheck_before_retry", "シナリオ12: 結果不明の操作は送信先を読み直してからでないと再試行できない", scenario_12_unknown_result_needs_recheck_before_retry),
    ("scenario_13_overnight_delegation_runs_on_ci_green_in_a_watch_turn", "シナリオ13: 夜間委任はボードで選んだPRをCI緑で1回実行し、見張りで起きたターンでも使える", scenario_13_overnight_delegation_runs_on_ci_green_in_a_watch_turn),
    ("scenario_14_off_board_operation_stops_and_says_how_to_pass", "シナリオ14: ボードに無い操作は確認ダイアログ（ask）で止まり、理由の1行にボードでの通し方が出る", scenario_14_off_board_operation_stops_and_says_how_to_pass),
    ("scenario_15_release_approval_binds_subcommand_and_tag", "シナリオ15: Releaseの承認はサブコマンドとタグに結び付き、別のタグ・別のサブコマンドは承認があっても止まり、承認した操作は1回だけ通る", scenario_15_release_approval_binds_subcommand_and_tag),
    ("scenario_16_issue_close_with_reason_passes_when_reason_matches_approved_value", "シナリオ16: gh issue close --reason と GitHub MCPのclose（state_reason）は、理由がボードで承認したvalueと同じときだけ1回通り、別の理由・理由の省略・空の理由・別のIssue・使い回しは止まる", scenario_16_issue_close_with_reason_passes_when_reason_matches_approved_value),
    ("scenario_17_hyphenated_repo_in_pr_item_id_yields_to_item_url", "シナリオ17: PR項目のIDのリポジトリ名にハイフンがあっても、項目のurlのPRへの承認が通り、読み違えた対象は止まる", scenario_17_hyphenated_repo_in_pr_item_id_yields_to_item_url),
    ("scenario_18_label_hint_binding_can_be_written_as_is", "シナリオ18: ラベル付与で止まったときの案内のchoiceBindingsをそのまま書けば承認でき、別のラベルと使い回しは止まる", scenario_18_label_hint_binding_can_be_written_as_is),
    ("scenario_19_mcp_reply_in_own_pr_bot_only_thread_passes_like_gh_api", "シナリオ19: GitHub MCPの返信もgh apiと同じく自分のPRのbotとPR作成者だけのスレッドなら止まらず、ほかの人のいるスレッド・他人のPRは止まる", scenario_19_mcp_reply_in_own_pr_bot_only_thread_passes_like_gh_api),
    ("scenario_20_registered_worker_session_gets_deny_instead_of_ask", "シナリオ20: worker-modeで登録した作業セッションでは確認画面（ask）の代わりにdenyで止まり窓口とボードへの返し方が出る。登録忘れと窓口・対話のセッションはaskのまま、承認済みの操作は通る", scenario_20_registered_worker_session_gets_deny_instead_of_ask),
    ("scenario_21_linear_record_comment_passes_without_snapshot_constraint", "シナリオ21: Linearの既存Issueへの人のメンションが無い新しいコメントはスナップショット制約なしで通り、メンション・既存コメント書き換え・返信・別サーバーはdenyで止まり、#249のラベル作成も1回だけ通る", scenario_21_linear_record_comment_passes_without_snapshot_constraint),
    ("scenario_22_exec_deploy_release_and_direct_heredoc_and_slack_channel_pass", "シナリオ22: yt execでdeploy（GitHub Releaseの下書き公開）が1回だけ実行でき、SlackチャンネルID束縛とクォート付き$(cat <<'EOF')+2>&1も1回だけallowになる", scenario_22_exec_deploy_release_and_direct_heredoc_and_slack_channel_pass),
    ("scenario_23_aws_irreversible_ops_stop_and_pass_within_approved_scope", "シナリオ23: 戻せないAWS操作は未承認で止まり、読み取りは止まらず、承認範囲内の複数操作（分割・順不同・読み取り挟み）は聞き直しなしで通り、別リソース・別アカウント・別種類・handled後は止まる", scenario_23_aws_irreversible_ops_stop_and_pass_within_approved_scope),
]

failed = 0
for code_name, label, fn in SCENARIOS:
    try:
        ok, detail = fn()
    except Exception as exc:
        print(f"FAIL {code_name} — {label} [harness error: {exc}]")
        failed = 1
        continue
    print(f"{'ok  ' if ok else 'FAIL'} {code_name} — {label} ({detail})")
    failed = failed or (0 if ok else 1)

sys.exit(failed)
PY
