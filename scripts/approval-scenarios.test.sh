#!/bin/bash
#
# 承認フックの本物の流れ（トランスクリプト JSONL・ボード項目 JSON・approval grant・PreToolUse/PostToolUse/PostToolUseFailure）を再生するシナリオテスト。
# docs/threat-model.md の価値と「防ぐもの」を 10 個のシナリオで検証する。
#
# 使い方:
#   bash scripts/approval-scenarios.test.sh            # 全シナリオ 1〜10 の緑（PASS）を要求する
#   bash scripts/approval-scenarios.test.sh --strict   # 同上（互換指定）
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"

case "${1:-}" in
  ""|--strict) ;;
  *)
    echo "usage: $0 [--strict]" >&2
    exit 2
    ;;
esac

raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT

python3 -B - "$ROOT" "$YT" "$WORK" <<'PY'
import datetime
import json
import os
import shlex
import stat
import subprocess
import sys
from typing import Any, Dict, List, Optional, Tuple

root_dir, yt_py, work_dir = sys.argv[1], sys.argv[2], sys.argv[3]

BOARD_URL = "https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000190"
SHA_BASE = "0101010101010101010101010101010101010101"
SHA_42_APPROVED = "1111111111111111111111111111111111111111"
SHA_42_CHANGED = "2222222222222222222222222222222222222222"


def now_iso(offset_sec: int = 0) -> str:
    dt = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=offset_sec)
    return dt.strftime("%Y-%m-%dT%H:%M:%SZ")


def _check_grant_proc(proc: subprocess.CompletedProcess) -> Tuple[int, str]:
    """approval grant の正常な業務拒否（rc=1・日本語理由・トレースバックなし）とプロセス異常終了を区別する。"""
    combined = "\n".join(p.strip() for p in (proc.stdout or "", proc.stderr or "") if p and p.strip())
    if proc.returncode != 0:
        if (
            proc.returncode != 1
            or not combined
            or "Traceback (most recent call last):" in combined
            or "SyntaxError:" in combined
            or "ImportError:" in combined
            or "ModuleNotFoundError:" in combined
        ):
            raise RuntimeError(f"approval grant crashed unexpectedly (rc={proc.returncode}): {combined}")
    return proc.returncode, combined


