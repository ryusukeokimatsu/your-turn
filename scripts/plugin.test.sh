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
  # リリースの workflow はこの形の版にだけタグを作る。PR の時点で同じ形を確かめる
  check "plugin.json の version が X.Y.Z の形" \
    "$(jq -e '.version | type == "string" and test("\\A(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\z")' "$PJ" >/dev/null && echo yes || echo no)" yes
  check "marketplace.json と plugin.json の version が一致" "$(jq -r '.plugins[0].version // empty' "$MJ")" "$(jq -r '.version // empty' "$PJ")"
  BOARD_HTML="$ROOT/skills/board/assets/board.html"
  check "board.html のヘッダー版表示（YOUR TURN!!! vX.Y.Z）が plugin.json の version と一致" \
    "$(sed -n 's#.*<h1>YOUR TURN!!! <span id="ver" class="ver">v\([^<]*\)</span></h1>.*#\1#p' "$BOARD_HTML")" \
    "$(jq -r '.version // empty' "$PJ")"
  CL="$ROOT/CHANGELOG.md"
  check "CHANGELOG.md がある" "$([ -f "$CL" ] && echo yes || echo no)" yes
  # リリースの workflow が Release の本文に使う抜き出しを、PR の時点で同じスクリプトで確かめる
  SECTION="$ROOT/scripts/changelog-section.py"
  section() { python3 -B "$SECTION" "$2" "$1" 2>/dev/null; }
  check "CHANGELOG.md に plugin.json と同じバージョンの節があり、本文が空でない" \
    "$([ -f "$CL" ] && section "$CL" "$(jq -r '.version // empty' "$PJ")" >/dev/null && echo yes || echo no)" yes
  printf '## [2.3.00build.1] - 2026-12-05\n- a\n' >"$WORK/cl-bad.md"
  printf '## [2.3.0+build.1] - 2026-12-05\n- a\n' >"$WORK/cl-good.md"
  check "CHANGELOG の節の検査が SemVer の + メタ文字を誤解釈しない" \
    "$(section "$WORK/cl-bad.md" "2.3.0+build.1" >/dev/null && echo bad || echo ok)-$(section "$WORK/cl-good.md" "2.3.0+build.1" >/dev/null && echo ok || echo bad)" "ok-ok"
  printf '# Changelog\n\n## [1.1.0] - 2026-12-10\n\n### 修正\n- x\n    ## [9.9.9] not a heading\n\n## [1.0.0] - 2026-12-01\n- old\n' >"$WORK/cl-sec.md"
  check "CHANGELOG の節の本文を、### と 4 文字字下げの行を含めて次の見出しの前まで抜き出す" \
    "$(section "$WORK/cl-sec.md" 1.1.0)" "$(printf '### 修正\n- x\n    ## [9.9.9] not a heading')"
  check "CHANGELOG の最後の節も抜き出す" "$(section "$WORK/cl-sec.md" 1.0.0)" "- old"
  printf '## [1.1.0] - 2026-12-10\n\n## [1.0.0] - 2026-12-01\n- old\n' >"$WORK/cl-empty.md"
  check "CHANGELOG の節の本文が空なら失敗する" "$(section "$WORK/cl-empty.md" 1.1.0 >/dev/null && echo ok || echo fail)" fail
  check "CHANGELOG に見出しが無ければ失敗する" "$(section "$WORK/cl-sec.md" 1.2.0 >/dev/null && echo ok || echo fail)" fail
  printf '## [1.0.0]\t2026-12-10\n- tab\n' >"$WORK/cl-tab.md"
  check "CHANGELOG の見出しのあとがタブでも節とみなす" "$(section "$WORK/cl-tab.md" 1.0.0)" "- tab"
  # CHANGELOG にはコードフェンスを書かない。どの形のフェンスでも、どの版の抜き出しも失敗する
  for f in '```' '~~~md' '  ```text' '    ~~~' '- ```' '> ~~~' '1. ```sh' '\t~~~' 'see ```x``` here'; do
    printf "## [1.1.0] - 2026-12-10\\n- a\\n$f\\n## [9.9.9]\\nsample\\n\\n## [1.0.0]\\n- old\\n" >"$WORK/cl-fence.md"
    check "CHANGELOG にコードフェンス（${f}）があれば失敗する" \
      "$(section "$WORK/cl-fence.md" 1.1.0 >/dev/null && echo ok || echo fail)-$(section "$WORK/cl-fence.md" 9.9.9 >/dev/null && echo ok || echo fail)" fail-fail
  done
  printf '## [1.1.0]\n- コード例\n\n    ~~~md\n  ## [9.9.9]\n  sample\n    ~~~\n- 最後の変更\n' >"$WORK/cl-listfence.md"
  check "CHANGELOG のリストの中のフェンスでも失敗する" "$(section "$WORK/cl-listfence.md" 9.9.9 >/dev/null && echo ok || echo fail)" fail
  printf '## [1.1.0] - 2026-12-10\n- a\xe2\x80\xa8## [9.9.9] x\n- b\n' >"$WORK/cl-ls.md"
  check "CHANGELOG の行は改行だけで分ける（U+2028 のあとを見出しとみなさない）" "$(section "$WORK/cl-ls.md" 1.1.0 | tail -1)" "- b"
  printf '## [1.1.0] - 2026-12-10\n- a\n<!--\n## [1.2.3]\n下書き\n-->\n\n## [1.0.0]\n- old\n' >"$WORK/cl-comment.md"
  check "CHANGELOG の HTML コメントの中の見出しは節にしない" "$(section "$WORK/cl-comment.md" 1.2.3 >/dev/null && echo ok || echo fail)" fail
  check "CHANGELOG の HTML コメントは本文から除く" "$(section "$WORK/cl-comment.md" 1.1.0)" "- a"
  printf '## [1.1.0] - 2026-12-10\n<!-- TODO -->\n\n## [1.0.0]\n- old\n' >"$WORK/cl-comment-only.md"
  check "CHANGELOG の本文がコメントだけなら空とみなして失敗する" "$(section "$WORK/cl-comment-only.md" 1.1.0 >/dev/null && echo ok || echo fail)" fail
  printf '## [1.1.0] - 2026-12-10\n- a\n<!-- 閉じ忘れ\n## [1.0.0]\n- old\n' >"$WORK/cl-comment-open.md"
  check "CHANGELOG に閉じていない HTML コメントがあれば失敗する" "$(section "$WORK/cl-comment-open.md" 1.0.0 >/dev/null && echo ok || echo fail)" fail
  printf '## [1.1.0] - 2026-12-10\n- マーカー（`<!-- x: 2 -->`）と `<!--` を読む\n' >"$WORK/cl-comment-code.md"
  check "CHANGELOG のインラインコードの中の <!-- はコメントとみなさない" "$(section "$WORK/cl-comment-code.md" 1.1.0)" '- マーカー（`<!-- x: 2 -->`）と `<!--` を読む'
  printf '## [1.1.0] - 2026-12-10\n##\t[1.0.0] - 2026-12-01\n- old\n' >"$WORK/cl-tabnext.md"
  check "CHANGELOG の空の節は、タブ区切りの次の見出しの本文で埋めずに失敗する" "$(section "$WORK/cl-tabnext.md" 1.1.0 >/dev/null && echo ok || echo fail)" fail
  printf '## [1.1.0] - 2026-12-10\n   ## [1.0.0] - 2026-12-01\n- old\n' >"$WORK/cl-indnext.md"
  check "CHANGELOG の空の節は、3 文字字下げの次の見出しの本文で埋めずに失敗する" "$(section "$WORK/cl-indnext.md" 1.1.0 >/dev/null && echo ok || echo fail)" fail
  printf '   ##\t[1.1.0] - 2026-12-10\n- new\n### 修正\n- x\n    ## [1.0.0] not a heading\n##\n- after empty heading\n' >"$WORK/cl-atx.md"
  check "CHANGELOG の見出しは字下げとタブを認め、### と 4 文字字下げは節の中とみなす" "$(section "$WORK/cl-atx.md" 1.1.0)" "$(printf -- '- new\n### 修正\n- x\n    ## [1.0.0] not a heading')"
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
  on_failure_check="$(python3 - "$HJ" <<'PY'
import json, sys
h = json.load(open(sys.argv[1], encoding="utf-8")).get("hooks", {})
errs = []
pre = h.get("PreToolUse", [])
if len(pre) != 2:
    errs.append(f"PreToolUse count={len(pre)}")
for i, entry in enumerate(pre):
    hks = entry.get("hooks", [])
    if not hks:
        errs.append(f"PreToolUse[{i}] empty hooks")
    for hk in hks:
        if hk.get("onFailure") != "block":
            errs.append(f"PreToolUse[{i}] missing onFailure=block")
for ev, entries in h.items():
    if ev == "PreToolUse":
        continue
    for entry in entries:
        for hk in entry.get("hooks", []):
            if "onFailure" in hk:
                errs.append(f"{ev} should not set onFailure")
print("ok" if not errs else "; ".join(errs))
PY
)"
  check "hooks.json の PreToolUse 2 フックのみ onFailure: block が付いている" "$on_failure_check" "ok"
  check "SessionStart が startup|resume|clear|compact を受ける" \
    "$(jq -r '.hooks.SessionStart[0].matcher // empty' "$HJ")" "startup|resume|clear|compact"
