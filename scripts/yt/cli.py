"""YOUR TURN!!! 統合 CLI の composition root（唯一 yt.packs を import するモジュール）。"""
import argparse
import json
import os
import sys
from typing import List, Optional

from yt.config import pack_enabled


def _plugin_version() -> str:
    plugin_json = os.path.abspath(
        os.path.join(os.path.dirname(__file__), "..", "..", ".claude-plugin", "plugin.json")
    )
    try:
        with open(plugin_json, encoding="utf-8") as f:
            ver = json.load(f).get("version")
            if isinstance(ver, str) and ver.strip():
                return ver.strip()
    except (OSError, ValueError, AttributeError):
        pass
    return "unknown"


def _build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="yt",
        description="YOUR TURN!!! 統合コマンド",
        add_help=True,
    )
    p.add_argument("-V", "--version", action="version", version=f"your-turn {_plugin_version()}")
    sub = p.add_subparsers(dest="group", required=True)
    sub.add_parser("board", help="ボード読み書き補助 (pending/waiting/writes/mark-sent/receipt)", add_help=False)
    sub.add_parser("check", help="ボードと発生源の突き合わせ (missing/woken/done)", add_help=False)
    sub.add_parser("approval", help="ボードの返事からの 1 回きりの承認記録 (grant/status/resolve/revoke)", add_help=False)
    sub.add_parser("exec", help="ボードで承認済みの操作を承認記録から直接実行", add_help=False)
    sub.add_parser("watch-pr", help="PR の動きと CI を監視", add_help=False)
    sub.add_parser("github", help="GitHub PR 状態・patch-id 一括照会 (inspect-pr)", add_help=False)

    retro = sub.add_parser("retro", help="振り返り計測 (collect/reversals/metrics/sync-decisions/summary/insights/audit/nudge/watch)")
    retro_sub = retro.add_subparsers(dest="retro_cmd", required=True)
    retro_sub.add_parser("collect", help="振り返り材料の収集", add_help=False)
    retro_sub.add_parser("reversals", help="採用率・撤回率・散文棚卸し", add_help=False)
    retro_sub.add_parser("metrics", help="窓口メトリクス集計", add_help=False)
    retro_sub.add_parser("sync-decisions", help="判断履歴 JSONL の同期", add_help=False)
    retro_sub.add_parser("summary", help="判断履歴の集計サマリ", add_help=False)
    retro_sub.add_parser("insights", help="4 象限アウトカム・委譲マップ・仕組み化候補・計器健全性", add_help=False)
    retro_sub.add_parser("audit", help="未使用 MCP・スキル・権限ルール棚卸し", add_help=False)
    retro_sub.add_parser("nudge", help="未集計判断履歴に基づく振り返り案内判定", add_help=False)
    retro_sub.add_parser("watch", help="文書ルール導入後の再発監視 (add/list/close)", add_help=False)

    setup = sub.add_parser("setup", help="設定の自己点検 (check)")
    setup_sub = setup.add_subparsers(dest="setup_cmd", required=True)
    setup_sub.add_parser("check", help="環境・設定の自己点検", add_help=False)

    hook = sub.add_parser("hook", help="Claude Code フック実行")
    hook_sub = hook.add_subparsers(dest="hook_cmd", required=True)
    hook_sub.add_parser("session-start", add_help=False)
    hook_sub.add_parser("board-guard", add_help=False)
    hook_sub.add_parser("path-guard", add_help=False)
    hook_sub.add_parser("stop-gate", add_help=False)
    hook_sub.add_parser("stop-gate-post", add_help=False)
    hook_sub.add_parser("stop-gate-failure", add_help=False)
    hook_sub.add_parser("stop-check", add_help=False)
    return p


def _watch_pr_main(argv: List[str]) -> int:
    wp = argparse.ArgumentParser(prog="yt watch-pr")
    wp.add_argument("repo", help="owner/repo")
    wp.add_argument("pr", help="PR 番号")
    wp.add_argument("window", nargs="?", type=int, default=1200)
    wp.add_argument("interval", nargs="?", type=int, default=60)
    args = wp.parse_args(argv)
    if not pack_enabled("github", default=True):
        print("GitHub パックが無効です（config.json の packs.github を確認してください）", file=sys.stderr)
        return 1
    from yt.packs import github as github_pack

    return github_pack.watch_pr(args.repo, args.pr, window=args.window, interval=args.interval)


