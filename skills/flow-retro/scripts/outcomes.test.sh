#!/bin/bash
#
# outcomes.py（判断の仕事の成果表：期間別・種類別の件数、採用率、撤回、難しい判断、扱った文脈の数、まとめ答えの規模）のテスト。
#   bash skills/flow-retro/scripts/outcomes.test.sh
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/outcomes.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
FAILED=0

check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2"
    FAILED=1
  fi
}

# 1. replies.jsonl（collect.py --replies-only 相当）と reversals.json・messages.jsonl・過去 calibration-digest.json を用意
#    2026-12-01..2026-12-07 の内訳（計 8 件）:
#      - merge: 2 件（推奨あり 2、採用 2、判定経過 2、確定撤回 1） [repo: acme/app, group/sub/web]
#      - review: 1 件（推奨あり 1、採用 1、判定経過 1、撤回 0）     [repo: acme/app, work: #15（裸番号は project 非計上）]
#      - post: 1 件（推奨あり 1、採用 0、判定経過 0、撤回 0）       [slack]
#      - issue: 2 件（推奨あり 2、採用 1、判定経過 1、撤回 0）      [linear: PAY（小文字 pay-102 正規化・SHA-256 誤検知防止）, AUTH]
#      - note: 1 件（推奨あり 1、採用 1、期間未満 1 → 判定経過 0）  [notes]
#      - other: 1 件（推奨なし 0、chat 直接）                        [chat]
#    難しい判断 = 方針・好み (issue 2 + note 1 = 3) + 不可逆・対外 (merge 2 + review 1 + post 1 = 4) = 7（other 1 は除外）
#    扱った文脈の数 = 発生源システム 5 (github, linear, slack, notes, chat) / プロジェクト 2 (PAY, AUTH) / リポジトリ 2 (acme/app, group/sub/web)
#    messages.jsonl の収集回数 = 2 回（「さあやるぞ」重複行は 1 回に正規化、引用・否定・旧窓口の素の「窓口を引き継いで」・subagents は除外） → 8 / 2 = 4.0 件/回
cat >"$WORK/replies.jsonl" <<'EOF'
{"id":"pr-acme-app-0","repliedAt":"2026-11-30T23:00:00Z","reply":"マージする","replyNote":"","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/1","work":"PAY-99","title":"前回境界日の返事（1/5件のみ残存）","detail":"おすすめ: マージする"}
{"id":"pr-acme-app-10","repliedAt":"2026-12-01T09:05:00Z","reply":"マージする","replyNote":"SECRET_RAW_NOTE_1","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/10","work":"PAY-101","title":"PR #10 (SHA-256 check)","detail":"おすすめ: マージする"}
{"id":"pr-acme-app-10","repliedAt":"2026-12-01T09:05:00Z","reply":"マージする","replyNote":"SECRET_RAW_NOTE_1","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/10","work":"PAY-101","title":"PR #10 duplicate","detail":"おすすめ: マージする"}
{"id":"pr-web-22","repliedAt":"2026-12-01T09:12:00Z","reply":"マージする","replyNote":"","recommended":"マージする","adopted":true,"url":"","work":"group/sub/web#22","title":"PR #22","detail":"おすすめ: マージする"}
{"id":"pr-acme-app-15","repliedAt":"2026-12-01T09:20:00Z","reply":"approve する","replyNote":"","recommended":"approve する","adopted":true,"url":"https://github.com/acme/app/pull/15","work":"#15","title":"他者 PR レビュー","detail":"おすすめ: approve する"}
{"id":"slack-C01-100","repliedAt":"2026-12-03T14:00:00Z","reply":"文面を直して送る","replyNote":"","recommended":"そのまま送る","adopted":false,"url":"https://example.com/slack/1","work":"","title":"Slack 返信","detail":"おすすめ: そのまま送る"}
{"id":"issue-PAY-102","repliedAt":"2026-12-03T14:10:00Z","reply":"A案で進める","replyNote":"","recommended":"A案で進める","adopted":true,"url":"","work":"pay-102","title":"決済仕様 SHA-256 UTF-8","detail":"おすすめ: A案で進める"}
{"id":"issue-AUTH-5","repliedAt":"2026-12-03T14:18:00Z","reply":"B案にする","replyNote":"","recommended":"A案にする","adopted":false,"url":"","work":"AUTH-5","title":"認証方針","detail":"おすすめ: A案にする"}
{"id":"note-retro-rule1","repliedAt":"2026-12-06T08:00:00Z","reply":"残す","replyNote":"","recommended":"残す","adopted":true,"url":"","work":"","title":"仕組みの見直し","detail":"おすすめ: 残す"}
{"id":"chat-quick-1","repliedAt":"2026-12-06T08:05:00Z","reply":"了解","replyNote":"","recommended":"","adopted":false,"url":"","work":"","title":"確認のみ","detail":""}
EOF

