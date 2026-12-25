#!/bin/bash
# yt retro insights（--board 同期 / --since-cursor / --update-cursor / --nudge）・record・watch と board 自動同期のテスト。
#   bash scripts/yt-decisions.test.sh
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

check "yt.py --version が plugin.json の版番号を返す" \
  "$(python3 -B "$YT" --version)" \
  "your-turn 7.0.10"

cat >"$WORK/board/pr-o-r-1.json" <<'EOF'
{
  "title": "PR 1",
  "column": "you",
  "ask": "マージしますか？",
  "choices": ["マージする", "保留する"],
  "detail": "おすすめ: マージする\n根拠: PR #1 CI 緑",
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
pending_out="$(python3 -B "$YT" board pending --board "$WORK/board")"
jsonl="$WORK/state/decisions-2026-12.jsonl"
line_cnt="$(wc -l <"$jsonl" | tr -d ' ')"
check "board pending が 2 件を decisions JSONL へ自動同期し、済んだ/Already done を除外する" "$line_cnt" "2"
check "board pending の標準出力は元のタブ区切り行だけを保つ" "$(printf '%s\n' "$pending_out" | wc -l | tr -d ' ')" "2"

# バイト列prefix不変性 + writes と再同期でも既存行は変更されず重複しない
cp "$jsonl" "$WORK/jsonl.before"
printf '{"pr-o-r-1":{"handled":true}}\n' >"$WORK/changes.json"
python3 -B "$YT" board writes --board "$WORK/board" --changes "$WORK/changes.json" >/dev/null
sync_second="$(python3 -B "$YT" retro insights --board "$WORK/board" --json | jq -r '.synced')"
byte_eq="$(python3 -B -c "b=open('$WORK/jsonl.before','rb').read(); a=open('$jsonl','rb').read(); print('ok' if a.startswith(b) and len(a)==len(b) else 'diff')")"
check "重複同期は追加 0 件かつ既存行バイト列を 1 バイトも変更しない" "$(wc -l <"$jsonl" | tr -d ' ')-${sync_second}-${byte_eq}" "2-0-ok"

# M7: board.py 直接実行と yt.py board の完全一致
direct_out="$(python3 -B "$ROOT/scripts/yt/board.py" pending --board "$WORK/board")"
check "scripts/yt/board.py 直接実行も yt.py board pending と同一出力・終了0になる" \
  "$([ "$direct_out" = "$pending_out" ] && echo match || echo diff)" "match"

# insights --since-cursor --json + --update-cursor 動作確認
sum_json="$(python3 -B "$YT" retro insights --since-cursor --json --update-cursor)"
check "retro insights --since-cursor が件数と採用率（1/2 = 50.0%）を正しく集計する" \
  "$(jq -r '[.total, .withRecommendation, .adopted, .rejected, .adoptionRate] | join("-")' <<<"$sum_json")" \
  "2-2-1-1-50.0"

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
  "reply": "反映する",
  "repliedAt": "2026-12-01T08:00:00Z",
  "handledAt": ""
}
EOF
python3 -B "$YT" retro insights --board "$WORK/board" --json >/dev/null
byte_append_ok="$(python3 -B -c "b=open('$WORK/jsonl.pre_late','rb').read(); a=open('$jsonl','rb').read(); print('ok' if a.startswith(b) and len(a)>len(b) else 'diff')")"
sum_late="$(python3 -B "$YT" retro insights --since-cursor --json --update-cursor)"
check "遅着した過去日時の新規判断も追記バイト列不変を保ちつつ集計に拾われる" \
  "${byte_append_ok}-$(jq -r '[.total, .adopted, .adoptionRate] | join("-")' <<<"$sum_late")" \
  "ok-1-1-100.0"

cat >"$WORK/board/note-5.json" <<'EOF'
{
  "title": "Note 5",
  "column": "you",
  "ask": "公開しますか？",
  "choices": ["公開する", "待つ"],
  "detail": "おすすめ: 公開する\n根拠: doc チェック完了",
  "reply": "公開する",
  "repliedAt": "2026-12-03T09:00:00Z",
  "handledAt": ""
}
EOF
python3 -B "$YT" retro insights --board "$WORK/board" --json >/dev/null
sum_new="$(python3 -B "$YT" retro insights --since-cursor --json)"
check "新着追加後の cursor 基準 insights は追加分 1 件だけを集計する" \
  "$(jq -r '[.total, .adopted, .adoptionRate] | join("-")' <<<"$sum_new")" \
  "1-1-100.0"

# M4: save_retro_state はロック内で最新状態をマージし古い書き込み順序でもキー和集合と最大カーソルを失わない
merge_ok="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/state" <<'PY'
import sys
from yt import decisions

sdir = sys.argv[1]
decisions.save_retro_state("2026-12-05T00:00:00Z", summarized_keys=["k2\x002026-12-05T00:00:00Z"], out_dir=sdir)
decisions.save_retro_state("2026-12-04T00:00:00Z", summarized_keys=["k1\x002026-12-04T00:00:00Z"], out_dir=sdir)
st = decisions.load_retro_state(out_dir=sdir)
print(st["last_retro_at"] + "|" + str(all(k in st["summarized_keys"] for k in ("k1\x002026-12-04T00:00:00Z", "k2\x002026-12-05T00:00:00Z"))))
PY
)"
check "save_retro_state がロック内マージで最大カーソルとキー和集合を保持する" "$merge_ok" "2026-12-05T00:00:00Z|True"

# M6: UTC 基準比較（オフセット混在時も文字列順ではなく瞬間比較でカーソルとフィルタを扱う）
tz_res="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/tz-state" <<'PY'
import json, os, sys
from yt import decisions

tdir = sys.argv[1]
os.makedirs(tdir, exist_ok=True)
open(os.path.join(tdir, "decisions-2026-12.jsonl"), "w", encoding="utf-8").write(
    "\n".join([
        json.dumps({"id": "t1", "ask": "a", "reply": "r1", "recommended": "r1", "adopted": True, "repliedAt": "2026-12-09T01:00:00+09:00"}),
        json.dumps({"id": "t2", "ask": "b", "reply": "r2", "recommended": "r2", "adopted": False, "repliedAt": "2026-12-08T20:00:00Z"}),
    ]) + "\n"
)
decisions.save_retro_state("2026-12-09T01:00:00+09:00", out_dir=tdir)
decisions.save_retro_state("2026-12-08T20:00:00Z", out_dir=tdir)
st = decisions.load_retro_state(out_dir=tdir)

import io, contextlib
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    decisions.main_insights(["--since", "2026-12-08T18:00:00Z", "--state-dir", tdir, "--json"])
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
  "reply": "進める",
  "repliedAt": "2026-12-08T20:00:00Z",
  "handledAt": "2026-12-09T01:00:00+09:00"
}
EOF
tz_collect_out="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK/tz-collect-board" "$WORK/tz-collect-state" <<'PY'
import contextlib, io, json, sys
from yt import decisions

bdir, sdir = sys.argv[1], sys.argv[2]
rows = decisions.exported_replies(bdir)
decisions.sync_board_decisions([bdir], out_dir=sdir)
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    decisions.main_insights(["--state-dir", sdir, "--json"])
summary = json.loads(buf.getvalue())
print(f"{rows[0]['recommended']}|{summary['withRecommendation']}|{summary['adopted']}")
PY
)"
check "R5-RegM4: 履歴なし項目でも repliedAt > handledAt を UTC 比較しおすすめと adoptionRate 母数を落とさない" \
  "$tz_collect_out" "進める|1|1"

# --- retro insights --nudge（未集計判断履歴に基づく軽い振り返り案内）
NUDGE_STATE="$WORK/nudge-state"
NUDGE_PROF="$WORK/nudge-profile.md"
mkdir -p "$NUDGE_STATE"
: >"$NUDGE_PROF"

python3 - "$NUDGE_STATE/decisions-2026-12.jsonl" <<'PY'
import json, sys

path = sys.argv[1]
with open(path, "w", encoding="utf-8") as f:
    for i in range(19):
        rec = "進める" if i < 16 else "見送る"
        adopted = i < 16
        f.write(json.dumps({
            "id": f"nudge-item-{i:02d}",
            "repliedAt": "2026-12-01T00:00:00Z",
            "reply": rec if adopted else "別案にする",
            "recommended": rec,
            "adopted": adopted,
        }, ensure_ascii=False) + "\n")
PY

# 1. 件数不足（19件・20日経過）-> shouldNudge=false & 空文字出力
nudge_below_cnt="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_STATE" --profile "$NUDGE_PROF" --now "2026-12-21T00:00:00Z" --json)"
nudge_below_txt="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_STATE" --profile "$NUDGE_PROF" --now "2026-12-21T00:00:00Z")"
check "nudge: 19件では20日経過しても発火せずテキスト出力も空になる" \
  "$(jq -r '[.shouldNudge, .reason, .unsummarized, .elapsedDays] | join("|")' <<<"$nudge_below_cnt")|$([ -z "$nudge_below_txt" ] && echo empty || echo nonempty)" \
  "false|below_decision_threshold|19|20|empty"

# 20件目を追加（推奨非採用 計3件）
python3 - "$NUDGE_STATE/decisions-2026-12.jsonl" <<'PY'
import json, sys
with open(sys.argv[1], "a", encoding="utf-8") as f:
    f.write(json.dumps({
        "id": "nudge-item-19",
        "repliedAt": "2026-12-05T00:00:00Z",
        "reply": "進める",
        "recommended": "進める",
        "adopted": True,
    }, ensure_ascii=False) + "\n")
PY

# 2. 日数不足（20件・10日経過）-> AND 条件で抑止
nudge_below_days="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_STATE" --profile "$NUDGE_PROF" --now "2026-12-11T00:00:00Z" --json)"
check "nudge: 20件あっても経過10日では発火しない（厳格 AND 条件）" \
  "$(jq -r '[.shouldNudge, .reason, .unsummarized, .elapsedDays] | join("|")' <<<"$nudge_below_days")" \
  "false|below_day_threshold|20|10"

# 3. 初回発火（20件・最古 repliedAt から14日経過・--record なし / あり）
nudge_hit_dry="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_STATE" --profile "$NUDGE_PROF" --now "2026-12-15T00:00:00Z" --json)"
nudge_hit_txt="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_STATE" --profile "$NUDGE_PROF" --now "2026-12-15T00:00:00Z")"
check "nudge: 初回は最古repliedAtから14日かつ20件で発火し --record なしでは retro-state.json を作らない" \
  "$(jq -r '[.shouldNudge, .reason, .unsummarized, .nonAdopted, .elapsedDays, .anchorSource, .recorded] | join("|")' <<<"$nudge_hit_dry")|$(grep -c '20 件' <<<"$nudge_hit_txt")|$(grep -c '推奨非採用 3 件' <<<"$nudge_hit_txt")|$(grep -c '/your-turn:retro' <<<"$nudge_hit_txt")|$([ ! -e "$NUDGE_STATE/retro-state.json" ] && echo nostate || echo hasstate)" \
  "true|threshold_met|20|3|14|oldest_unsummarized|false|1|1|1|nostate"

