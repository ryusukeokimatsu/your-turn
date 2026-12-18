# YOUR TURN!!! 仕組みと承認の境界

`your-turn` が機械的に保護する範囲、Claude Code 本体や対象リポジトリが担う範囲、対応する実装ファイルの一覧です。

## 役割分担

- 本人のマシンとアカウントで 1 人が利用する個人用プラグインであり、悪意ある実行者を隔離するサンドボックスではない。収集と実行は常駐せず、「さあやるぞ」「答えた」またはボードの「Send to Claude」の合図ごとに動作する。
- **人間が判断する境界の定義**: `profile.md`（[stop-rules.md](../skills/board/references/stop-rules.md) の 4 条件を下限とした `委任の強さ` と `優先する規則`）に定める。
- **個別コマンド・ツールの実行制御**: Claude Code 本体の `permissions` / `autoMode`、個人フック（`~/.claude/hooks/`）、および対象リポジトリの CI・GitHub Rulesets・Environments・必須レビュー・lint・`CODEOWNERS` が担う。`your-turn` は外部サービスや個別 CLI / MCP コマンドの実行権限制御を持たない。
- **`your-turn` 同梱フックの保護範囲**: ボード上の返事・採番・下書きの整合、設定と内部状態の保護、セッション内でコミットしたブランチの未 push 検知、セッション開始時の環境変数・参照先注入の 4 点に限る。

## プラグイン同梱フックの判定

登録定義は `hooks/hooks.json` にある。

| フック | 対象イベント | 判定と保護対象 |
|---|---|---|
| `yt.py hook board-guard` | `PreToolUse` (`Artifact`) | ① 未処理返事（`repliedAt > handledAt`）の上書き・削除遮断（`---` 区切りの下書きを含む項目では `detail` の書き換えも遮断）、② 利用者所有欄（`reply`・`replyNote`・`repliedAt`・`replies`・`replyId`・`undoneReplies`・`sentAt`・`sentRepliedAt` 等）の AI 書き込み遮断と処理済み返事への遅れた `forwardedAt` 書き込み遮断、③ 項番 `no` 重複・`_seq.lastNo` 巻き戻しと未完了項目間の同一対象 `url`（個別 PR / Issue / スレッド等）および `session` の重複作成遮断、④ 外部投稿を求める TODO 項目（`domain: "external_post"` または投稿確認の質問文）で `detail` が空またはパス参照のみの書き込み遮断、⑤ 必須欄（根拠・読んだもの・`waitFor`）の検査 |
| `yt.py hook path-guard` | `PreToolUse` (`Edit` / `Write` / `MultiEdit`) | `~/.local/state/your-turn/` と `~/.local/state/board-guard/` の判断履歴・内部状態への直接編集を `deny` で遮断し、`~/.config/your-turn/`（`config.json`・`profile.md`）の編集を確認（`ask`）にする |
| `yt.py hook post-bash` / `post-bash-failure` / `stop-check` | `PostToolUse` / `PostToolUseFailure` (`Bash`)・`Stop` | セッション内の Bash 実行から `git commit` を行ったブランチを記録し、`Stop` 時にそのブランチにリモート（または追跡ブランチ）への未 push コミットが残っていれば同一状態につき 1 回 `block` で通知する（リモートを持たないローカル専用リポジトリは対象外） |
| `yt.py hook session-start` | `SessionStart` | `CLAUDE_ENV_FILE` があれば `CLAUDE_SESSION_ID`・`CLAUDE_TRANSCRIPT_PATH` を書き出し、`config.json` と `profile.md` が両方あるときに `profile.md`・`stop-rules.md`・`records.md` の参照先と会話の口調指定を注入する |

## 対象外と前提条件

- Bash や MCP ツールの個別実行可否は Claude Code の `permissions` / `autoMode`、個人フック、対象リポジトリの Rulesets・Environments・CI で制御する。
- 本人によるフック迂回、確認画面（`ask`）での許可、ローカルファイルや Artifact DB の直接編集は防がない。
- Codex・Antigravity などのスキル単体利用ではフックは動作しない。`PreToolUse` フック（`board-guard`・`path-guard`）の異常終了やタイムアウトは Claude Code v2.1.295 以降で有効な `onFailure: "block"` により遮断される（`yt.py setup check` は設定と配線の静的点検であり、実行時の素通りは検知しない）。

## 主な実装ファイル

| 役割 | 実装 |
|---|---|
| 設定・内部状態の保護と未 push 検知 | `scripts/yt/path_guard.py` · `scripts/yt/stop_check.py` |
| ボード書き込み検査・項番・状態遷移 | `scripts/yt/board.py` · `scripts/yt/board_guard.py` · `scripts/yt/board_check.py` · `skills/board/assets/board.html` |
| GitHub PR 一括照会・動き監視（任意パック） | `scripts/yt/packs/github.py` |
| 判断履歴・振り返り集計・停止ログ | `scripts/yt/decisions.py` · `scripts/yt/retro_collect.py` · `scripts/yt/retro_reversals.py` · `scripts/yt/retro_metrics.py` · `scripts/yt/retro_audit.py` · `scripts/yt/stop_log.py` |
| セッション開始注入・初期設定点検 | `scripts/yt/session_start.py` · `scripts/yt/setup_check.py` |