fi

# --- yt.py hook session-start の振る舞い
YT="$ROOT/scripts/yt.py"
check "scripts/yt.py がある" "$([ -f "$YT" ] && echo yes || echo no)" yes
if [ -f "$YT" ]; then
  rc_empty=0
  YOUR_TURN_CONFIG_DIR="$WORK/no-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" hook session-start <<<'{"session_id":"s1"}' >"$WORK/session-start-empty.out" || rc_empty=$?
  check "未キッティング（profile.md 無し）では何も出力しない" "${rc_empty}:$([ ! -s "$WORK/session-start-empty.out" ] && echo 0bytes || echo nonempty)" "0:0bytes"

  mkdir -p "$WORK/cfg"
  printf '{"boardUrl":""}\n' >"$WORK/cfg/config.json"
  printf '# profile\n- 課題の置き場: GitHub Issues\n' >"$WORK/cfg/profile.md"
  out_set="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" hook session-start <<<'{"session_id":"s1"}')"
  check "profile.md があれば SessionStart の additionalContext を返す" \
    "$(jq -r '.hookSpecificOutput.hookEventName // empty' <<<"$out_set" 2>/dev/null)" "SessionStart"
  check "注入文に profile.md のパスが含まれる" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c "$WORK/cfg/profile.md")" "1"
  check "注入文に stop-rules.md のパスが含まれる" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c 'skills/board/references/stop-rules.md')" "1"
  check "注入文に records.md のパスが含まれる" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | sed -n 's/^置き場の決まり: \([^（]*\)（.*/\1/p')" "$ROOT/skills/principles/references/records.md"
  check "口調未指定の profile.md では口調を注入しない" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c '^会話の口調:')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_set" 2>/dev/null | grep -c 'ギャルの口調')" "0-0"

  for std_val in "標準" "標準（そのまま・既定）" "standard" "既定" "既定（なし）" "default" "default (none)" "なし（CLAUDE.md に従う）" "none"; do
    printf '# profile\n- 会話の口調: %s\n' "$std_val" >"$WORK/cfg/profile.md"
    out_std="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" hook session-start <<<'{"session_id":"s1"}')"
    check "口調が「${std_val}」のときは SessionStart を維持しつつ口調を注入しない" \
      "$(jq -r '.hookSpecificOutput.hookEventName // empty' <<<"$out_std" 2>/dev/null)-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_std" 2>/dev/null | grep -c '^会話の口調:')" "SessionStart-0"
  done

  for gal_val in "ギャル口調" "ギャル" "gal tone" "既定（ギャル口調）" "default (gal tone)"; do
    printf '# profile\n- 会話の口調: %s\n' "$gal_val" >"$WORK/cfg/profile.md"
    out_gal="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" hook session-start <<<'{"session_id":"s1"}')"
    check "口調が「${gal_val}」のときはギャル口調が注入される" \
      "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_gal" 2>/dev/null | grep -c 'ギャルの口調')" "1"
  done

  for ext_val in "ギャル口調（ただし絵文字は控えめ）" "既定（絵文字は控えめ）" "gal tone (keep emojis minimal)" "default (keep emojis minimal)"; do
    printf '# profile\n- 会話の口調: %s\n' "$ext_val" >"$WORK/cfg/profile.md"
    out_ext="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" hook session-start <<<'{"session_id":"s1"}')"
    check "口調の追加条件指定「${ext_val}」ではギャル口調と追加条件の両方が注入される" \
      "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_ext" 2>/dev/null | grep -c 'ギャルの口調')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_ext" 2>/dev/null | grep -E -c '絵文字は控えめ|keep emojis minimal')" "1-1"
  done

  for custom_val in "丁寧・簡潔" "標準（丁寧・簡潔）"; do
    printf '# profile\n- 会話の口調: %s\n' "$custom_val" >"$WORK/cfg/profile.md"
    out_rep="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" hook session-start <<<'{"session_id":"s1"}')"
    check "カスタム口調「${custom_val}」ではギャル口調を含まず指定口調が注入される" \
      "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_rep" 2>/dev/null | grep -c 'ギャルの口調')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_rep" 2>/dev/null | grep -F -c "$custom_val")" "0-1"
  done

  printf '# profile\n- 会話の口調: ギャル口調を使わず丁寧語にする\n' >"$WORK/cfg/profile.md"
  rc_neg=0
  out_neg="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" hook session-start <<<'{"session_id":"s1"}')" || rc_neg=$?
  neg_ok="$(jq -se 'length == 1 and (.[0] | type == "object") and (.[0].hookSpecificOutput.hookEventName == "SessionStart") and ((.[0].hookSpecificOutput.additionalContext // "") | (type == "string" and (contains("技術が好きなギャル") | not)))' >/dev/null 2>&1 <<<"$out_neg" && echo ok || echo ng)"
  check "ギャル口調の否定指定ではギャル口調展開を行わない" "${rc_neg}-${neg_ok}" "0-ok"

  printf '# profile\n- Conversation tone: Gallant butler\n' >"$WORK/cfg/profile.md"
  out_word="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" hook session-start <<<'{"session_id":"s1"}')"
  check "英単語先頭の gal（Gallant 等）をギャル口調と誤判定しない" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_word" 2>/dev/null | grep -c '技術が好きなギャル')-$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_word" 2>/dev/null | grep -c 'Gallant butler')" "0-1"

  # --- SessionStart の下限保証注入
  printf '# profile\n- 会話の口調: 標準\n' >"$WORK/cfg/profile.md"
  out_floor="$(YOUR_TURN_CONFIG_DIR="$WORK/cfg" CLAUDE_PLUGIN_ROOT="$ROOT" python3 -B "$YT" hook session-start <<<'{"session_id":"s1"}')"
  check "SessionStart が同梱 4 条件の下限維持を注入する" \
    "$(jq -r '.hookSpecificOutput.additionalContext // empty' <<<"$out_floor" 2>/dev/null | grep -c '同梱の 4 条件を下限とし、profile\.md の委任の強さ・優先規則は追加の制約として重ねる')" "1"
