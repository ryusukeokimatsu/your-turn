"""setup の初期段階と完了時に呼ばれる自己点検（前提のコマンド、設定ファイル、ボード URL）。

前提条件の正本定義（docs/configuration.md の「前提環境」節と yt-setup-check.test.sh で照合）。
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from typing import Any, List, Optional

from yt.config import config_paths, pack_enabled
from yt.markdown_util import iter_non_fenced_lines

PREREQ_REQUIRED_CMDS = ("python3",)
PREREQ_REQUIRED_AUTH_CMDS = ("gh",)
PREREQ_GITHUB_CMDS = ("git",)  # packs.github 有効時だけ点検する（stop-check の未 push 検知は packs.github によらず git を使う）
# 廃止済みの設定キー（残っていても無視し、WARN で知らせる）
REMOVED_CONFIG_KEYS = ("personalRepos", "execPreflight", "requiredSkills", "decidePairReview")


def _find_repo_root(start_dir: str) -> str:
    d = start_dir or ""
    if not d:
        return ""
    d = os.path.abspath(d)
    while not os.path.isdir(d):
        parent = os.path.dirname(d)
        if not parent or parent == d:
            return ""
        d = parent
    d = os.path.realpath(d)
    while True:
        if os.path.exists(os.path.join(d, ".git")):
            return d
        if d == "/":
            break
        parent = os.path.dirname(d)
        if not parent or parent == d:
            break
        d = parent
    return ""


def _pkg_install_hint(cmd: str) -> str:
    brew_pkg = "python" if cmd == "python3" else cmd
    apt_pkg = cmd
    if shutil.which("brew") is not None:
        return f"brew install {brew_pkg}"
    if shutil.which("apt-get") is not None:
        return f"sudo apt-get update && sudo apt-get install -y {apt_pkg}"
    return f"OS のパッケージマネージャで {cmd} を install"


def _cmd_why(cmd: str) -> str:
    if cmd == "python3":
        return "統合 CLI（scripts/yt.py）・全フック（session-start / board-guard / stop-check）・設定点検に必要です"
    return "YOUR TURN!!! の基本動作に必要です"


def _non_empty_arg(val: str) -> str:
    if not val.strip():
        raise argparse.ArgumentTypeError("空でない値を指定してください")
    return val


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt setup check")
    p.add_argument("--project", default=None, type=_non_empty_arg, help="対象リポジトリのディレクトリ")
    p.add_argument("--prereq-only", action="store_true")
    args = p.parse_args(argv)

    cfg_file, cfg_dir, profile_file = config_paths()
    project_dir = args.project or os.environ.get("YOUR_TURN_PROJECT_DIR") or os.getcwd()
    repo_root = _find_repo_root(project_dir)

    ng_count = 0

    def ok(msg: str) -> None:
        print(f"[OK]   {msg}")

    def warn(msg: str) -> None:
        print(f"[WARN] {msg}")

    def ng(msg: str) -> None:
        nonlocal ng_count
        print(f"[NG]   {msg}")
        ng_count += 1

    # 1A. 必須コマンド（python3）
    missing_core = 0
    for cmd in PREREQ_REQUIRED_CMDS:
        if shutil.which(cmd) is None:
            missing_core = 1
            ng(f"必須コマンド ({cmd}): 未導入 — {_cmd_why(cmd)}。直し方: [承認後実行可] {_pkg_install_hint(cmd)}")
    if missing_core == 0:
        ok(f"必須コマンド: {', '.join(PREREQ_REQUIRED_CMDS)} が利用可能")

    # 1B. gh とログイン状態
    gh_strict = 1
    gh_pack_on = pack_enabled("github", default=True, config_file=cfg_file)
    if not gh_pack_on:
        ok("必須ツール (gh): packs.github=false のため検査を省略")
    else:
        if os.path.isfile(profile_file) and os.path.getsize(profile_file) > 0:
            has_gh_issue = False
            with open(profile_file, encoding="utf-8", errors="ignore") as f:
                for _, raw_ln in iter_non_fenced_lines(f):
                    if re.match(r"^[ \t]*-[ \t]*(\*\*)?(課題の置き場|issue tracker)(\*\*)?[ \t]*[:：].*github", raw_ln, re.I):
                        has_gh_issue = True
                        break
            has_gh_remote = False
            if repo_root and shutil.which("git") is not None:
                try:
                    r = subprocess.run(["git", "-C", repo_root, "config", "--get", "remote.origin.url"], capture_output=True, text=True, timeout=5)
                    if "github.com" in (r.stdout or ""):
                        has_gh_remote = True
                except Exception:
                    pass
            if not has_gh_issue and not has_gh_remote:
                gh_strict = 0

        for gcmd in PREREQ_GITHUB_CMDS:
            if shutil.which(gcmd) is not None:
                ok(f"必須コマンド ({gcmd}): 利用可能（stop-check フックの未 push 確認と、PR・ブランチ操作が使う）")
                continue
            ng(
                f"必須コマンド ({gcmd}): 未導入 — stop-check フックが未 push のコミットと remote を確かめるのと、PR・ブランチ操作に必要です。"
                f"直し方: [承認後実行可] {_pkg_install_hint(gcmd)}"
            )
        for auth_cmd in PREREQ_REQUIRED_AUTH_CMDS:
            emit = ng if gh_strict == 1 else warn
            if shutil.which(auth_cmd) is None:
                emit(
                    f"必須ツール ({auth_cmd}): GitHub CLI が未導入 — PR・レビュー依頼・GitHub Issues の取得と PR マージ時の head SHA 検証に必要です。直し方: "
                    f"[承認後実行可] {_pkg_install_hint(auth_cmd)} で導入したあと、[本人操作・完了待ち] ターミナルで gh auth login を実行して本人がログインしてください"
                )
            else:
                try:
                    auth_r = subprocess.run([auth_cmd, "auth", "status"], capture_output=True, text=True, timeout=10)
                    auth_ok = auth_r.returncode == 0
                except Exception:
                    auth_ok = False
                if not auth_ok:
                    emit(
                        f"必須ツール ({auth_cmd}): GitHub CLI が未ログイン — PR・レビュー依頼・GitHub Issues の取得と PR マージ時の head SHA 検証に本人の認証が必要です。直し方: "
                        "[本人操作・完了待ち] ターミナルで gh auth login を実行し、ブラウザまたはトークンで本人がログインを完了してください"
                    )
                else:
                    ok(f"必須ツール ({auth_cmd}): 導入・ログイン済み（gh auth status 確認済み）")

    if args.prereq_only:
        return 1 if ng_count > 0 else 0

    # 2. 設定ファイル（config.json / profile.md）
    cfg_valid = False
    board_url = ""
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
            bad_packs_parts: List[str] = []
            if "packs" in cfg_data:
                pk = cfg_data["packs"]
                if not isinstance(pk, dict):
                    bad_packs_parts.append("packs(object以外)")
                else:
                    for k, v in pk.items():
                        if not isinstance(v, bool):
                            bad_packs_parts.append(f"{k}(boolean以外)")
            bad_evidence_prefixes_keys: List[str] = []
            for ev_key in ("evidenceUrlPrefixes", "approvalEvidenceUrlPrefixes"):
                if ev_key in cfg_data:
                    from yt.config import is_valid_evidence_url_prefix

                    ev_cfg = cfg_data[ev_key]
                    if not isinstance(ev_cfg, list) or any(not is_valid_evidence_url_prefix(el) for el in ev_cfg):
                        bad_evidence_prefixes_keys.append(ev_key)
            legacy_removed_keys = [k for k in REMOVED_CONFIG_KEYS if k in cfg_data]
            if isinstance(cfg_data.get("packs"), dict) and "pair" in cfg_data["packs"]:
                legacy_removed_keys.append("packs.pair")
            cfg_has_err = False
            if bad_url_type:
                ng(f"config.json の boardUrl は文字列で指定してください（現在: {bad_url_type}）")
                cfg_has_err = True
            if bad_packs_parts:
                ng(f"config.json の packs が不正です: {' '.join(bad_packs_parts)}（各パックの値は true/false のみ）")
                cfg_has_err = True
            for ev_key in bad_evidence_prefixes_keys:
                ng(f"config.json の {ev_key} は 'https://' で始まる URL 接頭辞の文字列配列で指定してください")
                cfg_has_err = True
            if legacy_removed_keys:
                warn(f"config.json に廃止されたキーが残っています（無視されます）: {', '.join(legacy_removed_keys)}")
            if not cfg_has_err:
                cfg_valid = True
                board_url = cfg_data.get("boardUrl") or ""
                ok(f"設定ファイル（フック用）: {cfg_file}")

    profile_valid = False
    if not os.path.isfile(profile_file):
        ng(f"プロフィールがありません: {profile_file}（/your-turn:setup を実行してください）")
    elif os.path.getsize(profile_file) == 0:
        ng(f"プロフィールが空です: {profile_file}")
    else:
        profile_valid = True
        ok(f"プロフィール（AI・人間用）: {profile_file}")

    # 3. ボード設定
    if cfg_valid:
        if not board_url:
            legacy_url = ""
            if profile_valid:
                try:
                    with open(profile_file, encoding="utf-8", errors="ignore") as f:
                        for ln in f:
                            m = re.search(r"ボード[ \t]*[:：].*(https://[^ \t\r\n)>`]+)", ln)
                            if m:
                                legacy_url = m.group(1)
                                break
                except OSError:
                    pass
            if legacy_url:
                warn(f"config.json の boardUrl が空ですが profile.md に旧形式の URL があります: {legacy_url}（/your-turn:setup で config.json へ集約できます）")
            else:
                warn("ボード URL が未設定（空文字）です: 会話出力モードで動作します（ボード画面を使う場合は Artifact を公開して config.json の boardUrl に保存してください）")
        elif re.match(r"^https://[^/\s]+/[^\s]+$", board_url):
            ok(f"ボード URL: {board_url}（Claude Code セッション内では read_db で到達も確認してください）")
        else:
            ng(f"ボード URL の形式が不正です（空白を含まない https://<host>/<path> で指定してください）: {board_url}")

    return 1 if ng_count > 0 else 0
