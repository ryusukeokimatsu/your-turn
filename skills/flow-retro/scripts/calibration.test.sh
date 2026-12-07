#!/bin/bash
#
# W1: calibration.py（スナップショット束の出力・空環境への復元・較正ダイジェスト更新と読み戻し）のテスト。
#   bash skills/flow-retro/scripts/calibration.test.sh
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/calibration.py"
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

# 1. 個人設定＋個人スキル＋チーム .your-turn/ を持つ環境から snapshot を作る（".." スキル名や .jsonl は除外）
mkdir -p "$WORK/claude-home/skills/my-style" "$WORK/claude-home/projects/p1" "$WORK/src-cfg" "$WORK/repo/.git" "$WORK/repo/.your-turn/principles"
printf '{"secret":"raw-transcript"}\n' >"$WORK/claude-home/projects/p1/s.jsonl"
chmod 700 "$WORK/src-cfg"
cat >"$WORK/src-cfg/config.json" <<'EOF'
{
  "boardUrl": "https://claude.ai/code/artifact/11111111-2222-3333-4444-555555555555",
  "requiredSkills": {
    "writing": ["your-turn:writing", "my-style", "evil:..", "."]
  }
}
EOF
cat >"$WORK/src-cfg/profile.md" <<'EOF'
# YOUR TURN!!! 運用プロフィール
<!-- your-turn-defaults: 2 -->
- 課題の置き場: Linear
- 委任の強さ: 慎重
EOF
chmod 600 "$WORK/src-cfg/profile.md"
printf '# custom style\n' >"$WORK/claude-home/skills/my-style/SKILL.md"
printf '# team stop\n' >"$WORK/repo/.your-turn/stop-rules.md"
printf '# team prin\n' >"$WORK/repo/.your-turn/principles/auth.md"

python3 "$SCRIPT" snapshot --out "$WORK/bundle" --config-dir "$WORK/src-cfg" --project "$WORK/repo" --skills-dir "$WORK/claude-home/skills" --now "2026-12-06T00:00:00Z" >/dev/null
check "snapshot が manifest.json・個人設定・個人スキル差分・チーム初期値を束として保存し .. トラバーサルや .jsonl 生履歴を含まない" \
  "$(jq -r '"\(.containsRawReplies)-\(.files | length)"' "$WORK/bundle/manifest.json")-$([ -f "$WORK/bundle/personal-skills/my-style/SKILL.md" ] && echo yes || echo no)-$([ -f "$WORK/bundle/team-defaults/stop-rules.md" ] && echo yes || echo no)-$(grep -rn 'raw-transcript' "$WORK/bundle" | wc -l | tr -d ' ')" "false-5-yes-yes-0"

# 2. docs/uninstall.md 記載どおり（--bundle 単体・既定 HOME 宛て）で空環境へ復元でき、2 回目が変更 0（冪等）であること
mkdir -p "$WORK/fake-home" "$WORK/dst-repo"
HOME="$WORK/fake-home" python3 "$SCRIPT" restore --bundle "$WORK/bundle" --project "$WORK/dst-repo" >"$WORK/r1.txt"
HOME="$WORK/fake-home" python3 "$SCRIPT" restore --bundle "$WORK/bundle" --project "$WORK/dst-repo" >"$WORK/r2.txt"
perm_restored="$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$WORK/fake-home/.config/your-turn/profile.md")"
check "docs/uninstall.md 記載引数（--bundle のみ＋任意 --project）で空環境へ個人設定・個人スキル・チーム初期値と権限（0600）を復元でき 2 回目は冪等" \
  "$(grep -c '更新 5 ファイル' "$WORK/r1.txt")-$(grep -c '更新 0 ファイル' "$WORK/r2.txt")-${perm_restored}-$([ -f "$WORK/fake-home/.claude/skills/my-style/SKILL.md" ] && echo yes || echo no)-$([ -f "$WORK/dst-repo/.your-turn/stop-rules.md" ] && echo yes || echo no)" "1-1-0o600-yes-yes"

# 破損した bundle は SHA-256 不一致で restore が拒否し、ルート自体は dotfiles symlink でも通しつつ配下の外部 symlink は事前検証で拒否すること
cp -R "$WORK/bundle" "$WORK/corrupted"
printf 'corrupt\n' >>"$WORK/corrupted/config/profile.md"
python3 "$SCRIPT" restore --bundle "$WORK/corrupted" --config-dir "$WORK/bad-dst" >/dev/null 2>&1
rc_corrupt=$?