cat >"$WORK/stats.json" <<'EOF'
{
  "today": "2026-12-10",
  "windowDays": 7,
  "reversalVerified": true,
  "overall": {"totalReplies": 8, "withRecommendation": 7, "adopted": 5, "maturedAdopted": 4, "reversed": 1, "adoptionRate": 0.7143, "reversalRate": 0.25},
  "byCategory": {
    "merge": {"totalReplies": 2, "withRecommendation": 2, "adopted": 2, "maturedAdopted": 2, "reversed": 1, "reversalVerified": true, "adoptionRate": 1.0, "reversalRate": 0.5},
    "review": {"totalReplies": 1, "withRecommendation": 1, "adopted": 1, "maturedAdopted": 1, "reversed": 0, "reversalVerified": true, "adoptionRate": 1.0, "reversalRate": 0.0},
    "post": {"totalReplies": 1, "withRecommendation": 1, "adopted": 0, "maturedAdopted": 0, "reversed": 0, "reversalVerified": true, "adoptionRate": 0.0, "reversalRate": null},
    "issue": {"totalReplies": 2, "withRecommendation": 2, "adopted": 1, "maturedAdopted": 1, "reversed": 0, "reversalVerified": true, "adoptionRate": 0.5, "reversalRate": 0.0},
    "note": {"totalReplies": 1, "withRecommendation": 1, "adopted": 1, "maturedAdopted": 0, "reversed": 0, "reversalVerified": true, "adoptionRate": 1.0, "reversalRate": null},
    "other": {"totalReplies": 1, "withRecommendation": 0, "adopted": 0, "maturedAdopted": 0, "reversed": 0, "reversalVerified": true, "adoptionRate": null, "reversalRate": null}
  },
  "confirmedReversals": [
    {"id": "pr-acme-app-10", "repliedAt": "2026-12-01T09:05:00Z", "category": "merge", "evidence": "revert commit abc12345"}
  ]
}
EOF

cat >"$WORK/messages.jsonl" <<'EOF'
{"time":"2026-12-01T09:00:00Z","session":"s1.jsonl","text":"さあやるぞ"}
{"time":"2026-12-01T09:00:00Z","session":"s1-resumed.jsonl","text":"さあやるぞ"}
{"time":"2026-12-01T09:01:00Z","session":"s1/subagents/agent-1.jsonl","text":"さあやるぞ"}
{"time":"2026-12-02T10:00:00Z","session":"s1.jsonl","text":"今どうなってる？"}
{"time":"2026-12-02T11:00:00Z","session":"worker.jsonl","text":"SKILL.md の「ボードを更新して」の説明を直して"}
{"time":"2026-12-02T12:00:00Z","session":"worker.jsonl","text":"ボードを更新しないで"}
{"time":"2026-12-02T13:00:00Z","session":"worker.jsonl","text":"「さあやるぞ」と言われたときのテストを追加して"}
{"time":"2026-12-02T14:00:00Z","session":"worker.jsonl","text":"README を更新してください"}
{"time":"2026-12-02T15:00:00Z","session":"worker.jsonl","text":"Let's start implementing feature X"}
{"time":"2026-12-02T16:00:00Z","session":"s1.jsonl","text":"窓口を引き継いで"}
{"time":"2026-12-02T18:00:00Z","session":"s1.jsonl","text":"整理して"}
{"time":"2026-12-03T13:55:00Z","session":"s2.jsonl","text":"窓口を引き継いで sess-old-01"}
EOF

cat >"$WORK/digest.json" <<'EOF'
{
  "schemaVersion": 1,
  "containsRawReplies": false,
  "periods": [
    {
      "period": "2026-11-15..2026-11-30",
      "windowDays": 7,
      "overall": {"totalReplies": 5, "withRecommendation": 5, "adopted": 4, "adoptionRate": 0.8, "maturedAdopted": 4, "reversalVerified": true, "reversed": 1, "reversalRate": 0.25},
      "byCategory": {
        "merge": {"totalReplies": 3, "withRecommendation": 3, "adopted": 3, "adoptionRate": 1.0, "maturedAdopted": 3, "reversalVerified": true, "reversed": 1, "reversalRate": 0.3333},
        "issue": {"totalReplies": 2, "withRecommendation": 2, "adopted": 1, "adoptionRate": 0.5, "maturedAdopted": 1, "reversalVerified": true, "reversed": 0, "reversalRate": 0.0}
      }
    }
  ]
}
EOF

