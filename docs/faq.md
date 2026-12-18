# YOUR TURN!!! よくある質問とトラブル対処

## 導入

### Q. AGENTS.md や CLAUDE.md が無くても使えますか？
使えます。`setup` が作るのは `~/.config/your-turn/` の `config.json` と `profile.md`、および判断待ちを集めるボードだけです。`AGENTS.md` や `CLAUDE.md` は作りません。

### Q. 非エンジニアでも使えますか？
ボードでの判断と返事は非エンジニアでもできます。初期設定はエンジニアが手伝い、毎日の判断はボードで行う運用を想定しています。

### Q. Windows で使えますか？
使えません。対象は macOS と Linux だけです。

### Q. 委任の強さとは何ですか？
止まる条件の上に、どこまで聞かずに進めるかを決める設定です。`標準`・`慎重`・`最小委任` から選び、どれを選んでも止まる条件そのものは緩みません。各段階の違いは [configuration.md](configuration.md) の「止まる条件と委任の強さ」にあります。

### Q. help と自己点検（yt.py setup check）は何が違いますか？
`yt.py setup check` は、必須ツール・連携・設定ファイル・フックの配線・ボードの URL を点検し、`[OK]` / `[WARN]` / `[NG]` を出します。`help` は使い方と今の設定を表示する窓口で、内部では `yt.py setup check --prereq-only` で前提条件（`python3`・`gh` と使う連携）だけを確かめます。不足があっても止まらずに表示します。

### Q. setup を再実行するとどうなりますか？
既存の設定ファイルを丸ごと上書きはしません。いまの設定を確認したうえで、不足している項目の補完や変更したい箇所だけを 1 回の確認のあとに差分編集します。利用者が変えた値や独自の追記は残ります。

## 既存のスキル・フックとの関係

### Q. 既に AGENTS.md やスキル、フックを持っています。ぶつかりませんか？
`your-turn` が既存の設定や資産を壊すことはありません。プラグインのフックは `settings.json` を編集せず、`setup` で `~/.config/your-turn/` を作るまでは `path-guard`（設定・内部状態の保護）以外のフックは何もしません。逆に、`Artifact`・`Bash`・`mcp__*` を `deny` したり承認を求めたりする既存のフックは、`your-turn` の操作を止めることがあります。`setup` の棚卸しで既存フックの一覧と干渉しそうなものを示すので、利用者側で調整してください（自動では削除・書き換えしません）。既存の個人スキルは、[configuration.md](configuration.md) の `requiredSkills` で同梱スキルと併用するか差し替えられます。

### Q. 個人スキルや個人フックは勝手に作られますか？
作られません。振り返り（`/your-turn:retro`、手動起動専用）で繰り返す訂正や差し戻しを見つけたときは、対象リポジトリの CI・lint・テスト・`CODEOWNERS` への PR 案や設定見直し案を提案し、利用者が承認したものだけを適用します。効果を数えると決めた変更は `yt.py retro watch add` で再発監視に登録できます。

### Q. 既存のスキルやフックも自動で見直されますか？
自動で書き換えられることはありません。推奨の採用・撤回・自律失敗の集計と計測日に基づいて止める条件やガードレールを見直す仕組みである「較正」（`retro summary` / `insights` / `reversals` / `retro watch`）や、未使用スキル・権限・発火ゼロのフックの棚卸し（`yt.py retro audit`）から追加・簡素化・廃止の候補を提案しますが、適用するのは利用者が承認したものだけです。

## 動作環境とデータ

### Q. Codex や Antigravity だけでも使えますか？
スキルは使えます。ボード保護・状態保護・未 push 検知のフックは Claude Code のプラグイン機構で動くため、Codex・Antigravity の単体利用では働きません。

### Q. 保護レベルとは何ですか？
今の環境でプラグイン同梱フック（ボード返事保護・判断履歴保護・未 push 検知）が効いているかの表示で、`setup` と `help` が出します。個別コマンドの実行境界（Claude Code の `permissions` / `autoMode` や対象リポジトリの Rulesets）との役割分担は [threat-model.md](threat-model.md) にあります。

### Q. データはどこに保存されますか？
- ボードの全項目と返事の履歴: 本人の `claude.ai` の Artifact DB
- 判断履歴（ボード回答・会話合意・自律失敗）: `~/.local/state/your-turn/decisions-*.jsonl`
- ボードの写しと振り返り状態: `~/.local/state/your-turn/board-snapshots/`・`retro-state.json`・`item-snapshots.json`
- フックが止めた理由: `~/.local/state/stop-log/stop-log.jsonl`

機密性の高い業務では、組織のポリシーに合うかを導入側で確かめてください。

### Q. チームで 1 つのボードを共有できますか？
できません。誰の判断かを追えなくなるため、ボードは個人用だけです。

### Q. やめるときはどうなりますか？
いつでも一時停止・アンインストールできます。手順は [uninstall.md](uninstall.md) にあります。

## 自己点検の表示と対処

自己点検 `yt.py setup check` は `/your-turn:setup` の最後に実行されます。手で実行するときは `python3 -B <your-turnのパス>/scripts/yt.py setup check` です。

| 表示 | 意味と対処 |
|---|---|
| `[OK]` | 設定ファイルの構文、`hooks.json` の登録、`yt.py hook session-start` の単体実行、ボード URL の形式が通った。Claude Code のセッション内では `read_db` でボードに届くかも確かめる |
| `[WARN] ボード URL が未設定` / `旧形式の URL` | 会話に出力するモードか、旧 `profile.md` にだけ URL がある。デスクトップアプリで `/your-turn:setup` を実行する |
| `[WARN] Plugin フックなし` | スキル単体で入れたためフックが無い。ボード保護・状態保護フックを使うにはプラグインとして入れる |
| `[NG] 必須コマンド ...` / `必須ツール ...` / `連携 ...` | 表示された不足を解消する。`[承認後実行可]` は `/your-turn:setup` なら承認後に AI が実行し、ターミナルなら自分で実行する。`[本人操作・完了待ち]` のログインや認可は本人が済ませてから再実行する |
| `[NG] 設定ファイルがありません` / `プロフィールがありません` | 初期設定が終わっていない。`/your-turn:setup` を実行する |
| `[NG] config.json の ...` | [configuration.md](configuration.md#設定キー) の「設定キー」に合わせて `config.json` の型・形式を直す |
| `[NG] hooks.json ...` / `フック動作` | `claude plugin update your-turn@your-turn` で更新・再インストールし、`~/.claude/settings.json` に旧版の手動フックが残っていれば消す |
