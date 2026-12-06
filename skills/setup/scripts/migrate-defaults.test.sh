#!/bin/bash
#
# setup の既定値移行スクリプト（migrate-defaults.py）のテスト。
#   bash skills/setup/scripts/migrate-defaults.test.sh
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/migrate-defaults.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export YOUR_TURN_STATE_DIR="$WORK/state"
FAILED=0

check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

# 1. 旧デフォルトとユーザー選択が混在する世代 1 profile.md を読み、旧デフォルトのみ新デフォルトへ置換しユーザー選択を保持・報告する
cat >"$WORK/gen1.md" <<'EOF'
# YOUR TURN!!! 運用プロフィール

## 使うツールと読む範囲
- ボード: `config.json` の `boardUrl`
- 課題の置き場: Linear
- 連絡ツール: Slack（#eng-alerts も対象）
  - 読む範囲: 自分宛てメンション、DM
- メモの置き場: ~/sandbox/notes

## スキルの拡張・優先する規則
- 会話の口調: 既定（ギャル口調）
- 撤回判定ウィンドウ: 既定（30日）
- 優先する規則: 既定の stop-rules.md
- スキルの拡張・差し替え（writing・principles の追加基準など）: extend writing (~/.agents/writing)
- その他の個人運用:
  - PR には必ずスクショを貼る

  - main ブランチには直接 push しない

## 個人メモ
   ```markdown
   - 会話の口調: 既定（ギャル口調）
   - 撤回判定ウィンドウ: 既定（30日）
   ```
- 独自ルール: レビュー前にセルフレビューを通す
EOF

preview="$(python3 "$SCRIPT" "$WORK/gen1.md")"
check "プレビューではファイルを書き換えず要確認・置換予定・保持を報告し、3空白字下げフェンス内も触らない" \
  "$(grep -c '世代 1 -> 2' <<<"$preview")-$(grep -c '置換予定の旧既定値: 会話の口調: 既定（ギャル口調） -> 標準' <<<"$preview")-$(grep -c '置換予定の旧既定値: 撤回判定ウィンドウ: 既定（30日） -> 7日' <<<"$preview")-$(grep -c '保持したユーザー設定:.*課題の置き場=Linear' <<<"$preview")-$(grep -c '要確認（一度だけ）' <<<"$preview")-$(grep -c 'your-turn-defaults' "$WORK/gen1.md")" "1-1-1-1-1-0"

# 旧既定口調があるときに --tone 未指定で --apply すると rc=2 で止まり勝手に標準へ変えない
python3 "$SCRIPT" "$WORK/gen1.md" --apply >/dev/null 2>&1
check "旧既定口調があるとき --tone 未指定の --apply は rc=2 で拒否する" "$?" "2"

# symlink かつ 0600 パーミッションの profile.md でもリンクと権限を保ったまま更新する
chmod 600 "$WORK/gen1.md"
ln -s "$WORK/gen1.md" "$WORK/linked-profile.md"
applied="$(python3 "$SCRIPT" "$WORK/linked-profile.md" --apply --tone standard)"
perm_after="$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$WORK/gen1.md")"
check "--apply 実行で symlink と 0600 権限を保ちつつ、旧既定値だけが新既定値へ置換される" \
  "$([ -L "$WORK/linked-profile.md" ] && echo link || echo file)-${perm_after}-$(grep -c '<!-- your-turn-defaults: 2 -->' "$WORK/gen1.md")-$(grep -c '^- 会話の口調: 標準$' "$WORK/gen1.md")-$(grep -c '^- 撤回判定ウィンドウ: 7日$' "$WORK/gen1.md")-$(grep -c '^- 委任の強さ: 標準' "$WORK/gen1.md")-$(grep -c '^- 外部モデル（pair）: 使わない$' "$WORK/gen1.md")" "link-0o600-1-1-1-1-1"

check "ユーザーの選択値・親箇条直下の子箇条・独自セクション・3空白字下げコードフェンス内の記述はそのまま保持される" \
  "$(grep -c '^- 課題の置き場: Linear$' "$WORK/gen1.md")-$(grep -c '^- 連絡ツール: Slack（#eng-alerts も対象）$' "$WORK/gen1.md")-$(awk '/^- その他の個人運用:/{getline a; getline blank; getline b; if (a ~ /^  - PR には必ずスクショを貼る$/ && blank == "" && b ~ /^  - main ブランチには直接 push しない$/) print "ok"}' "$WORK/gen1.md")-$(grep -c '^- 独自ルール: レビュー前にセルフレビューを通す$' "$WORK/gen1.md")-$(grep -c '^   - 会話の口調: 既定（ギャル口調）$' "$WORK/gen1.md")" "1-1-ok-1-1"

# 2. 冪等性: 2 回目の --apply は変更ゼロで収束する
second="$(python3 "$SCRIPT" "$WORK/linked-profile.md" --apply)"
check "2 回目の実行は変更なし（冪等）で収束する" \
  "$(grep -c '変更なし（世代 2 適用済み）' <<<"$second")" "1"

# 3. ユーザーが明示した「30日」や独自口調・優先規則・委任の強さは世代 1 でも上書きせず、優先規則の積み上げ注意を出す
cat >"$WORK/custom.md" <<'EOF'
# YOUR TURN!!! 運用プロフィール

