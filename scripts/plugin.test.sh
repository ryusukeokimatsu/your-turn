#!/bin/bash
#
# Claude Code Plugin 構成・session-start.sh・スキル整合性のテスト。
#   bash scripts/plugin.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
FAILED=0

check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want: $3"; echo "  got:  $2"; FAILED=1; fi
}

# --- マニフェストとアイコン
PJ="$ROOT/.claude-plugin/plugin.json"
MJ="$ROOT/.claude-plugin/marketplace.json"
HJ="$ROOT/hooks/hooks.json"
ICON="$ROOT/assets/icon.png"

check "plugin.json がある" "$([ -f "$PJ" ] && echo yes || echo no)" yes
check "marketplace.json がある" "$([ -f "$MJ" ] && echo yes || echo no)" yes
check "hooks.json がある" "$([ -f "$HJ" ] && echo yes || echo no)" yes
check "icon.png がある" "$([ -f "$ICON" ] && echo yes || echo no)" yes

if [ -f "$PJ" ] && [ -f "$MJ" ]; then
  check "plugin.json の name が your-turn" "$(jq -r '.name // empty' "$PJ")" "your-turn"
  check "plugin.json に version がある" "$(jq -r 'if (.version // "") != "" then "yes" else "no" end' "$PJ")" "yes"
  check "plugin.json に author.name がある" "$(jq -r 'if (.author.name // "") != "" then "yes" else "no" end' "$PJ")" "yes"
  check "plugin.json の license が MIT" "$(jq -r '.license // empty' "$PJ")" "MIT"
  check "marketplace.json の source が ./" "$(jq -r '.plugins[0].source // empty' "$MJ")" "./"
  check "marketplace.json と plugin.json の version が一致" "$(jq -r '.plugins[0].version // empty' "$MJ")" "$(jq -r '.version // empty' "$PJ")"
  CL="$ROOT/CHANGELOG.md"
  check "CHANGELOG.md がある" "$([ -f "$CL" ] && echo yes || echo no)" yes
  has_ver_heading() {
    awk -v h="## [$2]" '/^(```|~~~)/ { fence = !fence; next } !fence && ($0 == h || index($0, h " ") == 1) { found=1 } END { exit !found }' "$1" 2>/dev/null
  }
  check "CHANGELOG.md に plugin.json と同じバージョンの見出しがある" \
    "$([ -f "$CL" ] && has_ver_heading "$CL" "$(jq -r '.version // empty' "$PJ")" && echo yes || echo no)" yes
  printf '## [2.3.00build.1] - 2026-12-05\n```markdown\n## [2.3.0+build.1] - 2026-12-05\n```\n' >"$WORK/cl-bad.md"
  printf '## [2.3.0+build.1] - 2026-12-05\n' >"$WORK/cl-good.md"
  check "CHANGELOG 見出し検査が SemVer の + メタ文字を誤解釈しない" \
    "$(has_ver_heading "$WORK/cl-bad.md" "2.3.0+build.1" && echo bad || echo ok)-$(has_ver_heading "$WORK/cl-good.md" "2.3.0+build.1" && echo ok || echo bad)" "ok-ok"
fi

if [ -f "$ICON" ]; then
  icon_ok="$(python3 - "$ICON" <<'PY'
import struct, sys
with open(sys.argv[1], "rb") as f:
    sig = f.read(8)
    length, chunk = struct.unpack(">I4s", f.read(8))
    w, h = struct.unpack(">II", f.read(8))
if sig == b"\x89PNG\r\n\x1a\n" and chunk == b"IHDR" and w == h and 512 <= w <= 2048:
    print("yes")
else:
    print(f"no ({w}x{h})")
PY
)"
  check "icon.png が 512〜2048px の正方形 PNG" "$icon_ok" "yes"
fi

# --- hooks.json の参照先スクリプトがすべて実在するか
if [ -f "$HJ" ]; then
  missing_scripts="$(jq -r '.. | objects | .command? // empty' "$HJ" |
    sed -n 's#.*\${CLAUDE_PLUGIN_ROOT}/\([^"]*\)".*#\1#p' |
    while IFS= read -r rel; do [ -f "$ROOT/$rel" ] || echo "$rel"; done)"
  check "hooks.json が指すスクリプトがすべて実在する" "${missing_scripts:-none}" "none"
  check "SessionStart が startup|resume|clear|compact を受ける" \
    "$(jq -r '.hooks.SessionStart[0].matcher // empty' "$HJ")" "startup|resume|clear|compact"
fi