nudge_hit_rec="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_STATE" --profile "$NUDGE_PROF" --now "2026-12-15T00:00:00Z" --record --json)"
check "nudge: --record 付きで発火すると retro-state.json に last_nudged_at を保存する" \
  "$(jq -r '.recorded' <<<"$nudge_hit_rec")|$(jq -r '.last_nudged_at' "$NUDGE_STATE/retro-state.json")" \
  "true|2026-12-15T00:00:00Z"

# 4. スルー時の連日抑止（13日後は黙り、14日後は再発火）
nudge_suppressed="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_STATE" --profile "$NUDGE_PROF" --now "2026-12-28T00:00:00Z" --json)"
nudge_renudge="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_STATE" --profile "$NUDGE_PROF" --now "2026-12-29T00:00:00Z" --json)"
check "nudge: --record 後は13日間抑止され（last_nudged_at 起点）、14日後に再案内される" \
  "$(jq -r '[.shouldNudge, .reason, .elapsedDays, .anchorSource] | join("|")' <<<"$nudge_suppressed")|$(jq -r '[.shouldNudge, .elapsedDays, .anchorSource] | join("|")' <<<"$nudge_renudge")" \
  "false|below_day_threshold|13|last_nudged_at|true|14|last_nudged_at"

# 5. insights --update-cursor は last_nudged_at を消さずに残し、未集計 0 件により nudge を止める
python3 -B "$YT" retro insights --state-dir "$NUDGE_STATE" --update-cursor >/dev/null
nudge_after_retro="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_STATE" --profile "$NUDGE_PROF" --now "2026-12-29T00:00:00Z" --json)"
check "insights --update-cursor が last_nudged_at を保持しつつ未集計 0 件で nudge を止める" \
  "$(jq -r '.last_nudged_at' "$NUDGE_STATE/retro-state.json")|$(jq -r '[.shouldNudge, .reason, .unsummarized] | join("|")' <<<"$nudge_after_retro")" \
  "2026-12-15T00:00:00Z|false|below_decision_threshold|0"

# 6. profile.md による無効化・しきい値上書き・コードフェンス無視
NUDGE_CFG_STATE="$WORK/nudge-cfg-state"
mkdir -p "$NUDGE_CFG_STATE"
python3 - "$NUDGE_CFG_STATE/decisions-2026-12.jsonl" <<'PY'
import json, sys
with open(sys.argv[1], "w", encoding="utf-8") as f:
    for i in range(5):
        f.write(json.dumps({
            "id": f"cfg-{i}",
            "repliedAt": "2026-12-01T00:00:00Z",
            "reply": "進める",
            "recommended": "進める",
            "adopted": True,
        }, ensure_ascii=False) + "\n")
PY

cat >"$WORK/nudge-off.md" <<'EOF'
# profile
- 振り返りの促し: なし（手動のみ）
EOF
nudge_off="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_CFG_STATE" --profile "$WORK/nudge-off.md" --now "2026-12-30T00:00:00Z" --json)"

cat >"$WORK/nudge-ja.md" <<'EOF'
# profile
- 振り返りの促し: 5件 / 7日
EOF
nudge_ja="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_CFG_STATE" --profile "$WORK/nudge-ja.md" --now "2026-12-08T00:00:00Z" --json)"

cat >"$WORK/nudge-en.md" <<'EOF'
# profile
- Retro nudge: 5 decisions / 7 days
~~~~markdown
```md
- 振り返りの促し: なし
```
- 振り返りの促し: 100件 / 100日
~~~~
EOF
nudge_en="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_CFG_STATE" --profile "$WORK/nudge-en.md" --now "2026-12-08T00:00:00Z" --json)"

cat >"$WORK/nudge-invalid.md" <<'EOF'
# profile
- Retro nudge: -5 decisions / 1.5 days
EOF
nudge_inv="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_CFG_STATE" --profile "$WORK/nudge-invalid.md" --now "2026-12-30T00:00:00Z" --json)"

check "profile.md の無効化・日英しきい値上書き・後置ネストフェンス無視・不正数値拒否が正しく動く" \
  "$(jq -r '[.enabled, .shouldNudge, .reason] | join("|")' <<<"$nudge_off")|$(jq -r '[.enabled, .minDecisions, .minDays, .shouldNudge] | join("|")' <<<"$nudge_ja")|$(jq -r '[.enabled, .minDecisions, .minDays, .shouldNudge] | join("|")' <<<"$nudge_en")|$(jq -r '[.minDecisions, .minDays] | join("|")' <<<"$nudge_inv")" \
  "false|false|disabled|true|5|7|true|true|5|7|true|20|14"

# 7. --now の不正入力・空文字・UTC 変換 Overflow すべて rc=2 で traceback を出さない
bad_now_rc="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_CFG_STATE" --now "not-a-date" >/dev/null 2>&1; echo "$?")"
empty_now_rc="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_CFG_STATE" --now "" >/dev/null 2>&1; echo "$?")"
ovf_now_rc="$(python3 -B "$YT" retro insights --nudge --state-dir "$NUDGE_CFG_STATE" --now "0001-01-01T00:00:00+01:00" >/dev/null 2>&1; echo "$?")"
check "nudge: 不正・空文字・Overflow の --now はすべて終了コード 2 を返す" "${bad_now_rc}-${empty_now_rc}-${ovf_now_rc}" "2-2-2"

# 8. 既存状態保持（last_retro_at/last_run_at/summarized_keys）・壊れた日時無視・破損JSON非上書き・同時 --record 排他
PRESERVE_STATE="$WORK/preserve-state"
mkdir -p "$PRESERVE_STATE"
python3 - "$PRESERVE_STATE/decisions-2026-12.jsonl" <<'PY'
import json, sys
with open(sys.argv[1], "w", encoding="utf-8") as f:
    for i in range(6):
        f.write(json.dumps({
            "id": f"p-{i}",
            "repliedAt": "2026-12-01T00:00:00Z",
            "reply": "進める",
            "recommended": "進める",
            "adopted": True,
        }, ensure_ascii=False) + "\n")
PY
cat >"$PRESERVE_STATE/retro-state.json" <<'EOF'
{
  "last_retro_at": "2026-12-16T00:00:00Z",
  "last_run_at": "bad-timestamp",
  "last_nudged_at": "unknown",
  "summarized_keys": ["p-0\u00002026-12-01T00:00:00Z"]
}
EOF
nudge_bad_ts="$(python3 -B "$YT" retro insights --nudge --state-dir "$PRESERVE_STATE" --profile "$WORK/nudge-ja.md" --now "2026-12-20T00:00:00Z" --json)"
check "nudge: 壊れた last_run_at/last_nudged_at を無視して有効な last_retro_at（経過4日）を採用する" \
  "$(jq -r '[.shouldNudge, .reason, .unsummarized, .elapsedDays, .anchorSource] | join("|")' <<<"$nudge_bad_ts")" \
  "false|below_day_threshold|5|4|last_retro_at"

cat >"$PRESERVE_STATE/retro-state.json" <<'EOF'
{
  "last_retro_at": "2026-12-05T00:00:00Z",
  "last_run_at": "2026-12-06T00:00:00Z",
  "last_nudged_at": "unknown",
  "summarized_keys": ["p-0\u00002026-12-01T00:00:00Z"]
}
EOF
conc_out="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$YT" "$PRESERVE_STATE" "$WORK/nudge-ja.md" <<'PY'
import json, subprocess, sys

