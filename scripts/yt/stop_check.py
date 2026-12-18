"""Stop hook checking unpushed commits on upstream-tracked repos committed in session."""
from contextlib import contextmanager
import fcntl
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time
from typing import Dict, Iterator, List, Optional, Tuple

from yt.config import config_paths, state_dir

SEGMENT_SEP_CHARS = {";", "|", "&", "\n"}
GIT_VALUE_OPTS = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--super-prefix", "--config-env"}
COMMIT_VALUE_OPTS = {
    "-m", "--message", "-F", "--file", "-C", "--reuse-message", "-c", "--reedit-message",
    "--fixup", "--squash", "--author", "--date", "-t", "--template", "--cleanup",
    "--trailer", "--pathspec-from-file",
}
COMMIT_SHORT_VALUE_CHARS = {"m", "F", "C", "c", "t"}
NON_COMMIT_FLAGS = {"--dry-run", "--short", "--porcelain", "--long", "-h", "--help"}
SESSION_TTL_SECONDS = 7 * 86400


def _stop_check_dir() -> str:
    return os.path.join(state_dir(), "stop-check")


def _session_key(session_id: str) -> str:
    sid = (session_id or "").strip() or "default"
    safe = re.sub(r"[^A-Za-z0-9_.-]+", "_", sid)[:48]
    digest = hashlib.sha256(sid.encode("utf-8")).hexdigest()[:16]
    return f"{safe}-{digest}"


def _session_files(session_id: str) -> Tuple[str, str, str]:
    d = _stop_check_dir()
    key = _session_key(session_id)
    return (
        os.path.join(d, f"{key}.json"),
        os.path.join(d, f"{key}.asked"),
        os.path.join(d, f"{key}.lock"),
    )


@contextmanager
def _session_lock(lock_path: str) -> Iterator[None]:
    os.makedirs(os.path.dirname(lock_path), mode=0o700, exist_ok=True)
    with open(lock_path, "a+", encoding="utf-8") as lock_f:
        fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)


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
        lex = shlex.shlex(command, posix=True, punctuation_chars=";|&()\n")
        lex.whitespace = " \t\r"
        lex.whitespace_split = True
        tokens = list(lex)
    except ValueError:
        return []
    segs: List[List[str]] = []
    cur: List[str] = []
    for tok in tokens:
        if tok in ("(", ")") or (tok and set(tok) <= SEGMENT_SEP_CHARS):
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
            rest = seg[j + 1 :]
            has_dry = False
            k = 0
            while k < len(rest):
                opt = rest[k]
                if opt == "--":
                    break
                if opt in NON_COMMIT_FLAGS:
                    has_dry = True
                    break
                if opt in COMMIT_VALUE_OPTS:
                    if k + 1 < len(rest):
                        k += 2
                    else:
                        k += 1
                    continue
                if opt.startswith("--") and any(opt.startswith(o + "=") for o in COMMIT_VALUE_OPTS if o.startswith("--")):
                    k += 1
                    continue
                if opt.startswith("-") and not opt.startswith("--") and len(opt) > 2:
                    consumed_next = False
                    for idx_c, ch in enumerate(opt[1:]):
                        if ch in COMMIT_SHORT_VALUE_CHARS:
                            if idx_c == len(opt) - 2 and k + 1 < len(rest):
                                consumed_next = True
                            break
                        if ch == "h":
                            has_dry = True
                            break
                    if has_dry:
                        break
                    k += 2 if consumed_next else 1
                    continue
                k += 1
            if not has_dry:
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


def _git_head_branch_ref(repo_dir: str) -> str:
    try:
        r = subprocess.run(
            ["git", "-C", repo_dir, "rev-parse", "--symbolic-full-name", "HEAD"],
            capture_output=True,
            text=True,
            timeout=3,
        )
    except (OSError, subprocess.TimeoutExpired):
        return ""
    if r.returncode != 0:
        return ""
    ref = (r.stdout or "").strip()
    return ref if ref.startswith("refs/heads/") else ""