# --- session-start.sh の振る舞い
SS="$ROOT/hooks/session-start.sh"
check "session-start.sh がある" "$([ -f "$SS" ] && echo yes || echo no)" yes
if [ -f "$SS" ]; then
  out_empty="$(YOUR_TURN_CONFIG_DIR="$WORK/no-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "未キッティング（profile.md 無し）では何も出力しない" "${out_empty:-empty}" "empty"

  mkdir -p "$WORK/cfg"
  printf '{"boardUrl":""}\n' >"$WORK/cfg/config.json"
  printf '# profile\n- 課題の置き場: GitHub Issues\n' >"$WORK/cfg/profile.md"
  out_set="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "profile.md があれば SessionStart の additionalContext を返す" \
    "$(jq -r '.hookSpecificOutput.hookEventName // empty' <<<"$out_set" 2>/dev/null)" "SessionStart"
  check "注入文に profile.md のパスが含まれる" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c "$WORK/cfg/profile.md")" "1"
  check "注入文に stop-rules.md のパスが含まれる" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c 'skills/flow-board/references/stop-rules.md')" "1"
  check "口調未指定の profile.md では口調を注入しない" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c '^会話の口調:')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c 'ギャルの口調')" "0-0"

  for std_val in "標準" "標準（そのまま・既定）" "standard" "既定" "既定（なし）" "default" "default (none)" "なし（CLAUDE.md に従う）" "none"; do
    printf '# profile\n- 会話の口調: %s\n' "$std_val" >"$WORK/cfg/profile.md"
    out_std="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
    check "口調が「${std_val}」のときは SessionStart を維持しつつ口調を注入しない" \
      "$(jq -r '.hookSpecificOutput.hookEventName // empty' <<<"$out_std" 2>/dev/null)-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_std" 2>/dev/null | grep -c '^会話の口調:')" "SessionStart-0"
  done

  for gal_val in "ギャル口調" "ギャル" "gal tone" "既定（ギャル口調）" "default (gal tone)"; do
    printf '# profile\n- 会話の口調: %s\n' "$gal_val" >"$WORK/cfg/profile.md"
    out_gal="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
    check "口調が「${gal_val}」のときはギャル口調が注入される" \
      "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_gal" 2>/dev/null | grep -c 'ギャルの口調')" "1"
  done

  for ext_val in "ギャル口調（ただし絵文字は控えめ）" "既定（絵文字は控えめ）" "gal tone (keep emojis minimal)" "default (keep emojis minimal)"; do
    printf '# profile\n- 会話の口調: %s\n' "$ext_val" >"$WORK/cfg/profile.md"
    out_ext="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
    check "口調の追加条件指定「${ext_val}」ではギャル口調と追加条件の両方が注入される" \
      "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_ext" 2>/dev/null | grep -c 'ギャルの口調')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_ext" 2>/dev/null | grep -E -c '絵文字は控えめ|keep emojis minimal')" "1-1"
  done

  for custom_val in "丁寧・簡潔" "標準（丁寧・簡潔）"; do
    printf '# profile\n- 会話の口調: %s\n' "$custom_val" >"$WORK/cfg/profile.md"
    out_rep="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
    check "カスタム口調「${custom_val}」ではギャル口調を含まず指定口調が注入される" \
      "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_rep" 2>/dev/null | grep -c 'ギャルの口調')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_rep" 2>/dev/null | grep -F -c "$custom_val")" "0-1"
  done

  printf '# profile\n- 会話の口調: ギャル口調を使わず丁寧語にする\n' >"$WORK/cfg/profile.md"
  out_neg="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "ギャル口調の否定指定ではギャル口調展開を行わない" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_neg" 2>/dev/null | grep -c '技術が好きなギャル')" "0"

  printf '# profile\n- Conversation tone: Gallant butler\n' >"$WORK/cfg/profile.md"
  out_word="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<'{"session_id":"s1"}')"
  check "英単語先頭の gal（Gallant 等）をギャル口調と誤判定しない" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_word" 2>/dev/null | grep -c '技術が好きなギャル')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_word" 2>/dev/null | grep -c 'Gallant butler')" "0-1"

  # --- チーム初期値（.your-turn/）の検出と下限保証の注入
  mkdir -p "$WORK/plain-proj/.git"
  printf '# profile\n- 会話の口調: 標準\n' >"$WORK/cfg/profile.md"
  out_no_team="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<"{\"session_id\":\"s1\",\"cwd\":\"$WORK/plain-proj\"}")"
  check ".your-turn/ の無いリポジトリではチーム初期値行を注入せず、同梱 4 条件の下限維持は明示する" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_no_team" 2>/dev/null | grep -c '\.your-turn/')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_no_team" 2>/dev/null | grep -c '同梱の 4 条件を下限とし、profile\.md の委任の強さ・優先規則は追加の制約として重ね、緩めない')" "0-1"

  mkdir -p "$WORK/team-proj/.git" "$WORK/team-proj/.your-turn/principles" "$WORK/team-proj/pkg/sub" "$WORK/outside-secret"
  printf '# team stop rules\n' >"$WORK/team-proj/.your-turn/stop-rules.md"
  printf '# team principle\n' >"$WORK/team-proj/.your-turn/principles/auth.md"
  printf '# ja principle\n' >"$WORK/team-proj/.your-turn/principles/認証境界.md"
  printf '# outside leak\n' >"$WORK/outside-secret/leak.md"
  ln -s "$WORK/outside-secret/leak.md" "$WORK/team-proj/.your-turn/principles/leak.md"
  out_team="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<"{\"session_id\":\"s1\",\"cwd\":\"$WORK/team-proj/pkg/sub\"}")"
  check "サブディレクトリの cwd からでも .your-turn/stop-rules.md と正当な原則ファイル名（日本語名含む）だけを注入し外部 symlink は除外する" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_team" 2>/dev/null | grep -c "$WORK/team-proj/.your-turn/stop-rules.md")-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_team" 2>/dev/null | grep -c '同梱の 4 条件もチームの止まる条件も、個人の profile\.md で緩めない')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_team" 2>/dev/null | grep -c 'auth\.md, 認証境界\.md')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_team" 2>/dev/null | grep -c 'leak\.md')" "1-1-1-0"

  # リポジトリ外を指す symlink は注入しないこと
  mkdir -p "$WORK/ext-escape/.git" "$WORK/ext-escape/.your-turn"
  printf '# outside\n' >"$WORK/outside-secret/stop-rules.md"
  ln -s "$WORK/outside-secret/stop-rules.md" "$WORK/ext-escape/.your-turn/stop-rules.md"
  out_esc="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<"{\"session_id\":\"s1\",\"cwd\":\"$WORK/ext-escape\"}")"
  check "リポジトリ外を指す .your-turn/stop-rules.md の symlink は注入しない" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_esc" 2>/dev/null | grep -c 'チームの止まる条件')" "0"

  # git worktree 形式（.git がディレクトリではなくファイル）でも検出できること
  mkdir -p "$WORK/wt-proj/.your-turn"
  printf 'gitdir: /tmp/fake-gitdir\n' >"$WORK/wt-proj/.git"
  printf '# wt stop rules\n' >"$WORK/wt-proj/.your-turn/stop-rules.md"
  out_wt="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" "${TEST_BASH:-bash}" "$SS" <<<"{\"session_id\":\"s1\",\"cwd\":\"$WORK/wt-proj\"}")"
  check "git worktree（.git がファイル）でも .your-turn/stop-rules.md を検出する" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_wt" 2>/dev/null | grep -c "$WORK/wt-proj/.your-turn/stop-rules.md")" "1"