yt, sdir, prof = sys.argv[1], sys.argv[2], sys.argv[3]
p1 = subprocess.Popen([sys.executable, "-B", yt, "retro", "insights", "--nudge", "--state-dir", sdir, "--profile", prof, "--now", "2026-12-15T00:00:00Z", "--record", "--json"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
p2 = subprocess.Popen([sys.executable, "-B", yt, "retro", "insights", "--nudge", "--state-dir", sdir, "--profile", prof, "--now", "2026-12-15T00:00:00Z", "--record", "--json"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
o1, _ = p1.communicate()
o2, _ = p2.communicate()
r1, r2 = json.loads(o1), json.loads(o2)
recs = sorted([str(r1["recorded"]), str(r2["recorded"])])
nudged = sorted([str(r1["shouldNudge"]), str(r2["shouldNudge"])])
st = json.load(open(f"{sdir}/retro-state.json", encoding="utf-8"))
print(f"{','.join(recs)}|{','.join(nudged)}|{st['last_retro_at']}|{st['last_run_at']}|{st['last_nudged_at']}|{len(st['summarized_keys'])}")
PY
)"
check "nudge: 同時 --record は1件だけ通知・記録し、既存カーソルとsummarized_keysを保持し壊れたlast_nudged_atを正値で上書きする" \
  "$conc_out" \
  "False,True|False,True|2026-12-05T00:00:00Z|2026-12-06T00:00:00Z|2026-12-15T00:00:00Z|1"

CORRUPT_STATE="$WORK/corrupt-state"
mkdir -p "$CORRUPT_STATE"
cp "$PRESERVE_STATE/decisions-2026-12.jsonl" "$CORRUPT_STATE/decisions-2026-12.jsonl"
printf '{broken-json' >"$CORRUPT_STATE/retro-state.json"
corrupt_rc="$(python3 -B "$YT" retro insights --nudge --state-dir "$CORRUPT_STATE" --profile "$WORK/nudge-ja.md" --now "2026-12-30T00:00:00Z" --record --json >/dev/null 2>&1; echo "$?")"
corrupt_body="$(cat "$CORRUPT_STATE/retro-state.json")"
check "nudge: 破損した retro-state.json があるときは --record を拒否し既存ファイルを上書きしない" \
  "${corrupt_rc}|${corrupt_body}" \
  "1|{broken-json"

# 9. insights --since に実在しない日付（2026-02-30）を渡した場合は更新せず終了する
BAD_SINCE_STATE="$WORK/bad-since-state"
mkdir -p "$BAD_SINCE_STATE"
cp "$PRESERVE_STATE/decisions-2026-12.jsonl" "$BAD_SINCE_STATE/decisions-2026-12.jsonl"
bad_since_rc="$(python3 -B "$YT" retro insights --since "2026-02-30" --state-dir "$BAD_SINCE_STATE" --update-cursor --json >/dev/null 2>&1; echo "$?")"
check "insights: 実在しない --since 2026-02-30 は拒否し retro-state.json を作成しない" \
  "${bad_since_rc}|$([ ! -e "$BAD_SINCE_STATE/retro-state.json" ] && echo nostate || echo hasstate)" \
  "2|nostate"

# 10. 表記揺れ正規化照合・出題時スナップショット復元・yt retro insights（4 象限・委譲マップ・--strict 計器ゲート）
INS_BOARD="$WORK/ins-board/items"
INS_STATE="$WORK/ins-state"
mkdir -p "$INS_BOARD" "$INS_STATE"
cat >"$INS_BOARD/issue-SNAP-1.json" <<'EOF'
{
  "title": "認証方式の選択",
  "column": "you",
  "state": "s1",
  "detail": "おすすめ: 案 A\n根拠: 既存実装と整合",
  "choices": ["A：既存と同じ方式で書く", "B：新規ライブラリを入れる"]
}
EOF
cat >"$INS_BOARD/issue-CIRC-1.json" <<'EOF'
{
  "title": "レビュー再依頼",
  "column": "you",
  "state": "s2",
  "detail": "おすすめ: ①\n根拠: 差分あり",
  "choices": ["① レビューを依頼する", "② 今は直さない"],
  "reply": "① レビューを依頼する",
  "replyNote": "テスト結果も添えて",
  "repliedAt": "2026-12-10T01:00:00Z"
}
EOF
# 1 回目同期: issue-SNAP-1 は未返事なのでスナップショットのみ保存、issue-CIRC-1 は丸数字表記揺れ照合＋条件付き採用で記録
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
ins_strict_ok="$(python3 -B "$YT" retro insights --state-dir "$INS_STATE" --now "2026-12-10T12:00:00Z" --strict >/dev/null 2>&1; echo "$?")"
check "表記揺れ（案A・①）と列移動後スナップショット復元により 4 象限と --strict 健全性ゲートが通る" \
  "$(jq -r '[.health.ok, .health.unresolvedChoice, .overall.counts.adopted_clean, .overall.counts.adopted_modified] | join("|")' <<<"$ins_json")|${ins_strict_ok}" \
  "true|0|1|1|0"

# 未解決選択肢が 5% を超えると --strict が exit 1 で落ち、Markdown に計器異常警告が出る
BAD_INS_STATE="$WORK/bad-ins-state"
mkdir -p "$BAD_INS_STATE"
cat >"$BAD_INS_STATE/decisions-2026-12.jsonl" <<'EOF'
{"id":"issue-U-1","repliedAt":"2026-12-10T01:00:00Z","reply":"A：方式1","replyNote":"","recommended":"","adopted":false,"title":"未解決"}
{"id":"slack-U-2","repliedAt":"2026-12-10T02:00:00Z","reply":"やらない","replyNote":"","recommended":"","adopted":false,"title":"見送り"}
EOF
bad_ins_out="$(python3 -B "$YT" retro insights --state-dir "$BAD_INS_STATE" --now "2026-12-10T12:00:00Z")"
bad_ins_rc="$(python3 -B "$YT" retro insights --state-dir "$BAD_INS_STATE" --now "2026-12-10T12:00:00Z" --strict >/dev/null 2>&1; echo "$?")"
check "未解決選択肢が 5% 超のとき --strict は rc=1 を返し警告と deferred 件数を出す" \
  "${bad_ins_rc}|$(grep -c '計器異常' <<<"$bad_ins_out")|$(grep -c '見送り・やらない (`deferred`): 1 件' <<<"$bad_ins_out")" \
  "1|1|1"

# 誤爆防止＆分類精度: 英語冠詞 A、skip 実務返事、replyNote での「やらない」、issue 項目上の PR マージ承認
guard_out="$(PYTHONPATH="$(dirname "$YT")" python3 -B - <<'PY'
from yt.decisions import recommended, classify_outcome, classify_domain
r1 = recommended("Recommended: A simple script works", ["A: 全面書き換え", "B: そのまま"])
o1 = classify_outcome({"reply": "skip していたテストを有効化する", "recommended": "", "adopted": False, "replyNote": ""})
o2 = classify_outcome({"reply": "skip for now", "recommended": "", "adopted": False, "replyNote": ""})
o3 = classify_outcome({"reply": "", "recommended": "", "adopted": False, "replyNote": "やらない"})
o4 = classify_outcome({"reply": "", "recommended": "", "adopted": False, "replyNote": "ここはどう思う？"})
d1 = classify_domain({"id": "issue-APP-10", "title": "バグ修正", "reply": "マージする", "recommended": "マージする"})
d2 = classify_domain({"id": "issue-APP-11", "title": "Slack通知の設計", "reply": "A案", "recommended": "A案"})
print(f"{r1}|{o1}|{o2}|{o3}|{o4}|{d1}|{d2}")
PY
)"
check "英語冠詞 A・skip 実務返事・replyNote 見送り・issue 上の PR マージ/Slack 題名分類が正確" "$guard_out" "|unresolved_choice|deferred|deferred|freeform|pr_merge|issue_triage"

# 11. 停止下限（policy 等 != routine）の委譲禁止・⚪データ蓄積の漏れゼロ・ノイズ発生源分析（URL 優先）
CALIB_STATE="$WORK/calib-state"
mkdir -p "$CALIB_STATE"
python3 -B - "$CALIB_STATE/decisions-2026-12.jsonl" <<'PY'
import json, sys
rows = []
# policy x 10 (100% clean) -> 停止下限なので必ず humanOwned、delegateCandidates に入らない
for i in range(10):
    rows.append({"id": f"chat-pol-{i}", "repliedAt": f"2026-12-10T01:{i:02d}:00Z", "reply": "A案", "replyNote": "", "recommended": "A案", "adopted": True, "title": f"方針決定 {i}"})
# routine x 10 (10/10 clean + 上流明示 stopReason=routine) -> delegateCandidates に入る
for i in range(10):
    rows.append({"id": f"issue-RT-{i}", "repliedAt": f"2026-12-10T02:{i:02d}:00Z", "reply": "着手する", "replyNote": "", "recommended": "着手する", "adopted": True, "title": f"定型タスク {i}", "stopReason": "routine", "stopReasonExplicit": True})
# routine x 3 (3/3 clean だが n<10) -> monitoring に入る（蒸発しない）
for i in range(3):
    rows.append({"id": f"other-mon-{i}", "repliedAt": f"2026-12-10T03:{i:02d}:00Z", "reply": "OK", "replyNote": "", "recommended": "OK", "adopted": True, "title": f"その他定型 {i}"})
# ノイズ源: slack:C999 に見送り 4 件 + ハイフン入り GitHub repo に見送り 2/2 件
for i in range(4):
    rows.append({"id": f"slack-C999-{i}", "repliedAt": f"2026-12-10T04:{i:02d}:00Z", "reply": "やらない", "replyNote": "", "recommended": "", "adopted": False, "title": f"雑談拾い {i}"})
for i in range(2):
    rows.append({"id": f"pr-my-org-my-repo-{i}", "repliedAt": f"2026-12-10T05:{i:02d}:00Z", "reply": "やらない", "replyNote": "", "recommended": "", "adopted": False, "title": f"不要PR {i}", "url": f"https://github.com/my-org/my-repo/pull/{i+1}"})
with open(sys.argv[1], "w", encoding="utf-8") as f:
    for r in rows:
        f.write(json.dumps(r, ensure_ascii=False) + "\n")
PY
calib_json="$(python3 -B "$YT" retro insights --state-dir "$CALIB_STATE" --now "2026-12-10T12:00:00Z" --json -)"
check "policy は委譲禁止(🔴)、routine 10/10 のみ🟢、n<10 routine は⚪で漏れゼロ、ノイズ源が URL/チャンネル単位で抽出される" \
  "$(jq -r '[
    ([.delegationMap.delegateCandidates[].stopReason] | join(",")),
    ([.delegationMap.humanOwned[] | select(.stopReason=="policy")] | length),
    ([.delegationMap.monitoring[].domain] | join(",")),
    (([.delegationMap.delegateCandidates[].total] + [.delegationMap.humanOwned[].total] + [.delegationMap.monitoring[].total]) | add),
    (.total),
    ([.noiseSources[].sourceKey] | join(","))
  ] | join("|")' <<<"$calib_json")" \
  "routine|1|other,pr_review|29|29|slack:C999,github:my-org/my-repo"

# 12. 実運用回帰: extract_recommendation 多段照合・freeform 分離・--reconcile 非破壊追記・連打統合（別 askVersion は非統合）・reversals Issue起点マージ・audit Bash
REGR_CHECK="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$WORK" "$YT" <<'PY'
import json, os, subprocess, sys
from yt.decisions import extract_recommendation, coalesce_replies, classify_outcome, sync_board_decisions, load_decisions
from yt.retro_reversals import classify_category
from yt.retro_audit import _bash_rule_matched, run_audit

work, yt = sys.argv[1], sys.argv[2]

# (a) extract_recommendation 上流 recommendedChoice 優先・基本照合 & 5値ステータス
assert extract_recommendation("おすすめ: draft を外す", ["draft を外す（窓口が外す）", "自分で外した"]) == ("draft を外す（窓口が外す）", "resolved")
assert extract_recommendation("おすすめ: A 見送り", ["A 見送りのまま", "B 確認を足す"]) == ("A 見送りのまま", "resolved")
assert extract_recommendation("おすすめ: A は②", ["A①: 案1", "A②: 案2", "B: 案3"]) == ("A②: 案2", "resolved")
assert extract_recommendation("おすすめ: Approve する", ["Approve を投稿する", "自分で投稿する", "Approve しない"], recommended_choice="Approve を投稿する") == ("Approve を投稿する", "resolved")
assert extract_recommendation("おすすめ: なし（判断材料不足）", ["起票する", "待つ"]) == ("", "explicit_none")
assert extract_recommendation("手順の確認をお願いします。", ["完了した", "未完了"]) == ("", "absent")
assert extract_recommendation("おすすめ: plan を承認する", ["plan の承認を押した"]) == ("plan の承認を押した", "resolved")

# (b) 選択肢未選択の自由入力（ログ貼り付け・相談）は rejected でなく freeform
assert classify_outcome({"reply": "", "replyNote": "$ terraform output ...", "recommended": "A", "choices": ["A", "B"]}) == "freeform"
assert classify_outcome({"reply": "", "replyNote": "やらない", "recommended": "A", "choices": ["A", "B"]}) == "deferred"
assert classify_outcome({"reply": "完了した", "replyNote": "", "recommended": "", "recommendedStatus": "absent", "choices": ["完了した"]}) == "no_recommendation"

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

# (d) --reconcile の非破壊追記と冪等性
r_state = os.path.join(work, "reconcile-state")
r_board = os.path.join(work, "reconcile-board")
os.makedirs(r_state, exist_ok=True)
os.makedirs(r_board, exist_ok=True)
with open(os.path.join(r_state, "decisions-2026-12.jsonl"), "w", encoding="utf-8") as f:
    f.write(json.dumps({"id": "pr-acme-99", "repliedAt": "2026-12-11T01:00:00Z", "reply": "draft を外す（窓口が外す）", "recommended": "", "adopted": False, "choices": ["draft を外す（窓口が外す）", "自分で外した"]}, ensure_ascii=False) + "\n")
with open(os.path.join(r_board, "pr-acme-99.json"), "w", encoding="utf-8") as f:
    json.dump({"title": "PR #99", "replies": [{"repliedAt": "2026-12-11T01:00:00Z", "reply": "draft を外す（窓口が外す）", "detail": "おすすめ: draft を外す", "choices": ["draft を外す（窓口が外す）", "自分で外した"]}]}, f, ensure_ascii=False)
n1 = sync_board_decisions([r_board], out_dir=r_state, reconcile=True)
n2 = sync_board_decisions([r_board], out_dir=r_state, reconcile=True)
loaded = load_decisions(r_state)
assert n1 == 1 and n2 == 0 and len(loaded) == 1 and loaded[0]["recommended"] == "draft を外す（窓口が外す）" and loaded[0]["schemaVersion"] == 2

# (e) Issue 起点の PR マージ判断が reversals でも merge 扱いになる
assert classify_category({"id": "issue-APP-1", "reply": "abc1234 でマージする", "domain": "pr_merge"}) == "merge"

# (f) audit の Bash(cmd *) 引数なし・環境変数プレフィックス・短期間 confidence
assert _bash_rule_matched("npm run test *", ["FOO=1 npm run test"])

print("ALL_OK")
PY
)"
check "実運用回帰（多段照合・freeform分離・--reconcile・連打統合・Issue起点merge・audit Bash）がすべて通る" "$REGR_CHECK" "ALL_OK"

