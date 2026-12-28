"""Stop hook: 未 push のコミットと、窓口が会話でだけ人に聞いた問いを、トランスクリプトの増分走査で見つけて 1 回止める。"""
from contextlib import contextmanager
import datetime
import fcntl
import glob
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time
import unicodedata
from typing import Any, Dict, Iterator, List, Optional, Tuple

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
MAX_PENDING_TOOLS = 64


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


def _purge_old_sessions(d: str, now_ts: float, keep_prefix: str = "") -> None:
    if not os.path.isdir(d):
        return
    for fn in os.listdir(d):
        if not fn.endswith((".json", ".asked", ".lock")):
            continue
        if keep_prefix and fn in (f"{keep_prefix}.json", f"{keep_prefix}.asked", f"{keep_prefix}.lock"):
            continue
        p = os.path.join(d, fn)
        try:
            if now_ts - os.path.getmtime(p) > SESSION_TTL_SECONDS:
                os.unlink(p)
        except OSError:
            pass


def _parse_iso_epoch(ts: object) -> Optional[float]:
    if not isinstance(ts, str) or not ts.strip():
        return None
    s = ts.strip()
    if s.endswith(("Z", "z")):
        s = s[:-1] + "+00:00"
    s = re.sub(r"\.(\d+)", lambda m: "." + (m.group(1)[:6]).ljust(6, "0"), s, count=1)
    try:
        dt = datetime.datetime.fromisoformat(s)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.timezone.utc)
        return dt.timestamp()
    except ValueError:
        return None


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
                    k += 2 if k + 1 < len(rest) else 1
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


def _committed_branch_refs_since(
    repo_dir: str,
    since_ts: float,
    until_ts: Optional[float] = None,
) -> List[str]:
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
            ["git", "-C", repo_dir, "log", "-g", "-n", "500", "--date=unix", "--format=%gd%x09%gs", "HEAD"],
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
            if ts_val < since_ts:
                break
            subj_s = subj.strip()
            m_co = re.match(r"^checkout:\s+moving\s+from\s+(\S+)\s+to\s+\S+", subj_s)
            if m_co:
                prev_b = m_co.group(1)
                cur_branch = prev_b if _is_branch(prev_b) else ""
                continue
            if until_ts is not None and ts_val > until_ts:
                continue
            if subj_s.startswith("commit") and _is_branch(cur_branch):
                full_ref = f"refs/heads/{cur_branch}"
                if full_ref not in seen_refs:
                    seen_refs.add(full_ref)
                    refs.append(full_ref)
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


def _record_commit_invocation(
    repo_map: Dict[str, List[str]],
    command: str,
    base_cwd: str,
    since_ts: float,
    require_recent_ref: bool,
    until_ts: Optional[float] = None,
) -> None:
    if "commit" not in command:
        return
    dirs = extract_git_commit_dirs(command, base_cwd)
    if not dirs:
        return
    for d in dirs:
        top = _git_toplevel(d)
        if not top:
            continue
        brefs = _committed_branch_refs_since(top, since_ts, until_ts=until_ts)
        if not brefs:
            if require_recent_ref:
                continue
            hb = _git_head_branch_ref(top)
            if hb:
                brefs = [hb]
        if not brefs:
            continue
        cur_refs = set(repo_map.get(top, []))
        cur_refs.update(brefs)
        repo_map[top] = sorted(cur_refs)


_QUESTION_TAIL_STRIP_RE = re.compile(r"[\s\"'）)\]*_`~！!…。.　]+$")
_HUB_SET_RE = re.compile(r"\bboard\s+hub\s+set\s+(session_[A-Za-z0-9]{8,})")
_BOARD_WRITE_TOOLS = {"Artifact", "ArtifactData"}
_QUESTION_PHRASE_RE = re.compile(r"(?:ますか|ましょうか|でしょうか|ですか)$")
_FENCE_RE = re.compile(r"^\s*(```|~~~)")
_BOARD_ITEM_LINE_RE = re.compile(r"^[-*+]\s*(?:\*\*|__)?#\d+")


