# Contributing to YOUR TURN!!!

不具合修正、文書改善、実運用で検証したルールを公開デフォルトへ提案するための手順です。

## 1. PR の出し方

1. リポジトリを fork し、`main` からトピックブランチを切って変更します。
2. 「3. 手元での検証」を通過させてから、`.github/pull_request_template.md` に沿って Pull Request を作成します。
3. マージ条件は GitHub Actions の CI ジョブ（`test`・`gitleaks`）の成功とメンテナの承認です。

### 版とリリース

タグと GitHub Release は手動で作成しません。版を上げた PR が `main` にマージされると `.github/workflows/release.yml` が注釈付きタグ `vX.Y.Z` と GitHub Release（本文は `CHANGELOG.md` の該当節）を作成します。

- `.claude-plugin/plugin.json`・`.claude-plugin/marketplace.json`・`CHANGELOG.md`（`## [X.Y.Z]` 見出し）・`skills/board/assets/board.html`（ヘッダーの `YOUR TURN!!! vX.Y.Z`）の版は一致が検査されます。版を上げない PR は 4 か所とも据え置きで出します。
- `CHANGELOG.md` は利用者から見える挙動の変更を記載し、開発者向けの変更は各版の「開発者向け」に分けます。
- タグはルールセットで更新・削除できません。`Release` ワークフローが失敗した場合は該当 push の run を再実行し、ワークフローや検証の不備で失敗した場合は修正 PR で版を 1 段上げます。

## 2. ルール提案の切り分け

個人・組織固有の設定と公開デフォルトの置き場を分けます。実行権限の境界は [docs/threat-model.md](docs/threat-model.md) を参照してください。

| 区分 | 置く場所 | 対象 |
|---|---|---|
| **個人・組織固有の設定** | `~/.your-turn/config/`（`profile.md`・`config.json`）、個人の `CLAUDE.md`、対象リポジトリの CI・Rulesets・lint・`CODEOWNERS` | 連携ツールと収集範囲、置き場、プロジェクト固有の検査・停止条件（[docs/configuration.md](docs/configuration.md)） |
| **公開デフォルト（このリポジトリへの PR）** | `skills/`・`hooks/` | 特定の環境に依存せず判断コストや手戻りを減らせる止まる条件（`stop-rules.md`）、スキル手順、ボードを保護するフック |

## 3. 手元での検証

前提コマンドは `git`・`jq`・`python3` です。PR 作成前にリポジトリ直下で次を実行し、終了コード `0` を確認します（Claude Code CLI があれば `claude plugin validate`、JavaScript 実行環境があれば `board.html` の動的テストも実行されます）。

```bash
bash tests/test.sh
```

## 4. 検査スクリプトが強制する主な規則

- **シェルスクリプトと Python 依存**（`tests/plugin.test.sh`・`tests/yt-arch.test.sh`）: `.sh` は最初の `cd` より前に `unset CDPATH` を置く。`scripts/yt/` は Python 3.9 標準ライブラリのみを使い、`cli.py` と `packs/` 以外から `yt.packs` を import しない。
- **マニフェスト・CHANGELOG・アセット**（`tests/plugin.test.sh`）: `plugin.json`・`marketplace.json`・`CHANGELOG.md`・`skills/board/assets/board.html` の版を一致させ、`CHANGELOG.md` にはコードフェンス（` ``` ` や `~~~`）を書かない。`assets/icon.png` は 512〜2048px の正方形 PNG とし、`images/`・`assets/` の全ファイルが文書・マニフェスト・スキルのいずれかから参照されていること（`images/ogp.png`・`images/decision-queue.png`・`images/acceptance-rate.png`・`images/morning.png` は外部から参照されるため残す）。
- **スキルの構成とリンク**（`tools/check-skills.sh`）: 各 `skills/<name>/SKILL.md` は YAML フロントマター（`name`・1,024 文字以内の `description`・`license: MIT`）と `# <name>（何をするか）` 見出しを持ち、`board`・`retro`・`setup` には `## 手順` を置く。スキル内の相対リンクはすべて実在し、自分のスキルフォルダの外へ出ないこと。
- **第三者素材とライセンス**（`tools/check-third-party-notices.py`）: 取り込み可能なライセンスは `MIT`・`Apache-2.0`・`BSD-2-Clause`・`BSD-3-Clause`・`ISC` のみ。`THIRD_PARTY_NOTICES.md` に著作権表示とライセンスの全文を載せ、登録と対象ファイル側の `出典:` / `Source:` 行を一致させる（`skills/` 配下の未登録ファイルで行頭に `出典:` / `Source:` を書くと検査が失敗する）。
- **文書のサイズ**（`tests/plugin.test.sh`）: `README.md`・`README.en.md` は各 3,700 bytes、`docs/*.md` は合計 29,000 bytes、`skills/*/SKILL.md` は合計 35,000 bytes に収める。書き足すときは、ほかを削るか、上限を上げて PR に理由を書く。

## 5. ライセンス

Pull Request による寄稿は [MIT License](LICENSE) のもとで提供・収録されます（inbound = outbound）。