# --- yt retro watch（文書ルール導入後の再発監視） ---
WSTATE="$WORK/watch-state"
mkdir -p "$WSTATE"
cat >"$WSTATE/decisions-2026-12.jsonl" <<'EOF'
{"id":"pr-acme-1","title":"DB マイグレーション","repliedAt":"2026-12-10T01:00:00Z","recommended":"マージする","reply":"人のレビューを待つ","replyNote":"","adopted":false,"choices":["マージする","人のレビューを待つ"],"domain":"pr_merge"}
{"id":"pr-acme-2","title":"通常バグ修正","repliedAt":"2026-12-12T02:00:00Z","recommended":"マージする","reply":"マージする","replyNote":"","adopted":true,"choices":["マージする","待つ"],"domain":"pr_merge"}
{"id":"pr-acme-3","title":"DB マイグレーション v2","repliedAt":"2026-12-12T03:00:00Z","recommended":"マージする","reply":"やらない","replyNote":"","adopted":false,"choices":["マージする","やらない"],"domain":"pr_merge"}
{"id":"pr-acme-4","title":"detail自己言及テスト","repliedAt":"2026-12-12T04:00:00Z","recommended":"マージする","reply":"やらない","replyNote":"","detail":"※DB マイグレーションの注意書き","adopted":false,"choices":["マージする","やらない"],"domain":"pr_merge"}
{"id":"chat-acme-5","title":"DB マイグレーション相談","repliedAt":"2026-12-12T05:00:00Z","recommended":"","reply":"","replyNote":"またロック確認抜けてる","adopted":false,"choices":[],"domain":"pr_merge"}
EOF

# 登録時セルフテスト: 導入前 0 件一致は拒否
w_zero="$(python3 -B "$YT" retro watch add --state-dir "$WSTATE" --id dead-rx --label "死んだ正規表現" --match "存在しない語" --since 2026-12-12 2>&1; echo "exit=$?")"
check "watch add: 導入前ベースライン 0 件はセルフテストで拒否する" "$(grep -c 'exit=2' <<<"$w_zero")" "1"

# --seed-id 指定で一致検証成功・登録
w_ok="$(python3 -B "$YT" retro watch add --state-dir "$WSTATE" --id db-mig --label "DBマイグレーション差し戻し" --match "DB マイグレーション" --since 2026-12-12 --domain pr_merge --seed-id pr-acme-1)"
check "watch add: --seed-id セルフテスト通過で登録できる" "$(jq -r '.id' <<<"$w_ok")" "db-mig"

# insights --update-cursor 後も watches が消えない
python3 -B "$YT" retro insights --state-dir "$WSTATE" --update-cursor >/dev/null
check "watch list: insights --update-cursor 後も watches が保持される" \
  "$(python3 -B "$YT" retro watch list --state-dir "$WSTATE" --json | jq -r '.[0].id')" "db-mig"

# insights: --since 2026-12-12 でも baselineCount=1, recurrenceCount=1（pr-acme-3 のみ、detailのみの pr-acme-4 は除外）, exposureCount=3, freeformHits=1
w_ins="$(python3 -B "$YT" retro insights --state-dir "$WSTATE" --since 2026-12-12 --json -)"
check "watch insights: baseline/recurrence/exposure/freeform と detail 除外が正確" \
  "$(jq -r '.watches[0] | "\(.baselineCount)|\(.recurrenceCount)|\(.exposureCount)|\(.freeformHits | length)|\(.hits[0].id)"' <<<"$w_ins")" \
  "1|1|3|1|pr-acme-3"

w_md="$(python3 -B "$YT" retro insights --state-dir "$WSTATE" --since 2026-12-12)"
check "watch insights Markdown: 再発時に 🔴 2 回目到達が出る" "$(grep -c '🔴 `db-mig`' <<<"$w_md")" "1"

# close 後は active 一覧・insights から外れ、--all で closed 確認可能
python3 -B "$YT" retro watch close db-mig --state-dir "$WSTATE" --reason "Squawk CI 導入" >/dev/null
check "watch close: active 一覧から外れる" \
  "$(python3 -B "$YT" retro watch list --state-dir "$WSTATE" --json | jq 'length')" "0"
check "watch close: --all で closedReason が残る" \
  "$(python3 -B "$YT" retro watch list --state-dir "$WSTATE" --all --json | jq -r '.[0] | "\(.status)|\(.closedReason)"')" \
  "closed|Squawk CI 導入"

# R1修正の回帰テスト: 空match/label・非押し戻しseed・当日seed(repliedAt>=since)・二重close・破損retro-state
w_empty="$(python3 -B "$YT" retro watch add --state-dir "$WSTATE" --id e1 --label "x" --match "   " --since 2026-12-12 2>&1; echo "exit=$?")"
check "watch add: 空白のみの --match は exit 2 で拒否する" "$(grep -c 'exit=2' <<<"$w_empty")" "1"

w_clean_seed="$(python3 -B "$YT" retro watch add --state-dir "$WSTATE" --id s1 --label "通常修正" --match "通常バグ修正" --since 2026-12-13 --seed-id pr-acme-2 2>&1; echo "exit=$?")"
check "watch add: adopted_clean の --seed-id はセルフテストで拒否する" "$(grep -c 'exit=2' <<<"$w_clean_seed")" "1"

w_sameday_seed="$(python3 -B "$YT" retro watch add --state-dir "$WSTATE" --id s2 --label "当日seed" --match "DB マイグレーション" --since 2026-12-12 --seed-id pr-acme-3 2>&1; echo "exit=$?")"
check "watch add: seed.repliedAt >= since は再発誤計上防止のため拒否する" "$(grep -c 'exit=2' <<<"$w_sameday_seed")" "1"

w_reclose="$(python3 -B "$YT" retro watch close db-mig --state-dir "$WSTATE" --reason "上書き" 2>&1; echo "exit=$?")"
check "watch close: 既に closed の ID は上書きせず exit 2 で拒否する" "$(grep -c 'exit=2' <<<"$w_reclose")" "1"

BROKEN_WSTATE="$WORK/watch-broken"
mkdir -p "$BROKEN_WSTATE"
echo "{broken" >"$BROKEN_WSTATE/retro-state.json"
w_broken="$(python3 -B "$YT" retro watch close db-mig --state-dir "$BROKEN_WSTATE" 2>&1; echo "exit=$?")"
check "watch close: 破損 retro-state.json ではトレースバックせず exit 1 で止める" "$(grep -c 'exit=1' <<<"$w_broken")" "1"

# AI提案側3欄一致セルフテスト: reply のみに一致する正規表現は拒否し、--reply-only で明示許可、提案側一致は件数を返す
w_reply_only_fail="$(python3 -B "$YT" retro watch add --state-dir "$WSTATE" --id ro-fail --label "返事語のみ" --match "人のレビューを待つ" --since 2026-12-12 2>&1; echo "exit=$?")"
check "watch add: reply のみに一致し AI 提案側 3 欄に 0 件一致の正規表現は拒否する" "$(grep -c 'exit=2' <<<"$w_reply_only_fail")" "1"

w_seed_ro_fail="$(python3 -B "$YT" retro watch add --state-dir "$WSTATE" --id ro-seed-fail --label "seed返事語のみ" --match "人のレビューを待つ" --since 2026-12-12 --seed-id pr-acme-1 2>&1; echo "exit=$?")"
check "watch add: --seed-id 指定時も AI 提案側 3 欄に 0 件一致なら拒否する" "$(grep -c 'exit=2' <<<"$w_seed_ro_fail")" "1"

w_reply_only_ok="$(python3 -B "$YT" retro watch add --state-dir "$WSTATE" --id ro-ok --label "返事語のみ明示許可" --match "人のレビューを待つ" --since 2026-12-12 --reply-only)"
check "watch add: --reply-only 明示時は reply のみ一致でも登録でき proposalMatchCount=0 を返す" \
  "$(jq -r '"\(.id)|\(.baselineCount)|\(.proposalMatchCount)"' <<<"$w_reply_only_ok")" "ro-ok|1|0"

w_prop_ok="$(python3 -B "$YT" retro watch add --state-dir "$WSTATE" --id prop-ok --label "提案側一致" --match "DB マイグレーション" --since 2026-12-12)"
check "watch add: AI 提案側一致時は baselineCount と proposalMatchCount を返す" \
  "$(jq -r '"\(.id)|\(.baselineCount)|\(.proposalMatchCount)"' <<<"$w_prop_ok")" "prop-ok|1|1"

