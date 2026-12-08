#!/usr/bin/env python3
"""profile.md の世代マーカーを読み、未変更の旧既定値だけを新既定値へ移行する。

出典: pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は skills/principles/references/pstack-LICENSE.txt）の skills/setup-pstack/SKILL.md を参考にした。

使い方:
    python3 skills/setup/scripts/migrate-defaults.py <profile.md> [--apply] [--tone auto|standard|gal|keep] [--project <dir>] [--json]

動作:
- 世代マーカー `<!-- your-turn-defaults: N -->`（または `# defaults: N`）を認識する。
  マーカーが無い既存ファイルは世代 1（v2.5.x〜v2.6.0 初期）として扱う。
- 旧世代の既定値のまま手が入っていない項目だけを現行世代（世代 2）の既定値へ置換し、
  利用者が選んだ値・独自の見出し・コードブロック内の記述はすべて保持する。
- リポジトリ別の `.your-turn/` ハッシュは `~/.local/state/your-turn/team-defaults.json`
  （`YOUR_TURN_STATE_DIR` で変更可）にリポジトリ単位で記録し、複数リポジトリを併用しても
  全リポジトリ共通の `profile.md` が揺れないようにする。
- `--apply` 時はシンボリックリンク先と元のファイル権限（パーミッション）を維持したまま原子的に書き換える。
- 2 回続けて実行しても 2 回目は変更ゼロで収束する（冪等）。
"""

import argparse
import hashlib
import json
import os
import re
import sys
import tempfile
from typing import Dict, List, Optional, Tuple

CURRENT_GEN = 2

MARKER_HTML_RE = re.compile(
    r"^\s*<!--\s*your-turn-defaults:\s*(\d+)(?:\s+team:([0-9a-f]+))?\s*-->\s*$"
)
MARKER_HASH_RE = re.compile(r"^\s*#\s*defaults:\s*(\d+)(?:\s+team:([0-9a-f]+))?\s*$")
FENCE_RE = re.compile(r"^ {0,3}(```|~~~)")
HEADING_RE = re.compile(r"^##\s+(.*?)\s*$")
BULLET_RE = re.compile(
    r"^([ \t]*-[ \t]*(|\*\*))([^:：*\n]+?)(\2)([ \t]*[:：][ \t]*)(.*?)([ \t]*\r?)$"
)

OLD_TONE_JA = {"", "既定", "デフォルト", "既定（ギャル口調）", "既定(ギャル口調)"}
OLD_TONE_EN = {"", "default", "default (gal tone)"}

# v2.6.0 で撤回判定ウィンドウ項目が導入された時点で既定は 7 日のため、
# 明示の「30日」はユーザー指定として保持し、「既定（30日）」等の旧既定表記のみ置換する。
OLD_REV_JA = {"既定", "デフォルト", "既定（30日）", "既定（30 日）", "既定(30日)"}
OLD_REV_EN = {"default", "default (30 days)"}

OLD_PRIO_JA = {
    "なし",
    "既定",
    "デフォルト",
    "stop-rules.md",
    "既定の stop-rules.md",
    "既定（stop-rules.md）",
    "既定(stop-rules.md)",
}
NEW_PRIO_JA = "既定（同梱 stop-rules.md と .your-turn/stop-rules.md を下限とする）"
OLD_PRIO_EN = {"none", "default", "stop-rules.md", "default (stop-rules.md)"}
NEW_PRIO_EN = "default (bundled stop-rules.md and .your-turn/stop-rules.md as safety floors)"

DEFAULT_DELEGATION_JA = "標準（4 条件＋チーム下限で止まり、draft PR や bot 対応は自動で進める）"
DEFAULT_PAIR_JA = "使わない"


def find_repo_root(start_dir: str) -> Optional[str]:
    if not start_dir:
        return None
    d = os.path.abspath(start_dir)
    while not os.path.isdir(d) and d not in ("/", "."):
        d = os.path.dirname(d)
    if not os.path.isdir(d):
        return None
    d = os.path.realpath(d)
    while True:
        if os.path.exists(os.path.join(d, ".git")):
            return d
        if d == "/":
            break
        d = os.path.dirname(d)
    return None


