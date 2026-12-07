#!/usr/bin/env python3
"""較正の結果（有効なルール束のスナップショットと、採用率・撤回率ダイジェスト）を持ち出し・復元する。

使い方:
  calibration.py snapshot --out <束フォルダ> [--config-dir ~/.config/your-turn] [--project <リポジトリ>] [--redact-url]
      現在有効な個人設定（config.json・profile.md）、参照されている個人スキル差分、および対象リポジトリの
      チーム初期値（.your-turn/）を 1 つの束として写し取り、破損検知用 SHA-256 付き manifest.json を生成する。
      生の返事履歴や会話本文は一切含めない（公開リポジトリに置く場合は --redact-url で boardUrl を空にする）。
  calibration.py restore --bundle <束フォルダ> [--config-dir ~/.config/your-turn]
                         [--personal-skills-dir ~/.claude/skills] [--project <リポジトリ>]
      snapshot で写し取った束のハッシュとパス境界を検証し、空の環境または既存環境へ冪等に復元する。
  calibration.py digest --record --out <calibration-digest.json> [--markdown <calibration-digest.md>]
                        --period <YYYY-MM-DD..YYYY-MM-DD> --stats <reversals.json> [--pruned <項目名> ...]
      reversals.py --json が出力した集計値（全体の採用率・撤回率、種類別、証明の階段別）だけを
      ダイジェストファイルに追記・同期間上書き更新する（生の返事本文は含めない）。
  calibration.py digest --read <calibration-digest.json>
      ダイジェストから過去の期間の推移を Markdown 表として読み戻す（Artifact が無くても過去分を参照できる）。
"""

import argparse
import datetime
import hashlib
import json
import os
import re
import sys
import tempfile
from typing import Dict, List, Optional

PLUGIN_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
SAFE_SKILL_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def ensure_no_symlink_ancestors(root_dir: str, target_path: str, allow_root_symlink: bool = False) -> str:
    root_abs = os.path.abspath(root_dir)
    if os.path.islink(root_abs):
        if not allow_root_symlink or not os.path.isdir(os.path.realpath(root_abs)):
            raise ValueError(f"対象ルートがシンボリックリンクです: {root_abs}")
        rel_from_orig = os.path.relpath(os.path.abspath(target_path), root_abs)
        root_abs = os.path.realpath(root_abs)
        target_abs = os.path.abspath(os.path.join(root_abs, rel_from_orig))
    else:
        target_abs = os.path.abspath(target_path)
    rel = os.path.relpath(target_abs, root_abs)
    if rel.startswith("..") or os.path.isabs(rel):
        raise ValueError(f"境界外のパスです: {target_abs}")
    cur = root_abs
    for part in rel.split(os.sep):
        if part in ("", "."):
            continue
        cur = os.path.join(cur, part)
        if os.path.islink(cur):
            raise ValueError(f"経路にシンボリックリンクが含まれています: {cur}")
    return target_abs


def atomic_write_bytes(path: str, data: bytes, mode: int = 0o644) -> None:
    d = os.path.dirname(os.path.abspath(path)) or "."
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".cal.", suffix=".tmp", dir=d)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def atomic_write_text(path: str, text: str, mode: int = 0o644) -> None:
    atomic_write_bytes(path, text.encode("utf-8"), mode=mode)


def bundled_version(plugin_root: str) -> str:
    pj = os.path.join(plugin_root, ".claude-plugin", "plugin.json")
    if os.path.isfile(pj):
        try:
            with open(pj, encoding="utf-8") as f:
                return str(json.load(f).get("version") or "unknown")
        except Exception:
            pass
    return "unknown"


def find_repo_root(start_dir: str) -> Optional[str]:
    if not start_dir:
        return None
    d = os.path.abspath(os.path.expanduser(start_dir))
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


def referenced_personal_skill_names(config_path: str) -> List[str]:
    if not os.path.isfile(config_path):
        return []
    try:
        with open(config_path, encoding="utf-8") as f:
            cfg = json.load(f)
    except Exception:
        return []
    req = cfg.get("requiredSkills")
    if not isinstance(req, dict):
        return []
    names = set()
    for arr in req.values():
        if isinstance(arr, list):
            for item in arr:
                if isinstance(item, str) and item and not item.startswith("your-turn:"):
                    cand = item.split(":")[-1]
                    if cand not in (".", "..") and SAFE_SKILL_NAME_RE.fullmatch(cand):
                        names.add(cand)
    return sorted(names)