mkdir -p "$WORK/dotfiles-cfg" "$WORK/dotfiles-skills"
ln -s "$WORK/dotfiles-cfg" "$WORK/symroot-cfg"
python3 "$SCRIPT" restore --bundle "$WORK/bundle" --config-dir "$WORK/symroot-cfg" --personal-skills-dir "$WORK/dotfiles-skills" >/dev/null 2>&1
rc_symroot=$?

mkdir -p "$WORK/partial-cfg" "$WORK/partial-skills" "$WORK/outside"
ln -s "$WORK/outside" "$WORK/partial-skills/my-style"
python3 "$SCRIPT" restore --bundle "$WORK/bundle" --config-dir "$WORK/partial-cfg" --personal-skills-dir "$WORK/partial-skills" >/dev/null 2>&1
rc_child_sym=$?
partial_written="$([ -e "$WORK/partial-cfg/profile.md" ] && echo leaked || echo clean)"
check "破損束の拒否・dotfiles ルート symlink の許容・配下 symlink の事前一括拒否（途中書き込みゼロ）がすべて成立する" \
  "${rc_corrupt}-${rc_symroot}-${rc_child_sym}-${partial_written}-$([ -f "$WORK/dotfiles-cfg/profile.md" ] && echo yes || echo no)" "2-0-2-clean-yes"

# 3. 較正ダイジェストの記録・同期間冪等更新・生テキスト除外・未検証（unknown）の保持・過去推移読み戻し
cat >"$WORK/stats1.json" <<'EOF'
{
  "windowDays": 7,
  "overall": {"totalReplies": 12, "withRecommendation": 10, "adopted": 8, "maturedAdopted": 8, "reversed": 1, "reversalVerified": true},
  "byCategory": {
    "merge": {"totalReplies": 6, "withRecommendation": 6, "adopted": 5, "maturedAdopted": 5, "reversed": 0, "reversalVerified": true},
    "post": {"totalReplies": 6, "withRecommendation": 4, "adopted": 3, "maturedAdopted": 3, "reversed": null, "reversalVerified": false}
  },
  "byProofStep": {
    "step-4": {"totalReplies": 5, "withRecommendation": 5, "adopted": 5, "maturedAdopted": 5, "reversed": 0, "reversalVerified": true}
  },
  "secretRawTextShouldBeDropped": "DO_NOT_LEAK_RAW_MESSAGE"
}
EOF
python3 "$SCRIPT" digest --record --out "$WORK/digest.json" --markdown "$WORK/digest.md" --period "2026-11-15..2026-11-29" --stats "$WORK/stats1.json" --pruned "不要ナッジA" >/dev/null
python3 "$SCRIPT" digest --record --out "$WORK/digest.json" --markdown "$WORK/digest.md" --period "2026-11-15..2026-11-29" --stats "$WORK/stats1.json" --pruned "不要ナッジA" >/dev/null
read_back="$(python3 "$SCRIPT" digest --read "$WORK/digest.json")"
check "ダイジェストは生履歴を含めず採用率・撤回率・未検証 unknown・証明の階段別を同期間重複なしで記録・読み戻せる" \
  "$(jq -r '"\(.containsRawReplies)-\(.periods | length)-\(.periods[0].overall.adoptionRate)-\(.periods[0].overall.reversalRate)-\(.periods[0].byCategory.post.reversalVerified)"' "$WORK/digest.json")-$(grep -c 'DO_NOT_LEAK_RAW_MESSAGE' "$WORK/digest.json")-$(grep -c '80.0%' <<<"$read_back")-$(grep -c 'unknown' <<<"$read_back")" "false-1-0.8-0.125-false-0-1-1"

jq '. + {"reversalCauses": {"judgment": 1, "information": 0, "circumstance": 2, "unclassified": 1, "extra": 9}}' "$WORK/stats1.json" >"$WORK/stats2.json"
python3 "$SCRIPT" digest --record --out "$WORK/digest.json" --period "2026-11-30..2026-12-13" --stats "$WORK/stats2.json" >/dev/null
check "撤回の原因の件数を期間ごとに 4 つのキーだけで引き継ぎ、原因の無い期間には記録しない" \
  "$(jq -r '"\(.periods[1].reversalCauses | to_entries | map("\(.key)=\(.value)") | join(","))-\(.periods[0] | has("reversalCauses"))"' "$WORK/digest.json")" \
  "judgment=1,information=0,circumstance=2,unclassified=1-false"

exit "$FAILED"