fi

# --- CI と仕様文の整合検査
WF="$ROOT/.github/workflows/test.yml"
check "test.yml が scripts/test.sh と gitleaks を回す" \
  "$(grep -c 'bash scripts/test.sh' "$WF" 2>/dev/null)-$(grep -c 'gitleaks:' "$WF" 2>/dev/null)" "1-1"
SETUP_MD="$ROOT/skills/setup/SKILL.md"
check "setup に Recommended 付き 2 段対話選択（Auto Mode・基本項目・詳細分岐・口調）と自己点検 yt.py setup check がある" \
  "$(grep -c 'AskUserQuestion' "$SETUP_MD" 2>/dev/null | awk '{print ($1>=1)?"yes":"no"}')-$(grep -c '(Recommended)' "$SETUP_MD" 2>/dev/null | awk '{print ($1>=4)?"yes":"no"}')-$(grep -c 'defaultMode.*auto' "$SETUP_MD" 2>/dev/null | awk '{print ($1>=1)?"yes":"no"}')-$(grep -c '今決めなくてよい' "$SETUP_MD" 2>/dev/null | awk '{print ($1>=3)?"yes":"no"}')-$(grep -c 'yt\.py setup check' "$SETUP_MD" 2>/dev/null | awk '{print ($1>=1)?"yes":"no"}')-$(grep -c '会話の口調' "$SETUP_MD" 2>/dev/null | awk '{print ($1>=2)?"yes":"no"}')" "yes-yes-yes-yes-yes-yes"
