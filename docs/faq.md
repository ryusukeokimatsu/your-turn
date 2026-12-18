# YOUR TURN!!! よくある質問とトラブル対処

## 導入

### Q. AGENTS.md や CLAUDE.md が無くても使えますか？
使えます。`setup` が作成するのは `~/.config/your-turn/` の `config.json` と `profile.md`、および判断待ちを集めるボードだけです。`AGENTS.md` や `CLAUDE.md` は作成しません。

### Q. 非エンジニアでも使えますか？
ボードでの判断と返事は非エンジニアでも行えます（[daily-guide.md](daily-guide.md)）。初期設定はエンジニアが補助し、日常の判断をボードで行う運用に対応しています。

### Q. Windows で使えますか？
使えません。対象 OS は macOS と Linux です。

### Q. 委任の強さとは何ですか？
止まる条件の 4 下限の上に、どこまで確認せずに進めるかを選ぶ設定（`標準`・`慎重`・`最小委任`）です。各段階の差は [configuration.md](configuration.md#設定キー) を参照してください。

### Q. help と自己点検（yt.py setup check）は何が違いますか？
`yt.py setup check` は必須ツール・連携・設定ファイル・フック配線・ボード URL をすべて検査して `[OK]` / `[WARN]` / `[NG]` を出力します。`help` は使い方と現在の設定を表示するスキルで、内部では `yt.py setup check --prereq-only` で前提条件のみを確認し、不足があっても止まらずに表示します。

### Q. setup を再実行するとどうなりますか？
既存の設定ファイルを丸ごと上書きせず、不足項目の補完や変更したい箇所だけを 1 回の確認後に差分編集します。利用者が編集した値や追記は保持されます。

## 既存のスキル・フックとの関係

### Q. 既に AGENTS.md やスキル、フックを持っています。干渉しませんか？
`your-turn` が既存の設定や資産を壊すことはありません。プラグインのフックは `settings.json` を書き換えず、`setup` で `~/.config/your-turn/` を作成するまでは、`path-guard`（内部状態・設定パスの保護）と `session-start` のセッション環境変数引き継ぎ以外のフックは何もしません。一方、`Artifact`・`Bash`・`mcp__*` を `deny` したり承認を求めたりする既存フックがある場合は `your-turn` の操作が止まることがあるため、`setup` の棚卸しで既存フック一覧と干渉候補を提示します（自動での削除・書き換えは行いません）。既存の個人スキルは [configuration.md](configuration.md#設定キー) の `requiredSkills` で併用または差し替えできます。

### Q. 個人スキルや個人フックは自動で作られますか？
作られません。`/your-turn:retro`（手動起動専用）で繰り返す差し戻しや失敗を検出したときは、対象リポジトリの CI・lint・テスト・Rulesets・`CODEOWNERS` への PR 案や設定見直し案を提案し、承認されたものだけを適用します。導入後の効果測定は `yt.py retro watch add` で登録できます。

### Q. 既存のスキルやフックも自動で見直されますか？
自動で書き換えられることはありません。推奨の採用・撤回・自律失敗の集計と計測日に基づいて止める条件やガードレールを見直す仕組みである「較正」（`retro summary` / `insights` / `reversals` / `retro watch`）と、未使用の連携・スキル・権限・発火ゼロフックの棚卸し（`yt.py retro audit`）から追加・簡素化・廃止の候補を提案し、承認されたものだけを適用します。

## 動作環境とデータ

### Q. Codex や Antigravity だけでも使えますか？
スキルは単体で利用できます（導入手順は [configuration.md](configuration.md#codex-cliantigravityagent-skills-単体利用)）。同梱フックは Claude Code のプラグイン機構で動作するため、単体利用では働きません。

### Q. 保護レベルとは何ですか？
現在の環境でプラグイン同梱フック（ボード返事保護・内部状態保護・未 push 検知）が有効かを示す表示で、`setup` と `help` が出力します。個別コマンドの実行境界との役割分担は [threat-model.md](threat-model.md) を参照してください。

### Q. データはどこに保存されますか？
ボード項目と返事履歴は本人の `claude.ai` Artifact DB に、判断履歴・ボード写し・排他ロック・停止ログは手元の `~/.local/state/` 配下に保存されます（各パスの一覧と削除手順は [uninstall.md](uninstall.md#完全アンインストールする)）。業務利用では組織のデータ取り扱い基準に照らして確認してください。

### Q. チームで 1 つのボードを共有できますか？
できません。誰の判断かを一意に記録するため、ボードは個人専用です。

## 自己点検の表示と対処

`yt.py setup check` は `/your-turn:setup` の最後に実行されます。手動実行は `python3 -B <your-turnのパス>/scripts/yt.py setup check` です。

| 表示 | 意味と対処 |
|---|---|
| `[OK]` | 設定ファイルの構文、`hooks.json` の配線、`yt.py hook session-start` の単体出力、ボード URL 形式の検証に成功した状態。Claude Code セッション内では `read_db` でボード到達も確認する |
| `[WARN] ボード URL が未設定` | 会話出力モードの状態。ボード画面を使う場合はデスクトップアプリで `/your-turn:setup` を実行する |
| `[WARN] Plugin フックなし` | Agent Skills 単体導入のため同梱フックが動作していない状態。フックを有効にするには Claude Code Plugin として導入する |
| `[NG] 必須コマンド ...` / `必須ツール ...` / `連携 ...` | 表示された不足を解消する。`[承認後実行可]` は承認後にセットアップ内で実行でき、`[本人操作・完了待ち]` のログイン・OAuth 認可は本人が完了させてから再実行する |
| `[NG] 設定ファイルがありません` / `プロフィールがありません` | `/your-turn:setup` を実行して初期設定を作成する |
| `[NG] config.json の ...` | [configuration.md](configuration.md#設定キー) に合わせて `config.json` の型・形式を修正する |
| `[NG] hooks.json ...` / `フック動作` | `claude plugin update your-turn@your-turn` で更新または再インストールする |
