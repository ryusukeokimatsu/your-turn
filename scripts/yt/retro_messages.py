"""振り返りで読む、期間内に人が打った発言の書き出し（読み取り専用。セッション記録は書き換えない）。"""
import argparse
import datetime
import glob
import json
import os
import re
import sys
from typing import Any, Dict, List, Optional

ISO_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}")
# 自動で差し込まれた札だけの行を、人の発言として数えない。
REMINDER = re.compile(
    r"<(system-reminder|artifact-view-context|command-message|command-name|command-args|local-command-stdout)\b[^>]*>.*?</\1>",
    re.S,
)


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


def collect_messages(since: str = "", projects_dir: str = "", tz_str: str = "+09:00") -> List[Dict[str, str]]:
    """期間内に人が打った発言を、時刻・セッション・直前の応答の末尾 200 字と一緒に、時刻順で返す。"""
    tz = _parse_tz(tz_str)
    proj = os.path.expanduser(projects_dir or "~/.claude/projects")
    messages: List[Dict[str, str]] = []
    if not os.path.isdir(proj):
        return messages
    for path in sorted(glob.glob(os.path.join(proj, "**", "*.jsonl"), recursive=True)):
        try:
            f = open(path, encoding="utf-8", errors="ignore")
        except OSError:
            continue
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
                day = _ts_to_local_day(ts, tz) if ts else ""
                msg_any = d.get("message") or {}
                content_any = msg_any.get("content") if isinstance(msg_any, dict) else None
                if d.get("type") == "assistant" and isinstance(content_any, list):
                    for xb in content_any:
                        if isinstance(xb, dict) and xb.get("type") == "text":
                            last_assistant = str(xb.get("text") or "")
                    continue
                if since and not (day and day >= since):
                    continue
                if d.get("type") != "user" or not _typed_by_human(d):
                    continue
                cleaned = REMINDER.sub("", _text_of(content_any) or "").strip()
                if cleaned:
                    messages.append(
                        {
                            "time": ts,
                            "session": os.path.relpath(path, proj),
                            "before": last_assistant[-200:],
                            "text": cleaned,
                        }
                    )
    messages.sort(key=lambda m: m["time"])
    return messages


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(prog="yt retro messages")
    p.add_argument("--since", default="", help="この日（YYYY-MM-DD、--tz の時刻で）以降の発言を書き出す")
    p.add_argument("--tz", default="+09:00", help="日を区切る時差。既定は +09:00")
    p.add_argument("--projects", default="", help="セッション記録フォルダ（既定 ~/.claude/projects）")
    p.add_argument("--out", required=True, help="人の発言を JSONL で書き出すファイルパス（リポジトリ外を指定）")
    args = p.parse_args(argv)
    if args.since and not re.fullmatch(r"\d{4}-\d{2}-\d{2}", args.since):
        sys.exit("--since は YYYY-MM-DD で指定してください")

    messages = collect_messages(since=args.since, projects_dir=args.projects, tz_str=args.tz)
    out_path = os.path.abspath(os.path.expanduser(args.out.strip()))
    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    fd = os.open(out_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as mf:
        for m_item in messages:
            mf.write(json.dumps(m_item, ensure_ascii=False) + "\n")
    try:
        os.chmod(out_path, 0o600)
    except OSError:
        pass
    print(json.dumps({"since": args.since or "all", "tz": args.tz, "messagesPath": out_path, "messagesCount": len(messages)}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