RETRO="$ROOT/skills/retro/SKILL.md"
check "現行の文書・スキルが、廃止した集計（retro reversals・正規表現の watch・振り返りの促し・撤回判定ウィンドウ）を案内していない" \
  "$(grep -rnE 'retro reversals|--signal watch|--seed-id|insights --nudge|撤回判定ウィンドウ|振り返りの促し|Reversal window' "$ROOT/README.md" "$ROOT/README.en.md" "$ROOT/CONTRIBUTING.md" "$ROOT/CLAUDE.md" "$ROOT/docs" "$ROOT/skills" "$ROOT/.github" 2>/dev/null | wc -l | tr -d ' ')" "0"
check "retro が、承認境界を広げる案に failed_autonomy 0 件と失敗の検出方法を求めている" \
  "$(grep -c '`failed_autonomy` が 0 件であることと、失敗を検出する方法' "$RETRO" 2>/dev/null)" "1"
skills_list="$(python3 -B -c 'import os, sys; root=os.path.join(sys.argv[1],"skills"); print(" ".join(sorted(d for d in os.listdir(root) if os.path.isdir(os.path.join(root,d)))))' "$ROOT")"
check "同梱スキル一覧が Core 6 + Optional 2 の 8 スキルである" "$skills_list" "board help pair principles retro review setup work"
check "retro に disable-model-invocation: true がある" \
  "$(awk '/^---$/{n++; next} n==1' "$RETRO" | grep -c '^disable-model-invocation: true$')" "1"
