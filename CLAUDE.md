# your-turn 開発原則

このリポジトリ（`your-turn`）は、人間が GO（舵とトークン予算）を握ったまま 1 人で複数並列の AI を安全に回し、繰り返す判断・ノイズ・目視コストを **対象リポジトリ側の検査へ押し下げて減らす** ための Claude Code プラグインです。

## 譲れない境界原則

1. **外部 CLI / MCP 固有のパーサを `your-turn` に増やさない**
   - `scripts/yt/stop_gate.py` と `scripts/yt/path_guard.py` はシステム確認ダイアログ（`permissionDecision: "ask"`）を一切返さず、信頼済み承認レコード（`--from-board` または `CLAUDE_TRANSCRIPT_PATH` の現ターン人間発言検証済み `--chat-approved`）かつ単一実行エンベロープ（先頭の単純 `cd <dir> &&` と非展開単一引用 `<<'EOF'` のみ許容）に一致するときは一発 `allow`、未承認または複合抱き合わせの停止対象操作はすべて `deny` で差し止めて窓口・ボード（`TODO`）へ集約する。
   - Bash の停止判定はクォート・リダイレクト・ヒアドキュメント境界を分離した各セグメントの先頭 `argv[0]` と最小限のサブコマンドで行い、`kubectl`・`terraform`・`KUBECONFIG`・環境別デプロイ制御・外部ツールの独自オプション値解析を `your-turn` 側で深追いしない。
   - 対象プロジェクト固有の安全境界は、**対象リポジトリ側の CI・GitHub Rulesets・Environments・lint・`CODEOWNERS`** へ置き、`retro` から強化 PR を提案して使うリポジトリ自体を育てる。
2. **下流の自然言語ヒューリスティクスではなく上流スキーマで解決する**
   - `recommendedChoice`・`stopReason`・`choiceBindings`・`askVersion` などの構造化欄を書き込み時に記録・検証し、後段で散文を推測しない。
3. **計測と較正の誠実さ**
   - 検証できないものを `0%` に見せない（未検証は `unknown` / `unverified`、非コードは `n/a`、判定ウィンドウ未満は分母外）。
   - 新規の散文ルールは最終手段とし、追加時は `yt retro watch add` で再発監視を紐づける。

## 実装・検査の制約

- `scripts/yt/` は **Python 3.9 標準ライブラリのみ**（外部依存なし）。`core` モジュールは `yt.packs.*` を import しない。
- `scripts/yt/approval.py` と `scripts/yt/stop_gate.py` の行数および拒否理由の種類数は上限以下を維持する（`scripts/check-approval-complexity.py`・`scripts/check-approval-complexity.test.sh` で機械検査。脅威モデルの境界は `docs/threat-model.md`）。
- シェルスクリプト（`.sh`）は最初の `cd` より前に `unset CDPATH` を置き、macOS 標準 `/bin/bash`（Bash 3.2）で動くこと。
- 公開 OSS リポジトリのため、個人・組織固有のリポ名・チャンネル名・人名・秘密情報を混入させない（CI の `gitleaks` 等で検査）。

詳細: `CONTRIBUTING.md` / `docs/internals.md`