fi

# --- CI と仕様文の整合検査
WF="$ROOT/.github/workflows/test.yml"
check "test.yml に macos-latest ジョブがある" \
  "$(grep -c 'runs-on: macos-latest' "$WF" 2>/dev/null)" "1"
SETUP_MD="$ROOT/skills/setup/SKILL.md"
check "setup に既定値一覧・migrate-defaults.py・自己点検 self-check.sh・手順 5 の任意口調選択・v2.5.0/2.5.1 一度きり確認がある" \
  "$(grep -c '今決めなくてよい' "$SETUP_MD" 2>/dev/null | awk '{print ($1>=3)?"yes":"no"}')-$(grep -c 'scripts/migrate-defaults\.py' "$SETUP_MD" 2>/dev/null | awk '{print ($1>=1)?"yes":"no"}')-$(grep -c 'your-turn-defaults: 2' "$SETUP_MD" 2>/dev/null | awk '{print ($1>=1)?"yes":"no"}')-$(grep -c 'scripts/self-check\.sh' "$SETUP_MD" 2>/dev/null | awk '{print ($1>=1)?"yes":"no"}')-$(grep -c '^5\. \*\*最後に会話の口調を任意の 1 問として案内する' "$SETUP_MD" 2>/dev/null)-$(grep -c '新規作成時および（手順 2 で口調を変更しなかった）更新時の最後に' "$SETUP_MD" 2>/dev/null)-$(grep -c '口調行が未記載・空' "$SETUP_MD" 2>/dev/null)-$(grep -c '2 回目以降の `setup` では再確認しない' "$SETUP_MD" 2>/dev/null)" "yes-yes-yes-yes-1-1-1-1"
RETRO="$ROOT/skills/flow-retro/SKILL.md"
check "flow-retro の撤回判定ウィンドウが既定 7 日・日英設定変更可・期間未満除外・採用推奨限定になっている" \
  "$(grep -c '既定は \*\*7 日\*\*' "$RETRO" 2>/dev/null)-$(grep -c '撤回判定ウィンドウ:' "$RETRO" 2>/dev/null)-$(grep -c 'Reversal window:' "$RETRO" 2>/dev/null)-$(grep -c '判定ウィンドウの日数がたっていない返事は、分母に入れず' "$RETRO" 2>/dev/null)-$(grep -c '採用された推奨への撤回チェックにのみ適用し、仕組み・方針の変更' "$RETRO" 2>/dev/null)-$(grep -E -c '(^|[^0-9])30[[:space:]]*日' "$RETRO" 2>/dev/null)" "1-1-1-1-1-0"
