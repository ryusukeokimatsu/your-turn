#!/bin/bash
# scripts/yt.py と scripts/yt/ パッケージの構造制約を検査する。
# 1. Python 3.9 AST で全ファイルが構文通過すること
# 2. 標準ライブラリ以外の import が 0 件であること
# 3. cli.py と packs/ 以外のコアモジュールが yt.packs を import しないこと
# 4. -B なしでも scripts/yt/ 配下に __pycache__ を生成しないこと
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FAILED=0

arch_out="$(python3 -B - "$ROOT" <<'PY'
import ast
import os
import sys

root = sys.argv[1]
yt_entry = os.path.join(root, "scripts", "yt.py")
yt_dir = os.path.join(root, "scripts", "yt")

STDLIB_39 = {
    "__future__",
    "abc",
    "argparse",
    "ast",
    "base64",
    "collections",
    "contextlib",
    "copy",
    "csv",
    "dataclasses",
    "datetime",
    "enum",
    "errno",
    "fcntl",
    "fnmatch",
    "functools",
    "glob",
    "hashlib",
    "hmac",
    "io",
    "itertools",
    "json",
    "logging",
    "math",
    "operator",
    "os",
    "pathlib",
    "re",
    "secrets",
    "shlex",
    "shutil",
    "signal",
    "sqlite3",
    "stat",
    "string",
    "subprocess",
    "sys",
    "tempfile",
    "textwrap",
    "threading",
    "time",
    "traceback",
    "types",
    "typing",
    "unicodedata",
    "unittest",
    "urllib",
    "uuid",
    "warnings",
}

py_files = [yt_entry]
for r, _, files in os.walk(yt_dir):
    for fn in sorted(files):
        if fn.endswith(".py"):
            py_files.append(os.path.join(r, fn))

errs = []
for fp in sorted(py_files):
    rel = os.path.relpath(fp, root).replace(os.sep, "/")
    src = open(fp, encoding="utf-8").read()
    try:
        tree = ast.parse(src, filename=rel, feature_version=(3, 9))
    except SyntaxError as e:
        errs.append(f"syntax39:{rel}:{e}")
        continue

    is_pack_or_root = rel == "scripts/yt/cli.py" or rel.startswith("scripts/yt/packs/")
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                mod = alias.name
                top = mod.split(".")[0]
                if top != "yt" and top not in STDLIB_39:
                    errs.append(f"nonstdlib:{rel}:{mod}")
                if not is_pack_or_root and (mod == "yt.packs" or mod.startswith("yt.packs.")):
                    errs.append(f"core-imports-pack:{rel}:{mod}")
        elif isinstance(node, ast.ImportFrom):
            mod = node.module or ""
            top = mod.split(".")[0] if mod else ""
            if node.level == 0 and top != "yt" and top not in STDLIB_39:
                errs.append(f"nonstdlib:{rel}:{mod}")
            if not is_pack_or_root and (
                mod == "yt.packs"
                or mod.startswith("yt.packs.")
                or (mod == "yt" and any(a.name == "packs" for a in node.names))
                or (node.level > 0 and (
                    mod == "packs"
                    or mod.startswith("packs.")
                    or (mod == "" and any(a.name == "packs" for a in node.names))
                ))
            ):
                errs.append(f"core-imports-pack:{rel}:{'.' * node.level}{mod}")

print("errs=" + (",".join(errs) if errs else "none"))
PY
)"
if [ "$arch_out" = "errs=none" ]; then
  echo "ok   Python 3.9 AST・stdlib 限定・core→packs 非依存境界を満たす"
else
  echo "FAIL Python 構造境界検査: $arch_out"
  FAILED=1
fi

find "$ROOT/scripts/yt" -name '__pycache__' -exec rm -rf {} + 2>/dev/null || true
if python3 "$ROOT/scripts/yt.py" --help >/dev/null 2>&1; then
  echo "ok   scripts/yt.py --help が終了コード 0 で動作する"
else
  echo "FAIL scripts/yt.py --help が失敗した"
  FAILED=1
fi

help_errs=""
for pair in \
  "board:pending" "check:missing" "approval:grant" "watch-pr:owner/repo" "github:inspect-pr" \
  "retro collect:--replies-only" "retro reversals:--replies" "retro metrics:--day" \
  "retro sync-decisions:--board" "retro summary:--state-dir" "retro insights:--state-dir" \
  "retro audit:--skills" "retro nudge:--record" "retro watch:add" \
  "setup check:--prereq-only" "setup migrate:--apply" \
  "hook session-start:usage: yt hook session-start" \
  "hook board-guard:usage: yt hook board-guard" \
  "hook path-guard:usage: yt hook path-guard" \
  "hook stop-gate:usage: yt hook stop-gate" \
  "hook stop-gate-post:usage: yt hook stop-gate-post" \
  "hook stop-gate-failure:usage: yt hook stop-gate-failure" \
  "hook stop-check:usage: yt hook stop-check"; do
  cmd="${pair%%:*}"
  needle="${pair#*:}"
  # shellcheck disable=SC2086
  if ! out="$(python3 -B "$ROOT/scripts/yt.py" $cmd --help </dev/null 2>&1)"; then
    help_errs="${help_errs} ${cmd}(rc!=0)"
  elif ! grep -qF -- "$needle" <<<"$out"; then
    help_errs="${help_errs} ${cmd}(missing ${needle})"
  fi
done
if [ -z "$help_errs" ]; then
  echo "ok   Issue#143: 全サブコマンド（2 階層・hook 含む）の --help が exit 0 で固有の usage を返す"