# 6件の精度・バグ修正の回帰テスト: adopted_modified分離・大文字小文字無視・空一致拒否・未知domain拒否・0+1初回表示・--now上限
WBUG="$WORK/watch-bug-state"
mkdir -p "$WBUG"
cat >"$WBUG/decisions-2026-12.jsonl" <<'EOF'
{"id":"pr-b1","title":"CodeRabbit review wait","repliedAt":"2026-12-10T01:00:00Z","recommended":"Wait for CodeRabbit","reply":"Run review now","replyNote":"","adopted":false,"choices":["Wait for CodeRabbit","Run review now"],"domain":"pr_review"}
{"id":"pr-b2","title":"coderabbit lowercase recurrence","repliedAt":"2026-12-12T02:00:00Z","recommended":"Wait for coderabbit","reply":"Run review now","replyNote":"","adopted":false,"choices":["Wait for coderabbit","Run review now"],"domain":"pr_review"}
{"id":"pr-b3","title":"CodeRabbit adopted with URL note","repliedAt":"2026-12-12T03:00:00Z","recommended":"Run CodeRabbit","reply":"Run CodeRabbit","replyNote":"https://example.com/comment/1","adopted":true,"choices":["Run CodeRabbit","Skip"],"domain":"pr_review"}
{"id":"pr-b4","title":"Future release check","repliedAt":"2026-12-15T10:00:00Z","recommended":"Announce","reply":"Skip","replyNote":"","adopted":false,"choices":["Announce","Skip"],"domain":"pr_merge"}
EOF

# 1 & 2: 大文字小文字無視 + adopted_modified は modifiedHits へ分離され recurrenceCount に誤計上されない
python3 -B "$YT" retro watch add --state-dir "$WBUG" --id cr-ci --label "CodeRabbit待ち" --match "CodeRabbit" --since 2026-12-12 --domain pr_review >/dev/null
wb_ins="$(python3 -B "$YT" retro insights --state-dir "$WBUG" --json -)"
check "watch insights: 大文字小文字無視で小文字を拾い adopted_modified は modifiedHits へ分離する" \
  "$(jq -r '.watches[0] | "\(.baselineCount)|\(.recurrenceCount)|\(.hits[0].id)|\(.modifiedHits | length)|\(.modifiedHits[0].id)"' <<<"$wb_ins")" \
  "1|1|pr-b2|1|pr-b3"
wb_md="$(python3 -B "$YT" retro insights --state-dir "$WBUG")"
check "watch insights Markdown: modifiedHits の参考件数が出る" "$(grep -c '条件付き採用一致 1 件' <<<"$wb_md")" "1"

# 3: 空文字に一致する正規表現（末尾パイプ / .*）を拒否
wb_pipe="$(python3 -B "$YT" retro watch add --state-dir "$WBUG" --id bad-pipe --label "末尾パイプ" --match "CodeRabbit|" --since 2026-12-12 2>&1; echo "exit=$?")"
check "watch add: 末尾パイプ等で空文字に一致する --match は exit 2 で拒否する" "$(grep -c 'exit=2' <<<"$wb_pipe")" "1"
wb_star="$(python3 -B "$YT" retro watch add --state-dir "$WBUG" --id bad-star --label "全一致" --match ".*" --since 2026-12-12 2>&1; echo "exit=$?")"
check "watch add: .* のように空文字に一致する --match は exit 2 で拒否する" "$(grep -c 'exit=2' <<<"$wb_star")" "1"
wb_ws="$(python3 -B "$YT" retro watch add --state-dir "$WBUG" --id bad-ws --label "空白改行一致" --match '\s+' --since 2026-12-12 2>&1; echo "exit=$?")"
check "watch add: \\s+ のように空レコードの改行に一致する --match は exit 2 で拒否する" "$(grep -c 'exit=2' <<<"$wb_ws")" "1"

# 4: 未知の --domain（typo）を拒否
wb_dom="$(python3 -B "$YT" retro watch add --state-dir "$WBUG" --id bad-dom --label "typo" --match "CodeRabbit" --domain pr-merge --allow-zero-baseline --since 2026-12-12 2>&1; echo "exit=$?")"
check "watch add: 未知の --domain は exit 2 で拒否する" "$(grep -c 'exit=2' <<<"$wb_dom")" "1"

# 5: baseline=0 + recurrence=1 は 🟡 初回発生（2 回目到達にしない）
python3 -B "$YT" retro watch add --state-dir "$WBUG" --id prev-zero --label "新規予防" --match "Future release" --allow-zero-baseline --since 2026-12-12 >/dev/null
wb_zero_md="$(python3 -B "$YT" retro insights --state-dir "$WBUG")"
check "watch insights Markdown: baseline=0 かつ recurrence=1 は 🟡 初回発生で表示する" \
  "$(grep -c '🟡 `prev-zero`.*初回発生（累計 1 件）' <<<"$wb_zero_md")" "1"

# 6: --now 指定時は未来レコード（2026-12-15）を overall と watches の両方から除外する
wb_now="$(python3 -B "$YT" retro insights --state-dir "$WBUG" --now "2026-12-12T06:00:00Z" --json -)"
check "insights --now: 指定時刻より未来のレコードを overall と watches の両方から除外する" \
  "$(jq -r '"\(.total)|\(.watches[] | select(.id == "prev-zero") | .recurrenceCount)"' <<<"$wb_now")" \
  "3|0"

# --- Issue #144: classify_stop_reason・noRecommendationCount・watch ⏳/matchedExposureCount・docs/output-usage.md 契約テスト ---
p2_res="$(PYTHONPATH="$ROOT/scripts" python3 -B - "$ROOT" "$WORK" <<'PY'
import json, os, re, subprocess, sys
root, work = sys.argv[1], sys.argv[2]
from yt import decisions as d

errs = []

# 1. classify_stop_reason: 保存済み routine を短絡せず下限ガードを適用
if d.classify_stop_reason({"id": "x1", "stopReason": "routine", "reply": "prod apply", "recommended": "prod apply"}) != "irreversible":
    errs.append("stop-reason-prod-apply")
if d.classify_stop_reason({"id": "x1b", "stopReason": "routine", "reply": "staging環境に反映", "recommended": "staging環境に反映"}) != "irreversible":
    errs.append("stop-reason-ja-adjacent")
if d.classify_stop_reason({"id": "x2", "stopReason": "routine", "reply": "reproduce apply", "recommended": "reproduce apply"}) != "routine":
    errs.append("stop-reason-word-boundary")

# 2. outcome 7 種 enum 全網羅
enum_cases = {
    "adopted_clean": {"reply": "A", "recommended": "A", "adopted": True},
    "adopted_modified": {"reply": "A", "recommended": "A", "adopted": True, "replyNote": "条件付き"},
    "rejected": {"reply": "B", "recommended": "A", "adopted": False},
    "deferred": {"reply": "やらない", "recommended": "A", "adopted": False},
    "unresolved_choice": {"reply": "A", "recommended": "", "choices": ["A", "B"]},
    "no_recommendation": {"reply": "A", "recommended": "", "recommendedStatus": "explicit_none"},
    "freeform": {"reply": "", "replyNote": "相談メモ"},
}
for want, row in enum_cases.items():
    got = d.classify_outcome(row)
    if got != want:
        errs.append(f"enum-{want}-got-{got}")

# 見送り推奨への同意は adopted_clean
if d.classify_outcome({"reply": "やらない", "recommended": "やらない", "adopted": True}) != "adopted_clean":
    errs.append("defer-rec-adopted")

# 3. 分母 4/2/1 + セル 4 値合計 == total 不変条件 + insights (--json / --json -) と reversals の計器一致
cdir = os.path.join(work, "contract-state")
os.makedirs(cdir, exist_ok=True)
rows_421 = [
    {"schemaVersion": 2, "id": "pr-c-1", "repliedAt": "2026-12-01T01:00:00Z", "reply": "マージする", "replyNote": "", "recommended": "マージする", "adopted": True, "title": "PR 1", "url": "https://github.com/acme/app/pull/1", "choices": ["マージする", "待つ"], "domain": "pr_merge", "stopReason": "irreversible", "recommendedStatus": "resolved"},
    {"schemaVersion": 2, "id": "pr-c-2", "repliedAt": "2026-12-01T02:00:00Z", "reply": "確認した", "replyNote": "", "recommended": "", "adopted": False, "title": "PR 2", "url": "https://github.com/acme/app/pull/2", "choices": ["確認した", "待つ"], "domain": "pr_merge", "stopReason": "irreversible", "recommendedStatus": "unmatched"},
    {"schemaVersion": 2, "id": "pr-c-3", "repliedAt": "2026-12-01T03:00:00Z", "reply": "承知", "replyNote": "", "recommended": "", "adopted": False, "title": "PR 3", "url": "https://github.com/acme/app/pull/3", "choices": ["承知"], "domain": "pr_merge", "stopReason": "irreversible", "recommendedStatus": "explicit_none"},
    {"schemaVersion": 2, "id": "pr-c-4", "repliedAt": "2026-12-01T04:00:00Z", "reply": "", "replyNote": "メモだけ", "recommended": "", "adopted": False, "title": "PR 4", "url": "https://github.com/acme/app/pull/4", "domain": "pr_merge", "stopReason": "irreversible", "recommendedStatus": "no_recommendation"},
]
with open(os.path.join(cdir, "decisions-2026-12.jsonl"), "w", encoding="utf-8") as f:
    for r in rows_421:
        f.write(json.dumps(r, ensure_ascii=False) + "\n")

yt = os.path.join(root, "scripts", "yt.py")
sum_j = json.loads(subprocess.check_output([sys.executable, "-B", yt, "retro", "insights", "--state-dir", cdir, "--json"], text=True))
ins_j = json.loads(subprocess.check_output([sys.executable, "-B", yt, "retro", "insights", "--state-dir", cdir, "--json", "-"], text=True))
ins_md = subprocess.check_output([sys.executable, "-B", yt, "retro", "insights", "--state-dir", cdir], text=True)
rev_path = os.path.join(work, "contract_rev.json")
subprocess.check_output([sys.executable, "-B", yt, "retro", "reversals", "--state-dir", cdir, "--today", "2026-12-10", "--json", rev_path], text=True)
rev_j = json.load(open(rev_path, encoding="utf-8"))

if (ins_j["total"], ins_j["structured"], ins_j["overall"]["evaluated"]) != (4, 2, 1):
    errs.append(f"denom-421-mismatch:{ins_j['total']},{ins_j['structured']},{ins_j['overall']['evaluated']}")
if sum_j["total"] != 4 or sum_j["withRecommendation"] != 1 or sum_j["adopted"] != 1 or sum_j["noRecommendation"] != 1:
    errs.append(f"sum-421-mismatch:{sum_j}")
if rev_j["overall"]["totalReplies"] != 4 or rev_j["overall"]["withRecommendation"] != 1 or rev_j["overall"]["adopted"] != 1 or rev_j["noRecommendation"] != 1:
    errs.append(f"rev-421-mismatch:{rev_j['overall']}")
