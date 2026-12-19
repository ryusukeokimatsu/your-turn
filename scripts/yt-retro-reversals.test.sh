#!/bin/bash
#
# retro_reversals.py（判断履歴 decisions-*.jsonl からの採用率・撤回率計算、曖昧候補分離、期間未満除外）のテスト。
#   bash scripts/yt-retro-reversals.test.sh
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
YT="$DIR/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export YOUR_TURN_STATE_DIR="$WORK/state"
mkdir -p "$WORK/state"
FAILED=0

check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

# 1. サンプル git リポジトリ（revert コミット 1 件、番号前方一致罠 #100 の revert 1 件、曖昧な fix コミット 1 件）を作成
git init -q --template="" "$WORK/repo"
git -C "$WORK/repo" remote add origin "https://github.com/acme/app.git"
git -C "$WORK/repo" config user.email "test@example.com"
git -C "$WORK/repo" config user.name "Tester"
printf 'a\n' >"$WORK/repo/a.txt"
git -C "$WORK/repo" add a.txt
GIT_AUTHOR_DATE="2026-11-20T10:00:00Z" GIT_COMMITTER_DATE="2026-11-20T10:00:00Z" git -C "$WORK/repo" commit -q --no-gpg-sign -m "feat: merge #10"
printf 'b\n' >"$WORK/repo/a.txt"
git -C "$WORK/repo" add a.txt
GIT_AUTHOR_DATE="2026-11-22T10:00:00Z" GIT_COMMITTER_DATE="2026-11-22T10:00:00Z" git -C "$WORK/repo" commit -q --no-gpg-sign -m "Revert \"feat: merge #10\""
printf 'b2\n' >"$WORK/repo/a.txt"
git -C "$WORK/repo" add a.txt
GIT_AUTHOR_DATE="2026-11-22T12:00:00Z" GIT_COMMITTER_DATE="2026-11-22T12:00:00Z" git -C "$WORK/repo" commit -q --no-gpg-sign -m "Revert \"feat: merge https://github.com/acme/app/pull/100\""
printf 'c\n' >"$WORK/repo/a.txt"
git -C "$WORK/repo" add a.txt
GIT_AUTHOR_DATE="2026-11-23T10:00:00Z" GIT_COMMITTER_DATE="2026-11-23T10:00:00Z" git -C "$WORK/repo" commit -q --no-gpg-sign -m "fix: follow-up adjustment for PAY-200"
printf 'd\n' >"$WORK/repo/a.txt"
git -C "$WORK/repo" add a.txt
GIT_AUTHOR_DATE="2026-11-24T10:00:00Z" GIT_COMMITTER_DATE="2026-11-24T10:00:00Z" git -C "$WORK/repo" commit -q --no-gpg-sign -m "Revert \"bad change\" (#50)"

# 2. decisions-*.jsonl（PR #1 は #10/#100 の revert に誤爆しないこと、Revert PR #50 自身のマージは自己撤回にならないこと）
cat >"$WORK/state/decisions-2026-11.jsonl" <<'EOF'
{"id":"pr-acme-app-10","repliedAt":"2026-11-20T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/10","work":"","title":"PR #10","detail":"おすすめ: マージする"}
{"id":"pr-acme-app-1","repliedAt":"2026-11-20T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/1","work":"","title":"PR #1（#10/#100 誤一致防止確認）","detail":"おすすめ: マージする"}
{"id":"pr-acme-app-50","repliedAt":"2026-11-24T09:58:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/50","work":"","title":"Revert \"bad change\"","detail":"おすすめ: マージする"}
{"id":"issue-PAY-200","repliedAt":"2026-11-21T09:00:00Z","reply":"A案で進める","recommended":"A案で進める","adopted":true,"url":"","work":"PAY-200","title":"PAY-200 実装","detail":"おすすめ: A案で進める"}
{"id":"slack-C01-123","repliedAt":"2026-11-21T12:00:00Z","reply":"投稿する","recommended":"投稿する","adopted":true,"url":"https://example.com/slack/1","work":"","title":"マージ完了報告","detail":"おすすめ: 投稿する"}
{"id":"pr-acme-app-12","repliedAt":"2026-11-21T15:00:00Z","reply":"差し戻す","recommended":"マージする","adopted":false,"url":"https://github.com/acme/app/pull/12","work":"","title":"PR #12","detail":"おすすめ: マージする"}
{"id":"pr-acme-app-99","repliedAt":"2026-12-04T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/99","work":"","title":"PR #99（7日未満）","detail":"おすすめ: マージする"}
not-valid-json-line
EOF

