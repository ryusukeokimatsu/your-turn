#!/bin/bash
#
# metrics.py のテスト。セッションの記録を一時フォルダに置いて、物差しの数え方を確かめる。
#   bash scripts/yt-retro-metrics.test.sh
set -u
unset CDPATH

YT="$(cd "$(dirname "$0")" && pwd)/yt.py"
raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export YOUR_TURN_CONFIG="$WORK/no-config.json"
FAILED=0
check() {
  if grep -qF -- "$3" <<<"$2"; then r=yes; else r=no; fi
  if [ "$r" = "$4" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want $4: $3"; while IFS= read -r l; do echo "  got: $l"; done <<<"$2"; FAILED=1; fi
}

mkdir -p "$WORK/p/win/subagents" "$WORK/p/work"
# 応答 1 行。$1: 時刻、$2: message.id、$3: cache_read、$4: input
resp() { echo "{\"type\":\"assistant\",\"timestamp\":\"$1\",\"message\":{\"id\":\"$2\",\"usage\":{\"input_tokens\":$4,\"cache_read_input_tokens\":$3,\"cache_creation_input_tokens\":0}}}"; }
human() { echo "{\"type\":\"user\",\"timestamp\":\"$1\",\"origin\":{\"kind\":\"human\"},\"message\":{\"content\":\"$2\"}}"; }
peer() { echo "{\"type\":\"user\",\"timestamp\":\"$1\",\"origin\":{\"kind\":\"peer\"},\"isMeta\":true,\"message\":{\"content\":\"report\"}}"; }

# 窓口。日付は UTC+09:00 で 2026-12-02 になる時刻にする
{
  human 2026-12-01T23:00:00Z 'さあやるぞ〜'
  resp 2026-12-01T23:00:01Z w1 90000 10000      # 文脈 10 万
  resp 2026-12-01T23:00:01Z w1 90000 10000      # 同じ応答の 2 行目
  resp 2026-12-01T23:00:02Z w2 190000 10000     # 20 万
  human 2026-12-01T23:10:00Z '答えたよ〜'
  resp 2026-12-01T23:10:01Z w3 200000 10000     # 21 万
  resp 2026-12-01T23:10:02Z w4 220000 10000     # 23 万（返事の回で +3 万）
  resp 2026-12-01T23:10:03Z w0 0 0              # API の失敗
  peer 2026-12-01T23:20:00Z
  resp 2026-12-01T23:20:01Z w5 230000 10000     # 24 万（報告の回で +1 万）
  human 2026-12-01T23:30:00Z '答えた'
  echo '{"type":"system","subtype":"compact_boundary","timestamp":"2026-12-01T23:30:01Z"}'
  resp 2026-12-01T23:30:02Z w6 40000 10000      # 要約のあと 5 万。増え方に数えない
  human 2026-12-01T23:40:00Z 'これは？'
  resp 2026-12-01T23:40:01Z w7 50000 10000      # 6 万（前の回から +1 万）
  resp 2026-12-02T16:00:00Z w8 50000 10000      # 翌日（UTC+09:00）の応答
} >"$WORK/p/win/s1.jsonl"
# 窓口のサブエージェント。読み直しの合計に入り、窓口には入らない。1 つは安いモデル
{
  resp 2026-12-01T23:05:00Z a1 70000 1000 | sed 's/"message":{/"isSidechain":true,"message":{"model":"claude-sonnet-x",/'
  resp 2026-12-01T23:05:01Z a2 0 1000 | sed 's/"message":{/"isSidechain":true,"message":{"model":"claude-opus-x",/'
} >"$WORK/p/win/subagents/agent-1.jsonl"
# 作業のセッション。窓口ではない
{ human 2026-12-01T23:00:00Z 'Issue を進めて'; resp 2026-12-01T23:00:01Z k1 100000 0; resp 2026-12-01T23:00:02Z w2 190000 10000; } >"$WORK/p/work/s2.jsonl"

out="$(python3 -B "$YT" retro metrics --day 2026-12-02 --projects "$WORK/p")"
# 読み直し: 窓口 9+19+20+22+23+4+5=102 万 + サブエージェント 7 万 + 作業 10 万（w2 は重複で数えない）= 119 万
check "読み直しの合計は、重複と別の日を除いて全部を足す" "$out" '1 日の読み直しの合計: 119.0 万トークン（応答 10 回' yes
check "窓口の読み直しは本体の応答だけ" "$out" 'うち窓口: 102.0 万トークン（85%）' yes
check "サブエージェントのモデルを数える" "$out" 'サブエージェントの応答: 2 回（うち sonnet・haiku 50%）' yes
check "届いたメッセージ 1 件あたりの窓口の読み直し" "$out" '1 件あたりの読み直し: 21.4 万トークン（5 件' yes
check "集める合図のあるセッションを窓口にする" "$out" '| s1 | 7 |' yes
check "集める合図の無いセッションは窓口にしない" "$out" '| s2 |' no
check "最初・最大の文脈と要約の回数" "$out" '| 10.0 万 | 24.0 万 | 1 |' yes
check "答えた 1 回あたりの応答数" "$out" '「答えた」1 回あたりの応答数: 1.5（2 回' yes
check "集める回は最初の応答から測る" "$out" '| 集める | 1 | 10.0 万 | 10.0 万 | 2.0 | 28.0 万 |' yes
check "返事の回は前の回の終わりから測り、要約を挟んだ回を除く" "$out" '| 返事 | 2 | 3.0 万 | 3.0 万 | 1.5 | 23.0 万 |' yes
check "報告の回を分ける" "$out" '| 報告 | 1 | 1.0 万 | 1.0 万 | 1.0 | 23.0 万 |' yes
check "要約のあとの回は要約後の文脈から測り、日をまたいだ応答も始めの日の回に入れる" "$out" '| そのほか | 1 | 1.0 万 | 1.0 万 | 2.0 | 10.0 万 |' yes
check "要約を挟んだ回を知らせる" "$out" '自動の要約を挟んだメッセージ 1 件は' yes

out="$(python3 -B "$YT" retro metrics --day 2026-12-02 --projects "$WORK/p" --window s2)"
check "--window で渡したセッションを窓口にする" "$out" '| s2 | 2 |' yes

# 要約のあとに応答が無いまま次のメッセージが届いても、要約の前の文脈を基準にしない
mkdir -p "$WORK/q/win"
{
  human 2026-12-01T23:00:00Z 'さあやるぞ'
  resp 2026-12-01T23:00:01Z x1 190000 10000     # 20 万
  human 2026-12-01T23:10:00Z 'これは？'
  resp 2026-12-01T23:10:01Z x4 240000 10000     # 25 万。この応答のあとに要約し、要約のあとの応答は無い
  echo '{"type":"system","subtype":"compact_boundary","timestamp":"2026-12-01T23:10:02Z"}'
  human 2026-12-01T23:20:00Z 'それは？'
  resp 2026-12-01T23:20:01Z x2 40000 10000      # 5 万
  resp 2026-12-01T23:20:02Z x3 50000 10000      # 6 万
} >"$WORK/q/win/s3.jsonl"
# 同じ応答を持つ 2 つ目の窓口の記録（再開したセッションなど）
{ human 2026-12-01T23:30:00Z 'さあやるぞ'; resp 2026-12-01T23:00:01Z x1 190000 10000; } >"$WORK/q/win/s4.jsonl"
out="$(python3 -B "$YT" retro metrics --day 2026-12-02 --projects "$WORK/q")"
check "要約のあとの回は、要約の前の文脈と比べない" "$out" '| そのほか | 2 | 1.0 万 | 1.0 万 |' yes
check "ほかの窓口の記録を写しただけの回は、届いたメッセージに数えない" "$out" '1 件あたりの読み直し: 17.3 万トークン（3 件' yes
check "複数の窓口の記録にある同じ応答は、窓口の読み直しに 1 回だけ足す" "$out" 'うち窓口: 52.0 万トークン（100%）' yes
out="$(python3 -B "$YT" retro metrics --day 2026-12-02 --projects "$WORK/q" --until 2026-12-01T23:15:00Z)"
check "--until より後の記録は読まない" "$out" '| s3 | 2 |' yes
out="$(python3 -B "$YT" retro metrics --day 2026-12-02 --projects "$WORK/q" --until 2026-12-01T23:15:00Z --window s4)"
check "時刻の順でない記録も、境界より前の応答は読む" "$out" '| s4 | 1 |' yes
out="$(python3 -B "$YT" retro metrics --day 2026-12-02 --projects "$WORK/q" --until 2026-12-01T23:10:01.000Z)"
check "--until は日時として比べる（小数の秒を含む境界）" "$out" '| s3 | 2 |' yes

# 構造的な窓口判定（Skill(your-turn:board) / Artifact(read_db) は検出、work ワーカーは誤検出しない）と artifact-view-context 除外
mkdir -p "$WORK/struct/win" "$WORK/struct/worker"
{
  human 2026-12-01T23:00:00Z '<artifact-view-context artifact=\"a1\">{}</artifact-view-context>'
  human 2026-12-01T23:01:00Z 'おはよー今日もやろうぜ〜'
  echo '{"type":"assistant","timestamp":"2026-12-01T23:01:01Z","message":{"id":"sw1","content":[{"type":"tool_use","id":"tu1","name":"Skill","input":{"skill":"your-turn:board"}},{"type":"tool_use","id":"tb1","name":"Bash","input":{"command":"yt board pending"}}],"usage":{"input_tokens":10000,"cache_read_input_tokens":90000,"cache_creation_input_tokens":0}}}'
  echo '{"type":"assistant","timestamp":"2026-12-01T23:01:01Z","message":{"id":"sw1","content":[{"type":"tool_use","id":"tb1","name":"Bash","input":{"command":"yt board pending"}}],"usage":{"input_tokens":10000,"cache_read_input_tokens":90000,"cache_creation_input_tokens":0}}}'
  human 2026-12-01T23:05:00Z '<artifact-view-context artifact=\"a1\">{}</artifact-view-context>\n答えた！'
  resp 2026-12-01T23:05:01Z sw2 100000 10000
} >"$WORK/struct/win/b1.jsonl"
{
  human 2026-12-01T23:02:00Z '実装進めて'
  echo '{"type":"assistant","timestamp":"2026-12-01T23:02:01Z","message":{"id":"wk1","content":[{"type":"tool_use","id":"tu2","name":"Skill","input":{"skill":"your-turn:work"}},{"type":"tool_use","id":"tu3","name":"Bash","input":{"command":"yt board writes"}}],"usage":{"input_tokens":10000,"cache_read_input_tokens":200000,"cache_creation_input_tokens":0}}}'
} >"$WORK/struct/worker/w1.jsonl"
sout="$(python3 -B "$YT" retro metrics --day 2026-12-02 --projects "$WORK/struct")"
check "COLLECT フレーズが無くても Skill(your-turn:board) のセッションを窓口として検出する" "$sout" '| b1 | 2 |' yes
check "work スキルや Bash(board writes) だけのワーカーは窓口に誤検出しない" "$sout" '| w1 |' no
check "artifact-view-context 単体を除外し同居の答えた！を返事 1 回として数える" "$sout" '「答えた」1 回あたりの応答数: 1.0（1 回' yes
check "システム注入単体のメッセージを届いたメッセージ件数に含めない" "$sout" '届いたメッセージ 1 件あたりの読み直し: 9.5 万トークン（2 件' yes

# コスト予算超過警告と --strict-cost ゲート（上限 0.5 応答で意図的に超過させる）
cost_out="$(python3 -B "$YT" retro metrics --day 2026-12-02 --projects "$WORK/struct" --max-reply-responses 0.5)"
cost_fail_rc="$(python3 -B "$YT" retro metrics --day 2026-12-02 --projects "$WORK/struct" --max-reply-responses 0.5 --strict-cost >/dev/null 2>&1; echo "rc=$?")"
cost_ok_rc="$(python3 -B "$YT" retro metrics --day 2026-12-02 --projects "$WORK/struct" --max-reply-responses 6.0 --strict-cost >/dev/null 2>&1; echo "rc=$?")"
check "「答えた」応答数が予算上限を超えるとコスト予算警告を出す" "$cost_out" 'コスト予算警告' yes
check "窓口のツール呼び出し（1 メッセージあたり）の行を出す" "$cost_out" '窓口のツール呼び出し（1 メッセージあたり）: Bash 0.50 回（計 1 回）' yes
tiny_out="$(python3 -B "$YT" retro metrics --day 2026-12-02 --projects "$WORK/struct" --max-bash-per-turn 0.499)"
check "極小の予算超過でも丸め矛盾（0.50 > 0.50）を起こさず桁を自動拡張する" "$tiny_out" '0.500 > 上限 0.499' yes
bash_fail_rc="$(python3 -B "$YT" retro metrics --day 2026-12-02 --projects "$WORK/struct" --max-bash-per-turn 0.4 --strict-cost >/dev/null 2>&1; echo "rc=$?")"
check "tool_use.id 重複排除しつつ --max-bash-per-turn 超過時に --strict-cost が rc=1 を返す" "$bash_fail_rc" "rc=1" yes
check "--strict-cost は予算超過で rc=1、予算内で rc=0 を返す" "${cost_fail_rc}|${cost_ok_rc}" "rc=1|rc=0" yes

# Issue#144: 公式起動語（「更新して」「整理して」「ボードを整理して」）と resume 時 tool_use 重複排除
mkdir -p "$WORK/resume_proj"
cat >"$WORK/resume_proj/sess1.jsonl" <<'EOF'
{"type":"user","timestamp":"2026-12-03T01:00:00Z","message":{"content":"更新して"}}
{"type":"assistant","timestamp":"2026-12-03T01:00:05Z","message":{"id":"r_res1","model":"claude-opus","usage":{"input_tokens":1000,"cache_read_input_tokens":20000,"cache_creation_input_tokens":0},"content":[{"type":"tool_use","name":"Bash","input":{"command":"echo 1"}}]}}
EOF
cat >"$WORK/resume_proj/sess2.jsonl" <<'EOF'
{"type":"user","timestamp":"2026-12-03T01:00:00Z","message":{"content":"更新して"}}
{"type":"assistant","timestamp":"2026-12-03T01:00:05Z","message":{"id":"r_res1","model":"claude-opus","usage":{"input_tokens":1000,"cache_read_input_tokens":20000,"cache_creation_input_tokens":0},"content":[{"type":"tool_use","name":"Bash","input":{"command":"echo 1"}}]}}
{"type":"user","timestamp":"2026-12-03T02:00:00Z","message":{"content":"整理して"}}
{"type":"assistant","timestamp":"2026-12-03T02:00:04Z","message":{"id":"r_res2","model":"claude-opus","usage":{"input_tokens":1000,"cache_read_input_tokens":30000,"cache_creation_input_tokens":0},"content":[{"type":"text","text":"checking"}]}}
{"type":"assistant","timestamp":"2026-12-03T02:00:05Z","message":{"id":"r_res2","model":"claude-opus","usage":{"input_tokens":1000,"cache_read_input_tokens":30000,"cache_creation_input_tokens":0},"content":[{"type":"tool_use","name":"Artifact","input":{"action":"read_db","collection":"items"}}]}}
EOF
resume_out="$(python3 -B "$YT" retro metrics --day 2026-12-03 --projects "$WORK/resume_proj")"
check "Issue#144: 「更新して」「整理して」を窓口の集める回として集計する" "$resume_out" '| 集める | 2 |' yes
check "Issue#144: resume コピー重複排除しつつ自セッションの分割行 tool_use を落とさない" "$resume_out" 'Bash 0.50 回（計 1 回）・Artifact 0.50 回（計 1 回）' yes

if [ "${YT_CDPATH_SUBTEST:-0}" != "1" ]; then
  REPO_ROOT="$(cd "$(dirname "$YT")/.." && pwd)"
  cdpath_rc="$(cd "$REPO_ROOT" && CDPATH=. YT_CDPATH_SUBTEST=1 "${TEST_BASH:-bash}" "scripts/yt-retro-metrics.test.sh" >/dev/null 2>&1; echo "rc=$?")"
  check "CDPATH=. が設定された状態での相対パス実行でも通る" "$cdpath_rc" "rc=0" yes
fi

exit "$FAILED"
