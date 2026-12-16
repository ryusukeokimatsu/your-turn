# Contributing to YOUR TURN!!!

不具合の修正、文書の改善、運用で育ったルールを公開の既定に上げる提案のための案内です。

## 1. PR の出し方

1. このリポジトリを fork し、`main` からトピックブランチを切って変更します。
2. 下の「3. 手元での検証」をすべて成功させてから、`.github/pull_request_template.md` に沿って Pull Request を作ります。
3. マージの条件は、GitHub Actions の CI 5 ジョブ（`scripts`・`scripts-macos`・`third-party-notices`・`gitleaks`・`pr-metrics`）の成功とメンテナの承認です。初めて PR を出す人の CI は、メンテナが実行を承認してから回ります。

`pr-metrics` ジョブ（`scripts/check-pr-metrics.py`）は PR 本文の次の欄を確かめます（HTML コメントとコードブロックの中は数えません）。

- **`skills/` の `.md` を変える PR**: エージェントの判断を変えるので、計測欄を「該当しない」にできません。実測値を添えるか、「未計測の提案」と測り方を書きます（下の「未計測の提案を出す場合」）。
- **承認まわりの複雑さの上限を変える PR**: 本文の「上限の変更」の見出しか `上限の変更: ` の行に、塞ぐ穴と増えた文字数（下げるだけならその旨）を書きます。上げてよい条件は「4. 作法一覧」にあります。
- **検査・フックを足す PR**（`scripts/check-*.py`・`hooks/` のテスト以外のファイル・`scripts/yt/*guard*.py` を足すか、`hooks/hooks.json` に command を足す）: `外せるもの: ` の行（か見出し）に外した検査・フックか外せない理由を、`守るシナリオ: ` の行（か見出し）に守るシナリオのテスト名を書きます。

### 版とリリース

タグと Release は手で作りません。版を上げた PR をマージしたら、次の PR をマージする前に `Release` の run（`.github/workflows/release.yml`。注釈付きタグ `vX.Y.Z` と、本文が `CHANGELOG.md` の同じ版の節の Release を作る）が成功したことを確かめます。

- `.claude-plugin/plugin.json`・`.claude-plugin/marketplace.json`・`CHANGELOG.md`（`## [X.Y.Z]` 見出し）の版は一致が検査されます。迷うときは 3 か所とも据え置きで PR を出してください。版はメンテナがリリース時に上げます。
- `CHANGELOG.md` は利用者から見える変更を載せ、開発者向けの決まりの変更は各版の「開発者向け」に分けます。

失敗したときの対処:

- run が失敗した、または待ちの run が次のマージで取り消された: その版上げの push の run を再実行する（GitHub が受け付けるのは 30 日以内）。
- 再実行でもタグを push できない（後続のマージで `.github/workflows/` が変わったときなど）、または検証で失敗した: 直す PR で版をもう一度上げる。
- タグはあるが Release が無い: 手動実行（`workflow_dispatch`）で作り直す。タグを作らず、タグのコミットが `main` の先頭にある間だけ使える。
- タグはルールセットで更新・削除できないため、手で作り損ねたタグをあとから直せない。タグが無いまま版を上げていない push が来ると、別のコミットにタグを付けずに run が失敗する。

## 2. 育ったルールの寄稿形式（公開デフォルトへの卒業）

公開の既定に置くのは、守る 4 つ（ボードの返事を AI が書き換えない／人が決める操作は承認された対象・版だけを 1 回進める／人がその場で根拠・選択肢・投稿文を見て決められる／合意した範囲は AI が進め判断が要るものだけを返す）のための条件だけ。ほかは個人の拡張、または対象リポジトリ側の仕組みに置く。

> 外部 CLI・外部 MCP の個別のスキーマ、環境の分離、ブランチ保護など、外部ツールや対象プロジェクトに固有の安全境界は、本体のパーサで追いかけません。繰り返す確認は `/your-turn:retro` から、使うリポジトリの CI・Rulesets・Environments・lint・`CODEOWNERS` への PR として提案します（判定の範囲は [docs/threat-model.md](docs/threat-model.md)）。

YOUR TURN!!! では、個人の運用で試して効果が出たルールを、公開デフォルトへ昇格できます。PR を出す前に、変更が次のどちらに属するかを切り分けてください。

### 個人設定 / 公開デフォルトの切り分け