def main(argv: Optional[List[str]] = None) -> int:
    raw = list(sys.argv[1:] if argv is None else argv)
    p = _build_parser()
    if not raw or raw[0] in ("-h", "--help", "-V", "--version"):
        p.parse_args(raw)
        return 0

    group = raw[0]
    rest = raw[1:]

    if group == "board":
        from yt import board

        provider = None
        if rest[:1] == ["pending"] and "--plan" in rest and pack_enabled("github", default=True):
            from yt.packs import github as github_pack

            provider = github_pack.GitHubBoardProvider()
        board.main(rest, github_provider=provider)
        return 0
    if group == "check":
        from yt import board_check

        provider = None
        if pack_enabled("github", default=True):
            from yt.packs import github as github_pack

            provider = github_pack.GitHubBoardProvider()
        return board_check.main(rest, github_provider=provider)
    if group == "approval" and rest[:1] == ["worker-mode"]:
        from yt import worker_mode

        return worker_mode.main(rest[1:])
    if group == "approval":
        from yt import approval
        from yt.packs import github as github_pack

        gh_on = pack_enabled("github", default=True)
        return approval.main(
            rest,
            pr_meta_fetcher=github_pack.fetch_pr_meta if gh_on else None,
            diff_checker=github_pack.verify_pr_diff_unchanged if gh_on else None,
        )
    if group == "exec":
        from yt import exec_op

        fetchers = None
        if pack_enabled("github", default=True):
            from yt.packs import github as github_pack

            fetchers = {
                "meta": github_pack.fetch_pr_meta,
                "ci": github_pack.pr_checks_green,
                "diff_ok": github_pack.verify_pr_diff_unchanged,
                "release": github_pack.fetch_release_meta,
            }
        return exec_op.main(rest, fetchers=fetchers)
    if group == "watch-pr":
        return _watch_pr_main(rest)
    if group == "github":
        if not pack_enabled("github", default=True):
            print("GitHub パックが無効です（config.json の packs.github を確認してください）", file=sys.stderr)
            return 1
        from yt.packs import github as github_pack

        return github_pack.main_github(rest)
    if group == "retro":
        if rest and rest[0] in ("collect", "reversals", "metrics", "sync-decisions", "summary", "insights", "audit", "nudge", "watch"):
            rc, rem = rest[0], rest[1:]
        else:
            args, rem = p.parse_known_args(raw)
            rc = args.retro_cmd
        if rc == "collect":
            from yt import retro_collect

            retro_collect.main(rem)
            return 0
        if rc == "reversals":
            from yt import retro_reversals
            from yt.packs.github import collect_gh_commits

            return retro_reversals.main(rem, gh_commit_fetcher=collect_gh_commits)
        if rc == "metrics":
            from yt import retro_metrics

            return int(retro_metrics.main(rem) or 0)
        if rc == "sync-decisions":
            from yt import decisions

            return decisions.main_sync(rem)
        if rc == "summary":
            from yt import decisions

            return decisions.main_summary(rem)
        if rc == "insights":
            from yt import decisions

            return decisions.main_insights(rem)
        if rc == "audit":
            from yt import retro_audit

            return retro_audit.main(rem)
        if rc == "nudge":
            from yt import decisions

            return decisions.main_nudge(rem)
        if rc == "watch":
            from yt import decisions

            return decisions.main_watch(rem)
    if group == "setup":
        if rest and rest[0] == "check":
            sc, rem = rest[0], rest[1:]
        else:
            args, rem = p.parse_known_args(raw)
            sc = args.setup_cmd
        if sc == "check":
            from yt import setup_check

            return setup_check.main(rem)
    if group == "hook":
        if rest and rest[0] in (
            "session-start",
            "board-guard",
            "path-guard",
            "stop-gate",
            "stop-gate-post",
            "stop-gate-failure",
            "stop-check",
        ):
            hc, rem = rest[0], rest[1:]
            if any(tok in ("-h", "--help") for tok in rem):
                print(f"usage: yt hook {hc} (reads Claude Code hook JSON from stdin)")
                return 0
        else:
            args, rem = p.parse_known_args(raw)
            hc = args.hook_cmd
        if hc in ("board-guard", "path-guard", "stop-gate", "stop-check"):
            return _run_logged_hook(hc)
        return _run_hook(hc)

    p.error(f"unknown command: {group}")
    return 2


def _run_logged_hook(hc: str) -> int:
    """止める判定を出しうるフックを、標準入出力を写し取って実行し、出力を書き終えたあと止めた理由を記録する。"""
    try:
        from yt import stop_log
    except Exception:  # noqa: BLE001 - 記録できなくてもフックの判定は変えない
        return _run_hook(hc)
    real_in, real_out = sys.stdin, sys.stdout
    tin, tout = stop_log.Tee(real_in), stop_log.Tee(real_out)
    sys.stdin, sys.stdout = tin, tout
    try:
        return _run_hook(hc)
    finally:
        sys.stdin, sys.stdout = real_in, real_out
        try:
            real_out.flush()
        except Exception:  # noqa: BLE001
            pass
        stop_log.record(f"your-turn:{hc}", "".join(tout.seen), "".join(tin.seen))


def _run_hook(hc: str) -> int:
    if hc == "session-start":
        from yt import session_start

        return session_start.main()
    if hc == "board-guard":
        from yt import board_guard

        return board_guard.main()
    if hc == "path-guard":
        from yt import path_guard

        return path_guard.main()
    if hc == "stop-gate":
        from yt import stop_gate
        from yt.packs import github as github_pack

        gh_on = pack_enabled("github", default=True)
        fetchers = {
            "meta": github_pack.fetch_pr_meta,
            "ci": github_pack.pr_checks_green,
            "diff_ok": github_pack.verify_pr_diff_unchanged,
            "me": github_pack.current_login,
        } if gh_on else {}
        from yt import worker_mode

        return worker_mode.wrap(lambda: stop_gate.main(fetchers=fetchers, bot_check=github_pack.is_own_pr_bot_only_thread if gh_on else None))
    if hc == "stop-gate-post":
        from yt import stop_gate

        return stop_gate.main_post()
    if hc == "stop-gate-failure":
        from yt import stop_gate

        return stop_gate.main_failure()
    if hc == "stop-check":
        from yt import stop_check

        return stop_check.main()
    return 2
