#!/bin/bash
# yt retro insights（--board 同期 / --since-cursor / --update-cursor）・record・watch と board 自動同期のテスト。
#   bash tests/yt-decisions.test.sh
set -u
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
YT="$ROOT/scripts/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT

export YOUR_TURN_STATE_DIR="$WORK/state"
mkdir -p "$WORK/state" "$WORK/board"

FAILED=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}
# 結果別の件数（そのまま採用|修正して採用|別案|見送り|推奨なし|自由記述）。
# 分類（classify_outcome）の検査用で、製品の出力には無い。$1: 状態ディレクトリ, $2: この時刻以降だけ数える（省略可）
outcome_counts() {
  PYTHONPATH="$ROOT/scripts" python3 -B - "$1" "${2:-}" <<'PY'
import collections, sys
from yt import decisions
from yt.util import iso_ge

rows = decisions.load_decisions(sys.argv[1])
if sys.argv[2]:
    rows = [r for r in rows if iso_ge(str(r.get("repliedAt") or ""), sys.argv[2])]
c = collections.Counter(decisions.classify_outcome(r) for r in rows)
print("|".join(str(c.get(k, 0)) for k in ("adopted_clean", "adopted_modified", "rejected", "deferred", "no_recommendation", "freeform")))
PY
}

check "yt.py --version が plugin.json の版番号を返す" \
  "$(python3 -B "$YT" --version)" \
  "your-turn 12.1.0"

cat >"$WORK/board/pr-o-r-1.json" <<'EOF'
{
  "title": "PR 1",
  "column": "you",
  "ask": "マージしますか？",
  "choices": ["マージする", "保留する"],
  "detail": "おすすめ: マージする\n根拠: PR #1 CI 緑",
  "recommendedChoice": "マージする",
  "reply": "マージする",
  "replyNote": "",
  "repliedAt": "2026-12-01T10:00:00Z",
  "handledAt": ""
}
EOF
cat >"$WORK/board/pr-o-r-2.json" <<'EOF'
{
  "title": "PR 2",
  "column": "you",
  "ask": "進めますか？",
  "choices": ["進める", "差し戻す"],
  "detail": "おすすめ: 進める\n根拠: PR #2 確認済み",
  "recommendedChoice": "進める",
  "reply": "差し戻す",
  "replyNote": "条件見直し",
  "repliedAt": "2026-12-02T11:00:00Z",
  "handledAt": ""
}
EOF
cat >"$WORK/board/done-3.json" <<'EOF'
{
  "title": "Done 3",
  "column": "done",
  "reply": "済んだ",
  "repliedAt": "2026-12-02T12:00:00Z",
  "handledAt": "2026-12-02T12:00:00Z"
}
EOF
cat >"$WORK/board/done-4.json" <<'EOF'
{
  "title": "Done 4",
  "column": "done",
  "reply": "Already done",
  "repliedAt": "2026-12-02T13:00:00Z",
  "handledAt": "2026-12-02T13:00:00Z"
}
EOF

# board pending で自動同期（stdout を汚さない・Already done / 済んだ 除外・重複なし）
pending_out="$(python3 -B "$YT" board pending --board "$WORK/board" --plan)"
jsonl="$WORK/state/decisions-2026-12.jsonl"
line_cnt="$(wc -l <"$jsonl" | tr -d ' ')"
check "board pending が 2 件を decisions JSONL へ自動同期し、済んだ/Already done を除外する" "$line_cnt" "2"
check "board pending --plan の標準出力は JSON だけを保つ" "$(jq -r '.items | map(.id) | join(",")' <<<"$pending_out")" "pr-o-r-1,pr-o-r-2"

# バイト列prefix不変性 + writes と再同期でも既存行は変更されず重複しない
cp "$jsonl" "$WORK/jsonl.before"
printf '{"pr-o-r-1":{"handled":true}}\n' >"$WORK/changes.json"
python3 -B "$YT" board writes --board "$WORK/board" --changes "$WORK/changes.json" >/dev/null
sync_second="$(python3 -B "$YT" retro insights --board "$WORK/board" --json | jq -r '.synced')"
byte_eq="$(python3 -B -c "b=open('$WORK/jsonl.before','rb').read(); a=open('$jsonl','rb').read(); print('ok' if a.startswith(b) and len(a)==len(b) else 'diff')")"
check "重複同期は追加 0 件かつ既存行バイト列を 1 バイトも変更しない" "$(wc -l <"$jsonl" | tr -d ' ')-${sync_second}-${byte_eq}" "2-0-ok"

# M7: board.py 直接実行と yt.py board の完全一致
direct_out="$(python3 -B "$ROOT/scripts/yt/board.py" pending --board "$WORK/board" --plan)"
check "scripts/yt/board.py 直接実行も yt.py board pending --plan と同じ items を出し終了0になる" \
  "$([ "$(jq -c '.items | map(del(.file))' <<<"$direct_out")" = "$(jq -c '.items | map(del(.file))' <<<"$pending_out")" ] && echo match || echo diff)" "match"

# insights --since-cursor --json + --update-cursor 動作確認
sum_json="$(python3 -B "$YT" retro insights --since-cursor --json --update-cursor)"
check "retro insights --since-cursor が未読の 2 件を対象にし、別案を選んだ返事だけを読む一覧に出す" \
  "$(jq -r '[.total, (.steeringExamples | map(.id + ":" + .outcome) | join(","))] | join("-")' <<<"$sum_json")" \
  "2-pr-o-r-2:rejected"

cursor_val="$(jq -r '.last_retro_at' "$WORK/state/retro-state.json")"
check "--update-cursor が最新 repliedAt を retro-state.json に保存する" "$cursor_val" "2026-12-02T11:00:00Z"

# 2 回目カーソル基準の insights は 0 件、空集計に --update-cursor しても cursor を未来へ進めない
sum_after="$(python3 -B "$YT" retro insights --since-cursor --json --update-cursor)"
cursor_after_empty="$(jq -r '.last_retro_at' "$WORK/state/retro-state.json")"
check "更新直後の cursor 基準 insights は 0 件を返し last_retro_at を保持する" \
  "$(jq -r '.total' <<<"$sum_after")-${cursor_after_empty}" "0-2026-12-02T11:00:00Z"

# M4: cursor より前の遅着・同一時刻の新規項目も summarized_keys により漏れなく拾う
cp "$jsonl" "$WORK/jsonl.pre_late"
cat >"$WORK/board/note-late.json" <<'EOF'
{
  "title": "Late Item",
  "column": "you",
  "ask": "反映しますか？",
  "choices": ["反映する", "待つ"],
  "detail": "おすすめ: 反映する\n根拠: doc チェック完了",
  "recommendedChoice": "反映する",
  "reply": "反映する",
  "repliedAt": "2026-12-01T08:00:00Z",
  "handledAt": ""
}
EOF
python3 -B "$YT" retro insights --board "$WORK/board" --json >/dev/null
byte_append_ok="$(python3 -B -c "b=open('$WORK/jsonl.pre_late','rb').read(); a=open('$jsonl','rb').read(); print('ok' if a.startswith(b) and len(a)>len(b) else 'diff')")"
sum_late="$(python3 -B "$YT" retro insights --since-cursor --json --update-cursor)"
check "遅着した過去日時の新規判断も追記バイト列不変を保ちつつ対象に拾われる" \
  "${byte_append_ok}-$(jq -r '[.total, (.steeringExamples | length)] | join("-")' <<<"$sum_late")" \
  "ok-1-0"