md_out="$(python3 -B "$YT" retro reversals --state-dir "$WORK/state" --repo "$WORK/repo" --today 2026-12-06 --json "$WORK/rev.json")"
check "推奨採用率・7日未満除外・番号前方一致の非誤爆・Revert PR の自己非撤回・Slack 項目の post 分類・破損行耐性が正確" \
  "$(jq -r '"\(.overall.withRecommendation)-\(.overall.adopted)-\(.overall.maturedAdopted)-\(.immatureAdoptedExcluded)-\(.overall.reversed)-\(.ambiguousCandidates | length)-\(.byCategory.post.adopted)"' "$WORK/rev.json")" "7-6-5-1-1-1-1"

# --repo も --prs-json も無く --no-auto-repo 指定時は撤回率を 0% に偽装せず unknown (reversalVerified=false) を返すこと
no_repo_md="$(python3 -B "$YT" retro reversals --state-dir "$WORK/state" --no-auto-repo --today 2026-12-06 --json "$WORK/norepo.json")"
check "--repo / --prs-json 未指定（--no-auto-repo）時は撤回率を 0% とせず unknown（reversalVerified=false）にする" \
  "$(jq -r '"\(.reversalVerified)-\(.overall.reversalRate)"' "$WORK/norepo.json")-$(grep -c 'unknown' <<<"$no_repo_md" | awk '{print ($1>=2)?"ok":"ng"}')" "false-null-ok"

# 撤回の原因: 確定撤回と曖昧候補に人が付けた原因を各項目にだけ残して件数は出さず、未知の ID と分類外の値は rc=2 で拒否する
python3 -B "$YT" retro reversals --state-dir "$WORK/state" --repo "$WORK/repo" --today 2026-12-06 --json "$WORK/cause.json" \
  --cause "pr-acme-app-10=判断ミス" --cause "issue-PAY-200=状況変化" >/dev/null
python3 -B "$YT" retro reversals --state-dir "$WORK/state" --repo "$WORK/repo" --today 2026-12-06 --cause "no-such-id=材料ミス" >/dev/null 2>&1
rc_unknown=$?
python3 -B "$YT" retro reversals --state-dir "$WORK/state" --repo "$WORK/repo" --today 2026-12-06 --cause "pr-acme-app-10=たぶん" >/dev/null 2>&1
rc_badval=$?
check "--cause の原因を項目にだけ残し、件数を出さず、未知の ID・分類外の値を拒否する" \
  "$(jq -r '"\(.confirmedReversals[0].cause)-\(.ambiguousCandidates[0].cause)-\(has("reversalCauses"))"' "$WORK/cause.json")-$(jq -r '.confirmedReversals[0] | has("cause")' "$WORK/rev.json")-${rc_unknown}-${rc_badval}" \
  "judgment-circumstance-false-false-2-2"

# 3. profile.md の撤回判定ウィンドウ（例: 14日）を読むこと
printf '# profile\n- 撤回判定ウィンドウ: 14日\n' >"$WORK/profile.md"
python3 -B "$YT" retro reversals --state-dir "$WORK/state" --repo "$WORK/repo" --profile "$WORK/profile.md" --today 2026-12-04 --json "$WORK/rev14.json" >/dev/null
check "profile.md の撤回判定ウィンドウ（14日）を読み、14日未満の返事を分母除外する" \
  "$(jq -r '"\(.windowDays)-\(.overall.maturedAdopted)-\(.immatureAdoptedExcluded)"' "$WORK/rev14.json")" "14-2-4"