| 区分 | 置く場所 | 当たるもの |
|---|---|---|
| **1. 個人固有の設定** | 手元の `~/.config/your-turn/`（`profile.md`・`config.json`）または個人の `CLAUDE.md` | 使う連携ツールと読む範囲、メモ・振り返りの置き場、会話の口調、まだ個人で試している段階の追加停止条件・原則（[docs/configuration.md](docs/configuration.md)） |
| **2. 公開デフォルト（このリポジトリへの PR）** | このリポジトリの `skills/`・`hooks/` | 特定の自社・個人環境に依存せず（GitHub・Linear・Slack 等の公開ツールに対する汎用的な作法を含む）、多くの利用者の判断コストや手戻りを減らせる止まる条件（`stop-rules.md`）、設計・実装の原則（`principles`）、スキルの手順・汎用ガードレール |

### 公開デフォルトへ提案するときに添えるとよい数字

自分の環境で育ったルール（止まる条件・原則・仕組みの変更）をこのリポジトリのデフォルトへ上げる PR には、`/your-turn:retro` やボードの `archive` で測った次の数字の組があると、採否の助けになります。

1. **対象の判断・作業の種類**（例: PR のマージ判断、bot レビュー修正の差し戻し、未合意仕様での停止など）
2. **件数と計測期間**（例: 2 週間・対象 18 件）
3. **採用率と撤回（手戻り）**（AI の推奨をそのまま採用した割合と、採用後に判定ウィンドウ［既定 7 日］内で差し戻し・revert・修正 PR・再指摘になった「逆向きの数字」（`retro` 手順 6）。繰り返す訂正を防ぐ仕組みなら導入前後の訂正件数）

### 未計測の提案を出す場合

実測値が溜まっていない提案も出せます。その場合は数字を推測で書かず、PR 本文で **「未計測の提案」** と明記し、導入後に何をどう数えれば効果を判定できるかを「測り方」の見出しか `測り方: ` の行で書いてください（英語の `Unmeasured proposal`・`How to measure:` も可。`skills/` の手順を変える PR では、`pr-metrics` ジョブがこの 2 つを確かめます）。手順の効果を盲検 A/B で測る仕組みの例は [evals/decide-pair-review/README.md](evals/decide-pair-review/README.md) にあります。

## 3. 手元での検証

前提コマンドは `git`・`jq`・`python3` です。PR を出す前に、リポジトリの最上位で次のコマンドを実行し、終了コード `0` を確かめます（サブシェルで実行するので、今のシェルは閉じません）。CI はこれに加えて、全コミット履歴を `gitleaks` で検査します。

```bash
(
  set -e
  failed=0
  for t in skills/*/scripts/*.test.sh scripts/*.test.sh; do
    echo "=== Running $t ==="
    bash "$t" || failed=1
  done
  [ "$failed" -eq 0 ]
  bash scripts/check-skills.sh
  python3 scripts/check-third-party-notices.py
)
```

- Claude Code CLI があれば、`scripts/plugin.test.sh` が `claude plugin validate --profile directory --strict .` も実行します。
- `skills/board/scripts/board-html.test.sh` の動的な JS のテストは、`node` か macOS 標準の `osascript` があるときだけ実行されます。

## 4. 作法一覧（検査スクリプトが強制する規則）

CI の検査スクリプトが強制している規則です。

- **シェルスクリプト**（`scripts/plugin.test.sh`）: `hooks/`・`scripts/`・`skills/*/scripts/` の `.sh` は、最初の `cd` より前に `unset CDPATH` を置きます。macOS 標準の Bash 3.2 で動くように書きます（`declare -A` や `lastpipe` に頼らない）。
- **`scripts/yt/` の依存**（`scripts/yt-arch.test.sh`）: Python 3.9 の標準ライブラリだけを使います。`cli.py` と `packs/` 以外のモジュールは `yt.packs` を import しません。
- **承認まわりの複雑さの上限**（`scripts/check-approval-complexity.py`）: `scripts/yt/approval.py`・`scripts/yt/stop_gate.py`・`scripts/yt/drafts.py`（承認した文面の読み方）の文字数と、拒否・確認の理由の数を上限以下に保ちます。縮めたら上限も今のサイズまで下げます。上げてよいのは [docs/threat-model.md](docs/threat-model.md) の「防ぐもの」の穴を塞ぐときだけで、PR 本文に「上限の変更」を書きます（`pr-metrics` が検査）。