cat >"$WORK/board/note-5.json" <<'EOF'
{
  "title": "Note 5",
  "column": "you",
  "ask": "公開しますか？",
  "choices": ["公開する", "待つ"],
  "detail": "おすすめ: 公開する\n根拠: doc チェック完了",
  "recommendedChoice": "公開する",
  "reply": "公開する",
  "repliedAt": "2026-12-03T09:00:00Z",
  "handledAt": ""
}
EOF
python3 -B "$YT" retro insights --board "$WORK/board" --json >/dev/null
sum_new="$(python3 -B "$YT" retro insights --since-cursor --json)"
check "新着追加後の cursor 基準 insights は追加分 1 件だけを対象にする" \
  "$(jq -r '[.total, (.steeringExamples | length)] | join("-")' <<<"$sum_new")" \
  "1-0"

# M4: save_retro_state はロック内で最新状態をマージし古い書き込み順序でもキー和集合と最大カーソルを失わない
merge_ok="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/state" <<'PY'
import sys
from yt import retro

sdir = sys.argv[1]
retro.save_retro_state("2026-12-05T00:00:00Z", summarized_keys=["k2\x002026-12-05T00:00:00Z"], out_dir=sdir)
retro.save_retro_state("2026-12-04T00:00:00Z", summarized_keys=["k1\x002026-12-04T00:00:00Z"], out_dir=sdir)
st = retro.load_retro_state(out_dir=sdir)
print(st["last_retro_at"] + "|" + str(all(k in st["summarized_keys"] for k in ("k1\x002026-12-04T00:00:00Z", "k2\x002026-12-05T00:00:00Z"))))
PY
)"
check "save_retro_state がロック内マージで最大カーソルとキー和集合を保持する" "$merge_ok" "2026-12-05T00:00:00Z|True"

# M6: UTC 基準比較（オフセット混在時も文字列順ではなく瞬間比較でカーソルとフィルタを扱う）
tz_res="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/tz-state" <<'PY'
import json, os, sys
from yt import retro

tdir = sys.argv[1]
os.makedirs(tdir, exist_ok=True)
open(os.path.join(tdir, "decisions-2026-12.jsonl"), "w", encoding="utf-8").write(
    "\n".join([
        json.dumps({"id": "t1", "ask": "a", "reply": "r1", "recommended": "r1", "adopted": True, "repliedAt": "2026-12-09T01:00:00+09:00"}),
        json.dumps({"id": "t2", "ask": "b", "reply": "r2", "recommended": "r2", "adopted": False, "repliedAt": "2026-12-08T20:00:00Z"}),
    ]) + "\n"
)
retro.save_retro_state("2026-12-09T01:00:00+09:00", out_dir=tdir)
retro.save_retro_state("2026-12-08T20:00:00Z", out_dir=tdir)
st = retro.load_retro_state(out_dir=tdir)

import io, contextlib
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    retro.main_insights(["--since", "2026-12-08T18:00:00Z", "--state-dir", tdir, "--json"])
cnt = json.loads(buf.getvalue())["total"]
print(f"{st['last_retro_at']}|{cnt}")
PY
)"
check "M6: UTC 瞬間比較により +09:00 と Z の混在でもカーソル最大値と --since 境界を誤らない" "$tz_res" "2026-12-08T20:00:00Z|1"

# R5-RegM4: history-less board item compares repliedAt vs handledAt in UTC so recommendation is preserved
mkdir -p "$WORK/tz-collect-board" "$WORK/tz-collect-state"
cat >"$WORK/tz-collect-board/item-tz.json" <<'EOF'
{
  "title": "TZ Compare",
  "column": "you",
  "ask": "進めますか？",
  "choices": ["進める", "待つ"],
  "detail": "おすすめ: 進める\n根拠: doc OK",
  "recommendedChoice": "進める",
  "reply": "進める",
  "repliedAt": "2026-12-08T20:00:00Z",
  "handledAt": "2026-12-09T01:00:00+09:00"
}
EOF
tz_collect_out="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/tz-collect-board" "$WORK/tz-collect-state" <<'PY'
import contextlib, io, json, sys
from yt import decisions, retro

bdir, sdir = sys.argv[1], sys.argv[2]
rows = decisions.exported_replies(bdir)
decisions.sync_board_decisions([bdir], out_dir=sdir)
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    retro.main_insights(["--state-dir", sdir, "--json"])
summary = json.loads(buf.getvalue())
print(f"{rows[0]['recommended']}|{summary['total']}|{len(summary['steeringExamples'])}")
PY
)"
check "R5-RegM4: 履歴なし項目でも repliedAt > handledAt を UTC 比較しおすすめを落とさない（そのまま採用として記録される）" \
  "$tz_collect_out|$(outcome_counts "$WORK/tz-collect-state")" "進める|1|0|1|0|0|0|0|0"

# --- 入力の検証と状態ファイルの保護
bad_now_rc="$(python3 -B "$YT" retro insights --now "not-a-date" --json >/dev/null 2>&1; echo "$?")"
empty_now_rc="$(python3 -B "$YT" retro insights --now "" --json >/dev/null 2>&1; echo "$?")"
check "insights: 不正・空文字の --now は終了コード 2 を返す" "${bad_now_rc}-${empty_now_rc}" "2-2"

removed_rc=""
for opt in "--nudge" "--strict" "--days 7"; do
  # shellcheck disable=SC2086
  removed_rc="${removed_rc}$(python3 -B "$YT" retro insights $opt --json >/dev/null 2>&1; echo "$?")"
done
check "insights: v8.0.0 で廃止したオプション（--nudge・--strict・--days）は終了コード 2 で拒否する" "$removed_rc" "222"

CORRUPT_STATE="$WORK/corrupt-state"
mkdir -p "$CORRUPT_STATE"
cp "$jsonl" "$CORRUPT_STATE/decisions-2026-12.jsonl"
printf '{broken-json' >"$CORRUPT_STATE/retro-state.json"
corrupt_rc="$(python3 -B "$YT" retro insights --state-dir "$CORRUPT_STATE" --update-cursor --json >/dev/null 2>&1; echo "$?")"
corrupt_body="$(cat "$CORRUPT_STATE/retro-state.json")"
check "insights: 破損した retro-state.json があるときは --update-cursor を拒否し既存ファイルを上書きしない" \
  "${corrupt_rc}|${corrupt_body}" \
  "1|{broken-json"