check "pair スキル配下に旧具体モデル ID がハードコードされていない" \
  "$(grep -rnE 'gpt-6\.2-|gemini-4-|claude-opus-5-' "$ROOT/skills/pair" 2>/dev/null | wc -l | tr -d ' ')" "0"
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
    "docs/uninstall.md",
    "docs/faq.md",
    "docs/threat-model.md",
    "docs/output-usage.md",
    "docs/lifecycle.md",
    "docs/skills.md",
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
for fn in ("docs/threat-model.md",):
    p = os.path.join(root, fn)
    with open(p, encoding="utf-8") as f:
        s = f.read()
    for tok in sorted(set(re.findall(r"\x60((?:hooks|skills|scripts)/[^\x60]+)\x60", s))):
        if not os.path.exists(os.path.join(root, tok)):
            bad.append(f"{fn}:{tok}")
print(",".join(bad) if bad else "ok")
PY
)"
check "docs/threat-model.md の強制手段ポインタがすべて実在する" "$arch_ptrs" "ok"

failopen_claim="$(python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
bad = []
for fn, pat in (
    ("docs/threat-model.md", r"fail-open\s*とし[、,]\s*\x60?(?:self-check|yt\.py\s+setup\s+check)"),
    ("docs/faq.md", r"fail-open\s*とし[、,]\s*\x60?(?:self-check|yt\.py\s+setup\s+check)"),
):
    txt = open(os.path.join(root, fn), encoding="utf-8").read()
    if re.search(pat, txt, re.I):
        bad.append(fn)