def compute_team_hash(repo_root: Optional[str]) -> Optional[str]:
    if not repo_root:
        return None
    repo = os.path.realpath(repo_root)
    yt_raw = os.path.join(repo, ".your-turn")
    if os.path.islink(yt_raw) or not os.path.isdir(yt_raw):
        return None
    yt_real = os.path.realpath(yt_raw)
    if yt_real != os.path.join(repo, ".your-turn"):
        return None

    entries: List[Tuple[str, bytes]] = []
    sr_raw = os.path.join(yt_raw, "stop-rules.md")
    sr_real = os.path.realpath(sr_raw)
    if os.path.isfile(sr_raw) and os.path.isfile(sr_real) and sr_real.startswith(yt_real + os.sep):
        with open(sr_real, "rb") as f:
            entries.append(("stop-rules.md", f.read()))

    p_raw = os.path.join(yt_raw, "principles")
    if not os.path.islink(p_raw) and os.path.isdir(p_raw):
        p_real = os.path.realpath(p_raw)
        if p_real == os.path.join(yt_real, "principles"):
            for root, dirs, files in os.walk(p_raw):
                if os.path.relpath(root, p_raw).count(os.sep) >= 3:
                    dirs[:] = []
                for fn in sorted(files):
                    if not fn.endswith(".md"):
                        continue
                    cand = os.path.join(root, fn)
                    rp = os.path.realpath(cand)
                    if os.path.isfile(rp) and rp.startswith(p_real + os.sep):
                        rel = "principles/" + os.path.relpath(cand, p_raw).replace(os.sep, "/")
                        with open(rp, "rb") as f:
                            entries.append((rel, f.read()))

    if not entries:
        return None
    h = hashlib.sha256()
    for rel, data in sorted(entries, key=lambda x: x[0]):
        h.update(rel.encode("utf-8") + b"\0" + data + b"\0")
    return h.hexdigest()[:12]


def state_file_path() -> str:
    state_dir = os.environ.get("YOUR_TURN_STATE_DIR") or os.path.join(
        os.path.expanduser("~"), ".local", "state", "your-turn"
    )
    return os.path.join(state_dir, "team-defaults.json")


def load_team_state() -> Dict[str, str]:
    p = state_file_path()
    if not os.path.isfile(p):
        return {}
    try:
        with open(p, encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, dict):
            return {str(k): str(v) for k, v in data.items() if isinstance(v, str)}
    except Exception:
        pass
    return {}


def save_team_state(state: Dict[str, str]) -> None:
    p = state_file_path()
    d = os.path.dirname(p)
    os.makedirs(d, mode=0o700, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".team-defaults.", suffix=".tmp", dir=d)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(state, f, ensure_ascii=False, indent=2, sort_keys=True)
            f.write("\n")
        os.chmod(tmp_path, 0o600)
        os.replace(tmp_path, p)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise


def strip_backticks(val: str) -> str:
    v = val.strip()
    if len(v) >= 2 and v.startswith("`") and v.endswith("`"):
        return v[1:-1].strip()
    return v


def build_marker(gen: int) -> str:
    return f"<!-- your-turn-defaults: {gen} -->"


def find_marker_line(lines: List[str]) -> Tuple[Optional[int], int]:
    fence = False
    for idx, raw in enumerate(lines):
        s = raw.rstrip("\r\n")
        if FENCE_RE.match(s):
            fence = not fence
            continue
        if fence:
            continue
        m = MARKER_HTML_RE.match(s) or MARKER_HASH_RE.match(s)
        if m:
            return idx, int(m.group(1))
    return None, 1


