"""設定ファイル・状態ディレクトリ・パック有効状態・ボード ID の解決（Python 3.9+ 互換）。"""
import json
import os
import re
from typing import Any, Dict, Optional, Tuple


def plugin_root() -> str:
    env_root = os.environ.get("CLAUDE_PLUGIN_ROOT")
    if env_root:
        return env_root
    return os.path.realpath(os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", ".."))


def config_paths() -> Tuple[str, str, str]:
    """(config_file, config_dir, profile_file) を返す。"""
    env_cfg = os.environ.get("YOUR_TURN_CONFIG") or ""
    if env_cfg:
        cfg_file = env_cfg
        cfg_dir = os.environ.get("YOUR_TURN_CONFIG_DIR") or os.path.dirname(env_cfg)
    else:
        cfg_dir = os.environ.get("YOUR_TURN_CONFIG_DIR") or os.path.expanduser("~/.config/your-turn")
        cfg_file = os.path.join(cfg_dir, "config.json")
    return cfg_file, cfg_dir, os.path.join(cfg_dir, "profile.md")


def state_dir() -> str:
    return os.environ.get("YOUR_TURN_STATE_DIR") or os.path.join(
        os.path.expanduser("~"), ".local", "state", "your-turn"
    )


def approval_dir() -> str:
    return os.environ.get("YOUR_TURN_APPROVAL_DIR") or os.path.join(state_dir(), "approvals")


def board_guard_state_dir() -> str:
    return os.environ.get("BOARD_GUARD_STATE_DIR") or os.path.join(
        os.path.expanduser("~"), ".local", "state", "board-guard"
    )


def load_config(config_file: Optional[str] = None) -> Optional[Dict[str, Any]]:
    path = config_file or config_paths()[0]
    if not os.path.isfile(path):
        return None
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) else None


def pack_explicit(name: str, config_file: Optional[str] = None) -> Optional[bool]:
    """config.json の packs.<name> が真偽値で明示されていればその値を、未指定・不正なら None を返す。"""
    cfg = load_config(config_file)
    if not cfg:
        return None
    packs = cfg.get("packs")
    if isinstance(packs, dict) and isinstance(packs.get(name), bool):
        return packs[name]
    return None


def pack_enabled(name: str, default: bool = True, config_file: Optional[str] = None) -> bool:
    """config.json の packs.<name>（真偽値）を読む。未指定・解釈不能時は default を返す。"""
    explicit = pack_explicit(name, config_file=config_file)
    return default if explicit is None else explicit


def decide_pair_mode(config_file: Optional[str] = None) -> str:
    """config.json の decidePairReview（"all" | "off" または真偽値）を読む。未指定・解釈不能時は "all" を返す。"""
    cfg = load_config(config_file)
    if not cfg:
        return "all"
    val = cfg.get("decidePairReview")
    if isinstance(val, bool):
        return "all" if val else "off"
    if isinstance(val, str) and val.strip().lower() in ("all", "off"):
        return val.strip().lower()
    return "all"


def _board_id_from_url(url: str) -> str:
    u = (url or "").split("#", 1)[0].split("?", 1)[0].rstrip("/")
    return u.rsplit("/", 1)[-1] if u else ""


def resolve_board_id(config_file: Optional[str] = None, claude_md_override: Optional[str] = None) -> str:
    env_bid = os.environ.get("BOARD_GUARD_BOARD_ID") or ""
    if env_bid:
        return env_bid
    cfg_path_default, _, prof_path_default = config_paths()
    cfg_file = config_file or cfg_path_default
    if os.path.isfile(cfg_file):
        cfg = load_config(cfg_file) or {}
        board_url = cfg.get("boardUrl") if isinstance(cfg.get("boardUrl"), str) else ""
        if not board_url:
            prof = os.path.join(os.path.dirname(cfg_file), "profile.md") if config_file else prof_path_default
            if os.path.isfile(prof):
                try:
                    with open(prof, encoding="utf-8", errors="ignore") as f:
                        for line in f:
                            m = re.search(r"ボード[ \t]*[:：].*(https:[^ \t\r\n)>`]*)", line)
                            if m:
                                board_url = m.group(1)
                                break
                except OSError:
                    pass
        bid = _board_id_from_url(board_url)
        if bid:
            return bid
    md_path = claude_md_override if claude_md_override is not None else (os.environ.get("BOARD_GUARD_CLAUDE_MD") or "")
    if md_path and os.path.isfile(md_path):
        try:
            text = open(md_path, encoding="utf-8", errors="ignore").read()
            for name in ("YOUR TURN!!!", r"YOUR TURN\?", "やることボード"):
                m = re.search(rf".*{name}:.*(https:[^ \t\r\n)>]*)", text)
                if m:
                    return _board_id_from_url(m.group(1))
        except OSError:
            pass
    return ""