for bucket in ("delegateCandidates", "humanOwned", "monitoring"):
    for cell in ins_j["delegationMap"][bucket]:
        s4 = cell["evaluated"] + cell["unresolvedCount"] + cell["noRecommendationCount"] + cell["freeformCount"]
        if s4 != cell["total"]:
            errs.append(f"cell-sum-mismatch:{s4}!={cell['total']}")
if "推奨なし 1 件" not in ins_md:
    errs.append("missing-no-rec-cell-label")

# 4. 見送り推奨への同意で insights と reversals の計器が一致
ddir = os.path.join(work, "defer-agree-state")
os.makedirs(ddir, exist_ok=True)
with open(os.path.join(ddir, "decisions-2026-12.jsonl"), "w", encoding="utf-8") as f:
    f.write(json.dumps({"schemaVersion": 2, "id": "slack-d-1", "repliedAt": "2026-12-01T01:00:00Z", "reply": "やらない", "replyNote": "", "recommended": "やらない", "adopted": True, "title": "見送り推奨", "choices": ["やる", "やらない"]}, ensure_ascii=False) + "\n")
ds = json.loads(subprocess.check_output([sys.executable, "-B", yt, "retro", "insights", "--state-dir", ddir, "--json"], text=True))
dr_p = os.path.join(work, "defer_agree_rev.json")
subprocess.check_output([sys.executable, "-B", yt, "retro", "reversals", "--state-dir", ddir, "--today", "2026-12-10", "--json", dr_p], text=True)
dr = json.load(open(dr_p, encoding="utf-8"))
if (ds["withRecommendation"], ds["adopted"], ds["deferred"]) != (dr["overall"]["withRecommendation"], dr["overall"]["adopted"], dr["overall"]["deferred"]) or ds["adopted"] != 1:
    errs.append(f"defer-agree-mismatch:sum={ds},rev={dr['overall']}")

# 5. watch: 通過 0 件 -> ⏳、補足一致あり -> 🟡、通過 >= 1 かつ補足なし -> ✅ + matchedExposureCount
wdir = os.path.join(work, "watch-vis-state")
os.makedirs(wdir, exist_ok=True)
w_rows = [
    {"schemaVersion": 2, "id": "pr-w-0", "repliedAt": "2026-12-01T01:00:00Z", "reply": "待つ", "replyNote": "", "recommended": "マージ", "adopted": False, "title": "Alpha migration", "domain": "pr_merge"},
    {"schemaVersion": 2, "id": "pr-w-1", "repliedAt": "2026-12-03T01:00:00Z", "reply": "マージ", "replyNote": "", "recommended": "マージ", "adopted": True, "title": "Alpha migration ok", "domain": "pr_merge"},
    {"schemaVersion": 2, "id": "pr-w-2", "repliedAt": "2026-12-03T02:00:00Z", "reply": "マージ", "replyNote": "次回注意", "recommended": "マージ", "adopted": True, "title": "Beta change", "domain": "pr_review"},
]
with open(os.path.join(wdir, "decisions-2026-12.jsonl"), "w", encoding="utf-8") as f:
    for r in w_rows:
        f.write(json.dumps(r, ensure_ascii=False) + "\n")
with open(os.path.join(wdir, "retro-state.json"), "w", encoding="utf-8") as f:
    json.dump({
        "watches": [
            {"id": "w-pending", "label": "未観測", "since": "2026-12-10T00:00:00Z", "match": "Alpha", "domain": "pr_merge", "status": "active"},
            {"id": "w-mod", "label": "補足一致", "since": "2026-12-02T00:00:00Z", "match": "Beta", "domain": "pr_review", "status": "active"},
            {"id": "w-ok", "label": "通過OK", "since": "2026-12-02T00:00:00Z", "match": "Alpha", "domain": "pr_merge", "status": "active"},
        ]
    }, f)
wi_j = json.loads(subprocess.check_output([sys.executable, "-B", yt, "retro", "insights", "--state-dir", wdir, "--json", "-"], text=True))
wi_md = subprocess.check_output([sys.executable, "-B", yt, "retro", "insights", "--state-dir", wdir], text=True)
wmap = {w["id"]: w for w in wi_j["watches"]}
if wmap["w-ok"]["matchedExposureCount"] != 1 or wmap["w-pending"]["exposureCount"] != 0:
    errs.append(f"watch-matched-exposure:{wmap}")
if "⏳" not in wi_md or "再発 0 件だが補足一致あり" not in wi_md or "✅" not in wi_md:
    errs.append("watch-icons-mismatch")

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
sum_blocks = [b for b in parsed_blocks if isinstance(b, dict) and "adoptionRate" in b and "nonAdopted" in b]
if len(sum_blocks) != 1 or set(sum_blocks[0].keys()) != set(sum_j.keys()):
    errs.append(f"doc-insights-keys-mismatch:{len(sum_blocks)}")

# decisions-*.jsonl のブロックを特定して実際の sync 出力キー集合と一致検証
dec_blocks = [b for b in parsed_blocks if isinstance(b, dict) and "repliedAt" in b and "outcome" in b]
bdir = os.path.join(work, "contract-board")
s2dir = os.path.join(work, "contract-sync-state")
os.makedirs(bdir, exist_ok=True)
with open(os.path.join(bdir, "pr-acme-payments-42.json"), "w", encoding="utf-8") as f:
    json.dump({"title": "t", "url": "https://github.com/acme/payments/pull/42", "column": "you", "state": "abc", "detail": "おすすめ: マージする", "choices": ["マージする", "人のレビューを頼む"], "reply": "マージする", "replyNote": "", "repliedAt": "2026-12-09T01:00:00Z"}, f)
d.sync_board_decisions([bdir], out_dir=s2dir)
actual_dec = json.loads(open(os.path.join(s2dir, "decisions-2026-12.jsonl"), encoding="utf-8").readline())
actual_dec_keys = set(actual_dec.keys()) - {"detail", "askVersion", "replyId", "stopReasonExplicit"}  # 任意オプショナル欄
if len(dec_blocks) != 1 or set(dec_blocks[0].keys()) != actual_dec_keys:
    errs.append(f"doc-decisions-keys-mismatch:doc={sorted(dec_blocks[0].keys()) if dec_blocks else []},actual={sorted(actual_dec_keys)}")

# 7. Phase 3 PR 1: 旧 JSONL の推論 routine（stopReasonExplicit なし）の 10/10 clean セルは 🟢 へ昇格しない（⚪に留まる）
inf_rows = [
    {"id": f"issue-INF-{i}", "repliedAt": f"2026-12-10T03:{i:02d}:00Z", "reply": "着手する", "replyNote": "", "recommended": "着手する", "adopted": True, "title": f"旧推論タスク {i}", "stopReason": "routine"}
    for i in range(10)
]
inf_ins = d.build_insights(inf_rows)
if inf_ins["delegationMap"]["delegateCandidates"] or not inf_ins["delegationMap"]["monitoring"]:
    errs.append("unexplicit-routine-promoted")

# 8. Phase 3 PR 1: スナップショットの askVersion 不一致時は別質問のおすすめを誤注入しない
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
check "Issue#144: stopReason下限・7種enum・4/2/1分母・3計器一致・watch⏳・docs JSON契約がすべて成立する" "$p2_res" "errs=none"

# 優先度3: insights の要仕組み化候補に対象リポの CI/Rulesets/lint 強化 PR ガイダンスが出ること
REPO_HINT_STATE="$WORK/repo-hint-state"
mkdir -p "$REPO_HINT_STATE"
cat >"$REPO_HINT_STATE/decisions-2026-12.jsonl" <<'EOF'
{"id":"pr-acme-app-1","url":"https://github.com/acme/app/pull/1","repliedAt":"2026-12-10T01:00:00Z","recommended":"マージする","reply":"やり直す","replyNote":"マイグレーションのロック確認が足りない","choices":["マージする","やり直す"],"schemaVersion":2}
{"id":"pr-acme-app-2","url":"https://github.com/acme/app/pull/2","repliedAt":"2026-12-10T02:00:00Z","recommended":"マージする","reply":"やり直す","replyNote":"DDL ロック確認が足りない","choices":["マージする","やり直す"],"schemaVersion":2}
EOF
rh_out="$(python3 -B "$YT" retro insights --state-dir "$REPO_HINT_STATE" --since 2026-12-01 --now 2026-12-12T00:00:00Z)"
check "優先度3: retro insights の要仕組み化候補に対象リポ（acme/app）の CI/Rulesets/lint 強化 PR ガイダンスが出る" \
  "$(grep -q '対象リポ `acme/app` の CI/Rulesets/lint 強化 PR を検討' <<<"$rh_out" && echo ok || echo ng)" "ok"

# Step 1: 見送り由来のセルに無関係な clean GitHub リポが同居していても CI PR を誤誘導せず、収集フィルタ較正を出す
NOISE_REPO_STATE="$WORK/noise-repo-state"
mkdir -p "$NOISE_REPO_STATE"
cat >"$NOISE_REPO_STATE/decisions-2026-12.jsonl" <<'EOF'
{"id":"other-clean-1","url":"https://github.com/acme/clean-repo/pull/1","repliedAt":"2026-12-10T01:00:00Z","recommended":"OK","reply":"OK","replyNote":"","choices":["OK","NG"],"stopReason":"routine","schemaVersion":2}
{"id":"other-slack-1","repliedAt":"2026-12-10T02:00:00Z","recommended":"対応する","reply":"やらない","replyNote":"","choices":["対応する","やらない"],"stopReason":"routine","schemaVersion":2}
{"id":"other-slack-2","repliedAt":"2026-12-10T03:00:00Z","recommended":"対応する","reply":"やらない","replyNote":"","choices":["対応する","やらない"],"stopReason":"routine","schemaVersion":2}
{"id":"other-slack-3","repliedAt":"2026-12-10T04:00:00Z","recommended":"対応する","reply":"やらない","replyNote":"","choices":["対応する","やらない"],"stopReason":"routine","schemaVersion":2}
EOF
nr_out="$(python3 -B "$YT" retro insights --state-dir "$NOISE_REPO_STATE" --since 2026-12-01 --now 2026-12-12T00:00:00Z)"
check "Step1: 見送り由来セルで摩擦0の clean-repo に CI PR を誤誘導せず収集フィルタ較正を出す" \
  "$(grep -c 'clean-repo' <<<"$nr_out")|$(grep -c '→ 収集フィルタ・通知条件の較正を検討（見送り由来）' <<<"$nr_out")" "0|1"

