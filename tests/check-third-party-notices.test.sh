#!/bin/bash
#
# check-third-party-notices.py のテスト。仮のリポジトリを作り、出典・著作権表示・許諾文の全文の抜けで止まるかを確かめる。
#   bash tests/check-third-party-notices.test.sh
set -u
unset CDPATH

DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/.." && pwd)"
SCRIPT="$REPO/tools/check-third-party-notices.py"
FAILED=0
ok() { echo "ok   $1"; }
ng() { echo "FAIL $1"; echo "$2" | sed 's/^/  got: /'; FAILED=1; }
# $1: 名前, $2: 期待する終了コード, $3: 出力に含むべき文字列（空なら見ない）, $4: 確かめるリポジトリ
expect() {
  local out rc
  out="$(python3 "$SCRIPT" "$4" 2>&1)"; rc=$?
  if [ "$rc" != "$2" ]; then ng "$1（終了コード $rc、期待 $2）" "$out"; return; fi
  if [ -n "$3" ] && ! grep -qF -- "$3" <<<"$out"; then ng "$1（出力に「$3」が無い）" "$out"; return; fi
  ok "$1"
}

raw_work="$(mktemp -d)" || exit 1
[ -n "$raw_work" ] && [ -d "$raw_work" ] || exit 1
WORK="$(cd "$raw_work" && pwd -P)" || exit 1
trap 'rm -rf "$WORK"' EXIT
# 通る形のリポジトリを $1 に作る
fixture() {
  local r="$1"
  mkdir -p "$r/skills/a/references"
  {
    cat <<'EOF'
# Third-Party Notices

## foo (example/foo)

- **Copyright:** Copyright (c) 2026 Someone
- **License:** MIT License
- **Applicable files:**
  - `skills/a/references/one.md`
  - `skills/a/references/two.md`

Full license text:

```text
MIT License

Copyright (c) 2026 Someone

EOF
    # 許諾文と免責文は、このリポジトリの LICENSE（MIT）の本文を使う
    sed -n '/^Permission is hereby granted/,$p' "$REPO/LICENSE"
    echo '```'
  } >"$r/THIRD_PARTY_NOTICES.md"
  printf '# one\n\n出典: foo（example/foo、MIT ライセンス）の `x.md` を訳した。\n' >"$r/skills/a/references/one.md"
  printf '# two\n\nSource: adapted from foo (example/foo, MIT License).\n' >"$r/skills/a/references/two.md"
  printf '# mine\n\n自作の文書。\n' >"$r/skills/a/references/mine.md"
}

r="$WORK/ok"; fixture "$r"
expect "出典とライセンスがそろっていれば通る" 0 "" "$r"

r="$WORK/no-source"; fixture "$r"
printf '# two\n\n出典の行が無い。\n' >"$r/skills/a/references/two.md"
expect "載せたファイルに出典の行が無ければ止める" 1 "skills/a/references/two.md" "$r"

r="$WORK/no-license"; fixture "$r"
printf '# one\n\n出典: foo（example/foo）の `x.md` を訳した。\n' >"$r/skills/a/references/one.md"
expect "出典の行にライセンスが無ければ止める" 1 "skills/a/references/one.md" "$r"

r="$WORK/missing-file"; fixture "$r"
rm "$r/skills/a/references/one.md"
expect "載せたファイルが無ければ止める" 1 "skills/a/references/one.md" "$r"

r="$WORK/unlisted"; fixture "$r"
printf '# three\n\n出典: bar（example/bar、MIT ライセンス）を訳した。\n' >"$r/skills/a/references/three.md"
expect "出典を書いたのに NOTICES に載っていないファイルを止める" 1 "skills/a/references/three.md" "$r"

r="$WORK/no-license-text"; fixture "$r"
sed -i.bak '/^Full license text:$/,$d' "$r/THIRD_PARTY_NOTICES.md"
expect "許諾文の全文が NOTICES に無ければ止める" 1 "許諾文の全文" "$r"

r="$WORK/partial-license-text"; fixture "$r"
sed -i.bak '/WITHOUT WARRANTY OF ANY KIND/d' "$r/THIRD_PARTY_NOTICES.md"
expect "許諾文の一部（免責文の行）が欠けていれば止める" 1 "許諾文の全文" "$r"

r="$WORK/no-copyright-in-text"; fixture "$r"
sed -i.bak 's/^Copyright (c) 2026 Someone$/Copyright (c) 2026 Other/' "$r/THIRD_PARTY_NOTICES.md"
expect "許諾文と並べた著作権表示が Copyright の欄と違えば止める" 1 "著作権表示" "$r"

r="$WORK/unregistered-license"; fixture "$r"
sed -i.bak 's/^- \*\*License:\*\* MIT License$/- **License:** ISC/' "$r/THIRD_PARTY_NOTICES.md"
expect "全文を登録していないライセンスは確かめられないと止める" 1 "LICENSE_TEXTS" "$r"

r="$WORK/copyleft"; fixture "$r"
sed -i.bak 's/MIT License$/GPL-3.0/' "$r/THIRD_PARTY_NOTICES.md"
expect "許諾の緩いライセンスでなければ止める" 1 "GPL-3.0" "$r"

r="$WORK/dir"; fixture "$r"
sed -i.bak 's#`skills/a/references/two.md`#`skills/a/references/`#' "$r/THIRD_PARTY_NOTICES.md"
expect "ディレクトリでなくファイルを 1 つずつ載せさせる" 1 "skills/a/references/" "$r"

r="$WORK/no-files"; fixture "$r"
sed -i.bak '/^  - `/d' "$r/THIRD_PARTY_NOTICES.md"
expect "対象のファイルが無い節を止める" 1 "foo" "$r"

expect "このリポジトリは通る" 0 "" "$REPO"

exit "$FAILED"
