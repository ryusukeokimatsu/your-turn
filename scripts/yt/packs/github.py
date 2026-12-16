"""GitHub 連携パック（gh CLI 呼び出し・PR 監視・ボード照会プロバイダ）。"""
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from typing import Any, Dict, List, Optional, Set, Tuple

from yt.board_guard import iso_gt

FULL_HEX_OID_RE = re.compile(r"^[0-9a-fA-F]{40,64}$")


DEFAULT_GH_META_TIMEOUT = 3.0
GIT_PURE_PREFIX = [
    "git",
    "--no-replace-objects",
    "-c",
    "core.attributesFile=/dev/null",
    "-c",
    "attr.tree=4b825dc642cb6eb9a060e54bf8d69288fbee4904",
    "-c",
    "merge.renormalize=false",
    "-c",
    "merge.directoryRenames=false",
]


def _pure_git_env() -> Dict[str, str]:
    env = {
        k: v
        for k, v in os.environ.items()
        if k
        not in (
            "GIT_CONFIG",
            "GIT_CONFIG_PARAMETERS",
            "GIT_CONFIG_GLOBAL",
            "GIT_CONFIG_SYSTEM",
            "GIT_CONFIG_COUNT",
            "GIT_ATTR_NOSYSTEM",
            "GIT_ATTR_SOURCE",
        )
        and not k.startswith(("GIT_CONFIG_KEY_", "GIT_CONFIG_VALUE_"))
    }
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    env["GIT_CONFIG_COUNT"] = "0"
    env["GIT_ATTR_NOSYSTEM"] = "1"
    return env


def gh(args: List[str], timeout: float = 120.0) -> Optional[str]:
    """gh を実行して標準出力を返す。失敗時は None。"""
    try:
        r = subprocess.run(["gh"] + args, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


def gh_bytes(args: List[str], timeout: float = 120.0) -> Optional[bytes]:
    """gh を実行して生の標準出力バイト列を返す（改行正規化なし）。失敗時は None。"""
    try:
        r = subprocess.run(["gh"] + args, capture_output=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


def fetch_pr_head_sha(owner: str, repo: str, num: str, timeout: float = DEFAULT_GH_META_TIMEOUT) -> str:
    """GitHub 上の現在の PR head SHA（40〜64 桁 16 進）を返す。取得不可なら空文字。"""
    out = gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "--jq", ".head.sha"], timeout=timeout)
    sha = (out or "").strip().lower()
    return sha if FULL_HEX_OID_RE.fullmatch(sha) else ""


def fetch_pr_meta(owner: str, repo: str, num: str, timeout: float = DEFAULT_GH_META_TIMEOUT) -> Dict[str, str]:
    """PR の現在 headSha / baseRef / baseSha / baseRepo（および可能な場合はリポジトリの許可マージ方式）を返す。取得不可項目は空文字。"""
    if timeout <= 0.05:
        return {}
    t0 = time.monotonic()
    jq_expr = '{headSha: (.head.sha // ""), baseRef: (.base.ref // ""), baseSha: (.base.sha // ""), baseRepo: (.base.repo.full_name // "")} | tojson'
    raw = gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "--jq", jq_expr], timeout=timeout)
    if not raw:
        return {}
    stripped = raw.strip()
    if FULL_HEX_OID_RE.fullmatch(stripped.lower()):
        return {"headSha": stripped.lower()}
    try:
        data = json.loads(stripped)
    except ValueError:
        return {}
    if not isinstance(data, dict):
        return {}
    head_sha = str(data.get("headSha") or "").strip().lower()
    if not FULL_HEX_OID_RE.fullmatch(head_sha):
        return {}
    out: Dict[str, str] = {"headSha": head_sha}
    for k in ("baseRef", "baseSha", "baseRepo"):
        val = str(data.get(k) or "").strip()
        if val:
            out[k] = val.lower() if k in ("baseSha", "baseRepo") else val
    rem = timeout - (time.monotonic() - t0)
    if rem > 0.25:
        repo_jq = '{allowMerge: .allow_merge_commit, allowSquash: .allow_squash_merge, allowRebase: .allow_rebase_merge} | tojson'
        repo_raw = gh(["api", f"repos/{owner}/{repo}", "--jq", repo_jq], timeout=min(1.5, rem))
        if repo_raw:
            try:
                rdata = json.loads(repo_raw.strip())
                if isinstance(rdata, dict):
                    for rk in ("allowMerge", "allowSquash", "allowRebase"):
                        rv = rdata.get(rk)
                        if isinstance(rv, bool):
                            out[rk] = "true" if rv else "false"
            except ValueError:
                pass
    return out