def migrate_text(
    text: str,
    tone_choice: str = "auto",
) -> Dict[str, object]:
    lines = text.splitlines(keepends=True)
    nl = "\r\n" if "\r\n" in text else "\n"

    _, gen_before = find_marker_line(lines)

    replaced: List[Dict[str, str]] = []
    added: List[Dict[str, str]] = []
    preserved: List[Dict[str, str]] = []
    notes: List[str] = []
    needs_tone_prompt = False
    effective_tone = "standard" if tone_choice == "auto" else tone_choice

    seen_keys = set()
    rules_sec_start: Optional[int] = None
    rules_sec_last_bullet: Optional[int] = None
    last_top_bullet: Optional[int] = None
    current_sec = ""

    fence = False
    out_lines = list(lines)

    for idx, raw in enumerate(out_lines):
        line_body = raw.rstrip("\r\n")
        line_ending = raw[len(line_body) :] or nl
        if FENCE_RE.match(line_body):
            fence = not fence
            continue
        if fence:
            continue
        hm = HEADING_RE.match(line_body)
        if hm:
            current_sec = hm.group(1)
            if "スキルの拡張" in current_sec or "優先する規則" in current_sec or "Rules" in current_sec:
                rules_sec_start = idx
            continue

        bm = BULLET_RE.match(line_body)
        if not bm:
            continue
        prefix, _, raw_key, suffix_bold, sep, raw_val, _ = bm.groups()
        key = raw_key.strip()
        key_lower = key.lower()
        val_clean = strip_backticks(raw_val)

        if prefix.startswith("-") or prefix.lstrip(" \t") == prefix:
            last_top_bullet = idx
        if rules_sec_start is not None and current_sec and (
            "スキルの拡張" in current_sec or "優先する規則" in current_sec or "Rules" in current_sec
        ):
            rules_sec_last_bullet = idx

        # 1. 会話の口調 / Conversation tone
        if key in ("会話の口調",) or key_lower == "conversation tone":
            is_en = key_lower == "conversation tone"
            seen_keys.add("tone")
            is_old_def = (
                (val_clean.lower() in OLD_TONE_EN) if is_en else (val_clean in OLD_TONE_JA)
            )
            if gen_before < 2 and is_old_def:
                needs_tone_prompt = True
                if effective_tone == "keep":
                    preserved.append({"key": key, "value": val_clean or "(空)"})
                else:
                    new_v = (
                        ("gal tone" if is_en else "ギャル口調")
                        if effective_tone == "gal"
                        else ("standard" if is_en else "標準")
                    )
                    out_lines[idx] = f"{prefix}{raw_key}{suffix_bold}{sep}{new_v}{line_ending}"
                    replaced.append({"key": key, "before": val_clean or "(未指定)", "after": new_v})
            else:
                preserved.append({"key": key, "value": val_clean})
            continue

        # 2. 撤回判定ウィンドウ / Reversal window
        if key in ("撤回判定ウィンドウ",) or key_lower == "reversal window":
            is_en = key_lower == "reversal window"
            seen_keys.add("reversal_window")
            is_old_rev = (
                (val_clean.lower() in OLD_REV_EN) if is_en else (val_clean in OLD_REV_JA)
            )
            if gen_before < 2 and is_old_rev:
                new_v = "7 days" if is_en else "7日"
                out_lines[idx] = f"{prefix}{raw_key}{suffix_bold}{sep}{new_v}{line_ending}"
                replaced.append({"key": key, "before": val_clean, "after": new_v})
            else:
                preserved.append({"key": key, "value": val_clean})
            continue

        # 3. 優先する規則 / Priority rules
        if key in ("優先する規則",) or key_lower == "priority rules":
            is_en = key_lower == "priority rules"
            seen_keys.add("priority_rules")
            is_old_prio = (
                (val_clean.lower() in OLD_PRIO_EN) if is_en else (val_clean in OLD_PRIO_JA)
            )
            if gen_before < 2 and is_old_prio:
                new_v = NEW_PRIO_EN if is_en else NEW_PRIO_JA
                out_lines[idx] = f"{prefix}{raw_key}{suffix_bold}{sep}{new_v}{line_ending}"
                replaced.append({"key": key, "before": val_clean, "after": new_v})
            else:
                preserved.append({"key": key, "value": val_clean})
                if gen_before < 2 and val_clean not in (NEW_PRIO_JA, NEW_PRIO_EN):
                    notes.append(
                        "v2.7.0 から「優先する規則」は同梱 4 条件を下限とする追加制約として重なります（チームの .your-turn/stop-rules.md は緩められません）。"
                    )
            continue

        # 4. 委任の強さ / Delegation level
        if key in ("委任の強さ",) or key_lower == "delegation level":
            seen_keys.add("delegation")
            preserved.append({"key": key, "value": val_clean})
            continue

        # 5. 外部モデル（pair）
        if key in ("外部モデル（pair）", "外部モデル(pair)") or key_lower == "external models (pair)":
            seen_keys.add("pair")
            preserved.append({"key": key, "value": val_clean})
            continue

        # 6. その他のユーザー設定項目はすべて保持対象として記録
        if key not in ("ボード", "読む範囲") and key_lower not in ("board", "scope"):
            preserved.append({"key": key, "value": val_clean})

    # 世代 1 で欠けていた新既定項目の補完
    insert_lines: List[str] = []
    if gen_before < 2:
        if "tone" not in seen_keys:
            needs_tone_prompt = True
            if effective_tone != "keep":
                new_v = "ギャル口調" if effective_tone == "gal" else "標準"
                insert_lines.append(f"- 会話の口調: {new_v}{nl}")
                added.append({"key": "会話の口調", "after": new_v})
        if "delegation" not in seen_keys:
            insert_lines.append(f"- 委任の強さ: {DEFAULT_DELEGATION_JA}{nl}")
            added.append({"key": "委任の強さ", "after": DEFAULT_DELEGATION_JA})
        if "pair" not in seen_keys and rules_sec_start is not None:
            insert_lines.append(f"- 外部モデル（pair）: {DEFAULT_PAIR_JA}{nl}")
            added.append({"key": "外部モデル（pair）", "after": DEFAULT_PAIR_JA})

    if insert_lines:
        anchor = (
            rules_sec_last_bullet
            if rules_sec_last_bullet is not None
            else (rules_sec_start if rules_sec_start is not None else last_top_bullet)
        )
        if anchor is not None:
            scan_fence = False
            while anchor + 1 < len(out_lines):
                nxt = out_lines[anchor + 1].rstrip("\r\n")
                if FENCE_RE.match(nxt):
                    scan_fence = not scan_fence
                    anchor += 1
                    continue
                if scan_fence or nxt.startswith((" ", "\t")):
                    anchor += 1
                    continue
                if nxt == "":
                    k = anchor + 2
                    while k < len(out_lines) and out_lines[k].rstrip("\r\n") == "":
                        k += 1
                    if k < len(out_lines) and out_lines[k].startswith((" ", "\t")):
                        anchor = k - 1
                        continue
                break
            if not out_lines[anchor].endswith(("\n", "\r")):
                out_lines[anchor] = out_lines[anchor] + nl
            out_lines[anchor + 1 : anchor + 1] = insert_lines
        else:
            if out_lines and not out_lines[-1].endswith(("\n", "\r")):
                out_lines[-1] = out_lines[-1] + nl
            out_lines.extend(insert_lines)

    # 将来世代（gen > CURRENT_GEN）は下げない。項目挿入後の位置でマーカーを再探索して置換する
    target_gen = (
        gen_before
        if (gen_before < CURRENT_GEN and needs_tone_prompt and effective_tone == "keep")
        else max(gen_before, CURRENT_GEN)
    )
    new_marker_line = build_marker(target_gen) + nl

    cur_marker_idx, _ = find_marker_line(out_lines)
    if cur_marker_idx is not None:
        if out_lines[cur_marker_idx].rstrip("\r\n") != new_marker_line.rstrip("\r\n"):
            out_lines[cur_marker_idx] = new_marker_line
    elif target_gen >= CURRENT_GEN:
        fence_scan = False
        insert_pos = 0
        for i, l in enumerate(out_lines):
            s = l.rstrip("\r\n")
            if FENCE_RE.match(s):
                fence_scan = not fence_scan
                continue
            if not fence_scan and l.startswith("# "):
                insert_pos = i + 1
                break
        if insert_pos > 0 and not out_lines[insert_pos - 1].endswith(("\n", "\r")):
            out_lines[insert_pos - 1] += nl
        out_lines.insert(insert_pos, new_marker_line)

    new_text = "".join(out_lines)
    profile_changed = new_text != text

    return {
        "profile_changed": profile_changed,
        "generation_before": gen_before,
        "generation_after": target_gen,
        "needs_tone_prompt": needs_tone_prompt,
        "replaced": replaced,
        "added": added,
        "preserved": preserved,
        "notes": notes,
        "new_text": new_text,
    }


