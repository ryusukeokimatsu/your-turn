#!/bin/bash
#
# board_check.py のテスト。外部 API に依存せず、対象一覧・メモ・レシート・WAITING/ON HOLD のローカル決定的検査を確かめる。
#   bash tests/yt-board-check.test.sh
set -u
unset CDPATH

YT="$(cd "$(dirname "$0")/.." && pwd)/scripts/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export YOUR_TURN_STATE_DIR="$WORK/state"
FAILED=0

sections_out() {
  PYTHONPATH="$(dirname "$YT")" python3 -B - "$@" <<'PY'
import sys
from yt import board_check

board = board_check.load_board(sys.argv[1])
sections = board_check.done_sections(board, sys.argv[2])
for i, (title, lines) in enumerate(sections):
    print(("\n" if i else "") + f"## {title}")
    print("\n".join(lines) if lines else "なし")
PY
}

check() {
  if grep -qF -- "$3" <<<"$2"; then r=yes; else r=no; fi
  if [ "$r" = "$4" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want $4: $3"; echo "$2" | sed 's/^/  got: /'; FAILED=1; fi
}

mkdir -p "$WORK/board/items" "$WORK/notes/archive"

U="https://code.example.com/o/r/pull"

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
{"column":"you","title":"Repo Num ID"}
EOF
cat >"$WORK/board/items/note-alpha.json" <<EOF
{"column":"you"}
EOF
cat >"$WORK/board/items/x.json" <<EOF
{"column":"waiting","links":[{"label":"PR","url":"$U/6"}],"updatedAt":"2026-12-01T00:00:00Z"}
EOF

printf '%s\n' \
  "$U/1 owner-repo ID で載っている" \
  "$U/2 URL で載っている" \
  "$U/3 載っていない PR" \
  "$U/4 旧 pr-repo-num ID で載っている" \
  "$U/20 #2 の URL に前方一致するだけ" \
  "EX-10 ID で載っている" \
  "EX-11 本文に載っている" \
  "EX-1 載っていない（EX-10・11 の前方一致）" \
  "o/r#42 本文に載っている" \
  "o/r#43 ID で載っている" \
  "o/r#4 載っていない（#42・43 の前方一致）" >"$WORK/targets.txt"

cat >"$WORK/notes/alpha.md" <<'EOF'
## 次にすること
- [ ] 同じ文書の項目がある
EOF
cat >"$WORK/notes/beta.md" <<'EOF'
# ベータ

## 次にすること

- [x] 付いている
- [ ] 載っていない
- [ ] 項目 xにある
- [ ] EX-10で進める
- [ ] o/r#42 の対応

## ほかの節
- [ ] 次にすることの外
EOF
cat >"$WORK/notes/archive/gamma.md" <<'EOF'
## 次にすること
- [ ] archive の中
EOF

out="$(python3 -B "$YT" check missing --board "$WORK/board" --targets "$WORK/targets.txt" --notes "$WORK/notes")"
check "URL: ID が pr-<owner>-<repo>-<番号> なら載っている" "$out" "$U/1 " no
check "URL: 旧 ID pr-<repo>-<番号>（data ラップ含む）でも載っている" "$out" "$U/4 " no
check "URL: links に URL があれば載っている" "$out" "$U/2 " no
check "URL: どこにも無ければ挙げる" "$out" "収集対象: $U/3 載っていない PR" yes
check "URL: 前方一致では載っていると見なさない" "$out" "収集対象: $U/20" yes
check "課題キー: ID が issue-<ID> なら載っている" "$out" "EX-10 ID で" no
check "課題キー: 項目の本文にあれば載っている" "$out" "EX-11 本文" no
check "課題キー: 前方一致では載っていると見なさない" "$out" "収集対象: EX-1 載っていない" yes
check "owner/repo#N: 本文にあれば載っている" "$out" "o/r#42" no
check "owner/repo#N: issue-owner-repo-番号 の ID があれば載っている" "$out" "o/r#43" no
check "owner/repo#N: 番号の前方一致では載っていると見なさない" "$out" "収集対象: o/r#4 載っていない" yes
check "メモ: 同じ文書の項目があれば載っている" "$out" "同じ文書の項目がある" no
check "メモ: どこにも無ければ挙げる" "$out" "beta.md:7 載っていない" yes
check "メモ: 付いている項目は見ない" "$out" "付いている" no
check "メモ: 日本語助詞直結（xにある）でも項目 ID がボードにあれば載っている" "$out" "項目 xにある" no
check "メモ: 日本語助詞直結（EX-10で進める）でも課題がボードにあれば載っている" "$out" "EX-10で進める" no
check "メモ: owner/repo#N がボードにあれば載っている" "$out" "o/r#42 の対応" no
check "メモ: 次にすることの外は見ない" "$out" "次にすることの外" no
check "メモ: archive の中は見ない" "$out" "archive の中" no

# 旧名 --issues エイリアスの互換確認と未指定時の表示
out_alias="$(python3 -B "$YT" check missing --board "$WORK/board" --issues "$WORK/targets.txt")"
check "--issues エイリアスでも --targets と同様に検査できる" "$out_alias" "収集対象: EX-1 載っていない" yes
out_notarget="$(python3 -B "$YT" check missing --board "$WORK/board")"
check "対象一覧を渡さなければ、見ていないと出す" "$out_notarget" "対象一覧（--targets が無いので見ていない）" yes

# 収集レシートの未確認発生源の検出（先頭単語照合・複数語ソース非誤認）
mkdir -p "$WORK/board3/items"
cat >"$WORK/board3/items/_receipt.json" <<'EOF'
{"sources":[{"name":"PRs open","status":"ok","found":1,"placed":1},{"name":"Workspace Chat","status":"ok","found":0,"placed":0},{"name":"Chat","status":"unverified","found":0,"placed":0,"reason":"認証切れ"}]}
EOF
: >"$WORK/empty-targets.txt"
out_rec="$(python3 -B "$YT" check missing --board "$WORK/board3" --targets "$WORK/empty-targets.txt" --expected-sources "prs,Chat,Tracker,Workspace Calendar")"
check "先頭語一致で prs が PRs open レシートと一致する" "$out_rec" "未確認の発生源: prs" no
check "未確認の発生源（Chat 認証切れ）を浮上させる" "$out_rec" "未確認の発生源: Chat（認証切れ）" yes
check "期待発生源でレシート未記録のもの（Tracker）を未確認として浮上させる" "$out_rec" "未確認の発生源: Tracker（収集レシートに記録なし）" yes
check "複数語の期待発生源（Workspace Calendar）が同先頭語の別ソース（Workspace Chat）で誤通過しない" "$out_rec" "未確認の発生源: Workspace Calendar（収集レシートに記録なし）" yes

# WAITING / ON HOLD のローカル決定的検査（done_sections 5 区分）
mkdir -p "$WORK/board74/items"
cat >"$WORK/board74/items/note-mtg.json" <<'EOF'
{"column":"waiting","waitFor":"2026-12-01 の開発フロー改善の MTG で決まる","updatedAt":"2026-11-30T00:00:00Z"}
EOF
cat >"$WORK/board74/items/note-retro.json" <<'EOF'
{"column":"waiting","waitFor":"2026-11-30 か 2026-12-20 の振り返り","updatedAt":"2026-11-30T00:00:00Z"}
EOF
cat >"$WORK/board74/items/issue-done-ref.json" <<'EOF'
{"column":"done","title":"完了済み参照先"}
EOF
cat >"$WORK/board74/items/wait-ref-done.json" <<'EOF'
{"column":"waiting","waitFor":"issue-done-ref の完了待ち"}
EOF
cat >"$WORK/board74/items/wait-ref-archived.json" <<'EOF'
{"column":"waiting","waitFor":"chat-archived-1 の決定待ち"}
EOF
cat >"$WORK/board74/items/note-2026-12-議事録.json" <<'EOF'
{"column":"waiting","waitFor":"2026-12-31 確認"}
EOF
cat >"$WORK/board74/items/wait-ja-ref.json" <<'EOF'
{"column":"waiting","waitFor":"note-2026-12-議事録 の完了待ち"}
EOF
cat >"$WORK/board74/items/wait-session.json" <<'EOF'
{"column":"waiting","waitFor":"https://code.example.com/o/r/issues/99 の作業セッション完了待ち","updatedAt":"2026-12-10T01:00:00Z"}
EOF
cat >"$WORK/board74/items/hold-stale.json" <<'EOF'
{"column":"you","hold":true,"holdAt":"2026-12-01T00:00:00Z","updatedAt":"2026-12-01T00:00:00Z"}
EOF
cat >"$WORK/board74/items/hold-fresh.json" <<'EOF'
{"column":"you","hold":true,"holdAt":"2026-12-10T00:00:00Z","updatedAt":"2026-12-10T00:00:00Z"}
EOF

out_done="$(sections_out "$WORK/board74" 2026-12-15)"
check "済んだ待ち: 日付を過ぎた会議の待ちを挙げる" "$out_done" "note-mtg: 2026-12-01 を過ぎた" yes
check "済んだ待ち: まだ来ていない日付がある待ちは挙げない" "$out_done" "note-retro" no
check "済んだ待ち: 参照先ボード項目が DONE の待ちを挙げる" "$out_done" "wait-ref-done: 参照先 issue-done-ref が DONE" yes
check "済んだ待ち: 参照先ボード項目がアーカイブ済み（不在）の待ちを挙げる" "$out_done" "wait-ref-archived: 参照先 chat-archived-1 がアーカイブ済みまたは不在" yes
check "済んだ待ち: 非ASCII入り項目IDを途中切断して不在誤判定しない" "$out_done" "wait-ja-ref" no
check "確認するセッション: session_... 無しでも WAITING の作業セッション待ちを updatedAt つきで一覧に出す" "$out_done" "wait-session: https://code.example.com/o/r/issues/99 の作業セッション完了待ち［最終更新 2026-12-10T01:00:00Z］" yes
check "長期保留: 14 日以上動きのない ON HOLD 項目を挙げる" "$out_done" "hold-stale: 2026-12-01 から 14 日経過" yes
check "長期保留: 14 日未満の ON HOLD 項目は挙げない" "$out_done" "hold-fresh" no

exit "$FAILED"
