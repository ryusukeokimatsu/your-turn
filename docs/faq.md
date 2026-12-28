# YOUR TURN!!! よくある質問とトラブル対処

## 導入

### Q. AGENTS.md や CLAUDE.md が無くても使えますか？
使えます。`setup` が作るのは `~/.your-turn/config/` の `config.json` と `profile.md`、および個人用ボードです（希望したときのみ `~/.claude/settings.json` に Auto Mode 連携を差分追加しますが、`AGENTS.md` や `CLAUDE.md` は作成しません）。

### Q. 非エンジニアでも使えますか？
使えます（[daily-guide.md](daily-guide.md)）。初期設定をエンジニアが補助すれば、日常の判断と回答はボード画面だけで完結します。

### Q. Windows で使えますか？
使えません。対象 OS は macOS と Linux です。

### Q. 委任の強さとは何ですか？
既定の止まる 4 条件より、どこまで厳しく確認するかを選ぶ設定（`標準`・`慎重`・`最小委任`）です。逆に、4 条件に当たっても聞かずに進めてよい操作は `profile.md` の `- 聞かずに進めてよい操作:` に書けます。違いは [configuration.md](configuration.md#設定キー) を参照してください。

### Q. help と自己点検（yt.py setup check）は何が違いますか？
`yt.py setup check` は必須ツール・設定ファイル・ボード URL の形式を検査します。`help` は使い方と現在の設定を一覧表示するスキルで、前提条件のみを `--prereq-only` で確認します。

### Q. setup を再実行するとどうなりますか？
既存の設定を上書きせず、対話式の選択 UI で確認・変更した箇所だけを差分編集します。

## 既存のスキル・フックとの関係

### Q. 既に AGENTS.md やスキル、フックを持っています。干渉しませんか？
`your-turn` が既存の設定や資産を壊すことはありません。プラグインのフックは `settings.json` を書き換えず（`setup` でも Auto Mode 連携を選んだとき以外は `settings.json` を変更しません）、`setup` 完了前は `session-start` の環境変数書き出し以外のフックは何もしません。`Artifact`・`Bash`・`mcp__*` を遮断・確認する既存フックがある場合は操作が止まることがあるため、`setup` が既存フックとの干渉候補を提示します。既存の個人スキルはそのまま併用できます。

### Q. 個人スキルや個人フックは自動で作られますか？
作られません。`/your-turn:retro` で繰り返す差し戻しや失敗が見つかったときは、対象リポジトリの CI・lint・Rulesets 等への PR 案や設定変更案を出し、承認されたものだけを適用します。

### Q. 既存のスキルやフックも自動で見直されますか？
自動で書き換えることはありません。`/your-turn:retro` で、人が直した返事と自律実行の失敗の記録（`retro insights`）、入れた直しの台帳（`retro watch`）、期間内の人の発言（`retro messages`）を読み、追加・簡素化・廃止の候補を出して、承認されたものだけを適用します。

## 動作環境とデータ

### Q. Codex や Antigravity だけでも使えますか？
スキルは単体で利用できます（[configuration.md](configuration.md#codex-cliantigravityagent-skills-単体利用)）。同梱フックは Claude Code のプラグイン機構で動くため、単体利用では働きません。

### Q. 保護レベルとは何ですか？
現在の環境で同梱フック（ボード返事保護・未 push 検知・窓口が会話でだけ出した問いの検知）が有効かを示す表示で、`setup` と `help` が出します。役割分担は [threat-model.md](threat-model.md) を参照してください。

### Q. データはどこに保存されますか？
ボード項目と返事履歴は本人の `claude.ai` Artifact DB に、設定・判断履歴・内部状態は手元の `~/.your-turn/` 配下に保存されます（[uninstall.md](uninstall.md#完全アンインストールする)）。業務利用では組織のデータ取り扱い基準を確認してください。

### Q. チームで 1 つのボードを共有できますか？
できません。誰の判断かを一意に記録するため、ボードは個人専用です。

### Q. プラグインを更新したら、開いたままのセッションが `Plugin directory does not exist` のフックエラーで止まりました
Claude Code はセッション起動時に読み込んだ版ごとのプラグインキャッシュ（`~/.claude/plugins/cache/.../<version>`）をそのセッション内で固定参照します。プラグイン更新後にキャッシュ掃除（sweep）で旧版ディレクトリが削除されると、フックコマンドを実行する前段階で Claude Code 側が `Plugin directory does not exist` エラーを出し、`onFailure: "block"` の `PreToolUse` フックがツール実行を止めます。プラグイン側の設定では回避できないため、止まった作業セッションはそのまま続けず [skills/board/playbooks/dispatch.md](../skills/board/playbooks/dispatch.md) の「やり直すとき」に従って新しいセッションを立て直してください（窓口セッションが止まった場合は [skills/board/playbooks/switch.md](../skills/board/playbooks/switch.md) に従って新しいセッションへ引き継ぎます）。

## 自己点検の表示と対処

`yt.py setup check` は `/your-turn:setup` の最後に実行されます（手動実行は `python3 -B <your-turnのパス>/scripts/yt.py setup check`）。

| 表示 | 意味と対処 |
|---|---|
| `[OK]` | 必須コマンド・設定ファイルの構文と型・プロフィールの有無・ボード URL 形式の点検に合格した状態 |
| `[WARN] ボード URL が未設定` | 会話出力モードの状態。ボード画面を使う場合はデスクトップアプリで `/your-turn:setup` を実行する |
| `[WARN] config.json に廃止されたキーが残っています` | 無視されるため動作には影響しない。消すときは `config.json` から表示されたキーを削除する |
| `[NG] 必須コマンド ...` / `必須ツール ...` | `[承認後実行可]` は承認後に実行し、`[本人操作・完了待ち]` のログインは本人が完了後に再実行する（課題の置き場も対象リポジトリも GitHub でないとき、`gh` の不足は `[WARN]` で出る） |
| `[NG] 設定ファイルがありません` / `プロフィールがありません` / `プロフィールが空です` | `/your-turn:setup` を実行して初期設定を作る |
| `[NG] config.json の ...` / `ボード URL の形式が不正です` | [configuration.md](configuration.md#設定キー) に合わせて型・形式を直す |

自己点検は必須ツールと設定ファイルの静的な点検です。同梱フックの配線と、使う連携ツール（MCP）の接続は確かめません（フックが有効な導入形態かは `setup` と `help` が保護レベルとして表示します）。
