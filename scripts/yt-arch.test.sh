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
    "argparse",
    "ast",
    "collections",
    "datetime",
    "glob",
    "hashlib",
    "json",
    "math",
    "os",
    "pathlib",
    "re",
    "shlex",
    "shutil",
    "subprocess",
    "sys",
    "tempfile",
    "time",
    "typing",
    "urllib",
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

    is_pack_or_root = rel in ("scripts/yt.py", "scripts/yt/cli.py", "scripts/yt/__main__.py") or rel.startswith("scripts/yt/packs/")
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

if [ -z "$(find "$ROOT/scripts/yt" -name '__pycache__' 2>/dev/null)" ]; then
  echo "ok   -B なしの実行でも scripts/yt 配下に __pycache__ を作らない"
else
  echo "FAIL scripts/yt 配下に __pycache__ が生成された"
  FAILED=1
fi

exit "$FAILED"
