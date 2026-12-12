"""Read-only retro audit for unused MCP servers, unused skills, and stale allow rules."""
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

from yt.retro_collect import (
    DEFAULT_SKILLS,
    bash_reads,
    delegated_skills,
    extract_skill_files,
    normalize_own_skill,
)

ISO_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}")
ALLOW_RULE_RE = re.compile(r"^([A-Za-z0-9_.*-]+)(?:\((.*)\))?$")
ON_DEMAND_SKILLS = {"setup", "help"}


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


def _split_bash_segments(cmd: str) -> List[str]:
    if not cmd or not cmd.strip():
        return []
    segs: List[str] = []
    buf: List[str] = []
    quote: Optional[str] = None
    escape = False
    pending_heredocs: List[Any] = []
    i = 0
    n = len(cmd)

    def _flush_seg() -> None:
        seg = "".join(buf).strip()
        if seg:
            segs.append(seg)
        buf.clear()

    def _consume_heredocs(pos: int) -> int:
        for delim, strip_tabs in pending_heredocs:
            while pos < n:
                nl = cmd.find("\n", pos)
                if nl == -1:
                    raw_line = cmd[pos:]
                    pos = n
                else:
                    raw_line = cmd[pos:nl]
                    pos = nl + 1
                chk = raw_line[:-1] if raw_line.endswith("\r") else raw_line
                if strip_tabs:
                    chk = chk.lstrip("\t")
                if chk == delim:
                    break
        pending_heredocs.clear()
        return pos

    while i < n:
        ch = cmd[i]
        if quote == "'":
            buf.append(ch)
            if ch == "'":
                quote = None
            i += 1
            continue
        if escape:
            buf.append(ch)
            escape = False
            i += 1
            continue
        if ch == "\\":
            if i + 1 < n and cmd[i + 1] == "\n":
                i += 2
                continue
            buf.append(ch)
            escape = True
            i += 1
            continue
        if quote == '"':
            buf.append(ch)
            if ch == '"':
                quote = None
            i += 1
            continue
        if ch in ("'", '"'):
            quote = ch
            buf.append(ch)
            i += 1
            continue
        if ch == "#" and (not buf or buf[-1].isspace()):
            while i < n and cmd[i] != "\n":
                i += 1
            continue
        if ch == "<" and i + 1 < n and cmd[i + 1] == "<":
            if i + 2 < n and cmd[i + 2] == "<":
                buf.append("<<<")
                i += 3
                continue
            strip_tabs = i + 2 < n and cmd[i + 2] == "-"
            buf.append("<<-" if strip_tabs else "<<")
            j = i + (3 if strip_tabs else 2)
            while j < n and cmd[j] in (" ", "\t"):
                buf.append(cmd[j])
                j += 1
            d_chars: List[str] = []
            d_q: Optional[str] = None
            d_esc = False
            while j < n:
                dc = cmd[j]
                if d_esc:
                    d_chars.append(dc)
                    buf.append(dc)
                    d_esc = False
                    j += 1
                    continue
                if d_q:
                    buf.append(dc)
                    if dc == d_q:
                        d_q = None
                    else:
                        d_chars.append(dc)
                    j += 1
                    continue
                if dc in (" ", "\t", "\r", "\n", ";", "|", "&", "(", ")", "<", ">"):
                    break
                buf.append(dc)
                if dc in ("'", '"'):
                    d_q = dc
                elif dc == "\\":
                    d_esc = True
                else:
                    d_chars.append(dc)
                j += 1
            delim_str = "".join(d_chars)
            if delim_str:
                pending_heredocs.append((delim_str, strip_tabs))
            i = j
            continue
        if ch in (";", "|", "&", "\n", "(", ")"):
            _flush_seg()
            if ch == "\n":
                i += 1
                if pending_heredocs:
                    i = _consume_heredocs(i)
            elif ch in (";", "|", "&") and i + 1 < n and cmd[i + 1] == ch:
                i += 2
            else:
                i += 1
            continue
        if ch in (" ", "\t", "\r"):
            if buf and buf[-1] != " ":
                buf.append(" ")
            i += 1
            continue
        buf.append(ch)
        i += 1
    if quote is not None:
        return []
    _flush_seg()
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
    m = re.fullmatch(r"([+-])(\d{2}):(\d{2})", (raw or "+00:00").strip())
    if not m:
        sys.exit(f"--tz は +09:00 の形で指定してください: {raw}")
    sign = 1 if m.group(1) == "+" else -1
    return datetime.timezone(sign * datetime.timedelta(hours=int(m.group(2)), minutes=int(m.group(3))))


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
                        msg_old = d.get("message") or {}
                        content_old = msg_old.get("content") if isinstance(msg_old, dict) else None
                        if d.get("type") == "assistant" and isinstance(content_old, list):
                            for x in content_old:
                                if isinstance(x, dict) and x.get("type") == "tool_use":
                                    srv = _mcp_server_of_tool(str(x.get("name") or ""))
                                    if srv:
                                        out_of_window_mcps.add(srv)
                        continue
                    msg = d.get("message") or {}
                    content = msg.get("content") if isinstance(msg, dict) else None
                    if d.get("type") != "assistant" or not isinstance(content, list):
                        continue
                    for x in content:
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

    return {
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
    }


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt retro audit")
    p.add_argument("--since", default="", help="この日（YYYY-MM-DD、--tz の時刻で）以降のセッションを走査する")
    p.add_argument("--tz", default="+09:00", help="日を区切る時差。既定は +09:00")
    p.add_argument("--projects", default="", help="セッション記録フォルダ（既定 ~/.claude/projects）")
    p.add_argument("--skills", default="", help="スキルフォルダ")
    p.add_argument("--claude-json", default="", help="~/.claude.json の上書き")
    p.add_argument("--mcp-json", default="", help=".mcp.json の上書き")
    p.add_argument("--settings", default="", help="settings.json の上書き（読み取り専用）")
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
    print("\n".join(lines))
    return 0