# 9. insights --since に実在しない日付（2026-02-30）を渡した場合は更新せず終了する
BAD_SINCE_STATE="$WORK/bad-since-state"
mkdir -p "$BAD_SINCE_STATE"
cp "$jsonl" "$BAD_SINCE_STATE/decisions-2026-12.jsonl"
bad_since_rc="$(python3 -B "$YT" retro insights --since "2026-02-30" --state-dir "$BAD_SINCE_STATE" --update-cursor --json >/dev/null 2>&1; echo "$?")"
check "insights: 実在しない --since 2026-02-30 は拒否し retro-state.json を作成しない" \
  "${bad_since_rc}|$([ ! -e "$BAD_SINCE_STATE/retro-state.json" ] && echo nostate || echo hasstate)" \
  "2|nostate"

# 10. 出題時スナップショット復元
INS_BOARD="$WORK/ins-board/items"
INS_STATE="$WORK/ins-state"
mkdir -p "$INS_BOARD" "$INS_STATE"
cat >"$INS_BOARD/issue-SNAP-1.json" <<'EOF'
{
  "title": "認証方式の選択",
  "column": "you",
  "state": "s1",
  "detail": "おすすめ: 案 A\n根拠: 既存実装と整合",
  "choices": ["A：既存と同じ方式で書く", "B：新規ライブラリを入れる"],
  "recommendedChoice": "A：既存と同じ方式で書く"
}
EOF
cat >"$INS_BOARD/issue-CIRC-1.json" <<'EOF'
{
  "title": "レビュー再依頼",
  "column": "you",
  "state": "s2",
  "detail": "おすすめ: ①\n根拠: 差分あり",
  "choices": ["① レビューを依頼する", "② 今は直さない"],
  "recommendedChoice": "① レビューを依頼する",
  "reply": "① レビューを依頼する",
  "replyNote": "テスト結果も添えて",
  "repliedAt": "2026-12-10T01:00:00Z"
}
EOF
# 1 回目同期: issue-SNAP-1 は未返事なのでスナップショットのみ保存、issue-CIRC-1 は条件付き採用で記録
python3 -B "$YT" retro insights --board "$WORK/ins-board" --state-dir "$INS_STATE" --json >/dev/null
# 2 回目同期: issue-SNAP-1 が列移動（done）＋返事された状態で同期 -> スナップショットから recommended を復元
cat >"$INS_BOARD/issue-SNAP-1.json" <<'EOF'
{
  "title": "認証方式の選択",
  "column": "done",
  "state": "s1",
  "detail": "対応済み",
  "choices": [],
  "reply": "A：既存と同じ方式で書く",
  "replyNote": "",
  "repliedAt": "2026-12-10T02:00:00Z"
}
EOF
python3 -B "$YT" retro insights --board "$WORK/ins-board" --state-dir "$INS_STATE" --json >/dev/null
ins_json="$(python3 -B "$YT" retro insights --state-dir "$INS_STATE" --now "2026-12-10T12:00:00Z" --json -)"
check "列移動後もスナップショットからおすすめを復元し、そのまま採用 1 件・修正して採用 1 件に分類する" \
  "$(jq -r '.steeringExamples | map(.id + ":" + .outcome) | join(",")' <<<"$ins_json")|$(outcome_counts "$INS_STATE")" \
  "issue-CIRC-1:adopted_modified|1|1|0|0|0|0"

# 分類精度: skip 実務返事、replyNote での「やらない」
guard_out="$(PYTHONPATH="$(dirname "$YT")" python3 -B - <<'PY'
from yt.decisions import classify_outcome
o1 = classify_outcome({"reply": "skip していたテストを有効化する", "recommended": "", "adopted": False, "replyNote": ""})
o2 = classify_outcome({"reply": "skip for now", "recommended": "", "adopted": False, "replyNote": ""})
o3 = classify_outcome({"reply": "", "recommended": "", "adopted": False, "replyNote": "やらない"})
o4 = classify_outcome({"reply": "", "recommended": "", "adopted": False, "replyNote": "ここはどう思う？"})
print(f"{o1}|{o2}|{o3}|{o4}")
PY
)"
check "skip 実務返事・replyNote 見送り・自由記述の分類が正確" "$guard_out" "no_recommendation|deferred|deferred|freeform"

# 11. 実運用回帰: freeform 分離・連打統合（別 askVersion は非統合）
REGR_CHECK="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK" "$YT" <<'PY'
import sys
from yt.decisions import coalesce_replies, classify_outcome

work, yt = sys.argv[1], sys.argv[2]

# (b) 選択肢未選択の自由入力（ログ貼り付け・相談）は rejected でなく freeform
assert classify_outcome({"reply": "", "replyNote": "$ terraform output ...", "recommended": "A", "choices": ["A", "B"]}) == "freeform"
assert classify_outcome({"reply": "", "replyNote": "やらない", "recommended": "A", "choices": ["A", "B"]}) == "deferred"
assert classify_outcome({"reply": "完了した", "replyNote": "", "recommended": "", "choices": ["完了した"]}) == "no_recommendation"

# (c) 連打重複統合（同一 id・同一質問の短時間再保存を 1 件化し、別 askVersion は潰さない）
coal = coalesce_replies([
    {"id": "pr-x-1", "repliedAt": "2026-12-11T09:41:03Z", "reply": "A", "state": "s1"},
    {"id": "pr-x-1", "repliedAt": "2026-12-11T09:41:11Z", "reply": "A", "replyNote": "補足", "state": "s1"},
])
assert len(coal) == 1 and coal[0]["replyNote"] == "補足"
coal_diff_av = coalesce_replies([
    {"id": "pr-x-2", "repliedAt": "2026-12-11T09:41:03Z", "reply": "A", "state": "", "askVersion": "ver_aaaaaaaa"},
    {"id": "pr-x-2", "repliedAt": "2026-12-11T09:41:30Z", "reply": "B", "state": "", "askVersion": "ver_bbbbbbbb"},
])
assert len(coal_diff_av) == 2

print("ALL_OK")
PY
)"
check "実運用回帰（freeform分離・連打統合）がすべて通る" "$REGR_CHECK" "ALL_OK"

# --- yt retro watch（ガードレール・文書ルールの台帳） ---
WSTATE="$WORK/watch-state"
mkdir -p "$WSTATE"
cat >"$WSTATE/decisions-2026-12.jsonl" <<'EOF'
{"id":"pr-acme-1","title":"DB マイグレーション","repliedAt":"2026-12-10T01:00:00Z","recommended":"マージする","reply":"人のレビューを待つ","replyNote":"","adopted":false,"choices":["マージする","人のレビューを待つ"]}
{"id":"pr-acme-2","title":"通常バグ修正","repliedAt":"2026-12-12T02:00:00Z","recommended":"マージする","reply":"マージする","replyNote":"","adopted":true,"choices":["マージする","待つ"]}
EOF

