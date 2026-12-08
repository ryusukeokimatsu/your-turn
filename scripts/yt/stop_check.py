"""Stop hook checking unpushed commits on upstream-tracked repos committed in session."""
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time
from typing import Dict, List, Optional, Tuple

from yt.config import config_paths, state_dir

SEGMENT_SEPS = {"&&", "||", ";", "|", "&", "\n"}
ENV_PREFIX_BINS = {"env", "command", "builtin", "nohup", "sudo"}
GIT_VALUE_OPTS = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--super-prefix", "--config-env"}
SESSION_TTL_SECONDS = 7 * 86400


def _stop_check_dir() -> str:
    return os.path.join(state_dir(), "stop-check")


def _session_key(session_id: str) -> str:
    sid = (session_id or "").strip() or "default"
    safe = re.sub(r"[^A-Za-z0-9_.-]+", "_", sid)[:48]
    digest = hashlib.sha256(sid.encode("utf-8")).hexdigest()[:16]
    return f"{safe}-{digest}"


def _session_files(session_id: str) -> Tuple[str, str]:
    d = _stop_check_dir()
    key = _session_key(session_id)
    return os.path.join(d, f"{key}.json"), os.path.join(d, f"{key}.asked")


def _purge_old_sessions(d: str, now_ts: float) -> None:
    if not os.path.isdir(d):
        return
    for fn in os.listdir(d):
        if not fn.endswith((".json", ".asked")):
            continue
        p = os.path.join(d, fn)
        try:
            if now_ts - os.path.getmtime(p) > SESSION_TTL_SECONDS:
                os.unlink(p)
        except OSError:
            pass


def _split_segments(command: str) -> List[List[str]]:
    if not command or not command.strip():
        return []
    try:
        lex = shlex.shlex(command, posix=True, punctuation_chars=";|&")
        lex.whitespace_split = True
        tokens = list(lex)
    except ValueError:
        return []
    segs: List[List[str]] = []
    cur: List[str] = []
    for tok in tokens:
        if tok in SEGMENT_SEPS:
            if cur:
                segs.append(cur)
                cur = []
        else:
            cur.append(tok)
    if cur:
        segs.append(cur)
    return segs


def extract_git_commit_dirs(command: str, base_cwd: str) -> List[str]:
    """Extract target directories for command-position `git commit` invocations."""
    commit_dirs: List[str] = []
    cur_cwd = base_cwd or os.getcwd()
    for seg in _split_segments(command):
        i = 0
        while i < len(seg) and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*=.*", seg[i]):
            i += 1
        while i < len(seg) and os.path.basename(seg[i]) in ENV_PREFIX_BINS:
            bin_name = os.path.basename(seg[i])
            i += 1
            if bin_name == "env":
                while i < len(seg) and (seg[i].startswith("-") or "=" in seg[i]):
                    if seg[i] in ("-C", "-u") and i + 1 < len(seg):
                        if seg[i] == "-C":
                            cur_cwd = os.path.join(cur_cwd, seg[i + 1]) if not os.path.isabs(seg[i + 1]) else seg[i + 1]
                        i += 2
                    else:
                        i += 1
            elif bin_name == "sudo":
                while i < len(seg) and seg[i].startswith("-"):
                    if seg[i] in ("-u", "-g", "-C", "-D") and i + 1 < len(seg):
                        i += 2
                    else:
                        i += 1
            else:
                while i < len(seg) and seg[i].startswith("-"):
                    i += 1
        if i >= len(seg):
            continue
        prog = os.path.basename(seg[i])
        if prog in ("cd", "chdir") and i + 1 < len(seg) and not seg[i + 1].startswith("-"):
            nxt = os.path.expanduser(seg[i + 1])
            cur_cwd = os.path.realpath(nxt if os.path.isabs(nxt) else os.path.join(cur_cwd, nxt))
            continue
        if prog != "git":
            continue
        repo_dir = cur_cwd
        j = i + 1
        while j < len(seg):
            opt = seg[j]
            if opt in GIT_VALUE_OPTS and j + 1 < len(seg):
                if opt == "-C":
                    cand = os.path.expanduser(seg[j + 1])
                    repo_dir = os.path.realpath(cand if os.path.isabs(cand) else os.path.join(repo_dir, cand))
                j += 2
                continue
            if any(opt.startswith(o + "=") for o in ("-C", "--git-dir", "--work-tree", "--namespace", "--super-prefix", "--config-env")):
                if opt.startswith("-C="):
                    cand = os.path.expanduser(opt.split("=", 1)[1])
                    repo_dir = os.path.realpath(cand if os.path.isabs(cand) else os.path.join(repo_dir, cand))
                j += 1
                continue
            if opt.startswith("-"):
                j += 1
                continue
            break
        if j < len(seg) and seg[j] == "commit":
            commit_dirs.append(os.path.realpath(repo_dir))
    return commit_dirs


