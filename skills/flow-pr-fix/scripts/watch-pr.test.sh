#!/bin/bash
#
# watch-pr.sh のテスト。gh を偽物に差し替え、人・bot・削除済みアカウント（user: null）のレビュー検知を確かめる。
#   bash skills/flow-pr-fix/scripts/watch-pr.test.sh
set -u
unset CDPATH

SCRIPT="$(cd "$(dirname "$0")" && pwd)/watch-pr.sh"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
FAILED=0
check() {
  if grep -qF -- "$3" <<<"$2"; then r=yes; else r=no; fi
  if [ "$r" = "$4" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want $4: $3"; echo "$2" | sed 's/^/  got: /'; FAILED=1; fi
}

mkdir -p "$WORK/bin" "$WORK/fx"
cat >"$WORK/bin/gh" <<'EOF'
#!/bin/bash
fx="$GH_FIXTURES"
if [ "$1 $2" = "api user" ]; then echo me; exit 0; fi
if [ "$1 $2" = "pr checks" ]; then echo ""; exit 0; fi
if [ "$1" = api ]; then
  path="${2%%\?*}"
  if [ "$path" = "repos/o/r/pulls/1" ]; then echo "open"; exit 0; fi
  step_file="$fx/step"
  n="$(cat "$step_file")"
  if [ "$path" = "repos/o/r/pulls/1/reviews" ]; then echo $((n + 1)) >"$step_file"; fi
  f="$fx/${n}_$(echo "$path" | tr / _).json"
  [ -f "$f" ] || f="$fx/default_$(echo "$path" | tr / _).json"
  jq -r "${@: -1}" "$f"
  exit 0
fi
exit 1
EOF
chmod +x "$WORK/bin/gh"
export PATH="$WORK/bin:$PATH" GH_FIXTURES="$WORK/fx"

echo 0 >"$WORK/fx/step"
echo '[{"user":{"login":"alice","type":"User"},"submitted_at":"2026-12-01T00:00:00Z","state":"COMMENTED","html_url":"https://h/r0"}]' >"$WORK/fx/0_repos_o_r_pulls_1_reviews.json"
cat >"$WORK/fx/default_repos_o_r_pulls_1_reviews.json" <<'EOF'
[{"user":{"login":"alice","type":"User"},"submitted_at":"2026-12-01T00:00:00Z","state":"COMMENTED","html_url":"https://h/r0"},
 {"user":{"login":"coderabbitai[bot]","type":"Bot"},"submitted_at":"2026-12-01T01:00:00Z","state":"COMMENTED","html_url":"https://h/r1"},
 {"user":null,"submitted_at":"2026-12-01T02:00:00Z","state":"COMMENTED","html_url":"https://h/r2"},
 {"user":{"login":"bob","type":"User"},"submitted_at":"2026-12-01T03:00:00Z","state":"APPROVED","html_url":"https://h/r3"}]
EOF
echo '[]' >"$WORK/fx/default_repos_o_r_pulls_1_comments.json"
echo '[]' >"$WORK/fx/default_repos_o_r_issues_1_comments.json"

out="$(bash "$SCRIPT" o/r 1 5 0)"
check "bot のレビューに bot を付ける" "$out" "review bot coderabbitai[bot] COMMENTED https://h/r1" yes
check "user が null のレビューでも落ちずに ghost として出す" "$out" "review 人 ghost COMMENTED https://h/r2" yes
check "人のレビューに 人 を付ける" "$out" "review 人 bob APPROVED https://h/r3" yes
check "開始前からあったレビューは出さない" "$out" "https://h/r0" no

if [ "${YT_CDPATH_SUBTEST:-0}" != "1" ]; then
  REPO_ROOT="$(cd "$(dirname "$SCRIPT")/../../.." && pwd)"
  cdpath_rc="$(cd "$REPO_ROOT" && CDPATH=. YT_CDPATH_SUBTEST=1 "${TEST_BASH:-bash}" "skills/flow-pr-fix/scripts/watch-pr.test.sh" >/dev/null 2>&1; echo "rc=$?")"
  check "CDPATH=. が設定された状態での相対パス実行でも通る" "$cdpath_rc" "rc=0" yes
fi

exit "$FAILED"