w_regex="$(python3 -B "$YT" retro watch add --state-dir "$WSTATE" --id old-rx --label "正規表現の監視" --signal watch --since 2026-12-12 2>&1; echo "exit=$?")"
check "watch add: manual / stop-log:<hook> 以外の --signal は exit 2 で拒否する" "$(grep -c 'exit=2' <<<"$w_regex")" "1"

# --signal 省略時は manual（機械計測なしの台帳）で登録する
w_ok="$(python3 -B "$YT" retro watch add --state-dir "$WSTATE" --id db-mig --label "DBマイグレーション差し戻し" --since 2026-12-12 --target ".github/workflows/ci.yml")"
check "watch add: --signal 省略時は manual で登録し、正規表現の欄を持たない" \
  "$(jq -r '"\(.id)|\(.signal)|\(.target)|\(has("match"))"' <<<"$w_ok")" "db-mig|manual|.github/workflows/ci.yml|false"
w_dup="$(python3 -B "$YT" retro watch add --state-dir "$WSTATE" --id db-mig --label "重複" --since 2026-12-12 2>&1; echo "exit=$?")"
check "watch add: 同じ id の二重登録は exit 2 で拒否する" "$(grep -c 'exit=2' <<<"$w_dup")" "1"

# insights --update-cursor 後も watches が消えない
python3 -B "$YT" retro insights --state-dir "$WSTATE" --update-cursor >/dev/null
check "watch list: insights --update-cursor 後も watches が保持される" \
  "$(python3 -B "$YT" retro watch list --state-dir "$WSTATE" --json | jq -r '.[0].id')" "db-mig"

w_ins="$(python3 -B "$YT" retro insights --state-dir "$WSTATE" --since 2026-12-12 --tz Z --json -)"
w_md="$(python3 -B "$YT" retro insights --state-dir "$WSTATE" --since 2026-12-12 --tz Z)"
check "watch insights: manual は機械計測なし（unknown）の手動点検対象として出る" \
  "$(jq -r '.watches[0] | "\(.id)|\(.signal)|\(.evaluation)"' <<<"$w_ins")|$(grep -c '⏳ `db-mig`' <<<"$w_md")" \
  "db-mig|manual|unknown|1"

# close 後は active 一覧・insights から外れ、--all で closed 確認可能
python3 -B "$YT" retro watch close db-mig --state-dir "$WSTATE" --reason "Squawk CI 導入" >/dev/null
check "watch close: active 一覧から外れる" \
  "$(python3 -B "$YT" retro watch list --state-dir "$WSTATE" --json | jq 'length')" "0"
check "watch close: --all で closedReason が残る" \
  "$(python3 -B "$YT" retro watch list --state-dir "$WSTATE" --all --json | jq -r '.[0] | "\(.status)|\(.closedReason)"')" \
  "closed|Squawk CI 導入"

w_reclose="$(python3 -B "$YT" retro watch close db-mig --state-dir "$WSTATE" --reason "上書き" 2>&1; echo "exit=$?")"
check "watch close: 既に closed の ID は上書きせず exit 2 で拒否する" "$(grep -c 'exit=2' <<<"$w_reclose")" "1"

BROKEN_WSTATE="$WORK/watch-broken"
mkdir -p "$BROKEN_WSTATE"
echo "{broken" >"$BROKEN_WSTATE/retro-state.json"
w_broken="$(python3 -B "$YT" retro watch close db-mig --state-dir "$BROKEN_WSTATE" 2>&1; echo "exit=$?")"
check "watch close: 破損 retro-state.json ではトレースバックせず exit 1 で止める" "$(grep -c 'exit=1' <<<"$w_broken")" "1"

# v7 以前に登録された正規表現の監視（signal 欄なし・match あり）が残っていても、落ちずに台帳として出す
WLEGACY="$WORK/watch-legacy-state"
mkdir -p "$WLEGACY"
cp "$WSTATE/decisions-2026-12.jsonl" "$WLEGACY/decisions-2026-12.jsonl"
cat >"$WLEGACY/retro-state.json" <<'EOF'
{"watches":[{"id":"legacy-rx","label":"旧い正規表現の監視","since":"2026-12-02T00:00:00Z","signal":"watch","match":"DB マイグレーション","domain":"pr_merge","seedId":"pr-acme-1","status":"active"}]}
EOF
wl_json="$(python3 -B "$YT" retro insights --state-dir "$WLEGACY" --json -)"
wl_md="$(python3 -B "$YT" retro insights --state-dir "$WLEGACY")"
check "watch insights: v7 以前の正規表現の監視は、数えずに手動点検対象（unknown）として出す" \
  "$(jq -r '.watches[0] | "\(.id)|\(.signal)|\(.evaluation)|\(has("recurrenceCount"))"' <<<"$wl_json")|$(grep -c '⏳ `legacy-rx`' <<<"$wl_md")" \
  "legacy-rx|manual|unknown|false|1"
wl_list="$(python3 -B "$YT" retro watch list --state-dir "$WLEGACY")"
wl_list_json="$(python3 -B "$YT" retro watch list --state-dir "$WLEGACY" --json)"
check "watch list: v7 以前の正規表現の監視（signal=watch）は manual として出す" \
  "$(grep -c 'signal=watch\|match=' <<<"$wl_list")|$(grep -c 'legacy-rx' <<<"$wl_list")|$(jq -r '.[0].signal' <<<"$wl_list_json")" \
  "0|1|manual"

# --now 指定時は未来レコードを対象から除外する
WBUG="$WORK/watch-bug-state"
mkdir -p "$WBUG"
cat >"$WBUG/decisions-2026-12.jsonl" <<'EOF'
{"id":"pr-b1","title":"CodeRabbit review wait","repliedAt":"2026-12-10T01:00:00Z","recommended":"Wait for CodeRabbit","reply":"Run review now","replyNote":"","adopted":false,"choices":["Wait for CodeRabbit","Run review now"]}
{"id":"pr-b2","title":"coderabbit lowercase recurrence","repliedAt":"2026-12-12T02:00:00Z","recommended":"Wait for coderabbit","reply":"Run review now","replyNote":"","adopted":false,"choices":["Wait for coderabbit","Run review now"]}
{"id":"pr-b3","title":"CodeRabbit adopted with URL note","repliedAt":"2026-12-12T03:00:00Z","recommended":"Run CodeRabbit","reply":"Run CodeRabbit","replyNote":"https://example.com/comment/1","adopted":true,"choices":["Run CodeRabbit","Skip"]}
{"id":"pr-b4","title":"Future release check","repliedAt":"2026-12-15T10:00:00Z","recommended":"Announce","reply":"Skip","replyNote":"","adopted":false,"choices":["Announce","Skip"]}
EOF
wb_now="$(python3 -B "$YT" retro insights --state-dir "$WBUG" --now "2026-12-12T06:00:00Z" --json -)"
check "insights --now: 指定時刻より未来のレコードを対象と読む一覧の両方から除外する" \
  "$(jq -r '"\(.total)|\(.steeringExamples | map(.id) | join(","))"' <<<"$wb_now")" \
  "3|pr-b1,pr-b2,pr-b3"