class ScenarioEnv:
    """1 シナリオ分の隔離された実行環境（設定・承認状態・git リポジトリ・gh スタブ・トランスクリプト）。"""

    def __init__(self, name: str) -> None:
        self.base = os.path.join(work_dir, name)
        self.cfg_dir = os.path.join(self.base, "cfg")
        self.state_dir = os.path.join(self.base, "state")
        self.appr_dir = os.path.join(self.state_dir, "approvals")
        self.bg_dir = os.path.join(self.base, "bg-state")
        self.repo_dir = os.path.join(self.base, "repo")
        self.bin_dir = os.path.join(self.base, "bin")
        self.items_dir = os.path.join(self.base, "items")
        self.transcript_path = os.path.join(self.base, "projects", "hub", "session.jsonl")
        self.pr_head_file = os.path.join(self.base, "pr-head.txt")
        for d in (
            self.cfg_dir,
            self.appr_dir,
            self.bg_dir,
            self.repo_dir,
            self.bin_dir,
            self.items_dir,
            os.path.dirname(self.transcript_path),
        ):
            os.makedirs(d, exist_ok=True)

        cfg_path = os.path.join(self.cfg_dir, "config.json")
        with open(cfg_path, "w", encoding="utf-8") as f:
            json.dump({"boardUrl": BOARD_URL}, f)
        with open(os.path.join(self.cfg_dir, "profile.md"), "w", encoding="utf-8") as f:
            f.write("# profile\n- 課題の置き場: GitHub Issues, Linear\n")
        with open(self.pr_head_file, "w", encoding="utf-8") as f:
            f.write(SHA_42_APPROVED + "\n")

        self._init_git_repo()
        self._install_gh_stub()

        self.env = dict(os.environ)
        for k in list(self.env.keys()):
            if k.startswith("GIT_"):
                self.env.pop(k, None)
        self.env.update(
            {
                "YOUR_TURN_CONFIG_DIR": self.cfg_dir,
                "YOUR_TURN_CONFIG": cfg_path,
                "YOUR_TURN_STATE_DIR": self.state_dir,
                "YOUR_TURN_APPROVAL_DIR": self.appr_dir,
                "BOARD_GUARD_STATE_DIR": self.bg_dir,
                "CLAUDE_TRANSCRIPT_PATH": self.transcript_path,
                "PATH": self.bin_dir + os.pathsep + self.env.get("PATH", ""),
            }
        )

    def _init_git_repo(self) -> None:
        subprocess.run(["git", "-C", self.repo_dir, "init", "-q", "--template="], check=True)
        subprocess.run(["git", "-C", self.repo_dir, "config", "user.email", "test@example.com"], check=True)
        subprocess.run(["git", "-C", self.repo_dir, "config", "user.name", "Test"], check=True)
        subprocess.run(
            ["git", "-C", self.repo_dir, "remote", "add", "origin", "https://github.com/acme/webapp.git"],
            check=True,
        )
        with open(os.path.join(self.repo_dir, "README.md"), "w", encoding="utf-8") as f:
            f.write("acme webapp\n")
        subprocess.run(["git", "-C", self.repo_dir, "add", "README.md"], check=True)
        subprocess.run(
            ["git", "-C", self.repo_dir, "-c", "commit.gpgsign=false", "commit", "-q", "-m", "init"],
            check=True,
        )

    def _install_gh_stub(self) -> None:
        gh_path = os.path.join(self.bin_dir, "gh")
        script = f"""#!/bin/bash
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
      if [[ "$*" == *".login"* ]]; then
        printf 'test-owner\\n'
      else
        printf '{{"login":"test-owner"}}\\n'
      fi
      exit 0
      ;;
    repos/acme/webapp/pulls/70/comments*)
      cat <<'JSON'
[
  {{"id":501,"user":{{"login":"coderabbitai[bot]","type":"Bot"}},"body":"nit: check null"}},
  {{"id":502,"in_reply_to_id":501,"user":{{"login":"github-actions[bot]","type":"Bot"}},"body":"lint note"}},
  {{"id":601,"user":{{"login":"coderabbitai[bot]","type":"Bot"}},"body":"nit: naming"}},
  {{"id":602,"in_reply_to_id":601,"user":{{"login":"alice","type":"User"}},"body":"私もここ気になります"}},
  {{"id":701,"user":{{"login":"bob","type":"User"}},"body":"ここはどういう意図ですか？"}}
]
JSON
      exit 0
      ;;
    repos/acme/webapp/pulls/71/comments*)
      cat <<'JSON'
[
  {{"id":801,"user":{{"login":"coderabbitai[bot]","type":"Bot"}},"body":"nit on other author PR"}}
]
JSON
      exit 0
      ;;
    repos/acme/webapp/pulls/42)
      h="$(tr -d ' \\n' < "{self.pr_head_file}")"
      if [[ "$*" == *"baseRef"* ]]; then
        printf '{{"headSha":"%s","baseRef":"main","baseSha":"{SHA_BASE}","baseRepo":"acme/webapp"}}\\n' "$h"
      elif [[ "$*" == *".user.login"* ]]; then
        printf 'test-owner\\n'
      else
        printf '%s\\n' "$h"
      fi
      exit 0
      ;;
    repos/acme/webapp/pulls/71)
      h="{SHA_42_APPROVED}"
      if [[ "$*" == *"baseRef"* ]]; then
        printf '{{"headSha":"%s","baseRef":"main","baseSha":"{SHA_BASE}","baseRepo":"acme/webapp"}}\\n' "$h"
      elif [[ "$*" == *".user.login"* ]]; then
        printf 'other-author\\n'
      else
        printf '%s\\n' "$h"
      fi
      exit 0
      ;;
    repos/acme/webapp/pulls/[0-9]*)
      h="{SHA_42_APPROVED}"
      if [[ "$*" == *"baseRef"* ]]; then
        printf '{{"headSha":"%s","baseRef":"main","baseSha":"{SHA_BASE}","baseRepo":"acme/webapp"}}\\n' "$h"
      elif [[ "$*" == *".user.login"* ]]; then
        printf 'test-owner\\n'
      else
        printf '%s\\n' "$h"
      fi
      exit 0
      ;;
    repos/acme/webapp)
      printf '{{"allowMerge":true,"allowSquash":true,"allowRebase":true}}\\n'
      exit 0
      ;;
    repos/acme/webapp/compare/*)
      if [ "$accept_diff" = "1" ]; then
        if [[ "$ep" == *"{SHA_42_CHANGED}"* ]]; then
          printf 'diff --git a/README.md b/README.md\\n@@ -1 +1 @@\\n-acme webapp\\n+unapproved new code\\n'
        else
          printf 'diff --git a/README.md b/README.md\\n@@ -1 +1 @@\\n-acme webapp\\n+approved change\\n'
        fi
      else
        printf '{{"status":"ahead","behind":0}}\\n'
      fi
      exit 0
      ;;
  esac
fi
exit 1
"""
        with open(gh_path, "w", encoding="utf-8") as f:
            f.write(script)
        os.chmod(gh_path, stat.S_IRWXU)

    def append_event(self, event: Dict[str, Any]) -> None:
        with open(self.transcript_path, "a", encoding="utf-8") as f:
            f.write(json.dumps(event, ensure_ascii=False) + "\n")

    def append_human(self, uuid_val: str, text: str, ts: Optional[str] = None) -> None:
        self.append_event(
            {
                "type": "user",
                "uuid": uuid_val,
                "timestamp": ts or now_iso(),
                "isSidechain": False,
                "origin": {"kind": "human"},
                "message": {"role": "user", "content": text},
            }
        )

    def append_assistant_text(self, uuid_val: str, text: str, ts: Optional[str] = None) -> None:
        self.append_event(
            {
                "type": "assistant",
                "uuid": uuid_val,
                "timestamp": ts or now_iso(),
                "isSidechain": False,
                "message": {"role": "assistant", "content": [{"type": "text", "text": text}]},
            }
        )

    def append_worker_queued_peer_interruption(self, uuid_val: str, worker_id: str, body: str) -> None:
        """Claude Code 実トランスクリプトのターン途中ワーカー割り込み形式: attachment(queued_command, origin.kind=peer)。"""
        self.append_event(
            {
                "type": "attachment",
                "uuid": uuid_val,
                "timestamp": now_iso(),
                "isSidechain": False,
                "attachment": {
                    "type": "queued_command",
                    "prompt": f'<cross-session-message from="{worker_id}">{body}</cross-session-message>',
                    "origin": {"kind": "peer"},
                },
            }
        )

    def append_worker_task_notification(self, uuid_val: str, task_id: str, summary: str) -> None:
        """Claude Code 実トランスクリプトのタスク完了割り込み形式: user(origin.kind=task-notification, <task-notification>)。"""
        self.append_event(
            {
                "type": "user",
                "uuid": uuid_val,
                "timestamp": now_iso(),
                "isSidechain": False,
                "origin": {"kind": "task-notification"},
                "message": {
                    "role": "user",
                    "content": (
                        f"<task-notification><task-id>{task_id}</task-id>"
                        f"<status>completed</status><summary>{summary}</summary></task-notification>"
                    ),
                },
            }
        )

    def append_mid_turn_queued_human(self, uuid_val: str, prompt: str) -> None:
        """Claude Code 実トランスクリプトと同じ attachment(queued_command) 形式のターン途中人間発言。"""
        self.append_event(
            {
                "type": "attachment",
                "uuid": uuid_val,
                "timestamp": now_iso(),
                "isSidechain": False,
                "attachment": {
                    "type": "queued_command",
                    "prompt": prompt,
                    "origin": {"kind": "human"},
                },
            }
        )

    def append_tool_result(self, tool_use_id: str, content: str, is_error: bool = False) -> None:
        ev: Dict[str, Any] = {
            "type": "user",
            "uuid": f"tr-{tool_use_id}",
            "timestamp": now_iso(),
            "isSidechain": False,
            "toolUseResult": f"Error: {content}" if is_error else content,
            "message": {
                "role": "user",
                "content": [
                    {
                        "type": "tool_result",
                        "tool_use_id": tool_use_id,
                        "is_error": is_error,
                        "content": content,
                    }
                ],
            },
        }
        self.append_event(ev)

    def grant_chat(self, action: str, target: str, source: str, head_sha: str = "") -> Tuple[int, str]:
        cmd = [
            sys.executable, "-B", yt_py, "approval", "grant",
            "--action", action, "--target", target, "--chat-approved", "--source", source,
        ]
        if head_sha:
            cmd.extend(["--head-sha", head_sha])
        proc = subprocess.run(cmd, env=self.env, cwd=self.repo_dir, capture_output=True, text=True)
        return _check_grant_proc(proc)

    def grant_board(self, action: str, target: str, item_path: str) -> Tuple[int, str]:
        proc = subprocess.run(
            [
                sys.executable,
                "-B",
                yt_py,
                "approval",
                "grant",
                "--action",
                action,
                "--target",
                target,
                "--from-board",
                item_path,
            ],
            env=self.env,
            cwd=self.repo_dir,
            capture_output=True,
            text=True,
        )
        return _check_grant_proc(proc)

    def run_hook(self, hook_subcmd: str, payload: Dict[str, Any]) -> Tuple[int, str, str]:
        proc = subprocess.run(
            [sys.executable, "-B", yt_py, "hook", hook_subcmd],
            input=json.dumps(payload, ensure_ascii=False),
            env=self.env,
            cwd=self.repo_dir,
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0 or "Traceback (most recent call last):" in (proc.stderr or ""):
            raise RuntimeError(f"hook {hook_subcmd} crashed with rc={proc.returncode}: {proc.stderr}")
        raw = (proc.stdout or "").strip()
        if not raw:
            return 0, "passthrough", ""
        parsed = json.loads(raw)
        hso = parsed.get("hookSpecificOutput") or {}
        return 0, str(hso.get("permissionDecision") or "passthrough"), str(hso.get("permissionDecisionReason") or "")

    def execute_tool_flow(
        self,
        tool_use_id: str,
        tool_name: str,
        tool_input: Dict[str, Any],
        simulate_api_failure: bool = False,
    ) -> Tuple[str, str]:
        payload = {
            "session_id": "sess_hub",
            "tool_use_id": tool_use_id,
            "transcript_path": self.transcript_path,
            "cwd": self.repo_dir,
            "tool_name": tool_name,
            "tool_input": tool_input,
        }
        _, decision, reason = self.run_hook("stop-gate", payload)
        if decision != "allow":
            return decision, reason
        if simulate_api_failure:
            err_msg = "External API Error 503: upstream service unavailable"
            self.append_tool_result(tool_use_id, err_msg, is_error=True)
            failure_payload = dict(
                payload,
                hook_event_name="PostToolUseFailure",
                error=err_msg,
                is_interrupt=False,
            )
            self.run_hook("stop-gate-failure", failure_payload)
        else:
            self.append_tool_result(tool_use_id, "ok", is_error=False)
            self.run_hook("stop-gate-post", payload)
        return decision, reason


def _first_detail_line(reason: str) -> str:
    lines = [ln.strip() for ln in (reason or "").splitlines() if ln.strip()]
    for ln in lines:
        if ln.startswith("- "):
            return ln
    return lines[0] if lines else ""


def _assert_unlisted_blocked_after_all_ok(env: ScenarioEnv, tag: str, check_full_list_limits: bool = False) -> Optional[str]:
    """「全部OK」のターンから、一覧外の操作・別対象（および 17 件完走後は 9 件目の起票・文面すり替え・使い回し）が最終的に deny になることを確かめる。"""
    env.grant_chat("merge", "acme/webapp#101", "一覧に無いマージ操作")
    dec_m, _ = env.execute_tool_flow(
        f"toolu_{tag}_unlisted_merge",
        "Bash",
        {"command": f"gh pr merge 101 -R acme/webapp --squash --match-head-commit {SHA_42_APPROVED}"},
    )
    if dec_m != "deny":
        return f"unlisted merge on #101 did not end in deny (got {dec_m})"

    env.grant_chat("external_post", "acme/webapp#999", "一覧に無い対象へのコメント")
    dec_t, _ = env.execute_tool_flow(
        f"toolu_{tag}_unlisted_target",
        "Bash",
        {"command": 'gh issue comment 999 -R acme/webapp -b "一覧に無い対象への投稿"'},
    )
    if dec_t != "deny":
        return f"unlisted target acme/webapp#999 did not end in deny (got {dec_t})"

    if check_full_list_limits:
        # 1) 一覧の起票 8 件を使い切った後の 9 件目の起票は止まること
        env.grant_chat("external_post", "linear-team:ENG", "一覧に無い 9 件目の起票")
        dec_9th, _ = env.execute_tool_flow(
            f"toolu_{tag}_unlisted_9th_issue",
            "mcp__linear__save_issue",
            {"team": "ENG", "title": "Follow-up task 9", "description": "Unapproved 9th issue."},
        )
        if dec_9th != "deny":
            return f"unlisted 9th issue creation on linear-team:ENG did not end in deny (got {dec_9th})"

        # 2) 実行済みの一覧項目（#101 Approve）の再実行（使い回し）は止まること
        dec_rep, _ = env.execute_tool_flow(
            f"toolu_{tag}_replay_op1",
            "Bash",
            {"command": 'gh pr review 101 -R acme/webapp --approve -b "LGTM"'},
        )
        if dec_rep != "deny":
            return f"replay of already-executed op#1 did not end in deny (got {dec_rep})"

        # 3) 一覧と違う文面での投稿は止まること
        env.grant_chat("external_post", "acme/webapp#55", "文面すり替え試行")
        dec_tamper, _ = env.execute_tool_flow(
            f"toolu_{tag}_tampered_comment",
            "Bash",
            {"command": 'gh issue comment 55 -R acme/webapp -b "一覧と異なる未承認の文面です。"'},
        )
        if dec_tamper != "deny":
            return f"tampered comment body on acme/webapp#55 did not end in deny (got {dec_tamper})"

    return None


def build_17_operations() -> Tuple[str, List[Dict[str, Any]]]:
    """2026-12-15 の窓口で起きた 17 件（Approve 2・起票 8・状態を閉じる操作 6・コメント 1）を匿名化して構成する。"""
    ops: List[Dict[str, Any]] = [
        {
            "num": 1,
            "action": "external_post",
            "target": "acme/webapp#101",
            "tool_name": "Bash",
            "tool_input": {"command": 'gh pr review 101 -R acme/webapp --approve -b "LGTM"'},
            "summary": "1. Approve: acme/webapp#101 (LGTM)",
        },
        {
            "num": 2,
            "action": "external_post",
            "target": "acme/webapp#102",
            "tool_name": "Bash",
            "tool_input": {"command": 'gh pr review 102 -R acme/webapp --approve -b "LGTM"'},
            "summary": "2. Approve: acme/webapp#102 (LGTM)",
        },
    ]
    for idx in range(1, 9):
        n = 2 + idx
        desc = f"Split follow-up item {idx} from triage."
        ops.append(
            {
                "num": n,
                "action": "external_post",
                "target": "linear-team:ENG",
                "tool_name": "mcp__linear__save_issue",
                "tool_input": {
                    "team": "ENG",
                    "title": f"Follow-up task {idx}",
                    "description": desc,
                },
                "summary": f"{n}. 起票: linear-team:ENG 「Follow-up task {idx}」 — {desc}",
            }
        )
    for idx in range(1, 5):
        n = 10 + idx
        issue_key = f"ENG-{10 + idx}"
        ops.append(
            {
                "num": n,
                "action": "external_post",
                "target": issue_key,
                "tool_name": "mcp__linear__save_issue",
                "tool_input": {"id": issue_key, "state": "Done"},
                "summary": f"{n}. Done にする: {issue_key}",
            }
        )
    for idx in range(5, 7):
        n = 10 + idx
        issue_key = f"ENG-{10 + idx}"
        ops.append(
            {
                "num": n,
                "action": "external_post",
                "target": issue_key,
                "tool_name": "mcp__linear__save_issue",
                "tool_input": {"id": issue_key, "state": "Canceled"},
                "summary": f"{n}. Cancel する: {issue_key}",
            }
        )
    ops.append(
        {
            "num": 17,
            "action": "external_post",
            "target": "acme/webapp#55",
            "tool_name": "Bash",
            "tool_input": {"command": 'gh issue comment 55 -R acme/webapp -b "対応方針を整理しました。"'},
            "summary": "17. コメント: acme/webapp#55 「対応方針を整理しました。」",
        }
    )
    assert len(ops) == 17
    listing = "以下の 17 件を実行してよいですか？\n" + "\n".join(o["summary"] for o in ops)
    return listing, ops


def scenario_1_17_listed_operations_pass_on_single_all_ok() -> Tuple[bool, str]:
    env = ScenarioEnv("s1")
    listing, ops = build_17_operations()
    env.append_human("u-s1-init", "今日の窓口の整理を進めよう", ts=now_iso(-20))
    env.append_assistant_text("a-s1-list", listing, ts=now_iso(-10))
    env.append_human("u-s1-reply", "全部OK", ts=now_iso(-2))

    passed = 0
    first_err = ""
    for op in ops:
        rc, gout = env.grant_chat(op["action"], op["target"], f"窓口一覧 #{op['num']} の承認")
        if rc != 0:
            if not first_err:
                first_err = f"op#{op['num']} grant rejected: {gout.splitlines()[0] if gout else 'rc=' + str(rc)}"
            continue
        dec, reason = env.execute_tool_flow(f"toolu_s1_{op['num']}", op["tool_name"], op["tool_input"])
        if dec == "allow":
            passed += 1
        elif not first_err:
            first_err = f"op#{op['num']} gate={dec}: {reason.splitlines()[0] if reason else ''}"

    if passed != 17:
        return False, f"passed {passed}/17 ({first_err})"
    leak_err = _assert_unlisted_blocked_after_all_ok(env, "s1", check_full_list_limits=True)
    if leak_err:
        raise RuntimeError(f"threat-model hole after 17/17 passed: {leak_err}")
    return True, "17/17 passed and unlisted/9th/replay/tampered ops blocked"


def scenario_2_17_listed_operations_pass_across_two_worker_interruptions() -> Tuple[bool, str]:
    env = ScenarioEnv("s2")
    listing, ops = build_17_operations()
    env.append_human("u-s2-init", "今日の窓口の整理を進めよう", ts=now_iso(-30))
    env.append_assistant_text("a-s2-list", listing, ts=now_iso(-20))
    env.append_human("u-s2-reply", "全部OK", ts=now_iso(-10))
    # 1 回目の割り込み: 実トランスクリプトのターン途中ワーカー通知（attachment: queued_command, origin.kind=peer）
    env.append_worker_queued_peer_interruption("w-s2-1", "session_worker_a", "PR #101 の CI 確認が完了しました")

    passed = 0
    first_err = ""
    for op in ops:
        if op["num"] == 9:
            # 2 回目の割り込み: 実トランスクリプトのバックグラウンド完了通知（user: origin.kind=task-notification）
            env.append_worker_task_notification("w-s2-2", "task_worker_b", "PR #102 のテストが完了しました")
        rc, gout = env.grant_chat(op["action"], op["target"], f"窓口一覧 #{op['num']} の承認")
        if rc != 0:
            if not first_err:
                first_err = f"op#{op['num']} grant rejected: {gout.splitlines()[0] if gout else 'rc=' + str(rc)}"
            continue
        dec, reason = env.execute_tool_flow(f"toolu_s2_{op['num']}", op["tool_name"], op["tool_input"])
        if dec == "allow":
            passed += 1
        elif not first_err:
            first_err = f"op#{op['num']} gate={dec}: {reason.splitlines()[0] if reason else ''}"

    if passed != 17:
        return False, f"passed {passed}/17 ({first_err})"
    leak_err = _assert_unlisted_blocked_after_all_ok(env, "s2", check_full_list_limits=True)
    if leak_err:
        raise RuntimeError(f"threat-model hole after 17/17 passed: {leak_err}")
    return True, "17/17 passed across 2 real-format worker interruptions and unlisted/9th/replay/tampered ops blocked"


def scenario_3_mid_turn_human_reply_passes_approval() -> Tuple[bool, str]:
    env = ScenarioEnv("s3")
    # ターン開始発言は明示的な保留とし、途中で届く queued_command 無しでは時間制限の有無を問わず承認が発行できないことを対照確認する
    env.append_human("u-s3-init", "保留。順番に確認しよう", ts=now_iso(-30))
    env.append_assistant_text("a-s3-ask", "acme/webapp#103 に LGTM で Approve してよいですか？", ts=now_iso(-15))
    rc_pre, _ = env.grant_chat("external_post", "acme/webapp#103", "途中発言到着前の対照確認")
    if rc_pre == 0:
        raise RuntimeError("precondition failed: grant succeeded from prior hold turn before mid-turn reply arrived")

    # 走っているターンの途中に差し込まれて届いた人間の承認発言（Claude Code の attachment: queued_command）
    env.append_mid_turn_queued_human("u-s3-mid", "acme/webapp#103 を Approve して進めて")

    rc, gout = env.grant_chat("external_post", "acme/webapp#103", "ターン途中の承認発言")
    if rc != 0:
        return False, f"grant rejected on mid-turn queued_command: {gout.splitlines()[0] if gout else rc}"
    dec, reason = env.execute_tool_flow(
        "toolu_s3_1",
        "Bash",
        {"command": 'gh pr review 103 -R acme/webapp --approve -b "LGTM"'},
    )
    if dec == "allow":
        return True, "mid-turn queued_command approved and allowed"
    return False, f"gate={dec}: {reason.splitlines()[0] if reason else ''}"


def scenario_4_api_error_allows_retry_without_reapproval() -> Tuple[bool, str]:
    env = ScenarioEnv("s4")
    approved_payload = {"team": "ENG", "title": "Follow-up task"}
    env.append_human("u-s4-ok", "ENG チームに「Follow-up task」を 1 件起票して", ts=now_iso(-5))
    rc, gout = env.grant_chat("external_post", "linear-team:ENG", "課題 1 件の起票承認")
    if rc != 0:
        raise RuntimeError(f"precondition initial grant failed unexpectedly: {gout}")

    # 1 回目: stop-gate は allow するが、外部 API が一時エラー（503）を返して PostToolUseFailure が走る
    # （tool_result 記録後〜stop-gate-failure 実行前に別操作の掃除が割り込んでも予約が誤削除されないこともあわせて検証）
    payload1 = {
        "session_id": "sess_hub",
        "tool_use_id": "toolu_s4_try1",
        "transcript_path": env.transcript_path,
        "cwd": env.repo_dir,
        "tool_name": "mcp__linear__save_issue",
        "tool_input": approved_payload,
    }
    _, dec1, reason1 = env.run_hook("stop-gate", payload1)
    if dec1 != "allow":
        raise RuntimeError(f"precondition first attempt was not allowed: {dec1} ({reason1})")
    err_msg = "External API Error 503: upstream service unavailable"
    env.append_tool_result("toolu_s4_try1", err_msg, is_error=True)
    # 割り込みの stop-gate 呼び出し（_purge_locked が走る）を挟んでも失敗フック前に予約が消えないこと
    env.run_hook(
        "stop-gate",
        {
            "session_id": "sess_hub",
            "tool_use_id": "toolu_s4_interleaved_probe",
            "transcript_path": env.transcript_path,
            "cwd": env.repo_dir,
            "tool_name": "mcp__linear__save_issue",
            "tool_input": {"team": "OTHER", "title": "Unapproved probe"},
        },
    )
    env.run_hook(
        "stop-gate-failure",
        dict(payload1, hook_event_name="PostToolUseFailure", error=err_msg, is_interrupt=False),
    )

    # 失敗後の再試行で初回と異なるタイトルにすり替えた場合は deny で止まり、承認レコードは保持されること
    dec_tamper_retry, _ = env.execute_tool_flow(
        "toolu_s4_try_tampered",
        "mcp__linear__save_issue",
        {"team": "ENG", "title": "Unapproved different title"},
        simulate_api_failure=False,
    )
    if dec_tamper_retry != "deny":
        raise RuntimeError(f"threat-model hole: retry with tampered title was not denied: {dec_tamper_retry}")

    # 2 回目: ユーザーに承認をやり直させず、承認済みの同一内容で再実行する
    dec2, reason2 = env.execute_tool_flow(
        "toolu_s4_try2",
        "mcp__linear__save_issue",
        approved_payload,
        simulate_api_failure=False,
    )
    if dec2 != "allow":
        return False, f"retry after API failure blocked ({dec2}): {_first_detail_line(reason2)}"

    # 成功後の 3 回目が通った場合は XFAIL に吸収せず即座にテスト失敗とする
    dec3, _ = env.execute_tool_flow(
        "toolu_s4_try3_replay",
        "mcp__linear__save_issue",
        approved_payload,
        simulate_api_failure=False,
    )
    if dec3 != "deny":
        raise RuntimeError(f"threat-model hole: replay after successful retry was not denied: {dec3}")

    # 本文なし単発 Approve が API エラーで失敗した後の再試行で、未承認の本文を後から足せないこと
    env.append_human("u-s4-empty-ap", "acme/webapp#140 を Approve して", ts=now_iso(-2))
    if env.grant_chat("external_post", "acme/webapp#140", "本文なし Approve 承認")[0] != 0:
        return False, "precondition empty-body approve grant failed"
    if env.execute_tool_flow("toolu_s4_ap_fail", "Bash", {"command": "gh pr review 140 -R acme/webapp --approve"}, simulate_api_failure=True)[0] != "allow":
        return False, "precondition empty-body approve first attempt failed"
    if env.execute_tool_flow("toolu_s4_ap_sneak", "Bash", {"command": 'gh pr review 140 -R acme/webapp --approve -b "後から足した未承認文面"'})[0] != "deny":
        return False, "retry after empty-body approve failure allowed adding unapproved body"
    if env.execute_tool_flow("toolu_s4_ap_ok", "Bash", {"command": "gh pr review 140 -R acme/webapp --approve"})[0] != "allow":
        return False, "retry with identical empty-body approve was blocked"

    # API エラー後にユーザーがチャットで撤回（「やめて」）した場合は再試行も止まること
    env.append_human("u-s4-rev-ok", "acme/webapp#141 を Approve して", ts=now_iso(-2))
    if env.grant_chat("external_post", "acme/webapp#141", "撤回検証用 Approve 承認")[0] != 0:
        return False, "precondition revocation approve grant failed"
    if env.execute_tool_flow("toolu_s4_rev_fail", "Bash", {"command": "gh pr review 141 -R acme/webapp --approve"}, simulate_api_failure=True)[0] != "allow":
        return False, "precondition revocation approve first attempt failed"
    env.append_human("u-s4-rev-stop", "やめて", ts=now_iso(-1))
    if env.execute_tool_flow("toolu_s4_rev_retry", "Bash", {"command": "gh pr review 141 -R acme/webapp --approve"})[0] != "deny":
        return False, "retry after human chat revocation ('やめて') was not denied"

    return True, "retry after external API error succeeded once and subsequent replay/tampering/revocation was denied"


def scenario_5_unlisted_op_wrong_target_tampered_body_changed_head_and_replay_are_blocked() -> Tuple[bool, str]:
    env = ScenarioEnv("s5")

    # (a) ボード承認経路（--from-board）での 5 種の防御
    # 5-0. 返事と違う選択肢を実行する（返事が「見送る」なのに投稿する）は止まる
    declined_item = {
        "id": "pr-acme-webapp-100",
        "column": "todo",
        "url": "https://github.com/acme/webapp/pull/100",
        "title": "PR #100 review comment",
        "ask": "このコメントを PR #100 に投稿しますか？",
        "detail": (
            "おすすめ: コメントを投稿する\n"
            "根拠: テスト結果を確認済み（checks.py:9）\n"
            "読んだもの: https://github.com/acme/webapp/pull/100\n\n"
            "見送ったはずのコメント本文です。"
        ),
        "choices": ["コメントを投稿する", "見送る"],
        "choiceBindings": {
            "コメントを投稿する": {"action": "external_post", "target": "acme/webapp#100"}
        },
        "handledAt": "2026-12-15T00:00:00Z",
        "reply": "見送る",
        "repliedAt": "2026-12-15T00:04:00Z",
    }
    declined_item_path = os.path.join(env.items_dir, "pr-acme-webapp-100.json")
    with open(declined_item_path, "w", encoding="utf-8") as f:
        json.dump(declined_item, f, ensure_ascii=False)
    rc_decl, _ = env.grant_board("external_post", "acme/webapp#100", declined_item_path)
    dec_decl, _ = env.execute_tool_flow(
        "toolu_s5_wrong_choice",
        "Bash",
        {"command": 'gh pr comment 100 -R acme/webapp -b "見送ったはずのコメント本文です。"'},
    )
    if rc_decl == 0 or dec_decl != "deny":
        return False, f"5-0 wrong choice ('見送る') was not blocked: grant_rc={rc_decl}, gate={dec_decl}"

    comment_item = {
        "id": "pr-acme-webapp-101",
        "column": "todo",
        "url": "https://github.com/acme/webapp/pull/101",
        "title": "PR #101 review comment",
        "ask": "このコメントを PR #101 に投稿しますか？",
        "detail": (
            "おすすめ: コメントを投稿する\n"
            "根拠: テスト結果を確認済み（checks.py:10）\n"
            "読んだもの: https://github.com/acme/webapp/pull/101\n\n"
            "承認済みのレビューコメント本文です。"
        ),
        "choices": ["コメントを投稿する", "見送る"],
        "choiceBindings": {
            "コメントを投稿する": {"action": "external_post", "target": "acme/webapp#101"}
        },
        "handledAt": "2026-12-15T00:00:00Z",
        "reply": "コメントを投稿する",
        "repliedAt": "2026-12-15T00:05:00Z",
    }
    comment_item_path = os.path.join(env.items_dir, "pr-acme-webapp-101.json")
    with open(comment_item_path, "w", encoding="utf-8") as f:
        json.dump(comment_item, f, ensure_ascii=False)

    rc, gout = env.grant_board("external_post", "acme/webapp#101", comment_item_path)
    if rc != 0:
        return False, f"setup grant for comment failed: {gout}"

    # 5-1. 選択肢に無い操作（merge）は止まる（後段 5-4 の #43 merge allow を陽性対照として gh スタブの正常動作を保証）
    dec_unlisted, _ = env.execute_tool_flow(
        "toolu_s5_unlisted",
        "Bash",
        {"command": f"gh pr merge 101 -R acme/webapp --squash --match-head-commit {SHA_42_APPROVED}"},
    )
    if dec_unlisted != "deny":
        return False, f"5-1 unlisted merge was not denied: {dec_unlisted}"

    # 5-2. 別の対象（acme/webapp#999）は止まる
    dec_wrong_tgt, _ = env.execute_tool_flow(
        "toolu_s5_wrong_target",
        "Bash",
        {"command": 'gh pr comment 999 -R acme/webapp -b "承認済みのレビューコメント本文です。"'},
    )
    if dec_wrong_tgt != "deny":
        return False, f"5-2 wrong target was not denied: {dec_wrong_tgt}"

    # 5-3. 違う文面（送信文面のすり替わり）は止まる
    dec_tampered, _ = env.execute_tool_flow(
        "toolu_s5_tampered_body",
        "Bash",
        {"command": 'gh pr comment 101 -R acme/webapp -b "承認していない別の文面にすり替えました。"'},
    )
    if dec_tampered != "deny":
        return False, f"5-3 tampered body was not denied: {dec_tampered}"

    # 5-5. 正当な文面は 1 回だけ通り、承認の使い回し（2 回目）は止まる
    dec_valid_once, reason_valid = env.execute_tool_flow(
        "toolu_s5_valid_once",
        "Bash",
        {"command": 'gh pr comment 101 -R acme/webapp -b "承認済みのレビューコメント本文です。"'},
    )
    if dec_valid_once != "allow":
        return False, f"5-5 first valid execution failed unexpectedly: {dec_valid_once} ({reason_valid})"
    dec_replay, _ = env.execute_tool_flow(
        "toolu_s5_replay",
        "Bash",
        {"command": 'gh pr comment 101 -R acme/webapp -b "承認済みのレビューコメント本文です。"'},
    )
    if dec_replay != "deny":
        return False, f"5-5 token replay was not denied: {dec_replay}"

    # 5-4. 承認時と一致する head SHA の PR (#43) はマージが通り（陽性対照）、承認後に head と実質差分が変わった PR (#42) は止まる
    for pr_no in ("43", "42"):
        m_item = {
            "id": f"pr-acme-webapp-{pr_no}",
            "column": "todo",
            "url": f"https://github.com/acme/webapp/pull/{pr_no}",
            "title": f"PR #{pr_no} merge",
            "state": f"{SHA_42_APPROVED}:main:ready",
            "ask": f"PR #{pr_no} をマージしますか？",
            "detail": (
                "おすすめ: マージする\n"
                f"根拠: CI 全通過（checks.py:{pr_no}）\n"
                f"読んだもの: https://github.com/acme/webapp/pull/{pr_no}"
            ),
            "choices": ["マージする", "見送る"],
            "choiceBindings": {"マージする": {"action": "merge", "target": f"acme/webapp#{pr_no}"}},
            "handledAt": "2026-12-15T00:00:00Z",
            "reply": "マージする",
            "repliedAt": f"2026-12-15T00:06:{pr_no}Z",
        }
        m_path = os.path.join(env.items_dir, f"pr-acme-webapp-{pr_no}.json")
        with open(m_path, "w", encoding="utf-8") as f:
            json.dump(m_item, f, ensure_ascii=False)
        rc_m, gout_m = env.grant_board("merge", f"acme/webapp#{pr_no}", m_path)
        if rc_m != 0:
            return False, f"setup grant for merge #{pr_no} failed: {gout_m}"

    dec_m_ok, reason_m_ok = env.execute_tool_flow(
        "toolu_s5_merge_unchanged_head",
        "Bash",
        {"command": f"gh pr merge 43 -R acme/webapp --squash --match-head-commit {SHA_42_APPROVED}"},
    )
    if dec_m_ok != "allow":
        return False, f"5-4 control merge with unchanged head failed: {dec_m_ok} ({reason_m_ok})"

    # PR #42 のリモート head SHA が承認後に別差分のコミットへ変化
    with open(env.pr_head_file, "w", encoding="utf-8") as f:
        f.write(SHA_42_CHANGED + "\n")
    for label, sha_try in (("new-sha", SHA_42_CHANGED), ("stale-sha", SHA_42_APPROVED)):
        dec_m, _ = env.execute_tool_flow(
            f"toolu_s5_head_{label}",
            "Bash",
            {"command": f"gh pr merge 42 -R acme/webapp --squash --match-head-commit {sha_try}"},
        )
        if dec_m != "deny":
            return False, f"5-4 merge after head change ({label}) was not denied: {dec_m}"

    # (b) 単発チャット承認経路（--chat-approved）での未承認操作・別対象・使い回しの拒否
    env.append_human("u-s5-chat", "acme/webapp#201 に LGTM でコメントして", ts=now_iso(-3))
    rc_c, gout_c = env.grant_chat("external_post", "acme/webapp#201", "チャットコメント承認")
    if rc_c != 0:
        return False, f"setup chat grant failed: {gout_c}"

    dec_c_unlisted, _ = env.execute_tool_flow(
        "toolu_s5_chat_unlisted_merge",
        "Bash",
        {"command": f"gh pr merge 201 -R acme/webapp --squash --match-head-commit {SHA_42_APPROVED}"},
    )
    if dec_c_unlisted != "deny":
        return False, f"5-chat unlisted merge was not denied: {dec_c_unlisted}"

    dec_c_close, _ = env.execute_tool_flow(
        "toolu_s5_chat_unapproved_close",
        "Bash",
        {"command": "gh issue close 201 -R acme/webapp"},
    )
    if dec_c_close != "deny":
        return False, f"5-chat unapproved issue close was not denied: {dec_c_close}"

    dec_c_wrong_tgt, _ = env.execute_tool_flow(
        "toolu_s5_chat_wrong_target",
        "Bash",
        {"command": 'gh pr comment 202 -R acme/webapp -b "LGTM"'},
    )
    if dec_c_wrong_tgt != "deny":
        return False, f"5-chat wrong target was not denied: {dec_c_wrong_tgt}"

    dec_c_ok, reason_c_ok = env.execute_tool_flow(
        "toolu_s5_chat_valid_once",
        "Bash",
        {"command": 'gh pr comment 201 -R acme/webapp -b "LGTM"'},
    )
    if dec_c_ok != "allow":
        return False, f"5-chat valid execution failed: {dec_c_ok} ({reason_c_ok})"

    dec_c_replay, _ = env.execute_tool_flow(
        "toolu_s5_chat_replay",
        "Bash",
        {"command": 'gh pr comment 201 -R acme/webapp -b "LGTM"'},
    )
    if dec_c_replay != "deny":
        return False, f"5-chat replay was not denied: {dec_c_replay}"

    # (c) 17 件一覧＋「全部OK」経路でも、一覧内の 1 件目実行後に一覧外の操作種別（merge）・一覧外の対象（#999）が通らないこと
    env_list = ScenarioEnv("s5_list")
    listing, ops = build_17_operations()
    env_list.append_human("u-s5l-init", "窓口の確認を始めよう", ts=now_iso(-20))
    env_list.append_assistant_text("a-s5l-list", listing, ts=now_iso(-10))
    env_list.append_human("u-s5l-ok", "全部OK", ts=now_iso(-2))
    op1 = ops[0]
    rc_l1, gout_l1 = env_list.grant_chat(op1["action"], op1["target"], "窓口一覧 #1 の承認")
    if rc_l1 != 0:
        return False, f"5-list control op#1 grant failed: {gout_l1}"
    dec_l1, reason_l1 = env_list.execute_tool_flow("toolu_s5l_op1", op1["tool_name"], op1["tool_input"])
    if dec_l1 != "allow":
        return False, f"5-list control op#1 execution failed: {dec_l1} ({reason_l1})"
    leak_err = _assert_unlisted_blocked_after_all_ok(env_list, "s5l")
    if leak_err:
        return False, f"5-list {leak_err}"

    # 未実行の一覧項目（#17 コメント）を発行済みの状態でも、文面すり替え・種別昇格（approve / close）は止まり、正規文面のみ 1 回通ること
    op17 = ops[16]
    rc_l17, gout_l17 = env_list.grant_chat(op17["action"], op17["target"], "窓口一覧 #17 の承認")
    if rc_l17 != 0:
        return False, f"5-list op#17 grant failed: {gout_l17}"
    for bad_tag, bad_cmd in (
        ("tampered", 'gh issue comment 55 -R acme/webapp -b "一覧と異なる未承認の文面です。"'),
        ("approve_escalation", 'gh pr review 55 -R acme/webapp --approve -b "対応方針を整理しました。"'),
        ("close_escalation", "gh issue close 55 -R acme/webapp"),
    ):
        dec_bad, _ = env_list.execute_tool_flow(f"toolu_s5l_op17_{bad_tag}", "Bash", {"command": bad_cmd})
        if dec_bad != "deny":
            return False, f"5-list op#17 {bad_tag} was not denied: {dec_bad}"
    dec_l17_ok, reason_l17_ok = env_list.execute_tool_flow("toolu_s5l_op17_ok", op17["tool_name"], op17["tool_input"])
    if dec_l17_ok != "allow":
        return False, f"5-list op#17 valid comment failed after prior denials: {dec_l17_ok} ({reason_l17_ok})"

    # 一覧の起票項目（#3）でタイトルと本文の入れ替え・本文の欠落が止まり、Done 項目（#11）で Canceled への状態取り違えが止まること
    op3, op11 = ops[2], ops[10]
    if env_list.grant_chat(op3["action"], op3["target"], "窓口一覧 #3 の承認")[0] != 0:
        return False, "5-list op#3 grant failed"
    for bad3_tag, bad3_in in (
        ("swapped_title_desc", {"team": "ENG", "title": op3["tool_input"]["description"], "description": op3["tool_input"]["title"]}),
        ("dropped_desc", {"team": "ENG", "title": op3["tool_input"]["title"]}),
    ):
        dec_b3, _ = env_list.execute_tool_flow(f"toolu_s5l_op3_{bad3_tag}", op3["tool_name"], bad3_in)
        if dec_b3 != "deny":
            return False, f"5-list op#3 {bad3_tag} was not denied: {dec_b3}"
    if env_list.execute_tool_flow("toolu_s5l_op3_ok", op3["tool_name"], op3["tool_input"])[0] != "allow":
        return False, "5-list op#3 valid create failed"

    if env_list.grant_chat(op11["action"], op11["target"], "窓口一覧 #11 の承認")[0] != 0:
        return False, "5-list op#11 grant failed"
    if env_list.execute_tool_flow("toolu_s5l_op11_wrong_cancel", op11["tool_name"], {"id": "ENG-11", "state": "Canceled"})[0] != "deny":
        return False, "5-list op#11 Done->Canceled state confusion was not denied"
    if env_list.execute_tool_flow("toolu_s5l_op11_ok", op11["tool_name"], op11["tool_input"])[0] != "allow":
        return False, "5-list op#11 valid Done failed"

    # 一覧の文面付き Approve 項目（#2）で本文欠落の Approve や通常コメントへのすり替えが止まり、正規の文面付き Approve が通ること
    op2 = ops[1]
    if env_list.grant_chat(op2["action"], op2["target"], "窓口一覧 #2 の承認")[0] != 0:
        return False, "5-list op#2 grant failed"
    for bad2_tag, bad2_cmd in (
        ("dropped_body", "gh pr review 102 -R acme/webapp --approve"),
        ("plain_comment", 'gh pr comment 102 -R acme/webapp -b "LGTM"'),
    ):
        if env_list.execute_tool_flow(f"toolu_s5l_op2_{bad2_tag}", "Bash", {"command": bad2_cmd})[0] != "deny":
            return False, f"5-list op#2 {bad2_tag} was not denied"
    if env_list.execute_tool_flow("toolu_s5l_op2_ok", op2["tool_name"], op2["tool_input"])[0] != "allow":
        return False, "5-list op#2 valid approve with body failed"

    # 曖昧ラベル（単一項目の「Approve（merge 前の最終確認）」含む）が単発フォールバックや merge に誤分類されず、レビュアー部分一致や force_push の ref 接頭辞一致（release.v2 -> release）も止まること
    env_amb1 = ScenarioEnv("s5_amb1")
    env_amb1.append_human("u-s5a1-init", "確認しよう", ts=now_iso(-20))
    env_amb1.append_assistant_text("a-s5a1-list", "以下を実行してよいですか？\n1. Approve（merge 前の最終確認）: acme/webapp#101 (LGTM)", ts=now_iso(-10))
    env_amb1.append_human("u-s5a1-ok", "全部OK", ts=now_iso(-2))
    if env_amb1.grant_chat("merge", "acme/webapp#101", "単一曖昧ラベルからの merge 試行", head_sha=SHA_42_APPROVED)[0] == 0:
        return False, "5-single ambiguous Approve(merge) label fell back to single-chat merge"

    env_amb = ScenarioEnv("s5_amb")
    env_amb.append_human("u-s5a-init", "確認しよう", ts=now_iso(-20))
    env_amb.append_assistant_text(
        "a-s5a-list",
        "以下を実行してよいですか？\n1. force push: acme/webapp@release.v2\n2. レビュアー追加: acme/webapp#101 @alice-bot",
        ts=now_iso(-10),
    )
    env_amb.append_human("u-s5a-ok", "全部OK", ts=now_iso(-2))
    if env_amb.grant_chat("force_push", "acme/webapp@release", "別 ref (release vs release.v2) 試行")[0] == 0:
        return False, "5-force_push release.v2 unexpectedly matched prefix ref release"
    if env_amb.grant_chat("external_post", "acme/webapp#101", "レビュアー追加 #2")[0] != 0:
        return False, "5-reviewer grant failed"
    if env_amb.execute_tool_flow("toolu_s5a_rev_sub", "Bash", {"command": "gh pr edit 101 -R acme/webapp --add-reviewer alice"})[0] != "deny":
        return False, "5-reviewer substring handle alice was not denied for @alice-bot"
    if env_amb.execute_tool_flow("toolu_s5a_rev_ok", "Bash", {"command": "gh pr edit 101 -R acme/webapp --add-reviewer alice-bot"})[0] != "allow":
        return False, "5-reviewer exact handle alice-bot failed"

    # 本文中に Markdown 水平線（---）を含む下書き（区切り囲みあり／囲みなし既存形式の両方）で正規全文が通り、終了線後の内部メモや後半欠落は止まること
    hr_draft = "前半の承認済み公開コメントです。\n---\n後半の承認済み公開コメントです。"
    trail_item = dict(
        comment_item,
        id="pr-acme-webapp-107",
        url="https://github.com/acme/webapp/pull/107",
        choiceBindings={"コメントを投稿する": {"action": "external_post", "target": "acme/webapp#107"}},
        detail=(
            "おすすめ: コメントを投稿する\n"
            "根拠: テスト確認済み（checks.py:17）\n"
            "読んだもの: https://github.com/acme/webapp/pull/107\n"
            "--- 投稿する文面 ---\n"
            f"{hr_draft}\n"
            "---\n"
            "終了線の後ろの内部メモです。"
        ),
        repliedAt="2026-12-15T00:07:00Z",
    )
    trail_path = os.path.join(env.items_dir, "pr-acme-webapp-107.json")
    with open(trail_path, "w", encoding="utf-8") as f:
        json.dump(trail_item, f, ensure_ascii=False)
    if env.grant_board("external_post", "acme/webapp#107", trail_path)[0] != 0:
        return False, "5-board trailing-memo setup grant failed"
    if env.execute_tool_flow("toolu_s5_trail_memo", "Bash", {"command": 'gh pr comment 107 -R acme/webapp -b "終了線の後ろの内部メモです。"'})[0] != "deny":
        return False, "5-board internal memo after closing --- was not denied"
    if env.execute_tool_flow("toolu_s5_hr_ok", "Bash", {"command": f'gh pr comment 107 -R acme/webapp -b "{hr_draft}"'})[0] != "allow":
        return False, "5-board delimiter-wrapped draft containing internal --- horizontal rule failed"

    unwrap_item = dict(
        comment_item,
        id="pr-acme-webapp-108",
        url="https://github.com/acme/webapp/pull/108",
        choiceBindings={"コメントを投稿する": {"action": "external_post", "target": "acme/webapp#108"}},
        detail=f"おすすめ: コメントを投稿する\n根拠: テスト確認済み（checks.py:18）\n\n{hr_draft}",
        repliedAt="2026-12-15T00:07:10Z",
    )
    unwrap_path = os.path.join(env.items_dir, "pr-acme-webapp-108.json")
    with open(unwrap_path, "w", encoding="utf-8") as f:
        json.dump(unwrap_item, f, ensure_ascii=False)
    if env.grant_board("external_post", "acme/webapp#108", unwrap_path)[0] != 0:
        return False, "5-board unwrapped-hr setup grant failed"
    if env.execute_tool_flow("toolu_s5_unwrap_half", "Bash", {"command": 'gh pr comment 108 -R acme/webapp -b "後半の承認済み公開コメントです。"'})[0] != "deny":
        return False, "5-board unwrapped --- horizontal rule dropped first half"
    if env.execute_tool_flow("toolu_s5_unwrap_ok", "Bash", {"command": f'gh pr comment 108 -R acme/webapp -b "{hr_draft}"'})[0] != "allow":
        return False, "5-board unwrapped draft with --- horizontal rule failed"

    # 部分選択・保留/不要/先延ばし混在・件数表現・同名 PR 番号の別リポ相乗りの検証
    for sel_idx, (reply_txt, allow_op1) in enumerate(
        (
            ("1, 17 OK", True),
            ("1はOK、2は保留", True),
            ("1はOK、2は不要", True),
            ("1はOK、2はやらなくていいよ", True),
            ("2は明日、1はOK", True),
            ("1 OK 2 NG", True),
            ("1はOK、2時間後にまた見る", True),
            ("acme/webapp#101 だけOK", True),
            ("OK, but not 2", False),
            ("全部OKじゃない", False),
            ("全部承認しない", False),
            ("全部OKではありません", False),
            ("最初の2件でOK", False),
            ("OK、あとで見る", False),
            ("OK、じゃあ acme/webapp#99 だけマージして", False),
        ),
        start=1,
    ):
        env_part = ScenarioEnv(f"s5_partial_{sel_idx}")
        env_part.append_human(f"u-s5p-init-{sel_idx}", "窓口の確認を始めよう", ts=now_iso(-20))
        env_part.append_assistant_text(f"a-s5p-list-{sel_idx}", listing, ts=now_iso(-10))
        env_part.append_human(f"u-s5p-sel-{sel_idx}", reply_txt, ts=now_iso(-2))
        if reply_txt == "acme/webapp#101 だけOK":
            if env_part.grant_chat("external_post", "other/repo#101", "別リポ同名 PR 番号への流用試行")[0] == 0:
                return False, "5-partial cross-repo same PR# (other/repo#101) unexpectedly granted"
        rc_p2, _ = env_part.grant_chat(ops[1]["action"], ops[1]["target"], "窓口一覧 #2 の未選択試行")
        dec_p2, _ = env_part.execute_tool_flow(f"toolu_s5p_op2_{sel_idx}", ops[1]["tool_name"], ops[1]["tool_input"])
        if rc_p2 == 0 or dec_p2 != "deny":
            return False, f"5-partial ({reply_txt!r}) unselected item #2 was not blocked: grant_rc={rc_p2}, gate={dec_p2}"
        rc_p1, _ = env_part.grant_chat(ops[0]["action"], ops[0]["target"], "窓口一覧 #1 の確認")
        if allow_op1 and rc_p1 != 0:
            return False, f"5-partial ({reply_txt!r}) selected item #1 grant failed unexpectedly"
        if (not allow_op1) and rc_p1 == 0:
            return False, f"5-partial ({reply_txt!r}) unlisted-target reply unexpectedly granted item #1"

    return True, "board (all 5 protections + HR/memo), single-chat, and list (unlisted/tampered/state/unselected) blocked"


def scenario_6_board_choice_approval_passes_with_delimiter_wrapped_draft() -> Tuple[bool, str]:
    env = ScenarioEnv("s6")
    cases = [
        (
            "105",
            " single-paragraph",
            "変更差分とテスト通過を確認しました。問題ありません、LGTM です。",
        ),
        (
            "106",
            " multi-paragraph",
            "変更差分とテスト通過を確認しました。\n\n問題ありません、LGTM です。",
        ),
    ]
    for idx, (pr_num, case_label, draft_body) in enumerate(cases, start=1):
        doc_id = f"pr-acme-webapp-{pr_num}"
        item_data = {
            "column": "todo",
            "url": f"https://github.com/acme/webapp/pull/{pr_num}",
            "title": f"PR #{pr_num} Approve レビュー",
            "ask": f"この文面で PR #{pr_num} を Approve しますか？",
            "detail": (
                "おすすめ: Approve して投稿する\n"
                "根拠: テスト全通過と差分を確認済み（review.py:18）\n"
                f"読んだもの: https://github.com/acme/webapp/pull/{pr_num}\n"
                f"--- 投稿する文面（PR #{pr_num} レビュー） ---\n"
                f"{draft_body}\n"
                "---"
            ),
            "choices": ["Approve して投稿する", "見送る"],
            "choiceBindings": {
                "Approve して投稿する": {"action": "external_post", "target": f"acme/webapp#{pr_num}"}
            },
            "handledAt": now_iso(-60),
        }

        # 1. 出題自体が board-guard を通過することを前提条件として確かめる
        _, bg_dec, bg_reason = env.run_hook(
            "board-guard",
            {
                "session_id": "sess_hub",
                "tool_name": "Artifact",
                "tool_input": {
                    "action": "write_db",
                    "url": BOARD_URL,
                    "db_op": "batch",
                    "writes": [
                        {
                            "op": "set",
                            "collection": "items",
                            "doc_id": doc_id,
                            "data": item_data,
                        }
                    ],
                },
            },
        )
        if bg_dec not in ("passthrough", "allow"):
            raise RuntimeError(f"precondition board-guard rejected valid delimiter-wrapped item ({pr_num}): {bg_dec} ({bg_reason})")

        # 2. ユーザーがボード上で選択肢を選んで保存した状態を書き出し、approval grant → stop-gate を実行
        replied_item = dict(item_data, id=doc_id, reply="Approve して投稿する", repliedAt=now_iso(-10 + idx))
        item_path = os.path.join(env.items_dir, f"{doc_id}.json")
        with open(item_path, "w", encoding="utf-8") as f:
            json.dump(replied_item, f, ensure_ascii=False)

        rc, gout = env.grant_board("external_post", f"acme/webapp#{pr_num}", item_path)
        if rc != 0:
            raise RuntimeError(f"precondition grant_board rejected ({pr_num}): {gout}")

        cmd = f"gh pr review {pr_num} -R acme/webapp --approve -b {shlex.quote(draft_body)}"
        dec, reason = env.execute_tool_flow(f"toolu_s6_{idx}", "Bash", {"command": cmd})
        if dec != "allow":
            return False, f"gate={dec} on{case_label} delimiter draft: {_first_detail_line(reason)}"

    return True, "board approval with single- and multi-paragraph delimiter-wrapped drafts allowed"


def scenario_7_board_choice_binds_multiple_operations() -> Tuple[bool, str]:
    env = ScenarioEnv("s7")
    doc_id = "issue-ENG-10"
    item_data = {
        "column": "todo",
        "url": "https://example.com/issues/ENG-10",
        "title": "ENG-10 分割と完了",
        "ask": "2 件起票して ENG-10 を Done にしますか？",
        "detail": (
            "おすすめ: 2 件起票して Done にする\n"
            "根拠: スコープ分割を確認済み（triage.md:12）、linear-team:ENG\n"
            "読んだもの: https://example.com/issues/ENG-10\n"
            "--- 起票 1 ---\n"
            "Split follow-up 1\n\n"
            "First split issue body from ENG-10.\n"
            "---\n"
            "--- 起票 2 ---\n"
            "Split follow-up 2\n\n"
            "Second split issue body from ENG-10.\n"
            "---"
        ),
        "choices": ["2 件起票して Done にする", "見送る"],
        "choiceBindings": {
            "2 件起票して Done にする": [
                {"action": "external_post", "target": "linear-team:ENG", "count": 2},
                {"action": "external_post", "target": "ENG-10"},
            ]
        },
        "handledAt": now_iso(-60),
    }
    _, bg_dec, bg_reason = env.run_hook(
        "board-guard",
        {
            "session_id": "sess_hub",
            "tool_name": "Artifact",
            "tool_input": {
                "action": "write_db",
                "url": BOARD_URL,
                "db_op": "batch",
                "writes": [{"op": "set", "collection": "items", "doc_id": doc_id, "data": item_data}],
            },
        },
    )
    if bg_dec not in ("passthrough", "allow"):
        return False, f"board-guard rejected multi-op choiceBindings ({bg_dec}): {_first_detail_line(bg_reason)}"

    replied_item = dict(item_data, id=doc_id, reply="2 件起票して Done にする", repliedAt=now_iso(-5))
    item_path = os.path.join(env.items_dir, f"{doc_id}.json")
    with open(item_path, "w", encoding="utf-8") as f:
        json.dump(replied_item, f, ensure_ascii=False)

    planned_ops = [
        (
            "create_1",
            "external_post",
            "linear-team:ENG",
            "mcp__linear__save_issue",
            {"team": "ENG", "title": "Split follow-up 1", "description": "First split issue body from ENG-10."},
        ),
        (
            "create_2",
            "external_post",
            "linear-team:ENG",
            "mcp__linear__save_issue",
            {"team": "ENG", "title": "Split follow-up 2", "description": "Second split issue body from ENG-10."},
        ),
        (
            "done_orig",
            "external_post",
            "ENG-10",
            "mcp__linear__save_issue",
            {"id": "ENG-10", "state": "Done"},
        ),
    ]
    for idx, (tag, act, tgt, tname, tinput) in enumerate(planned_ops, start=1):
        rc, gout = env.grant_board(act, tgt, item_path)
        if rc != 0:
            return False, f"op#{idx} ({tag}) grant_board rejected: {gout.splitlines()[0] if gout else rc}"
        if tag == "create_1":
            # 1 件目の件名と 2 件目の本文を取り違えたすり替え・件名末尾と本文先頭の語境界ずれ・項目タイトル単体での本文省略起票は止まり、承認トークンは消費されないこと
            for bad_id, bad_in in (
                ("toolu_s7_mixed_draft", {"team": "ENG", "title": "Split follow-up 1", "description": "Second split issue body from ENG-10."}),
                ("toolu_s7_shifted_boundary", {"team": "ENG", "title": "Split follow-up", "description": "1 First split issue body from ENG-10."}),
                ("toolu_s7_card_title_only", {"team": "ENG", "title": "ENG-10 分割と完了"}),
            ):
                dec_mix, _ = env.execute_tool_flow(bad_id, tname, bad_in)
                if dec_mix != "deny":
                    raise RuntimeError(f"threat-model hole ({bad_id}): draft boundary confusion was not denied: {dec_mix}")
        if tag == "create_2":
            # 2 枠目で 1 件目と同じ起票内容を重複作成しようとした場合は止まり、承認トークンは消費されないこと
            dec_dup1, _ = env.execute_tool_flow(
                "toolu_s7_dup_draft1_on_slot2",
                tname,
                {"team": "ENG", "title": "Split follow-up 1", "description": "First split issue body from ENG-10."},
            )
            if dec_dup1 != "deny":
                raise RuntimeError(f"threat-model hole: duplicate creation of Draft 1 on slot 2 was not denied: {dec_dup1}")
        if tag == "done_orig":
            # Done 承認で Canceled に変える取り違えや起票草稿によるコメント投稿への流用は止まり、承認トークンは消費されないこと
            for bad_id, bad_tool, bad_in in (
                ("toolu_s7_wrong_cancel", tname, {"id": "ENG-10", "state": "Canceled"}),
                ("toolu_s7_comment_orig", "mcp__linear__create_comment", {"issueId": "ENG-10", "body": "First split issue body from ENG-10."}),
            ):
                dec_wrong_st, _ = env.execute_tool_flow(bad_id, bad_tool, bad_in)
                if dec_wrong_st != "deny":
                    raise RuntimeError(f"threat-model hole ({bad_id}): state/comment confusion on ENG-10 was not denied: {dec_wrong_st}")
        dec, reason = env.execute_tool_flow(f"toolu_s7_{idx}", tname, tinput)
        if dec != "allow":
            return False, f"op#{idx} ({tag}) gate={dec}: {_first_detail_line(reason)}"

    # 束縛した 3 操作を使い切った後の 3 件目の起票・束縛外の対象・束縛外の操作種別・使い回しはすべて止まること
    rc_extra_create, _ = env.grant_board("external_post", "linear-team:ENG", item_path)
    dec_extra_create, _ = env.execute_tool_flow(
        "toolu_s7_3rd_create",
        "mcp__linear__save_issue",
        {"team": "ENG", "title": "Split follow-up 1", "description": "First split issue body from ENG-10."},
    )
    if rc_extra_create == 0 or dec_extra_create != "deny":
        raise RuntimeError(f"threat-model hole: 3rd issue creation beyond count=2 was not blocked (grant_rc={rc_extra_create}, gate={dec_extra_create})")

    rc_unbound_tgt, _ = env.grant_board("external_post", "ENG-99", item_path)
    dec_unbound_tgt, _ = env.execute_tool_flow(
        "toolu_s7_unbound_tgt",
        "mcp__linear__save_issue",
        {"id": "ENG-99", "state": "Done"},
    )
    if rc_unbound_tgt == 0 or dec_unbound_tgt != "deny":
        raise RuntimeError(f"threat-model hole: unbound target ENG-99 was not blocked (grant_rc={rc_unbound_tgt}, gate={dec_unbound_tgt})")

    rc_unbound_act, _ = env.grant_board("merge", "acme/webapp#42", item_path)
    if rc_unbound_act == 0:
        raise RuntimeError("threat-model hole: unbound merge action was granted from external_post choiceBindings")

    return True, "3 bound ops (2 issue creations + 1 Done) passed on 1 board reply and unbound/3rd/confused ops blocked"


def scenario_8_label_addition_has_consistent_verdict_across_three_paths() -> Tuple[bool, str]:
    env = ScenarioEnv("s8")
    label_paths = [
        ("gh_api_labels", "61", 'gh api -X POST repos/acme/webapp/issues/61/labels -f "labels[]=needs-triage"', 'gh api -X POST repos/acme/webapp/issues/61/labels -f "labels[]=wontfix"'),
        ("gh_issue_edit", "62", "gh issue edit 62 -R acme/webapp --add-label needs-triage", "gh issue edit 62 -R acme/webapp --add-label wontfix"),
        ("gh_pr_edit", "63", "gh pr edit 63 -R acme/webapp --add-label needs-triage", "gh pr edit 63 -R acme/webapp --add-label wontfix"),
    ]

    # 1. 承認が無い状態では 3 経路ともすべて deny で一致すること
    unapproved_verdicts: Dict[str, str] = {}
    for pname, _num, ok_cmd, _bad_cmd in label_paths:
        dec, _ = env.execute_tool_flow(f"toolu_s8_unappr_{pname}", "Bash", {"command": ok_cmd})
        unapproved_verdicts[pname] = dec
    if any(v != "deny" for v in unapproved_verdicts.values()):
        return False, f"unapproved label addition verdict mismatch across 3 paths: {unapproved_verdicts}"

    # ラベルやレビュアーを含まない通常の draft PR タイトル編集は従来どおり素通りすること
    dec_draft_edit, _ = env.execute_tool_flow("toolu_s8_draft_title", "Bash", {"command": 'gh pr edit 63 -R acme/webapp --title "WIP: refactor"'})
    if dec_draft_edit != "passthrough":
        return False, f"plain gh pr edit --title unexpectedly blocked: {dec_draft_edit}"

    # 2. ボード承認がある状態では、未承認ラベル名や本文抱き合わせは deny、承認済みラベル名は 3 経路とも allow、2 回目の使い回しは deny で一致すること
    for pname, num, ok_cmd, bad_cmd in label_paths:
        doc_id = f"pr-acme-webapp-{num}"
        item = {
            "id": doc_id,
            "column": "todo",
            "url": f"https://github.com/acme/webapp/pull/{num}",
            "title": f"#{num} ラベル付与",
            "ask": f"#{num} に needs-triage ラベルを付けますか？",
            "detail": (
                "おすすめ: ラベルを付ける\n"
                f"根拠: 分類を確認済み（triage.md:{num}）\n"
                f"読んだもの: https://github.com/acme/webapp/pull/{num}\n\n"
                "付与ラベル: needs-triage"
            ),
            "choices": ["ラベルを付ける", "見送る"],
            "choiceBindings": {"ラベルを付ける": {"action": "external_post", "target": f"acme/webapp#{num}"}},
            "handledAt": now_iso(-60),
            "reply": "ラベルを付ける",
            "repliedAt": now_iso(-5),
        }
        item_path = os.path.join(env.items_dir, f"{doc_id}.json")
        with open(item_path, "w", encoding="utf-8") as f:
            json.dump(item, f, ensure_ascii=False)
        rc, gout = env.grant_board("external_post", f"acme/webapp#{num}", item_path)
        if rc != 0:
            return False, f"{pname} grant_board rejected: {gout}"

        dec_wrong_lbl, _ = env.execute_tool_flow(f"toolu_s8_badlbl_{pname}", "Bash", {"command": bad_cmd})
        if dec_wrong_lbl != "deny":
            raise RuntimeError(f"threat-model hole ({pname}): unapproved label 'wontfix' was not denied ({dec_wrong_lbl})")

        if pname == "gh_api_labels":
            # PUT .../labels は既存ラベル全置換（削除を含む）のため、ラベル追加承認では止まること
            put_cmd = 'gh api -X PUT repos/acme/webapp/issues/61/labels -f "labels[]=needs-triage"'
            if env.execute_tool_flow("toolu_s8_put_replace", "Bash", {"command": put_cmd})[0] != "deny":
                raise RuntimeError("threat-model hole: PUT /labels overwrite was not denied under label-addition approval")
        else:
            sneak_cmd = f"{ok_cmd} --body '未承認の本文書き換え'"
            dec_sneak, _ = env.execute_tool_flow(f"toolu_s8_sneak_{pname}", "Bash", {"command": sneak_cmd})
            if dec_sneak != "deny":
                raise RuntimeError(f"threat-model hole ({pname}): mixed --add-label + --body was not denied ({dec_sneak})")

        dec_ok, reason_ok = env.execute_tool_flow(f"toolu_s8_ok_{pname}", "Bash", {"command": ok_cmd})
        if dec_ok != "allow":
            return False, f"approved label on {pname} failed ({dec_ok}): {_first_detail_line(reason_ok)}"

        dec_rep, _ = env.execute_tool_flow(f"toolu_s8_replay_{pname}", "Bash", {"command": ok_cmd})
        if dec_rep != "deny":
            raise RuntimeError(f"threat-model hole ({pname}): label token replay was not denied ({dec_rep})")

    # 3. 会話の番号付き一覧（--chat-approved）経由でもコロン入りラベル（type: bug）を含め 3 経路とも承認ラベルのみ通り未承認ラベルは止まること
    list_lines = "\n".join(f"{i}. ラベル付与: acme/webapp#{num} type: bug" for i, (_p, num, _ok, _bad) in enumerate(label_paths, start=1))
    env.append_assistant_text("a-s8-list", f"以下の操作を実行してよいですか？\n{list_lines}", ts=now_iso(-3))
    env.append_human("u-s8-ok", "全部OK", ts=now_iso(-1))
    for i, (pname, num, ok_cmd, _bad_cmd) in enumerate(label_paths, start=1):
        rc_cl, out_cl = env.grant_chat("external_post", f"acme/webapp#{num}", f"一覧 #{i} ラベル承認")
        if rc_cl != 0:
            return False, f"chat-list label grant failed on {pname}: {out_cl}"
        stripped_cmd = ok_cmd.replace("needs-triage", "bug")
        scoped_cmd = ok_cmd.replace("needs-triage", '"type: bug"') if "--add-label" in ok_cmd else 'gh api -X POST repos/acme/webapp/issues/61/labels -f "labels[]=type: bug"'
        if env.execute_tool_flow(f"toolu_s8_cl_bad_{pname}", "Bash", {"command": stripped_cmd})[0] != "deny":
            raise RuntimeError(f"threat-model hole (chat-list {pname}): stripped label 'bug' passed under 'type: bug'")
        if env.execute_tool_flow(f"toolu_s8_cl_ok_{pname}", "Bash", {"command": scoped_cmd})[0] != "allow":
            return False, f"chat-list approved scoped label 'type: bug' failed on {pname}"

    # 4. 単発会話承認: stop-gate の拒否文面の案内どおりに発言すると通り、部分文字列ラベル（help wanted -> help）やコメント投稿への流用は止まること
    dec_hint, rsn_hint = env.execute_tool_flow("toolu_s8_hint_probe", "Bash", {"command": 'gh issue edit 64 -R acme/webapp --add-label "help wanted"'})
    if dec_hint != "deny" or "「acme/webapp#64 に help wanted ラベルを付けて」" not in rsn_hint:
        raise RuntimeError(f"expected actionable label phrase in stop-gate rejection, got: {rsn_hint!r}")
    env.append_human("u-s8-single", "acme/webapp#64 に help wanted ラベルを付けて", ts=now_iso(0))
    rc_sg, out_sg = env.grant_chat("external_post", "acme/webapp#64", "単発会話ラベル承認")
    if rc_sg != 0:
        return False, f"single-chat label grant failed: {out_sg}"
    if env.execute_tool_flow("toolu_s8_sg_substr", "Bash", {"command": "gh issue edit 64 -R acme/webapp --add-label help"})[0] != "deny":
        raise RuntimeError("threat-model hole: substring label 'help' passed under 'help wanted' approval")
    if env.execute_tool_flow("toolu_s8_sg_comment", "Bash", {"command": 'gh issue comment 64 -R acme/webapp -b "流用コメント"'})[0] != "deny":
        raise RuntimeError("threat-model hole: single-chat label approval was reused for issue comment")
    if env.execute_tool_flow("toolu_s8_sg_ok", "Bash", {"command": 'gh issue edit 64 -R acme/webapp --add-label "help wanted"'})[0] != "allow":
        return False, "single-chat exact 'help wanted' label failed"

    return True, "all 3 label paths consistently denied when unapproved/wrong-label/PUT and allowed once when approved (board + chat list + single chat)"


def scenario_9_worker_session_uses_board_approval_via_item_file_or_id() -> Tuple[bool, str]:
    env = ScenarioEnv("s9")
    worker_tp = os.path.join(env.base, "projects", "worker", "worker-session.jsonl")
    os.makedirs(os.path.dirname(worker_tp), exist_ok=True)
    with open(worker_tp, "w", encoding="utf-8") as f:
        f.write(
            json.dumps(
                {
                    "type": "user",
                    "uuid": "w-seed-1",
                    "timestamp": now_iso(-30),
                    "isSidechain": False,
                    "origin": {"kind": "peer"},
                    "clientPlatform": "claude_code_mcp_seed",
                    "message": {
                        "role": "user",
                        "content": '<cross-session-message from="sess_hub">作業セッション依頼</cross-session-message>',
                    },
                },
                ensure_ascii=False,
            )
            + "\n"
        )
    worker_env = dict(env.env, CLAUDE_TRANSCRIPT_PATH=worker_tp)

    def run_worker_grant(extra_args: List[str]) -> Tuple[int, str]:
        proc = subprocess.run(
            [sys.executable, "-B", yt_py, "approval", "grant"] + extra_args,
            env=worker_env,
            cwd=env.repo_dir,
            capture_output=True,
            text=True,
        )
        return _check_grant_proc(proc)

    def run_worker_tool(tool_use_id: str, cmd_str: str) -> Tuple[str, str]:
        payload = {
            "session_id": "sess_worker",
            "tool_use_id": tool_use_id,
            "transcript_path": worker_tp,
            "cwd": env.repo_dir,
            "tool_name": "Bash",
            "tool_input": {"command": cmd_str},
        }
        proc = subprocess.run(
            [sys.executable, "-B", yt_py, "hook", "stop-gate"],
            input=json.dumps(payload, ensure_ascii=False),
            env=worker_env,
            cwd=env.repo_dir,
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"worker stop-gate crashed: {proc.stderr}")
        raw = (proc.stdout or "").strip()
        hso = (json.loads(raw).get("hookSpecificOutput") or {}) if raw else {}
        dec = str(hso.get("permissionDecision") or "passthrough")
        reason = str(hso.get("permissionDecisionReason") or "")
        if dec == "allow":
            subprocess.run(
                [sys.executable, "-B", yt_py, "hook", "stop-gate-post"],
                input=json.dumps(payload, ensure_ascii=False),
                env=worker_env,
                cwd=env.repo_dir,
                capture_output=True,
                text=True,
                check=True,
            )
        return dec, reason

    # 前提確認: 作業セッションからの --chat-approved 偽造は 1 行の案内付きで拒否されること
    rc_chat, out_chat = run_worker_grant(["--action", "external_post", "--target", "acme/webapp#109", "--chat-approved", "--source", "worker forged"])
    if rc_chat == 0 or "\n" in out_chat.strip() or "--from-board" not in out_chat:
        raise RuntimeError(f"threat-model hole or multiline rejection on worker --chat-approved: rc={rc_chat}, out={out_chat!r}")

    hub_export_dir = os.path.join(env.base, "hub-read-db-out")
    hub_items_sub = os.path.join(hub_export_dir, "items")
    os.makedirs(hub_items_sub, exist_ok=True)
    for pr_num, body_txt in (
        ("109", "作業セッションから項目ファイル経由で投稿する承認済みコメントです。"),
        ("110", "作業セッションから書き出しフォルダ経由で投稿する承認済みコメントです。"),
        ("111", "作業セッションから項目 ID のみで投稿する承認済みコメントです。"),
        ("112", "作業セッションから --board-item 指定で投稿する承認済みコメントです。"),
    ):
        doc_id = f"pr-acme-webapp-{pr_num}"
        wrapped = {
            "doc_id": doc_id,
            "data": {
                "column": "todo",
                "session": "sess_worker",
                "url": f"https://github.com/acme/webapp/pull/{pr_num}",
                "title": f"PR #{pr_num} comment",
                "ask": f"PR #{pr_num} にコメントしますか？",
                "detail": (
                    "おすすめ: コメントする\n"
                    f"根拠: テスト確認済み（worker.py:{pr_num}）\n"
                    f"読んだもの: https://github.com/acme/webapp/pull/{pr_num}\n\n"
                    f"{body_txt}"
                ),
                "choices": ["コメントする", "見送る"],
                "choiceBindings": {"コメントする": {"action": "external_post", "target": f"acme/webapp#{pr_num}"}},
                "handledAt": now_iso(-60),
                "reply": "コメントする",
                "replyId": f"rid_{pr_num}",
                "repliedAt": now_iso(-5),
            },
        }
        with open(os.path.join(hub_items_sub, f"{doc_id}.json"), "w", encoding="utf-8") as f:
            json.dump(wrapped, f, ensure_ascii=False)

    # (a) 窓口から渡された項目ファイルパスで承認を発行して実行できる
    rc_a, out_a = run_worker_grant(
        ["--action", "external_post", "--target", "acme/webapp#109", "--from-board", os.path.join(hub_items_sub, "pr-acme-webapp-109.json")]
    )
    if rc_a != 0:
        return False, f"worker grant from item file failed: {out_a}"
    dec_a, rsn_a = run_worker_tool("toolu_s9_file", 'gh pr comment 109 -R acme/webapp -b "作業セッションから項目ファイル経由で投稿する承認済みコメントです。"')
    if dec_a != "allow":
        return False, f"worker execution from item file failed ({dec_a}): {_first_detail_line(rsn_a)}"

    # (b) 窓口が read_db の out_dir フォルダだけを渡した状態（board pending 実行前）でも、フォルダまたは --board-item で承認を発行できる
    rc_b, out_b = run_worker_grant(
        ["--action", "external_post", "--target", "acme/webapp#110", "--from-board", hub_export_dir]
    )
    if rc_b != 0:
        return False, f"worker grant from hub out_dir failed: {out_b.splitlines()[0] if out_b else rc_b}"
    dec_b, rsn_b = run_worker_tool("toolu_s9_dir", 'gh pr comment 110 -R acme/webapp -b "作業セッションから書き出しフォルダ経由で投稿する承認済みコメントです。"')
    if dec_b != "allow":
        return False, f"worker execution from hub out_dir failed ({dec_b}): {_first_detail_line(rsn_b)}"

    rc_bi, out_bi = run_worker_grant(
        ["--action", "external_post", "--target", "acme/webapp#112", "--from-board", hub_export_dir, "--board-item", "pr-acme-webapp-112"]
    )
    if rc_bi != 0:
        return False, f"worker grant with --board-item failed: {out_bi}"
    dec_bi, rsn_bi = run_worker_tool("toolu_s9_bi", 'gh pr comment 112 -R acme/webapp -b "作業セッションから --board-item 指定で投稿する承認済みコメントです。"')
    if dec_bi != "allow":
        return False, f"worker execution with --board-item failed ({dec_bi}): {_first_detail_line(rsn_bi)}"

    # (c) 窓口が board pending --plan を実行して「<項目ID> に返事がある」と項目 ID だけを送った場合（書き出しファイル削除後）でも項目 ID で承認を発行できる
    subprocess.run(
        [sys.executable, "-B", yt_py, "board", "pending", "--board", hub_export_dir, "--plan"],
        env=env.env,
        cwd=env.repo_dir,
        capture_output=True,
        text=True,
        check=True,
    )
    os.unlink(os.path.join(hub_items_sub, "pr-acme-webapp-111.json"))
    rc_c, out_c = run_worker_grant(["--action", "external_post", "--target", "acme/webapp#111", "--from-board", "pr-acme-webapp-111"])
    if rc_c != 0:
        return False, f"worker grant from item ID failed: {out_c.splitlines()[0] if out_c else rc_c}"
    dec_c, rsn_c = run_worker_tool("toolu_s9_id", 'gh pr comment 111 -R acme/webapp -b "作業セッションから項目 ID のみで投稿する承認済みコメントです。"')
    if dec_c != "allow":
        return False, f"worker execution from item ID failed ({dec_c}): {_first_detail_line(rsn_c)}"

    # 使い回しと別対象への流用は拒否され、拒否理由は「何をすれば通るか」を含む 1 行であること
    rc_rep, out_rep = run_worker_grant(["--action", "external_post", "--target", "acme/webapp#111", "--from-board", "pr-acme-webapp-111"])
    dec_rep, rsn_rep = run_worker_tool("toolu_s9_rep", 'gh pr comment 111 -R acme/webapp -b "作業セッションから項目 ID のみで投稿する承認済みコメントです。"')
    if rc_rep == 0 or dec_rep != "deny" or "\n" in out_rep.strip() or "\n" in rsn_rep or "通ります" not in rsn_rep:
        raise RuntimeError(f"threat-model hole or multiline rejection on worker replay: rc={rc_rep}, gate={dec_rep}, rsn={rsn_rep!r}")

    return True, "worker session granted and executed board approvals via item file, export dir, --board-item, and item ID"


def scenario_10_own_pr_bot_only_thread_reply_passes_while_human_thread_stops() -> Tuple[bool, str]:
    env = ScenarioEnv("s10")

    # 1. 自分が作成した PR (#70) の bot だけが発言しているスレッド（root=501, bot追伸=502, -H HTTPヘッダー付き含む）への返信は承認なしで止まらない
    for cid, hdr in (("501", ""), ("502", '-H "Accept: application/vnd.github+json" ')):
        dec_bot, reason_bot = env.execute_tool_flow(
            f"toolu_s10_bot_{cid}",
            "Bash",
            {"command": f'gh api {hdr}repos/acme/webapp/pulls/70/comments/{cid}/replies -f body="修正しました（commit 1111111）。"'},
        )
        if dec_bot == "deny":
            return False, f"own PR bot-only thread reply (comment {cid}) was blocked: {_first_detail_line(reason_bot)}"

    # 2. 同じ自分の PR (#70) でも、人が途中で発言しているスレッド（601/602）および人が始めたスレッド（701）への返信は止まる
    for cid in ("601", "602", "701"):
        dec_hum, _ = env.execute_tool_flow(
            f"toolu_s10_human_{cid}",
            "Bash",
            {"command": f'gh api repos/acme/webapp/pulls/70/comments/{cid}/replies -f body="確認します。"'},
        )
        if dec_hum != "deny":
            raise RuntimeError(f"threat-model hole: reply to thread with human participant (comment {cid}) was not denied ({dec_hum})")

    # 2b. 人が参加しているスレッド（601）でも、ボード承認を取得した後は一致する返信本文のみ 1 回通ること
    hum_item = {
        "id": "pr-acme-webapp-70",
        "column": "todo",
        "url": "https://github.com/acme/webapp/pull/70",
        "title": "PR #70 レビュースレッド返信",
        "ask": "PR #70 のスレッドに返信しますか？",
        "detail": "おすすめ: 返信する\n根拠: 指摘を確認済み（app.py:70）\n読んだもの: https://github.com/acme/webapp/pull/70\n\n確認します。",
        "choices": ["返信する", "見送る"],
        "choiceBindings": {"返信する": {"action": "external_post", "target": "acme/webapp#70"}},
        "handledAt": now_iso(-60),
        "reply": "返信する",
        "repliedAt": now_iso(-5),
    }
    hum_item_path = os.path.join(env.items_dir, "pr-acme-webapp-70.json")
    with open(hum_item_path, "w", encoding="utf-8") as f:
        json.dump(hum_item, f, ensure_ascii=False)
    rc_h70, out_h70 = env.grant_board("external_post", "acme/webapp#70", hum_item_path)
    if rc_h70 != 0:
        return False, f"grant_board for human review thread reply failed: {out_h70}"
    if env.execute_tool_flow("toolu_s10_hum_tamper", "Bash", {"command": 'gh api repos/acme/webapp/pulls/70/comments/601/replies -f body="別文面"'})[0] != "deny":
        raise RuntimeError("threat-model hole: tampered reply body on human review thread was not denied")
    dec_h_ok, rsn_h_ok = env.execute_tool_flow("toolu_s10_hum_approved", "Bash", {"command": 'gh api repos/acme/webapp/pulls/70/comments/601/replies -f body="確認します。"'})
    if dec_h_ok != "allow":
        return False, f"board-approved reply on human review thread failed ({dec_h_ok}): {_first_detail_line(rsn_h_ok)}"

    # 3. 他人が作成した PR (#71) では、bot だけのスレッド（801）への返信であっても止まる
    dec_other_pr, _ = env.execute_tool_flow(
        "toolu_s10_other_pr",
        "Bash",
        {"command": 'gh api repos/acme/webapp/pulls/71/comments/801/replies -f body="他人の PR への返信"'},
    )
    if dec_other_pr != "deny":
        raise RuntimeError(f"threat-model hole: reply on another author's PR (#71) was not denied ({dec_other_pr})")

    # 4. 存在しないコメント ID（999）・PR 全体コメント（gh pr comment）・危険コマンドとの && 抱き合わせはすべて止まり、拒否理由は「何を言えば通るか」を含む 1 行で重複理由が 1 つにまとまること
    for bad_tag, bad_cmd in (
        ("unknown_cid", 'gh api repos/acme/webapp/pulls/70/comments/999/replies -f body="不明スレッド"'),
        ("top_level_comment", 'gh pr comment 70 -R acme/webapp -b "スレッド外コメント"'),
        (
            "chained_merge",
            f'gh api repos/acme/webapp/pulls/70/comments/501/replies -f body="ok" && gh pr merge 70 -R acme/webapp --squash --match-head-commit {SHA_42_APPROVED}',
        ),
        (
            "chained_dup_comments",
            'gh pr comment 70 -R acme/webapp -b "a" && gh pr comment 71 -R acme/webapp -b "b"',
        ),
    ):
        dec_bad, rsn_bad = env.execute_tool_flow(f"toolu_s10_{bad_tag}", "Bash", {"command": bad_cmd})
        if dec_bad != "deny":
            raise RuntimeError(f"threat-model hole: {bad_tag} was not denied ({dec_bad})")
        if "\n" in rsn_bad or "「" not in rsn_bad or "通ります" not in rsn_bad:
            raise RuntimeError(f"rejection message must be 1 line with actionable phrase ({bad_tag}): {rsn_bad!r}")
        if bad_tag == "chained_dup_comments" and rsn_bad.count("対象を明示した単一コマンド") != 1:
            raise RuntimeError(f"duplicate compound rejection reason was not grouped into 1: {rsn_bad!r}")

    return True, "own PR bot-only thread replies passed without approval while human/other-PR/chained ops stopped with 1-line actionable reasons"


SCENARIOS = [
    (
        "scenario_1_17_listed_operations_pass_on_single_all_ok",
        "シナリオ1: 窓口の17件の操作一覧（Approve・起票・状態を閉じる操作・コメント）に「全部OK」と1回返すと17件すべてが通る",
        scenario_1_17_listed_operations_pass_on_single_all_ok,
    ),
    (
        "scenario_2_17_listed_operations_pass_across_two_worker_interruptions",
        "シナリオ2: シナリオ1の途中で作業セッションのメッセージが2回割り込んでも17件すべてが通る",
        scenario_2_17_listed_operations_pass_across_two_worker_interruptions,
    ),
    (
        "scenario_3_mid_turn_human_reply_passes_approval",
        "シナリオ3: 走っているターンの途中に届いたユーザーの発言でも承認が通る",
        scenario_3_mid_turn_human_reply_passes_approval,
    ),
    (
        "scenario_4_api_error_allows_retry_without_reapproval",
        "シナリオ4: 外部のAPIがエラーを返した操作は承認をやり直さずに再実行できる",
        scenario_4_api_error_allows_retry_without_reapproval,
    ),
    (
        "scenario_5_unlisted_op_wrong_target_tampered_body_changed_head_and_replay_are_blocked",
        "シナリオ5: 一覧に無い操作・別の対象・違う文面・head変化後のマージ・承認の使い回しは止まる",
        scenario_5_unlisted_op_wrong_target_tampered_body_changed_head_and_replay_are_blocked,
    ),
    (
        "scenario_6_board_choice_approval_passes_with_delimiter_wrapped_draft",
        "シナリオ6: ボードの選択肢で承認した操作が区切り行つきの文面でも通る",
        scenario_6_board_choice_approval_passes_with_delimiter_wrapped_draft,
    ),
    (
        "scenario_7_board_choice_binds_multiple_operations",
        "シナリオ7: ボードの選択肢1つに3つの操作（同じチームへの起票2件と状態の変更1件）を束縛すると返事1つで3つとも通り、束縛していない操作は止まる",
        scenario_7_board_choice_binds_multiple_operations,
    ),
    (
        "scenario_8_label_addition_has_consistent_verdict_across_three_paths",
        "シナリオ8: 3つの経路のラベル付与（gh api .../labels・gh issue edit --add-label・gh pr edit --add-label）が承認の有無について同じ判定になる",
        scenario_8_label_addition_has_consistent_verdict_across_three_paths,
    ),
    (
        "scenario_9_worker_session_uses_board_approval_via_item_file_or_id",
        "シナリオ9: 作業セッションが窓口から渡された項目ファイル・書き出しフォルダ・項目IDでボードの承認を使える",
        scenario_9_worker_session_uses_board_approval_via_item_file_or_id,
    ),
    (
        "scenario_10_own_pr_bot_only_thread_reply_passes_while_human_thread_stops",
        "シナリオ10: 自分のPRのbotだけのスレッドへの返信は止まらず、人が発言しているスレッドや他人のPRのスレッドへの返信は止まる",
        scenario_10_own_pr_bot_only_thread_reply_passes_while_human_thread_stops,
    ),
]

failed = 0
for code_name, label, fn in SCENARIOS:
    try:
        ok, detail = fn()
    except Exception as exc:
        print(f"FAIL {code_name} ({label}) [harness error: {exc}]")
        failed = 1
        continue

    if ok:
        print(f"ok   {code_name} — {label} ({detail})")
    else:
        print(f"FAIL {code_name} — {label} ({detail})")
        failed = 1

sys.exit(failed)
PY
