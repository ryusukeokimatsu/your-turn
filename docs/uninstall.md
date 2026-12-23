# YOUR TURN!!! 更新・持ち出し・外し方

## 更新する

```bash
claude plugin update your-turn@your-turn
```

v5.x 以前から v6.0.0 以降へ更新する場合は、設定と内部状態の置き場が `~/.your-turn/` 配下（`config/` と `state/`）に集約されているため、[CHANGELOG.md](../CHANGELOG.md) の `6.0.0` 節の手順に沿って旧設定・状態を移動してください。`skills/board/assets/board.html` が更新された版では、次に窓口セッションでボードを更新する回（「さあやるぞ」「更新して」、または `/your-turn:setup` の再実行）で既存の `boardUrl` の Artifact HTML が capabilities `{"db": {}, "user": {}, "room": {}}` のまま自動で in-place `update` されます。URL と保存済みの項目はそのまま残ります。

## 返事履歴を持ち出す

クラウド上のボード（`items`・`archive`）を消す前に全項目・全返事を欠落なく手元へ残す場合は、`read_db`（`out_dir` 指定）で書き出した `items`・`archive` フォルダの JSON 原本ごと公開リポジトリの外へ保存し、あわせて `retro insights --board` で未同期分を反映した判断履歴（`~/.your-turn/state/decisions-*.jsonl`、`済んだ` / `Already done` 以外の集計用履歴）もコピーしてください。個人フック `~/.claude/hooks/` と `settings.json` の `hooks` は含まれません。

```bash
mkdir -p ~/your-turn-backup && cp -R <itemsフォルダ> <archiveフォルダ> ~/your-turn-backup/
python3 -B <your-turnのパス>/scripts/yt.py retro insights --board <itemsフォルダ> --board <archiveフォルダ> >/dev/null
cp ~/.your-turn/state/decisions-*.jsonl ~/your-turn-backup/
```

## 一時停止する

設定とボードを残したままスキルとフックを止めるには、Claude Code で `/plugin disable your-turn` を実行します（再開は `/plugin enable your-turn`）。`setup` で `~/.claude/settings.json` の `autoMode.environment` に `**YOUR TURN!!! board**` の行を追加していた場合は、停止中は `board-guard` も止まるため必要に応じてその行も外します。

## 完全アンインストールする

1. クラウド上のボードも消す場合は、`config.json` の `boardUrl` を `claude.ai` で開いて削除します（残しておけば再導入時に復元できます）。
2. `claude plugin uninstall your-turn@your-turn` を実行します（不要なら `claude plugin marketplace remove your-turn` も実行します）。`setup` で `~/.claude/settings.json` に `autoMode.environment` の `**YOUR TURN!!! board**` 行（および `permissions.defaultMode: "auto"`）を追加していた場合は、`~/.claude/settings.json` から該当箇所を削除・復元します。
3. 手元の設定と状態を削除します。GitHub・Linear・Slack などの連携先にプラグイン固有のデータは残りません。
   - `~/.your-turn/config/`: `config.json` と `profile.md`
   - `~/.your-turn/state/`: ボード写しと `board-guard` 排他ロック（`board-snapshots/`）、判断履歴（`decisions-*.jsonl`）、`retro-state.json`、`item-snapshots.json`、`.decisions.lock`、未 push 検知状態（`stop-check/`）、停止ログ（`stop-log.jsonl`）、窓口のセッション ID（`hub.json`）
   - `~/.your-turn/` 配下（`retro/` や `state/retro/` など）に置いた振り返りメモを残して設定と内部状態だけ消すとき:
     ```bash
     rm -rf ~/.your-turn/config ~/.your-turn/state/board-snapshots ~/.your-turn/state/stop-check ~/.your-turn/state/retro-state.json ~/.your-turn/state/item-snapshots.json ~/.your-turn/state/.decisions.lock ~/.your-turn/state/stop-log.jsonl ~/.your-turn/state/hub.json && find ~/.your-turn/state -maxdepth 1 -name 'decisions-*.jsonl' -delete
     ```
   - 設定・内部状態・メモも含めてすべて消すとき:
     ```bash
     rm -rf ~/.your-turn
     ```