python3 "$SCRIPT" \
  --replies "$WORK/replies.jsonl" \
  --stats "$WORK/stats.json" \
  --messages "$WORK/messages.jsonl" \
  --digest "$WORK/digest.json" \
  --period "2026-12-01..2026-12-07" \
  --out "$WORK/outcomes.json" \
  --markdown "$WORK/outcomes.md" \
  --now "2026-12-10T00:00:00Z" >/dev/null
rc_run=$?
check "outcomes.py が終了コード 0 で JSON と Markdown を生成する" \
  "${rc_run}-$([ -f "$WORK/outcomes.json" ] && echo yes || echo no)-$([ -f "$WORK/outcomes.md" ] && echo yes || echo no)" "0-yes-yes"

# 2. 数値精度の検証（過去ダイジェスト期間の取り込み＋今期の 6 指標すべて）
check "過去ダイジェスト期間と指定期間の 2 期間が記録され、今期の件数・採用率・撤回・難しい判断・文脈数・まとめ答え規模が正確" \
  "$(jq -r '
    .periods as $ps |
    ($ps | length | tostring) + ":" +
    $ps[0].period + ":" + ($ps[0].difficultDecisions.total | tostring) + ":" + ($ps[0].contexts | tostring) + "|" +
    $ps[1].period + ":" +
    ($ps[1].overall.totalReplies | tostring) + ":" +
    ($ps[1].overall.adopted | tostring) + "/" + ($ps[1].overall.withRecommendation | tostring) + ":" +
    ($ps[1].overall.reversed | tostring) + "/" + ($ps[1].overall.maturedAdopted | tostring) + ":" +
    ($ps[1].difficultDecisions.total | tostring) + "(" + ($ps[1].difficultDecisions.policyPreference | tostring) + "+" + ($ps[1].difficultDecisions.irreversibleExternal | tostring) + "):" +
    ($ps[1].contexts.systems | tostring) + "-" + ($ps[1].contexts.projects | tostring) + "-" + ($ps[1].contexts.repositories | tostring) + ":" +
    ($ps[1].batchScale.averageDecisions | tostring) + "@" + $ps[1].batchScale.basis
  ' "$WORK/outcomes.json")" \
  "2:2026-11-15..2026-11-30:5:null|2026-12-01..2026-12-07:8:5/7:1/4:7(3+4):5-2-2:4.0@collect_messages"

# 3. 同一期間の 2 回目実行（--stats 省略の再実行を含む）でも検証済み撤回率が消えず、生履歴や秘密文字列が JSON に漏れないこと
python3 "$SCRIPT" \
  --replies "$WORK/replies.jsonl" \
  --messages "$WORK/messages.jsonl" \
  --period "2026-12-01..2026-12-07" \
  --out "$WORK/outcomes.json" \
  --markdown "$WORK/outcomes.md" \
  --now "2026-12-10T01:00:00Z" >/dev/null
check "同期間の再実行で検証済み撤回率が保持され、containsRawReplies=false かつ生テキスト・個別リポジトリ名が JSON に残らない" \
  "$(jq -r '"\(.containsRawReplies)-\(.periods | length)-\(.periods[1].overall.reversalVerified)-\(.periods[1].overall.reversed)"' "$WORK/outcomes.json")-$(grep -cE 'SECRET_RAW_NOTE_1|acme/app|group/sub/web|PAY-101' "$WORK/outcomes.json")" \
  "false-2-true-1-0"