- **Plugin 構成・マニフェスト**（`scripts/plugin.test.sh`）:
  - `.claude-plugin/plugin.json`（`name: "your-turn"`、`author.name` 非空、`license: "MIT"`）と `.claude-plugin/marketplace.json`（`plugins[0].source: "./"`）の `version`、および `CHANGELOG.md` の `## [X.Y.Z]` 見出しがすべて一致し、その節の本文（`scripts/changelog-section.py` が抜き出す、GitHub Release の本文）が空でないこと。`CHANGELOG.md` にコードフェンス（` ``` ` や `~~~` を含む行）を書かないこと（フェンスの中の見出しの例を本物の版の節と取り違えないよう、抜き出しはフェンスのある CHANGELOG を受け付けません）。HTML コメント（`<!-- -->`）は表示されないので、抜き出しはインラインコードの外のコメントを除いてから節を判定します（コメントだけの節は空とみなし、閉じていない `<!--` は失敗）。版の節は行頭の `## [X.Y.Z]` で書き、Setext 見出し・リストの中で字下げした見出し・コメント以外の HTML ブロックは使わないでください（抜き出しが扱わない形です）。
  - `hooks/hooks.json` の `SessionStart` matcher が `startup|resume|clear|compact` であり、参照するスクリプトがすべて実在し、`assets/icon.png` が 512〜2048px の正方形 PNG であること。
  - `images/` および `assets/` の全ファイルが現行文書・マニフェスト・スキル（GitHub リポジトリ設定のソーシャルプレビュー原版である `images/ogp.png`、および [Zenn 記事](https://zenn.dev/ryskokmt/articles/db91969413acf9) から raw URL で外部参照されている `images/decision-queue.png`・`images/acceptance-rate.png`・`images/morning.png` を含む）のいずれかから参照されており、未参照の孤児アセットが存在しないこと。
- **必須ファイルとディレクトリ構造**（`scripts/check-skills.sh`）:
  - `skills/board/references/stop-rules.md`、`skills/setup/SKILL.md`、`skills/help/SKILL.md` の 3 ファイルが存在すること。
  - `skills/` 直下のサブフォルダにはすべて `SKILL.md` が存在すること（補助ファイルは各スキル内のサブフォルダに置く）。
- **スキルのフロントマター**（各 `skills/<name>/SKILL.md`）:
  - 1 行目が `---` で始まる YAML フロントマターを持つこと。
  - `name:` がフォルダ名 `<name>` と一致すること。
  - `description:` と同じ行に空でない説明を書き（1 行で記述する慣習）、**1,536 文字以内**であること。
  - `license: MIT` があること。
- **スキルの見出しと構成**:
  - `SKILL.md` の最初の `# ` 見出しが `# <name>（何をするか）`（全角括弧で終わり、後ろに文字を続けない）の形であること。
  - `board`・`work`・`retro`・`review`・`setup`・`help` のスキルには `## 手順` 見出しがあること。
- **相対リンクと旧形式参照の禁止**:
  - スキル配下の `.md` ファイル内の相対リンク（コードブロック内を含む。例示は `path` / `./path` / `/path` と書く）がすべて実在し、`../<ファイル>` 等でそのスキルフォルダ（`skills/<name>/`）の外へ出ていないこと（別スキルを指すときはスキル名を文章で書く）。
  - `setup` スキル（移行案内）を除き、旧形式の `CLAUDE.md` の「止まる所」参照を書かないこと（止まる条件の正典は `skills/board/references/stop-rules.md`）。
- **第三者素材の取り込みとライセンス**（`scripts/check-third-party-notices.py`）:
  - 外部から素材を取り込む場合、許可されるライセンスは **`MIT`・`Apache-2.0`・`BSD-2-Clause`・`BSD-3-Clause`・`ISC`** の 5 種のみです。
  - `THIRD_PARTY_NOTICES.md` に `## <名前> (<出どころ>)` 節（`<名前>` は空白を含まない 1 語）を作り、`- **License:**`、実在するライセンス全文ファイルへのリンク、および `- **Applicable files:**` の下に**先頭インデント付きの箇条書き**（`  - \`path/to/file\``）で対象ファイルを 1 行に 1 つずつ列挙します。
  - 対象ファイル側にも行頭が `出典:` または `Source:` で始まる行を置き、その行に `<名前>` とライセンス名を含めます。逆に、第三者素材でない通常のスキルファイルで行頭に `出典:` / `Source:` を書くと未登録素材として検査で失敗するため注意してください。

## 5. ライセンス

このリポジトリへの寄稿（Pull Request）は、[MIT License](LICENSE) のもとで提供・収録されるものとします（inbound = outbound）。
