# YOUR TURN!!! 仕組みと承認の境界

`your-turn` が機械的に保護する範囲と、Claude Code 本体・対象リポジトリが担う範囲の一覧です。

## 役割分担

- 本人のマシンとアカウントで 1 人が使う個人用プラグインであり、悪意ある実行者を隔離するサンドボックスではありません。常駐プロセスは持たず、「さあやるぞ」「答えた」またはボードの「Send to Claude」の合図ごとに動きます。
- **人間が判断する境界**: `profile.md`（[stop-rules.md](../skills/board/references/stop-rules.md) の 4 条件を下限とした `委任の強さ` と `優先する規則`）で定めます。
- **個別コマンド・ツールの実行制限**: Claude Code の `permissions` / `autoMode`、個人フック（`~/.claude/hooks/`）、対象リポジトリの CI・Rulesets・Environments・`CODEOWNERS` が担います。`your-turn` 自身は外部 CLI や MCP コマンドの実行ゲートを持ちません。
- **`your-turn` 同梱フックの保護範囲**: ボードの返事・採番・下書きの整合、設定と内部状態の保護、未 push コミットの検知、窓口が会話でだけ出した問いの検知、セッション開始時の参照先注入の 5 点です。

## プラグイン同梱フックの判定

登録定義は `hooks/hooks.json` にあります。

| フック | 対象イベント | 判定と保護対象 |
|---|---|---|
| `yt.py hook board-guard` | `PreToolUse` (`Artifact` / `ArtifactData`) | 未処理返事（`repliedAt > handledAt`）の上書き・削除・対象版（`state`）や `---` 下書きの差し替えを遮断する。返事欄の AI 書き込み、`handledAt` や `_seq.lastNo` の巻き戻し、項番 `no`・対象 `url`・`session` の重複作成、パス参照のみの外部投稿項目、根拠や `waitFor` 欠落も遮断する |
| `yt.py hook path-guard` | `PreToolUse` (`Edit` / `Write` / `MultiEdit`) | `~/.your-turn/state/` への直接編集を `deny` で遮断し、`~/.your-turn/config/`（`config.json`・`profile.md`）の編集を確認（`ask`）にする |
| `yt.py hook stop-check` | `Stop` | `transcript_path`（および同一セッションの `subagents/*.jsonl`）を増分走査してセッション内で `git commit` したブランチを検出し、リモートへの未 push コミットが残っていれば 1 回 `block` で通知する（リモート無しのローカルリポジトリは対象外）。窓口のセッション（`board hub set` で記録した ID が、いまの窓口の ID と同じセッション）では、最後の応答（`last_assistant_message`）に人への問いの行があり、同じターンにボードへの書き込み（`write_db`）が無ければ、1 回 `block` で通知する |
| `yt.py hook session-start` | `SessionStart` | `CLAUDE_ENV_FILE` にセッション ID・トランスクリプトパスを書き出し、設定済み環境では `profile.md`・`stop-rules.md`・`records.md` の参照先と口調指定を注入する |

## 対象外と前提条件

- Bash や MCP ツールの実行可否は Claude Code の `permissions` / `autoMode`、個人フック、対象リポジトリ側の保護設定で制御します。
- 本人によるフック迂回、確認画面（`ask`）での許可、ローカルファイルや Artifact DB の直接編集は防ぎません。
- Codex・Antigravity などのスキル単体利用では同梱フックは動作しません。`PreToolUse` フック（`board-guard`・`path-guard`）の異常終了やタイムアウトは `onFailure: "block"` で遮断されます（`yt.py setup check` は設定と配線の静的点検であり、実行時の素通りは検知しません）。

## 主な実装ファイル

| 役割 | 実装 |
|---|---|
| 設定・内部状態の保護、未 push と会話でだけ出した問いの検知 | `scripts/yt/path_guard.py` · `scripts/yt/stop_check.py` |
| ボード書き込み検査・項番・状態遷移 | `scripts/yt/board.py` · `scripts/yt/board_guard.py` · `scripts/yt/board_check.py` · `skills/board/assets/board.html` |
| GitHub PR 一括照会・動き監視（任意パック） | `scripts/yt/packs/github.py` |
| 判断履歴・振り返り集計・停止ログ | `scripts/yt/decisions.py` · `scripts/yt/retro_reversals.py` · `scripts/yt/retro_audit.py` · `scripts/yt/stop_log.py` |
| セッション開始注入・初期設定点検 | `scripts/yt/session_start.py` · `scripts/yt/setup_check.py` |