missing_doc_refs="$(python3 - "$ROOT" <<'PY'
import os, re, sys, unicodedata

root = sys.argv[1]

def gh_slug(heading):
    h = re.sub(r"`([^`]*)`", r"\1", heading.strip()).lower()
    out = []
    for ch in h:
        if ch in (" ", "\t", "-"):
            out.append("-")
        elif ch == "_":
            out.append("_")
        elif unicodedata.category(ch)[0] in ("L", "N"):
            out.append(ch)
    return "".join(out)

anchors_cache = {}
def anchors_in(md_path):
    md_path = os.path.normpath(md_path)
    if md_path in anchors_cache:
        return anchors_cache[md_path]
    res = set()
    with open(md_path, encoding="utf-8") as f:
        text = f.read()
    fence = False
    counts = {}
    for line in text.splitlines():
        if re.match(r"^(```|~~~)", line):
            fence = not fence
            continue
        if fence:
            continue
        for aid in re.findall(r'<a\s+[^>]*id="([^"]+)"', line):
            res.add(aid)
        m = re.match(r"^#{1,6}\s+(.*)$", line)
        if m:
            slug = gh_slug(m.group(1))
            n = counts.get(slug, 0)
            counts[slug] = n + 1
            res.add(slug if n == 0 else f"{slug}-{n}")
    anchors_cache[md_path] = res
    return res

doc_files = [
    "README.md",
    "README.en.md",
    "CONTRIBUTING.md",
    "docs/daily-guide.md",
    "docs/daily-guide.en.md",
    "docs/configuration.md",
    "docs/configuration.en.md",
    "docs/troubleshooting.md",
    "docs/troubleshooting.en.md",
    "docs/team-rollout.md",
    "docs/team-rollout.en.md",
    "docs/uninstall.md",
    "docs/uninstall.en.md",
    "docs/faq.md",
    "docs/faq.en.md",
    "docs/internals.md",
    "docs/internals.en.md",
    "docs/output-formats.md",
    "docs/output-formats.en.md",
    "docs/lifecycle.md",
    "docs/lifecycle.en.md",
    "docs/skills.md",
    "docs/skills.en.md",
]
missing = []
for fn in doc_files:
    p = os.path.join(root, fn)
    if not os.path.isfile(p):
        missing.append(f"{fn}:missing-doc")
        continue
    base_dir = os.path.dirname(p)
    with open(p, encoding="utf-8") as f:
        s = f.read()
    raw_refs = re.findall(r'(?:src|srcset|href)="([^"?]+)"', s) + re.findall(r'\]\(([^)?\s]+)\)', s)
    for raw in sorted(set(raw_refs)):
        if raw.startswith(("http://", "https://", "mailto:")) or raw in ("path", "./path", "/path"):
            continue
        file_part, sep, frag = raw.partition("#")
        target = os.path.normpath(os.path.join(base_dir, file_part)) if file_part else p
        if not os.path.exists(target):
            missing.append(f"{fn}:{raw}(missing-file)")
            continue
        if sep and target.endswith(".md"):
            if frag not in anchors_in(target):
                missing.append(f"{fn}:{raw}(missing-anchor)")
print(",".join(missing) if missing else "none")
PY
)"
check "README・CONTRIBUTING・docs 全文書のローカルファイル参照と #アンカーがすべて実在する" "$missing_doc_refs" "none"

arch_ptrs="$(python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
bad = []
for fn in ("docs/internals.md", "docs/internals.en.md"):
    p = os.path.join(root, fn)
    with open(p, encoding="utf-8") as f:
        s = f.read()
    for tok in sorted(set(re.findall(r"\x60((?:hooks|skills|scripts)/[^\x60]+)\x60", s))):
        if not os.path.exists(os.path.join(root, tok)):
            bad.append(f"{fn}:{tok}")
print(",".join(bad) if bad else "ok")
PY
)"
check "docs/internals.md / docs/internals.en.md の強制手段ポインタがすべて実在する" "$arch_ptrs" "ok"

failopen_claim="$(python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
bad = []
for fn, pat in (
    ("docs/internals.md", r"fail-open\s*とし[、,]\s*\x60?self-check"),
    ("docs/internals.en.md", r"fail\s*open\s+and\s+are\s+caught\s+by\s+\x60?self-check"),
    ("docs/troubleshooting.md", r"fail-open\s*とし[、,]\s*\x60?self-check"),
    ("docs/troubleshooting.en.md", r"fail\s*open\s+and\s+are\s+caught\s+by\s+\x60?self-check"),
):
    txt = open(os.path.join(root, fn), encoding="utf-8").read()
    if re.search(pat, txt, re.I):
        bad.append(fn)
