"""設定ファイル・状態ディレクトリ・パック有効状態・ボード ID の解決（Python 3.9+ 互換）。"""
import json
import os
import re
from typing import Any, Dict, List, Optional, Tuple

from yt.markdown_util import iter_non_fenced_lines


def plugin_root() -> str:
    env_root = os.environ.get("CLAUDE_PLUGIN_ROOT")
    if env_root:
        return env_root
    return os.path.realpath(os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", ".."))


def plugin_version() -> str:
    """同梱の .claude-plugin/plugin.json の version を返す。読めなければ空文字。"""
    plugin_json = os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "..", ".claude-plugin", "plugin.json")
    try:
        with open(plugin_json, encoding="utf-8") as f:
            ver = json.load(f).get("version")
            if isinstance(ver, str) and ver.strip():
                return ver.strip()
    except (OSError, ValueError, AttributeError):
        pass
    return ""


def config_paths() -> Tuple[str, str, str]:
    """(config_file, config_dir, profile_file) を返す。"""
    env_cfg = os.environ.get("YOUR_TURN_CONFIG") or ""
    if env_cfg:
        cfg_file = os.path.expanduser(env_cfg)
        cfg_dir = os.path.expanduser(os.environ.get("YOUR_TURN_CONFIG_DIR") or os.path.dirname(cfg_file))
    else:
        cfg_dir = os.path.expanduser(os.environ.get("YOUR_TURN_CONFIG_DIR") or "~/.your-turn/config")
        cfg_file = os.path.join(cfg_dir, "config.json")
    return cfg_file, cfg_dir, os.path.join(cfg_dir, "profile.md")


def state_dir() -> str:
    return os.path.expanduser(os.environ.get("YOUR_TURN_STATE_DIR") or "~/.your-turn/state")


def board_guard_state_dir() -> str:
    return os.path.expanduser(os.environ.get("BOARD_GUARD_STATE_DIR") or os.path.join(state_dir(), "board-snapshots"))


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


STOP_SECTION = "止まる所"
LEGACY_RULES_SECTION = "優先する規則"
_EMPTY_PROFILE_VALUES = ("", "なし", "無し", "none", "n/a", "-")


def _profile_section_lines(heading: str, profile_path: Optional[str] = None) -> List[str]:
    """profile.md の `## <heading>` の節にある行を、字下げのまま返す（空行と、節の外の行は返さない）。"""
    path = profile_path or config_paths()[2]
    if not path or not os.path.isfile(path):
        return []
    out: List[str] = []
    in_section = False
    try:
        with open(path, encoding="utf-8", errors="ignore") as f:
            for _, raw_ln in iter_non_fenced_lines(f):
                s = raw_ln.rstrip("\r\n")
                hm = re.match(r"^#{1,6}[ \t]+(.*?)[ \t]*$", s)
                if hm:
                    in_section = hm.group(1).strip() == heading
                    continue
                if in_section and s.strip():
                    out.append(s.rstrip())
    except OSError:
        return []
    return out


def profile_stop_lines(profile_path: Optional[str] = None) -> List[str]:
    """profile.md の `## 止まる所` の節に利用者が書いた行を返す（無い・なし・<…> だけなら []）。

    止まる所の足し引きを、作業のセッションへの依頼文に要約せずそのまま埋めるために使う。
    """
    out = []
    for ln in _profile_section_lines(STOP_SECTION, profile_path):
        val = re.sub(r"^[-*][ \t]+", "", ln.strip())
        if val.lower() in _EMPTY_PROFILE_VALUES or (val.startswith("<") and val.endswith(">")):
            continue
        out.append(ln)
    return out


def profile_has_legacy_rules(profile_path: Optional[str] = None) -> bool:
    """profile.md に、読まなくなった `## 優先する規則` の節が残っているか。"""
    path = profile_path or config_paths()[2]
    if not path or not os.path.isfile(path):
        return False
    try:
        with open(path, encoding="utf-8", errors="ignore") as f:
            for _, raw_ln in iter_non_fenced_lines(f):
                hm = re.match(r"^#{1,6}[ \t]+(.*?)[ \t]*$", raw_ln.rstrip("\r\n"))
                if hm and hm.group(1).strip() == LEGACY_RULES_SECTION:
                    return True
    except OSError:
        pass
    return False


def board_items_cache_path(board_id: str = "") -> str:
    bid = (board_id or resolve_board_id() or "default").strip()
    safe_bid = re.sub(r"[^A-Za-z0-9_.-]+", "_", bid)[:64] or "default"
    base_dir = board_guard_state_dir()
    return os.path.join(base_dir, f"board-snapshot-{safe_bid}.json")


def board_handled_cache_path(board_id: str = "") -> str:
    p = board_items_cache_path(board_id)
    return p[:-5] + ".handled.json"


def board_claims_cache_path(board_id: str = "") -> str:
    p = board_items_cache_path(board_id)
    return p[:-5] + ".claims.json"


def _board_id_from_url(url: str) -> str:
    u = (url or "").split("#", 1)[0].split("?", 1)[0].rstrip("/")
    return u.rsplit("/", 1)[-1] if u else ""


def resolve_board_id() -> str:
    env_bid = os.environ.get("BOARD_GUARD_BOARD_ID") or ""
    if env_bid:
        return env_bid
    cfg = load_config() or {}
    return _board_id_from_url(cfg.get("boardUrl") if isinstance(cfg.get("boardUrl"), str) else "")
