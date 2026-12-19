"""Read-only retro audit for unused MCP servers, unused skills, stale allow rules, hook fires, and human message extraction."""
import argparse
import collections
import datetime
import fnmatch
import glob
import json
import os
import re
import sys
from typing import Any, Dict, List, Optional, Set

ISO_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}")
ALLOW_RULE_RE = re.compile(r"^([A-Za-z0-9_.*-]+)(?:\((.*)\))?$")
ON_DEMAND_SKILLS = {"setup", "help"}
REMINDER = re.compile(
    r"<(system-reminder|artifact-view-context|command-message|command-name|command-args|local-command-stdout)\b[^>]*>.*?</\1>",
    re.S,
)
READERS = {"cat", "sed", "head", "tail", "less", "more", "bat", "nl", "view"}
SKILL_FILE = re.compile(r"(?:^|[\s'\"/=])([a-z0-9-]+)/(SKILL\.md|(?:references|playbooks)/[^\s'\"|;&)<>]+\.md)")
DELEGATE = ("create_session", "start_session", "send_message")
NS_SKILL_RE = re.compile(r"(?<![A-Za-z0-9_/-])([a-z0-9-]+):([a-z0-9-]+)(?![a-z0-9-])")
DEFAULT_SKILLS = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "skills"))
LEGACY_SKILL_MAP = {
    "flow-board": "board",
    "flow-build": "work",
    "flow-decide": "work",
    "flow-pr-fix": "work",
    "flow-pr-review": "review",
    "flow-retro": "retro",
}


def normalize_own_skill(raw_name: Any, own_set: Set[str]) -> Optional[str]:
    """自プラグイン（your-turn: または無印）のスキル名（旧名を含む）を現行スキル名へ正規化する。他プラグインは None。"""
    if not isinstance(raw_name, str) or not raw_name:
        return None
    if ":" in raw_name:
        ns, _, short = raw_name.partition(":")
        if ns != "your-turn":
            return None
        mapped = LEGACY_SKILL_MAP.get(short, short)
        return mapped if mapped in own_set else None
    mapped = LEGACY_SKILL_MAP.get(raw_name, raw_name)
    return mapped if mapped in own_set else None


def _text_of(content: Any) -> Optional[str]:
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return None
    if any(isinstance(x, dict) and x.get("type") == "tool_result" for x in content):
        return None
    return "\n".join(str(x.get("text") or "") for x in content if isinstance(x, dict) and x.get("type") == "text")


def _typed_by_human(d: Dict[str, Any]) -> bool:
    origin = d.get("origin")
    kind = origin.get("kind") if isinstance(origin, dict) else None
    return bool(kind == "human" and not d.get("textNotTyped") and not d.get("isMeta") and not d.get("isSidechain"))


def _is_external_plugin_cache(path_str: str) -> bool:
    m = re.search(r"/plugins/cache/(.+?)/skills/", path_str)
    if not m:
        return False
    segs = [s for s in m.group(1).strip("/").split("/") if s]
    if len(segs) >= 3:
        plugin_name = segs[1]
    elif len(segs) >= 1:
        plugin_name = segs[0]
    else:
        return False
    return plugin_name != "your-turn"


def extract_skill_files(path_str: str, own_set: Set[str]) -> List[str]:
    if _is_external_plugin_cache(path_str):
        return []
    known = own_set | set(LEGACY_SKILL_MAP)
    out: List[str] = []
    for m in SKILL_FILE.finditer(path_str):
        raw_skill = m.group(1)
        if raw_skill not in known:
            continue
        if _is_external_plugin_cache(path_str[: m.end()]):
            continue
        mapped = LEGACY_SKILL_MAP.get(raw_skill, raw_skill)
        rel = m.group(2)
        if any(ch in rel for ch in "$*?{}") or ".." in rel.split("/"):
            continue
        if mapped in own_set:
            out.append(mapped + "/" + rel)
    return out


def bash_reads(command: str, own: Set[str]) -> List[str]:
    own_set = set(own)
    found: List[str] = []
    for part in re.split(r"\|\||&&|[|;\n]", command):
        words = part.split()
        if not words or os.path.basename(words[0]) not in READERS:
            continue
        found.extend(extract_skill_files(part, own_set))
    return found


