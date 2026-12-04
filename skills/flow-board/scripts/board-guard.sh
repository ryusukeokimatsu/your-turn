#!/bin/bash
#
# Claude Code のフックから呼び、YOUR TURN!!!（flow-board のボード）の項目への書き込みで、ユーザーが保存した返事を守り、待ちの項目を読み直せる形にする。
#
#   write   PreToolUse（Artifact）
#           ボード（flow-board の Artifact）の collection items への write_db だけを見る。次の書き込みを止める
#           - 返事の欄（reply・replyNote・repliedAt・replies）を含む。返事はユーザーがページで保存するため、同じ書き込みの再送も止める
#           - 今より先の時刻（updatedAt・handledAt が、今から 2 分より先）。ページは handledAt が repliedAt 以降の返事を
#             「進めた」と見なすので、先の時刻を入れると、そのあとに保存された返事が消えて見える
#           - ask・column・choices を書き換えるのに handledAt を入れていない。返事が残っている項目の聞き方を変えると、
#             古い返事が「REPLIED」に残る。項目を読み直し、進めた返事があれば handledAt にその repliedAt を、
#             無ければ読んだ handledAt（無ければ空の文字列）を入れる（flow-board の「項目の書き方」）
#           - WAITING の項目（column が waiting か、column を書かずに waitFor を書く。空の waitFor を含む）の waitFor に、読み直せる対象が無い。
#             waitFor を書かない update は、今の waitFor が残るので見ない
#             対象は、URL（PR・Issue・文書）、Issue の ID（ABC-123 または owner/repo#123）、セッションの ID（session_…）、日付（YYYY-MM-DD）である。
#             「1 件の試しの結果」「次の MTG」のような waitFor は、集める回が待ちが済んだかを読み直せず、WAITING に残り続ける
#
# 見るボードは、環境変数 BOARD_GUARD_BOARD_ID（Artifact の URL の最後の部分）で決める。無ければ、
# ~/.claude/CLAUDE.md（BOARD_GUARD_CLAUDE_MD で変えられる）の「YOUR TURN!!!: <URL>」の行から読み、無ければ前の名前の「YOUR TURN?: <URL>」「やることボード: <URL>」の行の順に読む（flow-board と同じ順）。どちらも無ければ何もしない。
#
# 時刻と handledAt の検査では、止めた書き込みのハッシュを状態に残し、同じものが来たら通す。
# 状態は $BOARD_GUARD_STATE_DIR/<session_id>.denied に置き、ほかのセッションの古いファイルは 14 日で消す。
# macOS 標準の bash 3.2 でも動かす。フックの不具合でエージェントを止めないよう、想定外のことが起きたら何もせずに終わる。
# 使うコマンドは jq と shasum である。
#
# 入れ方: ~/.claude/settings.json の hooks に、次を足す（パスは、flow-board を入れた場所に合わせる）。
#   "PreToolUse": [
#     {"matcher": "^Artifact$", "hooks": [{"type": "command",
#       "command": "bash \"$HOME/.claude/skills/flow-board/scripts/board-guard.sh\" write", "timeout": 10}]}
#   ]
set -u
trap 'exit 0' ERR

STATE_DIR="${BOARD_GUARD_STATE_DIR:-$HOME/.local/state/board-guard}"
SKEW=120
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
if [ -z "$BOARD_ID" ]; then
  claude_md="${BOARD_GUARD_CLAUDE_MD:-$HOME/.claude/CLAUDE.md}"
  for name in 'YOUR TURN!!!' 'YOUR TURN\?' 'やることボード'; do
    board_url="$(sed -n -E "s/.*${name}:.*(https:[^[:space:])>]*).*/\\1/p" "$claude_md" 2>/dev/null | head -n 1)"
    [ -n "$board_url" ] && break
  done
  board_url="${board_url%%\?*}"
  board_url="${board_url%/}"
  BOARD_ID="${board_url##*/}"
fi
[ -n "$BOARD_ID" ] || exit 0
case "$(jq -r '.url // empty' <<<"$tool")" in *"$BOARD_ID"*) ;; *) exit 0 ;; esac

# 書き込む文書を {doc_id, data} の配列にする。file_path の文書は、ファイルを読む。読めなければ見ない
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

reply="$(jq -r '.[] | .doc_id as $id | select([.data | keys[]?] | any(. == "reply" or . == "replyNote" or . == "repliedAt" or . == "replies"))
  | "- \($id): 返事の欄（reply・replyNote・repliedAt・replies）を書いている。返事はユーザーがページで保存する。書き込みから返事の欄を外す（今ある項目は update で書く。flow-board の scripts/board.py writes）"' <<<"$docs" 2>/dev/null)"
if [ -n "$reply" ]; then
  jq -nc --arg p "$reply" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
    permissionDecisionReason: ("YOUR TURN!!! への書き込みを止めました（flow-board の「項目の書き方」）。\n" + $p)}}'
  exit 0
fi

now="$(date -u +%s)"
problems="$(jq -r --argjson limit "$((now + SKEW))" --arg wait "$WAIT_TARGET" '
  def epoch: (sub("\\.[0-9]+"; "") | fromdateiso8601) // 0;
  .[] | .doc_id as $id | .op as $op | .data as $d
  | ( ["updatedAt", "handledAt"][] as $k
      | select(($d[$k] | type) == "string" and $d[$k] != "" and ($d[$k] | epoch) > $limit)
      | "- \($id): \($k) が今より先の時刻（\($d[$k])）。date -u で読んだ今の時刻か、進めた返事の repliedAt を入れる" ),
    ( select(([$d | keys[]] | any(. == "ask" or . == "column" or . == "choices")) and ($d | has("handledAt") | not))
      | "- \($id): ask・column・choices を書き換えるのに handledAt が無い。項目を読み直し、進めた返事があればその repliedAt を、無ければ読んだ handledAt（無ければ \"\"）を入れる" ),
    ( select((($d.column // "") == "waiting"
          or (($d | has("column") | not) and ($d | has("waitFor"))))
        and ($op == "set" or ($d | has("waitFor")))
        and ($d.waitFor // "" | strings | test($wait) | not))
      | "- \($id): waitFor に読み直せる対象が無い（\($d.waitFor // "" | tostring)）。待つ PR・Issue の URL か ID、作業のセッションの ID、会議なら日付（YYYY-MM-DD）と、それに何が起きたら動かすかを書く。待ちでない項目の waitFor を空にするときは、column も書く。レビューを待つなら、PR に依頼先が入っていることを確かめる（flow-board の「項目の書き方」）" )
' <<<"$docs" 2>/dev/null)"
[ -n "$problems" ] || exit 0

mkdir -p "$STATE_DIR"
find "$STATE_DIR" -type f -mtime +14 -delete 2>/dev/null || true
hash="$(printf '%s' "$tool" | shasum -a 256 | cut -d' ' -f1)"
denied="$STATE_DIR/$session.denied"
if [ -f "$denied" ] && grep -qx "$hash" "$denied"; then exit 0; fi
echo "$hash" >>"$denied"

jq -nc --arg p "$problems" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
  permissionDecisionReason: ("YOUR TURN!!! への書き込みを止めました。このままだと、ユーザーの返事が消えて見えるか、古い返事か済んだ待ちが残って見えます（flow-board の「項目の書き方」）。\n" + $p + "\n直して書き込み直してください。同じ中身でもう一度書くと、止めずに通します。")}}'