print(",".join(bad) if bad else "ok")
PY
)"
check "self-check.sh が実行時 fail-open を検知するという事実と異なる記述がない" "$failopen_claim" "ok"

daily_jargon="$(python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
bad = []
for fn in ("docs/daily-guide.md", "docs/daily-guide.en.md"):
    with open(os.path.join(root, fn), encoding="utf-8") as f:
        txt = f.read()
    for pat in (r"\bArtifact\b", r"\bMCP\b", r"\bJSON\b", r"\bworktree\b", r"\bCLI\b", r"\bPreToolUse\b", r"ボード", r"\b[Bb]oard\b"):
        if re.search(pat, txt):
            bad.append(f"{fn}:{pat}")
print(",".join(bad) if bad else "ok")
PY
)"
check "非エンジニア向け 1 枚案内（日・英）に内部用語・専門用語が含まれない" "$daily_jargon" "ok"

svg_check="$(python3 - "$ROOT" <<'PY'
import os, sys, unicodedata, xml.etree.ElementTree as ET

root_dir = sys.argv[1]
problems = []
svg_names = (
    "lifecycle-ja-light.svg", "lifecycle-ja-dark.svg", "lifecycle-en-light.svg", "lifecycle-en-dark.svg",
)
for fn in svg_names:
    p = os.path.join(root_dir, "images", fn)
    if not os.path.isfile(p):
        problems.append(f"{fn}:missing")
        continue
    try:
        tree = ET.parse(p)
    except Exception as e:
        problems.append(f"{fn}:xml({e})")
        continue
    svg = tree.getroot()
    vb = [float(v) for v in (svg.attrib.get("viewBox", "0 0 0 0").split())]
    vb_w = vb[2] if len(vb) == 4 else 920.0
    rects = []
    for el in svg.iter():
        if el.tag.endswith("rect") and float(el.attrib.get("width", "0")) >= 150:
            rects.append((
                float(el.attrib.get("x", "0")),
                float(el.attrib.get("y", "0")),
                float(el.attrib.get("width", "0")),
                float(el.attrib.get("height", "0")),
            ))
    for el in svg.iter():
        if not el.tag.endswith("text"):
            continue
        txt = "".join(el.itertext()).strip()
        if not txt:
            continue
        fs = float(el.attrib.get("font-size", "12"))
        tx = float(el.attrib.get("x", "0"))
        ty = float(el.attrib.get("y", "0"))
        anchor = el.attrib.get("text-anchor", "start")
        est_w = sum(fs * (1.02 if unicodedata.east_asian_width(c) in ("W", "F") else 0.56) for c in txt)
        box_w = vb_w
        box_x = 0.0
        for rx, ry, rw, rh in rects:
            if rx <= tx <= rx + rw and ry <= ty <= ry + rh and rw < box_w:
                box_x, box_w = rx, rw
        avail = (box_w - 12.0) if anchor == "middle" else ((box_x + box_w) - tx - 6.0)
        if est_w > avail:
            problems.append(f"{fn}:{txt[:18]}({est_w:.0f}>{avail:.0f})")
print(",".join(problems) if problems else "ok")
PY
)"
check "images/lifecycle-*.svg（日・英）が妥当な XML でありテキスト幅が枠内に収まる" "$svg_check" "ok"

assets_and_index_check="$(python3 - "$ROOT" <<'PY'
import glob, os, re, sys

root_dir = sys.argv[1]
errs = []
# ogp.png（GitHub ソーシャルプレビュー原版）と decision-queue.png・acceptance-rate.png・morning.png（2026-12-03 Zenn 記事の raw URL 参照先）を保持する
for req in ("hero.png", "ogp.png", "decision-queue.png", "acceptance-rate.png", "morning.png", "logo-en-dark.svg", "logo-en-light.svg"):
    if not os.path.isfile(os.path.join(root_dir, "images", req)):
        errs.append(f"images/{req}:missing")
for fn in ("README.md", "README.en.md"):
    txt = open(os.path.join(root_dir, fn), encoding="utf-8").read()
    if "images/hero.png" not in txt:
        errs.append(f"{fn}:missing-hero-ref")
for lc_fn, svg_prefix in (("docs/lifecycle.md", "lifecycle-ja-"), ("docs/lifecycle.en.md", "lifecycle-en-")):
    ltxt = open(os.path.join(root_dir, lc_fn), encoding="utf-8").read()
    for variant in ("dark.svg", "light.svg"):
        if f"../images/{svg_prefix}{variant}" not in ltxt:
            errs.append(f"{lc_fn}:missing-{svg_prefix}{variant}")