# 4. 全期間 replies.jsonl（11 月分＋12 月分）＋過去 calibration-digest.json（--stats 無し）で、
#    過去期間はダイジェストの検証済み撤回率を保持しつつ replies から文脈数・まとめ規模を補完し、未検証の今期は unknown にすること
cat >"$WORK/all-replies.jsonl" <<'EOF'
{"id":"pr-acme-app-10","repliedAt":"2026-12-01T09:05:00Z","reply":"マージする","replyNote":"SECRET_RAW_NOTE_1","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/10","work":"PAY-101","title":"PR #10 (SHA-256 check)","detail":"おすすめ: マージする"}
{"id":"pr-web-22","repliedAt":"2026-12-01T09:12:00Z","reply":"マージする","replyNote":"","recommended":"マージする","adopted":true,"url":"","work":"group/sub/web#22","title":"PR #22","detail":"おすすめ: マージする"}
{"id":"pr-acme-app-15","repliedAt":"2026-12-01T09:20:00Z","reply":"approve する","replyNote":"","recommended":"approve する","adopted":true,"url":"https://github.com/acme/app/pull/15","work":"#15","title":"他者 PR レビュー","detail":"おすすめ: approve する"}
{"id":"slack-C01-100","repliedAt":"2026-12-03T14:00:00Z","reply":"文面を直して送る","replyNote":"","recommended":"そのまま送る","adopted":false,"url":"https://example.com/slack/1","work":"","title":"Slack 返信","detail":"おすすめ: そのまま送る"}
{"id":"issue-PAY-102","repliedAt":"2026-12-03T14:10:00Z","reply":"A案で進める","replyNote":"","recommended":"A案で進める","adopted":true,"url":"","work":"pay-102","title":"決済仕様 SHA-256 UTF-8","detail":"おすすめ: A案で進める"}
{"id":"issue-AUTH-5","repliedAt":"2026-12-03T14:18:00Z","reply":"B案にする","replyNote":"","recommended":"A案にする","adopted":false,"url":"","work":"AUTH-5","title":"認証方針","detail":"おすすめ: A案にする"}
{"id":"note-retro-rule1","repliedAt":"2026-12-06T08:00:00Z","reply":"残す","replyNote":"","recommended":"残す","adopted":true,"url":"","work":"","title":"仕組みの見直し","detail":"おすすめ: 残す"}
{"id":"chat-quick-1","repliedAt":"2026-12-06T08:05:00Z","reply":"了解","replyNote":"","recommended":"","adopted":false,"url":"","work":"","title":"確認のみ","detail":""}
{"id":"pr-acme-app-1","repliedAt":"2026-11-20T10:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/1","work":"PAY-90"}
{"id":"pr-acme-app-2","repliedAt":"2026-11-20T10:05:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/2","work":"PAY-91"}
{"id":"pr-acme-app-3","repliedAt":"2026-11-20T10:10:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/3","work":"PAY-92"}
{"id":"issue-PAY-93","repliedAt":"2026-11-25T11:00:00Z","reply":"進める","recommended":"進める","adopted":true,"url":"","work":"PAY-93"}
{"id":"issue-OPS-1","repliedAt":"2026-11-25T11:10:00Z","reply":"見送る","recommended":"進める","adopted":false,"url":"","work":"OPS-1"}
EOF
python3 "$SCRIPT" \
  --replies "$WORK/all-replies.jsonl" \
  --digest "$WORK/digest.json" \
  --period "2026-12-01..2026-12-07" \
  --out "$WORK/ro-outcomes.json" \
  --markdown "$WORK/ro-outcomes.md" >/dev/null
check "全期間 replies＋digest（--stats 無し）で過去期間は検証済み撤回率を保ち文脈数を補完し、未検証の今期は 30 分窓＋unknown にする" \
  "$(jq -r '"\(.periods[0].overall.reversalVerified):\(.periods[0].overall.reversed):\(.periods[0].contexts.projects):\(.periods[0].batchScale.replyBatches)|\(.periods[1].batchScale.basis)-\(.periods[1].batchScale.replyBatches)-\(.periods[1].batchScale.averageDecisions)-\(.periods[1].overall.reversalVerified)-\(.periods[1].overall.reversed)"' "$WORK/ro-outcomes.json")-$(grep -c 'unknown' "$WORK/ro-outcomes.md" | awk '{print ($1>=2)?"ok":"ng"}')" \
  "true:1:2:2|reply_window_30m-3-2.67-false-null-ok"