# 4. decisions-*.jsonl から自動読み込みし、空/不在時は rc=2 で拒否する
python3 -B "$YT" retro reversals --state-dir "$WORK/empty-dec" >/dev/null 2>&1
rc_empty_dec=$?
mkdir -p "$WORK/dec-auto"
cat >"$WORK/dec-auto/decisions-2026-12.jsonl" <<'EOF'
{"id":"issue-AUTO-1","repliedAt":"2026-12-01T09:00:00Z","reply":"A","recommended":"A","adopted":true,"url":"","work":"AUTO-1","title":"old"}
{"id":"issue-AUTO-2","repliedAt":"2026-12-05T09:00:00Z","reply":"B","recommended":"B","adopted":true,"url":"","work":"AUTO-2","title":"new"}
EOF
python3 -B "$YT" retro reversals --state-dir "$WORK/dec-auto" --no-auto-repo --since 2026-12-05 --today 2026-12-10 --json "$WORK/dec_rev.json" >/dev/null
check "decisions-*.jsonl を自動読み込みし、--since で絞り込み、空なら rc=2 を返す" \
  "${rc_empty_dec}-$(jq -r '"\(.overall.totalReplies)-\(.overall.adopted)"' "$WORK/dec_rev.json")" "2-1-1"

# 5. 非コード n/a（全体分母から除外）・deferred 並記・7日未満の早期確定 revert・同一 ID 再返事の検出
printf 'e\n' >"$WORK/repo/a.txt"
git -C "$WORK/repo" add a.txt
GIT_AUTHOR_DATE="2026-12-05T10:00:00Z" GIT_COMMITTER_DATE="2026-12-05T10:00:00Z" git -C "$WORK/repo" commit -q --no-gpg-sign -m "Revert \"early bad PR #99\""
mkdir -p "$WORK/ext-state"
cat >"$WORK/ext-state/decisions-2026-11.jsonl" <<'EOF'
{"id":"pr-acme-app-10","repliedAt":"2026-11-20T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/10","work":"","title":"PR #10","detail":"おすすめ: マージする"}
{"id":"pr-acme-app-99","repliedAt":"2026-12-04T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/99","work":"","title":"PR #99（7日未満早期revert）","detail":"おすすめ: マージする"}
{"id":"slack-C01-1","repliedAt":"2026-11-20T10:00:00Z","reply":"投稿する","recommended":"投稿する","adopted":true,"url":"https://example.com/slack/1","work":"","title":"Slack報告","detail":"おすすめ: 投稿する"}
{"id":"slack-C01-1","repliedAt":"2026-11-22T10:00:00Z","reply":"やらない","recommended":"","adopted":false,"url":"https://example.com/slack/1","work":"","title":"Slack報告","detail":""}
EOF
ext_md="$(python3 -B "$YT" retro reversals --state-dir "$WORK/ext-state" --repo "$WORK/repo" --today 2026-12-06 --json "$WORK/ext.json")"
check "非コード n/a・分母厳格化(observableMatured=1)・deferred並記・早期確定revert=1・同一ID再返事=1が正確" \
  "$(jq -r '[.overall.observableMatured, .overall.reversed, .overall.earlyReversed, .overall.deferred, .byCategory.post.nonCodeCategory, (.earlyConfirmedReversals|length), (.reopenedOrChangedCandidates|length)] | join("|")' "$WORK/ext.json")|$(grep -c 'n/a（非コード）' <<<"$ext_md")" \
  "1|1|1|1|true|1|1|1"

# 6. Issue#144: --repo 取得失敗で 0.0% を出さない・未マージ revert PR は確定扱いにしない・2 文字 work の部分一致誤撤回防止・--profile 既定読込
mkdir -p "$WORK/not-a-git-repo" "$WORK/def-cfg" "$WORK/work2-state"
printf '# profile\n- 撤回判定ウィンドウ: 14日\n' >"$WORK/def-cfg/profile.md"
cat >"$WORK/prs-open.json" <<'EOF'
[
  {"url":"https://github.com/acme/app/pull/200","title":"Revert PR #10","body":"https://github.com/acme/app/pull/10","createdAt":"2026-11-22T00:00:00Z","state":"OPEN"}
]
EOF
cat >"$WORK/work2-state/decisions-2026-11.jsonl" <<'EOF'
{"id":"pr-acme-app-10","repliedAt":"2026-11-20T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/10","work":"ui","title":"PR #10","detail":"おすすめ: マージする"}
EOF
bad_repo_md="$(YOUR_TURN_CONFIG_DIR="$WORK/def-cfg" python3 -B "$YT" retro reversals --state-dir "$WORK/work2-state" --repo "$WORK/not-a-git-repo" --today 2026-12-10 --json "$WORK/bad_repo.json")"
check "Issue#144: 非 git --repo は reversalVerified=false・reversalRate=null・failedRepos 記録・既定 profile.md の 14 日を読む" \
  "$(jq -r '[.reversalVerified, (.reversalRate // "null"), (.failedRepos|length), .windowDays] | join("|")' "$WORK/bad_repo.json")|$(grep -c '履歴取得に失敗' <<<"$bad_repo_md")" \
  "false|null|1|14|1"

