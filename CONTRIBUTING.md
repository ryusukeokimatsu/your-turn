# Contributing to YOUR TURN!!!

不具合の修正、文書の改善、運用で育ったルールを公開の既定に上げる提案のための案内です。

## 1. PR の出し方

1. このリポジトリを fork し、`main` からトピックブランチを切って変更します。
2. 「3. 手元での検証」をすべて成功させてから、`.github/pull_request_template.md` に沿って Pull Request を作ります。
3. マージの条件は、GitHub Actions の CI 2 ジョブ（`test`・`gitleaks`）の成功とメンテナの承認です。

### 版とリリース

タグと Release は手で作りません。版を上げた PR を `main` にマージすると `.github/workflows/release.yml` が注釈付きタグ `vX.Y.Z` と GitHub Release（本文は `CHANGELOG.md` の該当節）を作ります。

- `.claude-plugin/plugin.json`・`.claude-plugin/marketplace.json`・`CHANGELOG.md`（`## [X.Y.Z]` 見出し）の版は一致が検査されます。迷うときは 3 か所とも据え置きで PR を出してください。版はメンテナがリリース時に上げます。
- `CHANGELOG.md` は利用者から見える変更を載せ、開発者向けの変更は各版の「開発者向け」に分けます。
- タグはルールセットで更新・削除できません。`Release` ワークフローが失敗した場合は該当 push の run を再実行し、ワークフロー自体の不備で失敗した場合は修正 PR で版をもう 1 段上げます。

## 2. 育ったルールの寄稿形式（公開デフォルトへの卒業）

公開の既定に置くのは、守る 4 つ（ボードの返事と判断履歴を AI が書き換えない／人がその場で根拠・選択肢・下書きを見て決められる／合意した範囲は AI が進め判断が要るものだけを返す／蓄積した判断と失敗からガードレールを育て不要なものを棚卸しできる）のための条件だけです。外部ツールや対象プロジェクト固有の実行ゲート・安全境界は、対象リポジトリの CI・Rulesets・Environments・lint・`CODEOWNERS` や Claude Code の `permissions` / `autoMode` に置きます（境界は [docs/threat-model.md](docs/threat-model.md)）。

### 個人設定 / 公開デフォルトの切り分け

| 区分 | 置く場所 | 当たるもの |
|---|---|---|
| **1. 個人固有の設定** | `~/.config/your-turn/`（`profile.md`・`config.json`）または個人の `CLAUDE.md` | 連携ツールと読む範囲、メモ・振り返りの置き場、会話の口調、個人で試している追加停止条件・原則（[docs/configuration.md](docs/configuration.md)） |
| **2. 公開デフォルト（このリポジトリへの PR）** | このリポジトリの `skills/`・`hooks/` | 特定の自社・個人環境に依存せず、多くの利用者の判断コストや手戻りを減らせる止まる条件（`stop-rules.md`）、原則（`principles`）、スキル手順・汎用ガードレール |

### 公開デフォルトへ提案するときに添える数字

自分の環境で育ったルールをデフォルトへ上げる PR には、`/your-turn:retro` やボードの `archive` で測った **1. 対象の判断・作業の種類、2. 件数と計測期間、3. 採用率と撤回（手戻り）** を添えてください。実測前の提案は数字を推測で書かず、PR 本文に **「未計測の提案」** と明記し、`測り方: `（英語は `Unmeasured proposal` / `How to measure:`）で導入後の計測方法を書きます（計測コマンドは [docs/output-usage.md](docs/output-usage.md)）。

## 3. 手元での検証

前提コマンドは `git`・`jq`・`python3` です。PR を出す前に最上位で次を実行し、終了コード `0` を確かめます（Claude Code CLI があれば `claude plugin validate`、JavaScript 実行環境があれば `board.html` の動的テストも自動で回ります）。

```bash
bash scripts/test.sh
```

## 4. 検査スクリプトが強制する主な規則

- **シェルスクリプトと Python 依存**（`scripts/plugin.test.sh`・`scripts/yt-arch.test.sh`）: `.sh` は最初の `cd` より前に `unset CDPATH` を置く。`scripts/yt/` は Python 3.9 標準ライブラリのみを使い、`cli.py` と `packs/` 以外から `yt.packs` を import しない。
- **マニフェスト・CHANGELOG・アセット**（`scripts/plugin.test.sh`）: `plugin.json`・`marketplace.json`・`CHANGELOG.md` の版を一致させ、`CHANGELOG.md` にはコードフェンス（` ``` ` や `~~~`）を書かない。`assets/icon.png` は 512〜2048px の正方形 PNG とし、`images/`・`assets/` の全ファイル（GitHub ソーシャルプレビュー原版の `images/ogp.png`、および [Zenn 記事](https://zenn.dev/ryskokmt/articles/db91969413acf9) から raw URL で参照されている `images/decision-queue.png`・`images/acceptance-rate.png`・`images/morning.png` を含む）が現行文書・マニフェスト・スキルのいずれかから参照されていること。
- **スキルの構成とリンク**（`scripts/check-skills.sh`）: 各 `skills/<name>/SKILL.md` は YAML フロントマター（`name`・1 行 1,536 文字以内の `description`・`license: MIT`）と `# <name>（何をするか）` 見出しを持ち、コア・導入スキルには `## 手順` を置く。スキル内の相対リンクはすべて実在し、自分のスキルフォルダの外へ出ないこと。
- **第三者素材とライセンス**（`scripts/check-third-party-notices.py`）: 取り込み可能なライセンスは `MIT`・`Apache-2.0`・`BSD-2-Clause`・`BSD-3-Clause`・`ISC` の 5 種のみ。`THIRD_PARTY_NOTICES.md` への登録と対象ファイル側の `出典:` / `Source:` 行を揃える（通常ファイルで行頭に `出典:` / `Source:` を書くと未登録素材として失敗する）。

## 5. ライセンス

このリポジトリへの寄稿（Pull Request）は、[MIT License](LICENSE) のもとで提供・収録されるものとします（inbound = outbound）。
