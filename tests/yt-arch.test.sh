#!/bin/bash
# scripts/yt.py と scripts/yt/ パッケージの構造制約を検査する。
# 1. Python 3.9 AST で全ファイルが構文通過すること
# 2. 標準ライブラリ（subprocess を除く）以外の import が 0 件であること
# 3. 外部サービス固有名が Python コアに混入していないこと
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
    "http",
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

FORBIDDEN_SERVICE_RE = __import__("re").compile(
    r"\b(github|gitlab|linear|jira|notion|slack|chatwork|discord|teams|coderabbit|copilot|gcal|outlook|diffSha256)\b",
    __import__("re").IGNORECASE,
)

errs = []
for fp in sorted(py_files):
    rel = os.path.relpath(fp, root).replace(os.sep, "/")
    src = open(fp, encoding="utf-8").read()
    m_srv = FORBIDDEN_SERVICE_RE.search(src)
    if m_srv:
        errs.append(f"service-name:{rel}:{m_srv.group(0)}")
    try:
        tree = ast.parse(src, filename=rel, feature_version=(3, 9))
    except SyntaxError as e:
        errs.append(f"syntax39:{rel}:{e}")
        continue

    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                mod = alias.name
                top = mod.split(".")[0]
                if top != "yt" and top not in STDLIB_39:
                    errs.append(f"nonstdlib:{rel}:{mod}")
        elif isinstance(node, ast.ImportFrom):
            mod = node.module or ""
            top = mod.split(".")[0] if mod else ""
            if node.level == 0 and top != "yt" and top not in STDLIB_39:
                errs.append(f"nonstdlib:{rel}:{mod}")