for gone in (
    "INSTALL.md",
    "INSTALL.en.md",
    "docs/architecture-and-formats.md",
    "demos/render_demos.py",
):
    if os.path.exists(os.path.join(root_dir, gone)):
        errs.append(f"{gone}:present")
for pat in ("demo-*.gif", "loop-*.svg"):
    for g in sorted(glob.glob(os.path.join(root_dir, "images", pat))):
        errs.append(f"images/{os.path.basename(g)}:present")

# images/ および assets/ の全ファイルが現行文書・マニフェスト・スキル・フック（CHANGELOG やテスト自身を除く）のどこかから参照されていること（孤児アセット禁止）
ref_sources = []
for fixed in ("README.md", "README.en.md", "CONTRIBUTING.md", ".claude-plugin/plugin.json", ".claude-plugin/marketplace.json"):
    fp = os.path.join(root_dir, fixed)
    if os.path.isfile(fp):
        ref_sources.append(fp)
for pat in ("docs/*.md", "skills/**/*", "hooks/**/*"):
    for fp in sorted(glob.glob(os.path.join(root_dir, pat), recursive=True)):
        if os.path.isfile(fp) and not fp.endswith(".test.sh"):
            ref_sources.append(fp)
combined_refs = "\n".join(open(fp, encoding="utf-8", errors="ignore").read() for fp in ref_sources)
for asset_dir in ("images", "assets"):
    ad = os.path.join(root_dir, asset_dir)
    if not os.path.isdir(ad):
        continue
    for fp in sorted(glob.glob(os.path.join(ad, "**", "*"), recursive=True)):
        if not os.path.isfile(fp):
            continue
        rel_asset = os.path.relpath(fp, root_dir).replace(os.sep, "/")
        if not re.search(rf"(?:^|[^A-Za-z0-9_-]){re.escape(rel_asset)}(?![A-Za-z0-9_.-])", combined_refs):
            errs.append(f"orphan-asset:{rel_asset}")
print(",".join(errs) if errs else "ok")
PY
)"
check "README・lifecycle 画像参照が揃い孤児アセットや廃止済み文書・合成デモが存在しない" "$assets_and_index_check" "ok"

doc_cap_check="$(python3 - "$ROOT" <<'PY'
import glob, os, re, sys
root_dir = sys.argv[1]
errs = []
doc_caps = {
    "README.md": 41,
    "README.en.md": 41,
    "docs/daily-guide.md": 38,
    "docs/daily-guide.en.md": 38,
    "docs/configuration.md": 110,
    "docs/configuration.en.md": 110,
    "docs/troubleshooting.md": 25,
    "docs/troubleshooting.en.md": 25,
    "docs/team-rollout.md": 35,
    "docs/team-rollout.en.md": 35,
    "docs/uninstall.md": 45,
    "docs/uninstall.en.md": 45,
    "docs/faq.md": 65,
    "docs/faq.en.md": 65,
    "docs/internals.md": 40,
    "docs/internals.en.md": 40,
    "docs/output-formats.md": 100,
    "docs/output-formats.en.md": 100,
    "docs/lifecycle.md": 30,
    "docs/lifecycle.en.md": 30,
    "docs/skills.md": 28,
    "docs/skills.en.md": 28,
}
actual_docs = sorted(os.path.relpath(p, root_dir) for p in glob.glob(os.path.join(root_dir, "docs", "*.md")))
for fn in actual_docs:
    if fn not in doc_caps:
        errs.append(f"{fn}:uncapped")
readme_ja = open(os.path.join(root_dir, "README.md"), encoding="utf-8").read()
readme_en = open(os.path.join(root_dir, "README.en.md"), encoding="utf-8").read()
for fn, max_lines in doc_caps.items():
    p = os.path.join(root_dir, fn)
    if not os.path.isfile(p):
        errs.append(f"{fn}:missing")
        continue
    lines = open(p, encoding="utf-8").read().splitlines()
    if len(lines) > max_lines:
        errs.append(f"{fn}:too-long({len(lines)}>{max_lines})")
    if fn.startswith("docs/"):
        idx_txt = readme_en if fn.endswith(".en.md") else readme_ja
        if f"({fn})" not in idx_txt:
            errs.append(f"{fn}:unindexed-in-readme")
    fence = False
    for ln_no, raw_ln in enumerate(lines, 1):
        if re.match(r"^(\x60{3}|~~~)", raw_ln.strip()):
            fence = not fence
            continue
        if fence:
            continue
        stripped = re.sub(r"\x60[^\x60]*\x60", "", raw_ln)
        stripped = re.sub(r"\]\([^)]*\)", "]", stripped)
        stripped = re.sub(r'media="\([^"]*\)"', "", stripped)
        if re.search(r"[（）()]", stripped):
            errs.append(f"{fn}:L{ln_no}:paren")