def delegated_skills(name: str, inp: Dict[str, Any], own: Set[str]) -> Set[str]:
    if name != "Agent" and not name.endswith(DELEGATE):
        return set()
    own_set = set(own)
    text = " ".join(str(inp.get(k) or "") for k in ("prompt", "message", "description"))
    out: Set[str] = set()
    for m in NS_SKILL_RE.finditer(text):
        ns, short = m.group(1), m.group(2)
        if ns == "your-turn":
            mapped = LEGACY_SKILL_MAP.get(short, short)
            if mapped in own_set:
                out.add(mapped)
    cleaned = NS_SKILL_RE.sub(" ", text)
    for f in extract_skill_files(cleaned, own_set):
        out.add(f.split("/")[0])
    for leg, mapped in LEGACY_SKILL_MAP.items():
        if mapped in own_set and re.search(r"(?<![a-z0-9-])" + re.escape(leg) + r"(?![a-z0-9-])", cleaned):
            out.add(mapped)
    for s in own_set:
        if re.search(
            r"(?<![a-z0-9-])`?" + re.escape(s) + r"`?\s*(?:スキル|skill\b)"
            r"|(?:スキル|skill)\s*[:：]?\s*`?" + re.escape(s) + r"`?(?![a-z0-9-])",
            cleaned,
            re.I,
        ):
            out.add(s)
    return out


def _load_json(path: str) -> Any:
    if not path or not os.path.isfile(path):
        return None
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def _discover_config_mcps(claude_json: str, mcp_json: str) -> Set[str]:
    servers: Set[str] = set()
    cobj = _load_json(claude_json)
    if isinstance(cobj, dict):
        top_mcp = cobj.get("mcpServers")
        if isinstance(top_mcp, dict):
            servers.update(str(k) for k in top_mcp if str(k).strip())
        projs = cobj.get("projects")
        if isinstance(projs, dict):
            for pval in projs.values():
                if isinstance(pval, dict) and isinstance(pval.get("mcpServers"), dict):
                    servers.update(str(k) for k in pval["mcpServers"] if str(k).strip())
    mobj = _load_json(mcp_json)
    if isinstance(mobj, dict) and isinstance(mobj.get("mcpServers"), dict):
        servers.update(str(k) for k in mobj["mcpServers"] if str(k).strip())
    return servers


def _mcp_server_of_tool(tool_name: str) -> str:
    if not isinstance(tool_name, str) or not tool_name.startswith("mcp__"):
        return ""
    parts = tool_name.split("__", 2)
    return parts[1] if len(parts) == 3 and parts[1] else ""


def _read_allow_rules(settings_path: str) -> List[str]:
    sobj = _load_json(settings_path)
    if not isinstance(sobj, dict):
        return []
    perms = sobj.get("permissions")
    if not isinstance(perms, dict):
        return []
    allow = perms.get("allow")
    if not isinstance(allow, list):
        return []
    return [str(x).strip() for x in allow if isinstance(x, str) and x.strip()]


_HEREDOC_STRIP_RE = re.compile(
    r"<<(-?)\s*(?:'([^'\n]+)'|\"([^\"\n]+)\"|\\([^\s;\|\&\n]+)|([A-Za-z0-9_-]+))([^\n]*)\n(?:.*?)\n[ \t]*(?:\2|\3|\4|\5)(?=\n|$)",
    re.S,
)


def _split_bash_segments(cmd: str) -> List[str]:
    """Bash コマンド文字列から heredoc 本文を除き、区切り演算子で簡易分割する（読取専用棚卸し用）。"""
    if not cmd or not cmd.strip():
        return []
    stripped = _HEREDOC_STRIP_RE.sub(r"\6", cmd).replace("\\\n", " ")
    # 簡易クォート整合チェック（未閉クォートは空扱い）
    in_q: Optional[str] = None
    esc = False
    segs: List[str] = []
    buf: List[str] = []
    for ch in stripped:
        if esc:
            buf.append(ch)
            esc = False
            continue
        if in_q == "'":
            buf.append(ch)
            if ch == "'":
                in_q = None
            continue
        if ch == "\\":
            buf.append(ch)
            esc = True
            continue
        if in_q == '"':
            buf.append(ch)
            if ch == '"':
                in_q = None
            continue
        if ch in ("'", '"'):
            in_q = ch
            buf.append(ch)
            continue
        if ch in (";", "|", "&", "\n", "(", ")"):
            seg = " ".join("".join(buf).split())
            if seg:
                segs.append(seg)
            buf.clear()
            continue
        buf.append(ch)
    if in_q is not None:
        return []
    seg = " ".join("".join(buf).split())
    if seg:
        segs.append(seg)
    return segs