def _check_compare_caught_up(owner: str, repo: str, left_ref: str, right_ref: str, timeout: float) -> bool:
    if timeout <= 0.05:
        return False
    cmp_jq = '{status: (.status // ""), behind: (.behind_by // -1)} | tojson'
    cmp_raw = gh(["api", f"repos/{owner}/{repo}/compare/{left_ref}...{right_ref}", "--jq", cmp_jq], timeout=timeout)
    if not cmp_raw:
        return False
    try:
        cmp_obj = json.loads(cmp_raw.strip())
    except ValueError:
        return False
    if not isinstance(cmp_obj, dict):
        return False
    try:
        behind_val = int(cmp_obj.get("behind", -1))
    except (TypeError, ValueError):
        return False
    return str(cmp_obj.get("status") or "") in ("ahead", "identical") and behind_val == 0


def verify_pr_diff_unchanged(
    owner: str,
    repo: str,
    num: str,
    base_ref: str,
    approved_sha: str,
    current_sha: str,
    expected_diff_sha256: str = "",
    timeout: float = 6.0,
    base_sha: str = "",
) -> bool:
    """承認済み head SHA から現在 head SHA への変化が、現在の base を取り込んだ上で生 unified diff バイト列（SHA-256）不変かを検証する（失敗時は fail-closed で False）。"""
    _ = num
    app = (approved_sha or "").strip().lower()
    cur = (current_sha or "").strip().lower()
    bref = (base_ref or "").strip()
    bsha = (base_sha or "").strip().lower()
    if not app or not cur or not bref or timeout <= 0.1:
        return False
    pin_base = (
        bsha
        if (FULL_HEX_OID_RE.fullmatch(bsha) and set(bsha) != {"0"} and bsha not in (app, cur))
        else bref
    )
    t0 = time.monotonic()
    if not _check_compare_caught_up(owner, repo, app, cur, min(2.0, timeout)):
        return False

    rem0 = timeout - (time.monotonic() - t0)
    if rem0 <= 0.1 or not _check_compare_caught_up(owner, repo, pin_base, cur, min(2.0, rem0)):
        return False

    rem1 = timeout - (time.monotonic() - t0)
    if rem1 <= 0.1:
        return False
    diff_old = gh_bytes(
        ["api", "-H", "Accept: application/vnd.github.v3.diff", f"repos/{owner}/{repo}/compare/{pin_base}...{app}"],
        timeout=min(2.5, rem1),
    )
    if not diff_old or not diff_old.strip():
        return False

    rem2 = timeout - (time.monotonic() - t0)
    if rem2 <= 0.1:
        return False
    diff_new = gh_bytes(
        ["api", "-H", "Accept: application/vnd.github.v3.diff", f"repos/{owner}/{repo}/compare/{pin_base}...{cur}"],
        timeout=min(2.5, rem2),
    )
    if not diff_new or not diff_new.strip():
        return False

    h_old = hashlib.sha256(diff_old).hexdigest()
    h_new = hashlib.sha256(diff_new).hexdigest()
    if h_old != h_new:
        return False
    exp = (expected_diff_sha256 or "").strip().lower()
    if exp and len(exp) == 64 and h_new != exp:
        return False
    return True


PR_COMMITS_API_MAX = 250  # GET /pulls/{n}/commits が返す件数の上限（ページを送っても増えない）