python3 -B "$YT" retro reversals --state-dir "$WORK/work2-state" --prs-json "$WORK/prs-open.json" --today 2026-12-10 --json "$WORK/open_pr.json" >/dev/null
check "Issue#144: 未マージ(OPEN) revert PR は確定撤回にせず曖昧候補へ落とす" \
  "$(jq -r '[(.confirmedReversals|length), (.ambiguousCandidates|length)] | join("|")' "$WORK/open_pr.json")" \
  "0|1"

# 2 文字 work="ui" が無関係なコミット "Revert build" に部分一致して誤撤回しない
mkdir -p "$WORK/repo-ui"
git -C "$WORK/repo-ui" init -q
git -C "$WORK/repo-ui" config user.email "t@example.com"
git -C "$WORK/repo-ui" config user.name "t"
git -C "$WORK/repo-ui" remote add origin "https://github.com/acme/app.git"
printf 'x\n' >"$WORK/repo-ui/x.txt"
git -C "$WORK/repo-ui" add x.txt
GIT_AUTHOR_DATE="2026-11-22T09:00:00Z" GIT_COMMITTER_DATE="2026-11-22T09:00:00Z" git -C "$WORK/repo-ui" commit -q --no-gpg-sign -m "Revert build script"
python3 -B "$YT" retro reversals --state-dir "$WORK/work2-state" --repo "$WORK/repo-ui" --today 2026-12-10 --json "$WORK/ui_work.json" >/dev/null
check "Issue#144: 2 文字 work='ui' が 'build' の部分一致で誤撤回にならない" \
  "$(jq -r '.confirmedReversals | length' "$WORK/ui_work.json")" "0"

# Step 1: --auto-repo（gh api モック）による自動リポ解決と、--since 直近ウィンドウ時の直前成熟コホート自動補完
MOCK_BIN="$WORK/mock-bin"
mkdir -p "$MOCK_BIN" "$WORK/mc-state"
cat >"$MOCK_BIN/gh" <<'EOF'
#!/bin/sh
if [ "$1" = "api" ]; then
  cat <<'JSON'
[
  {"sha": "deadbeef12345678", "commit": {"committer": {"date": "2026-12-03T10:00:00Z"}, "message": "Revert \"fix #99\" (#101)"}}
]
JSON
  exit 0
fi
exit 1
EOF
chmod +x "$MOCK_BIN/gh"
cat >"$WORK/mc-state/decisions-2026-12.jsonl" <<'EOF'
{"id":"pr-acme-app-99","repliedAt":"2026-12-02T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/99","work":"","title":"PR #99","choices":["マージする","やめる"],"detail":"おすすめ: マージする","schemaVersion":2}
{"id":"pr-acme-app-105","repliedAt":"2026-12-10T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/105","work":"","title":"PR #105","choices":["マージする","やめる"],"detail":"おすすめ: マージする","schemaVersion":2}
EOF
mc_md="$(PATH="$MOCK_BIN:$PATH" python3 -B "$YT" retro reversals --state-dir "$WORK/mc-state" --since 2026-12-06 --today 2026-12-12 --json "$WORK/mc.json")"
check "Step1: 自動リポ解決（gh api）と直前成熟コホート（[today-2W+1, today-W]）の確定撤回率を補完表示する" \
  "$(jq -r '[.reversalVerified, (.autoResolvedRepos|join(",")), .matureCohort.from, .matureCohort.to, .matureCohort.maturedAdopted, .matureCohort.observableMatured, .matureCohort.reversed, .matureCohort.reversalRate] | join("|")' "$WORK/mc.json")|$(grep -c '直前成熟コホート' <<<"$mc_md")" \
  "true|acme/app|2026-11-29|2026-12-05|1|1|1|1.0|1"