def format_report(res: Dict[str, object], applied: bool) -> str:
    lines: List[str] = []
    mode = "適用済み" if applied else "プレビュー（--apply で反映）"
    verb_rep = "置換した旧既定値" if applied else "置換予定の旧既定値"
    verb_add = "補完した新既定値" if applied else "補完予定の新既定値"

    if not res["changed"]:
        lines.append(
            f"既定値の移行（{mode}）: 変更なし（世代 {res['generation_after']} 適用済み）"
        )
        return "\n".join(lines)

    lines.append(
        f"既定値の移行（{mode}）: 世代 {res['generation_before']} -> {res['generation_after']}"
    )
    if res["team_updated"]:
        lines.append(
            f"- チーム初期値（.your-turn/）の変更を検出: {res['team_before'] or 'なし'} -> {res['team_after'] or 'なし'}（個人の選択はすべて保持）"
        )
    for item in res["replaced"]:  # type: ignore[attr-defined]
        lines.append(f"- {verb_rep}: {item['key']}: {item['before']} -> {item['after']}")
    for item in res["added"]:  # type: ignore[attr-defined]
        lines.append(f"- {verb_add}: {item['key']}: {item['after']}")
    if res["preserved"]:
        kept = ", ".join(f"{p['key']}={p['value']}" for p in res["preserved"])  # type: ignore[attr-defined]
        lines.append(f"- 保持したユーザー設定: {kept}")
    for note in res["notes"]:  # type: ignore[attr-defined]
        lines.append(f"- 注意: {note}")
    if res["needs_tone_prompt"] and not applied:
        lines.append(
            "- 要確認（一度だけ）: 旧既定の口調設定が検出されました。ギャル口調を続ける場合は --tone gal、標準文体にする場合は --tone standard を指定して --apply を実行してください。"
        )
    return "\n".join(lines)