class GitHubBoardProvider:
    """board_check 向けの GitHub 照会プロバイダ。"""

    def open_prs(self, flag: str) -> Optional[List[Dict[str, Any]]]:
        out = gh(["search", "prs", flag, "--state=open", "-L", "100", "--json", "url,title"])
        if out is None:
            return None
        try:
            data = json.loads(out)
        except ValueError:
            return None
        return data if isinstance(data, list) else None

    def current_login(self) -> str:
        return (gh(["api", "user", "--jq", ".login"]) or "").strip()

    def human_activity(self, owner: str, repo: str, num: str, me: str) -> Optional[List[Dict[str, Any]]]:
        jq = '.[] | {login: (.user.login // ""), type: (.user.type // ""), at: (.submitted_at // .created_at), state: (.state // ""), url: .html_url} | tojson'
        events: List[Dict[str, Any]] = []
        for kind, path in (
            ("review", f"repos/{owner}/{repo}/pulls/{num}/reviews"),
            ("comment", f"repos/{owner}/{repo}/pulls/{num}/comments"),
            ("pr-comment", f"repos/{owner}/{repo}/issues/{num}/comments"),
        ):
            out = gh(["api", f"{path}?per_page=100", "--paginate", "--jq", jq])
            if out is None:
                return None
            for line in out.splitlines():
                if not line.strip():
                    continue
                e = json.loads(line)
                login = e.get("login") or ""
                if e.get("type") == "Bot" or login == me or login.endswith("[bot]") or not e.get("at"):
                    continue
                e["login"] = login or "ghost"
                e["kind"] = kind
                events.append(e)
        return events

    def human_pushes_and_review_requests(self, owner: str, repo: str, num: str, me: str, since_head: str = "") -> Optional[List[Dict[str, Any]]]:
        """PR への人の push と、自分（かチーム）への人のレビュー依頼。bot と自分は除く。
        head の変化を版の違いとみなすと、Renovate などの bot の rebase だけで済みの項目が戻るため。
        通常の push は起点の版より後に積まれた commit の committer（web-flow なら author）で、force push は timeline の実行者で数える。
        commit の時刻は push の時刻ではなく、rebase では作者が元の人のまま残るため。fresh は項目の版より後、after はその時刻より後に積まれたこと。"""
        cjq = ('.[] | {sha: (.sha // ""), a: (.author.login // ""), at: (.author.type // ""), c: (.committer.login // ""), ct: (.committer.type // ""), '
               'name: (.commit.author.name // ""), cname: (.commit.committer.name // ""), date: (.commit.committer.date // ""), url: (.html_url // "")} | tojson')
        tjq = ('.[] | select(.event == "review_requested" or .event == "head_ref_force_pushed") | {event, login: (.actor.login // ""), type: (.actor.type // ""), '
               'at: (.created_at // ""), reviewer: (.requested_reviewer.login // ""), team: (.requested_team.slug // ""), sha: (.commit_id // "")} | tojson')
        commits_out = gh(["api", f"repos/{owner}/{repo}/pulls/{num}/commits?per_page=100", "--paginate", "--jq", cjq])
        timeline = gh(["api", f"repos/{owner}/{repo}/issues/{num}/timeline?per_page=100", "--paginate", "--jq", tjq])
        if commits_out is None or timeline is None:
            return None
        commits = [json.loads(line) for line in commits_out.splitlines() if line.strip()]
        tl = [json.loads(line) for line in timeline.splitlines() if line.strip()]
        head = since_head.strip().lower()

        def _at(ref: str) -> Optional[int]:
            return next((i for i, c in enumerate(commits) if ref and str(c.get("sha") or "").lower().startswith(ref)), None)

        # 起点は、項目の版が残っていればその版（後ろは版を書いたあとに積まれた commit。force push で bot が差し替えた末尾は作者が bot）。
        # 残っていなければ最後の force push の版（その前は書き換えられたので作者で数えない。後ろはその force push より後に積まれた）。
        # どちらも無い（版の無い項目で force push も無い）ときは、すべての commit を時刻で数える。
        fps = [e for e in tl if e.get("event") == "head_ref_force_pushed" and e.get("sha")]
        all_commits = commits

        def _pusher(c: Dict[str, Any]) -> Tuple[str, bool]:
            """commit を積んだ人の候補（committer。GitHub が署名した web-flow なら author）と、人か。"""
            if c.get("c") and c.get("c") != "web-flow":
                login, utype, name = c["c"], c.get("ct") or "", c.get("cname") or ""
            else:
                login, utype, name = c.get("a") or "", c.get("at") or "", c.get("name") or ""
            who = login or name
            return who, not (utype == "Bot" or who == me or who.endswith("[bot]"))

        idx, fresh, after = _at(head), bool(head), ""
        if idx is None:
            fresh = False
            fp = fps[-1] if fps else None
            fidx = _at(str(fp.get("sha") or "").lower()) if fp else None
            if fidx is not None:
                idx, after = fidx, str(fp.get("at") or "")
            elif head or fps:
                commits = []
        if idx is not None:
            commits = commits[idx + 1:]
        events: List[Dict[str, Any]] = []
        seen: Set[str] = set()
        # 人が committer の commit（web-flow でない）は、committer の時刻より後に push されたので、どの起点より前にあっても時刻で数える。
        # 起点の版が消えたあと force push をまたいで残った人の commit や、base の変更で版が消えたあとの人の commit を落とさないため
        for c, ev_fresh, ev_after in [(c, fresh, after) for c in commits] + [(c, False, "") for c in all_commits if c.get("c") and c.get("c") != "web-flow"]:
            who, human = _pusher(c)
            key = str(c.get("sha") or c.get("url") or "")
            if not human or not c.get("date") or (key and key in seen):
                continue
            seen.add(key)
            events.append({"kind": "push", "login": who or "ghost", "at": c["date"], "url": c.get("url") or "", "fresh": ev_fresh, "after": ev_after})
        def _is_human(login: str, utype: str) -> bool:
            return bool(login) and login != "web-flow" and login != me and utype != "Bot" and not login.endswith("[bot]")

        if len(all_commits) >= PR_COMMITS_API_MAX:
            # PR の commit の一覧は API が 250 件までしか返さず、それより後の push が見えない
            events.append({"kind": "undetermined", "login": f"commit が {PR_COMMITS_API_MAX} 件以上", "at": "", "url": ""})
        elif head and _at(head) is None:
            # 項目の版が履歴に無く、人の commit（author か committer が人）が履歴にあると、いつ積まれたかを見分けられない。黙って落とさず、判定できないとして返す
            humans = sorted({w for c in all_commits for w, t in ((c.get("a") or "", c.get("at") or ""), (c.get("c") or "", c.get("ct") or "")) if _is_human(w, t)})
            if humans:
                events.append({"kind": "undetermined", "login": ",".join(humans), "at": "", "url": ""})
        for e in tl:
            login = e.get("login") or ""
            if e.get("type") == "Bot" or login == me or login.endswith("[bot]") or not e.get("at"):
                continue
            if e.get("event") == "head_ref_force_pushed":
                # bot のコミットをそのまま force push しても、commit の作者と署名は bot のまま変わらない
                events.append({"kind": "push", "login": login or "ghost", "at": e["at"], "url": ""})
            elif e.get("reviewer") == me or e.get("team"):
                # 自分か、チームへの依頼だけを数える（人がほかの人に頼んだだけでは戻さない。チームの顔ぶれは read:org が無いと読めない）
                events.append({"kind": "review-requested", "login": login or "ghost", "at": e["at"], "url": ""})
        return events

    def pull_status(self, owner: str, repo: str, num: str) -> Optional[Dict[str, Any]]:
        jq = '{state, merged_at, body: (.body // ""), reviewers: ((.requested_reviewers // []) + (.requested_teams // []) | length)} | tojson'
        out = gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "--jq", jq])
        if not out:
            return None
        try:
            data = json.loads(out)
        except ValueError:
            return None
        return data if isinstance(data, dict) else None

    def issue_status(self, owner: str, repo: str, num: str) -> Optional[Dict[str, Any]]:
        jq = '{state, closed_at} | tojson'
        out = gh(["api", f"repos/{owner}/{repo}/issues/{num}", "--jq", jq])
        if not out:
            return None
        try:
            data = json.loads(out)
        except ValueError:
            return None
        return data if isinstance(data, dict) else None

    def issue_human_activity(self, owner: str, repo: str, num: str, me: str) -> Optional[List[Dict[str, Any]]]:
        jq = '.[] | {login: (.user.login // ""), type: (.user.type // ""), at: .created_at, url: .html_url} | tojson'
        out = gh(["api", f"repos/{owner}/{repo}/issues/{num}/comments?per_page=100", "--paginate", "--jq", jq])
        if out is None:
            return None
        events: List[Dict[str, Any]] = []
        for line in out.splitlines():
            if not line.strip():
                continue
            try:
                e = json.loads(line)
            except ValueError:
                continue
            login = e.get("login") or ""
            if e.get("type") == "Bot" or login == me or login.endswith("[bot]") or not e.get("at"):
                continue
            e["login"] = login or "ghost"
            e["kind"] = "issue-comment"
            events.append(e)
        return events

    def pull_checks_passed(self, owner: str, repo: str, num: str) -> Optional[bool]:
        return pr_checks_green(owner, repo, num)