# --- Issue #144: 結果 6 種の分類・docs/output-usage.md 契約テスト ---
p2_res="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$ROOT" "$WORK" <<'PY'
import json, os, re, subprocess, sys
root, work = sys.argv[1], sys.argv[2]
from yt import decisions as d

errs = []

# 2. outcome 6 種 enum 全網羅
enum_cases = {
    "adopted_clean": {"reply": "A", "recommended": "A", "adopted": True},
    "adopted_modified": {"reply": "A", "recommended": "A", "adopted": True, "replyNote": "条件付き"},
    "rejected": {"reply": "B", "recommended": "A", "adopted": False},
    "deferred": {"reply": "やらない", "recommended": "A", "adopted": False},
    "no_recommendation": {"reply": "A", "recommended": "", "choices": ["A", "B"]},
    "freeform": {"reply": "", "replyNote": "相談メモ"},
}
for want, row in enum_cases.items():
    got = d.classify_outcome(row)
    if got != want:
        errs.append(f"enum-{want}-got-{got}")

# 見送り推奨への同意は adopted_clean
if d.classify_outcome({"reply": "やらない", "recommended": "やらない", "adopted": True}) != "adopted_clean":
    errs.append("defer-rec-adopted")

# 3. 返事（そのまま採用・推奨なし・自由記述）の分類と、insights の --json / --json - の一致
cdir = os.path.join(work, "contract-state")
os.makedirs(cdir, exist_ok=True)
rows_421 = [
    {"schemaVersion": 2, "id": "pr-c-1", "repliedAt": "2026-12-01T01:00:00Z", "reply": "マージする", "replyNote": "", "recommended": "マージする", "adopted": True, "title": "PR 1", "url": "https://github.com/acme/app/pull/1", "choices": ["マージする", "待つ"], "stopReason": "irreversible", "recommendedStatus": "resolved"},
    {"schemaVersion": 2, "id": "pr-c-2", "repliedAt": "2026-12-01T02:00:00Z", "reply": "確認した", "replyNote": "", "recommended": "", "adopted": False, "title": "PR 2", "url": "https://github.com/acme/app/pull/2", "choices": ["確認した", "待つ"], "stopReason": "irreversible", "recommendedStatus": "unmatched"},
    {"schemaVersion": 2, "id": "pr-c-3", "repliedAt": "2026-12-01T03:00:00Z", "reply": "承知", "replyNote": "", "recommended": "", "adopted": False, "title": "PR 3", "url": "https://github.com/acme/app/pull/3", "choices": ["承知"], "stopReason": "irreversible", "recommendedStatus": "explicit_none"},
    {"schemaVersion": 2, "id": "pr-c-4", "repliedAt": "2026-12-01T04:00:00Z", "reply": "", "replyNote": "メモだけ", "recommended": "", "adopted": False, "title": "PR 4", "url": "https://github.com/acme/app/pull/4", "stopReason": "irreversible", "recommendedStatus": "no_recommendation"},
]
with open(os.path.join(cdir, "decisions-2026-12.jsonl"), "w", encoding="utf-8") as f:
    for r in rows_421:
        f.write(json.dumps(r, ensure_ascii=False) + "\n")

yt = os.path.join(root, "scripts", "yt.py")
sum_j = json.loads(subprocess.check_output([sys.executable, "-B", yt, "retro", "insights", "--state-dir", cdir, "--json"], text=True))
ins_j = json.loads(subprocess.check_output([sys.executable, "-B", yt, "retro", "insights", "--state-dir", cdir, "--json", "-"], text=True))
ins_md = subprocess.check_output([sys.executable, "-B", yt, "retro", "insights", "--state-dir", cdir], text=True)

got_outcomes = [d.classify_outcome(r) for r in d.load_decisions(cdir)]
if got_outcomes != ["adopted_clean", "no_recommendation", "no_recommendation", "freeform"]:
    errs.append(f"outcomes-4-mismatch:{got_outcomes}")
if sum_j != ins_j:
    errs.append("json-dash-mismatch")
if (ins_j["total"], [e["id"] for e in ins_j["steeringExamples"]]) != (4, ["pr-c-4"]):
    errs.append(f"insights-4-mismatch:{ins_j['total']},{ins_j['steeringExamples']}")
if "pr-c-4" not in ins_md:
    errs.append("missing-reading-row")

# 4. 見送り推奨への同意は、そのまま採用として読む一覧に入らない
ddir = os.path.join(work, "defer-agree-state")
os.makedirs(ddir, exist_ok=True)
with open(os.path.join(ddir, "decisions-2026-12.jsonl"), "w", encoding="utf-8") as f:
    f.write(json.dumps({"schemaVersion": 2, "id": "slack-d-1", "repliedAt": "2026-12-01T01:00:00Z", "reply": "やらない", "replyNote": "", "recommended": "やらない", "adopted": True, "title": "見送り推奨", "choices": ["やる", "やらない"]}, ensure_ascii=False) + "\n")
ds = json.loads(subprocess.check_output([sys.executable, "-B", yt, "retro", "insights", "--state-dir", ddir, "--json"], text=True))
if ds["total"] != 1 or ds["steeringExamples"]:
    errs.append(f"defer-agree-mismatch:{ds}")

# 6. docs/output-usage.md JSON コードブロックのキー集合契約テスト
doc_txt = open(os.path.join(root, "docs", "output-usage.md"), encoding="utf-8").read()
bt3 = chr(96) * 3
blocks = re.findall(bt3 + r"json\n(.*?)\n" + bt3, doc_txt, re.S)
parsed_blocks = []
for b in blocks:
    try:
        parsed_blocks.append(json.loads(b))
    except ValueError as e:
        errs.append(f"doc-json-invalid:{e}")

# insights --json のブロックを特定してキー集合一致を検証
sum_blocks = [b for b in parsed_blocks if isinstance(b, dict) and "steeringExamples" in b and "nonBoard" in b]
if len(sum_blocks) != 1 or set(sum_blocks[0].keys()) != set(sum_j.keys()):
    errs.append(f"doc-insights-keys-mismatch:{len(sum_blocks)}")

# decisions-*.jsonl のブロックを特定して実際の sync 出力キー集合と一致検証
dec_blocks = [b for b in parsed_blocks if isinstance(b, dict) and "repliedAt" in b and "outcome" in b]
bdir = os.path.join(work, "contract-board")
s2dir = os.path.join(work, "contract-sync-state")
os.makedirs(bdir, exist_ok=True)
with open(os.path.join(bdir, "pr-acme-payments-42.json"), "w", encoding="utf-8") as f:
    json.dump({"title": "t", "url": "https://github.com/acme/payments/pull/42", "column": "you", "state": "abc", "detail": "おすすめ: マージする", "choices": ["マージする", "人のレビューを頼む"], "recommendedChoice": "マージする", "reply": "マージする", "replyNote": "", "repliedAt": "2026-12-09T01:00:00Z"}, f)