def _strip_trailing_symbols(line: str) -> str:
    """行末の絵文字・記号・閉じ括弧・強調記号を落とす（「どうする？✨」を「どうする？」として読むため）。"""
    out = line.rstrip()
    while out:
        ch = out[-1]
        if unicodedata.category(ch) in ("So", "Sk", "Mn", "Cf", "Cs") or _QUESTION_TAIL_STRIP_RE.fullmatch(ch):
            out = out[:-1]
            continue
        break
    return out


def question_lines(text: str) -> List[str]:
    """応答の中の、人への問いの行を返す。

    行末（絵文字・記号を除く）が ? か ？、または「〜ますか」「〜でしょうか」「〜ですか」で終わる行を問いとして読む。
    コードブロック・引用（>）・表（|）・見出し（#）・ボードの項番で始まる箇条書き（- #12 …）・「」で閉じる行は、
    ボードや資料や相手の発言の写しなので問いとして読まない。
    """
    found: List[str] = []
    in_fence = False
    for raw in str(text or "").splitlines():
        if _FENCE_RE.match(raw):
            in_fence = not in_fence
            continue
        line = raw.strip()
        if in_fence or not line:
            continue
        if line[0] in (">", "|", "#") or _BOARD_ITEM_LINE_RE.match(line):
            continue
        core = _strip_trailing_symbols(line)
        if core.endswith("?") or core.endswith("？") or _QUESTION_PHRASE_RE.search(core):
            found.append(line)
    return found