def pr_checks_green(owner: str, repo: str, num: str, timeout: float = 120.0) -> Optional[bool]:
    """PR の CI チェックが 1 件以上あり、すべて成功（pass/skipping）なら True。取得不可なら None。"""
    out = gh(["pr", "checks", str(num), "-R", f"{owner}/{repo}", "--json", "bucket,state"], timeout=timeout)
    if not out:
        return None
    try:
        rows = json.loads(out)
    except ValueError:
        return None
    if not isinstance(rows, list) or not rows:
        return False
    ok_buckets = {"pass", "skipping"}
    ok_states = {"SUCCESS", "SKIPPED", "NEUTRAL"}
    for r in rows:
        if not isinstance(r, dict):
            return False
        b = str(r.get("bucket") or "").lower()
        s = str(r.get("state") or "").upper()
        if b:
            if b not in ok_buckets:
                return False
        elif s not in ok_states:
            return False
    return True


def _decode_json_stream(text: str) -> List[Dict[str, Any]]:
    """単一配列・--paginate の連結配列 ([...][...])・改行区切りオブジェクトをまとめてフラット化する。"""
    items: List[Dict[str, Any]] = []
    dec = json.JSONDecoder()
    idx = 0
    n = len(text)
    while idx < n:
        while idx < n and text[idx].isspace():
            idx += 1
        if idx >= n:
            break
        obj, end = dec.raw_decode(text, idx)
        idx = end
        if isinstance(obj, list):
            for el in obj:
                if isinstance(el, dict):
                    items.append(el)
        elif isinstance(obj, dict):
            items.append(obj)
    return items


def _who(user: Any) -> tuple:
    u = user if isinstance(user, dict) else {}
    login = str(u.get("login") or "") or "ghost"
    utype = str(u.get("type") or "")
    kind = "bot" if (utype == "Bot" or login.endswith("[bot]")) else "人"
    return login, kind


