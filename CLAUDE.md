# your-turn 開発原則

このリポジトリ（`your-turn`）は、人間が GO（舵とトークン予算）を握ったまま 1 人で複数並列の AI を安全に回し、繰り返す判断・ノイズ・目視コストを **対象リポジトリ側の検査へ押し下げて減らす** ための Claude Code プラグインです。

## 譲れない境界原則

1. **外部 CLI / MCP 固有のパーサを `your-turn` に増やさない**
   - `scripts/yt/stop_gate.py` の自動 `allow` は、シェルメタ文字なしの標準 2 形式（`gh pr merge --match-head-commit <SHA>`、`git push --force-with-lease origin <branch>`）のみ。それ以外はすべて `ask` / `passthrough` に倒す。
   - `kubectl`・`terraform`・`KUBECONFIG`・環境別デプロイ制御・外部ツールの独自オプション（`--body-file` 等の値解析）を `your-turn` 側で追いかけない。
   - 対象プロジェクト固有の安全境界は、**対象リポジトリ側の CI・GitHub Rulesets・Environments・lint・`CODEOWNERS`** へ置き、`retro` から強化 PR を提案して使うリポジトリ自体を育てる。
2. **下流の自然言語ヒューリスティクスではなく上流スキーマで解決する**
   - `recommendedChoice`・`stopReason`・`choiceBindings`・`askVersion` などの構造化欄を書き込み時に記録・検証し、後段で散文を推測しない。
3. **計測と較正の誠実さ**
   - 検証できないものを `0%` に見せない（未検証は `unknown` / `unverified`、非コードは `n/a`、判定ウィンドウ未満は分母外）。
   - 新規の散文ルールは最終手段とし、追加時は `yt retro watch add` で再発監視を紐づける。

## 実装・検査の制約

- `scripts/yt/` は **Python 3.9 標準ライブラリのみ**（外部依存なし）。`core` モジュールは `yt.packs.*` を import しない。
- `scripts/yt/stop_gate.py` は 700 行以下を維持する（`scripts/yt-arch.test.sh` で機械検査）。
- シェルスクリプト（`.sh`）は最初の `cd` より前に `unset CDPATH` を置き、macOS 標準 `/bin/bash`（Bash 3.2）で動くこと。
- 公開 OSS リポジトリのため、個人・組織固有のリポ名・チャンネル名・人名を混入させない（`scripts/oss-leak-check.sh`）。

詳細: `CONTRIBUTING.md` / `docs/internals.md`
