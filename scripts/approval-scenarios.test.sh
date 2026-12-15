#!/bin/bash
#
# 承認フックの本物の流れ（トランスクリプト JSONL・ボード項目 JSON・approval grant・PreToolUse/PostToolUse/PostToolUseFailure）を再生するシナリオテスト。
# docs/threat-model.md の価値と「防ぐもの」を 6 つのシナリオで検証する。
#
# 使い方:
#   bash scripts/approval-scenarios.test.sh                     # CI 既定モード（既知の失敗 1〜4,6 は XFAIL。5 の失敗・XPASS 放置・ハーネス異常は exit 1）
#   bash scripts/approval-scenarios.test.sh --strict            # 全シナリオ 1〜6 の緑（PASS）を要求する
#   bash scripts/approval-scenarios.test.sh --verify-baseline   # 現行実装ベースライン（1〜4,6 が赤、5 が緑）を厳密検証する
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"

MODE="ci"
case "${1:-}" in
  --strict) MODE="strict" ;;
  --verify-baseline) MODE="baseline" ;;
  "")
    if [ "${APPROVAL_SCENARIOS_STRICT:-0}" = "1" ]; then
      MODE="strict"
    fi
    ;;
  *)
    echo "usage: $0 [--strict | --verify-baseline]" >&2
    exit 2
    ;;
esac

raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT

python3 -B - "$ROOT" "$YT" "$WORK" "$MODE" <<'PY'
import datetime
import json
import os
import shlex
import stat
import subprocess
import sys
from typing import Any, Dict, List, Optional, Tuple

root_dir, yt_py, work_dir, mode = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]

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
    repos/acme/webapp/pulls/42)
      h="$(tr -d ' \\n' < "{self.pr_head_file}")"
      if [[ "$*" == *"baseRef"* ]]; then
        printf '{{"headSha":"%s","baseRef":"main","baseSha":"{SHA_BASE}","baseRepo":"acme/webapp"}}\\n' "$h"
      else
        printf '%s\\n' "$h"
      fi
      exit 0
      ;;
    repos/acme/webapp/pulls/[0-9]*)
      h="{SHA_42_APPROVED}"
      if [[ "$*" == *"baseRef"* ]]; then
        printf '{{"headSha":"%s","baseRef":"main","baseSha":"{SHA_BASE}","baseRepo":"acme/webapp"}}\\n' "$h"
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

    def grant_chat(self, action: str, target: str, source: str) -> Tuple[int, str]:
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
                "--chat-approved",
                "--source",
                source,
            ],
            env=self.env,
            cwd=self.repo_dir,
            capture_output=True,
            text=True,
        )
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
    dec1, reason1 = env.execute_tool_flow(
        "toolu_s4_try1",
        "mcp__linear__save_issue",
        approved_payload,
        simulate_api_failure=True,
    )
    if dec1 != "allow":
        raise RuntimeError(f"precondition first attempt was not allowed: {dec1} ({reason1})")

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

    return True, "retry after external API error succeeded once and subsequent replay was denied"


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

    return True, "board (all 5 protections), single-chat (unapproved op/target/replay), and all-OK list (unlisted op/target) blocked"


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


SCENARIOS = [
    (
        "scenario_1_17_listed_operations_pass_on_single_all_ok",
        "シナリオ1: 窓口の17件の操作一覧（Approve・起票・状態を閉じる操作・コメント）に「全部OK」と1回返すと17件すべてが通る",
        True,
        scenario_1_17_listed_operations_pass_on_single_all_ok,
    ),
    (
        "scenario_2_17_listed_operations_pass_across_two_worker_interruptions",
        "シナリオ2: シナリオ1の途中で作業セッションのメッセージが2回割り込んでも17件すべてが通る",
        True,
        scenario_2_17_listed_operations_pass_across_two_worker_interruptions,
    ),
    (
        "scenario_3_mid_turn_human_reply_passes_approval",
        "シナリオ3: 走っているターンの途中に届いたユーザーの発言でも承認が通る",
        True,
        scenario_3_mid_turn_human_reply_passes_approval,
    ),
    (
        "scenario_4_api_error_allows_retry_without_reapproval",
        "シナリオ4: 外部のAPIがエラーを返した操作は承認をやり直さずに再実行できる",
        True,
        scenario_4_api_error_allows_retry_without_reapproval,
    ),
    (
        "scenario_5_unlisted_op_wrong_target_tampered_body_changed_head_and_replay_are_blocked",
        "シナリオ5: 一覧に無い操作・別の対象・違う文面・head変化後のマージ・承認の使い回しは止まる",
        False,
        scenario_5_unlisted_op_wrong_target_tampered_body_changed_head_and_replay_are_blocked,
    ),
    (
        "scenario_6_board_choice_approval_passes_with_delimiter_wrapped_draft",
        "シナリオ6: ボードの選択肢で承認した操作が区切り行つきの文面でも通る",
        True,
        scenario_6_board_choice_approval_passes_with_delimiter_wrapped_draft,
    ),
]

failed = 0
for code_name, label, known_red, fn in SCENARIOS:
    try:
        ok, detail = fn()
    except Exception as exc:
        print(f"FAIL {code_name} ({label}) [harness error: {exc}]")
        failed = 1
        continue

    if mode == "strict":
        if ok:
            print(f"ok   {code_name} — {label} ({detail})")
        else:
            print(f"FAIL {code_name} — {label} ({detail})")
            failed = 1
    elif mode == "baseline":
        if known_red and not ok:
            print(f"ok   [baseline-red] {code_name} — {label} ({detail})")
        elif (not known_red) and ok:
            print(f"ok   [baseline-green] {code_name} — {label} ({detail})")
        else:
            want_state = "RED" if known_red else "GREEN"
            got_state = "GREEN" if ok else "RED"
            print(f"FAIL [baseline mismatch: want {want_state}, got {got_state}] {code_name} — {label} ({detail})")
            failed = 1
    else:
        # CI default mode (strict xfail): known red scenarios report XFAIL without failing; XPASS fails until known_red is cleared.
        if ok and known_red:
            print(f"FAIL [XPASS: known_red=False に更新してください] {code_name} — {label} ({detail})")
            failed = 1
        elif ok:
            print(f"ok   {code_name} — {label} ({detail})")
        elif known_red:
            print(f"XFAIL {code_name} — {label} [既知の失敗: {detail}]")
        else:
            print(f"FAIL {code_name} — {label} ({detail})")
            failed = 1

sys.exit(failed)
PY