def current_login(timeout: float = 1.5) -> str:
    """gh の認証ユーザーの login を返す（取得できなければ空文字）。"""
    me = (gh(["api", "user", "--jq", ".login"], timeout=timeout) or "").strip()
    if me.startswith("{"):
        try:
            me = str((json.loads(me) or {}).get("login") or "").strip()
        except ValueError:
            return ""
    return me


def is_own_pr_bot_only_thread(owner: str, repo: str, num: str, comment_id: str, timeout: float = 4.0) -> bool:
    """自分が作成した PR の、bot と自分（PR の作成者）だけが発言している既存レビュースレッドへの返信か判定する（取得不可時は fail-closed で False）。"""
    if not owner or not repo or not num.isdigit() or not comment_id.isdigit() or timeout <= 0.1:
        return False
    t0 = time.monotonic()
    me = current_login(min(1.5, timeout))
    if not me:
        return False
    rem1 = timeout - (time.monotonic() - t0)
    if rem1 <= 0.1:
        return False
    pr_author = (gh(["api", f"repos/{owner}/{repo}/pulls/{num}", "--jq", '.user.login // ""'], timeout=min(1.5, rem1)) or "").strip()
    if pr_author.startswith("{"):
        try:
            po = json.loads(pr_author)
            pr_author = str(((po.get("user") or {}) if isinstance(po, dict) else {}).get("login") or "").strip()
        except ValueError:
            return False
    if not pr_author or pr_author.lower() != me.lower():
        return False
    rem2 = timeout - (time.monotonic() - t0)
    if rem2 <= 0.1:
        return False
    c_raw = gh(["api", f"repos/{owner}/{repo}/pulls/{num}/comments?per_page=100", "--paginate"], timeout=min(2.5, rem2))
    if not c_raw:
        return False
    try:
        rows = _decode_json_stream(c_raw)
    except ValueError:
        return False
    by_id: Dict[str, Dict[str, Any]] = {str(r["id"]): r for r in rows if r.get("id") is not None}
    if comment_id not in by_id:
        return False

    def _root(cid: str) -> Optional[str]:
        cur, seen = cid, {cid}
        while True:
            p = by_id[cur].get("in_reply_to_id")
            ps = str(p).strip() if p is not None and str(p).strip() else ""
            if not ps:
                return cur
            if ps not in by_id or ps in seen:
                return None
            seen.add(ps)
            cur = ps

    target_root = _root(comment_id)
    if target_root is None:
        return False
    roots = {cid: _root(cid) for cid in by_id}
    if any(rt is None for rt in roots.values()):
        # 別スレッドの孤児は対象スレッドに影響しないが、同じ親 ID を指す欠損返信がないか確認する
        if any(str(r.get("in_reply_to_id") or "") == target_root and roots.get(str(r.get("id"))) is None for r in by_id.values()):
            return False
    thread = [by_id[cid] for cid, rt in roots.items() if rt == target_root]
    return bool(thread) and all(_who(r.get("user"))[1] == "bot" or _who(r.get("user"))[0].lower() == me.lower() for r in thread)


