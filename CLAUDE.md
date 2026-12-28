# CLAUDE.md

`your-turn` のコード・スキル・文書を変更するときの設計境界です。

## 設計境界

1. **フックの責務と実行権限の分担**
   - 同梱フックは判断窓口と内部状態の整合だけを担い（正本: `docs/threat-model.md`）、外部サービスや個別 CLI / MCP コマンドの実行権限制御は `profile.md`、Claude Code の `permissions` / `autoMode`、対象リポジトリの CI・Rulesets・Environments・lint・`CODEOWNERS` に委ねる。
2. **構造化スキーマと記録の分離**
   - ボード書き込み時に `domain`・`stopReason`・`recommendedChoice` を構造化欄として検証・記録し、TODO の問い更新時に `askVersion` を付与する。
   - ボード外レコード（`yt.py retro record`）は明示的な `kind` でボード回答（`kind` 省略時は `board_reply`）と分離し、ボードの返事の件数と一覧に混ぜない（正本: `docs/output-usage.md`）。
3. **未検証値の扱いと監視登録**
   - 機械検証できない対象を `0%` と出さず、`unknown` / `unverified` / `n/a` または分母外として扱う。
   - 追加したガードレールや文書ルールは `yt.py retro watch add` で台帳に登録し、振り返りで要否を点検する。

## 実装・公開リポジトリの制約

CI と検査スクリプトが強制する規則の正本は `CONTRIBUTING.md` の「3. 手元での検証」「4. 検査スクリプトが強制する主な規則」にある。公開 OSS リポジトリのため、個人・組織固有のリポジトリ名・Issue キー・URL・チャンネル名・人名・秘密情報を含めない（`gitleaks` はトークン・鍵のみを検査するため固有名は作成者が確認する）。