else
  echo "FAIL Issue#143: サブコマンド --help 不整合:$help_errs"
  FAILED=1
fi

fence_ssot_out="$(python3 -B - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
sys.path.insert(0, os.path.join(root, "scripts"))
errs = []
for dp, _, fns in os.walk(os.path.join(root, "scripts", "yt")):
    for fn in sorted(fns):
        if not fn.endswith(".py") or fn == "markdown_util.py":
            continue
        fp = os.path.join(dp, fn)
        rel = os.path.relpath(fp, root)
        txt = open(fp, encoding="utf-8").read()
        if re.search(r"\bFENCE_RE\b", txt):
            errs.append(f"dup-fence-re:{rel}")
        if re.search(r"\bfence\s*=\s*not\s+fence\b", txt):
            errs.append(f"dup-fence-toggle:{rel}")

from yt.pr_checklist import extract_unchecked_items

bt = chr(96)
bt3 = bt * 3
bt4 = bt * 4
if extract_unchecked_items(f"{bt3}inline{bt3} text\n- [ ] keep me\n") != ["keep me"]:
    errs.append("inline-backticks-broke-fence")
if extract_unchecked_items(f"{bt4}md\n{bt3}\n- [ ] inside\n{bt4}\n- [ ] outside\n") != ["outside"]:
    errs.append("nested-fence-broke")
if extract_unchecked_items(f"<!--\n{bt3}\n-->\n- [ ] after comment\n") != ["after comment"]:
    errs.append("comment-fence-broke")
if extract_unchecked_items(f"{bt3}html\n<!--\n{bt3}\n- [ ] after fence\n") != ["after fence"]:
    errs.append("fence-comment-broke")
if extract_unchecked_items(f"See {bt}<!--{bt} note\n- [ ] keep after inline code\n") != ["keep after inline code"]:
    errs.append("inline-code-comment-broke")
if extract_unchecked_items(f"<!-- unclosed\n- [ ] keep after unclosed\n{bt3}\n- [ ] skip in fence\n{bt3}\n") != ["keep after unclosed"]:
    errs.append("unclosed-comment-broke")
if extract_unchecked_items(f"<!--\nhint\n--> {bt3}\n- [ ] after comment close fence\n") != ["after comment close fence"]:
    errs.append("comment-close-fence-broke")
if extract_unchecked_items("- [ ] <!--\nhint\n--> task\n") != ["task"]:
    errs.append("multiline-comment-split-broke")
if extract_unchecked_items("- [ ] ~~task <!--\nnote\n-->~~\n") != []:
    errs.append("multiline-comment-struck-broke")
if extract_unchecked_items("> <!--\nnote\n--> - [ ] quoted\n") != []:
    errs.append("multiline-comment-quote-broke")
if extract_unchecked_items("<!-- note --> - [ ] task <!-- unclosed\n") != ["task <!-- unclosed"]:
    errs.append("closed-then-unclosed-comment-broke")

print("errs=" + (",".join(errs) if errs else "none"))
PY
)"
if [ "$fence_ssot_out" = "errs=none" ]; then
  echo "ok   Issue#144: CommonMark コードフェンス判定が markdown_util に単一化され全エッジケースを満たす"
else
  echo "FAIL Issue#144: CommonMark フェンス SSOT 検査: $fence_ssot_out"
  FAILED=1
fi

if python3 -B - "$ROOT" <<'PY'
import importlib, os, sys
scripts_dir = os.path.join(sys.argv[1], "scripts")
yt_dir = os.path.join(scripts_dir, "yt")
sys.path.insert(0, scripts_dir)
mods = []
for r, _, files in os.walk(yt_dir):
    for fn in sorted(files):
        if not fn.endswith(".py"):
            continue
        rel = os.path.relpath(os.path.join(r, fn), scripts_dir)[:-3]
        parts = rel.split(os.sep)
        if parts[-1] == "__init__":
            parts = parts[:-1]
        mods.append(".".join(parts))
for m in sorted(set(mods)):
    importlib.import_module(m)
PY
then
  echo "ok   scripts/yt 配下の全モジュールを import できる"
else
  echo "FAIL scripts/yt 配下の import に失敗した"
  FAILED=1
fi

if [ -z "$(find "$ROOT/scripts/yt" -name '__pycache__' 2>/dev/null)" ]; then
  echo "ok   -B なしの実行でも scripts/yt 配下に __pycache__ を作らない"
else
  echo "FAIL scripts/yt 配下に __pycache__ が生成された"
  FAILED=1
fi

if [ -f "$ROOT/CLAUDE.md" ]; then
  echo "ok   CLAUDE.md（開発境界原則）がリポジトリ直下に存在する"
else
  echo "FAIL CLAUDE.md がリポジトリ直下に存在しない"
  FAILED=1
fi

stop_gate_lines="$(wc -l < "$ROOT/scripts/yt/stop_gate.py" | tr -d '[:space:]')"
if [ "$stop_gate_lines" -le 700 ]; then
  echo "ok   scripts/yt/stop_gate.py が 700 行以下（現在 ${stop_gate_lines} 行：外部 CLI パーサ肥大化ガード）"
else
  echo "FAIL scripts/yt/stop_gate.py が 700 行を超過している（現在 ${stop_gate_lines} 行）。外部 CLI/MCP 固有パーサを足さず ask/passthrough＋対象リポ CI へ逃がしてください"
  FAILED=1
fi

exit "$FAILED"
