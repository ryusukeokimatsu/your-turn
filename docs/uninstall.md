# YOUR TURN!!! 更新・持ち出し・外し方

## 更新する

```bash
claude plugin update your-turn@your-turn
```

`skills/board/assets/board.html` が更新された版では、次に窓口セッションでボードを更新する回（「さあやるぞ」「更新して」、または `/your-turn:setup` の再実行）で既存の `boardUrl` の Artifact HTML が capabilities `{"db": {}, "user": {}, "room": {}}` のまま自動で in-place `update` されます。URL と保存済みの項目はそのまま残ります。

## 返事履歴を持ち出す

`read_db` の `out_dir` で書き出した `items`・`archive` フォルダから、返事履歴を `replies.jsonl` に書き出せます。返事本文を含むため公開リポジトリの外に保存してください。クラウド上のボードを消す場合は先に書き出します。個人フック `~/.claude/hooks/` と `settings.json` の `hooks` は含まれません。

```bash
python3 -B <your-turnのパス>/scripts/yt.py retro collect --replies-only --board <itemsフォルダ> --board <archiveフォルダ> --out ~/your-turn-replies
```

## 一時停止する

設定とボードを残したままスキルとフックを止めるには、Claude Code で `/plugin disable your-turn` を実行します（再開は `/plugin enable your-turn`）。`setup` で `~/.claude/settings.json` の `autoMode.environment` に `**YOUR TURN!!! board**` の行を追加していた場合は、停止中は `board-guard` も止まるため必要に応じてその行も外します。

## 完全アンインストールする

1. クラウド上のボードも消す場合は、`config.json` の `boardUrl` を `claude.ai` で開いて削除します（残しておけば再導入時に復元できます）。
2. `claude plugin uninstall your-turn@your-turn` を実行します（不要なら `claude plugin marketplace remove your-turn` も実行します）。`setup` で `~/.claude/settings.json` に `autoMode.environment` の `**YOUR TURN!!! board**` 行（および `permissions.defaultMode: "auto"`）を追加していた場合は、`~/.claude/settings.json` から該当箇所を削除・復元します。
3. 手元の設定と状態を削除します。GitHub・Linear・Slack などの連携先にプラグイン固有のデータは残りません。
   - `~/.config/your-turn/`: `config.json` と `profile.md`
   - `~/.local/state/your-turn/`: ボード写しと `board-guard` 排他ロック（`board-snapshots/`）、判断履歴（`decisions-*.jsonl`）、`retro-state.json`、`item-snapshots.json`、`.decisions.lock`、未 push 検知状態（`stop-check/`）
   - `~/.local/state/board-guard/`: `path-guard` が保護対象に含める予備の状態パス（存在する場合のみ削除）
   - `~/.local/state/stop-log/stop-log.jsonl`: 他ツールのフックとも共有する停止ログ（`your-turn:` で始まる行のみ本プラグインの出力）
   - `~/.local/state/your-turn/` 内に置いた振り返りメモを残して状態だけ消すとき:
     ```bash
     rm -rf ~/.config/your-turn ~/.local/state/board-guard ~/.local/state/your-turn/board-snapshots ~/.local/state/your-turn/stop-check ~/.local/state/your-turn/retro-state.json ~/.local/state/your-turn/item-snapshots.json ~/.local/state/your-turn/.decisions.lock && find ~/.local/state/your-turn -maxdepth 1 -name 'decisions-*.jsonl' -delete
     ```
   - 振り返りメモも含めてすべて消すとき:
     ```bash
     rm -rf ~/.config/your-turn ~/.local/state/your-turn ~/.local/state/board-guard
     ```