def _strip_env_prefix(seg: str) -> str:
    parts = seg.split()
    while parts and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", parts[0]):
        parts.pop(0)
    return " ".join(parts)


def _bash_rule_matched(pattern: str, observed_commands: List[str]) -> bool:
    pat = pattern.strip()
    if not pat:
        return bool(observed_commands)
    if pat.endswith(":*") or pat.endswith(" *"):
        prefix = pat[:-2].strip()
        if not prefix:
            return bool(observed_commands)
        for cmd in observed_commands:
            for raw_s in _split_bash_segments(cmd):
                for s in (raw_s, _strip_env_prefix(raw_s)):
                    if s == prefix or s.startswith(prefix + " ") or s.startswith(prefix + "\t"):
                        return True
        return False
    if "*" in pat or "?" in pat:
        for cmd in observed_commands:
            for raw_s in _split_bash_segments(cmd):
                for s in (raw_s, _strip_env_prefix(raw_s)):
                    if fnmatch.fnmatchcase(s, pat):
                        return True
        return False
    for cmd in observed_commands:
        for raw_s in _split_bash_segments(cmd):
            for s in (raw_s, _strip_env_prefix(raw_s)):
                if s == pat:
                    return True
    return False


def _mcp_rule_matched(rule: str, observed_tools: Set[str]) -> bool:
    if "*" in rule or "?" in rule:
        return any(fnmatch.fnmatchcase(t, rule) for t in observed_tools)
    return rule in observed_tools


def _parse_tz(raw: str) -> datetime.timezone:
    s = (raw or "+00:00").strip()
    if s in ("Z", "z"):
        return datetime.timezone.utc
    m = re.fullmatch(r"([+-])(\d{2}):(\d{2})", s)
    if not m:
        sys.exit(f"--tz は +09:00 または Z の形で指定してください: {raw}")
    hh, mm = int(m.group(2)), int(m.group(3))
    if hh > 23 or mm > 59:
        sys.exit(f"--tz の時差が範囲外です: {raw}")
    sign = 1 if m.group(1) == "+" else -1
    return datetime.timezone(sign * datetime.timedelta(hours=hh, minutes=mm))


def _ts_to_local_day(ts: str, tz: datetime.timezone) -> str:
    if not ISO_DATE_RE.match(ts):
        return ""
    try:
        dt = datetime.datetime.fromisoformat(ts.replace("Z", "+00:00"))
    except ValueError:
        return ts[:10]
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    return dt.astimezone(tz).strftime("%Y-%m-%d")


