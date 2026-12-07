#!/bin/bash
#
# Claude Code のフックから呼び、YOUR TURN!!!（flow-board のボード）の項目への書き込みで、ユーザーが保存した返事を守り、根拠と待ちの対象をそろえる。
#
#   write   PreToolUse（Artifact）
#           ボード（flow-board の Artifact）の collection items への write_db だけを見る。次の書き込みを止める
#           - ユーザーが書く欄（返事の reply・replyNote・repliedAt・replies と、TODO を手で並べた userAfter・userMovedAt）を含む。
#             どれもユーザーがページで保存するため、同じ書き込みの再送も止める
#           - 今より先の時刻（updatedAt・handledAt が、今から 2 分より先）。ページは handledAt が repliedAt 以降の返事を
#             「進めた」と見なすので、先の時刻を入れると、そのあとに保存された返事が消えて見える
#           - ask・column・choices を書き換えるのに handledAt を入れていない。返事が残っている項目の聞き方を変えると、
#             古い返事が「REPLIED」に残る。項目を読み直し、進めた返事があれば handledAt にその repliedAt を、
#             無ければ読んだ handledAt（無ければ空の文字列）を入れる（flow-board の「項目の書き方」）
#           - TODO の項目（column が you か、書いていない）の detail に「おすすめ:」があるのに、detail に
#             「読んだもの」「原典」「出典」（英語の Evidence / Sources 等を含む）が無く、links も無い
#           - WAITING の項目（column が waiting か、column を書かずに waitFor を書く）の waitFor に、読み直せる対象が無い。
#             update は waitFor を書くときだけ見る（書かなければ今の waitFor が残る）。set は waitFor を書かなくても見る。
#             対象は、URL（PR・Issue・文書）、Issue の ID（ABC-123 または owner/repo#123）、セッションの ID（session_…）、日付（YYYY-MM-DD）である
#
# 同じ書き込みを 2 回続けて止めない（返事の欄を書く書き込みを除く）。止めた書き込みの中身のハッシュを状態に残し、同じものが来たら通す。
# ボードの URL は ~/.config/your-turn/config.json（YOUR_TURN_CONFIG で変えられる）の boardUrl から読む。
# 未キッティング（config.json が無い）ときは何もしない。旧形式の互換用に BOARD_GUARD_CLAUDE_MD を明示したときだけそのファイルも読む。
# 状態は $BOARD_GUARD_STATE_DIR/<session_id>.denied に置き、ほかのセッションの古いファイルは 14 日で消す。
# macOS 標準の bash 3.2 でも動かす。フックの不具合でエージェントを止めないよう、想定外のことが起きたら何もせずに終わる。
set -u
unset CDPATH
trap 'exit 0' ERR

STATE_DIR="${BOARD_GUARD_STATE_DIR:-$HOME/.local/state/board-guard}"
CONFIG_FILE="${YOUR_TURN_CONFIG:-${YOUR_TURN_CONFIG_DIR:-$HOME/.config/your-turn}/config.json}"
SKEW=120
# おすすめの書き出しと、根拠にした原典の書き方（同じ行に空でない値があること）
RECOMMEND='(^|\n)[ \t]*(おすすめ|推奨|[Rr]ecommended|[Rr]ecommendation)[ \t]*[:：]'
SOURCE='(^|\n)[ \t]*(読んだもの|原典|出典|[Ee]vidence|[Ss]ources?)[ \t]*[:：][ \t]*[^\n[:space:]]'
# 待ちの項目の waitFor に要る、読み直せる対象
WAIT_TARGET='https?://|(^|[^A-Za-z0-9])[A-Z][A-Z0-9]*-[0-9]+|(^|[^A-Za-z0-9_./-])[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+#[0-9]+([^A-Za-z0-9]|$)|session_[A-Za-z0-9]|[0-9]{4}-[0-9]{2}-[0-9]{2}'

case "${1:-}" in
  write) ;;
  *) exit 0 ;;