def _git_toplevel(path_dir: str) -> str:
    if not path_dir or not os.path.isdir(path_dir):
        return ""
    try:
        r = subprocess.run(
            ["git", "-C", path_dir, "rev-parse", "--show-toplevel"],
            capture_output=True,
            text=True,
            timeout=3,
        )
    except (OSError, subprocess.TimeoutExpired):
        return ""
    if r.returncode != 0 or not r.stdout.strip():
        return ""
    return os.path.realpath(r.stdout.strip())


def record_commit_from_post(payload: Dict[str, object], fallback_cwd: str = "") -> int:
    """Record committed repositories seen during PostToolUse(Bash). Return count added/seen."""
    if str(payload.get("tool_name") or "") != "Bash":
        return 0
    tool_input = payload.get("tool_input")
    if not isinstance(tool_input, dict):
        return 0
    command = str(tool_input.get("command") or "")
    if "commit" not in command:
        return 0
    base_cwd = str(payload.get("cwd") or fallback_cwd or os.getcwd())
    dirs = extract_git_commit_dirs(command, base_cwd)
    if not dirs:
        return 0

    repos: List[str] = []
    for d in dirs:
        top = _git_toplevel(d)
        if top and top not in repos:
            repos.append(top)
    if not repos:
        return 0

    sess_id = str(payload.get("session_id") or "")
    sfile, _ = _session_files(sess_id)
    sdir = os.path.dirname(sfile)
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    _purge_old_sessions(sdir, time.time())

    existing: List[str] = []
    if os.path.isfile(sfile):
        try:
            with open(sfile, encoding="utf-8") as f:
                data = json.load(f)
            if isinstance(data, dict) and isinstance(data.get("repos"), list):
                existing = [str(x) for x in data["repos"] if isinstance(x, str)]
        except Exception:
            existing = []
    merged = list(existing)
    for r in repos:
        if r not in merged:
            merged.append(r)

    fd, tmp = tempfile.mkstemp(prefix=".sc.", suffix=".tmp", dir=sdir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump({"repos": merged, "updatedAt": time.time()}, f, ensure_ascii=False)
            f.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, sfile)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise
    return len(repos)


def _unpushed_status(repo_dir: str) -> Optional[Tuple[int, str]]:
    if not os.path.isdir(repo_dir):
        return None
    try:
        up = subprocess.run(
            ["git", "-C", repo_dir, "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"],
            capture_output=True,
            text=True,
            timeout=3,
        )
        if up.returncode != 0:
            return None
        cnt_r = subprocess.run(
            ["git", "-C", repo_dir, "rev-list", "--count", "@{u}..HEAD"],
            capture_output=True,
            text=True,
            timeout=3,
        )
        head_r = subprocess.run(
            ["git", "-C", repo_dir, "rev-parse", "HEAD"],
            capture_output=True,
            text=True,
            timeout=3,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if cnt_r.returncode != 0:
        return None
    try:
        count = int(cnt_r.stdout.strip() or "0")
    except ValueError:
        return None
    if count <= 0:
        return None
    return count, (head_r.stdout or "").strip()


def evaluate_stop(payload: Dict[str, object]) -> Optional[str]:
    """Return block reason if unpushed commits exist in session-committed repos, else None."""
    if not os.path.isfile(config_paths()[0]):
        return None
    if payload.get("stop_hook_active") is True:
        return None
    sess_id = str(payload.get("session_id") or "")
    sfile, asked_file = _session_files(sess_id)
    if not os.path.isfile(sfile):
        return None
    try:
        with open(sfile, encoding="utf-8") as f:
            data = json.load(f)
    except Exception:
        return None
    repos = [str(r) for r in (data.get("repos") or []) if isinstance(r, str)] if isinstance(data, dict) else []
    if not repos:
        return None

    pending: List[Tuple[str, int, str]] = []
    for r in sorted(set(repos)):
        st = _unpushed_status(r)
        if st is not None:
            pending.append((r, st[0], st[1]))
    if not pending:
        return None

    sig = hashlib.sha256(
        "\n".join(f"{r}\0{c}\0{h}" for r, c, h in pending).encode("utf-8")
    ).hexdigest()
    if os.path.isfile(asked_file):
        try:
            with open(asked_file, encoding="utf-8") as af:
                if af.read().strip() == sig:
                    return None
        except OSError:
            pass

    sdir = os.path.dirname(asked_file)
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    try:
        with open(asked_file, "w", encoding="utf-8") as af:
            af.write(sig + "\n")
    except OSError:
        pass

    lines = [f"- `{r}`: {cnt} 件の未 push コミット（`@{{u}}..HEAD`）" for r, cnt, _ in pending]
    return (
        "このセッションでコミットしたリポジトリに、上流追跡ブランチへ未 push のコミットが残っています:\n"
        + "\n".join(lines)
        + "\npush するか、このまま止める場合は停止を続行してください。"
    )


def main() -> int:
    try:
        raw = sys.stdin.read()
        if not raw.strip():
            return 0
        payload = json.loads(raw)
        if not isinstance(payload, dict):
            return 0
        reason = evaluate_stop(payload)
        if reason:
            print(json.dumps({"decision": "block", "reason": reason}, ensure_ascii=False))
    except Exception:
        return 0
    return 0