print(",".join(errs) if errs else "ok")
PY
)"
check "README と docs/ 全 20 文書が索引掲載・文書単位の行数上限内・括弧補足なしで統一されている" "$doc_cap_check" "ok"

visibility_and_faq_check="$(python3 - "$ROOT" <<'PY'
import os, re, sys
root_dir = sys.argv[1]
errs = []

setup_txt = open(os.path.join(root_dir, "skills", "setup", "SKILL.md"), encoding="utf-8").read()
help_txt = open(os.path.join(root_dir, "skills", "help", "SKILL.md"), encoding="utf-8").read()

# A-1: setup / help の保護レベル可視化（停止ゲート・フック実効状態、Codex・Antigravity 単体フック不在、実行時 fail-open 範囲外）
for name, txt in (("setup", setup_txt), ("help", help_txt)):
    if not ("停止ゲート" in txt and "Codex" in txt and "Antigravity" in txt and "fail-open" in txt and "self-check" in txt):
        errs.append(f"{name}:missing-protection-level-ja")
if not ("stop gate" in help_txt.lower() and "codex" in help_txt.lower() and "antigravity" in help_txt.lower() and "fail-open" in help_txt.lower() and "self-check" in help_txt.lower()):
    errs.append("help:missing-protection-level-en")

# A-2: setup 手順 1 の既存フック一覧・干渉候補（deny・承認系）指摘と既存スキルの散文棚卸し TODO 1 件提案（自動実行なし）
if not ("既存フック" in setup_txt and "deny" in setup_txt and "--prose-audit" in setup_txt and "TODO" in setup_txt and "自動実行" in setup_txt):
    errs.append("setup:missing-hook-or-prose-inventory")

# A-3: snapshot に個人フックが含まれないことの明記
for fn, kw in (
    ("docs/configuration.md", "個人フック"),
    ("docs/uninstall.md", "個人フック"),
):
    txt = open(os.path.join(root_dir, fn), encoding="utf-8").read()
    if kw not in txt:
        errs.append(f"{fn}:missing-hook-exclusion")
for fn in ("docs/configuration.en.md", "docs/uninstall.en.md"):
    txt = open(os.path.join(root_dir, fn), encoding="utf-8").read().lower()
    if "personal hook" not in txt:
        errs.append(f"{fn}:missing-hook-exclusion")

# A-4: FAQ 文書（3 節・14 問、較正の初出定義、共存範囲の正確な記述）と help の .your-turn 非失敗確認
if not ("終了コード" in help_txt and "failed" in help_txt and "non-failing" in help_txt):
    errs.append("help:missing-non-failing-team-check")
for fn in ("docs/faq.md", "docs/faq.en.md"):
    fp = os.path.join(root_dir, fn)
    if not os.path.isfile(fp):
        errs.append(f"{fn}:missing")
        continue
    ftxt = open(fp, encoding="utf-8").read()
    h2s = re.findall(r"^##\s+.+$", ftxt, flags=re.M)
    qs = re.findall(r"^###\s+Q\.\s+.+$", ftxt, flags=re.M)
    if len(h2s) != 3 or len(qs) != 14:
        errs.append(f"{fn}:structure(h2={len(h2s)},q={len(qs)})")
faq_ja = open(os.path.join(root_dir, "docs/faq.md"), encoding="utf-8").read()
faq_en = open(os.path.join(root_dir, "docs/faq.en.md"), encoding="utf-8").read()
if "ぶつかりません。" in faq_ja or not ("壊すことはありません" in faq_ja and "棚卸し" in faq_ja):
    errs.append("docs/faq.md:inaccurate-conflict-answer")
if "較正の資産" in faq_ja or "見直す仕組みである「較正」" not in faq_ja:
    errs.append("docs/faq.md:undefined-calibration")
if "\nNo. Plugin hooks" in faq_en or not ("will not overwrite or break" in faq_en and "inventory" in faq_en):
    errs.append("docs/faq.en.md:inaccurate-conflict-answer")
if "calibration assets" in faq_en.lower() or "calibration — the process that revises" not in faq_en.lower():
    errs.append("docs/faq.en.md:undefined-calibration")

print(",".join(errs) if errs else "ok")
PY
)"
check "保護レベル可視化・setup 棚卸し・snapshot 個人フック除外・FAQ 14 問（日・英）が揃っている" "$visibility_and_faq_check" "ok"

outcomes_contract_check="$(python3 - "$ROOT" <<'PY'
import os, sys
root_dir = sys.argv[1]
errs = []
retro_txt = open(os.path.join(root_dir, "skills", "flow-retro", "SKILL.md"), encoding="utf-8").read()
if not ("scripts/outcomes.py" in retro_txt and "decision-outcomes.json" in retro_txt and "decision-outcomes.md" in retro_txt):
    errs.append("flow-retro:missing-outcomes-step")
