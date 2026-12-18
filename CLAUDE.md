# your-turn 開発原則

このリポジトリ（`your-turn`）は、人間がすべき判断を 1 枚のボードに集約して意思決定の記録を蓄積し、繰り返す判断・失敗・ノイズを **対象リポジトリや開発組織のガードレールへ還元し、不要になったガードレールも再検討できる循環（`setup` ⇄ `board` ⇄ `retro`）** を回すための Claude Code プラグインです。

## 譲れない境界原則

1. **外部プロダクトの CLI / MCP 束縛やパーサを `your-turn` に持たない**
   - `your-turn` のフックは、**判断窓口と判断履歴の整合**（`board-guard`: 未処理の返事の上書き防止・採番と重複項目防止・下書き全文保持、`path-guard`: 内部状態 JSONL の直接編集禁止と `~/.config/your-turn/` 編集時の確認、`post-bash` / `post-bash-failure` / `stop-check`: セッション終了時の未 push コミット置き去り防止、`session-start`: 設定ポインタ注入）だけを担う。
   - AWS・Linear・GitHub・Slack・kubectl・terraform 等の個別 CLI / MCP コマンド構文解析や実行ゲートは `your-turn` に置かず、`setup` で決める `profile.md`、Claude Code 本体の `permissions` / `autoMode`、および **対象リポジトリ側の CI・Rulesets・Environments・lint・`CODEOWNERS`** に委ねる。
2. **下流の自然言語ヒューリスティクスではなく上流スキーマで解決する**
   - ツール非依存の `domain`・`stopReason`・`recommendedChoice`・`askVersion`・`kind` を書き込み時に構造化欄として記録・検証し、後段で散文を推測しない。
   - ボード外の合意・自律失敗（`yt.py retro record`）は `kind` でボード回答（`board_reply`）と読み口から分離し、ボード推奨採用率・撤回率の分母を汚染しない。
3. **計測と較正の誠実さ**
   - 検証できないものを `0%` や「安全」に見せない（未検証・手動点検は `unknown` / `unverified`、非コードは `n/a`、判定ウィンドウ未満は分母外）。
   - 新規の散文ルールは最終手段とし、追加したガードレールや文書ルールは `yt.py retro watch add`（`watch` / `stop-log:<hook>` / `manual`）で再発と廃止候補の両面を追跡する。

## 実装・検査の制約

CI が強制する規則の一覧は `CONTRIBUTING.md` の「4. 検査スクリプトが強制する主な規則」が正本。実装中に破りやすいものを次に挙げる。

- `scripts/yt/` は Python 3.9 標準ライブラリのみ。`cli.py` と `packs/` 以外は `yt.packs` を import しない。
- シェルスクリプトは最初の `cd` より前に `unset CDPATH` を置く。
- 公開 OSS リポジトリのため、個人・組織固有のリポ名・チャンネル名・人名・秘密情報を混入させない。CI の `gitleaks` が検査するのはトークンと鍵だけで、固有名は検査しないため、書く人が確かめる。

詳細: `CONTRIBUTING.md` / `docs/threat-model.md`
