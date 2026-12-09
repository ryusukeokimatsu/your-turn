# YOUR TURN!!! 参照ガイド：トラブル対処

自己点検コマンド `scripts/yt.py setup check` の出力結果と対処方法です。`/your-turn:setup` の最後に自動実行されるほか、`python3 -B <your-turnのパス>/scripts/yt.py setup check` で直接実行できます。

## 自己点検の表示と対処

| 表示 | 意味と対処 |
|---|---|
| `[OK]` | 設定ファイル構文・`hooks.json` の登録・`yt.py hook session-start` の単体実行・ボード URL 形式が通過した状態。Claude Code セッション内では `read_db` によるボード到達確認もあわせて行われる |
| `[WARN] ボード URL が未設定` / `旧形式の URL` | 会話出力モードになっているか、旧 `profile.md` にのみ URL がある状態。ボード画面を使う場合や `config.json` へ集約する場合は、Claude Code デスクトップアプリで `/your-turn:setup` を実行する |
| `[WARN] Plugin フックなし` | Agent Skills 単体導入モードでフックが未登録の状態。ガードレール用フックを使う場合は Claude Code Plugin として導入する |
| `[NG] 必須コマンド ...` / `必須ツール ...` / `連携 ...` | 表示された不足内容と理由を確認する。`[承認後実行可]` は `/your-turn:setup` 上なら承認後に AI が実行し、ターミナル直接実行なら自分で実行できるコマンドであり、`[本人操作・完了待ち]` のログインや OAuth 認可は本人が完了させてから再実行する |
| `[NG] 設定ファイルがありません` / `プロフィールがありません` | 初期設定が未完了の状態。`/your-turn:setup` を実行して `config.json` と `profile.md` の両方を作成する |
| `[NG] config.json の JSON 構文 / キー / boardUrl が不正` | `config.json` の `boardUrl`（文字列）・`requiredSkills`（`principles`・`pair` の文字列配列）・`packs`（`github`・`pair` の真偽値）の形式を確認する。その他の運用設定は `profile.md` に記載する |
| `[NG] hooks.json ...` / `フック動作` | `claude plugin update your-turn@your-turn` でプラグインを更新・再インストールし、`~/.claude/settings.json` に旧版の手動フックが残っていれば削除する |
