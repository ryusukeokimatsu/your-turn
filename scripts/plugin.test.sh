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
    "INSTALL.md",
    "INSTALL.en.md",
    "CONTRIBUTING.md",
    "docs/daily-guide.md",
    "docs/daily-guide.en.md",
    "docs/architecture-and-formats.md",
    "demos/morning-walkthrough.md",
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
check "README・INSTALL・CONTRIBUTING・docs・demos のローカルファイル参照と #アンカーがすべて実在する" "$missing_doc_refs" "none"

arch_ptrs="$(python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
p = os.path.join(root, "docs", "architecture-and-formats.md")
with open(p, encoding="utf-8") as f:
    s = f.read()
sec1 = s.split("## 2.")[0]
bad = []
for tok in sorted(set(re.findall(r"\x60((?:hooks|skills|scripts)/[^\x60]+)\x60", sec1))):
    if not os.path.exists(os.path.join(root, tok)):
        bad.append(tok)
print(",".join(bad) if bad else "ok")
PY
)"
check "docs/architecture-and-formats.md の強制手段ポインタがすべて実在する" "$arch_ptrs" "ok"

failopen_claim="$(python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
bad = []
for fn, pat in (
    ("docs/architecture-and-formats.md", r"fail-open\s*とし[、,]\s*\x60?self-check"),
    ("INSTALL.en.md", r"fail\s*open\s+and\s+are\s+caught\s+by\s+\x60?self-check"),
    ("INSTALL.md", r"fail-open\s*とし[、,]\s*\x60?self-check"),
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

legacy_anchors="$(python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
def ids_in(fn):
    with open(os.path.join(root, fn), encoding="utf-8") as f:
        return set(re.findall(r'<a\s+[^>]*id="([^"]+)"', f.read()))
ja = ids_in("README.md")
en = ids_in("README.en.md")
ok = {"特徴", "入れる", "使い方", "スキル一覧"}.issubset(ja) and {"highlights", "install", "usage", "included-skills"}.issubset(en)
print("ok" if ok else f"missing(ja={sorted(ja)},en={sorted(en)})")
PY
)"
check "README.md / README.en.md に旧セクションアンカー互換タグが残っている" "$legacy_anchors" "ok"

svg_check="$(python3 - "$ROOT" <<'PY'
import os, sys, unicodedata, xml.etree.ElementTree as ET

