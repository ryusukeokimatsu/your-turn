# YOUR TURN!!! 参照ガイド：外し方

プラグインの更新、返事履歴のローカル書き出し、一時停止、および完全アンインストールの手順です。

## 更新する

```bash
claude plugin update your-turn@your-turn
```

リリースごとに `plugin.json` のバージョンが上がった分を取り込みます。`skills/board/assets/board.html` に画面更新があった場合は、窓口セッションで既存の `boardUrl` の Artifact に対して HTML 本体を上書き更新（`update`）すると、既存の URL と保存済みアイテムを保ったまま新しい画面が反映されます（REPLIED の「Send to Claude」ボタンを使うには、capabilities を `{"db": {}, "user": {}, "room": {}}` にして更新します）。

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
3. ローカル状態も削除します。GitHub・Linear・Slack などの発生源にはプラグイン固有の設定や常駐状態は一切残りません（`~/.local/state/your-turn/` には承認記録・ボードスナップショット・判断履歴 `decisions-*.jsonl`・`retro-state.json`・`item-snapshots.json`・`stop-check/` が入ります）。
   - 個人の振り返り文書を `~/.local/state/your-turn/retro/` 等に残す場合:
     ```bash
     rm -rf ~/.config/your-turn ~/.local/state/board-guard ~/.local/state/your-turn/approvals ~/.local/state/your-turn/board-snapshots ~/.local/state/your-turn/stop-check ~/.local/state/your-turn/retro-state.json ~/.local/state/your-turn/item-snapshots.json ~/.local/state/your-turn/.decisions.lock && find ~/.local/state/your-turn -maxdepth 1 -name 'decisions-*.jsonl' -delete
     ```
   - 振り返り文書も含めて完全に削除する場合:
     ```bash
     rm -rf ~/.config/your-turn ~/.local/state/your-turn ~/.local/state/board-guard
     ```
