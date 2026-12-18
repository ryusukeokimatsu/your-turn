# YOUR TURN!!! 更新・持ち出し・外し方

## 更新する

```bash
claude plugin update your-turn@your-turn
```

`skills/board/assets/board.html` が更新された版では、窓口セッションで既存の `boardUrl` の Artifact HTML を `update` します。URL と保存済みの項目は維持されます。REPLIED の「Send to Claude」ボタンを有効にするには capabilities を `{"db": {}, "user": {}, "room": {}}` にして更新します。

## 返事履歴を持ち出す

`read_db` の `out_dir` で書き出した `items`・`archive` フォルダから、返事履歴を `replies.jsonl` として書き出せます。返事本文を含むため公開リポジトリの外に保存し、クラウド上のボードを削除する場合は先に実行します。期間を絞るときは `--since YYYY-MM-DD`（必要なら `--tz +09:00`）を付けます。個人フック `~/.claude/hooks/` と `settings.json` の `hooks` は含まれません。

```bash
python3 -B <your-turnのパス>/scripts/yt.py retro collect --replies-only --board <itemsフォルダ> --board <archiveフォルダ> --out ~/your-turn-replies
```

## 一時停止する

設定とボードを残したままスキルとフックを止める場合は、Claude Code で `/plugin disable your-turn` を実行します（再開は `/plugin enable your-turn`）。

## 完全アンインストールする

1. クラウド上のボードも削除する場合は、先に `config.json` の `boardUrl` を `claude.ai` で開いて削除します。残しておけば再導入時に同じ `boardUrl` から復元できます。
2. `claude plugin uninstall your-turn@your-turn` を実行します（不要なら `claude plugin marketplace remove your-turn` も実行します）。
3. 手元の状態を削除します。GitHub・Linear・Slack などの連携先にはプラグイン固有の状態は残りません。
   - `~/.local/state/your-turn/`: ボード写し `board-snapshots/`、判断履歴 `decisions-*.jsonl`、`retro-state.json`、`item-snapshots.json`、`.decisions.lock`、未 push 検知状態 `stop-check/`
   - `~/.local/state/board-guard/`: `board-guard` の排他ロック状態
   - `~/.local/state/stop-log/stop-log.jsonl`: 他ツールのフックとも共有する停止ログ（`your-turn` が出力した行は `hook` が `your-turn:` で始まる行のみ）
   - `~/.local/state/your-turn/` 内の振り返りメモを残してプラグイン状態だけ消すとき:
     ```bash
     rm -rf ~/.config/your-turn ~/.local/state/board-guard ~/.local/state/your-turn/board-snapshots ~/.local/state/your-turn/stop-check ~/.local/state/your-turn/retro-state.json ~/.local/state/your-turn/item-snapshots.json ~/.local/state/your-turn/.decisions.lock && find ~/.local/state/your-turn -maxdepth 1 -name 'decisions-*.jsonl' -delete
     ```
   - 振り返りメモも含めてすべて消すとき:
     ```bash
     rm -rf ~/.config/your-turn ~/.local/state/your-turn ~/.local/state/board-guard
     ```
