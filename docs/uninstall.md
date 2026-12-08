# YOUR TURN!!! 参照ガイド：外し方

プラグインの更新、返事履歴のローカル書き出し、一時停止、および完全アンインストールの手順です。

## 更新する

```bash
claude plugin update your-turn@your-turn
```

リリースごとに `plugin.json` のバージョンが上がった分を取り込みます。`skills/board/assets/board.html` に画面更新があった場合は、窓口セッションでボードの再公開を行うと新しい画面が反映されます。

## 返事履歴を持ち出す

ボードに保存した生の返事履歴は、`read_db` の `out_dir` で書き出した `items`・`archive` フォルダから `replies.jsonl` として手元に保存できます。返事本文を含むため公開リポジトリの外に保存し、クラウド上のボードを削除する場合は削除前に実行します。個人フック `~/.claude/hooks/` や `settings.json` の `hooks` 設定はここには含まれません。期間を絞る場合は `--since YYYY-MM-DD` を付けます。

```bash
python3 -B <your-turnのパス>/scripts/yt.py retro collect --replies-only --board <itemsフォルダ> --board <archiveフォルダ> --out ~/your-turn-replies
```

## 一時停止する

設定とクラウド上のボードを残したままスキルとフックだけを止める場合は、Claude Code 内で `/plugin disable your-turn` を実行します。再開は `/plugin enable your-turn` です。

## 完全アンインストールする

1. クラウド上のボードも削除する場合は、先に `~/.config/your-turn/config.json` の `boardUrl` を `claude.ai` で開いて削除します。削除しない場合は再導入時に同じ `boardUrl` から復元できます。
2. `claude plugin uninstall your-turn@your-turn` を実行し、不要であれば `claude plugin marketplace remove your-turn` も実行します。
3. ローカル状態もすべて消す場合は `rm -rf ~/.config/your-turn ~/.local/state/your-turn ~/.local/state/board-guard` を実行します（`~/.local/state/your-turn/` には承認トークン・判断履歴 `decisions-*.jsonl`・`retro-state.json`・`stop-check/` が入ります）。GitHub・Linear・Slack などの発生源にはプラグイン固有の設定や常駐状態は一切残りません。
