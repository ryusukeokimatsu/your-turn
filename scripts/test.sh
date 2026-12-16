#!/bin/bash
# your-turn の全テスト・スキル検査・ライセンス検査を並列で回す。手元・git hook・CI で共通に使う。
# 通った項目は ok 1 行、落ちた項目だけ FAIL と詳細を出し、1 つでも落ちたら 1 で終わる。
set -u
unset CDPATH

cd "$(dirname "$0")/.." || exit 1
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do unset "$v"; done
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=commit.gpgsign GIT_CONFIG_VALUE_0=false

out="$(mktemp -d)" || exit 1
trap 'rm -rf "$out"' EXIT
export STOP_LOG_FILE="$out/stop-log.jsonl"

tests=(skills/*/scripts/*.test.sh scripts/*.test.sh scripts/check-skills.sh)
for i in "${!tests[@]}"; do
  ( bash "${tests[$i]}" >"$out/$i.log" 2>&1; echo $? >"$out/$i.rc" ) &
done
notice_idx="${#tests[@]}"
( python3 scripts/check-third-party-notices.py >"$out/$notice_idx.log" 2>&1; echo $? >"$out/$notice_idx.rc" ) &
tests+=("scripts/check-third-party-notices.py")
wait

failed=0
for i in "${!tests[@]}"; do
  if [ "$(cat "$out/$i.rc")" = 0 ]; then
    echo "ok   ${tests[$i]}"
  else
    echo "FAIL ${tests[$i]}"
    grep -v '^ok ' "$out/$i.log" | sed 's/^/  /'
    failed=1
  fi
done
exit "$failed"