# Step 1 回帰: 100件上限打ち切りリポは最古コミットより前の返事を偽0%にせず未検証（observableMatured=0）に落とす
MOCK_TRUNC="$WORK/mock-trunc"
mkdir -p "$MOCK_TRUNC"
cat >"$MOCK_TRUNC/gh" <<'EOF'
#!/bin/sh
if [ "$1" = "api" ]; then
  python3 -c 'import json; print(json.dumps([{"sha": f"{i:012x}", "commit": {"committer": {"date": "2026-12-10T12:00:00Z"}, "message": f"chore: {i}"}} for i in range(100)]))'
  exit 0
fi
exit 1
EOF
chmod +x "$MOCK_TRUNC/gh"
PATH="$MOCK_TRUNC:$PATH" python3 -B "$YT" retro reversals --state-dir "$WORK/mc-state" --since 2026-12-06 --today 2026-12-12 --json "$WORK/mc-trunc.json" >/dev/null
check "Step1: 100件上限打ち切り時は最古コミットより前の成熟返事を分母外(observableMatured=0)・unverifiedReposに落とす" \
  "$(jq -r '[.matureCohort.observableMatured, (.matureCohort.reversalRate // "null"), (.unverifiedRepos|join(","))] | join("|")' "$WORK/mc-trunc.json")" \
  "0|null|acme/app"

# v3.3.18 回帰: PR URL がないコード採用案件（課題 URL のみ）は検証可能分母（earlyObservable）に混入させない
mkdir -p "$WORK/nopr-state"
cat >"$WORK/nopr-state/decisions-2026-12.jsonl" <<'EOF'
{"id":"pr-acme-app-99","repliedAt":"2026-12-02T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/99","work":"","title":"PR #99","choices":["マージする","やめる"],"detail":"おすすめ: マージする","schemaVersion":2}
{"id":"pr-acme-app-105","repliedAt":"2026-12-10T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/105","work":"","title":"PR #105","choices":["マージする","やめる"],"detail":"おすすめ: マージする","schemaVersion":2}
{"id":"issue-TASK-99","repliedAt":"2026-12-10T10:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://example.com/issue/TASK-99","work":"","title":"PRマージ TASK-99","choices":["マージする","やめる"],"detail":"おすすめ: マージする","schemaVersion":2}
EOF
PATH="$MOCK_BIN:$PATH" python3 -B "$YT" retro reversals --state-dir "$WORK/nopr-state" --since 2026-12-06 --auto-repo --today 2026-12-12 --json "$WORK/no-prurl.json" >/dev/null
check "v3.3.18: PR URL 不在のコード採用案件は earlyObservable 分母に入れず、--since で matureCohort も補完する" \
  "$(jq -r '[.earlyObservable, .matureCohort.maturedAdopted] | join("|")' "$WORK/no-prurl.json")" \
  "1|1"

# v3.3.19 回帰: collect_gh_commits が 2 ページ目を辿って古い revert コミットを検出し、途中打切にならないこと
MOCK_PAGE="$WORK/mock-page"
mkdir -p "$MOCK_PAGE"
cat >"$MOCK_PAGE/gh" <<'EOF'
#!/bin/sh
if [ "$1" = "api" ]; then
  case "$2" in
    *"page=2"*)
      printf '[{"sha":"beef00001234","commit":{"committer":{"date":"2026-12-03T10:00:00Z"},"message":"Revert \\"fix #99\\" (#101)"}}]\n'
      exit 0
      ;;
    *)
      python3 -c 'import json; print(json.dumps([{"sha": f"{i:012x}", "commit": {"committer": {"date": "2026-12-10T12:00:00Z"}, "message": f"chore: {i}"}} for i in range(100)]))'
      exit 0
      ;;
  esac
fi
exit 1
EOF
chmod +x "$MOCK_PAGE/gh"
PATH="$MOCK_PAGE:$PATH" python3 -B "$YT" retro reversals --state-dir "$WORK/mc-state" --since 2026-12-06 --today 2026-12-12 --json "$WORK/mc-page.json" >/dev/null
check "v3.3.19: collect_gh_commits がページネーションで 2 ページ目の revert を拾い unverifiedRepos に入らない" \
  "$(jq -r '[.matureCohort.observableMatured, .matureCohort.reversed, (.unverifiedRepos|length)] | join("|")' "$WORK/mc-page.json")" \
  "1|1|0"