d.sync_board_decisions([bdir], out_dir=s2dir)
actual_dec = json.loads(open(os.path.join(s2dir, "decisions-2026-12.jsonl"), encoding="utf-8").readline())
actual_dec_keys = set(actual_dec.keys()) - {"detail", "askVersion", "replyId"}  # 任意オプショナル欄
if len(dec_blocks) != 1 or set(dec_blocks[0].keys()) != actual_dec_keys:
    errs.append(f"doc-decisions-keys-mismatch:doc={sorted(dec_blocks[0].keys()) if dec_blocks else []},actual={sorted(actual_dec_keys)}")

# 7. スナップショットの askVersion 不一致時は別質問のおすすめを誤注入しない
s3dir = os.path.join(work, "snap-av-state")
b3dir = os.path.join(work, "snap-av-board")
os.makedirs(s3dir, exist_ok=True)
os.makedirs(b3dir, exist_ok=True)
with open(os.path.join(s3dir, "item-snapshots.json"), "w", encoding="utf-8") as f:
    json.dump({"issue-AV-1": {"state": "", "askVersion": "newver000001", "stopReason": "routine", "choices": ["新案"], "recommended": "新案", "capturedAt": "2026-12-10T05:00:00Z"}}, f)
with open(os.path.join(b3dir, "issue-AV-1.json"), "w", encoding="utf-8") as f:
    json.dump({"title": "AV", "column": "done", "replies": [{"replyId": "r_old_1", "askVersion": "oldver000001", "reply": "旧案", "replyNote": "", "repliedAt": "2026-12-10T01:00:00Z", "state": "", "detail": "", "choices": ["旧案", "別案"]}]}, f)
d.sync_board_decisions([b3dir], out_dir=s3dir)
av_rec = json.loads(open(os.path.join(s3dir, "decisions-2026-12.jsonl"), encoding="utf-8").readline())
if av_rec.get("recommended") != "" or av_rec.get("replyId") != "r_old_1" or av_rec.get("askVersion") != "oldver000001":
    errs.append(f"snap-askversion-leak:{av_rec}")

print("errs=" + (",".join(errs) if errs else "none"))
PY
)"
check "Issue#144: 6種enum・返事の分類・docs JSON契約がすべて成立する" "$p2_res" "errs=none"


# v5.0.0: 上流 stopReason(scope)、yt retro record のボード返事との分離、watch --signal stop-log/manual
V5_BOARD="$WORK/v5-board"
V5_STATE="$WORK/v5-state"
V5_STOPLOG="$WORK/v5-stop-log.jsonl"
mkdir -p "$V5_BOARD" "$V5_STATE"
cat >"$V5_BOARD/rel-acme-1.json" <<'EOF'
{"title":"段階範囲の切り分け","url":"https://github.com/acme/app/issues/99","column":"done","replies":[
  {"replyId":"r1","askVersion":"av1","repliedAt":"2026-12-16T01:00:00Z","reply":"やり直す","replyNote":"先に既存範囲だけ切る","state":"s1","detail":"おすすめ: 一括で進める","choices":["一括で進める","やり直す"],"recommendedChoice":"一括で進める","stopReason":"scope"},
  {"replyId":"r2","askVersion":"av2","repliedAt":"2026-12-16T02:00:00Z","reply":"一括で進める","replyNote":"","state":"s2","detail":"おすすめ: 一括で進める","choices":["一括で進める","やり直す"],"recommendedChoice":"一括で進める","stopReason":"scope"}
]}
EOF
for i in $(seq 1 10); do
  idx="$(printf '%02d' "$i")"
  cat >"$V5_BOARD/issue-rt-${idx}.json" <<EOF
{"title":"定型トリアージ ${idx}","url":"https://github.com/acme/app/issues/${i}","column":"done","replies":[
  {"replyId":"rt${idx}","askVersion":"avrt${idx}","repliedAt":"2026-12-16T03:${idx}:00Z","reply":"着手する","replyNote":"","state":"","detail":"おすすめ: 着手する","choices":["着手する","見送る"],"recommendedChoice":"着手する","stopReason":"routine"}
]}
EOF
done
python3 -B "$YT" retro insights --board "$V5_BOARD" --state-dir "$V5_STATE" --json >/dev/null
ins_before_fail="$(python3 -B "$YT" retro insights --state-dir "$V5_STATE" --now 2026-12-17T00:00:00Z --json -)"
check "v5.0.0: 上流 stopReason(scope) が記録され、別案を選んだ返事が読む一覧に出る" \
  "$(jq -r '[.total, (.steeringExamples | map("\(.id):\(.stopReason):\(.outcome)") | join(","))] | join("|")' <<<"$ins_before_fail")" \
  "12|rel-acme-1:scope:rejected"

# yt retro record で agreed / failed_autonomy / other_decision を追記
python3 -B "$YT" retro record --state-dir "$V5_STATE" --kind agreed --title "API は v2 パスに切る" --stop-reason policy --at "2026-12-16T04:00:00Z" >/dev/null
python3 -B "$YT" retro record --state-dir "$V5_STATE" --kind failed_autonomy --title "担当 Issue を誤って自動クローズしかけた" --url "https://github.com/acme/app/issues/77" --stop-reason routine --source retro --at "2026-12-10T04:05:00Z" >/dev/null
python3 -B "$YT" retro record --state-dir "$V5_STATE" --kind other_decision --title "監視しきい値を 5% に維持" --at "2026-12-16T04:10:00Z" >/dev/null

sum_after_rec="$(python3 -B "$YT" retro insights --state-dir "$V5_STATE" --json)"
ins_since_rec="$(STOP_LOG_FILE="$V5_STOPLOG" python3 -B "$YT" retro insights --state-dir "$V5_STATE" --since 2026-12-15 --tz Z --now 2026-12-17T00:00:00Z --json -)"
check "v5.0.0: retro record の 3 種はボードの返事の件数に混ざらず、--since より前の記録は対象外になる" \
  "$(jq -r '[.total, (.steeringExamples | length), .nonBoard.total, .nonBoard.agreed, .nonBoard.failedAutonomy, .nonBoard.otherDecision] | join("|")' <<<"$sum_after_rec")|$(jq -r '[.nonBoard.total, .nonBoard.failedAutonomy] | join("|")' <<<"$ins_since_rec")" \
  "12|1|3|1|1|1|2|0"

