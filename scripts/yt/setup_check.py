"""setup の初期段階と完了時に呼ばれる自己点検（前提のコマンド、設定ファイル、ボード URL）。

前提条件の正本定義（docs/configuration.md の「前提環境」節と yt-setup-check.test.sh で照合）。
"""
import argparse
import json
import os
import re
import shutil
import sys
from typing import Any, List, Optional

from yt.config import config_paths, profile_legacy_notice

PREREQ_REQUIRED_CMDS = ("python3",)
# 廃止済みの設定キー（残っていても無視し、WARN で知らせる）
REMOVED_CONFIG_KEYS = ("requiredSkills", "decidePairReview", "packs")


def _pkg_install_hint(cmd: str) -> str:
    brew_pkg = "python" if cmd == "python3" else cmd
    if shutil.which("brew") is not None:
        return f"brew install {brew_pkg}"
    if shutil.which("apt-get") is not None:
        return f"sudo apt-get update && sudo apt-get install -y {cmd}"
    return f"OS のパッケージマネージャで {cmd} を install"


def _cmd_why(cmd: str) -> str:
    if cmd == "python3":
        return "統合 CLI（scripts/yt.py）・全フック（session-start / board-guard）・設定点検に必要です"
    return "YOUR TURN!!! の基本動作に必要です"


def _non_empty_arg(val: str) -> str:
    if not val.strip():
        raise argparse.ArgumentTypeError("空でない値を指定してください")
    return val


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt setup check")
    p.add_argument("--project", default=None, type=_non_empty_arg, help="対象リポジトリのディレクトリ（互換用）")
    p.add_argument("--prereq-only", action="store_true")
    args = p.parse_args(argv)

    cfg_file, _, profile_file = config_paths()

    ng_count = 0

    def ok(msg: str) -> None:
        print(f"[OK]   {msg}")

    def warn(msg: str) -> None:
        print(f"[WARN] {msg}")

    def ng(msg: str) -> None:
        nonlocal ng_count
        print(f"[NG]   {msg}")
        ng_count += 1

    # 1. 必須コマンド（python3 3.9+）
    missing_core = 0
    for cmd in PREREQ_REQUIRED_CMDS:
        if shutil.which(cmd) is None:
            missing_core = 1
            ng(f"必須コマンド ({cmd}): 未導入 — {_cmd_why(cmd)}。直し方: [承認後実行可] {_pkg_install_hint(cmd)}")
        elif cmd == "python3" and sys.version_info < (3, 9):
            missing_core = 1
            ng(f"必須コマンド ({cmd}): Python 3.9 以上が必要です。直し方: [承認後実行可] {_pkg_install_hint(cmd)}")
    if missing_core == 0:
        ok(f"必須コマンド: {', '.join(PREREQ_REQUIRED_CMDS)} が利用可能")

    if args.prereq_only:
        return 1 if ng_count > 0 else 0

    # 2. 設定ファイル（config.json / profile.md）
    cfg_valid = False
    board_url = ""
    board_store = ""
    if not os.path.isfile(cfg_file):
        ng(f"設定ファイルがありません: {cfg_file}（/your-turn:setup を実行してください）")
    else:
        cfg_data: Any = None
        try:
            with open(cfg_file, encoding="utf-8") as f:
                cfg_data = json.load(f)
        except Exception:
            cfg_data = None
        if not isinstance(cfg_data, dict):
            ng(f"config.json の JSON 構文が不正です: {cfg_file}")
        else:
            bad_url_type = ""
            if "boardUrl" in cfg_data and not isinstance(cfg_data["boardUrl"], str):
                bad_url_type = type(cfg_data["boardUrl"]).__name__
            legacy_removed_keys = [k for k in REMOVED_CONFIG_KEYS if k in cfg_data]
            cfg_has_err = False
            if bad_url_type:
                ng(f"config.json の boardUrl は文字列で指定してください（現在: {bad_url_type}）")
                cfg_has_err = True
            store = cfg_data.get("boardStore")
            if "boardStore" in cfg_data and not (isinstance(store, str) and store.strip()):
                ng(f"config.json の boardStore は、正本を置くフォルダのパスを文字列で指定してください（現在: {store!r}）")
                cfg_has_err = True
            mws = cfg_data.get("maxWorkSessions")
            if "maxWorkSessions" in cfg_data and (isinstance(mws, bool) or not isinstance(mws, int) or mws < 1):
                ng(f"config.json の maxWorkSessions は 1 以上の整数で指定してください（現在: {mws!r}）")
                cfg_has_err = True
            if legacy_removed_keys:
                warn(f"config.json に廃止されたキーが残っています（無視されます）: {', '.join(legacy_removed_keys)}")
            if not cfg_has_err:
                cfg_valid = True
                board_url = cfg_data.get("boardUrl") or ""
                board_store = os.path.expanduser(store.strip()) if isinstance(store, str) else ""
                ok(f"設定ファイル（フック用）: {cfg_file}")

    if not os.path.isfile(profile_file):
        ng(f"プロフィールがありません: {profile_file}（/your-turn:setup を実行してください）")
    elif os.path.getsize(profile_file) == 0:
        ng(f"プロフィールが空です: {profile_file}")
    else:
        ok(f"プロフィール（AI・人間用）: {profile_file}")
        legacy = profile_legacy_notice(profile_file)
        if legacy:
            warn(legacy)

    # 3. ボード設定
    if cfg_valid:
        if board_store:
            ok(f"ボードの正本（手元）: {board_store}（読み書きは yt.py board export / apply、ページは yt.py board serve）")
            if board_url and not re.match(r"^https?://[^/\s]+(/[^\s]*)?$", board_url):
                ng(f"ボード URL の形式が不正です（yt.py board serve が出した URL か、ほかの端末から開く経路の URL を指定してください）: {board_url}")
        elif not board_url:
            warn("ボード URL が未設定（空文字）です: 会話出力モードで動作します（ボード画面を使う場合は Artifact を公開して config.json の boardUrl に保存してください）")
        elif re.match(r"^https://[^/\s]+/[^\s]+$", board_url):
            ok(f"ボード URL: {board_url}（Claude Code セッション内では read_db で到達も確認してください）")
        else:
            ng(f"ボード URL の形式が不正です（空白を含まない https://<host>/<path> で指定してください）: {board_url}")

    return 1 if ng_count > 0 else 0