def write_preserving_link_and_mode(profile_path: str, content: str) -> None:
    real_target = os.path.realpath(profile_path)
    orig_mode = os.stat(real_target).st_mode & 0o777
    target_dir = os.path.dirname(real_target) or "."
    fd, tmp_path = tempfile.mkstemp(prefix=".profile.", suffix=".tmp", dir=target_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as f:
            f.write(content)
        os.chmod(tmp_path, orig_mode)
        os.replace(tmp_path, real_target)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise


def main() -> int:
    parser = argparse.ArgumentParser(description="Migrate unmodified defaults in profile.md")
    parser.add_argument("profile", help="Path to profile.md")
    parser.add_argument("--apply", action="store_true", help="Write migrated result in place")
    parser.add_argument(
        "--tone",
        choices=("auto", "standard", "gal", "keep"),
        default="auto",
        help="Target value when migrating unmodified generation-1 tone default",
    )
    parser.add_argument("--project", default="", help="Project directory to inspect .your-turn/")
    parser.add_argument("--json", action="store_true", help="Output machine-readable JSON")
    args = parser.parse_args()

    if not os.path.isfile(args.profile):
        print(f"profile.md が見つかりません: {args.profile}", file=sys.stderr)
        return 2

    with open(args.profile, encoding="utf-8", newline="") as f:
        orig = f.read()

    res = migrate_text(orig, tone_choice=args.tone)

    if args.apply and res["needs_tone_prompt"] and args.tone == "auto":
        print(
            "旧既定の口調設定が含まれています。利用者に一度だけ確認のうえ、--tone standard または --tone gal を明示して --apply を実行してください。",
            file=sys.stderr,
        )
        return 2

    repo_root = find_repo_root(args.project) if args.project else None
    team_state = load_team_state() if repo_root else {}
    team_before = team_state.get(repo_root) if repo_root else None
    team_after = compute_team_hash(repo_root) if repo_root else None
    team_state_dirty = False
    team_updated = False

    if repo_root is not None:
        if team_before is None and team_after is not None:
            team_state[repo_root] = team_after
            team_state_dirty = True
            if int(res["generation_before"]) >= CURRENT_GEN:  # type: ignore[arg-type]
                team_updated = True
        elif team_before is not None and team_after != team_before:
            team_updated = True
            team_state_dirty = True
            if team_after is None:
                team_state.pop(repo_root, None)
            else:
                team_state[repo_root] = team_after

    res["team_before"] = team_before
    res["team_after"] = team_after
    res["team_updated"] = team_updated
    res["changed"] = bool(res["profile_changed"] or team_updated)

    if args.apply:
        if res["profile_changed"]:
            write_preserving_link_and_mode(args.profile, str(res["new_text"]))
        if team_state_dirty:
            save_team_state(team_state)

    out_payload = {
        k: v for k, v in res.items() if k not in ("new_text", "legacy_team_in_marker")
    }
    out_payload["applied"] = bool(args.apply and (res["profile_changed"] or team_state_dirty))
    if args.json:
        print(json.dumps(out_payload, ensure_ascii=False, indent=2))
    else:
        print(format_report(res, applied=bool(args.apply)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