def copy_tree_clean(src_dir: str, dst_dir: str, base_out: str, manifest_files: List[Dict[str, str]]) -> None:
    src_real = os.path.realpath(src_dir)
    for root, dirs, files in os.walk(src_real):
        dirs[:] = [d for d in sorted(dirs) if d not in (".git", "__pycache__", "projects")]
        for fn in sorted(files):
            if fn.endswith(".jsonl") or fn == ".env" or fn.startswith(".env."):
                continue
            full = os.path.join(root, fn)
            if os.path.islink(full):
                continue
            rp = os.path.realpath(full)
            if not os.path.isfile(rp) or not rp.startswith(src_real + os.sep):
                continue
            rel_in_src = os.path.relpath(rp, src_real)
            dst_file = os.path.join(dst_dir, rel_in_src)
            with open(rp, "rb") as f:
                data = f.read()
            mode = os.stat(rp).st_mode & 0o777
            atomic_write_bytes(dst_file, data, mode=mode)
            rel_bundle = os.path.relpath(dst_file, base_out).replace(os.sep, "/")
            manifest_files.append({"path": rel_bundle, "sha256": hashlib.sha256(data).hexdigest()})


def cmd_snapshot(args: argparse.Namespace) -> int:
    out_dir = os.path.abspath(os.path.expanduser(args.out))
    cfg_dir = os.path.expanduser(args.config_dir)
    os.makedirs(out_dir, exist_ok=True)

    manifest_files: List[Dict[str, str]] = []

    # 1. ~/.config/your-turn/ (config.json, profile.md)
    for fn in ("config.json", "profile.md"):
        src = os.path.join(cfg_dir, fn)
        if os.path.isfile(src):
            rp = os.path.realpath(src)
            with open(rp, "rb") as f:
                raw = f.read()
            if fn == "config.json" and args.redact_url:
                try:
                    obj = json.loads(raw.decode("utf-8"))
                    if isinstance(obj, dict) and obj.get("boardUrl"):
                        obj["boardUrl"] = ""
                        raw = (json.dumps(obj, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
                except Exception:
                    pass
            dst = os.path.join(out_dir, "config", fn)
            mode = os.stat(rp).st_mode & 0o777
            atomic_write_bytes(dst, raw, mode=mode)
            manifest_files.append({"path": f"config/{fn}", "sha256": hashlib.sha256(raw).hexdigest()})

    # 2. 参照されている個人スキル差分（同梱スキルそのものは複製しない）
    plugin_real = os.path.realpath(args.plugin_root)
    skill_roots = [
        os.path.expanduser(d)
        for d in (args.skills_dir or ["~/.claude/skills", "~/.agents/skills"])
    ]
    for sname in referenced_personal_skill_names(os.path.join(cfg_dir, "config.json")):
        if sname in (".", "..") or not SAFE_SKILL_NAME_RE.fullmatch(sname):
            continue
        for sroot in skill_roots:
            if not os.path.isdir(sroot):
                continue
            sroot_real = os.path.realpath(sroot)
            cand = os.path.join(sroot_real, sname)
            if os.path.islink(cand) or not os.path.isdir(cand):
                continue
            cand_real = os.path.realpath(cand)
            if not cand_real.startswith(sroot_real + os.sep):
                continue
            if cand_real.startswith(plugin_real + os.sep):
                continue
            copy_tree_clean(
                cand_real,
                os.path.join(out_dir, "personal-skills", sname),
                out_dir,
                manifest_files,
            )
            break

    # 3. 対象リポジトリの .your-turn/（存在する場合）
    repo = find_repo_root(args.project) if args.project else None
    if repo:
        yt_raw = os.path.join(repo, ".your-turn")
        yt_real = os.path.realpath(yt_raw)
        if not os.path.islink(yt_raw) and os.path.isdir(yt_raw) and yt_real == os.path.join(repo, ".your-turn"):
            sr = os.path.join(yt_raw, "stop-rules.md")
            if not os.path.islink(sr) and os.path.isfile(sr) and os.path.realpath(sr).startswith(yt_real + os.sep):
                with open(os.path.realpath(sr), "rb") as f:
                    data = f.read()
                dst = os.path.join(out_dir, "team-defaults", "stop-rules.md")
                atomic_write_bytes(dst, data)
                manifest_files.append(
                    {"path": "team-defaults/stop-rules.md", "sha256": hashlib.sha256(data).hexdigest()}
                )
            pdir = os.path.join(yt_raw, "principles")
            if not os.path.islink(pdir) and os.path.isdir(pdir) and os.path.realpath(pdir) == os.path.join(yt_real, "principles"):
                copy_tree_clean(
                    pdir,
                    os.path.join(out_dir, "team-defaults", "principles"),
                    out_dir,
                    manifest_files,
                )

    manifest_files.sort(key=lambda x: x["path"])
    manifest = {
        "schemaVersion": 1,
        "bundledPluginVersion": bundled_version(args.plugin_root),
        "capturedAt": args.now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "containsRawReplies": False,
        "files": manifest_files,
    }
    atomic_write_text(
        os.path.join(out_dir, "manifest.json"),
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
    )
    print(f"スナップショット保存完了: {out_dir}（{len(manifest_files)} ファイル）")
    return 0


def cmd_restore(args: argparse.Namespace) -> int:
    bundle_dir = os.path.abspath(os.path.expanduser(args.bundle))
    if os.path.islink(bundle_dir) or not os.path.isdir(bundle_dir):
        print(f"有効な束フォルダが見つかりません: {bundle_dir}", file=sys.stderr)
        return 2
    bundle_real = os.path.realpath(bundle_dir)
    manifest_path = os.path.join(bundle_real, "manifest.json")
    if os.path.islink(manifest_path) or not os.path.isfile(manifest_path):
        print(f"manifest.json が見つかりません: {manifest_path}", file=sys.stderr)
        return 2

    with open(manifest_path, encoding="utf-8") as f:
        manifest = json.load(f)

    files = manifest.get("files") or []
    for entry in files:
        rel = str(entry.get("path") or "")
        if not rel or "\\" in rel or rel.startswith("/") or ".." in rel.split("/"):
            print(f"不正なパスが含まれています: {rel}", file=sys.stderr)
            return 2
        try:
            ensure_no_symlink_ancestors(bundle_real, os.path.join(bundle_real, rel))
        except ValueError as e:
            print(str(e), file=sys.stderr)
            return 2
        full = os.path.join(bundle_real, rel)
        if not os.path.isfile(full) or not os.path.realpath(full).startswith(bundle_real + os.sep):
            print(f"束内のファイルが欠落または境界外です: {rel}", file=sys.stderr)
            return 2
        actual = sha256_file(full)
        if actual != entry.get("sha256"):
            print(f"SHA-256 不一致（破損検知）: {rel}", file=sys.stderr)
            return 2

    cfg_dir = os.path.abspath(os.path.expanduser(args.config_dir))
    pskills_dir = os.path.abspath(os.path.expanduser(args.personal_skills_dir)) if args.personal_skills_dir else ""
    proj_dir = os.path.abspath(os.path.expanduser(args.project)) if args.project else ""

    # フェーズ A: 全書き込み先の事前検証（途中で失敗して半端な書き込みを残さない）
    planned_writes = []
    skipped_team = 0
    for entry in files:
        rel = entry["path"]
        src = os.path.join(bundle_real, rel)
        dst_root = ""
        raw_dst = ""
        allow_root_sym = False
        if rel.startswith("config/"):
            dst_root = cfg_dir
            raw_dst = os.path.join(cfg_dir, rel[len("config/") :])
            allow_root_sym = True
        elif rel.startswith("personal-skills/") and pskills_dir:
            dst_root = pskills_dir
            raw_dst = os.path.join(pskills_dir, rel[len("personal-skills/") :])
            allow_root_sym = True
        elif rel.startswith("team-defaults/"):
            if proj_dir:
                dst_root = os.path.join(proj_dir, ".your-turn")
                raw_dst = os.path.join(dst_root, rel[len("team-defaults/") :])
            else:
                skipped_team += 1
                continue
        else:
            continue

        try:
            resolved_dst = ensure_no_symlink_ancestors(dst_root, raw_dst, allow_root_symlink=allow_root_sym)
        except ValueError as e:
            print(str(e), file=sys.stderr)
            return 2
        planned_writes.append((entry, src, resolved_dst))

    # フェーズ B: 検証通過後にまとめて原子的に書き込む
    restored = 0
    for entry, src, dst in planned_writes:
        if os.path.isfile(dst) and sha256_file(dst) == entry["sha256"]:
            continue
        mode = os.stat(src).st_mode & 0o777
        with open(src, "rb") as f:
            data = f.read()
        atomic_write_bytes(dst, data, mode=mode)
        restored += 1

    note = f"（束内の team-defaults {skipped_team} 件も展開する場合は --project <repo> を指定）" if skipped_team else ""
    print(f"スナップショット検証・復元完了: 更新 {restored} ファイル（設定先: {cfg_dir}）{note}")
    return 0


def fmt_rev(bucket: Dict[str, object]) -> str:
    if bucket.get("reversalVerified") is False:
        return "unknown"
    rr = bucket.get("reversalRate")
    if rr is None:
        return "-"
    return f"{float(rr):.1%}"  # type: ignore[arg-type]


def render_digest_markdown(digest: Dict[str, object]) -> str:
    periods = digest.get("periods") or []
    lines = [
        "# YOUR TURN!!! 較正ダイジェスト（集計推移のみ・生履歴なし）",
        "",
        "| 期間 | 判定窓 | 推奨あり返事 | 採用数（採用率） | 判定対象採用数 | 撤回数（撤回率） | 外した仕組み |",
        "|---|---|---|---|---|---|---|",
    ]
    for p in periods:  # type: ignore[assignment]
        ov = p.get("overall") or {}
        w_rec = int(ov.get("withRecommendation") or 0)
        adp = int(ov.get("adopted") or 0)
        adp_rate = f"{ov['adoptionRate']:.1%}" if ov.get("adoptionRate") is not None else "-"
        mat = int(ov.get("maturedAdopted") or 0)
        rev_cell = "unknown" if ov.get("reversalVerified") is False else f"{int(ov.get('reversed') or 0)} ({fmt_rev(ov)})"
        pruned = "、".join(p.get("prunedMechanisms") or []) or "なし"
        lines.append(
            f"| {p['period']} | {p.get('windowDays', 7)}日 | {w_rec} | {adp} ({adp_rate}) | {mat} | {rev_cell} | {pruned} |"
        )

    if periods:
        latest = periods[-1]
        by_cat = latest.get("byCategory") or {}
        if by_cat:
            lines += [
                "",
                f"## 直近期間（{latest['period']}）の種類別内訳",
                "",
                "| 種類 | 推奨あり | 採用数（採用率） | 判定対象採用数 | 撤回数（撤回率） |",
                "|---|---|---|---|---|",
            ]
            for cat, st in sorted(by_cat.items()):
                ar = f"{st['adoptionRate']:.1%}" if st.get("adoptionRate") is not None else "-"
                rcell = "unknown" if st.get("reversalVerified") is False else f"{st.get('reversed', 0)} ({fmt_rev(st)})"
                lines.append(f"| {cat} | {st.get('withRecommendation', 0)} | {st.get('adopted', 0)} ({ar}) | {st.get('maturedAdopted', 0)} | {rcell} |")
        by_proof = latest.get("byProofStep") or {}
        if by_proof:
            lines += [
                "",
                f"## 直近期間（{latest['period']}）の証明の階段別内訳",
                "",
                "| 証明の階段 | 推奨あり | 採用数（採用率） | 判定対象採用数 | 撤回数（撤回率） |",
                "|---|---|---|---|---|",
            ]
            for step, st in sorted(by_proof.items()):
                ar = f"{st['adoptionRate']:.1%}" if st.get("adoptionRate") is not None else "-"
                rcell = "unknown" if st.get("reversalVerified") is False else f"{st.get('reversed', 0)} ({fmt_rev(st)})"
                lines.append(f"| {step} | {st.get('withRecommendation', 0)} | {st.get('adopted', 0)} ({ar}) | {st.get('maturedAdopted', 0)} | {rcell} |")
    return "\n".join(lines) + "\n"


def sanitize_bucket(b: Dict[str, object]) -> Dict[str, object]:
    """集計数値のみを通し、生のテキストや個別 ID が混入しないことを保証する。"""
    w_rec = int(b.get("withRecommendation") or 0)
    adp = int(b.get("adopted") or 0)
    mat = int(b.get("maturedAdopted") or 0)
    verified = b.get("reversalVerified") is not False
    rev = int(b.get("reversed") or 0) if verified else None
    return {
        "totalReplies": int(b.get("totalReplies") or 0),
        "withRecommendation": w_rec,
        "adopted": adp,
        "adoptionRate": round(adp / w_rec, 4) if w_rec > 0 else None,
        "maturedAdopted": mat,
        "reversalVerified": verified,
        "reversed": rev,
        "reversalRate": (round(rev / mat, 4) if (verified and rev is not None and mat > 0) else None),
    }


def cmd_digest(args: argparse.Namespace) -> int:
    if args.read:
        p = os.path.expanduser(args.read)
        if not os.path.isfile(p):
            print(f"ダイジェストが見つかりません: {p}", file=sys.stderr)
            return 2
        with open(p, encoding="utf-8") as f:
            digest = json.load(f)
        print(render_digest_markdown(digest), end="")
        return 0

    if not args.record or not args.out or not args.period or not args.stats:
        print("--record には --out, --period, --stats が必要です", file=sys.stderr)
        return 2
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}\.\.\d{4}-\d{2}-\d{2}", args.period):
        print("--period は YYYY-MM-DD..YYYY-MM-DD 形式で指定してください", file=sys.stderr)
        return 2

    out_path = os.path.abspath(os.path.expanduser(args.out))
    existing: Dict[str, object] = {"schemaVersion": 1, "containsRawReplies": False, "periods": []}
    if os.path.isfile(out_path):
        with open(out_path, encoding="utf-8") as f:
            loaded = json.load(f)
            if isinstance(loaded, dict) and isinstance(loaded.get("periods"), list):
                existing = loaded

    with open(os.path.expanduser(args.stats), encoding="utf-8") as f:
        stats = json.load(f)

    entry = {
        "period": args.period,
        "recordedAt": args.now or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "windowDays": int(stats.get("windowDays") or 7),
        "overall": sanitize_bucket(stats.get("overall") or {}),
        "byCategory": {
            str(k): sanitize_bucket(v)
            for k, v in sorted((stats.get("byCategory") or {}).items())
            if isinstance(v, dict)
        },
        "byProofStep": {
            str(k): sanitize_bucket(v)
            for k, v in sorted((stats.get("byProofStep") or {}).items())
            if isinstance(v, dict)
        },
        "prunedMechanisms": [str(x) for x in (args.pruned or [])],
    }
    causes = stats.get("reversalCauses")
    if isinstance(causes, dict):
        entry["reversalCauses"] = {
            k: int(causes.get(k) or 0) for k in ("judgment", "information", "circumstance", "unclassified")
        }

    periods: List[Dict[str, object]] = [
        p for p in (existing.get("periods") or []) if isinstance(p, dict) and p.get("period") != args.period  # type: ignore[union-attr]
    ]
    periods.append(entry)
    periods.sort(key=lambda x: str(x.get("period") or ""))
    existing["periods"] = periods
    existing["containsRawReplies"] = False

    atomic_write_text(out_path, json.dumps(existing, ensure_ascii=False, indent=2) + "\n")
    md_text = render_digest_markdown(existing)
    if args.markdown:
        atomic_write_text(os.path.abspath(os.path.expanduser(args.markdown)), md_text)
    print(md_text, end="")
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description="Export/restore rule bundle and calibration digest")
    sub = p.add_subparsers(dest="cmd", required=True)

    sp = sub.add_parser("snapshot")
    sp.add_argument("--out", required=True)
    sp.add_argument("--config-dir", default="~/.config/your-turn")
    sp.add_argument("--project", default="")
    sp.add_argument("--plugin-root", default=PLUGIN_ROOT)
    sp.add_argument("--skills-dir", action="append")
    sp.add_argument("--redact-url", action="store_true")
    sp.add_argument("--now", default="")

    rs = sub.add_parser("restore")
    rs.add_argument("--bundle", required=True)
    rs.add_argument("--config-dir", default="~/.config/your-turn")
    rs.add_argument("--personal-skills-dir", default="~/.claude/skills")
    rs.add_argument("--project", default="")

    dg = sub.add_parser("digest")
    dg.add_argument("--record", action="store_true")
    dg.add_argument("--read", default="")
    dg.add_argument("--out", default="")
    dg.add_argument("--markdown", default="")
    dg.add_argument("--period", default="")
    dg.add_argument("--stats", default="")
    dg.add_argument("--pruned", action="append")
    dg.add_argument("--now", default="")

    args = p.parse_args()
    if args.cmd == "snapshot":
        return cmd_snapshot(args)
    if args.cmd == "restore":
        return cmd_restore(args)
    return cmd_digest(args)


if __name__ == "__main__":
    sys.exit(main())