def _recorded_hub_id() -> str:
    try:
        with open(os.path.join(state_dir(), "hub.json"), encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return ""
    return str(data.get("session") or "") if isinstance(data, dict) else ""


def hub_question_reason(payload: Dict[str, object], turn: Dict[str, Any]) -> Optional[str]:
    """窓口のセッションが、ボードに書かずに会話の応答でだけ人に問いを出していれば、止める理由を返す。

    窓口かどうかは、このセッションが `board hub set <ID>` で記録した ID が、いまの hub.json の ID と同じかで決める。
    """
    hub_id = str(turn.get("hub") or "")
    if not hub_id or turn.get("boardWrite") is True or _recorded_hub_id() != hub_id:
        return None
    text = payload.get("last_assistant_message")
    if not isinstance(text, str) or not text.strip():
        return None
    asked = question_lines(text)
    if not asked:
        return None
    shown = "\n".join(f"- {ln[:120]}" for ln in asked[:3])
    return (
        "この応答は人への問いを含みますが、このターンでボードに書き込んでいません:\n"
        + shown
        + "\n承認・選択・あとで答えてよい問いは、ボードの TODO に載せてから止まってください。"
        "いまの会話の続きですぐ答えが返る確認（言葉の確かめ、会話に出した文面の直し）や、問いではない行だけなら、このまま停止を続行してください。"
    )


def _transcript_targets(transcript_path: str) -> List[str]:
    if not transcript_path:
        return []
    tp = os.path.abspath(os.path.expanduser(transcript_path))
    targets: List[str] = []
    if os.path.isfile(tp):
        targets.append(tp)
    if tp.endswith(".jsonl"):
        sub_dir = os.path.join(tp[:-6], "subagents")
        if os.path.isdir(sub_dir):
            targets.extend(sorted(glob.glob(os.path.join(sub_dir, "*.jsonl"))))
    return targets


def _scan_transcript_file(
    path: str,
    prev_offset: int,
    pending_tools: Dict[str, Dict[str, Any]],
    repo_map: Dict[str, List[str]],
    fallback_cwd: str,
    default_since_ts: float,
    turn: Optional[Dict[str, Any]] = None,
) -> int:
    try:
        st = os.stat(path)
    except OSError:
        return prev_offset
    start = prev_offset if 0 <= prev_offset <= st.st_size else 0
    if start == st.st_size:
        return start
    try:
        with open(path, "rb") as f:
            f.seek(start)
            chunk = f.read()
    except OSError:
        return prev_offset
    last_nl = chunk.rfind(b"\n")
    if last_nl < 0:
        return start
    complete = chunk[: last_nl + 1]
    new_offset = start + last_nl + 1

    for raw_line in complete.splitlines():
        if not raw_line.strip():
            continue
        try:
            obj = json.loads(raw_line.decode("utf-8", errors="ignore"))
        except ValueError:
            continue
        if not isinstance(obj, dict):
            continue
        row_cwd = str(obj.get("cwd") or fallback_cwd or os.getcwd())
        row_ts = _parse_iso_epoch(obj.get("timestamp"))
        msg = obj.get("message")
        content = msg.get("content") if isinstance(msg, dict) else None
        if turn is not None and obj.get("type") == "user" and obj.get("isMeta") is not True:
            # ツールの結果ではない user 行（人や別のセッションからの発言）で、ターンが切り替わる
            if isinstance(content, str) or (
                isinstance(content, list)
                and not any(isinstance(b, dict) and b.get("type") == "tool_result" for b in content)
            ):
                turn["boardWrite"] = False
        if not isinstance(content, list):
            continue
        for blk in content:
            if not isinstance(blk, dict):
                continue
            btype = blk.get("type")
            if turn is not None and btype == "tool_use":
                t_inp = blk.get("input") if isinstance(blk.get("input"), dict) else {}
                if blk.get("name") in _BOARD_WRITE_TOOLS and t_inp.get("action") == "write_db":
                    turn["boardWrite"] = True
                elif blk.get("name") == "Bash":
                    m_hub = _HUB_SET_RE.search(str(t_inp.get("command") or ""))
                    if m_hub:
                        turn["hub"] = m_hub.group(1)
            if btype == "tool_use" and blk.get("name") == "Bash":
                inp = blk.get("input")
                cmd = str(inp.get("command") or "") if isinstance(inp, dict) else ""
                if "commit" not in cmd:
                    continue
                tid = str(blk.get("id") or "").strip()
                since_ts = (row_ts - 5.0) if row_ts is not None else default_since_ts
                entry = {"command": cmd, "cwd": row_cwd, "since_ts": since_ts}
                if tid:
                    pending_tools[tid] = entry
                    if len(pending_tools) > MAX_PENDING_TOOLS:
                        oldest = next(iter(pending_tools))
                        pending_tools.pop(oldest, None)
                else:
                    _record_commit_invocation(repo_map, cmd, row_cwd, since_ts, require_recent_ref=False)
            elif btype == "tool_result":
                tid = str(blk.get("tool_use_id") or "").strip()
                if not tid or tid not in pending_tools:
                    continue
                entry = pending_tools.pop(tid)
                is_err = blk.get("is_error") is True
                until_ts = (row_ts + 1.0) if row_ts is not None else None
                _record_commit_invocation(
                    repo_map,
                    str(entry.get("command") or ""),
                    str(entry.get("cwd") or row_cwd),
                    float(entry.get("since_ts") or default_since_ts),
                    require_recent_ref=is_err,
                    until_ts=until_ts,
                )
    return new_offset


def _unpushed_ref_status(repo_dir: str, ref_name: str) -> Optional[Tuple[int, str]]:
    if not os.path.isdir(repo_dir):
        return None
    target_ref = ref_name or "HEAD"
    up_ref = target_ref[len("refs/heads/") :] if target_ref.startswith("refs/heads/") else target_ref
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


def _save_state_atomic(sfile: str, state_obj: Dict[str, Any]) -> None:
    sdir = os.path.dirname(sfile)
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".sc.", suffix=".tmp", dir=sdir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(state_obj, f, ensure_ascii=False)
            f.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, sfile)
    except Exception:
        if os.path.exists(tmp):
            try:
                os.unlink(tmp)
            except OSError:
                pass
        raise