## スキルの拡張・優先する規則
- 会話の口調: 既定（絵文字は控えめ）
- 撤回判定ウィンドウ: 30日
- 優先する規則: ~/.claude/CLAUDE.md の「範囲と承認」
- 委任の強さ: 慎重
- 外部モデル（pair）: 使う（Codex）
EOF

custom_out="$(python3 "$SCRIPT" "$WORK/custom.md" --apply)"
check "明示の 30日・独自口調・優先規則・委任の強さ・pair は 1 件も置換せず、優先規則の注意を表示する" \
  "$(grep -c '置換した旧既定値' <<<"$custom_out")-$(grep -c '追加制約として重なります' <<<"$custom_out")-$(grep -c '既定（絵文字は控えめ）' "$WORK/custom.md")-$(grep -c '^- 撤回判定ウィンドウ: 30日$' "$WORK/custom.md")-$(grep -c '慎重' "$WORK/custom.md")-$(grep -c '使う（Codex）' "$WORK/custom.md")" "0-1-1-1-1-1"

# 4. --tone gal を選んだ場合は旧既定口調を「ギャル口調」に移行する
cat >"$WORK/gal-keep.md" <<'EOF'
# YOUR TURN!!! 運用プロフィール
## スキルの拡張・優先する規則
- 会話の口調: 既定
EOF
python3 "$SCRIPT" "$WORK/gal-keep.md" --apply --tone gal >/dev/null
check "--tone gal 指定時は旧既定口調を明示の「ギャル口調」へ移行する" \
  "$(grep -c '^- 会話の口調: ギャル口調$' "$WORK/gal-keep.md")" "1"

# 5. 複数リポジトリ（repo-a / repo-b）を交互に点検しても誤報せず、実際の更新・削除だけを検出する
mkdir -p "$WORK/repo-a/.git" "$WORK/repo-a/.your-turn" "$WORK/repo-b/.git" "$WORK/repo-b/.your-turn"
printf '# team A v1\n' >"$WORK/repo-a/.your-turn/stop-rules.md"
printf '# team B v1\n' >"$WORK/repo-b/.your-turn/stop-rules.md"
python3 "$SCRIPT" "$WORK/custom.md" --apply --project "$WORK/repo-a" >/dev/null
python3 "$SCRIPT" "$WORK/custom.md" --apply --project "$WORK/repo-b" >/dev/null
recheck_a="$(python3 "$SCRIPT" "$WORK/custom.md" --apply --project "$WORK/repo-a")"
check "複数リポジトリを交互に実行しても変更が無ければ変更なしになる" \
  "$(grep -c '変更なし' <<<"$recheck_a")" "1"

printf '# team A v2\n' >"$WORK/repo-a/.your-turn/stop-rules.md"
upd_a="$(python3 "$SCRIPT" "$WORK/custom.md" --apply --project "$WORK/repo-a")"
rm -f "$WORK/repo-a/.your-turn/stop-rules.md"
del_a="$(python3 "$SCRIPT" "$WORK/custom.md" --apply --project "$WORK/repo-a")"
check "チーム .your-turn/ の更新および削除の双方を検出し個人の選択を保持する" \
  "$(grep -c 'チーム初期値（\.your-turn/）の変更を検出' <<<"$upd_a")-$(grep -c -- '-> なし' <<<"$del_a")-$(grep -c '慎重' "$WORK/custom.md")" "1-1-1"

# 6. 箇条書きの後ろにあるマーカーでも行ずれせず、将来世代（世代 3）を下げない
cat >"$WORK/after-rules.md" <<'EOF'
# YOUR TURN!!! 運用プロフィール
## Rules
- Conversation tone: standard
# defaults: 1
EOF
python3 "$SCRIPT" "$WORK/after-rules.md" --apply >/dev/null
check "Rules 節の後ろに # defaults: 1 があっても委任項目を壊さず単一マーカーに置換する" \
  "$(grep -c 'your-turn-defaults: 2' "$WORK/after-rules.md")-$(grep -c 'defaults: 1' "$WORK/after-rules.md")-$(grep -c '^- 委任の強さ:' "$WORK/after-rules.md")" "1-0-1"

cat >"$WORK/gen3.md" <<'EOF'
# YOUR TURN!!! 運用プロフィール
<!-- your-turn-defaults: 3 -->
- 会話の口調: 標準
EOF
python3 "$SCRIPT" "$WORK/gen3.md" --apply >/dev/null
check "将来世代（世代 3）のマーカーを世代 2 にダウングレードしない" \
  "$(grep -c '<!-- your-turn-defaults: 3 -->' "$WORK/gen3.md")" "1"

# 7. CRLF 改行コード（末尾改行なしを含む）を維持して移行する
python3 - "$WORK/crlf.md" <<'PY'
import sys
with open(sys.argv[1], "wb") as f:
    f.write("# YOUR TURN!!! 運用プロフィール\r\n## スキルの拡張・優先する規則\r\n- 会話の口調: 標準".encode("utf-8"))
PY
python3 "$SCRIPT" "$WORK/crlf.md" --apply >/dev/null
crlf_ok="$(python3 - "$WORK/crlf.md" <<'PY'
import sys
b = open(sys.argv[1], "rb").read()
lines = b.splitlines(keepends=True)
print("ok" if all(l.endswith(b"\r\n") for l in lines) and len(lines) >= 4 else "bad")
PY
)"
check "CRLF（末尾改行なし）ファイルでも全行 CRLF を維持して移行する" "$crlf_ok" "ok"

exit "$FAILED"