esac
command -v jq >/dev/null || exit 0
input="$(cat)"
session="$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)"
[[ "$session" =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
tool="$(jq -c '.tool_input // {}' <<<"$input")"
[ "$(jq -r '.action // empty' <<<"$tool")" = write_db ] || exit 0

BOARD_ID="${BOARD_GUARD_BOARD_ID:-}"
if [ -z "$BOARD_ID" ] && [ -f "$CONFIG_FILE" ]; then
  board_url="$(jq -r '.boardUrl // empty' "$CONFIG_FILE" 2>/dev/null)"
  # 旧版（v2.0〜v2.2）互換フォールバック: config.json の boardUrl が空のときだけ profile.md の記載を読む（setup 再実行で config.json へ集約される）
  if [ -z "$board_url" ] && [ -f "$(dirname "$CONFIG_FILE")/profile.md" ]; then
    board_url="$(sed -n -E 's/.*ボード[[:space:]]*[:：].*(https:[^[:space:])>`]*).*/\1/p' "$(dirname "$CONFIG_FILE")/profile.md" 2>/dev/null | head -n 1)"
  fi
  board_url="${board_url%%[#?]*}"
  board_url="${board_url%/}"
  BOARD_ID="${board_url##*/}"
fi
if [ -z "$BOARD_ID" ] && [ -n "${BOARD_GUARD_CLAUDE_MD:-}" ] && [ -f "$BOARD_GUARD_CLAUDE_MD" ]; then
  for name in 'YOUR TURN!!!' 'YOUR TURN\?' 'やることボード'; do
    board_url="$(sed -n -E "s/.*${name}:.*(https:[^[:space:])>]*).*/\\1/p" "$BOARD_GUARD_CLAUDE_MD" 2>/dev/null | head -n 1)"
    [ -n "$board_url" ] && break
  done
  board_url="${board_url%%[#?]*}"
  board_url="${board_url%/}"
  BOARD_ID="${board_url##*/}"
fi
[ -n "$BOARD_ID" ] || exit 0
case "$(jq -r '.url // empty' <<<"$tool")" in *"$BOARD_ID"*) ;; *) exit 0 ;; esac

# 書き込む文書を {doc_id, op, data} の配列にする。file_path の文書は、ファイルを読む。読めなければ見ない
writes="$(jq -c 'if .db_op == "batch" then [.writes[]? | {op, collection, doc_id, data, file_path}]
  else [{op: .db_op, collection, doc_id, data, file_path}] end' <<<"$tool")"
docs="[]"
n="$(jq 'length' <<<"$writes")"
i=0
while [ "$i" -lt "$n" ]; do
  w="$(jq -c ".[$i]" <<<"$writes")"
  i=$((i + 1))
  [ "$(jq -r '.collection // empty' <<<"$w")" = items ] || continue
  case "$(jq -r '.op // empty' <<<"$w")" in set|update) ;; *) continue ;; esac
  data="$(jq -c '.data // empty' <<<"$w")"
  if [ -z "$data" ]; then
    f="$(jq -r '.file_path // empty' <<<"$w")"
    [ -n "$f" ] && [ -f "$f" ] || continue
    data="$(jq -c . "$f" 2>/dev/null)" || continue
  fi
  docs="$(jq -c --arg id "$(jq -r '.doc_id // ""' <<<"$w")" --arg op "$(jq -r '.op' <<<"$w")" --argjson d "$data" '. + [{doc_id: $id, op: $op, data: $d}]' <<<"$docs")"
done

reply="$(jq -r '.[] | .doc_id as $id | select([.data | keys[]?] | any(. == "reply" or . == "replyNote" or . == "repliedAt" or . == "replies" or . == "userAfter" or . == "userMovedAt"))
  | "- \($id): ユーザーが書く欄（返事の reply・replyNote・repliedAt・replies か、手で並べた userAfter・userMovedAt）を書いている。どれもユーザーがページで保存する。書き込みから外す（今ある項目は update で書く。flow-board の scripts/board.py writes）"' <<<"$docs" 2>/dev/null)"
if [ -n "$reply" ]; then
  jq -nc --arg p "$reply" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
    permissionDecisionReason: ("YOUR TURN!!! への書き込みを止めました（flow-board の「項目の書き方」）。\n" + $p)}}'
  exit 0
fi

