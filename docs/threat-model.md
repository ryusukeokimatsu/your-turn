# YOUR TURN!!! 仕組みと承認の境界

YOUR TURN!!! が機械的に守る範囲（判断窓口と判断履歴の整合）、外部ツールや対象リポジトリに委ねる範囲、対応する実装ファイルをまとめます。詳細な条件はコードとテストが正本です。

## 前提と役割分担

- 本人のマシン・本人のアカウントで 1 人が使う個人用意思決定・ガードレール育成プラグインであり、悪意ある攻撃者を閉じ込めるサンドボックスではない。
- **外部プロダクトへの非ロックイン**: AWS・Linear・GitHub・Slack 等の個別 CLI / MCP コマンドの構文解析や実行バインディングは `your-turn` 本体に持たない。
  - **人間が判断すべき境界の設定**: `setup` で作る `profile.md`（[stop-rules.md](../skills/board/references/stop-rules.md) の 4 条件を下限とした `委任の強さ` と `優先する規則`）に定める。
  - **実行コマンドの権限制御**: Claude Code 本体の `permissions` / `autoMode`、利用者の個人フック（`~/.claude/hooks/`）、および **対象リポジトリ側の CI・GitHub Rulesets・Environments・必須レビュー・`CODEOWNERS`** に置く。
  - **`your-turn` 自身のフックの責務**: ボード上の人間の返事と採番・下書きの完全性（`board-guard`）、設定と追記専用判断履歴の改ざん防止（`path-guard`）、セッション終了時の未 push コミット置き去り防止（`post-bash`・`post-bash-failure`・`stop-check`）、設定ポインタ注入（`session-start`）の 4 点に集中する。
- 収集と実行は常駐せず、「さあやるぞ」「答えた」やボードの「Send to Claude」の合図ごとに進む。

## プラグイン同梱フックの判定

| フック | 対象イベント | 守るもの |
|---|---|---|
| `yt.py hook board-guard` | `PreToolUse` (`Artifact`) | 未処理の返事（`repliedAt > handledAt`）の上書き・削除遮断、返事欄の AI 偽造遮断、並行書き込み時の項番（`no`）重複・`_seq.lastNo` 巻き戻し・同一対象 `url` / `session` の重複作成遮断、外部投稿（`domain: "external_post"` や `---` 節）の下書き省略防止、必須欄（根拠・原典・`waitFor`）の検査 |
| `yt.py hook path-guard` | `PreToolUse` (`Edit` / `Write` / `MultiEdit`) | `~/.local/state/your-turn/` の判断履歴・内部状態への直接編集を `deny` で遮断し、`~/.config/your-turn/`（`config.json`・`profile.md`）の編集をその場の確認（`ask`）で保護 |
| `yt.py hook post-bash` / `post-bash-failure` / `stop-check` | `PostToolUse` / `PostToolUseFailure` (`Bash`)・`Stop` | そのセッション自身が作った `git commit` が未 push のまま終了しようとしたときに `block` で知らせ、作業ツリーの置き去りを防ぐ |
| `yt.py hook session-start` | `SessionStart` | `profile.md`・`stop-rules.md`・`records.md` の参照先と会話の口調指定を注入する |

## 防ぐもの・防がないもの

**`your-turn` 自身が機械的に防ぐもの**
- ボードで人間が保存した未処理の返事が、AI の収集・更新で上書きされたり消されたりすること
- AI がボードの返事欄（`reply`・`repliedAt`・`replies` 等）を偽造すること、または投稿下書きをローカルファイル参照に省略して人間が全文を見ずに承認してしまうこと
- 判断履歴（`decisions-*.jsonl`・`retro-state.json`）を AI が `Edit` / `Write` で直接書き換えて採用率や監視結果を改ざんすること
- セッション中に作ったコミットを push し忘れたままセッションを閉じてしまうこと

**`your-turn` 自身では防がず、Claude Code 本体や対象リポジトリ側に委ねるもの**
- Bash や MCP ツールの個別コマンド実行の遮断・許可（Claude Code の `permissions` / `autoMode`、個人フック、および対象リポジトリの Rulesets・Environments・CI で制御する）
- 本人による意図的なフック迂回、その場の確認（`ask`）での承認、ローカル状態やボード DB の直接操作
- フックが動かない環境（Codex・Antigravity 単体利用など）やフック内部の捕捉済み例外による素通り（`PreToolUse` は Claude Code v2.1.295 以降で有効な `onFailure: "block"` で異常終了・タイムアウトを遮断する。`yt.py setup check` は実行時の素通りを検知しない）

## 主な実装ファイル

| 役割 | 実装 |
|---|---|
| 設定・内部状態の保護と未 push 検知 | `scripts/yt/path_guard.py` · `scripts/yt/stop_check.py` |
| ボード書き込み検査・項番・状態遷移 | `scripts/yt/board.py` · `scripts/yt/board_guard.py` · `scripts/yt/board_check.py` · `skills/board/assets/board.html` |
| GitHub PR 一括照会・動き監視（任意パック） | `scripts/yt/packs/github.py` |
| 判断履歴・振り返り集計・停止ログ | `scripts/yt/decisions.py` · `scripts/yt/retro_collect.py` · `scripts/yt/retro_reversals.py` · `scripts/yt/retro_metrics.py` · `scripts/yt/retro_audit.py` · `scripts/yt/stop_log.py` |
| セッション開始注入・初期設定点検 | `scripts/yt/session_start.py` · `scripts/yt/setup_check.py` |