def run_audit(
    since: str = "",
    projects_dir: str = "",
    skills_dir: str = "",
    claude_json: str = "",
    mcp_json: str = "",
    settings_path: str = "",
    tz_str: str = "+09:00",
    out_messages: str = "",
) -> Dict[str, Any]:
    tz = _parse_tz(tz_str)
    proj = os.path.expanduser(projects_dir or "~/.claude/projects")
    sdir = os.path.expanduser(skills_dir or DEFAULT_SKILLS)
    cjson = os.path.expanduser(claude_json or "~/.claude.json")
    mjson = os.path.expanduser(mcp_json or ".mcp.json")
    sp = os.path.expanduser(settings_path or "~/.claude/settings.json")

    own_skills = (
        sorted(n for n in os.listdir(sdir) if os.path.isfile(os.path.join(sdir, n, "SKILL.md")))
        if os.path.isdir(sdir)
        else []
    )
    own_set = set(own_skills)
    skill_uses: collections.Counter = collections.Counter()

    configured_mcps = _discover_config_mcps(cjson, mjson)
    transcript_mcps: Set[str] = set()
    historical_mcps: Set[str] = set()
    mcp_calls: collections.Counter = collections.Counter()
    observed_mcp_tools: Set[str] = set()
    observed_bash_cmds: List[str] = []
    messages: List[Dict[str, str]] = []
    want_msgs = bool(out_messages and out_messages.strip())
    min_date: str = ""
    max_date: str = ""

    if os.path.isdir(proj):
        for path in sorted(glob.glob(os.path.join(proj, "**", "*.jsonl"), recursive=True)):
            try:
                f = open(path, encoding="utf-8", errors="ignore")
            except OSError:
                continue
            file_in_window = not since
            dated_sys_mcps: Set[str] = set()
            undated_sys_mcps: Set[str] = set()
            out_of_window_mcps: Set[str] = set()
            last_assistant = ""
            with f:
                for line in f:
                    try:
                        d = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(d, dict):
                        continue
                    raw_ts = d.get("timestamp")
                    ts = raw_ts.strip() if isinstance(raw_ts, str) else ""
                    d_str = _ts_to_local_day(ts, tz) if ts else ""
                    ts_valid = bool(d_str)
                    in_window = (not since) or (ts_valid and d_str >= since)
                    if in_window and ts_valid:
                        file_in_window = True
                        if not min_date or d_str < min_date:
                            min_date = d_str
                        if not max_date or d_str > max_date:
                            max_date = d_str

                    msg_any = d.get("message") or {}
                    content_any = msg_any.get("content") if isinstance(msg_any, dict) else None
                    if want_msgs and d.get("type") == "assistant" and isinstance(content_any, list):
                        for xb in content_any:
                            if isinstance(xb, dict) and xb.get("type") == "text":
                                last_assistant = str(xb.get("text") or "")

                    if d.get("type") == "system":
                        row_mcps: Set[str] = set()
                        for ms in d.get("mcp_servers") or []:
                            if isinstance(ms, dict) and ms.get("name"):
                                row_mcps.add(str(ms["name"]))
                            elif isinstance(ms, str) and ms.strip():
                                row_mcps.add(ms.strip())
                        for tn in d.get("tools") or []:
                            if isinstance(tn, str):
                                srv = _mcp_server_of_tool(tn)
                                if srv:
                                    row_mcps.add(srv)
                        if ts_valid:
                            if in_window:
                                dated_sys_mcps.update(row_mcps)
                            else:
                                out_of_window_mcps.update(row_mcps)
                        else:
                            undated_sys_mcps.update(row_mcps)
                        continue
                    if not in_window:
                        if d.get("type") == "assistant" and isinstance(content_any, list):
                            for x in content_any:
                                if isinstance(x, dict) and x.get("type") == "tool_use":
                                    srv = _mcp_server_of_tool(str(x.get("name") or ""))
                                    if srv:
                                        out_of_window_mcps.add(srv)
                        continue
                    if want_msgs and d.get("type") == "user" and _typed_by_human(d):
                        raw_txt = _text_of(content_any)
                        cleaned_txt = REMINDER.sub("", raw_txt or "").strip()
                        if cleaned_txt:
                            messages.append(
                                {
                                    "time": ts,
                                    "session": os.path.relpath(path, proj),
                                    "before": last_assistant[-200:],
                                    "text": cleaned_txt,
                                }
                            )
                    if d.get("type") != "assistant" or not isinstance(content_any, list):
                        continue
                    for x in content_any:
                        if not isinstance(x, dict) or x.get("type") != "tool_use":
                            continue
                        name = str(x.get("name") or "")
                        inp = x.get("input") if isinstance(x.get("input"), dict) else {}
                        if name.startswith("mcp__"):
                            observed_mcp_tools.add(name)
                            srv = _mcp_server_of_tool(name)
                            if srv:
                                mcp_calls[srv] += 1
                        if name == "Bash":
                            cmd = str(inp.get("command") or "")
                            if cmd:
                                observed_bash_cmds.append(cmd)
                            for sf in bash_reads(cmd, own_set):
                                skill_uses[sf.split("/")[0]] += 1
                        elif name == "Skill" and inp.get("skill"):
                            mapped = normalize_own_skill(inp["skill"], own_set)
                            if mapped is not None:
                                skill_uses[mapped] += 1
                        elif name == "Read":
                            for sf in extract_skill_files(str(inp.get("file_path") or ""), own_set):
                                skill_uses[sf.split("/")[0]] += 1
                        for ds in delegated_skills(name, inp, own_set):
                            skill_uses[ds] += 1
            transcript_mcps.update(dated_sys_mcps)
            if file_in_window:
                transcript_mcps.update(undated_sys_mcps)
            else:
                historical_mcps.update(undated_sys_mcps)
            historical_mcps.update(out_of_window_mcps)

    all_mcps = sorted(configured_mcps | transcript_mcps | set(mcp_calls.keys()))
    historical_only_mcps = sorted(historical_mcps - set(all_mcps))
    unused_mcps = [m for m in all_mcps if mcp_calls[m] == 0]
    unused_skills = [s for s in own_skills if skill_uses[s] == 0 and s not in ON_DEMAND_SKILLS]
    unused_on_demand_skills = [s for s in own_skills if skill_uses[s] == 0 and s in ON_DEMAND_SKILLS]

    allow_rules = _read_allow_rules(sp)
    stale_allow: List[str] = []
    unclassified_allow: List[str] = []
    for rule in allow_rules:
        m = ALLOW_RULE_RE.match(rule)
        if not m:
            unclassified_allow.append(rule)
            continue
        tname, pat = m.group(1), m.group(2)
        if tname == "Bash":
            if not _bash_rule_matched(pat or "", observed_bash_cmds):
                stale_allow.append(rule)
        elif tname.startswith("mcp__"):
            if not _mcp_rule_matched(tname, observed_mcp_tools):
                stale_allow.append(rule)
        else:
            unclassified_allow.append(rule)

    observed_days: Optional[int] = None
    if min_date and max_date:
        try:
            d0 = datetime.date.fromisoformat(min_date)
            d1 = datetime.date.fromisoformat(max_date)
            observed_days = (d1 - d0).days + 1
        except ValueError:
            observed_days = None

    connector_injected_mcps = sorted(set(all_mcps) - configured_mcps)
    if observed_days is None:
        confidence = "no_data"
    elif observed_days < 14:
        confidence = "low_sample_window"
    else:
        confidence = "normal"

    from yt.stop_log import stop_log_available, summarize_stop_log

    since_utc_iso = ""
    if since:
        try:
            sd = datetime.date.fromisoformat(since)
            since_utc_iso = (
                datetime.datetime(sd.year, sd.month, sd.day, 0, 0, 0, tzinfo=tz)
                .astimezone(datetime.timezone.utc)
                .strftime("%Y-%m-%dT%H:%M:%SZ")
            )
        except ValueError:
            since_utc_iso = f"{since}T00:00:00Z"

    log_available = stop_log_available()
    all_hook_fires = summarize_stop_log() if log_available else {}
    hook_fires = summarize_stop_log(since_iso=since_utc_iso) if log_available else {}
    configured_hooks: List[str] = []
    unverified_log_hooks: List[str] = []
    try:
        if os.path.isfile(sp):
            with open(sp, encoding="utf-8") as sf:
                s_obj = json.load(sf)
            raw_hooks = s_obj.get("hooks") if isinstance(s_obj, dict) else None
            if isinstance(raw_hooks, dict):
                seen_hk = set()
                for ev_entries in raw_hooks.values():
                    if not isinstance(ev_entries, list):
                        continue
                    for ent in ev_entries:
                        for h_item in (ent.get("hooks") or []) if isinstance(ent, dict) else []:
                            cmd_s = str(h_item.get("command") or "") if isinstance(h_item, dict) else ""
                            m_sh = re.search(r"([^\s\"']*/)?([A-Za-z0-9_.-]+)\.(sh|py)\b", cmd_s)
                            if m_sh:
                                hname = m_sh.group(2)
                                if hname not in seen_hk:
                                    seen_hk.add(hname)
                                    configured_hooks.append(hname)
                                    if hname not in all_hook_fires:
                                        home_dir = os.path.expanduser("~")
                                        raw_prefix = (m_sh.group(1) or "").replace("${HOME}", home_dir).replace("$HOME", home_dir)
                                        full_cand = os.path.expanduser(f"{raw_prefix}{hname}.{m_sh.group(3)}") if raw_prefix else ""
                                        verified_log = False
                                        if full_cand and os.path.isfile(full_cand) and "$" not in full_cand:
                                            try:
                                                src_txt = open(full_cand, encoding="utf-8", errors="ignore").read()
                                                py_sib = full_cand[:-3] + ".py" if full_cand.endswith(".sh") else ""
                                                if py_sib and os.path.isfile(py_sib):
                                                    src_txt += "\n" + open(py_sib, encoding="utf-8", errors="ignore").read()
                                                helper_sl = os.path.join(os.path.dirname(full_cand), "stop-log.py")
                                                if os.path.isfile(helper_sl) and os.path.realpath(helper_sl) != os.path.realpath(full_cand):
                                                    src_txt += "\n" + open(helper_sl, encoding="utf-8", errors="ignore").read()
                                                env_sl = bool((os.environ.get("STOP_LOG_FILE") or "").strip())
                                                if (env_sl and re.search(r"stop-log|STOP_LOG_FILE|record_stop_log", src_txt)) or (
                                                    not env_sl and re.search(r"\.your-turn[^\n]*stop-log|yt\.py|record_stop_log", src_txt)
                                                ):
                                                    verified_log = True
                                            except OSError:
                                                pass
                                        if not verified_log:
                                            unverified_log_hooks.append(hname)
    except (OSError, ValueError):
        pass
    unverified_set = set(unverified_log_hooks)
    zero_fire_hooks = (
        [hk for hk in configured_hooks if hk not in unverified_set and hook_fires.get(hk, 0) == 0]
        if log_available
        else []
    )

    messages_path_out: Optional[str] = None
    messages_count_out: Optional[int] = None
    if want_msgs:
        messages.sort(key=lambda m: m["time"])
        messages_path_out = os.path.abspath(os.path.expanduser(out_messages.strip()))
        os.makedirs(os.path.dirname(messages_path_out) or ".", exist_ok=True)
        m_fd = os.open(messages_path_out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(m_fd, "w", encoding="utf-8") as mf:
            for m_item in messages:
                mf.write(json.dumps(m_item, ensure_ascii=False) + "\n")
        try:
            os.chmod(messages_path_out, 0o600)
        except OSError:
            pass
        messages_count_out = len(messages)

    result: Dict[str, Any] = {
        "since": since or "all",
        "tz": tz_str,
        "observedFrom": min_date or None,
        "observedTo": max_date or None,
        "observedDays": observed_days,
        "confidence": confidence,
        "configuredMcps": sorted(configured_mcps),
        "connectorInjectedMcps": connector_injected_mcps,
        "discoveredMcps": all_mcps,
        "historicalOnlyMcps": historical_only_mcps,
        "mcpCalls": {m: int(mcp_calls[m]) for m in all_mcps},
        "unusedMcps": unused_mcps,
        "ownSkills": own_skills,
        "unusedSkills": unused_skills,
        "unusedOnDemandSkills": unused_on_demand_skills,
        "staleAllowCandidates": stale_allow,
        "unclassifiedAllowRules": unclassified_allow,
        "stopLogAvailable": log_available,
        "hookFires": dict(sorted(hook_fires.items())),
        "configuredUserHooks": configured_hooks,
        "unverifiedLogHooks": unverified_log_hooks,
        "zeroFireHooks": zero_fire_hooks,
    }
    if messages_path_out is not None:
        result["messagesPath"] = messages_path_out
        result["messagesCount"] = messages_count_out
    return result


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt retro audit")
    p.add_argument("--since", default="", help="この日（YYYY-MM-DD、--tz の時刻で）以降のセッションを走査する")
    p.add_argument("--tz", default="+09:00", help="日を区切る時差。既定は +09:00")
    p.add_argument("--projects", default="", help="セッション記録フォルダ（既定 ~/.claude/projects）")
    p.add_argument("--skills", default="", help="スキルフォルダ")
    p.add_argument("--claude-json", default="", help="~/.claude.json の上書き")
    p.add_argument("--mcp-json", default="", help=".mcp.json の上書き")
    p.add_argument("--settings", default="", help="settings.json の上書き（読み取り専用）")
    p.add_argument("--out-messages", default="", help="期間内の人の発言を JSONL で書き出すファイルパス（リポジトリ外を指定）")
    p.add_argument("--json", action="store_true", help="JSON 形式で出力する")
    args = p.parse_args(argv)
    if args.since and not re.fullmatch(r"\d{4}-\d{2}-\d{2}", args.since):
        sys.exit("--since は YYYY-MM-DD で指定してください")

    res = run_audit(
        since=args.since,
        projects_dir=args.projects,
        skills_dir=args.skills,
        claude_json=args.claude_json,
        mcp_json=args.mcp_json,
        settings_path=args.settings,
        tz_str=args.tz,
        out_messages=args.out_messages,
    )
    if args.json:
        print(json.dumps(res, ensure_ascii=False, indent=2))
        return 0

    lines = [
        f"# 振り返り棚卸し監査（{res['since']}、UTC{res['tz']}）",
    ]
    if res.get("observedFrom") and res.get("observedTo"):
        span = f"{res['observedFrom']} 〜 {res['observedTo']}（{res['observedDays']} 日間）"
        if res["since"] == "all":
            lines.append(f"- 集計期間: {span}（全期間走査。※直近使っていないツールを棚卸しするには `--since YYYY-MM-DD` を指定してください）")
        else:
            lines.append(f"- 集計期間: {span}")
        if res.get("confidence") == "low_sample_window":
            lines.append(
                f"- ⚠️ **集計期間が短い（{res['observedDays']} 日間）**: 週次スキルや低頻度 allow ルールが未使用候補に混じるため、棚卸し判断には 14〜30 日以上を推奨します。"
            )
    elif res["since"] == "all":
        lines.append("- 集計期間: 対象ログなし（※直近の棚卸しには `--since YYYY-MM-DD` を指定してください）")
        lines.append("- ⚠️ **対象ログが 0 件（confidence: no_data）**: 観測データが無いため未使用候補の棚卸し判断は保留してください。")
    else:
        lines.append(f"- 集計期間: 対象ログなし（`--since {res['since']}` 以降に該当セッションがありません）")
        lines.append("- ⚠️ **対象ログが 0 件（confidence: no_data）**: 観測データが無いため未使用候補の棚卸し判断は保留してください。")
    lines.extend(
        [
            "",
            "## 0 呼び出しの MCP サーバー",
            f"- 期間内・設定から検出された MCP: {len(res['discoveredMcps'])} 件（設定ファイル定義: {len(res['configuredMcps'])} 件 / コネクタ・プラグイン注入: {len(res['connectorInjectedMcps'])} 件）",
        ]
    )
    if res["unusedMcps"]:
        for m in res["unusedMcps"]:
            lines.append(f"- `{m}` (0 calls)")
    else:
        lines.append("- 0 呼び出しの MCP はありません")
    if res.get("historicalOnlyMcps"):
        lines.append(
            f"- （参考）期間外ログにのみ登場した MCP: {len(res['historicalOnlyMcps'])} 件（削除済みまたは別プロジェクト専用のため対象外）"
        )

    lines.extend(["", "## 未使用の同梱スキル（日常運用）"])
    if res["unusedSkills"]:
        for s in res["unusedSkills"]:
            lines.append(f"- `{s}` (0 uses)")
    else:
        lines.append("- 未使用の日常運用スキルはありません")
    if res.get("unusedOnDemandSkills"):
        od = ", ".join(f"`{s}`" for s in res["unusedOnDemandSkills"])
        lines.append(f"- （参考）非常駐・初回用スキル（0 uses）: {od}")

    lines.extend(["", "## 未使用候補の permissions.allow ルール（読み取り専用・自動削除なし）"])
    if res["staleAllowCandidates"]:
        for r in res["staleAllowCandidates"]:
            lines.append(f"- `{r}`")
    else:
        lines.append("- 未使用候補はありません")
    if res["unclassifiedAllowRules"]:
        lines.append(f"- 対象外の allow ルール（判定保留）: {len(res['unclassifiedAllowRules'])} 件")

    lines.extend(["", "## フック発火実績（stop-log / 発火数と廃止・見直し確認）"])
    if res.get("hookFires"):
        for hk, cnt in res["hookFires"].items():
            lines.append(f"- `{hk}`: {cnt} 件の停止")
    else:
        lines.append("- 期間内の停止ログ記録はありません")
    if res.get("zeroFireHooks"):
        lines.append(
            f"- 期間内発火 0 件の個人フック（抑止中か不要化の点検候補）: {', '.join(f'`{h}`' for h in res['zeroFireHooks'])}"
        )
    if res.get("messagesPath") is not None:
        lines.extend(["", "## 抽出した人の発言", f"- {res['messagesCount']} 件（出力: `{res['messagesPath']}`）"])
    print("\n".join(lines))
    return 0
