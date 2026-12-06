#!/bin/bash
# PR に新しい動き（自分以外のレビュー・コメント、CI の失敗、マージ・クローズ）が出るまで待つ。
# 使い方: watch-pr.sh <owner/repo> <PR 番号> [待つ秒数=1200] [間隔の秒数=60]
# 動きがあれば内容を 1 行ずつ出して終わる。レビューとコメントの行には、書いたのが人か bot か（人・bot）を付ける。待つ秒数を過ぎたら「動きなし」と出して終わる。PR を読めなければ終了コード 1 で終わる。
set -u
unset CDPATH
REPO="$1"; PR="$2"; WINDOW="${3:-1200}"; INTERVAL="${4:-60}"
ME="$(gh api user --jq .login)"

latest() { # 自分以外が書いたレビュー・行コメント・PR コメントのうち、いちばん新しい時刻
  {
    gh api "repos/$REPO/pulls/$PR/reviews?per_page=100" --paginate --jq ".[]|select((.user.login // \"ghost\")!=\"$ME\")|.submitted_at"
    gh api "repos/$REPO/pulls/$PR/comments?per_page=100" --paginate --jq ".[]|select((.user.login // \"ghost\")!=\"$ME\")|.created_at"
    gh api "repos/$REPO/issues/$PR/comments?per_page=100" --paginate --jq ".[]|select((.user.login // \"ghost\")!=\"$ME\")|.created_at"
  } 2>/dev/null | sort | tail -1
}
failed() { gh pr checks "$PR" -R "$REPO" --json name,state --jq '[.[]|select(.state=="FAILURE")|.name]|sort|join(",")' 2>/dev/null; }
# gh api は失敗しても応答の本文を出すので、失敗したときは何も出さない
state() { local s; s="$(gh api "repos/$REPO/pulls/$PR" --jq '.state+(if .merged then ":merged" else "" end)' 2>/dev/null)" && echo "$s"; }

WHO='((.user.login // "ghost") as $login | (if (.user.type // "")=="Bot" or ($login | endswith("[bot]")) then "bot" else "人" end) as $who | . + {_login: $login, _who: $who})'
BASE_T="$(latest)"; BASE_F="$(failed)"; END=$(( $(date +%s) + WINDOW )); MISS=0
while :; do
  S="$(state)"
  # 読めないまま「動きなし」で終わらないよう、3 回続けて PR を読めなければ失敗で終わる
  if [ -z "$S" ]; then MISS=$((MISS + 1)); [ "$MISS" -ge 3 ] && { echo "PR を読めない: $REPO#$PR" >&2; exit 1; }; else MISS=0; fi
  if [ -n "$S" ] && [ "$S" != "open" ]; then echo "PR の状態が変わった: $S"; exit 0; fi
  T="$(latest)"
  if [ -n "$T" ] && [ "$T" \> "$BASE_T" ]; then
    echo "新しいレビュー・コメント（$BASE_T より後）:"
    gh api "repos/$REPO/pulls/$PR/reviews?per_page=100" --paginate --jq ".[]|$WHO|select(._login!=\"$ME\" and .submitted_at>\"$BASE_T\")|\"review \(._who) \(._login) \(.state) \(.html_url)\""
    gh api "repos/$REPO/pulls/$PR/comments?per_page=100" --paginate --jq ".[]|$WHO|select(._login!=\"$ME\" and .created_at>\"$BASE_T\")|\"comment \(._who) \(._login) \(.path):\(.line) \(.html_url)\""
    gh api "repos/$REPO/issues/$PR/comments?per_page=100" --paginate --jq ".[]|$WHO|select(._login!=\"$ME\" and .created_at>\"$BASE_T\")|\"pr-comment \(._who) \(._login) \(.html_url)\""
    exit 0
  fi
  F="$(failed)"
  if [ "$F" != "$BASE_F" ] && [ -n "$F" ]; then echo "CI の失敗: $F"; exit 0; fi
  [ "$(date +%s)" -ge "$END" ] && { echo "動きなし（${WINDOW} 秒）"; exit 0; }
  sleep "$INTERVAL"
done