# v3.3.20 回帰: detail 内の一意な PR URL を解決し、PR URL 不在のコード採用件数は unverifiedNoPrRef に明示計上する
mkdir -p "$WORK/dpr-state"
cat >"$WORK/dpr-state/decisions-2026-12.jsonl" <<'EOF'
{"id":"issue-TASK-10","repliedAt":"2026-12-10T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://example.com/issue/TASK-10","work":"","title":"PRマージ TASK-10","choices":["マージする","やめる"],"detail":"おすすめ: マージする\n対象: https://github.com/acme/app/pull/110","schemaVersion":2}
{"id":"issue-TASK-12","repliedAt":"2026-12-10T09:30:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://example.com/issue/TASK-12","work":"","title":"PRマージ TASK-12","choices":["マージする","やめる"],"links":["https://github.com/acme/app/pull/112"],"detail":"おすすめ: マージする","schemaVersion":2}
{"id":"issue-TASK-11","repliedAt":"2026-12-10T10:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://example.com/issue/TASK-11","work":"","title":"PRマージ TASK-11","choices":["マージする","やめる"],"detail":"おすすめ: マージする","schemaVersion":2}
EOF
dpr_md="$(PATH="$MOCK_BIN:$PATH" python3 -B "$YT" retro reversals --state-dir "$WORK/dpr-state" --since 2026-12-06 --auto-repo --today 2026-12-12 --json "$WORK/dpr.json")"
check "v3.3.20: detail/links 内の一意 PR URL を解決して earlyObservable に計上し、PR URL 不在件数は unverifiedNoPrRef に明示する" \
  "$(jq -r '[.earlyObservable, .unverifiedNoPrRef] | join("|")' "$WORK/dpr.json")|$(grep -c 'PR URL 未紐付けのため検証対象外のコード採用: 1 件' <<<"$dpr_md")" \
  "2|1|1"
check "v3.4.0 (#169): retro reversals が JSON の since と Markdown 見出しの開始日を明示する" \
  "$(jq -r '.since' "$WORK/dpr.json")|$(grep -c '開始日: 2026-12-06' <<<"$dpr_md")" \
  "2026-12-06|1"

# v5.0.3 回帰: matureCohort の確定撤回項目に --cause を付けられ、test: cover revert behavior (#105) は誤確定しない
MOCK_V503="$WORK/mock-v503"
mkdir -p "$MOCK_V503" "$WORK/v503-rev-state"
cat >"$MOCK_V503/gh" <<'EOF'
#!/bin/sh
if [ "$1" = "api" ]; then
  printf '[{"sha":"aa11","commit":{"committer":{"date":"2026-12-04T10:00:00Z"},"message":"chore: revert \\"feat #99\\" (#102)"}},{"sha":"bb22","commit":{"committer":{"date":"2026-12-11T10:00:00Z"},"message":"test: cover revert behavior (#105)"}}]\n'
  exit 0
fi
exit 1
EOF
chmod +x "$MOCK_V503/gh"
cat >"$WORK/v503-rev-state/decisions-2026-12.jsonl" <<'EOF'
{"id":"pr-acme-app-99","repliedAt":"2026-12-01T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/99","work":"","title":"PR #99","choices":["マージする","やめる"],"detail":"おすすめ: マージする","schemaVersion":2}
{"id":"pr-acme-app-105","repliedAt":"2026-12-10T09:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/105","work":"","title":"PR #105","choices":["マージする","やめる"],"detail":"おすすめ: マージする","schemaVersion":2}
EOF
PATH="$MOCK_V503:$PATH" python3 -B "$YT" retro reversals --state-dir "$WORK/v503-rev-state" --since 2026-12-06 --today 2026-12-12 --cause "pr-acme-app-99=判断ミス" --json "$WORK/v503-rev.json" >/dev/null
check "v5.0.3: matureCohort の確定撤回 ID に --cause を指定でき、test: cover revert behavior (#105) は早期撤回に誤算入しない" \
  "$(jq -r '[(.earlyConfirmedReversals | length), .matureCohort.confirmedReversals[0].cause] | join("|")' "$WORK/v503-rev.json")" \
  "0|judgment"

exit "$FAILED"
