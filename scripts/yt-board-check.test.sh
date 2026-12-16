#!/bin/bash
#
# board-check.py のテスト。gh を偽物に差し替え、ボードの項目とメモを置いて、出力を確かめる。
#   bash scripts/yt-board-check.test.sh
set -u
unset CDPATH

YT="$(cd "$(dirname "$0")" && pwd)/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export YOUR_TURN_STATE_DIR="$WORK/state"
FAILED=0
check() {
  if grep -qF -- "$3" <<<"$2"; then r=yes; else r=no; fi
  if [ "$r" = "$4" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want $4: $3"; echo "$2" | sed 's/^/  got: /'; FAILED=1; fi
}

mkdir -p "$WORK/bin" "$WORK/fx" "$WORK/board/items" "$WORK/notes/archive"
cat >"$WORK/bin/gh" <<'EOF'
#!/bin/bash
fx="$GH_FIXTURES"
case "$1 $2" in
  "api user") echo me; exit 0 ;;
  "search prs")
    case "$3" in
      --author=@me) cat "$fx/mine.json" ;;
      --review-requested=@me) cat "$fx/requested.json" ;;
    esac
    exit 0 ;;
  "pr checks")
    prnum="$3"; repo=""
    for ((i=4; i<=$#; i++)); do
      if [ "${!i}" = "-R" ]; then
        j=$((i+1)); repo="${!j}"
      fi
    done
    f="$fx/checks_$(echo "$repo" | tr / _)_${prnum}.json"
    [ -f "$f" ] || exit 1
    cat "$f"; exit 0 ;;
esac
if [ "$1" = api ]; then
  path="${2%%\?*}"; f="$fx/$(echo "$path" | tr / _).json"
  [ -f "$f" ] || exit 1
  jq -r "${@: -1}" "$f"; exit 0
fi
exit 1
EOF
chmod +x "$WORK/bin/gh"
export PATH="$WORK/bin:$PATH" GH_FIXTURES="$WORK/fx"

U=https://github.com/o/r/pull
echo "[{\"url\":\"$U/1\",\"title\":\"owner-repo ID で載っている\"},{\"url\":\"$U/2\",\"title\":\"URL で載っている\"},{\"url\":\"$U/3\",\"title\":\"載っていない\"},{\"url\":\"$U/4\",\"title\":\"旧 pr-repo-num ID で載っている\"}]" >"$WORK/fx/mine.json"
echo "[{\"url\":\"$U/20\",\"title\":\"#2 の URL に前方一致するだけ\"}]" >"$WORK/fx/requested.json"

cat >"$WORK/board/items/pr-o-r-1.json" <<EOF
{"column":"you","title":"a"}
EOF
cat >"$WORK/board/items/pr-r-4.json" <<EOF
{"data":{"column":"you","title":"legacy id"}}
EOF
cat >"$WORK/board/items/issue-EX-10.json" <<EOF
{"column":"waiting","links":["$U/2"],"updatedAt":"2026-12-01T00:00:00Z","detail":"EX-11 と o/r#42 も見る。PR は $U/5"}
EOF
cat >"$WORK/board/items/issue-o-r-43.json" <<EOF
{"column":"you","title":"GitHub Issue ID"}
EOF
cat >"$WORK/board/items/note-alpha.json" <<EOF
{"column":"you"}
EOF
cat >"$WORK/board/items/x.json" <<EOF
{"column":"waiting","links":[{"label":"PR","url":"$U/6"}],"updatedAt":"2026-12-01T00:00:00Z"}
EOF

printf '%s\n' \
  "EX-10 ID で載っている" \
  "EX-11 本文に載っている" \
  "EX-1 載っていない（EX-10・11 の前方一致）" \
  "o/r#42 本文に載っている GitHub Issue" \
  "o/r#43 ID で載っている GitHub Issue" \
  "o/r#4 載っていない GitHub Issue（#42・43 の前方一致）" >"$WORK/issues.txt"

cat >"$WORK/notes/alpha.md" <<'EOF'
## 次にすること
- [ ] 同じ文書の項目がある
EOF
cat >"$WORK/notes/beta.md" <<'EOF'
# ベータ

## 次にすること

- [x] 付いている
- [ ] 載っていない
- [ ] 項目 x にある
- [ ] EX-10 で進める

## ほかの節
- [ ] 次にすることの外
EOF
cat >"$WORK/notes/archive/gamma.md" <<'EOF'
## 次にすること
- [ ] archive の中
EOF

out="$(python3 -B "$YT" check missing --board "$WORK/board" --issues "$WORK/issues.txt" --notes "$WORK/notes")"
check "PR: ID が pr-<owner>-<repo>-<番号> なら載っている" "$out" "$U/1 " no
check "PR: 旧 ID pr-<repo>-<番号>（data ラップ含む）でも載っている" "$out" "$U/4 " no
check "PR: links に URL があれば載っている" "$out" "$U/2 " no
check "PR: どこにも無ければ挙げる" "$out" "自分の開いている PR: $U/3 載っていない" yes
check "PR: URL の前方一致では載っていると見なさない" "$out" "レビューを頼まれた PR: $U/20" yes
check "Issue: ID が issue-<ID> なら載っている" "$out" "EX-10 ID で" no
check "Issue: 項目の本文にあれば載っている" "$out" "EX-11 本文" no
check "Issue: ID の前方一致では載っていると見なさない" "$out" "担当 Issue: EX-1 載っていない" yes
check "GitHub Issue: 本文に owner/repo#番号 があれば載っている" "$out" "o/r#42" no
check "GitHub Issue: issue-owner-repo-番号 の ID があれば載っている" "$out" "o/r#43" no
check "GitHub Issue: 番号の前方一致では載っていると見なさない" "$out" "担当 Issue: o/r#4 載っていない" yes
check "メモ: 同じ文書の項目があれば載っている" "$out" "同じ文書の項目がある" no
check "メモ: どこにも無ければ挙げる" "$out" "beta.md:6 載っていない" yes
check "メモ: 付いている項目は見ない" "$out" "付いている" no
check "メモ: 行に書いた項目の ID がボードにあれば載っている" "$out" "項目 x にある" no
check "メモ: 行に書いた Issue がボードにあれば載っている" "$out" "EX-10 で進める" no
check "メモ: 次にすることの外は見ない" "$out" "次にすることの外" no
check "メモ: archive の中は見ない" "$out" "archive の中" no

out="$(python3 -B "$YT" check missing --board "$WORK/board")"
check "Issue を渡さなければ、見ていないと出す" "$out" "Issue（--issues が無いので見ていない）" yes

cat >"$WORK/fx/repos_o_r_pulls_2_reviews.json" <<'EOF'
[{"user":{"login":"alice","type":"User"},"submitted_at":"2026-12-01T01:00:00Z","state":"APPROVED","html_url":"https://h/r1"},
 {"user":{"login":"coderabbitai[bot]","type":"Bot"},"submitted_at":"2026-12-01T02:00:00Z","state":"COMMENTED","html_url":"https://h/r2"},
 {"user":{"login":"me","type":"User"},"submitted_at":"2026-12-01T02:00:00Z","state":"COMMENTED","html_url":"https://h/r3"},
 {"user":{"login":"bob","type":"User"},"submitted_at":"2026-11-30T00:00:00Z","state":"APPROVED","html_url":"https://h/r4"}]
EOF
echo '[]' >"$WORK/fx/repos_o_r_pulls_2_comments.json"
echo '[{"user":{"login":"carol","type":"User"},"created_at":"2026-12-01T03:00:00Z","html_url":"https://h/c1"},{"user":null,"created_at":"2026-12-01T03:30:00Z","html_url":"https://h/c2"}]' >"$WORK/fx/repos_o_r_issues_2_comments.json"
for f in pulls_5_reviews pulls_5_comments issues_5_comments; do echo '[]' >"$WORK/fx/repos_o_r_$f.json"; done
cat >"$WORK/board/items/pr-o-r-5.json" <<EOF
{"column":"waiting","waitFor":"$U/5 のレビュー","links":["$U/2"],"updatedAt":"2026-12-01T00:00:00"}
EOF

out="$(python3 -B "$YT" check woken --board "$WORK/board")"
check "待ち: updatedAt より後の人の approve を挙げる" "$out" "issue-EX-10: $U/2 review alice APPROVED" yes
check "待ち: 人の PR コメントを挙げる" "$out" "pr-comment carol" yes
check "待ち: 削除されたユーザー（user: null）でも落ちずに ghost として挙げる" "$out" "pr-comment ghost" yes
check "待ち: waitFor に PR がある項目は links の別 PR の動きで起こさない（タイムゾーン無し updatedAt も可）" "$out" "pr-o-r-5" no
check "待ち: bot は挙げない" "$out" "coderabbitai" no
check "待ち: 自分は挙げない" "$out" "https://h/r3" no
check "待ち: updatedAt より前は挙げない" "$out" "bob" no
check "待ち: 読めない PR は取得できなかったものに出す" "$out" "x の $U/6" yes
check "待ち: 待ちでない項目の PR は見ない" "$out" "pr-o-r-1" no

mkdir -p "$WORK/board2/items"
echo '{"column":"waiting","waitFor":"https://github.com/o/r/pull/7 がマージされる","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/pr-o-r-7.json"
echo '{"column":"waiting","url":"https://github.com/o/r/pull/8","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/pr-o-r-8.json"
echo '{"column":"waiting","url":"https://github.com/o/r/pull/9","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/pr-o-r-9.json"
echo '{"column":"you","url":"https://github.com/o/r/pull/10","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/pr-o-r-10.json"
echo '{"column":"waiting","url":"https://github.com/o/r/pull/11","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/pr-o-r-11.json"
echo '{"state":"closed","merged_at":"2026-12-02T01:00:00Z","html_url":"https://github.com/o/r/pull/7"}' >"$WORK/fx/repos_o_r_pulls_7.json"
echo '{"state":"closed","merged_at":null,"html_url":"https://github.com/o/r/pull/8"}' >"$WORK/fx/repos_o_r_pulls_8.json"
echo '{"state":"open","merged_at":null,"html_url":"https://github.com/o/r/pull/9"}' >"$WORK/fx/repos_o_r_pulls_9.json"
echo '{"state":"closed","merged_at":"2026-12-02T01:00:00Z","html_url":"https://github.com/o/r/pull/10"}' >"$WORK/fx/repos_o_r_pulls_10.json"

echo '{"column":"waiting","waitFor":"2026-12-01 の開発フロー改善の MTG で決まる","updatedAt":"2026-11-30T00:00:00Z"}' >"$WORK/board2/items/note-mtg.json"
echo '{"column":"waiting","waitFor":"2026-11-30 か 2026-12-09 の振り返り","updatedAt":"2026-11-30T00:00:00Z"}' >"$WORK/board2/items/note-retro.json"
echo '{"column":"waiting","waitFor":"https://github.com/o/r/pull/17 が approve される","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/pr-o-r-17.json"
echo '{"column":"waiting","waitFor":"https://github.com/o/r/pull/18 のレビュー","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/pr-o-r-18.json"
echo '{"column":"waiting","waitFor":"https://github.com/o/r/pull/19 の CI","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/pr-o-r-19.json"
echo '{"state":"open","merged_at":null,"requested_reviewers":[],"requested_teams":[]}' >"$WORK/fx/repos_o_r_pulls_17.json"
echo '{"state":"open","merged_at":null,"requested_reviewers":[{"login":"alice"}],"requested_teams":[]}' >"$WORK/fx/repos_o_r_pulls_18.json"
echo '{"state":"open","merged_at":null,"requested_reviewers":[],"requested_teams":[]}' >"$WORK/fx/repos_o_r_pulls_19.json"
echo '{"column":"waiting","waitFor":"https://github.com/o/r/pull/20 の CodeRabbit の承認","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/pr-o-r-20.json"
echo '{"state":"open","merged_at":null,"requested_reviewers":[],"requested_teams":[]}' >"$WORK/fx/repos_o_r_pulls_20.json"
echo '{"column":"waiting","waitFor":"bot の指摘を直したあと https://github.com/o/r/pull/21 の人のレビュー","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/pr-o-r-21.json"
echo '{"state":"open","merged_at":null,"requested_reviewers":[],"requested_teams":[]}' >"$WORK/fx/repos_o_r_pulls_21.json"
echo '{"column":"waiting","waitFor":"CodeRabbit の指摘対応後に https://github.com/o/r/pull/22 の alice のレビュー","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/pr-o-r-22.json"
echo '{"state":"open","merged_at":null,"requested_reviewers":[],"requested_teams":[]}' >"$WORK/fx/repos_o_r_pulls_22.json"
echo '{"column":"waiting","waitFor":"https://github.com/o/r/pull/23 の bot のレビューと人のレビュー","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/pr-o-r-23.json"
echo '{"state":"open","merged_at":null,"requested_reviewers":[],"requested_teams":[]}' >"$WORK/fx/repos_o_r_pulls_23.json"

echo '{"column":"waiting","waitFor":"https://github.com/o/r/pull/9 がマージされる","links":["https://github.com/o/r/pull/7"],"detail":"前の PR: https://github.com/o/r/pull/8","updatedAt":"2026-12-01T00:00:00Z"}' >"$WORK/board2/items/issue-EX-245.json"
out="$(python3 -B "$YT" check done --board "$WORK/board2" --today 2026-12-02)"
check "済んだ待ち: 日付を過ぎた会議の待ちを挙げる" "$out" "note-mtg: 2026-12-01 を過ぎた" yes
check "済んだ待ち: まだ来ていない日付がある待ちは挙げない" "$out" "note-retro" no
check "済んだ待ち: レビューの依頼先が無いレビュー待ちを挙げる" "$out" "pr-o-r-17: $U/17 にレビューの依頼先が無い" yes
check "済んだ待ち: 依頼先のあるレビュー待ちは挙げない" "$out" "pr-o-r-18" no
check "済んだ待ち: レビューでない待ちは依頼先を見ない" "$out" "pr-o-r-19" no
check "済んだ待ち: bot のレビューを待つ項目は依頼先を見ない" "$out" "pr-o-r-20" no
check "済んだ待ち: bot の指摘対応後の人のレビュー待ちで依頼先が無ければ挙げる" "$out" "pr-o-r-21: $U/21 にレビューの依頼先が無い" yes
check "済んだ待ち: CodeRabbit の指摘対応後の個人レビュー待ちで依頼先が無ければ挙げる" "$out" "pr-o-r-22: $U/22 にレビューの依頼先が無い" yes
check "済んだ待ち: bot のレビューと人のレビューの両方を待つ項目で依頼先が無ければ挙げる" "$out" "pr-o-r-23: $U/23 にレビューの依頼先が無い" yes
check "済んだ待ち: links と detail だけにあるマージ済みの PR では挙げない" "$out" "issue-EX-245" no
check "済んだ待ち: マージされた PR の待ちを挙げる" "$out" "pr-o-r-7: $U/7 merged 2026-12-02T01:00:00Z" yes
check "済んだ待ち: マージせずに閉じた PR の待ちを挙げる" "$out" "pr-o-r-8: $U/8 closed" yes
check "済んだ待ち: 開いている PR の待ちは挙げない" "$out" "pr-o-r-9" no
check "済んだ待ち: 待ちでない項目は見ない" "$out" "pr-o-r-10" no
check "済んだ待ち: 読めない PR は取得できなかったものに出す" "$out" "pr-o-r-11 の $U/11" yes

# W2 + W3: 収集レシートの未確認発生源と、計測日到来・retro 未実施の検出
mkdir -p "$WORK/board3/items"
cat >"$WORK/board3/items/_receipt.json" <<'EOF'
{"sources":[{"name":"GitHub PRs","status":"ok","found":1,"placed":1},{"name":"Slack","status":"unverified","found":0,"placed":0,"reason":"認証切れ"}]}
EOF
cat >"$WORK/board3/items/wait-retro-due.json" <<'EOF'
{"column":"waiting","ask":"新ナッジ確認（旧スキル名互換）","waitFor":"2026-12-01 に flow-retro を実施"}
EOF
cat >"$WORK/board3/items/wait-retro-new.json" <<'EOF'
{"column":"waiting","ask":"新ナッジ確認（新スキル名）","waitFor":"2026-12-01 に retro を実施"}
EOF
cat >"$WORK/board3/items/wait-retro-future.json" <<'EOF'
{"column":"waiting","ask":"将来の振り返り","waitFor":"2026-12-20 に retro を実施"}
EOF
cat >"$WORK/board3/items/wait-normal-mtg.json" <<'EOF'
{"column":"waiting","ask":"認証の仕組みを相談する MTG","waitFor":"2026-12-01 の定例 MTG"}
EOF
echo '[]' >"$WORK/fx/search_prs_--author=@me_--state=open_-L_100_--json_url,title.json"
echo '[]' >"$WORK/fx/search_prs_--review-requested=@me_--state=open_-L_100_--json_url,title.json"
: >"$WORK/empty-issues.txt"
out_w23="$(python3 -B "$YT" check missing --board "$WORK/board3" --issues "$WORK/empty-issues.txt" --expected-sources "github,Slack,Linear" --today 2026-12-06)"
check "エイリアス正規化で github が GitHub PRs レシートと一致する" "$out_w23" "未確認の発生源: github" no
check "未確認の発生源（Slack 認証切れ）を missing と取得失敗に浮上させる" "$out_w23" "未確認の発生源: Slack（認証切れ）" yes
check "期待発生源でレシート未記録のもの（Linear）を未確認として浮上させる" "$out_w23" "未確認の発生源: Linear（収集レシートに記録なし）" yes
check "計測日到来の retro 未実施項目（旧名 flow-retro 互換）を missing に混ぜる" "$out_w23" "計測日到来（retro 未実施）: wait-retro-due (2026-12-01" yes
check "計測日到来の retro 未実施項目（新名 retro）を missing に混ぜる" "$out_w23" "計測日到来（retro 未実施）: wait-retro-new (2026-12-01" yes
check "通常の『仕組み』を含む会議待ちを retro 未実施と誤判定しない" "$out_w23" "wait-normal-mtg" no
check "まだ計測日が来ていない項目は missing に出さない" "$out_w23" "wait-retro-future" no

# retro-state.json の型不正でも落ちず、last_retro_at だけでは解消せず、retro summary --update-cursor（last_run_at）で解消すること
mkdir -p "$YOUR_TURN_STATE_DIR"
printf '[1]\n' >"$YOUR_TURN_STATE_DIR/retro-state.json"
out_w23_bad="$(python3 -B "$YT" check missing --board "$WORK/board3" --issues "$WORK/empty-issues.txt" --expected-sources "github" --today 2026-12-06)"
check "retro-state.json が非辞書 JSON でも落ちずに未実施を出す" "$out_w23_bad" "wait-retro-due" yes

printf '{"last_retro_at":"2026-12-06T00:00:00Z","summarized_keys":[]}\n' >"$YOUR_TURN_STATE_DIR/retro-state.json"
out_w23_cursor_only="$(python3 -B "$YT" check missing --board "$WORK/board3" --issues "$WORK/empty-issues.txt" --expected-sources "github" --today 2026-12-06)"
check "last_retro_at（返事カーソル）だけでは未実施の計測日を消さない" "$out_w23_cursor_only" "wait-retro-due" yes

rm -f "$YOUR_TURN_STATE_DIR/retro-state.json"
python3 -B "$YT" retro summary --state-dir "$YOUR_TURN_STATE_DIR" --update-cursor >/dev/null
out_w23_done="$(python3 -B "$YT" check missing --board "$WORK/board3" --issues "$WORK/empty-issues.txt" --expected-sources "github" --today 2099-12-31)"
check "yt retro summary --update-cursor 実行後（last_run_at 記録後）は計測済みとして未実施を出さない" "$out_w23_done" "wait-retro-due" no

# JST 午前（UTC で前日 15:30Z = JST 当日 00:30）がローカル日付として比較されること
printf '{"last_run_at":"2026-11-30T15:30:00Z","summarized_keys":[]}\n' >"$YOUR_TURN_STATE_DIR/retro-state.json"
out_w23_jst="$(TZ=Asia/Tokyo python3 -B "$YT" check missing --board "$WORK/board3" --issues "$WORK/empty-issues.txt" --expected-sources "github" --today 2026-12-06)"
check "last_run_at の UTC 2026-11-30T15:30:00Z を JST で 2026-12-01 として比較し計測済み扱いにする" "$out_w23_jst" "wait-retro-due" no

# 4. packs.github=false 時は gh を一切呼ばないこと
mkdir -p "$WORK/nogithub-cfg" "$WORK/fail-bin"
printf '{"boardUrl":"","packs":{"github":false}}\n' >"$WORK/nogithub-cfg/config.json"
printf '#!/bin/sh\nexit 1\n' >"$WORK/fail-bin/gh"
chmod +x "$WORK/fail-bin/gh"
out_nogh_m="$(YOUR_TURN_CONFIG="$WORK/nogithub-cfg/config.json" PATH="$WORK/fail-bin:$PATH" python3 -B "$YT" check missing --board "$WORK/board3" --issues "$WORK/empty-issues.txt" --expected-sources "Slack" --today 2026-12-06)"
check "packs.github=false 時は missing が PR を取得せず Slack だけ検査する" "$out_nogh_m" "自分の開いている PR" no
out_nogh_w="$(YOUR_TURN_CONFIG="$WORK/nogithub-cfg/config.json" PATH="$WORK/fail-bin:$PATH" python3 -B "$YT" check woken --board "$WORK/board")"
check "packs.github=false 時は woken が gh 失敗せず なし を返す" "$out_nogh_w" "人の動きがあった待ちの項目" yes

# 5. Issue #74: WAITING 読み直し拡充（owner/repo#N、ボード項目 ID、セッション ID、CI 通過）
mkdir -p "$WORK/board74"
cat >"$WORK/board74/issue-done-ref.json" <<'EOF'
{"column":"done","title":"完了済み参照先"}
EOF
cat >"$WORK/board74/wait-ref-done.json" <<'EOF'
{"column":"waiting","waitFor":"issue-done-ref の完了待ち"}
EOF
cat >"$WORK/board74/wait-ref-archived.json" <<'EOF'
{"column":"waiting","waitFor":"chat-archived-1 の決定待ち"}
EOF
cat >"$WORK/board74/wait-session.json" <<'EOF'
{"column":"waiting","waitFor":"session_abc123 の完了待ち"}
EOF
cat >"$WORK/board74/wait-slug-pr.json" <<'EOF'
{"column":"waiting","waitFor":"o/r#74 のマージ待ち"}
EOF
cat >"$WORK/board74/wait-ci-pr.json" <<'EOF'
{"column":"waiting","waitFor":"https://github.com/o/r/pull/75 の CI 通過待ち"}
EOF
echo '{"state":"closed","merged_at":"2026-12-09T00:00:00Z","requested_reviewers":[],"requested_teams":[]}' >"$WORK/fx/repos_o_r_pulls_74.json"
echo '{"state":"open","merged_at":null,"requested_reviewers":[],"requested_teams":[]}' >"$WORK/fx/repos_o_r_pulls_75.json"
echo '[{"bucket":"pass","state":"SUCCESS"},{"bucket":"skipping","state":"SKIPPED"}]' >"$WORK/fx/checks_o_r_75.json"

out74="$(python3 -B "$YT" check done --board "$WORK/board74" --today 2026-12-10)"
check "Issue#74: owner/repo#N 形式のマージ済み PR を拾う" "$out74" "wait-slug-pr: https://github.com/o/r/pull/74 merged" yes
check "Issue#74: CI 通過済みの待ち項目を拾う" "$out74" "wait-ci-pr: https://github.com/o/r/pull/75 の CI が通過" yes
check "Issue#74: 参照先ボード項目が DONE の待ちを拾う" "$out74" "wait-ref-done: 参照先 issue-done-ref が DONE" yes
check "Issue#74: 参照先ボード項目がアーカイブ済み（不在）の待ちを拾う" "$out74" "wait-ref-archived: 参照先 chat-archived-1 がアーカイブ済みまたは不在" yes
check "Issue#74: セッション ID 待ちを確認対象として一覧に出す" "$out74" "wait-session: session_abc123" yes

# carbon レビュー指摘回帰: メモ内 o/r#N で missing が落ちない / 非ASCII項目IDを途中切断しない / 非PR文脈の o/r#N をPR扱いしない
cat >"$WORK/notes/gh-ref.md" <<'EOF'
## 次にすること
- [ ] o/r#42 の対応
EOF
out_gh_note="$(python3 -B "$YT" check missing --board "$WORK/board" --issues "$WORK/issues.txt" --notes "$WORK/notes")"
check "Issue#74 回帰: メモ内の owner/repo#N で check missing が落ちない" "$out_gh_note" "o/r#42 の対応" no

cat >"$WORK/board74/note-2026-12-議事録.json" <<'EOF'
{"column":"waiting","waitFor":"2026-12-31 確認"}
EOF
cat >"$WORK/board74/wait-ja-ref.json" <<'EOF'
{"column":"waiting","waitFor":"note-2026-12-議事録 の完了待ち"}
EOF
cat >"$WORK/board74/wait-issue-only.json" <<'EOF'
{"column":"waiting","waitFor":"o/r#999 の仕様確定待ち"}
EOF
out74_reg="$(python3 -B "$YT" check done --board "$WORK/board74" --today 2026-12-10)"
check "Issue#74 回帰: 非ASCII入り項目IDを途中切断して不在誤判定しない" "$out74_reg" "wait-ja-ref" no
check "Issue#74 回帰: 非PR文脈の owner/repo#N で pulls API 取得失敗を出さない" "$out74_reg" "pull/999" no

# Issue #145: check missing の個別計測記録対応（watchId / measuredItems がある項目は全体 last_run_at だけで消えない）
mkdir -p "$WORK/board145/items"
cat >"$WORK/board145/items/wait-watch-1.json" <<'EOF'
{"column":"waiting","ask":"ルール効果測定","waitFor":"2026-12-01 に効果測定を実施","watchId":"w-rule-1"}
EOF
cat >"$WORK/board145/items/wait-watch-2.json" <<'EOF'
{"column":"waiting","ask":"ルール効果測定2","waitFor":"2026-12-01 に効果測定を実施","watchId":"w-rule-2"}
EOF
cat >"$WORK/board145/items/wait-watch-closed.json" <<'EOF'
{"column":"waiting","ask":"ルール効果測定3","waitFor":"2026-12-01 に効果測定を実施","watchId":"w-rule-closed"}
EOF
printf '{"last_run_at":"2026-12-10T00:00:00Z","watches":[{"id":"w-rule-1","label":"test"},{"id":"w-rule-closed","label":"closed","status":"closed","closedAt":"2026-12-05T00:00:00Z"}],"measuredItems":{"wait-watch-2":"2026-12-05"}}\n' >"$YOUR_TURN_STATE_DIR/retro-state.json"
out145="$(python3 -B "$YT" check missing --board "$WORK/board145" --issues "$WORK/empty-issues.txt" --today 2026-12-10)"
check "Issue#145: watchId 付き未計測項目は全体 last_run_at だけでは消えず個別計測未了として残る" "$out145" "計測日到来（個別計測未了）: wait-watch-1 (2026-12-01 / watch:w-rule-1" yes
check "Issue#145: measuredItems に計測日以降の記録がある項目は解消される" "$out145" "wait-watch-2" no
check "Issue#145: watch close 済み（closedAt あり）の watchId 項目は自動で解消される" "$out145" "wait-watch-closed" no
python3 -B "$YT" retro summary --state-dir "$YOUR_TURN_STATE_DIR" --measured-item "wait-watch-1" >/dev/null
out145_after="$(python3 -B "$YT" check missing --board "$WORK/board145" --issues "$WORK/empty-issues.txt" --today 2099-12-31)"
check "Issue#145: yt retro summary --measured-item で記録後は個別計測未了が解消される" "$out145_after" "wait-watch-1" no

# Issue #176: ON HOLD 項目の対象クローズ・人の動き・長期保留（>=14日）・紐づくセッション検知
mkdir -p "$WORK/board176/items"
cat >"$WORK/board176/items/pr-o-r-176.json" <<'EOF'
{"column":"you","hold":true,"holdAt":"2026-12-01T00:00:00Z","url":"https://github.com/o/r/pull/176","session":"session_hold_176","updatedAt":"2026-12-01T00:00:00Z"}
EOF
cat >"$WORK/board176/items/issue-o-r-177.json" <<'EOF'
{"column":"you","hold":true,"holdAt":"2026-12-10T00:00:00Z","url":"https://github.com/o/r/issues/177","updatedAt":"2026-12-10T00:00:00Z"}
EOF
echo '{"state":"closed","merged_at":"2026-12-05T00:00:00Z","requested_reviewers":[],"requested_teams":[]}' >"$WORK/fx/repos_o_r_pulls_176.json"
echo '{"state":"closed","closed_at":"2026-12-11T00:00:00Z"}' >"$WORK/fx/repos_o_r_issues_177.json"
for f in pulls_176_reviews pulls_176_comments issues_176_comments; do echo '[]' >"$WORK/fx/repos_o_r_$f.json"; done
echo '[{"user":{"login":"dana","type":"User"},"created_at":"2026-12-11T01:00:00Z","html_url":"https://h/ic177"}]' >"$WORK/fx/repos_o_r_issues_177_comments.json"

out176_w="$(python3 -B "$YT" check woken --board "$WORK/board176")"
check "Issue#176: ON HOLD の GitHub Issue に保留時刻より後の人のコメントがあれば check woken が挙げる" \
  "$out176_w" "issue-o-r-177: https://github.com/o/r/issues/177 issue-comment dana" yes

out176_d="$(python3 -B "$YT" check done --board "$WORK/board176" --today 2026-12-15)"
check "Issue#176: ON HOLD のマージ済み PR を check done が挙げる" "$out176_d" "pr-o-r-176: https://github.com/o/r/pull/176 merged" yes
check "Issue#176: ON HOLD のクローズ済み GitHub Issue を check done が挙げる" "$out176_d" "issue-o-r-177: https://github.com/o/r/issues/177 closed" yes
check "Issue#176: 14 日以上動きのない ON HOLD 項目を長期保留として挙げる" "$out176_d" "pr-o-r-176: 2026-12-01 から 14 日経過" yes
check "Issue#176: 14 日未満の ON HOLD 項目は長期保留に挙げない" "$out176_d" "issue-o-r-177: 2026-12-10 から" no
check "Issue#176: ON HOLD に紐づくセッション ID を確認対象として挙げる" "$out176_d" "pr-o-r-176: session_hold_176" yes

# bootstrap#31: ユーザーが DONE にした PR は、bot の push では戻さず、人の push・レビュー依頼で戻す。「やらない」は閉じるまで戻さない
mkdir -p "$WORK/board31/items"
D31=https://github.com/o/r/pull
for n in 301 302 303 304 306; do
  echo "{\"column\":\"done\",\"doneBy\":\"user\",\"reply\":\"済んだ\",\"url\":\"$D31/$n\",\"state\":\"aaaaaaa:main:ready\",\"repliedAt\":\"2026-12-15T05:00:00Z\",\"handledAt\":\"2026-12-15T05:00:00Z\",\"updatedAt\":\"2026-12-15T05:10:00Z\"}" >"$WORK/board31/items/pr-o-r-$n.json"
  echo '[]' >"$WORK/fx/repos_o_r_pulls_${n}_commits.json"
  echo '[]' >"$WORK/fx/repos_o_r_issues_${n}_timeline.json"
done
for n in 301 302 303 304 306 307 308 309 310; do echo '{"state":"open","merged_at":null,"body":""}' >"$WORK/fx/repos_o_r_pulls_${n}.json"; done
for n in 307 308 309 310; do
  echo "{\"column\":\"done\",\"doneBy\":\"user\",\"reply\":\"済んだ\",\"url\":\"$D31/$n\",\"repliedAt\":\"2026-12-15T05:00:00Z\",\"handledAt\":\"2026-12-15T05:00:00Z\",\"updatedAt\":\"2026-12-15T05:10:00Z\"}" >"$WORK/board31/items/pr-o-r-$n.json"
  echo '[]' >"$WORK/fx/repos_o_r_pulls_${n}_commits.json"
  echo '[]' >"$WORK/fx/repos_o_r_issues_${n}_timeline.json"
done
cat >"$WORK/board31/items/pr-o-r-304.json" <<EOF
{"column":"done","doneBy":"user","reply":"やらない","replyNote":"Scope or timing","replies":[{"repliedAt":"2026-12-14T05:00:00Z","reply":"やらない"},{"repliedAt":"2026-12-15T05:00:00Z","reply":"やらない","replyNote":"Scope or timing"}],"url":"$D31/304","state":"aaaaaaa:main:ready","repliedAt":"2026-12-15T05:00:00Z","handledAt":"2026-12-15T05:00:00Z","updatedAt":"2026-12-15T05:10:00Z"}
EOF
echo "{\"column\":\"done\",\"doneBy\":\"\",\"url\":\"$D31/305\",\"updatedAt\":\"2026-12-15T05:10:00Z\"}" >"$WORK/board31/items/pr-o-r-305.json"
# 301: bot だけの PR。DONE のあとは bot（Renovate・別の bot）の commit とレビュー依頼だけ
cat >"$WORK/fx/repos_o_r_pulls_301_commits.json" <<'EOF'
[{"html_url":"https://h/c301b","author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"GitHub","date":"2026-12-16T00:41:00Z"}}},
 {"html_url":"https://h/c301c","author":{"login":"token-generator[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"token-generator[bot]"},"committer":{"name":"GitHub","date":"2026-12-16T00:42:00Z"}}}]
EOF
cat >"$WORK/fx/repos_o_r_issues_301_timeline.json" <<'EOF'
[{"event":"head_ref_force_pushed","actor":{"login":"renovate[bot]","type":"Bot"},"created_at":"2026-12-16T00:41:01Z"},
 {"event":"review_requested","actor":{"login":"renovate[bot]","type":"Bot"},"requested_reviewer":{"login":"me"},"created_at":"2026-12-16T00:41:02Z"},
 {"event":"commented","actor":{"login":"github-actions[bot]","type":"Bot"},"created_at":"2026-12-16T00:43:00Z","html_url":"https://h/x"}]
EOF
# 302: DONE のあとに人の push（rebase で committer が人になる形）
cat >"$WORK/fx/repos_o_r_pulls_302_commits.json" <<'EOF'
[{"sha":"aaaaaaa0000000000000000000000000000000000","html_url":"https://h/c302o","author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"GitHub","date":"2026-12-14T00:00:00Z"}}},
 {"sha":"b302","html_url":"https://h/c302","author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"alice","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"alice","date":"2026-12-16T01:00:00Z"}}}]
EOF
# 303: DONE のあとに人がレビューを依頼
cat >"$WORK/fx/repos_o_r_issues_303_timeline.json" <<'EOF'
[{"event":"review_requested","actor":{"login":"bob","type":"User"},"requested_reviewer":{"login":"me"},"created_at":"2026-12-16T02:00:00Z"}]
EOF
# 304: 「やらない」で DONE。人の push とレビュー依頼があっても戻さない
cp "$WORK/fx/repos_o_r_pulls_302_commits.json" "$WORK/fx/repos_o_r_pulls_304_commits.json"
cp "$WORK/fx/repos_o_r_issues_303_timeline.json" "$WORK/fx/repos_o_r_issues_304_timeline.json"
# 306: DONE のあとの自分の push とレビュー依頼
cat >"$WORK/fx/repos_o_r_pulls_306_commits.json" <<'EOF'
[{"html_url":"https://h/c306","author":{"login":"me","type":"User"},"committer":{"login":"me","type":"User"},"commit":{"author":{"name":"me"},"committer":{"name":"me","date":"2026-12-16T03:00:00Z"}}}]
EOF
cat >"$WORK/fx/repos_o_r_issues_306_timeline.json" <<'EOF'
[{"event":"review_requested","actor":{"login":"me","type":"User"},"requested_reviewer":{"login":"carol"},"created_at":"2026-12-16T03:01:00Z"}]
EOF
# 311: DONE より前に手元で commit し、DONE のあとに通常の push をした（commit の時刻は DONE より前）
echo "{\"column\":\"done\",\"doneBy\":\"user\",\"reply\":\"済んだ\",\"url\":\"$D31/311\",\"state\":\"aaaaaaa:main:ready\",\"repliedAt\":\"2026-12-15T05:00:00Z\",\"handledAt\":\"2026-12-15T05:00:00Z\"}" >"$WORK/board31/items/pr-o-r-311.json"
cat >"$WORK/fx/repos_o_r_pulls_311_commits.json" <<'EOF'
[{"sha":"aaaaaaa0000000000000000000000000000000000","html_url":"https://h/c311o","author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"GitHub","date":"2026-12-14T00:00:00Z"}}},
 {"sha":"b311","html_url":"https://h/c311","author":{"login":"alice","type":"User"},"committer":{"login":"alice","type":"User"},"commit":{"author":{"name":"alice"},"committer":{"name":"alice","date":"2026-12-15T04:50:00Z"}}}]
EOF
echo '[]' >"$WORK/fx/repos_o_r_issues_311_timeline.json"
# 312: bot が人のコミットを含むブランチを API で rebase した（author は人・committer は web-flow・時刻は rebase のとき）
echo "{\"column\":\"done\",\"doneBy\":\"user\",\"reply\":\"済んだ\",\"url\":\"$D31/312\",\"state\":\"aaaaaaa:main:ready\",\"repliedAt\":\"2026-12-15T05:00:00Z\",\"handledAt\":\"2026-12-15T05:00:00Z\"}" >"$WORK/board31/items/pr-o-r-312.json"
cat >"$WORK/fx/repos_o_r_pulls_312_commits.json" <<'EOF'
[{"sha":"c312","html_url":"https://h/c312","author":{"login":"alice","type":"User"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"alice"},"committer":{"name":"GitHub","date":"2026-12-16T00:41:00Z"}}}]
EOF
cat >"$WORK/fx/repos_o_r_issues_312_timeline.json" <<'EOF'
[{"event":"head_ref_force_pushed","actor":{"login":"renovate[bot]","type":"Bot"},"created_at":"2026-12-16T00:41:01Z"}]
EOF
# 313: bot が force push したあと、人がその上に通常の push をした（項目の版はもう残っていない。commit の時刻は DONE より前）
echo "{\"column\":\"done\",\"doneBy\":\"user\",\"reply\":\"済んだ\",\"url\":\"$D31/313\",\"state\":\"aaaaaaa:main:ready\",\"repliedAt\":\"2026-12-15T05:00:00Z\",\"handledAt\":\"2026-12-15T05:00:00Z\"}" >"$WORK/board31/items/pr-o-r-313.json"
cat >"$WORK/fx/repos_o_r_pulls_313_commits.json" <<'EOF'
[{"sha":"f313","html_url":"https://h/c313f","author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"GitHub","date":"2026-12-16T00:41:00Z"}}},
 {"sha":"h313","html_url":"https://h/c313","author":{"login":"alice","type":"User"},"committer":{"login":"alice","type":"User"},"commit":{"author":{"name":"alice"},"committer":{"name":"alice","date":"2026-12-15T04:00:00Z"}}}]
EOF
cat >"$WORK/fx/repos_o_r_issues_313_timeline.json" <<'EOF'
[{"event":"head_ref_force_pushed","actor":{"login":"renovate[bot]","type":"Bot"},"commit_id":"f313","created_at":"2026-12-16T00:41:01Z"}]
EOF
# 314: state の無い項目で、bot が人のコミットのまま rebase して force push した
echo "{\"column\":\"done\",\"doneBy\":\"user\",\"reply\":\"済んだ\",\"url\":\"$D31/314\",\"repliedAt\":\"2026-12-15T05:00:00Z\",\"handledAt\":\"2026-12-15T05:00:00Z\"}" >"$WORK/board31/items/pr-o-r-314.json"
cat >"$WORK/fx/repos_o_r_pulls_314_commits.json" <<'EOF'
[{"sha":"r314","html_url":"https://h/c314","author":{"login":"alice","type":"User"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"alice"},"committer":{"name":"GitHub","date":"2026-12-16T00:41:00Z"}}}]
EOF
cat >"$WORK/fx/repos_o_r_issues_314_timeline.json" <<'EOF'
[{"event":"head_ref_force_pushed","actor":{"login":"renovate[bot]","type":"Bot"},"commit_id":"r314","created_at":"2026-12-16T00:41:01Z"}]
EOF
# 315: DONE のあとに人が push し、そのあと bot が自分の末尾の commit だけを force push で差し替えた（人の commit は同じ SHA で残る）
echo "{\"column\":\"done\",\"doneBy\":\"user\",\"reply\":\"済んだ\",\"url\":\"$D31/315\",\"state\":\"aaaaaaa:main:ready\",\"repliedAt\":\"2026-12-15T05:00:00Z\",\"handledAt\":\"2026-12-15T05:00:00Z\"}" >"$WORK/board31/items/pr-o-r-315.json"
cat >"$WORK/fx/repos_o_r_pulls_315_commits.json" <<'EOF'
[{"sha":"aaaaaaa0000000000000000000000000000000000","html_url":"https://h/c315a","author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"GitHub","date":"2026-12-14T00:00:00Z"}}},
 {"sha":"b315","html_url":"https://h/c315b","author":{"login":"alice","type":"User"},"committer":{"login":"alice","type":"User"},"commit":{"author":{"name":"alice"},"committer":{"name":"alice","date":"2026-12-16T06:00:00Z"}}},
 {"sha":"e315","html_url":"https://h/c315e","author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"GitHub","date":"2026-12-16T07:00:00Z"}}}]
EOF
cat >"$WORK/fx/repos_o_r_issues_315_timeline.json" <<'EOF'
[{"event":"head_ref_force_pushed","actor":{"login":"renovate[bot]","type":"Bot"},"commit_id":"e315","created_at":"2026-12-16T07:00:01Z"}]
EOF
# 316: bot の rebase で項目の版が消えたあと人が push し、そのあと bot が末尾だけ force push で差し替えた
echo "{\"column\":\"done\",\"doneBy\":\"user\",\"reply\":\"済んだ\",\"url\":\"$D31/316\",\"state\":\"aaaaaaa:main:ready\",\"repliedAt\":\"2026-12-15T05:00:00Z\",\"handledAt\":\"2026-12-15T05:00:00Z\"}" >"$WORK/board31/items/pr-o-r-316.json"
cat >"$WORK/fx/repos_o_r_pulls_316_commits.json" <<'EOF'
[{"sha":"x316","html_url":"https://h/c316x","author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"GitHub","date":"2026-12-16T06:00:00Z"}}},
 {"sha":"b316","html_url":"https://h/c316b","author":{"login":"alice","type":"User"},"committer":{"login":"alice","type":"User"},"commit":{"author":{"name":"alice"},"committer":{"name":"alice","date":"2026-12-16T06:30:00Z"}}},
 {"sha":"e316","html_url":"https://h/c316e","author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"GitHub","date":"2026-12-16T07:00:00Z"}}}]
EOF
cat >"$WORK/fx/repos_o_r_issues_316_timeline.json" <<'EOF'
[{"event":"head_ref_force_pushed","actor":{"login":"renovate[bot]","type":"Bot"},"commit_id":"x316","created_at":"2026-12-16T06:00:01Z"},
 {"event":"head_ref_force_pushed","actor":{"login":"renovate[bot]","type":"Bot"},"commit_id":"e316","created_at":"2026-12-16T07:00:01Z"}]
EOF
# 317: 項目の版が消え、DONE より前に作った人の commit を bot の force push のあとに push し、そのあと bot が末尾だけ差し替えた（見分けられない）
echo "{\"column\":\"done\",\"doneBy\":\"user\",\"reply\":\"済んだ\",\"url\":\"$D31/317\",\"state\":\"aaaaaaa:main:ready\",\"repliedAt\":\"2026-12-15T05:00:00Z\",\"handledAt\":\"2026-12-15T05:00:00Z\"}" >"$WORK/board31/items/pr-o-r-317.json"
cat >"$WORK/fx/repos_o_r_pulls_317_commits.json" <<'EOF'
[{"sha":"x317","html_url":"https://h/c317x","author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"GitHub","date":"2026-12-16T06:00:00Z"}}},
 {"sha":"b317","html_url":"https://h/c317b","author":{"login":"alice","type":"User"},"committer":{"login":"alice","type":"User"},"commit":{"author":{"name":"alice"},"committer":{"name":"alice","date":"2026-12-15T04:00:00Z"}}},
 {"sha":"e317","html_url":"https://h/c317e","author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"GitHub","date":"2026-12-16T07:00:00Z"}}}]
EOF
cat >"$WORK/fx/repos_o_r_issues_317_timeline.json" <<'EOF'
[{"event":"head_ref_force_pushed","actor":{"login":"renovate[bot]","type":"Bot"},"commit_id":"x317","created_at":"2026-12-16T06:00:01Z"},
 {"event":"head_ref_force_pushed","actor":{"login":"renovate[bot]","type":"Bot"},"commit_id":"e317","created_at":"2026-12-16T07:00:01Z"}]
EOF
# 318: DONE のあとに人が commit して push し、そのあと PR の base を変えて項目の版が履歴から消えた（force push は無い）
echo "{\"column\":\"done\",\"doneBy\":\"user\",\"reply\":\"済んだ\",\"url\":\"$D31/318\",\"state\":\"aaaaaaa:main:ready\",\"repliedAt\":\"2026-12-15T05:00:00Z\",\"handledAt\":\"2026-12-15T05:00:00Z\"}" >"$WORK/board31/items/pr-o-r-318.json"
cat >"$WORK/fx/repos_o_r_pulls_318_commits.json" <<'EOF'
[{"sha":"b318","html_url":"https://h/c318b","author":{"login":"alice","type":"User"},"committer":{"login":"alice","type":"User"},"commit":{"author":{"name":"alice"},"committer":{"name":"alice","date":"2026-12-16T06:00:00Z"}}}]
EOF
echo '[]' >"$WORK/fx/repos_o_r_issues_318_timeline.json"
# 319: 項目の版が消え、author が人・committer が bot の commit が残る（bot が人のコミットを手元で rebase した形）
echo "{\"column\":\"done\",\"doneBy\":\"user\",\"reply\":\"済んだ\",\"url\":\"$D31/319\",\"state\":\"aaaaaaa:main:ready\",\"repliedAt\":\"2026-12-15T05:00:00Z\",\"handledAt\":\"2026-12-15T05:00:00Z\"}" >"$WORK/board31/items/pr-o-r-319.json"
cat >"$WORK/fx/repos_o_r_pulls_319_commits.json" <<'EOF'
[{"sha":"r319","html_url":"https://h/c319","author":{"login":"alice","type":"User"},"committer":{"login":"renovate[bot]","type":"Bot"},"commit":{"author":{"name":"alice"},"committer":{"name":"renovate[bot]","date":"2026-12-16T00:41:00Z"}}}]
EOF
cat >"$WORK/fx/repos_o_r_issues_319_timeline.json" <<'EOF'
[{"event":"head_ref_force_pushed","actor":{"login":"renovate[bot]","type":"Bot"},"commit_id":"r319","created_at":"2026-12-16T00:41:01Z"}]
EOF
# 320: commit が 250 件（API が返す上限）に達した PR。項目の版は 250 件目で、それより後は一覧に出ない
echo "{\"column\":\"done\",\"doneBy\":\"user\",\"reply\":\"済んだ\",\"url\":\"$D31/320\",\"state\":\"c000250:main:ready\",\"repliedAt\":\"2026-12-15T05:00:00Z\",\"handledAt\":\"2026-12-15T05:00:00Z\"}" >"$WORK/board31/items/pr-o-r-320.json"
python3 -c 'import json; print(json.dumps([{"sha":"c%06d" % i,"html_url":"https://h/c320-%d" % i,"author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"GitHub","date":"2026-12-14T00:00:00Z"}}} for i in range(1, 251)]))' >"$WORK/fx/repos_o_r_pulls_320_commits.json"
echo '[]' >"$WORK/fx/repos_o_r_issues_320_timeline.json"
for n in 311 312 313 314 315 316 317 318 319 320; do echo '{"state":"open","merged_at":null,"body":""}' >"$WORK/fx/repos_o_r_pulls_${n}.json"; done
# 307: 人が bot のコミットのまま force push した（commit は bot の作者・web-flow の署名のまま）
cat >"$WORK/fx/repos_o_r_pulls_307_commits.json" <<'EOF'
[{"html_url":"https://h/c307","author":{"login":"renovate[bot]","type":"Bot"},"committer":{"login":"web-flow","type":"User"},"commit":{"author":{"name":"renovate[bot]"},"committer":{"name":"GitHub","date":"2026-12-16T04:00:00Z"}}}]
EOF
cat >"$WORK/fx/repos_o_r_issues_307_timeline.json" <<'EOF'
[{"event":"head_ref_force_pushed","actor":{"login":"alice","type":"User"},"created_at":"2026-12-16T04:00:05Z"}]
EOF
# 308: 人がほかの人にレビューを頼んだだけ（自分への依頼ではない）
cat >"$WORK/fx/repos_o_r_issues_308_timeline.json" <<'EOF'
[{"event":"review_requested","actor":{"login":"bob","type":"User"},"requested_reviewer":{"login":"carol"},"created_at":"2026-12-16T02:00:00Z"}]
EOF
# 309: 人のレビュー依頼のあとに閉じた PR
cp "$WORK/fx/repos_o_r_issues_303_timeline.json" "$WORK/fx/repos_o_r_issues_309_timeline.json"
echo '{"state":"closed","merged_at":null,"body":""}' >"$WORK/fx/repos_o_r_pulls_309.json"
# 310: 同じ秒のうちに「済んだ」のあと「やらない」と返した（最新の返事は reply の「やらない」）
cat >"$WORK/board31/items/pr-o-r-310.json" <<EOF
{"column":"done","doneBy":"user","reply":"やらない","replies":[{"repliedAt":"2026-12-15T05:00:00Z","reply":"済んだ"},{"repliedAt":"2026-12-15T05:00:00.500Z","reply":"やらない"}],"url":"$D31/310","repliedAt":"2026-12-15T05:00:00.500Z","handledAt":"2026-12-15T05:00:00.500Z"}
EOF
cp "$WORK/fx/repos_o_r_issues_303_timeline.json" "$WORK/fx/repos_o_r_issues_310_timeline.json"
out31="$(python3 -B "$YT" check woken --board "$WORK/board31")"
check "bootstrap#31: ユーザーの DONE の PR は、bot の push だけで head が変わっても挙げない" "$out31" "pr-o-r-301" no
check "bootstrap#31: ユーザーの DONE の PR に DONE のあとの人の push があれば挙げる" "$out31" "pr-o-r-302: $D31/302 push alice 2026-12-16T01:00:00Z https://h/c302" yes
check "bootstrap#31: ユーザーの DONE の PR に DONE のあとの人のレビュー依頼があれば挙げる" "$out31" "pr-o-r-303: $D31/303 review-requested bob 2026-12-16T02:00:00Z" yes
check "bootstrap#31: やらないで DONE にした PR は、人の push やレビュー依頼があっても挙げない" "$out31" "pr-o-r-304" no
check "bootstrap#31: ユーザーが DONE にしていない DONE の PR は見ない" "$out31" "pr-o-r-305" no
check "bootstrap#31: 自分の push とレビュー依頼では挙げない" "$out31" "pr-o-r-306" no
check "bootstrap#31: bot のコミットのままでも、人の force push を挙げる" "$out31" "pr-o-r-307: $D31/307 push alice 2026-12-16T04:00:05Z" yes
check "bootstrap#31: 人がほかの人に頼んだレビュー依頼では挙げない" "$out31" "pr-o-r-308" no
check "bootstrap#31: 閉じた PR は、人のレビュー依頼があっても挙げない" "$out31" "pr-o-r-309" no
check "bootstrap#31: 最新の返事が「やらない」なら、同じ秒の前の返事が「済んだ」でも挙げない" "$out31" "pr-o-r-310" no
check "bootstrap#31: DONE より前に commit して DONE のあとに push した人の push も挙げる" "$out31" "pr-o-r-311: $D31/311 push alice" yes
check "bootstrap#31: bot が人のコミットのまま rebase した push は、人の push として挙げない" "$out31" "pr-o-r-312: $D31/312 push" no
check "bootstrap#31: 項目の版が消えて人の commit が履歴にある PR は、判定できないとして出す（人のコミットのまま rebase）" "$out31" "pr-o-r-312 の $D31/312（判定できない" yes
check "bootstrap#31: bot の force push のあとに人が積んだ通常の push も挙げる" "$out31" "pr-o-r-313: $D31/313 push alice" yes
check "bootstrap#31: state の無い項目でも、bot が人のコミットのまま rebase した push は挙げない" "$out31" "pr-o-r-314" no
check "bootstrap#31: 人の push のあとに bot が末尾だけ force push で差し替えても、人の push を挙げる" "$out31" "pr-o-r-315: $D31/315 push alice" yes
check "bootstrap#31: 項目の版が消えたあとの人の push は、bot が末尾を force push で差し替えたあとも挙げる" "$out31" "pr-o-r-316: $D31/316 push alice" yes
check "bootstrap#31: 項目の版が消えて人の commit が履歴にある PR は、判定できないとして出す（末尾の差し替え）" "$out31" "pr-o-r-317 の $D31/317（判定できない" yes
check "bootstrap#31: 判定できない PR は、DONE の PR の区分には出さない" "$out31" "pr-o-r-317: " no
check "bootstrap#31: base を変えて項目の版が消えても、DONE のあとに作った人の commit は挙げる" "$out31" "pr-o-r-318: $D31/318 push alice" yes
check "bootstrap#31: 人の push を挙げた PR は、判定できないには出さない" "$out31" "pr-o-r-316 の" no
check "bootstrap#31: 版が消えて、author が人・committer が bot の commit が残る PR は、判定できないとして出す" "$out31" "pr-o-r-319 の $D31/319（判定できない" yes
check "bootstrap#31: commit が API の上限 250 件に達した PR は、判定できないとして出す" "$out31" "pr-o-r-320 の $D31/320（判定できない" yes
check "bootstrap#31: 人の動きは専用の区分に出す" "$out31" "## 人の動きがあったユーザーの DONE の PR" yes
plan31="$(python3 -B "$YT" board pending --board "$WORK/board31" --plan)"
check "bootstrap#31: board pending --plan の waiting に人の動きがあった DONE の PR が出る" "$plan31" "pr-o-r-302" yes
check "bootstrap#31: board pending --plan の waiting に bot の push だけの DONE の PR は出ない" "$plan31" "pr-o-r-301" no

exit "$FAILED"