# v3.3.18 回帰: watch でドメイン通過はあるが対象一致が 0 件（matchedExposureCount==0）のときは ✅ ではなく ⏳ を出す
W0_STATE="$WORK/watch-zero-match-state"
mkdir -p "$W0_STATE"
cat >"$W0_STATE/decisions-2026-12.jsonl" <<'EOF'
{"id":"pr-acme-app-1","url":"https://github.com/acme/app/pull/1","repliedAt":"2026-12-10T01:00:00Z","recommended":"マージする","reply":"やり直す","replyNote":"Alpha の確認漏れ","choices":["マージする","やり直す"],"title":"Alpha PR","schemaVersion":2}
{"id":"pr-acme-app-2","url":"https://github.com/acme/app/pull/2","repliedAt":"2026-12-12T01:00:00Z","recommended":"マージする","reply":"マージする","replyNote":"","choices":["マージする","やり直す"],"title":"Beta PR","schemaVersion":2}
EOF
python3 -B "$YT" retro watch add --state-dir "$W0_STATE" --id w-alpha --label "Alpha確認" --match "Alpha" --domain pr_merge --since 2026-12-11 >/dev/null
w0_out="$(python3 -B "$YT" retro insights --state-dir "$W0_STATE" --since 2026-12-01 --now 2026-12-12T12:00:00Z)"
check "v3.3.18: watch でドメイン通過 1 件・対象一致 0 件は ✅ にせず ⏳ 未観測にする" \
  "$(grep -c '⏳ `w-alpha`' <<<"$w0_out")|$(grep -c '✅ `w-alpha`' <<<"$w0_out")" "1|0"

# v3.4.0 (#169 & AC 3-2/3-3): --since 指定時も期間トレンドの前期間を as_of_rows から集計し N と標本不足を明示、証跡 URL のみの replyNote は adopted_clean として扱う
TR_STATE="$WORK/v340-trend-state"
mkdir -p "$TR_STATE" "$WORK/v340-ev-cfg"
cat >"$WORK/v340-ev-cfg/config.json" <<'EOF'
{
  "boardUrl": "https://claude.ai/code/artifact/00000000-0000-0000-0000-000000000001",
  "approvalEvidenceUrlPrefixes": ["https://chat.example.com/archives/C01/p"]
}
EOF
cat >"$TR_STATE/decisions-2026-12.jsonl" <<'EOF'
{"id":"pr-acme-app-1","url":"https://github.com/acme/app/pull/1","repliedAt":"2026-12-03T10:00:00Z","recommended":"マージする","reply":"マージする","replyNote":"","adopted":true,"choices":["マージする","待つ"],"schemaVersion":2}
{"id":"pr-acme-app-2","url":"https://github.com/acme/app/pull/2","repliedAt":"2026-12-04T10:00:00Z","recommended":"マージする","reply":"待つ","replyNote":"先に確認","adopted":false,"choices":["マージする","待つ"],"schemaVersion":2}
{"id":"pr-acme-app-3","url":"https://github.com/acme/app/pull/3","repliedAt":"2026-12-11T10:00:00Z","recommended":"マージする","reply":"マージする","replyNote":"https://chat.example.com/archives/C01/p1797247847662489","adopted":true,"choices":["マージする","待つ"],"schemaVersion":2}
{"id":"pr-acme-app-4","url":"https://github.com/acme/app/pull/4","repliedAt":"2026-12-12T10:00:00Z","recommended":"マージする","reply":"マージする","replyNote":"","adopted":true,"choices":["マージする","待つ"],"schemaVersion":2}
EOF
tr_json="$(YOUR_TURN_CONFIG="$WORK/v340-ev-cfg/config.json" python3 -B "$YT" retro insights --state-dir "$TR_STATE" --since 2026-12-08 --days 7 --now 2026-12-14T12:00:00Z --json -)"
tr_md="$(YOUR_TURN_CONFIG="$WORK/v340-ev-cfg/config.json" python3 -B "$YT" retro insights --state-dir "$TR_STATE" --since 2026-12-08 --days 7 --now 2026-12-14T12:00:00Z)"
check "v3.4.0: --since 指定時も前期間を as_of_rows から比較し N と標本不足を出し、証跡 URL のみの replyNote は adopted_clean (steering 0件) になる" \
  "$(jq -r '[.overall.counts.adopted_clean, .overall.counts.adopted_modified, (.steeringExamples|length), .trend.previous.evaluated, .trend.recent.evaluated, .trend.sufficientSample] | join("|")' <<<"$tr_json")|$(grep -c 'N=2 vs 前 7 日 N=2' <<<"$tr_md")|$(grep -c '標本不足' <<<"$tr_md")" \
  "2|0|0|2|2|false|1|1"

# v4.3.4: decisions.py が散文正規表現より先に choiceBindings の構造化 action/kind から domain・stopReason を分類する
CB_DEC_BOARD="$WORK/cb-dec-board"
CB_DEC_STATE="$WORK/cb-dec-state"
mkdir -p "$CB_DEC_BOARD" "$CB_DEC_STATE"
cat >"$CB_DEC_BOARD/pr-acme-app-90.json" <<'EOF'
{"title":"ログ整理の件","url":"https://github.com/acme/app/pull/90","column":"done","replies":[{"replyId":"r90","askVersion":"av90","repliedAt":"2026-12-15T01:00:00Z","reply":"Ship it","replyNote":"","state":"s90","detail":"おすすめ: Ship it","choices":["Ship it","Wait"],"choiceBindings":{"Ship it":{"action":"merge","target":"acme/app#90"}}}]}
EOF
cat >"$CB_DEC_BOARD/pr-acme-app-91.json" <<'EOF'
{"title":"マージ前の確認PR","url":"https://github.com/acme/app/pull/91","column":"done","replies":[{"replyId":"r91","askVersion":"av91","repliedAt":"2026-12-15T02:00:00Z","reply":"OK","replyNote":"","state":"s91","detail":"おすすめ: OK","choices":["OK","Hold"],"choiceBindings":{"OK":{"action":"external_post","target":"acme/app#91","kind":"approve"}}}]}
EOF
python3 -B "$YT" retro insights --board "$CB_DEC_BOARD" --state-dir "$CB_DEC_STATE" --json >/dev/null
check "v4.3.4: decisions sync が散文語彙に惑わされず過去 replies の choiceBindings から pr_merge/irreversible と pr_review/external を分類する" \
  "$(jq -sr 'map("\(.id):\(.domain):\(.stopReason)") | join("|")' "$CB_DEC_STATE/decisions-2026-12.jsonl")" \
  "pr-acme-app-90:pr_merge:irreversible|pr-acme-app-91:pr_review:external"

# v5.0.0: 上流 domain/stopReason(scope・release_deploy)、複数往復合意(multiRoundBoardCount)、yt retro record の分母隔離と failed_autonomy 委譲反証、watch --signal stop-log/manual
V5_BOARD="$WORK/v5-board"
V5_STATE="$WORK/v5-state"
V5_STOPLOG="$WORK/v5-stop-log.jsonl"
mkdir -p "$V5_BOARD" "$V5_STATE"
cat >"$V5_BOARD/rel-acme-1.json" <<'EOF'
{"title":"段階範囲の切り分け","url":"https://github.com/acme/app/issues/99","column":"done","replies":[
  {"replyId":"r1","askVersion":"av1","repliedAt":"2026-12-16T01:00:00Z","reply":"やり直す","replyNote":"先に既存範囲だけ切る","state":"s1","detail":"おすすめ: 一括で進める","choices":["一括で進める","やり直す"],"domain":"design_policy","stopReason":"scope"},
  {"replyId":"r2","askVersion":"av2","repliedAt":"2026-12-16T02:00:00Z","reply":"一括で進める","replyNote":"","state":"s2","detail":"おすすめ: 一括で進める","choices":["一括で進める","やり直す"],"domain":"design_policy","stopReason":"scope"}
]}
EOF
for i in $(seq 1 10); do
  idx="$(printf '%02d' "$i")"
  cat >"$V5_BOARD/issue-rt-${idx}.json" <<EOF
{"title":"定型トリアージ ${idx}","url":"https://github.com/acme/app/issues/${i}","column":"done","replies":[
  {"replyId":"rt${idx}","askVersion":"avrt${idx}","repliedAt":"2026-12-16T03:${idx}:00Z","reply":"着手する","replyNote":"","state":"","detail":"おすすめ: 着手する","choices":["着手する","見送る"],"domain":"issue_triage","stopReason":"routine"}
]}
EOF
done
python3 -B "$YT" retro insights --board "$V5_BOARD" --state-dir "$V5_STATE" --json >/dev/null
# 自律失敗が 0 件の時点では issue_triage x routine (10/10 clean, explicit routine) は delegateCandidates に入る
ins_before_fail="$(python3 -B "$YT" retro insights --state-dir "$V5_STATE" --now 2026-12-17T00:00:00Z --json -)"
check "v5.0.0: 上流 domain/stopReason(scope) と複数往復合意(multiRoundBoardCount=1)が集計され、失敗 0 件の explicit routine 10/10 は委譲候補になる" \
  "$(jq -r '[.multiRoundBoardCount, (.delegationMap.delegateCandidates | map(.domain) | join(",")), (.delegationMap.humanOwned | map("\(.domain):\(.stopReason)") | join(","))] | join("|")' <<<"$ins_before_fail")" \
  "1|issue_triage|design_policy:scope"

# yt retro record で agreed / failed_autonomy (--domain 省略でも Issue URL から issue_triage へ分類、過去日でも --since で委譲ブロック維持) / other_decision を追記
python3 -B "$YT" retro record --state-dir "$V5_STATE" --kind agreed --title "API は v2 パスに切る" --domain design_policy --stop-reason policy --at "2026-12-16T04:00:00Z" >/dev/null
python3 -B "$YT" retro record --state-dir "$V5_STATE" --kind failed_autonomy --title "担当 Issue を誤って自動クローズしかけた" --url "https://github.com/acme/app/issues/77" --stop-reason routine --source retro --at "2026-12-10T04:05:00Z" >/dev/null
python3 -B "$YT" retro record --state-dir "$V5_STATE" --kind other_decision --title "監視しきい値を 5% に維持" --domain other --at "2026-12-16T04:10:00Z" >/dev/null