# 停止ルール・意思決定保全に触れる違反（再送しても通さない）と、形式・同期の注意（1 回目だけ止め、同じ書き込みの再送は通す）に分ける。
now="$(date -u +%s)"
POST_ASK='(投稿して|送信して|返信して|送って|(レビュー|コメント|文面|案内文)を?(出す|投稿|送信|返信)|Slack.*(投稿|送信|返信)|Chatwork.*(投稿|送信|返信)|[Pp]ost (this|the|a|comment|review|message)|[Ss]end (this|the|a|message|reply)|[Ss]ubmit.*(comment|review|message))'
hard_problems="$(jq -r --argjson limit "$((now + SKEW))" --arg rec "$RECOMMEND" --arg src "$SOURCE" --arg pask "$POST_ASK" '
  def epoch:
    sub("\\.[0-9]+"; "") as $s
    | if ($s | test("Z$")) then (try ($s | fromdateiso8601) catch null)
      elif ($s | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$")) then (try (($s + "Z") | fromdateiso8601) catch null)
      elif ($s | test("[+-][0-9]{2}:[0-9]{2}$")) then
        ($s[-6:] as $off
         | ($s[:-6] + "Z") as $base
         | (($off[1:3] | tonumber) * 3600 + ($off[4:6] | tonumber) * 60) as $sec
         | (try ($base | fromdateiso8601) catch null) as $ep
         | if $ep == null then null elif ($off[0:1] == "+") then ($ep - $sec) else ($ep + $sec) end)
      else null end;
  .[] | select(.doc_id != "_receipt") | .doc_id as $id | .op as $op | .data as $d
  | ( ["updatedAt", "handledAt"][] as $k
      | select(($d[$k] | type) == "string" and $d[$k] != "" and (($d[$k] | epoch) != null) and (($d[$k] | epoch) > $limit))
      | "- \($id): \($k) が今より先の時刻（\($d[$k])）。先の時刻を入れるとユーザーの返事が処理済みに化けるため通しません。date -u で読んだ今の時刻か、進めた返事の repliedAt を入れる" ),
    ( select(($d.column // "you") == "you"
        and ((($d.waitFor // "") | tostring | gsub("^[[:space:]]+|[[:space:]]+$"; "") | length) == 0)
        and ($d.detail | strings | test($rec))
        and ($d.detail | test($src) | not)
        and ([ $d.links[]? | if type == "object" then .url else . end | strings | select(test("^https://[^[:space:]]")) ] | length) == 0)
      | "- \($id): detail におすすめがあるのに、根拠にした原典が無い。原典（ファイル:行、URL、コマンドの出力）を読み、detail に「読んだもの: …」（または Sources: …）と書くか、同じ書き込みの links に入れる" ),
    ( select(($d.column // "you") == "you"
        and ($d | has("ask")) and ($d.ask | strings | test($pask))
        and (($d.ask | strings | test("bot[の[:space:]]*(コメント|指摘).*対応")) | not)
        and (($d | has("detail") | not)
          or ((($d.detail // "") | tostring | gsub("^[[:space:]]+|[[:space:]]+$"; "")) as $body
            | ($body | length) == 0 or ($body | test("^(?:[^\\n]{0,24}[:：][[:space:]]*)?(?:~|\\./|/[A-Za-z0-9._-]+/)[[:space:]A-Za-z0-9._/-]*$")))))
      | "- \($id): 外部投稿の承認を求める項目なのに、detail に投稿する文面そのものが入っていない（未指定・空・またはファイルパス参照のみ）。ユーザーはボードだけを見て承認するため、投稿文全文を detail に入れる（flow-board の「項目の書き方」）" )
' <<<"$docs" 2>/dev/null)"

if [ -n "$hard_problems" ]; then
  jq -nc --arg p "$hard_problems" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
    permissionDecisionReason: ("YOUR TURN!!! への書き込みを止めました（停止ルール・返事保全に関わる違反のため、再試行してもそのままでは通りません）。\n" + $p + "\n内容を直してから書き込み直してください。")}}'
  exit 0
fi

problems="$(jq -r --arg wait "$WAIT_TARGET" '
  .[] | .doc_id as $id | .op as $op | .data as $d
  | if $id == "_receipt" then
      ( select(($d | has("sources") | not) or (($d.sources | type) != "array"))
        | "- _receipt: sources 配列が無い（scripts/board.py receipt で生成する）" )
    else
      ( select(([$d | keys[]] | any(. == "ask" or . == "column" or . == "choices")) and ($d | has("handledAt") | not))
        | "- \($id): ask・column・choices を書き換えるのに handledAt が無い。項目を読み直し、進めた返事があればその repliedAt を、無ければ読んだ handledAt（無ければ \"\"）を入れる" ),
      ( select((($d.column // "") == "waiting"
            or (($d | has("column") | not) and ($d | has("waitFor"))))
          and ($op == "set" or ($d | has("waitFor")))
          and ((($d.waitFor // "") | type) != "string" or (($d.waitFor // "") | test($wait) | not)))
        | "- \($id): waitFor に読み直せる対象が無い（\($d.waitFor // "" | tostring)）。待つ PR・Issue の URL か ID、作業のセッションの ID、会議や計測日なら日付（YYYY-MM-DD）と、それに何が起きたら動かすかを書く。待ちでない項目の waitFor を空にするときは、column も書く。レビューを待つなら、PR に依頼先が入っていることを確かめる（flow-board の「項目の書き方」）" )
    end
' <<<"$docs" 2>/dev/null)"
[ -n "$problems" ] || exit 0

mkdir -p "$STATE_DIR"
find "$STATE_DIR" -type f -mtime +14 -delete 2>/dev/null || true
hash="$(printf '%s' "$tool" | shasum -a 256 | cut -d' ' -f1)"
denied="$STATE_DIR/$session.denied"
if [ -f "$denied" ] && grep -qx "$hash" "$denied"; then exit 0; fi
echo "$hash" >>"$denied"

jq -nc --arg p "$problems" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
  permissionDecisionReason: ("YOUR TURN!!! への書き込みを止めました。このままだと、ユーザーの返事が消えて見えるか、根拠の無いおすすめ、古い返事、済んだ待ちが残ります（flow-board の「項目の書き方」）。\n" + $p + "\n直して書き込み直してください。同じ中身でもう一度書くと、止めずに通します。")}}'