for rel in ("skills/flow-retro/scripts/outcomes.py", "skills/flow-retro/scripts/outcomes.test.sh"):
    if not os.path.isfile(os.path.join(root_dir, rel)):
        errs.append(f"{rel}:missing")
for fn in ("docs/output-formats.md", "docs/output-formats.en.md"):
    txt = open(os.path.join(root_dir, fn), encoding="utf-8").read()
    if "decision-outcomes.json" not in txt or "判断の仕事の成果表" not in txt:
        errs.append(f"{fn}:missing-outcomes-doc")
    if "ミス" in txt or "コンテキストスイッチ" in txt or "context-switch" in txt.lower():
        errs.append(f"{fn}:forbidden-term")
print(",".join(errs) if errs else "ok")
PY
)"
check "判断の仕事の成果表（outcomes.py・テスト・flow-retro 手順・出力形式日英）が揃っている" "$outcomes_contract_check" "ok"

# --- 全シェルスクリプトの CDPATH 解除検査（最初の cd より前に unset CDPATH があること）と相対パス実行
missing_cdpath="$(python3 - "$ROOT" <<'PY'
import glob, os, re, sys
root = sys.argv[1]
pats = [os.path.join(root, "hooks", "*.sh"), os.path.join(root, "scripts", "*.sh"), os.path.join(root, "skills", "*", "scripts", "*.sh")]
bad = []
for pat in pats:
    for p in sorted(glob.glob(pat)):
        rel = os.path.relpath(p, root)
        unset_line = None
        first_cd = None
        for idx, raw in enumerate(open(p, encoding="utf-8"), start=1):
            ln = raw.strip()
            if not ln or ln.startswith("#"):
                continue
            if unset_line is None and re.match(r"^unset\s+CDPATH(?:\s|$)", ln):
                unset_line = idx
            if first_cd is None and re.search(r"(?:^|[;&|(\s])cd(?:\s|$)", ln):
                first_cd = idx
        if unset_line is None or (first_cd is not None and unset_line > first_cd):
            bad.append(rel)
print(",".join(bad) if bad else "none")
PY
)"
check "リポジトリ内の全シェルスクリプトで最初の cd より前に unset CDPATH がある" "$missing_cdpath" "none"
mkdir -p "$WORK/sc-cfg" "$WORK/sc-proj/.your-turn" "$WORK/sc-bin"
printf '#!/bin/sh\nexit 0\n' >"$WORK/sc-bin/gh"
chmod +x "$WORK/sc-bin/gh"
printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"}\n' >"$WORK/sc-cfg/config.json"
printf '# profile\n- 課題の置き場: GitHub Issues\n' >"$WORK/sc-cfg/profile.md"
git -C "$WORK/sc-proj" init -q --template=""
printf '# team stop rules\n' >"$WORK/sc-proj/.your-turn/stop-rules.md"
sc_out="$(cd "$WORK" && PATH="$WORK/sc-bin:$PATH" YOUR_TURN_CONFIG_DIR="$WORK/sc-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" CDPATH=. "${TEST_BASH:-bash}" "$ROOT/skills/setup/scripts/self-check.sh" --project sc-proj 2>&1)"
sc_rc=$?
check "CDPATH=. 環境での相対パス実行（check-skills.sh・check-third-party-notices.test.sh・self-check.sh --project）が通る" \
  "$( (cd "$ROOT" && CDPATH=. "${TEST_BASH:-bash}" scripts/check-skills.sh >/dev/null 2>&1 && CDPATH=. "${TEST_BASH:-bash}" scripts/check-third-party-notices.test.sh >/dev/null 2>&1) && [ "$sc_rc" = "0" ] && grep -qF ".your-turn/stop-rules.md" <<<"$sc_out" && echo ok || echo "ng(rc=$sc_rc)" )" "ok"

# --- スキル整合性検査
check "check-skills.sh が通る" "$(bash "$ROOT/scripts/check-skills.sh" >/dev/null 2>&1 && echo ok || echo ng)" "ok"

# --- Claude CLI が手元にあれば公式バリデータも通す
CLAUDE_BIN=""
if command -v claude >/dev/null 2>&1; then
  CLAUDE_BIN="claude"
elif [ -x "$HOME/.local/bin/claude" ]; then
  CLAUDE_BIN="$HOME/.local/bin/claude"
fi
if [ -n "$CLAUDE_BIN" ]; then
  check "claude plugin validate --profile directory --strict が通る" \
    "$("$CLAUDE_BIN" plugin validate --profile directory --strict "$ROOT" >/dev/null 2>&1 && echo ok || echo ng)" "ok"
fi

exit "$FAILED"