def _recent_committed_branch_refs(repo_dir: str, now_ts: float) -> List[str]:
    refs: List[str] = []
    seen_refs = set()
    head_ref = _git_head_branch_ref(repo_dir)
    cur_branch = head_ref[len("refs/heads/") :] if head_ref.startswith("refs/heads/") else ""
    branch_exists_cache: Dict[str, bool] = {}
    if cur_branch:
        branch_exists_cache[cur_branch] = True

    def _is_branch(bname: str) -> bool:
        if not bname:
            return False
        if bname in branch_exists_cache:
            return branch_exists_cache[bname]
        try:
            ok = (
                subprocess.run(
                    ["git", "-C", repo_dir, "show-ref", "--verify", "--quiet", f"refs/heads/{bname}"],
                    capture_output=True,
                    timeout=2,
                ).returncode
                == 0
            )
        except (OSError, subprocess.TimeoutExpired):
            ok = False
        branch_exists_cache[bname] = ok
        return ok

    try:
        lg = subprocess.run(
            ["git", "-C", repo_dir, "log", "-g", "-n", "10", "--date=unix", "--format=%gd%x09%gs", "HEAD"],
            capture_output=True,
            text=True,
            timeout=3,
        )
        if lg.returncode != 0 or not lg.stdout.strip():
            return []
        for ln in lg.stdout.splitlines():
            if "\t" not in ln:
                continue
            gd_s, subj = ln.split("\t", 1)
            m_ts = re.search(r"@\{(\d+)\}$", gd_s.strip())
            if not m_ts:
                continue
            ts_val = float(m_ts.group(1))
            if now_ts - ts_val > 30.0:
                break
            subj_s = subj.strip()
            if subj_s.startswith("commit") and _is_branch(cur_branch):
                full_ref = f"refs/heads/{cur_branch}"
                if full_ref not in seen_refs:
                    seen_refs.add(full_ref)
                    refs.append(full_ref)
            else:
                m_co = re.match(r"^checkout:\s+moving\s+from\s+(\S+)\s+to\s+\S+", subj_s)
                if m_co:
                    prev_b = m_co.group(1)
                    cur_branch = prev_b if _is_branch(prev_b) else ""
    except (OSError, subprocess.TimeoutExpired):
        return []
    return refs


def _normalize_repo_map(raw_repos: object) -> Dict[str, List[str]]:
    out: Dict[str, List[str]] = {}
    if isinstance(raw_repos, dict):
        for rpath, refs in raw_repos.items():
            if isinstance(rpath, str) and rpath:
                clean_refs = [str(x) for x in refs if isinstance(x, str) and x] if isinstance(refs, list) else []
                out[rpath] = sorted(set(clean_refs))
    elif isinstance(raw_repos, list):
        for rpath in raw_repos:
            if isinstance(rpath, str) and rpath:
                out.setdefault(rpath, [])
    return out


def record_commit_from_post(
    payload: Dict[str, object], fallback_cwd: str = "", require_recent_ref: bool = False
) -> int:
    """Record committed repositories and branch refs seen during PostToolUse(Bash)."""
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

    now_ts = time.time()
    found: Dict[str, List[str]] = {}
    for d in dirs:
        top = _git_toplevel(d)
        if not top:
            continue
        brefs = _recent_committed_branch_refs(top, now_ts)
        if not brefs:
            if require_recent_ref:
                continue
            hb = _git_head_branch_ref(top)
            if hb:
                brefs = [hb]
        refs = found.setdefault(top, [])
        for bref in brefs:
            if bref and bref not in refs:
                refs.append(bref)
    if not found:
        return 0

    sess_id = str(payload.get("session_id") or "")
    sfile, _, lock_path = _session_files(sess_id)
    sdir = os.path.dirname(sfile)
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    with _session_lock(lock_path):
        _purge_old_sessions(sdir, time.time())
        repo_map: Dict[str, List[str]] = {}
        if os.path.isfile(sfile):
            try:
                with open(sfile, encoding="utf-8") as f:
                    data = json.load(f)
                if isinstance(data, dict):
                    repo_map = _normalize_repo_map(data.get("repos"))
            except Exception:
                repo_map = {}

        for rpath, new_refs in found.items():
            cur_refs = set(repo_map.get(rpath, []))
            cur_refs.update(new_refs)
            repo_map[rpath] = sorted(cur_refs)

        fd, tmp = tempfile.mkstemp(prefix=".sc.", suffix=".tmp", dir=sdir)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump({"repos": repo_map, "updatedAt": time.time()}, f, ensure_ascii=False)
                f.write("\n")
            os.chmod(tmp, 0o600)
            os.replace(tmp, sfile)
        except Exception:
            if os.path.exists(tmp):
                os.unlink(tmp)
            raise
    return len(found)