def watch_pr(repo: str, pr: str, window: int = 1200, interval: int = 60) -> int:
    """PR に新しい動き（自分以外のレビュー・コメント、CI 失敗、マージ/クローズ）が出るまで監視する。"""
    me = (gh(["api", "user", "--jq", ".login"]) or "").strip()

    def fetch_items(endpoint: str) -> Optional[List[Dict[str, Any]]]:
        raw = gh(["api", f"{endpoint}?per_page=100", "--paginate"])
        if raw is None:
            return None
        try:
            return _decode_json_stream(raw)
        except ValueError:
            return None

    def collect_activity(since: Optional[str] = None) -> Tuple[Optional[str], List[str]]:
        max_ts = ""
        lines: List[str] = []
        endpoints = (
            ("review", f"repos/{repo}/pulls/{pr}/reviews", "submitted_at"),
            ("comment", f"repos/{repo}/pulls/{pr}/comments", "created_at"),
            ("pr-comment", f"repos/{repo}/issues/{pr}/comments", "created_at"),
        )
        for kind, ep, ts_key in endpoints:
            rows = fetch_items(ep)
            if rows is None:
                return None, []
            for row in rows:
                login, who = _who(row.get("user"))
                if me and login == me:
                    continue
                at = str(row.get(ts_key) or "")
                if not at:
                    continue
                if not max_ts or iso_gt(at, max_ts):
                    max_ts = at
                if since is not None and (not since or iso_gt(at, since)):
                    url = str(row.get("html_url") or "")
                    if kind == "review":
                        lines.append(f"review {who} {login} {row.get('state', '')} {url}")
                    elif kind == "comment":
                        lines.append(f"comment {who} {login} {row.get('path', '')}:{row.get('line', '')} {url}")
                    else:
                        lines.append(f"pr-comment {who} {login} {url}")
        return max_ts, lines

    def failed_checks() -> Optional[Set[str]]:
        raw = gh(["pr", "checks", str(pr), "-R", repo, "--json", "name,state,bucket"])
        if raw is None or not raw.strip():
            return None
        try:
            rows = json.loads(raw)
        except ValueError:
            return None
        if not isinstance(rows, list):
            return None
        failed_names: Set[str] = set()
        for r in rows:
            if not isinstance(r, dict):
                continue
            bucket = str(r.get("bucket") or "").lower()
            state = str(r.get("state") or "").upper()
            if bucket in ("fail", "cancel") or state in _CHECK_FAIL_STATES:
                failed_names.add(str(r.get("name") or "") or "(unnamed)")
        return failed_names

    def pr_state() -> str:
        raw = gh(["api", f"repos/{repo}/pulls/{pr}"])
        if not raw:
            return ""
        txt = raw.strip()
        if txt in ("open", "closed", "closed:merged"):
            return txt
        try:
            data = json.loads(txt)
        except ValueError:
            return ""
        if not isinstance(data, dict):
            return ""
        st = str(data.get("state") or "")
        if not st:
            return ""
        return f"{st}:merged" if data.get("merged") else st

    base_t, _ = collect_activity()
    base_f = failed_checks()
    end = time.time() + window
    miss = 0
    while True:
        s = pr_state()
        if not s:
            miss += 1
            if miss >= 3:
                print(f"PR を読めない: {repo}#{pr}", file=sys.stderr)
                return 1
        else:
            miss = 0
        if s and s != "open":
            print(f"PR の状態が変わった: {s}")
            return 0
        latest_t, lines = collect_activity(since=base_t)
        if latest_t is not None:
            if base_t is None:
                base_t = latest_t
            elif lines:
                print(f"新しいレビュー・コメント（{base_t} より後）:")
                for ln in lines:
                    print(ln)
                return 0
        f = failed_checks()
        if f is not None:
            if base_f is None:
                base_f = f
            else:
                new_fails = f - base_f
                if new_fails:
                    print(f"CI の失敗: {','.join(sorted(new_fails))}")
                    return 0
                base_f = f
        if time.time() >= end:
            print(f"動きなし（{window} 秒）")
            return 0
        time.sleep(interval)


_PR_URL_RE = re.compile(r"^https://github\.com/([^/\s]+)/([^/\s]+)/pull/(\d+)(?:/.*)?$")
_PR_SLUG_RE = re.compile(r"^([A-Za-z0-9][A-Za-z0-9-]*)/([A-Za-z0-9_.-]+)#(\d+)$")
_CHECK_PASS_STATES = {"SUCCESS", "NEUTRAL", "SKIPPED"}
_CHECK_FAIL_STATES = {"FAILURE", "ERROR", "TIMED_OUT", "ACTION_REQUIRED", "CANCELLED", "STARTUP_FAILURE", "STALE"}


def parse_pr_ref(ref: str) -> Optional[Tuple[str, str, str]]:
    """PR URL または owner/repo#番号 を (owner, repo, number) へ分解する。"""
    s = str(ref or "").strip()
    m = _PR_URL_RE.match(s) or _PR_SLUG_RE.match(s)
    return (m.group(1), m.group(2), m.group(3)) if m else None


def _rollup_ts(row: Dict[str, Any]) -> str:
    # 実行中（startedAt のみ）と旧完了（completedAt あり）の比較逆転を防ぐため開始基準を優先する
    return str(row.get("startedAt") or row.get("createdAt") or row.get("completedAt") or "")


def _rollup_is_pending(row: Dict[str, Any]) -> bool:
    concl = str(row.get("conclusion") or "").upper()
    st = str(row.get("status") or row.get("state") or "").upper()
    val = concl or st
    return val not in _CHECK_PASS_STATES and val not in _CHECK_FAIL_STATES


def _dedupe_rollup(rows: List[Any]) -> List[Dict[str, Any]]:
    """同一チェック（re-run 重複）を最新エントリ 1 件へ畳み込む。"""
    latest: Dict[Tuple[str, str], Tuple[str, int, Dict[str, Any]]] = {}
    for idx, r in enumerate(rows):
        if not isinstance(r, dict):
            continue
        name = (
            str(r.get("name") or "").strip()
            or str(r.get("context") or "").strip()
            or str(r.get("workflowName") or "").strip()
            or f"(unnamed:{idx})"
        )
        wf = str(r.get("workflowName") or "").strip()
        key = (name, wf)
        ts = _rollup_ts(r)
        prev = latest.get(key)
        if prev is None:
            latest[key] = (ts, idx, r)
        else:
            prev_ts, prev_idx, prev_r = prev
            if ts and prev_ts:
                if iso_gt(ts, prev_ts) or (not iso_gt(prev_ts, ts) and idx > prev_idx):
                    latest[key] = (ts, idx, r)
            elif not ts and _rollup_is_pending(r) and not _rollup_is_pending(prev_r):
                # re-run 直後の QUEUED/PENDING CheckRun は時刻未設定のため完了済み旧 run より優先する
                latest[key] = (ts, idx, r)
            elif ts and not prev_ts and not _rollup_is_pending(prev_r):
                latest[key] = (ts, idx, r)
            elif not ts and not prev_ts and idx > prev_idx:
                latest[key] = (ts, idx, r)
    return [entry[2] for entry in sorted(latest.values(), key=lambda x: x[1])]


