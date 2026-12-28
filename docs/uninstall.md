# YOUR TURN!!! 更新・持ち出し・外し方

## 更新する

```bash
claude plugin update your-turn@your-turn
```

ボードのページが新しくなった版では、次に窓口でボードを更新したとき（「さあやるぞ」「更新して」）に、同じ URL のままページが差し替わります。項目と返事は残ります。

v5.x 以前から更新するときは、[CHANGELOG.md](../CHANGELOG.md) の `6.0.0` の節の手順で、設定と内部状態を `~/.your-turn/` に移します。

## 返事履歴を持ち出す

ボードを消す前に手元へ残すときは、ボードの `items` と `archive` を `read_db`（`out_dir` 指定）で書き出して保存し、判断履歴もコピーします。

```bash
mkdir -p ~/your-turn-backup && cp -R <itemsフォルダ> <archiveフォルダ> ~/your-turn-backup/
python3 -B <your-turnのパス>/scripts/yt.py retro insights --board <itemsフォルダ> --board <archiveフォルダ> >/dev/null
cp ~/.your-turn/state/decisions-*.jsonl ~/your-turn-backup/
```

## 一時停止する

`/plugin disable your-turn` で、設定とボードを残したままスキルとフックが止まります（再開は `/plugin enable your-turn`）。`setup` で `~/.claude/settings.json` の `autoMode.environment` に `**YOUR TURN!!! board**` の行を足していたときは、止めている間はその行も外します。

## 完全アンインストールする

1. ボードも消すときは、`config.json` の `boardUrl` を `claude.ai` で開いて削除します。残しておけば、入れ直したときに同じボードを使えます。
2. `claude plugin uninstall your-turn@your-turn` を実行します（marketplace も外すときは `claude plugin marketplace remove your-turn`）。`setup` が `~/.claude/settings.json` に足した `**YOUR TURN!!! board**` の行と `"defaultMode": "auto"` を元に戻します。
3. 手元の設定と状態を消します。`~/.your-turn/` に振り返りのメモを置いているときは、先に退避します。GitHub・Linear・Slack などの連携先には何も残りません。
   ```bash
   rm -rf ~/.your-turn
   ```
