# Contributing to YOUR TURN!!!

不具合の修正・ドキュメントの改善に加えて、**日常の運用で育ったルール（止まる条件・原則・仕組み）の提案**を歓迎します。

## 1. PR の出し方

1. このリポジトリを fork し、`main` からトピックブランチを切って変更を加えます。
2. 下の「3. 手元での検証」をすべて通してから、`.github/pull_request_template.md` に沿って Pull Request を作成します。
3. マージ条件は、GitHub Actions の CI 4 ジョブ（`scripts`・`scripts-macos`・`third-party-notices`・`gitleaks`）すべての成功とメンテナのレビュー承認です。
   - **初回コントリビュータの CI 実行**: GitHub Actions の保護設定（`first_time_contributors`）により、このリポジトリへ初めて PR を出した場合はメンテナが実行を承認してから CI が回ります（手元で下の検証コマンドを通しておけば同じスクリプト検査を事前に確認できます）。
   - **バージョンの扱い**: `.claude-plugin/plugin.json`・`.claude-plugin/marketplace.json`・`CHANGELOG.md`（`## [X.Y.Z]` 見出し）の 3 か所はバージョン一致が検査されます（1 か所だけ変えると CI で落ちます）。リリース時にメンテナ側でまとめて上げられるため、迷う場合は **3 か所とも据え置きのまま** PR を出してください。

## 2. 育ったルールの寄稿形式（デフォルトへの卒業と個人設定の線引き）

YOUR TURN!!! では、個人の運用で試して効いたルールをデフォルトへ還元できます。PR を出す前に、その変更が「全体のデフォルト」と「個人の設定（`profile.md` / `config.json`）」のどちらに属するかを切り分けてください。

### デフォルトに上げるもの / `profile` 側に留めるもの