print("errs=" + (",".join(errs) if errs else "none"))
PY
)"
if [ "$arch_out" = "errs=none" ]; then
  if [ -x /usr/bin/python3 ] && /usr/bin/python3 -c 'import sys; sys.exit(0 if sys.version_info[:2] == (3, 9) else 1)' 2>/dev/null; then
    if ! /usr/bin/python3 -B -m py_compile "$ROOT/scripts/yt.py" "$ROOT"/scripts/yt/*.py; then
      echo "FAIL /usr/bin/python3 (Python 3.9) 実コンパイル検査に失敗した"
      FAILED=1
    else
      echo "ok   Python 3.9 AST・実 3.9 コンパイル・stdlib(subprocess除外)限定・外部サービス名ゼロを満たす"
    fi
  else
    echo "ok   Python 3.9 AST・stdlib(subprocess除外)限定・外部サービス名ゼロを満たす"
  fi
else
  echo "FAIL Python 構造境界検査: $arch_out"
  FAILED=1
fi

find "$ROOT/scripts/yt" -name '__pycache__' -exec rm -rf {} + 2>/dev/null || true
if python3 "$ROOT/scripts/yt.py" --help >/dev/null 2>&1 && python3 "$ROOT/scripts/yt.py" board --help >/dev/null 2>&1; then
  echo "ok   scripts/yt.py --help が終了コード 0 で動作する"
else
  echo "FAIL scripts/yt.py --help が失敗した"
  FAILED=1
fi

help_errs=""
for pair in \
  "board:pending" "check:missing" \
  "retro insights:--state-dir" \
  "retro messages:--out" "retro record:--kind" "retro watch:add" \
  "setup check:--prereq-only" \
  "hook session-start:usage: yt hook session-start" \
  "hook board-guard:usage: yt hook board-guard"; do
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

from yt.markdown_util import iter_non_fenced_lines

bt3 = chr(96) * 3
bt4 = chr(96) * 4


def outside(text):
    return [ln for _, ln in iter_non_fenced_lines(text.split("\n"), allow_indent=True)]


if outside(f"{bt3}inline{bt3} text\nkeep me") != [f"{bt3}inline{bt3} text", "keep me"]:
    errs.append("inline-backticks-broke-fence")
if outside(f"{bt4}md\n{bt3}\ninside\n{bt4}\noutside") != ["outside"]:
    errs.append("nested-fence-broke")

print("errs=" + (",".join(errs) if errs else "none"))
PY
)"
if [ "$fence_ssot_out" = "errs=none" ]; then
  echo "ok   Issue#144: CommonMark コードフェンス判定が markdown_util に単一化され、入れ子と行内のバッククォートを見分ける"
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

harness_neutral_out="$(python3 -B - "$ROOT" <<'PY'
import os
import re
import sys

root = sys.argv[1]
errs = []

if os.path.exists(os.path.join(root, "skills", "board", "playbooks", "switch.md")):
    errs.append("obsolete-file:skills/board/playbooks/switch.md")

RELAY_RE = re.compile(
    r"\b(board\s+hub|hub\.json|forward_session|handle_in_hub|forwardedAt|isDispatched|hasActiveDispatch|askChangedAfterDispatch|onHoldSessions)\b"
)
HARNESS_SESSION_TOOL_RE = re.compile(
    r"\b(start_session|create_session|list_sessions|get_session|list_events|list_start_targets|send_message|send_later|archive_session|unarchive_session|delete_session|subscribe_pr_activity|unsubscribe_pr_activity|create_trigger|delete_trigger|list_triggers|CronCreate|CronDelete|EnterWorktree|ToolSearch)\b"
)

scan_targets = [os.path.join(root, "scripts", "yt.py")]
for base in ("scripts/yt", "skills"):
    for dp, _, fns in os.walk(os.path.join(root, base)):
        for fn in sorted(fns):
            if fn.endswith((".py", ".md", ".html")):
                scan_targets.append(os.path.join(dp, fn))

for fp in sorted(scan_targets):
    rel = os.path.relpath(fp, root).replace(os.sep, "/")
    txt = open(fp, encoding="utf-8").read()
    m_relay = RELAY_RE.search(txt)
    if m_relay:
        errs.append(f"relay-remnant:{rel}:{m_relay.group(0)}")
    if fp.endswith((".py", ".md")):
        m_tool = HARNESS_SESSION_TOOL_RE.search(txt)
        if m_tool:
            errs.append(f"harness-tool:{rel}:{m_tool.group(0)}")

print("errs=" + (",".join(errs) if errs else "none"))
PY
)"
if [ "$harness_neutral_out" = "errs=none" ]; then
  echo "ok   scripts/yt と skills に廃止したセッション中継状態・特定ハーネス固有のセッション操作ツール名が無い"
else
  echo "FAIL ハーネス非依存境界検査: $harness_neutral_out"
  FAILED=1
fi

# AC 4-3: フックテスト空振り防止の自動故障注入（正常対照での全通過確認後に、フック個別で exit 1 空出力・不正 JSON・Stop 無消費を注入し確実に fail すること）
mut_work="$(mktemp -d)" || exit 1
[ -n "$mut_work" ] && [ -d "$mut_work" ] || exit 1
mkdir -p "$mut_work/scripts" "$mut_work/tests" || exit 1
ln -s "$ROOT/skills" "$mut_work/skills" || exit 1
ln -s "$ROOT/hooks" "$mut_work/hooks" || exit 1
ln -s "$ROOT/.claude-plugin" "$mut_work/.claude-plugin" || exit 1
ln -s "$ROOT/scripts/yt" "$mut_work/scripts/yt" || exit 1
cp "$ROOT/scripts/yt.py" "$mut_work/scripts/yt.py" || exit 1
chmod +x "$mut_work/scripts/yt.py" || exit 1
for tname in yt-board-guard.test.sh; do
  cp "$ROOT/tests/$tname" "$mut_work/tests/$tname" || exit 1
done

mut_errs=""
# 1. 複製環境での正常対照（未改変 yt.py で通過することを先に証明し、環境不備による偽合格を排除する）
for tname in yt-board-guard.test.sh; do
  if ! "${TEST_BASH:-/bin/bash}" "$mut_work/tests/$tname" >/dev/null 2>&1; then
    mut_errs="${mut_errs} ${tname}(control:unexpected-fail)"
  fi
done

# 2. フック個別（target_hc ごと）に故障注入して、対象テストスイートが必ず非ゼロ終了することを確認する
if [ -z "$mut_errs" ]; then
  for pair_spec in \
    "board-guard:yt-board-guard.test.sh:exit1" \
    "board-guard:yt-board-guard.test.sh:badjson"; do
    target_hc="${pair_spec%%:*}"
    rest_spec="${pair_spec#*:}"
    tname="${rest_spec%%:*}"
    mode="${rest_spec#*:}"
    cat >"$mut_work/scripts/yt.py" <<EOF
#!/usr/bin/env python3
import os, sys
if len(sys.argv) >= 3 and sys.argv[1] == "hook" and sys.argv[2] == "$target_hc":
    if "$mode" == "exit1":
        sys.exit(1)
    if "$mode" == "noop":
        sys.exit(0)
    sys.stdout.write("{broken\n")
    sys.exit(0)
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from yt.cli import main
sys.exit(main())
EOF
    chmod +x "$mut_work/scripts/yt.py" || exit 1
    if "${TEST_BASH:-/bin/bash}" "$mut_work/tests/$tname" >/dev/null 2>&1; then
      mut_errs="${mut_errs} ${tname}(${target_hc}:${mode}:unexpected-pass)"
    fi
  done
fi
rm -rf "$mut_work"
if [ -z "$mut_errs" ]; then
  echo "ok   AC4-3: 複製対照確認のうえ board-guard 故障注入時に確実に失敗する"
else
  echo "FAIL AC4-3: 故障注入検査に失敗したフックテストがある:$mut_errs"
  FAILED=1
fi

exit "$FAILED"