# 5. 正直さの制約 3 点と読み手向け文面（①「ミス」と呼ばず「撤回」かつ分母明記、②「コンテキストスイッチ」不使用・代理指標明記、③機械的分類の注記、④内部ファイル名非露出）
md_txt="$(cat "$WORK/outcomes.md")"
read_md="$(python3 "$SCRIPT" --read "$WORK/outcomes.json")"
check "正直さの制約 3 点・分母説明・内部ファイル名非露出・--read 一致を満たす" \
  "$(grep -c 'ミス' "$WORK/outcomes.md")-$(grep -ciE 'コンテキストスイッチ|context[- ]switch' "$WORK/outcomes.md")-$(grep -cE 'messages\.jsonl|collect\.py|生履歴なし' "$WORK/outcomes.md")-$(grep -c '撤回' "$WORK/outcomes.md" | awk '{print ($1>=3)?"ok":"ng"}')-$(grep -c '判定ウィンドウ経過済みの採用件数' "$WORK/outcomes.md")-$(grep -c '扱った文脈の数' "$WORK/outcomes.md" | awk '{print ($1>=1)?"ok":"ng"}')-$(grep -c 'まとめ答えの規模' "$WORK/outcomes.md" | awk '{print ($1>=1)?"ok":"ng"}')-$(grep -c '代理指標' "$WORK/outcomes.md" | awk '{print ($1>=1)?"ok":"ng"}')-$(grep -c '種類分類に基づ' "$WORK/outcomes.md" | awk '{print ($1>=1)?"ok":"ng"}')-$([ -n "$md_txt" ] && [ "$md_txt" = "$read_md" ] && echo same || echo diff)" \
  "0-0-0-ok-1-ok-ok-ok-ok-same"

# 6. --by month で複数月を自動分割できること、および不正な --period・入力欠落・ファイル／親ディレクトリ symlink をすべて rc=2 で拒否すること
cat >"$WORK/multi-month.jsonl" <<'EOF'
{"id":"pr-acme-app-1","repliedAt":"2026-11-10T10:00:00Z","reply":"マージする","recommended":"マージする","adopted":true,"url":"https://github.com/acme/app/pull/1","work":""}
{"id":"issue-PAY-1","repliedAt":"2026-12-02T10:00:00Z","reply":"進める","recommended":"進める","adopted":true,"url":"","work":"PAY-1"}
EOF
cat >"$WORK/en-messages.jsonl" <<'EOF'
{"time":"2026-12-02T09:50:00Z","session":"s1.jsonl","text":"Let's start"}
{"time":"2026-12-02T15:00:00Z","session":"s1.jsonl","text":"What's on for today?"}
EOF
python3 "$SCRIPT" --replies "$WORK/multi-month.jsonl" --messages "$WORK/en-messages.jsonl" --by month --out "$WORK/monthly.json" >/dev/null
python3 "$SCRIPT" --replies "$WORK/multi-month.jsonl" --period "2026-12-10..2026-12-01" --out "$WORK/bad.json" >/dev/null 2>&1
rc_rev_period=$?
python3 "$SCRIPT" --out "$WORK/bad2.json" >/dev/null 2>&1
rc_no_input=$?

mkdir -p "$WORK/real-out"
ln -s "$WORK/real-out" "$WORK/sym-dir"
ln -s "$WORK/multi-month.jsonl" "$WORK/sym-replies.jsonl"
touch "$WORK/real-out/target.json"
ln -s "$WORK/real-out/target.json" "$WORK/sym-out.json"

python3 "$SCRIPT" --replies "$WORK/multi-month.jsonl" --out "$WORK/sym-out.json" >/dev/null 2>&1
rc_sym_out=$?
python3 "$SCRIPT" --replies "$WORK/multi-month.jsonl" --out "$WORK/sym-dir/nested.json" >/dev/null 2>&1
rc_sym_parent=$?
python3 "$SCRIPT" --replies "$WORK/sym-replies.jsonl" --out "$WORK/real-out/ok.json" >/dev/null 2>&1
rc_sym_in=$?
python3 "$SCRIPT" --read "$WORK/sym-out.json" >/dev/null 2>&1
rc_sym_read=$?

check "--by month と英語トリガー収集回数、逆転期間・入力欠落・入出力 symlink（親ディレクトリ含む）の rc=2 拒否" \
  "$(jq -r '([.periods[].period] | join(",")) + "@" + (.periods[1].batchScale.collectRounds | tostring)' "$WORK/monthly.json")-${rc_rev_period}-${rc_no_input}-${rc_sym_out}-${rc_sym_parent}-${rc_sym_in}-${rc_sym_read}-$([ -f "$WORK/real-out/nested.json" ] && echo leaked || echo clean)" \
  "2026-11-01..2026-11-30,2026-12-01..2026-12-31@2-2-2-2-2-2-2-clean"

exit "$FAILED"
