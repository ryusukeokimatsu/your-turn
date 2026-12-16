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
既存の設定ファイルを丸ごと上書きはしません。利用者が触っていない古い既定値だけが `yt.py setup migrate` のプレビューで示され、1 回の確認のあとに置き換わります。利用者が変えた値は残ります。

## 既存のスキル・フックとの関係

### Q. 既に AGENTS.md やスキル、フックを持っています。ぶつかりませんか？
`your-turn` が既存の設定や資産を壊すことはありません。プラグインのフックは `settings.json` を編集せず、`setup` で `~/.config/your-turn/` を作るまでは `path-guard`（設定・内部状態の保護）以外のフックは何もしません。逆に、`Artifact`・`Bash`・`mcp__*` を `deny` したり承認を求めたりする既存のフックは、`your-turn` の操作を止めることがあります。`setup` の棚卸しで既存フックの一覧と干渉しそうなものを示すので、利用者側で調整してください（自動では削除・書き換えしません）。既存の個人スキルは、[configuration.md](configuration.md) の `requiredSkills` で同梱スキルと併用するか差し替えられます。

### Q. 個人スキルや個人フックは勝手に作られますか？
作られません。同じ訂正を 2 回繰り返すと、スキルやフックにする案がボードに出ます。承認したときだけ、別のセッションが `~/.claude/skills/` や `~/.claude/hooks/` に実装します。効果を数えると決めた変更は、数える日も一緒に登録されます。

### Q. 既存のスキルやフックも自動で見直されますか？
されません。推奨の採用・撤回の集計と計測日に基づいて止める条件やスキルを見直す仕組みである「較正」の対象は、ボードの判断履歴と計測日を登録した変更だけです。散文の棚卸し `yt.py retro reversals --prose-audit` は任意のスキルフォルダに実行できますが、結果を自動で適用しません。

## 動作環境とデータ

### Q. Codex や Antigravity だけでも使えますか？
スキルは使えます。停止ゲートは Claude Code のプラグインのフックで動くため、Codex・Antigravity の単体利用では働きません。

### Q. 保護レベルとは何ですか？
今の環境で停止ゲートとフックが効いているかの表示で、`setup` と `help` が出します。Claude Code のプラグインとして有効なら効いています。境界の詳細は [threat-model.md](threat-model.md) にあります。

### Q. データはどこに保存されますか？
- ボードの全項目と返事の履歴: 本人の `claude.ai` の Artifact DB
- 判断履歴: `~/.local/state/your-turn/decisions-*.jsonl`
- 承認記録: `~/.local/state/your-turn/approvals/`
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
| `[WARN] Plugin フックなし` | スキル単体で入れたためフックが無い。停止ゲートを使うにはプラグインとして入れる |
| `[NG] 必須コマンド ...` / `必須ツール ...` / `連携 ...` | 表示された不足を解消する。`[承認後実行可]` は `/your-turn:setup` なら承認後に AI が実行し、ターミナルなら自分で実行する。`[本人操作・完了待ち]` のログインや認可は本人が済ませてから再実行する |
| `[NG] 設定ファイルがありません` / `プロフィールがありません` | 初期設定が終わっていない。`/your-turn:setup` を実行する |
| `[NG] config.json の ...` | `config.json` の形式を直す。`boardUrl`（文字列）、`requiredSkills`（`principles`・`pair` の文字列配列）、`packs`（`github`・`pair` の真偽値）、`personalRepos`（`owner/repo` の文字列配列）、`approvalEvidenceUrlPrefixes`（`https://` で始まる文字列配列）、`decidePairReview`（`"auto"`・`"all"`・`"off"` か真偽値）を確かめる |
| `[NG] hooks.json ...` / `フック動作` | `claude plugin update your-turn@your-turn` で更新・再インストールし、`~/.claude/settings.json` に旧版の手動フックが残っていれば消す |
