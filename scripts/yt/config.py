"""設定ファイル・状態ディレクトリ・パック有効状態・ボード ID の解決（Python 3.9+ 互換）。"""
import json
import os
import re
import urllib.parse
from typing import Any, Dict, List, Optional, Set, Tuple

from yt.markdown_util import iter_non_fenced_lines


def plugin_root() -> str:
    env_root = os.environ.get("CLAUDE_PLUGIN_ROOT")
    if env_root:
        return env_root
    return os.path.realpath(os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", ".."))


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


def parse_profile_external_pair(profile_path: str) -> Tuple[bool, str]:
    """profile.md から外部モデル（pair）の有効状態と最後の有効記述文字列 (enabled, raw_head) を返す。"""
    if not profile_path or not os.path.isfile(profile_path):
        return False, ""
    enabled = False
    pair_raw = ""
    try:
        with open(profile_path, encoding="utf-8", errors="ignore") as f:
            for _, raw_ln in iter_non_fenced_lines(f):
                s = raw_ln.rstrip("\r\n")
                m = re.match(r"^[ \t]*-[ \t]*(?:\*\*)?([^:：*]+)(?:\*\*)?[ \t]*[:：][ \t]*(.*)$", s)
                if not m:
                    continue
                key, val = m.group(1).strip(), m.group(2).strip()
                kl = key.lower()
                if "外部モデル" not in key and "external model" not in kl and kl != "pair":
                    continue
                prev = None
                val_head = val
                while prev != val_head:
                    prev = val_head
                    val_head = re.sub(r"（[^（）]*）|\([^()]*\)", "", val_head)
                hs = val_head.strip()
                if hs.startswith("<") and hs.endswith(">"):
                    continue
                vl = hs.lower()
                if vl in ("", "なし", "無し", "none", "n/a", "-") or vl.startswith(
                    ("使わない", "無効", "disabled", "do not use", "off", "false", "no")
                ):
                    enabled = False
                    pair_raw = ""
                elif ("使う" in val_head) or any(
                    bool(re.search(rf"(?<![A-Za-z0-9_]){w}(?![A-Za-z0-9_])", val_head, re.I))
                    for w in ("enabled", "use", "codex", "agy", "gemini")
                ):
                    enabled = True
                    pair_raw = val_head
    except OSError:
        return False, ""
    return enabled, pair_raw


ROUTINE_POST_OPS_KEY = "定型の投稿操作"
_EMPTY_PROFILE_VALUES = ("", "なし", "無し", "none", "n/a", "-")


def profile_routine_post_ops(profile_path: Optional[str] = None) -> List[str]:
    """profile.md の `- 定型の投稿操作:` を、行の値と直下の字下げした行のまま返す（無い・なし・<…> なら []）。

    優先規則が AI 実行を許した定型の投稿操作（手順に定められたリアクション・定型の通知）を、作業のセッションへの依頼文と
    集める回の検査が同じ文言で使うため、要約せずそのまま返す。
    """
    path = profile_path or config_paths()[2]
    if not path or not os.path.isfile(path):
        return []
    out: List[str] = []
    capturing = False
    in_rules = False
    try:
        with open(path, encoding="utf-8", errors="ignore") as f:
            for _, raw_ln in iter_non_fenced_lines(f):
                s = raw_ln.rstrip("\r\n")
                if capturing:
                    if not s.strip():
                        continue
                    if s.startswith((" ", "\t")):
                        out.append(re.sub(r"^[-*][ \t]+", "", s.strip()))
                        continue
                    capturing = False
                hm = re.match(r"^#{1,6}[ \t]+(.*?)[ \t]*$", s)
                if hm:
                    # 「優先する規則」の節の中だけを読む（案・メモの節に書いた同じキーを有効な規則にしない）
                    in_rules = hm.group(1).strip() == "優先する規則"
                    continue
                if not in_rules:
                    continue
                m = re.match(r"^-[ \t]*(?:\*\*)?([^:：*]+)(?:\*\*)?[ \t]*[:：][ \t]*(.*)$", s)
                if not m or m.group(1).strip() != ROUTINE_POST_OPS_KEY:
                    continue
                val = m.group(2).strip()
                out = []
                if val.startswith("<") and val.endswith(">"):
                    continue
                if val.lower() not in _EMPTY_PROFILE_VALUES:
                    out.append(val)
                capturing = True
    except OSError:
        return []
    return out


def external_pair_enabled(config_file: Optional[str] = None) -> bool:
    """外部モデル（pair）が有効か返す（packs.pair 真偽値が最優先、未指定時は profile.md を参照、既定 False）。"""
    explicit = pack_explicit("pair", config_file=config_file)
    if explicit is not None:
        return explicit
    if config_file:
        prof = os.path.join(os.path.dirname(config_file), "profile.md")
    else:
        prof = config_paths()[2]
    return parse_profile_external_pair(prof)[0]


def decide_pair_mode(config_file: Optional[str] = None) -> str:
    """config.json の decidePairReview（"off"［既定］| "all" | "auto" または真偽値）から実効値（"all" | "off"）を返す。"""
    cfg = load_config(config_file)
    if cfg:
        val = cfg.get("decidePairReview")
        if isinstance(val, bool):
            return "all" if val else "off"
        if isinstance(val, str):
            norm = val.strip().lower()
            if norm == "all":
                return "all"
            if norm == "auto":
                return "all" if external_pair_enabled(config_file=config_file) else "off"
    return "off"


_STRICT_HTTPS_URL_RE = re.compile(r"^https://[A-Za-z0-9.-]+(?::\d+)?/[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]+$")
_STRICT_HTTPS_PREFIX_RE = re.compile(r"^https://[A-Za-z0-9.-]+(?::\d+)?(?:/[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]*)?$")


def is_valid_evidence_url_prefix(val: object) -> bool:
    if not isinstance(val, str):
        return False
    s = val.strip()
    if not _STRICT_HTTPS_PREFIX_RE.fullmatch(s):
        return False
    pu = urllib.parse.urlsplit(s)
    return pu.scheme == "https" and bool(pu.hostname) and not pu.username and not pu.password


def approval_evidence_url_prefixes(config_file: Optional[str] = None) -> Tuple[str, ...]:
    """config.json の evidenceUrlPrefixes（互換キー approvalEvidenceUrlPrefixes も認識）を返す。"""
    cfg = load_config(config_file)
    if not cfg:
        return ()
    raw = cfg.get("evidenceUrlPrefixes") if isinstance(cfg.get("evidenceUrlPrefixes"), list) else cfg.get("approvalEvidenceUrlPrefixes")
    if not isinstance(raw, list):
        return ()
    out: List[str] = []
    for el in raw:
        if is_valid_evidence_url_prefix(el):
            out.append(str(el).strip())
    return tuple(out)


def _matches_evidence_prefix(tok: str, pfx: str) -> bool:
    if "\\" in tok or re.search(r"%(?:2[ef]|5c)", tok, re.I):
        return False
    tu = urllib.parse.urlsplit(tok)
    pu = urllib.parse.urlsplit(pfx)
    if tu.scheme != "https" or pu.scheme != "https" or not tu.hostname or not pu.hostname:
        return False
    if tu.username or tu.password or tu.netloc.lower() != pu.netloc.lower():
        return False
    if any(seg in (".", "..") for seg in tu.path.split("/")):
        return False
    norm_pfx = pfx if pu.path else (pfx + "/")
    eff_pu_path = re.sub(r"/+", "/", pu.path or "/")
    norm_tu_path = re.sub(r"/+", "/", tu.path or "/")
    return (
        tok.startswith(norm_pfx)
        and len(tok) > len(norm_pfx)
        and (tu.path or "/").startswith(pu.path or "/")
        and norm_tu_path.startswith(eff_pu_path)
    )


def is_pure_evidence_note(note: str, config_file: Optional[str] = None) -> bool:
    """replyNote が設定済み証跡 URL 接頭辞に厳密一致する RFC 3986 ASCII URL のみで構成され、条件・追加指示を含まないかを判定する。"""
    s = (note or "").strip()
    if not s:
        return False
    prefixes = approval_evidence_url_prefixes(config_file=config_file)
    if not prefixes:
        return False
    tokens = s.split()
    if not tokens:
        return False
    return all(
        bool(_STRICT_HTTPS_URL_RE.fullmatch(tok))
        and any(_matches_evidence_prefix(tok, pfx) for pfx in prefixes)
        for tok in tokens
    )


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