def _unpushed_ref_status(repo_dir: str, ref_name: str) -> Optional[Tuple[int, str]]:
    if not os.path.isdir(repo_dir):
        return None
    target_ref = ref_name or "HEAD"
    up_ref = target_ref[len("refs/heads/"):] if target_ref.startswith("refs/heads/") else target_ref
    try:
        up = subprocess.run(
            ["git", "-C", repo_dir, "rev-parse", "--abbrev-ref", "--symbolic-full-name", f"{up_ref}@{{u}}"],
            capture_output=True,
            text=True,
            timeout=3,
        )
        if up.returncode == 0:
            cnt_r = subprocess.run(
                ["git", "-C", repo_dir, "rev-list", "--count", f"{up_ref}@{{u}}..{target_ref}"],
                capture_output=True,
                text=True,
                timeout=3,
            )
        else:
            rem_r = subprocess.run(
                ["git", "-C", repo_dir, "remote"],
                capture_output=True,
                text=True,
                timeout=3,
            )
            if rem_r.returncode != 0 or not rem_r.stdout.strip():
                return None
            cnt_r = subprocess.run(
                ["git", "-C", repo_dir, "rev-list", "--count", target_ref, "--not", "--remotes"],
                capture_output=True,
                text=True,
                timeout=3,
            )
        head_r = subprocess.run(
            ["git", "-C", repo_dir, "rev-parse", target_ref],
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
    sfile, asked_file, lock_path = _session_files(sess_id)
    if not os.path.isfile(sfile):
        return None
    with _session_lock(lock_path):
        try:
            with open(sfile, encoding="utf-8") as f:
                data = json.load(f)
        except Exception:
            return None
        repo_map = _normalize_repo_map(data.get("repos")) if isinstance(data, dict) else {}
        if not repo_map:
            return None

        pending: List[Tuple[str, str, int, str]] = []
        for rpath in sorted(repo_map):
            refs = repo_map[rpath] or ["HEAD"]
            for ref in refs:
                st = _unpushed_ref_status(rpath, ref)
                if st is not None:
                    pending.append((rpath, ref, st[0], st[1]))
        if not pending:
            return None

        sig = hashlib.sha256(
            "\n".join(f"{r}\0{ref}\0{c}\0{h}" for r, ref, c, h in pending).encode("utf-8")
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

    lines = [
        f"- `{r}` ({ref.removeprefix('refs/heads/') if hasattr(ref, 'removeprefix') else ref.replace('refs/heads/', '', 1)}): {cnt} 件の未 push コミット（`@{{u}}..`）"
        for r, ref, cnt, _ in pending
    ]
    return (
        "このセッションでコミットしたリポジトリに、リモートへ未 push のコミットが残っています:\n"
        + "\n".join(lines)
        + "\npush するか（止まる条件や委任の強さで承認が要る push はボードやユーザーに確認）、このまま止める場合は停止を続行してください。"
    )


def _run_post_bash(failure: bool = False) -> int:
    try:
        if os.path.isfile(config_paths()[0]):
            raw = sys.stdin.read()
            payload = json.loads(raw) if raw.strip() else {}
            if isinstance(payload, dict) and payload:
                record_commit_from_post(payload, require_recent_ref=failure)
    except Exception as e:
        sys.stderr.write(f"post-bash warning: {e}\n")
    return 0


def main_post() -> int:
    return _run_post_bash(False)


def main_post_failure() -> int:
    return _run_post_bash(True)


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