# stop-log 未作成時は stop-log:<hook> が廃止候補 (zeroFire=true) にならず unknown になる
python3 -B "$YT" retro watch add --state-dir "$V5_STATE" --id w-hook-active --label "公開漏れ検査" --signal "stop-log:public-post-guard" --target "hooks/public-post-guard.py" --since 2026-12-16 >/dev/null
python3 -B "$YT" retro watch add --state-dir "$V5_STATE" --id w-hook-zero --label "旧ガード" --signal "stop-log:legacy-unused-guard" --target "hooks/legacy.py" --since 2026-12-16 >/dev/null
python3 -B "$YT" retro watch add --state-dir "$V5_STATE" --id w-manual --label "手動設計原則" --signal manual --target "CLAUDE.md" --since 2026-12-16 >/dev/null
v5_no_log_json="$(STOP_LOG_FILE="$WORK/nonexistent-stop-log.jsonl" python3 -B "$YT" retro insights --state-dir "$V5_STATE" --now 2026-12-17T00:00:00Z --json -)"
check "v5.0.0: stop-log 未生成時は stop-log:<hook> も zeroFire=true にせず evaluation=unknown を返す" \
  "$(jq -r '.watches | map("\(.id):\(.evaluation // "-"):\(has("zeroFire"))") | join("|")' <<<"$v5_no_log_json")" \
  "w-hook-active:unknown:false|w-hook-zero:unknown:false|w-manual:unknown:false"

# watch --signal stop-log:<hook> と manual の登録・評価（stop-log 実在時）
cat >"$V5_STOPLOG" <<'EOF'
{"ts":"2026-12-16T05:00:00Z","hook":"public-post-guard","decision":"deny","reason":"blocked"}
{"ts":"2026-12-16T06:00:00Z","hook":"public-post-guard","decision":"deny","reason":"blocked"}
EOF
v5_watch_json="$(STOP_LOG_FILE="$V5_STOPLOG" python3 -B "$YT" retro insights --state-dir "$V5_STATE" --now 2026-12-17T00:00:00Z --json -)"
v5_watch_md="$(STOP_LOG_FILE="$V5_STOPLOG" python3 -B "$YT" retro insights --state-dir "$V5_STATE" --now 2026-12-17T00:00:00Z)"
check "v5.0.0: watch --signal stop-log:<hook> の発火件数/発火ゼロ廃止候補と manual の unknown 表示が動作する" \
  "$(jq -r '.watches | map("\(.id):\(.signal):\(.fireCount // .evaluation):\(if has("zeroFire") then (.zeroFire | tostring) else "-" end):\(.target)") | join("|")' <<<"$v5_watch_json")|$(grep -c '🛡️ `w-hook-active`' <<<"$v5_watch_md")|$(grep -c '⚪ `w-hook-zero`' <<<"$v5_watch_md")|$(grep -c '⏳ `w-manual`' <<<"$v5_watch_md")" \
  "w-hook-active:stop-log:public-post-guard:2:false:hooks/public-post-guard.py|w-hook-zero:stop-log:legacy-unused-guard:0:true:hooks/legacy.py|w-manual:manual:unknown:-:CLAUDE.md|1|1|1"

# v5.0.2: undoneReplies による同期済み返事の取消、stop-log:board-guard の your-turn: 正規化、--tz 対応
V502_BOARD="$WORK/v502-board"
V502_STATE="$WORK/v502-state"
V502_STOPLOG="$WORK/v502-stop-log.jsonl"
mkdir -p "$V502_BOARD" "$V502_STATE"
cat >"$V502_BOARD/pr-acme-undo-1.json" <<'EOF'
{
  "title": "PR undo test",
  "column": "you",
  "url": "https://github.com/acme/app/pull/501",
  "detail": "おすすめ: A で進める\n読んだもの: https://github.com/acme/app/pull/501\n根拠: PR #501",
  "choices": ["A で進める", "B で進める"],
  "recommendedChoice": "A で進める",
  "askVersion": "av1",
  "reply": "B で進める",
  "replyId": "rid-undo-1",
  "repliedAt": "2026-12-18T16:00:00Z",
  "handledAt": "",
  "replies": [{"replyId": "rid-undo-1", "askVersion": "av1", "repliedAt": "2026-12-18T16:00:00Z", "reply": "B で進める", "recommendedChoice": "A で進める"}]
}
EOF
cat >"$V502_BOARD/issue-hold-twice.json" <<'EOF'
{
  "title": "Hold twice test",
  "column": "you",
  "detail": "おすすめ: 着手する\n読んだもの: https://github.com/acme/app/issues/502\n根拠: #502",
  "choices": ["着手する", "あとで"],
  "recommendedChoice": "着手する",
  "askVersion": "av2",
  "reply": "あとで",
  "repliedAt": "2026-12-18T17:00:00Z",
  "handledAt": "",
  "replies": [
    {"askVersion": "av1", "repliedAt": "2026-12-18T15:30:00Z", "reply": "あとで", "recommendedChoice": "着手する"},
    {"askVersion": "av2", "repliedAt": "2026-12-18T17:00:00Z", "reply": "あとで", "recommendedChoice": "着手する"}
  ]
}
EOF
python3 -B "$YT" retro insights --board "$V502_BOARD" --state-dir "$V502_STATE" --json >/dev/null
# Undo して 10 分後に A で進める を選び直す
cat >"$V502_BOARD/pr-acme-undo-1.json" <<'EOF'
{
  "title": "PR undo test",
  "column": "you",
  "url": "https://github.com/acme/app/pull/501",
  "detail": "おすすめ: A で進める\n読んだもの: https://github.com/acme/app/pull/501\n根拠: PR #501",
  "choices": ["A で進める", "B で進める"],
  "recommendedChoice": "A で進める",
  "askVersion": "av1",
  "reply": "A で進める",
  "replyId": "rid-final-2",
  "repliedAt": "2026-12-18T16:10:00Z",
  "handledAt": "2026-12-18T16:10:00Z",
  "undoneReplies": [{"repliedAt": "2026-12-18T16:00:00Z", "replyId": "rid-undo-1"}],
  "replies": [{"replyId": "rid-final-2", "askVersion": "av1", "repliedAt": "2026-12-18T16:10:00Z", "reply": "A で進める", "recommendedChoice": "A で進める"}]
}
EOF
python3 -B "$YT" retro insights --board "$V502_BOARD" --state-dir "$V502_STATE" --json >/dev/null
python3 -B "$YT" retro watch add --state-dir "$V502_STATE" --id w-bg-short --label "ボード保護" --signal "stop-log:board-guard" --since 2026-12-18 >/dev/null
echo '{"ts":"2026-12-18T16:05:00Z","hook":"your-turn:board-guard","decision":"deny","reason":"blocked"}' >"$V502_STOPLOG"
v502_sum="$(python3 -B "$YT" retro insights --state-dir "$V502_STATE" --since 2026-12-19 --tz +09:00 --json)"
v502_ins="$(STOP_LOG_FILE="$V502_STOPLOG" python3 -B "$YT" retro insights --state-dir "$V502_STATE" --now 2026-12-19T00:00:00Z --json -)"
check "v5.0.2: Undo 済み返事（別案）が記録から消え、stop-log:board-guard が your-turn:board-guard を数え、--tz +09:00 が効く" \
  "$(jq -r '[.total, (.steeringExamples | length)] | join("|")' <<<"$v502_sum")|$(outcome_counts "$V502_STATE")|$(jq -r '.watches[0] | "\(.signal)|\(.fireCount)|\(.zeroFire)"' <<<"$v502_ins")" \
  "3|0|1|0|0|2|0|0|stop-log:your-turn:board-guard|1|false"

# Undo 前の古いボード書き出しを再同期しても Undo 済み返事が復活しない
V502_STALE="$WORK/v502-stale-board"
mkdir -p "$V502_STALE"
cat >"$V502_STALE/pr-acme-undo-1.json" <<'EOF'
{
  "title": "PR undo test",
  "column": "you",
  "url": "https://github.com/acme/app/pull/501",
  "detail": "おすすめ: A で進める\n読んだもの: https://github.com/acme/app/pull/501\n根拠: PR #501",
  "choices": ["A で進める", "B で進める"],
  "recommendedChoice": "A で進める",
  "askVersion": "av1",
  "reply": "B で進める",
  "replyId": "rid-undo-1",
  "repliedAt": "2026-12-18T16:00:00Z",
  "handledAt": "",
  "replies": [{"replyId": "rid-undo-1", "askVersion": "av1", "repliedAt": "2026-12-18T16:00:00Z", "reply": "B で進める", "recommendedChoice": "A で進める"}]
}
EOF
v502_after_stale="$(python3 -B "$YT" retro insights --board "$V502_STALE" --state-dir "$V502_STATE" --since 2026-12-19 --tz +09:00 --json)"
check "v5.0.2: Undo 前の古いボード書き出しを再同期しても取消済み返事が復活しない" \
  "$(jq -r '[.synced, .total, (.steeringExamples | length)] | join("|")' <<<"$v502_after_stale")|$(outcome_counts "$V502_STATE")" \
  "0|3|0|1|0|0|2|0|0"

# --- v5.0.3: retro record 同日重複防止 ---
V503_STATE="$WORK/v503-state"
mkdir -p "$V503_STATE"
rec1="$(python3 -B "$YT" retro record --state-dir "$V503_STATE" --kind failed_autonomy --title "同一日重複テスト" --at 2026-12-18T14:00:00Z)"
rec2="$(python3 -B "$YT" retro record --state-dir "$V503_STATE" --kind failed_autonomy --title "同一日重複テスト" --at 2026-12-18T15:00:00Z)"
rec3="$(python3 -B "$YT" retro record --state-dir "$V503_STATE" --kind failed_autonomy --title "別の題名" --at 2026-12-18T15:05:00Z)"
check "v5.0.3: retro record は同じ日の同じ題名の重複だけを抑止し、別の題名は記録する" \
  "$(jq -r '.appended' <<<"$rec1")|$(jq -r '.appended' <<<"$rec2")|$(jq -r '.appended' <<<"$rec3")" \
  "true|false|true"

# --- v7.0.0 回帰: 初回同期前 Undo の古い書き出し再同期非復活、存在しない --board の rc=2 拒否 ---
V7_UNDO_NOW="$WORK/v7-undo-now"
V7_UNDO_OLD="$WORK/v7-undo-old"
V7_UNDO_STATE="$WORK/v7-undo-state"
mkdir -p "$V7_UNDO_NOW" "$V7_UNDO_OLD" "$V7_UNDO_STATE"
cat >"$V7_UNDO_NOW/pr-acme-preundo.json" <<'EOF'
{
  "title": "Pre-sync undo test",
  "column": "you",
  "detail": "おすすめ: A案",
  "choices": ["A案", "B案"],
  "recommendedChoice": "A案",
  "reply": "",
  "repliedAt": "",
  "undoneReplies": [{"repliedAt": "2026-12-19T01:00:00Z", "replyId": "rid-pre-1"}],
  "replies": []
}
EOF
cat >"$V7_UNDO_OLD/pr-acme-preundo.json" <<'EOF'
{
  "title": "Pre-sync undo test",
  "column": "you",
  "detail": "おすすめ: A案",
  "choices": ["A案", "B案"],
  "recommendedChoice": "A案",
  "reply": "B案",
  "replyId": "rid-pre-1",
  "repliedAt": "2026-12-19T01:00:00Z",
  "replies": [{"replyId": "rid-pre-1", "repliedAt": "2026-12-19T01:00:00Z", "reply": "B案", "recommendedChoice": "A案"}]
}
EOF
python3 -B "$YT" retro insights --board "$V7_UNDO_NOW" --state-dir "$V7_UNDO_STATE" --json >/dev/null
v7_preundo_after="$(python3 -B "$YT" retro insights --board "$V7_UNDO_OLD" --state-dir "$V7_UNDO_STATE" --json)"
check "v7.0.0: 初回同期前に Undo された返事も tombstone 保存され、後から Undo 前の古い書き出しを同期しても復活しない" \
  "$(jq -r '[.synced, .total] | join("|")' <<<"$v7_preundo_after")" \
  "0|0"

v7_missing_board_rc="$(python3 -B "$YT" retro insights --board "$WORK/no-such-board-dir" --state-dir "$V7_UNDO_STATE" >/dev/null 2>&1; echo "$?")"
check "v7.0.0: 存在しない --board は rc=2 で拒否する" "$v7_missing_board_rc" "2"

# --- v12.0.0 回帰: STOP_LOG_FILE 未設定時の --state-dir/stop-log.jsonl 参照、ask のみの変更での askVersion 変化 ---
V12_STATE="$WORK/v12-state"
mkdir -p "$V12_STATE"
python3 -B "$YT" retro watch add --state-dir "$V12_STATE" --id w-statedir-bg --label "state-dir 既定ログ" --signal "stop-log:board-guard" --since 2026-12-20 >/dev/null
echo '{"ts":"2026-12-20T05:00:00Z","hook":"your-turn:board-guard","decision":"deny","reason":"blocked"}' >"$V12_STATE/stop-log.jsonl"
v12_watch="$(env -u STOP_LOG_FILE python3 -B "$YT" retro insights --state-dir "$V12_STATE" --now 2026-12-21T00:00:00Z --json -)"
check "v12.0.0: STOP_LOG_FILE 未指定時は --state-dir の stop-log.jsonl から発火件数を集計する" \
  "$(jq -r '.watches[0] | "\(.fireCount)|\(.zeroFire)"' <<<"$v12_watch")" "1|false"

av_diff="$(PYTHONPATH="$ROOT/scripts" python3 -B - <<'PY'
from yt.decisions import compute_ask_version
a1 = compute_ask_version("同じ detail", ["はい", "いいえ"], "質問 A ですか？")
a2 = compute_ask_version("同じ detail", ["はい", "いいえ"], "質問 B ですか？")
a0 = compute_ask_version("同じ detail", ["はい", "いいえ"])
print("diff" if (a1 != a2 and a1 != a0) else "same")
PY
)"
check "v12.0.0: ask だけが変わったときも askVersion が更新される" "$av_diff" "diff"

exit "$FAILED"