def _summarize_rollup(rollup: Any) -> Dict[str, Any]:
    passed = failed = pending = 0
    failed_names: List[str] = []
    pending_names: List[str] = []
    rows = _dedupe_rollup(rollup) if isinstance(rollup, list) else []
    for r in rows:
        name = (
            str(r.get("name") or "").strip()
            or str(r.get("context") or "").strip()
            or str(r.get("workflowName") or "").strip()
            or "(unnamed)"
        )
        concl = str(r.get("conclusion") or "").upper()
        st = str(r.get("status") or r.get("state") or "").upper()
        val = concl or st
        if val in _CHECK_PASS_STATES:
            passed += 1
        elif val in _CHECK_FAIL_STATES:
            failed += 1
            failed_names.append(name)
        else:
            pending += 1
            pending_names.append(name)
    return {
        "total": passed + failed + pending,
        "passed": passed,
        "failed": failed,
        "pending": pending,
        "failedNames": sorted(set(failed_names)),
        "pendingNames": sorted(set(pending_names)),
    }


def _compute_pr_diff_hashes(owner: str, repo: str, num: str, timeout: float = 60.0) -> Tuple[str, str, str]:
    """gh pr diff の生 SHA-256（diffSha256）と git patch-id --stable の結果を (patch_id, diff_sha256, error) で返す。"""
    diff = gh(["pr", "diff", str(num), "-R", f"{owner}/{repo}"], timeout=timeout)
    if diff is None:
        return "", "", "gh pr diff failed"
    diff_sha256 = hashlib.sha256(diff.encode("utf-8")).hexdigest() if diff.strip() else ""
    try:
        r = subprocess.run(
            GIT_PURE_PREFIX + ["patch-id", "--stable"],
            input=diff,
            capture_output=True,
            text=True,
            timeout=30.0,
            env=_pure_git_env(),
        )
    except (OSError, subprocess.TimeoutExpired) as e:
        return "", diff_sha256, f"git patch-id failed: {e}"
    if r.returncode != 0:
        return "", diff_sha256, f"git patch-id exited {r.returncode}"
    first = (r.stdout or "").strip().splitlines()
    if not first:
        return "", diff_sha256, "empty patch-id"
    pid = first[0].split()[0].strip().lower()
    if not FULL_HEX_OID_RE.fullmatch(pid):
        return "", diff_sha256, "invalid patch-id"
    return pid, diff_sha256, ""


def inspect_pr(ref: str, include_diff: bool = True) -> Dict[str, Any]:
    """PR の版・CI・レビュー・未チェック項目・diffSha256・patch-id を 1 回の照会でまとめて返す。"""
    parsed = parse_pr_ref(ref)
    if parsed is None:
        return {"ref": ref, "error": f"PR 参照の形式が不正です: {ref}"}
    owner, repo, num = parsed
    url = f"https://github.com/{owner}/{repo}/pull/{num}"
    fields = "number,url,title,state,isDraft,headRefOid,baseRefName,mergeStateStatus,reviewDecision,mergedAt,body,statusCheckRollup"
    raw = gh(["pr", "view", num, "-R", f"{owner}/{repo}", "--json", fields], timeout=30.0)
    if not raw:
        return {"ref": ref, "owner": owner, "repo": repo, "number": int(num), "url": url, "error": "gh pr view failed"}
    try:
        data = json.loads(raw)
    except ValueError:
        return {"ref": ref, "owner": owner, "repo": repo, "number": int(num), "url": url, "error": "invalid json from gh pr view"}
    if not isinstance(data, dict):
        return {"ref": ref, "owner": owner, "repo": repo, "number": int(num), "url": url, "error": "unexpected response"}

    from yt.pr_checklist import extract_unchecked_items

    unchecked = extract_unchecked_items(str(data.get("body") or ""))
    patch_id = ""
    diff_sha256 = ""
    patch_err = ""
    if include_diff:
        patch_id, diff_sha256, patch_err = _compute_pr_diff_hashes(owner, repo, num)

    res: Dict[str, Any] = {
        "ref": ref,
        "owner": owner,
        "repo": repo,
        "number": int(data.get("number") or num),
        "url": str(data.get("url") or url),
        "title": str(data.get("title") or ""),
        "state": str(data.get("state") or ""),
        "isDraft": bool(data.get("isDraft")),
        "headRefOid": str(data.get("headRefOid") or ""),
        "baseRefName": str(data.get("baseRefName") or ""),
        "mergeStateStatus": str(data.get("mergeStateStatus") or ""),
        "reviewDecision": str(data.get("reviewDecision") or ""),
        "mergedAt": data.get("mergedAt"),
        "checks": _summarize_rollup(data.get("statusCheckRollup")),
        "uncheckedChecklist": unchecked,
    }
    if include_diff:
        res["diffSha256"] = diff_sha256
        res["patchId"] = patch_id
        if patch_err:
            res["patchIdError"] = patch_err
    return res


