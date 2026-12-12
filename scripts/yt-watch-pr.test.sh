#!/bin/bash
#
# yt watch-pr のテスト。gh を偽物に差し替え、人・bot・削除済みアカウント（user: null）のレビュー検知を確かめる。
#   bash scripts/yt-watch-pr.test.sh
set -u
unset CDPATH

YT="$(cd "$(dirname "$0")" && pwd)/yt.py"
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
if [ "$1 $2" = "pr checks" ]; then echo "[]"; exit 0; fi
if [ "$1" = api ]; then
  path="${2%%\?*}"
  if [ "$path" = "repos/o/r/pulls/1" ]; then echo "open"; exit 0; fi
  step_file="$fx/step"
  n="$(cat "$step_file")"
  if [ "$path" = "repos/o/r/pulls/1/reviews" ]; then echo $((n + 1)) >"$step_file"; fi
  f="$fx/${n}_$(echo "$path" | tr / _).json"
  [ -f "$f" ] || f="$fx/default_$(echo "$path" | tr / _).json"
  cat "$f"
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

out="$(python3 -B "$YT" watch-pr o/r 1 5 0)"
check "bot のレビューに bot を付ける" "$out" "review bot coderabbitai[bot] COMMENTED https://h/r1" yes
check "user が null のレビューでも落ちずに ghost として出す" "$out" "review 人 ghost COMMENTED https://h/r2" yes
check "人のレビューに 人 を付ける" "$out" "review 人 bob APPROVED https://h/r3" yes
check "開始前からあったレビューは出さない" "$out" "https://h/r0" no

# Issue#144: TIMED_OUT/CANCELLED/ERROR 検知・初期 API 失敗からの誤発火防止・rollup re-run 重複畳み込み
cat >"$WORK/bin/gh" <<'EOF'
#!/bin/bash
fx="$GH_FIXTURES"
if [ "$1 $2" = "api user" ]; then echo me; exit 0; fi
if [ "$1 $2" = "pr checks" ]; then
  cfile="$fx/checks_step"
  cn="$(cat "$cfile")"
  echo $((cn + 1)) >"$cfile"
  if [ "$cn" = "0" ] && [ "${FAIL_FIRST_CHECK:-0}" = "1" ]; then
    exit 1
  fi
  f="$fx/checks_${cn}.json"
  [ -f "$f" ] || f="$fx/checks_default.json"
  cat "$f"
  exit 0
fi
if [ "$1" = api ]; then
  path="${2%%\?*}"
  if [ "$path" = "repos/o/r/pulls/1" ]; then echo "open"; exit 0; fi
  echo "[]"
  exit 0
fi
exit 1
EOF
chmod +x "$WORK/bin/gh"

echo 0 >"$WORK/fx/checks_step"
echo '[{"name":"lint","state":"SUCCESS","bucket":"pass"}]' >"$WORK/fx/checks_0.json"
echo '[{"name":"e2e","state":"TIMED_OUT","bucket":"fail"}]' >"$WORK/fx/checks_default.json"
out_to="$(python3 -B "$YT" watch-pr o/r 1 5 0)"
check "Issue#144: watch-pr が TIMED_OUT 等の CI 失敗を検知する" "$out_to" "CI の失敗: e2e" yes

# 初期チェック API が失敗し、2 回目で既存失敗が返った場合は新規失敗と誤発火せずタイムアウト（動きなし）になる
echo 0 >"$WORK/fx/checks_step"
echo '[{"name":"old-fail","state":"CANCELLED","bucket":"cancel"}]' >"$WORK/fx/checks_default.json"
out_init_fail="$(FAIL_FIRST_CHECK=1 python3 -B "$YT" watch-pr o/r 1 0 0)"
check "Issue#144: 初期チェック API 失敗後に既存失敗を取得しても誤発火しない" "$out_init_fail" "動きなし" yes

# 既存失敗が減っただけでは新規失敗として誤発火しない
echo 0 >"$WORK/fx/checks_step"
echo '[{"name":"a","state":"FAILURE","bucket":"fail"},{"name":"b","state":"FAILURE","bucket":"fail"}]' >"$WORK/fx/checks_0.json"
echo '[{"name":"a","state":"FAILURE","bucket":"fail"},{"name":"b","state":"SUCCESS","bucket":"pass"}]' >"$WORK/fx/checks_default.json"
out_shrink="$(python3 -B "$YT" watch-pr o/r 1 0 0)"
check "Issue#144: 失敗チェックが減っただけでは誤発火しない" "$out_shrink" "動きなし" yes

rollup_res="$(PYTHONPATH="$(dirname "$YT")" python3 -B - <<'PY'
from yt.packs.github import _summarize_rollup
rollup = [
    {"name": "test", "workflowName": "CI", "conclusion": "FAILURE", "startedAt": "2026-12-12T01:00:00Z", "completedAt": "2026-12-12T01:03:00Z"},
    {"name": "test", "workflowName": "CI", "conclusion": "SUCCESS", "startedAt": "2026-12-12T01:04:00Z", "completedAt": "2026-12-12T01:05:00Z"},
    {"name": "lint", "workflowName": "CI", "conclusion": "TIMED_OUT", "startedAt": "2026-12-12T01:00:00Z", "completedAt": "2026-12-12T01:02:00Z"},
    {"name": "e2e", "workflowName": "CI", "conclusion": "FAILURE", "startedAt": "2026-12-12T01:00:00Z", "completedAt": "2026-12-12T01:10:00Z"},
    {"name": "e2e", "workflowName": "CI", "status": "IN_PROGRESS", "startedAt": "2026-12-12T01:05:00Z"},
    {"name": "build", "workflowName": "CI", "conclusion": "FAILURE", "startedAt": "2026-12-12T01:00:00Z", "completedAt": "2026-12-12T01:02:00Z"},
    {"name": "build", "workflowName": "CI", "status": "QUEUED"},
]
res = _summarize_rollup(rollup)
print(f"{res['total']}|{res['passed']}|{res['failed']}|{res['pending']}|{','.join(res['failedNames'])}|{','.join(res['pendingNames'])}")
PY
)"
check "Issue#144: inspect-pr の _summarize_rollup が re-run 重複（SUCCESS/IN_PROGRESS/QUEUED）を最新 1 件へ畳み込む" "$rollup_res" "4|1|1|2|lint|build,e2e" yes

if [ "${YT_CDPATH_SUBTEST:-0}" != "1" ]; then
  REPO_ROOT="$(cd "$(dirname "$YT")/.." && pwd)"
  cdpath_rc="$(cd "$REPO_ROOT" && CDPATH=. YT_CDPATH_SUBTEST=1 "${TEST_BASH:-bash}" "scripts/yt-watch-pr.test.sh" >/dev/null 2>&1; echo "rc=$?")"
  check "CDPATH=. が設定された状態での相対パス実行でも通る" "$cdpath_rc" "rc=0" yes
fi

exit "$FAILED"