print(",".join(bad) if bad else "ok")
PY
)"
check "yt.py setup check が実行時 fail-open を検知するという事実と異なる記述がない" "$failopen_claim" "ok"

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
    "lifecycle-ja-light.svg", "lifecycle-ja-dark.svg",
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
check "images/lifecycle-ja-*.svg が妥当な XML でありテキスト幅が枠内に収まる" "$svg_check" "ok"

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
for lc_fn, svg_prefix in (("docs/lifecycle.md", "lifecycle-ja-"),):
    ltxt = open(os.path.join(root_dir, lc_fn), encoding="utf-8").read()
    for variant in ("dark.svg", "light.svg"):
        if f"../images/{svg_prefix}{variant}" not in ltxt:
            errs.append(f"{lc_fn}:missing-{svg_prefix}{variant}")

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
check "README・lifecycle 画像参照が揃い孤児アセットが存在しない" "$assets_and_index_check" "ok"

visibility_and_faq_check="$(python3 - "$ROOT" <<'PY'
import os, sys
root_dir = sys.argv[1]
errs = []

setup_txt = open(os.path.join(root_dir, "skills", "setup", "SKILL.md"), encoding="utf-8").read()
help_txt = open(os.path.join(root_dir, "skills", "help", "SKILL.md"), encoding="utf-8").read()

# A-1: setup / help の保護レベル可視化（フック実効状態、autoMode 等の実行境界分担、Codex・Antigravity 単体フック不在、実行時 fail-open 範囲外）
for name, txt in (("setup", setup_txt), ("help", help_txt)):
    if not ("保護レベル" in txt and "autoMode" in txt and "Codex" in txt and "Antigravity" in txt and "fail-open" in txt and "setup check" in txt):
        errs.append(f"{name}:missing-protection-level-ja")
if not ("protection level" in help_txt.lower() and "automode" in help_txt.lower() and "codex" in help_txt.lower() and "antigravity" in help_txt.lower() and "fail-open" in help_txt.lower() and "setup check" in help_txt.lower()):
    errs.append("help:missing-protection-level-en")

# A-2: setup 手順 1 の既存フック一覧・干渉候補（deny・承認系）指摘
if not ("既存フック" in setup_txt and "deny" in setup_txt):
    errs.append("setup:missing-hook-inventory")

# A-3: snapshot に個人フックが含まれないことの明記
for fn, kw in (
    ("docs/configuration.md", "個人フック"),
    ("docs/uninstall.md", "個人フック"),
):
    txt = open(os.path.join(root_dir, fn), encoding="utf-8").read()
    if kw not in txt:
        errs.append(f"{fn}:missing-hook-exclusion")

# A-4: FAQ 文書（定義のない用語「較正」を使わない、共存範囲の正確な記述）
faq_ja = open(os.path.join(root_dir, "docs/faq.md"), encoding="utf-8").read()
if "ぶつかりません。" in faq_ja or not ("壊すことはありません" in faq_ja and "棚卸し" in faq_ja):
    errs.append("docs/faq.md:inaccurate-conflict-answer")
if "較正" in faq_ja:
    errs.append("docs/faq.md:undefined-calibration")

print(",".join(errs) if errs else "ok")
PY
)"
check "保護レベル可視化・setup 棚卸し・個人フック除外・FAQ の記述が揃っている" "$visibility_and_faq_check" "ok"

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
mkdir -p "$WORK/sc-cfg" "$WORK/sc-proj" "$WORK/sc-bin"
printf '#!/bin/sh\nexit 0\n' >"$WORK/sc-bin/gh"
chmod +x "$WORK/sc-bin/gh"
printf '{"boardUrl":"https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001"}\n' >"$WORK/sc-cfg/config.json"
printf '# profile\n- 課題の置き場: GitHub Issues\n' >"$WORK/sc-cfg/profile.md"
git -C "$WORK/sc-proj" init -q --template=""
sc_out="$(cd "$WORK" && PATH="$WORK/sc-bin:$PATH" YOUR_TURN_CONFIG_DIR="$WORK/sc-cfg" CLAUDE_PLUGIN_ROOT="$ROOT" CDPATH=. python3 -B "$ROOT/scripts/yt.py" setup check --project sc-proj 2>&1)"
sc_rc=$?
check "CDPATH=. 環境での相対パス実行（check-skills.sh・check-third-party-notices.test.sh・yt.py setup check --project）が通る" \
  "$( (cd "$ROOT" && CDPATH=. "${TEST_BASH:-bash}" scripts/check-skills.sh >/dev/null 2>&1 && CDPATH=. "${TEST_BASH:-bash}" scripts/check-third-party-notices.test.sh >/dev/null 2>&1) && [ "$sc_rc" = "0" ] && echo ok || echo "ng(rc=$sc_rc)" )" "ok"