def evaluate_stop(payload: Dict[str, object]) -> Optional[str]:
    """止める理由を返す（未 push のコミットが残る、または窓口が会話でだけ人に問いを出した）。無ければ None。"""
    if not os.path.isfile(config_paths()[0]):
        return None
    if payload.get("stop_hook_active") is True:
        return None

    now_ts = time.time()
    sess_id = str(payload.get("session_id") or "")
    fallback_cwd = str(payload.get("cwd") or os.getcwd())
    transcript_path = str(payload.get("transcript_path") or "")
    sfile, asked_file, lock_path = _session_files(sess_id)
    sdir = os.path.dirname(sfile)
    keep_prefix = os.path.splitext(os.path.basename(sfile))[0]
    targets = _transcript_targets(transcript_path)

    if not targets and not os.path.isfile(sfile):
        return None

    with _session_lock(lock_path):
        _purge_old_sessions(sdir, now_ts, keep_prefix=keep_prefix)
        data: Dict[str, Any] = {}
        if os.path.isfile(sfile):
            try:
                with open(sfile, encoding="utf-8") as f:
                    loaded = json.load(f)
                if isinstance(loaded, dict):
                    data = loaded
            except Exception:
                data = {}

        repo_map = _normalize_repo_map(data.get("repos"))
        raw_offsets = data.get("offsets") if isinstance(data.get("offsets"), dict) else {}
        offsets: Dict[str, int] = {
            str(k): int(v) for k, v in raw_offsets.items() if isinstance(k, str) and isinstance(v, int)
        }
        raw_pending = data.get("pendingTools") if isinstance(data.get("pendingTools"), dict) else {}
        pending_tools: Dict[str, Dict[str, Any]] = {
            str(k): dict(v) for k, v in raw_pending.items() if isinstance(k, str) and isinstance(v, dict)
        }
        turn: Dict[str, Any] = {
            "hub": str(data.get("hub") or ""),
            "boardWrite": data.get("turnBoardWrite") is True,
        }
        main_tp = os.path.abspath(os.path.expanduser(transcript_path)) if transcript_path else ""
        prev_updated = float(data["updatedAt"]) if isinstance(data.get("updatedAt"), (int, float)) else (now_ts - 3600.0)
        default_since_ts = prev_updated - 5.0

        changed = False
        for tpath in targets:
            old_off = offsets.get(tpath, 0)
            new_off = _scan_transcript_file(
                tpath,
                old_off,
                pending_tools,
                repo_map,
                fallback_cwd=fallback_cwd,
                default_since_ts=default_since_ts,
                turn=turn if tpath == main_tp else None,
            )
            if new_off != old_off:
                offsets[tpath] = new_off
                changed = True

        if changed or (os.path.isfile(sfile) and repo_map != _normalize_repo_map(data.get("repos"))):
            _save_state_atomic(
                sfile,
                {
                    "repos": repo_map,
                    "offsets": offsets,
                    "pendingTools": pending_tools,
                    "updatedAt": now_ts,
                    "hub": turn["hub"],
                    "turnBoardWrite": turn["boardWrite"],
                },
            )

        hub_reason = hub_question_reason(payload, turn)
        if not repo_map:
            return hub_reason

        pending: List[Tuple[str, str, int, str]] = []
        for rpath in sorted(repo_map):
            refs = repo_map[rpath] or ["HEAD"]
            for ref in refs:
                st = _unpushed_ref_status(rpath, ref)
                if st is not None:
                    pending.append((rpath, ref, st[0], st[1]))
        if not pending:
            return hub_reason

        sig = hashlib.sha256(
            "\n".join(f"{r}\0{ref}\0{c}\0{h}" for r, ref, c, h in pending).encode("utf-8")
        ).hexdigest()
        if os.path.isfile(asked_file):
            try:
                with open(asked_file, encoding="utf-8") as af:
                    if af.read().strip() == sig:
                        return hub_reason
            except OSError:
                pass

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
        + (f"\n\n{hub_reason}" if hub_reason else "")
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
