# YOUR TURN!!! よくある質問とトラブル対処

## 導入

### Q. AGENTS.md や CLAUDE.md が無くても使えますか？
使えます。`setup` が作るのは、`~/.your-turn/config/` の設定ファイル 2 つと個人用のボードだけです。

### Q. 非エンジニアでも使えますか？
使えます。初期設定をエンジニアが手伝えば、日々の判断はボードの画面だけで済みます（[daily-guide.md](daily-guide.md)）。

### Q. Windows で使えますか？
使えません。対象は macOS と Linux です。

### Q. どこで止まって聞くかは変えられますか？
変えられます。既定は 4 条件です。`profile.md` の `委任の強さ` で厳しくでき、`聞かずに進めてよい操作` で聞かずに進める操作を足せます（[configuration.md](configuration.md#設定キー)）。

### Q. setup を再実行するとどうなりますか？
既存の設定は残り、変えた箇所だけが更新されます。

## 既存のスキル・フックとの関係

### Q. 既にスキルやフックを持っています。干渉しませんか？
既存の設定を壊すことはありません。`settings.json` を書き換えるのは、`setup` で Auto Mode 連携を選んだときだけです。`Artifact`・`Bash`・`mcp__*` を止める既存フックがあると操作が止まることがあるため、`setup` が干渉候補を示します。

### Q. スキルやフックが自動で作られたり、書き換えられたりしますか？
しません。`/your-turn:retro` が、繰り返す直しや失敗から追加・廃止の案を出し、承認されたものだけを適用します。

## 動作環境とデータ

### Q. Codex や Antigravity だけでも使えますか？
スキルは使えます（[configuration.md](configuration.md#codex-cliantigravityagent-skills-単体利用)）。同梱フックは Claude Code でだけ動きます。

### Q. 保護レベルとは何ですか？
同梱フックがいまの環境で動いているかの表示です。`setup` と `help` が出します（[threat-model.md](threat-model.md)）。

### Q. データはどこに保存されますか？
ボードの項目と返事は本人の `claude.ai` の Artifact に、設定と判断履歴は手元の `~/.your-turn/` に保存されます。業務で使うときは、組織のデータの取り扱い基準を確認してください。

### Q. チームで 1 つのボードを共有できますか？
できません。誰の判断かを記録するため、ボードは個人専用です。

### Q. プラグインを更新したら、開いたままのセッションが `Plugin directory does not exist` で止まりました
更新で古い版のフォルダが消えると、古い版を読み込んだままのセッションはフックを実行できずに止まります。そのセッションは続けず、新しいセッションを立て直してください（作業セッションは [dispatch.md](../skills/board/playbooks/dispatch.md) の「やり直すとき」、窓口は [switch.md](../skills/board/playbooks/switch.md)）。

## 自己点検

`yt.py setup check` は、必須ツール・設定ファイル・ボード URL の形式を確かめ、`[NG]` と `[WARN]` の行に直し方を出します。`/your-turn:setup` の最後に実行されます。手動では次のとおりです。

```bash
python3 -B <your-turnのパス>/scripts/yt.py setup check
```