def collect_gh_commits(
    slugs: List[str],
    since_iso: str,
    max_repos: int = 5,
    max_pages: int = 5,
    timeout: int = 10,
) -> Tuple[List[Dict[str, str]], List[str], List[str], Dict[str, str]]:
    """GitHub API (gh api) から最大 max_repos リポのコミット履歴をページネーション（最大 max_pages ページ）で取得する。
    (commits, ok_slugs, failed_slugs, truncated_since_iso_by_slug) を返す。
    上限ページ到達後も since_iso まで届かない活発リポは取得できた最古コミット時刻を記録し、それより前の返事を偽 0% にしない。
    """
    commits: List[Dict[str, str]] = []
    ok_slugs: List[str] = []
    failed_slugs: List[str] = []
    truncated_since: Dict[str, str] = {}
    for slug in slugs[:max_repos]:
        if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", slug):
            failed_slugs.append(slug)
            continue
        seen_shas: set = set()
        repo_commits: List[Dict[str, str]] = []
        last_page_tail_iso = ""
        reached_end = False
        failed = False
        for page in range(1, max_pages + 1):
            qs = f"since={since_iso}&per_page=100" if page == 1 else f"since={since_iso}&per_page=100&page={page}"
            cmd = ["gh", "api", f"repos/{slug}/commits?{qs}"]
            try:
                res = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
            except (OSError, subprocess.TimeoutExpired):
                failed = True
                break
            if res.returncode != 0:
                failed = True
                break
            try:
                items = json.loads(res.stdout)
            except ValueError:
                failed = True
                break
            if not isinstance(items, list):
                failed = True
                break
            new_in_page = 0
            page_tail_iso = ""
            for item in items:
                if not isinstance(item, dict):
                    continue
                sha = str(item.get("sha") or "")
                c_obj = item.get("commit") if isinstance(item.get("commit"), dict) else {}
                committer = c_obj.get("committer") if isinstance(c_obj.get("committer"), dict) else {}
                author = c_obj.get("author") if isinstance(c_obj.get("author"), dict) else {}
                iso_dt = str(committer.get("date") or author.get("date") or "")
                msg = str(c_obj.get("message") or "")
                subj = msg.splitlines()[0].strip() if msg else ""
                if not sha or not iso_dt:
                    continue
                page_tail_iso = iso_dt
                if sha in seen_shas:
                    continue
                seen_shas.add(sha)
                new_in_page += 1
                repo_commits.append(
                    {
                        "sha": sha[:8],
                        "iso": iso_dt,
                        "date": iso_dt[:10],
                        "repoSlug": slug,
                        "subject": subj,
                        "text": msg,
                    }
                )
            if page_tail_iso:
                last_page_tail_iso = page_tail_iso
            if len(items) < 100:
                reached_end = True
                break
            if new_in_page == 0:
                break
        if failed and not repo_commits:
            failed_slugs.append(slug)
            continue
        ok_slugs.append(slug)
        commits.extend(repo_commits)
        if (not reached_end or failed) and last_page_tail_iso:
            truncated_since[slug] = last_page_tail_iso
    return commits, ok_slugs, failed_slugs, truncated_since


def main_github(argv: Optional[List[str]] = None) -> int:
    import argparse

    p = argparse.ArgumentParser(prog="yt github")
    sub = p.add_subparsers(dest="cmd", required=True)
    ip = sub.add_parser("inspect-pr", help="PR の版・CI・レビュー・未チェック項目・patch-id を一括取得")
    ip.add_argument("prs", nargs="+", help="PR URL または owner/repo#番号（複数可）")
    ip.add_argument("--no-diff", action="store_true", help="gh pr diff / patch-id 計算を省略する")
    args = p.parse_args(argv)
    if args.cmd == "inspect-pr":
        rows = [inspect_pr(ref, include_diff=not args.no_diff) for ref in args.prs]
        print(json.dumps(rows, ensure_ascii=False, indent=2))
        return 1 if any(r.get("error") for r in rows) else 0
    return 2