| 区分 | 置く場所 | 当たるもの |
|---|---|---|
| **デフォルト（このリポジトリへの PR）** | `skills/`・`hooks/` | 特定の自社・個人環境に依存せず（GitHub・Linear・Slack 等の公開ツールに対する汎用的な作法を含む）、多くの利用者の判断コストや手戻りを減らせる止まる条件（`stop-rules.md`）、設計・実装の原則（`principles`）、スキルの手順・汎用ガードレール |
| **個人・チーム固有の設定（PR にしない）** | `~/.config/your-turn/`（`profile.md`・`config.json`）または自前の `CLAUDE.md` | 使う連携ツールと読む範囲、メモ・振り返りの置き場、会話の口調の好み、自社固有のリリース・承認手順、特定リポジトリ・言語専用の CLI 許可 JSON（重ね方は [INSTALL.md のカスタマイズ節](INSTALL.md#カスタマイズ拡張差し替え) を参照） |

### デフォルトへ提案するときに添える数字

自分の環境で育ったルール（止まる条件・原則・仕組みの変更）をデフォルトへ上げる PR には、`/your-turn:flow-retro` やボードの `archive` で測った次の数字の組を PR 本文に添えてください。

1. **対象の判断・作業の種類**（例: PR のマージ判断、bot レビュー修正の差し戻し、未合意仕様での停止など）
2. **件数と計測期間**（例: 2 週間・対象 18 件）
3. **採用率と撤回（手戻り）**（AI の推奨をそのまま採用した割合と、採用後に差し戻し・revert・修正 PR・再指摘になった「逆向きの数字」（`flow-retro` 手順 7）。繰り返す訂正を防ぐ仕組みなら導入前後の訂正件数）

### 未計測の提案を出す場合

まだ実測値が溜まっていない段階の提案も出せます。その場合は数字を推測で書かず、PR 本文で **「未計測の提案」** と明記したうえで、導入後に何をどう数えれば効果を判定できるか（効果が出なかった場合に外す条件）を添えてください。

## 3. 手元での検証

前提コマンドは `jq`・`perl`・`shasum`・`python3` です。PR を出す前に、リポジトリの最上位で次のコマンド（サブシェル実行のため現在のシェルは閉じません）を実行し、終了コード `0` で通ることを確かめてください（CI ではこれに加えて全コミット履歴に対する `gitleaks` スキャンが走ります）。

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

- 手元に Claude Code CLI が入っている環境では、`scripts/plugin.test.sh` の中で `claude plugin validate --profile directory --strict .` も自動実行されます。
- `skills/flow-board/scripts/board-html.test.sh` の動的 JS テストは、`node` または macOS 標準の `osascript` がある環境（および CI）で実行されます（どちらも無い最小環境では静的整合検査のみ実行されます）。
- フックとシェルスクリプト（`.sh`）は macOS 標準の Bash 3.2 でも動くように書きます（`declare -A` や `lastpipe` 等に依存しない）。

## 4. 作法一覧（検査スクリプトが強制する規則）

CI で初めて落ちることがないよう、`scripts/check-skills.sh`・`scripts/plugin.test.sh`・`scripts/check-third-party-notices.py` が検査している規則を一覧します。

- **Plugin 構成・マニフェスト**（`scripts/plugin.test.sh`）:
  - `.claude-plugin/plugin.json`（`name: "your-turn"`、`author.name` 非空、`license: "MIT"`）と `.claude-plugin/marketplace.json`（`plugins[0].source: "./"`）の `version`、および `CHANGELOG.md` の `## [X.Y.Z]` 見出しがすべて一致していること。
  - `hooks/hooks.json` の `SessionStart` matcher が `startup|resume|clear|compact` であり、参照するスクリプトがすべて実在し、`assets/icon.png` が 512〜2048px の正方形 PNG であること。
- **必須ファイルとディレクトリ構造**（`scripts/check-skills.sh`）:
  - `skills/flow-board/references/stop-rules.md`、`skills/setup/SKILL.md`、`skills/help/SKILL.md` の 3 ファイルが存在すること。
  - `skills/` 直下のサブフォルダにはすべて `SKILL.md` が存在すること（補助ファイルは各スキル内のサブフォルダに置く）。
- **スキルのフロントマター**（各 `skills/<name>/SKILL.md`）:
  - 1 行目が `---` で始まる YAML フロントマターを持つこと。
  - `name:` がフォルダ名 `<name>` と一致すること。
  - `description:` と同じ行に空でない説明を書き（1 行で記述する慣習）、**1,536 文字以内**であること。
  - `license: MIT` があること。
- **スキルの見出しと構成**:
  - `SKILL.md` の最初の `# ` 見出しが `# <name>（何をするか）`（全角括弧で終わり、後ろに文字を続けない）の形であること。
  - `flow-*` で始まるスキルには `## 手順` 見出しがあること。
- **エージェント定義ファイル**:
  - **すべてのスキル**に `skills/<name>/agents/openai.yaml` が存在し、先頭 2 スペース字下げの `  default_prompt: ` 行に `$<name>`（直後に小文字英数字や `-` を続けない）を含めること。
- **相対リンクと旧形式参照の禁止**:
  - スキル配下の `.md` ファイル内の相対リンク（コードブロック内を含む。例示は `path` / `./path` / `/path` と書く）がすべて実在し、`../<ファイル>` 等でそのスキルフォルダ（`skills/<name>/`）の外へ出ていないこと（別スキルを指すときはスキル名を文章で書く）。
  - `setup` スキル（移行案内）を除き、旧形式の `CLAUDE.md` の「止まる所」参照を書かないこと（止まる条件の正典は `skills/flow-board/references/stop-rules.md`）。
- **第三者素材の取り込みとライセンス**（`scripts/check-third-party-notices.py`）:
  - 外部から素材を取り込む場合、許可されるライセンスは **`MIT`・`Apache-2.0`・`BSD-2-Clause`・`BSD-3-Clause`・`ISC`** の 5 種のみです。
  - `THIRD_PARTY_NOTICES.md` に `## <名前> (<出どころ>)` 節（`<名前>` は空白を含まない 1 語）を作り、`- **License:**`、実在するライセンス全文ファイルへのリンク、および `- **Applicable files:**` の下に**先頭インデント付きの箇条書き**（`  - \`path/to/file\``）で対象ファイルを 1 行に 1 つずつ列挙します。
  - 対象ファイル側にも行頭が `出典:` または `Source:` で始まる行を置き、その行に `<名前>` とライセンス名を含めます。逆に、第三者素材でない通常のスキルファイルで行頭に `出典:` / `Source:` を書くと未登録素材として検査で落ちるため注意してください。

## 5. ライセンス

このリポジトリへの寄稿（Pull Request）は、[MIT License](LICENSE) のもとで提供・収録されるものとします（inbound = outbound）。