# --- スキル整合性検査
check "check-skills.sh が通る" "$(bash "$ROOT/scripts/check-skills.sh" >/dev/null 2>&1 && echo ok || echo ng)" "ok"

# --- v3.4.1: 廃止した旧交代条件（応答 80 回）の残存禁止と decidePairReview 既定値の契約検査
doc_code_sync="$(python3 -B - "$ROOT" "$WORK" <<'PY'
import glob, json, os, sys
root, work = sys.argv[1], sys.argv[2]
sys.path.insert(0, os.path.join(root, "scripts"))
from yt.config import decide_pair_mode
errs = []
for base in ("skills", "docs"):
    for dirpath, _, files in os.walk(os.path.join(root, base)):
        for fn in files:
            if fn.endswith(".md"):
                p = os.path.join(dirpath, fn)
                if "応答 80 回" in open(p, encoding="utf-8").read():
                    errs.append("stale-80:" + os.path.relpath(p, root))
cfg_md = open(os.path.join(root, "docs", "configuration.md"), encoding="utf-8").read()
if "| **`decide` ペア強制ゲート** | `config.json` の `decidePairReview` | `\"off\"` |" not in cfg_md:
    errs.append("configuration.md:decidePairReview-default")
d_off = os.path.join(work, "dpr-off")
d_on = os.path.join(work, "dpr-on")
d_all = os.path.join(work, "dpr-all")
os.makedirs(d_off, exist_ok=True)
os.makedirs(d_on, exist_ok=True)
os.makedirs(d_all, exist_ok=True)
open(os.path.join(d_off, "config.json"), "w", encoding="utf-8").write(json.dumps({"boardUrl": "https://claude.ai/code/artifact/1"}))
open(os.path.join(d_on, "config.json"), "w", encoding="utf-8").write(json.dumps({"boardUrl": "https://claude.ai/code/artifact/1", "packs": {"pair": True}}))
open(os.path.join(d_all, "config.json"), "w", encoding="utf-8").write(json.dumps({"boardUrl": "https://claude.ai/code/artifact/1", "decidePairReview": "all"}))
if decide_pair_mode(os.path.join(d_off, "config.json")) != "off":
    errs.append("decide_pair_mode:default-not-off")
if decide_pair_mode(os.path.join(d_on, "config.json")) != "off":
    errs.append("decide_pair_mode:pair-true-default-not-off")
if decide_pair_mode(os.path.join(d_all, "config.json")) != "all":
    errs.append("decide_pair_mode:explicit-all-not-all")
print(",".join(errs) if errs else "ok")
PY
)"
check "skills/・docs/ に旧交代条件が残らず decidePairReview 既定値が文書・実装で一致する" "$doc_code_sync" "ok"

# --- Claude CLI が手元にあれば公式バリデータも通す
CLAUDE_BIN=""
if command -v claude >/dev/null 2>&1; then
  CLAUDE_BIN="claude"
elif [ -x "$HOME/.local/bin/claude" ]; then
  CLAUDE_BIN="$HOME/.local/bin/claude"
fi
if [ -n "$CLAUDE_BIN" ]; then
  check "claude plugin validate --profile directory が通る" \
    "$("$CLAUDE_BIN" plugin validate --profile directory "$ROOT" >/dev/null 2>&1 && echo ok || echo ng)" "ok"
fi

exit "$FAILED"