root_dir = sys.argv[1]
problems = []
svg_names = (
    "loop-ja-light.svg", "loop-ja-dark.svg", "loop-en-light.svg", "loop-en-dark.svg",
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
check "images/loop-*.svg と images/lifecycle-*.svg が妥当な XML でありテキスト幅が枠内に収まる" "$svg_check" "ok"

demo_check="$(python3 - "$ROOT" <<'PY'
import json, os, struct, subprocess, sys, tempfile

root_dir = sys.argv[1]
errs = []
expected = {
    "demo-morning.gif": 5,
    "demo-morning-full.gif": 8,
    "demo-retro.gif": 4,
}
for fn, min_frames in expected.items():
    p = os.path.join(root_dir, "images", fn)
    if not os.path.isfile(p):
        errs.append(f"{fn}:missing")
        continue
    data = open(p, "rb").read()
    if data[:6] not in (b"GIF89a", b"GIF87a") or data[-1:] != b";":
        errs.append(f"{fn}:bad-header")
        continue
    w, h = struct.unpack("<HH", data[6:10])
    # Count GIF image descriptors (0x2C) preceded by Graphic Control Extensions (0x21 0xF9 0x04)
    gce_delays = []
    pos = 0
    while True:
        idx = data.find(b"\x21\xf9\x04", pos)
        if idx < 0 or idx + 7 > len(data):
            break
        _packed, delay_cs, _trans = struct.unpack("<BHB", data[idx + 3 : idx + 7])
        gce_delays.append(delay_cs)
        pos = idx + 7
    gce_count = len(gce_delays)
    if w != 880 or h < 400 or gce_count < min_frames:
        errs.append(f"{fn}:meta({w}x{h},frames={gce_count})")
    elif min(gce_delays) < 400:
        errs.append(f"{fn}:too-fast(min_delay_cs={min(gce_delays)})")
    if b"NETSCAPE2.0" not in data:
        errs.append(f"{fn}:no-loop-ext")

fix_path = os.path.join(root_dir, "demos", "fixtures", "morning-board.json")
fix = json.load(open(fix_path, encoding="utf-8"))
bdir = tempfile.mkdtemp(prefix="yt-fix-test-")
try:
    writes = []
    for doc_id, doc_obj in fix["items"].items():
        with open(os.path.join(bdir, f"{doc_id}.json"), "w", encoding="utf-8") as f:
            json.dump(doc_obj, f, ensure_ascii=False)
        writes.append({"op": "set", "collection": "items", "doc_id": doc_id, "data": doc_obj})
        if doc_id != "_receipt" and doc_obj.get("column") not in ("you", "waiting", "done"):
            errs.append(f"bad-column:{doc_id}:{doc_obj.get('column')}")
    r = subprocess.run(
        [sys.executable, os.path.join(root_dir, "skills/flow-board/scripts/board.py"), "pending", "--board", bdir],
        capture_output=True, text=True,
    )
    if r.returncode != 0:
        errs.append("fixture-board-pending-fail")
    guard_in = json.dumps({
        "session_id": "demo_fix",
        "tool_name": "Artifact",
        "tool_input": {"action": "write_db", "url": "https://claude.ai/code/artifact/demo1", "db_op": "batch", "writes": writes},
    }, ensure_ascii=False)
    env = dict(os.environ, BOARD_GUARD_BOARD_ID="demo1", BOARD_GUARD_STATE_DIR=bdir)
    rg = subprocess.run(
        ["/bin/bash", os.path.join(root_dir, "skills/flow-board/scripts/board-guard.sh"), "write"],
        input=guard_in, capture_output=True, text=True, env=env,
    )
    if rg.returncode != 0 or '"deny"' in (rg.stdout or ""):
        errs.append(f"fixture-guard-denied:{(rg.stdout or '').strip()[:80]}")
finally:
    import shutil
    shutil.rmtree(bdir, ignore_errors=True)

print(",".join(errs) if errs else "ok")
PY
)"
check "デモ GIF 3 本（フレーム遅延・ループ拡張含む）と合成フィクスチャが有効スキーマである" "$demo_check" "ok"

doc_cap_check="$(python3 - "$ROOT" <<'PY'
import os, sys
root_dir = sys.argv[1]
errs = []
doc_caps = {
    "README.md": 82,
    "README.en.md": 82,
    "docs/daily-guide.md": 38,
    "docs/daily-guide.en.md": 38,
}
for fn, max_lines in doc_caps.items():
    lc = sum(1 for _ in open(os.path.join(root_dir, fn), encoding="utf-8"))
    if lc > max_lines:
        errs.append(f"{fn}:too-long({lc}>{max_lines})")
print(",".join(errs) if errs else "ok")
PY
)"
check "人間向け文書（README・daily-guide）が行数上限内に収まる" "$doc_cap_check" "ok"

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
mkdir -p "$WORK/sc-cfg" "$WORK/sc-proj/.your-turn"
printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"}\n' >"$WORK/sc-cfg/config.json"
printf '# profile\n- 課題の置き場: GitHub Issues\n' >"$WORK/sc-cfg/profile.md"
git -C "$WORK/sc-proj" init -q --template=""
printf '# team stop rules\n' >"$WORK/sc-proj/.your-turn/stop-rules.md"
sc_out="$(cd "$WORK" && YOUR_TURN_CONFIG_DIR="$WORK/sc-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" CDPATH=. "${TEST_BASH:-bash}" "$ROOT/skills/setup/scripts/self-check.sh" --project sc-proj 2>&1)"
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