sum_after_rec="$(python3 -B "$YT" retro insights --state-dir "$V5_STATE" --json)"
ins_after_rec="$(STOP_LOG_FILE="$V5_STOPLOG" python3 -B "$YT" retro insights --state-dir "$V5_STATE" --now 2026-12-17T00:00:00Z --json -)"
ins_since_rec="$(STOP_LOG_FILE="$V5_STOPLOG" python3 -B "$YT" retro insights --state-dir "$V5_STATE" --since 2026-12-15 --now 2026-12-17T00:00:00Z --json -)"
python3 -B "$YT" retro reversals --state-dir "$V5_STATE" --today 2026-12-25 --json "$WORK/v5-rev.json" >/dev/null
check "v5.0.0: retro record の 3 種が insights/reversals のボード分母を汚さず、--domain 省略+Issue URL の過去日 failed_autonomy も --since 指定下で委譲候補をブロックする" \
  "$(jq -r '[.total, .withRecommendation, .adopted, .rejected, .multiRoundBoardCount, .nonBoard.total, .nonBoard.agreed, .nonBoard.failedAutonomy, .nonBoard.otherDecision] | join("|")' <<<"$sum_after_rec")|$(jq -r '[.overall.withRecommendation, .overall.adopted] | join("|")' "$WORK/v5-rev.json")|$(jq -r '[(.delegationMap.delegateCandidates | length), (.delegationMap.monitoring | map(select(.domain=="issue_triage"))[0].blockedByFailedAutonomy), (.delegationMap.automateCandidates | map(select(.domain=="issue_triage"))[0].failedAutonomyCount)] | join("|")' <<<"$ins_after_rec")|$(jq -r '[(.delegationMap.delegateCandidates | length), (.delegationMap.monitoring | map(select(.domain=="issue_triage"))[0].blockedByFailedAutonomy)] | join("|")' <<<"$ins_since_rec")" \
  "12|12|11|1|1|3|1|1|1|12|11|0|true|1|0|true"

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

# v5.0.2: undoneReplies による同期済み返事の取消、stop-log:board-guard の your-turn: 正規化、あとで×2 の multiRound 非計上、--tz 対応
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
check "v5.0.2: Undo 済み返事が母数から消え、あとで×2 は複数往復合意に入らず、stop-log:board-guard が your-turn:board-guard を数え、--tz +09:00 が効く" \
  "$(jq -r '[.withRecommendation, .adopted, .rejected, .multiRoundBoardCount] | join("|")' <<<"$v502_sum")|$(jq -r '.watches[0] | "\(.signal)|\(.fireCount)|\(.zeroFire)"' <<<"$v502_ins")" \
  "1|1|0|0|stop-log:your-turn:board-guard|1|false"

# Undo 前の古いボード書き出しを再同期 (--reconcile 含む) しても Undo 済み返事が復活しない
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
v502_after_stale="$(python3 -B "$YT" retro insights --board "$V502_STALE" --state-dir "$V502_STATE" --reconcile --since 2026-12-19 --tz +09:00 --json)"
check "v5.0.2: Undo 前の古いボード書き出しを --reconcile 付きで再同期しても取消済み返事が復活しない" \
  "$(jq -r '[.synced, .withRecommendation, .adopted, .rejected] | join("|")' <<<"$v502_after_stale")" \
  "0|1|1|0"

# --- v5.0.3: domain 下限強制(pr_merge×routine→irreversible)、retro record 同日重複防止、単一項目あとで×2 の noiseSources 非誤爆、watch seedId 自己再発除外 ---
V503_BOARD="$WORK/v503-board/items"
V503_STATE="$WORK/v503-state"
mkdir -p "$V503_BOARD" "$V503_STATE"
for i in $(seq 1 10); do
  cat >"$V503_BOARD/pr-acme-app-${i}.json" <<EOF
{
  "title": "PR #${i}",
  "column": "done",
  "url": "https://github.com/acme/app/pull/${i}",
  "domain": "pr_merge",
  "stopReason": "routine",
  "detail": "おすすめ: マージする\n根拠: PR #${i}\n読んだもの: https://github.com/acme/app/pull/${i}",
  "choices": ["マージする", "やらない"],
  "recommendedChoice": "マージする",
  "reply": "マージする",
  "replyId": "rid-m-${i}",
  "repliedAt": "2026-12-18T10:$(printf '%02d' "$i"):00Z",
  "handledAt": "2026-12-18T10:$(printf '%02d' "$i"):00Z",
  "replies": [{"replyId": "rid-m-${i}", "repliedAt": "2026-12-18T10:$(printf '%02d' "$i"):00Z", "reply": "マージする", "recommendedChoice": "マージする", "domain": "pr_merge", "stopReason": "routine"}]
}
EOF
done
cat >"$V503_BOARD/issue-defer-same.json" <<'EOF'
{
  "title": "単一保留案件",
  "column": "you",
  "domain": "issue_triage",
  "stopReason": "routine",
  "detail": "おすすめ: 進める\n根拠: #1",
  "choices": ["進める", "やらない"],
  "recommendedChoice": "進める",
  "reply": "あとで",
  "repliedAt": "2026-12-18T12:05:00Z",
  "handledAt": "",
  "replies": [
    {"replyId": "rid-d1", "repliedAt": "2026-12-18T12:00:00Z", "reply": "あとで", "recommendedChoice": "進める", "domain": "issue_triage", "stopReason": "routine"},
    {"replyId": "rid-d2", "repliedAt": "2026-12-18T12:05:00Z", "reply": "あとで", "recommendedChoice": "進める", "domain": "issue_triage", "stopReason": "routine"}
  ]
}
EOF
cat >"$V503_BOARD/pr-watch-seed.json" <<'EOF'
{
  "title": "Watch 種項目 magic-watch-token",
  "column": "you",
  "domain": "pr_review",
  "stopReason": "external",
  "detail": "おすすめ: 承認する\n根拠: #1",
  "choices": ["承認する", "差し戻す"],
  "recommendedChoice": "承認する",
  "reply": "差し戻す",
  "repliedAt": "2026-12-17T13:00:00Z",
  "handledAt": "",
  "replies": [
    {"replyId": "rid-ws1", "repliedAt": "2026-12-17T13:00:00Z", "reply": "差し戻す", "choices": ["承認する", "差し戻す"], "recommendedChoice": "承認する", "domain": "pr_review", "stopReason": "external"}
  ]
}
EOF
python3 -B "$YT" retro insights --board "$WORK/v503-board" --state-dir "$V503_STATE" --json >/dev/null
python3 -B "$YT" retro watch add --state-dir "$V503_STATE" --id w-seed --label "種項目の再発除外" --domain pr_review --match "magic-watch-token" --seed-id pr-watch-seed --since 2026-12-18 >/dev/null
cat >"$V503_BOARD/pr-watch-seed.json" <<'EOF'
{
  "title": "Watch 種項目 magic-watch-token",
  "column": "you",
  "domain": "pr_review",
  "stopReason": "external",
  "detail": "おすすめ: 承認する\n根拠: #1",
  "choices": ["承認する", "差し戻す"],
  "recommendedChoice": "承認する",
  "reply": "差し戻す",
  "repliedAt": "2026-12-18T13:00:00Z",
  "handledAt": "",
  "replies": [
    {"replyId": "rid-ws1", "repliedAt": "2026-12-17T13:00:00Z", "reply": "差し戻す", "choices": ["承認する", "差し戻す"], "recommendedChoice": "承認する", "domain": "pr_review", "stopReason": "external"},
    {"replyId": "rid-ws2", "repliedAt": "2026-12-18T13:00:00Z", "reply": "差し戻す", "choices": ["承認する", "差し戻す"], "recommendedChoice": "承認する", "domain": "pr_review", "stopReason": "external"}
  ]
}
EOF
python3 -B "$YT" retro insights --board "$WORK/v503-board" --state-dir "$V503_STATE" --json >/dev/null
rec1="$(python3 -B "$YT" retro record --state-dir "$V503_STATE" --kind failed_autonomy --title "同一日重複テスト" --domain issue_triage --at 2026-12-18T14:00:00Z)"
rec2="$(python3 -B "$YT" retro record --state-dir "$V503_STATE" --kind failed_autonomy --title "同一日重複テスト" --domain issue_triage --at 2026-12-18T15:00:00Z)"
rec3="$(python3 -B "$YT" retro record --state-dir "$V503_STATE" --kind failed_autonomy --title "同一日重複テスト" --domain pr_review --at 2026-12-18T15:05:00Z)"
v503_ins="$(python3 -B "$YT" retro insights --state-dir "$V503_STATE" --now 2026-12-19T00:00:00Z --json -)"
check "v5.0.3: pr_merge×routine は irreversible に昇格して委譲候補に入らず、単一項目のあとで×2 は noiseSources に入らず、watch の同一質問再保存は自己再発に数えず、retro record 同日同領域重複のみ抑止し別領域は記録する" \
  "$(jq -r '[(.delegationMap.delegateCandidates | length), (.noiseSources | length), .watches[0].recurrenceCount] | join("|")' <<<"$v503_ins")|$(jq -r '.appended' <<<"$rec1")|$(jq -r '.appended' <<<"$rec2")|$(jq -r '.appended' <<<"$rec3")" \
  "0|0|0|true|false|true"

# --- v7.0.0 回帰: 初回同期前 Undo の古い書き出し再同期非復活、--strict 失敗時のカーソル非進行、存在しない --board の rc=2 拒否 ---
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
v7_preundo_after="$(python3 -B "$YT" retro insights --board "$V7_UNDO_OLD" --state-dir "$V7_UNDO_STATE" --reconcile --json)"
check "v7.0.0: 初回同期前に Undo された返事も tombstone 保存され、後から Undo 前の古い書き出しを --reconcile しても復活しない" \
  "$(jq -r '[.synced, .total] | join("|")' <<<"$v7_preundo_after")" \
  "0|0"

V7_STRICT_STATE="$WORK/v7-strict-state"
mkdir -p "$V7_STRICT_STATE"
cat >"$V7_STRICT_STATE/decisions-2026-12.jsonl" <<'EOF'
{"id":"issue-strict-1","repliedAt":"2026-12-19T02:00:00Z","reply":"A：方式1","replyNote":"","recommended":"","adopted":false,"title":"未解決"}
EOF
v7_strict_rc="$(python3 -B "$YT" retro insights --state-dir "$V7_STRICT_STATE" --since-cursor --strict --update-cursor >/dev/null 2>&1; echo "$?")"
v7_strict_retry="$(python3 -B "$YT" retro insights --state-dir "$V7_STRICT_STATE" --since-cursor --json | jq -r '.total')"
v7_missing_board_rc="$(python3 -B "$YT" retro insights --board "$WORK/no-such-board-dir" --state-dir "$V7_STRICT_STATE" >/dev/null 2>&1; echo "$?")"
check "v7.0.0: --strict 失敗時は --update-cursor でもカーソルを進めず、存在しない --board は rc=2 で拒否する" \
  "${v7_strict_rc}|$([ ! -e "$V7_STRICT_STATE/retro-state.json" ] && echo nostate || echo hasstate)|${v7_strict_retry}|${v7_missing_board_rc}" \
  "1|nostate|1|2"

exit "$FAILED"
