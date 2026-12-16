# YOUR TURN!!! 更新・持ち出し・外し方

## 更新する

```bash
claude plugin update your-turn@your-turn
```

`skills/board/assets/board.html` が変わった版では、窓口セッションで既存の `boardUrl` の Artifact の HTML を上書き更新（`update`）します。URL と保存済みの項目は残ります。REPLIED の「Send to Claude」ボタンを使うには、capabilities を `{"db": {}, "user": {}, "room": {}}` にして更新します。

## 返事履歴を持ち出す

`read_db` の `out_dir` で書き出した `items`・`archive` フォルダから、生の返事履歴を `replies.jsonl` として保存できます。返事の本文を含むため公開リポジトリの外に置き、クラウド上のボードを消すときは先に実行します。期間を絞るときは `--since YYYY-MM-DD` を付けます。個人フック `~/.claude/hooks/` と `settings.json` の `hooks` は含まれません。

```bash
python3 -B <your-turnのパス>/scripts/yt.py retro collect --replies-only --board <itemsフォルダ> --board <archiveフォルダ> --out ~/your-turn-replies
```

## 一時停止する

設定とボードを残したままスキルとフックを止めるときは、Claude Code で `/plugin disable your-turn` を実行します。再開は `/plugin enable your-turn` です。

## 完全アンインストールする

1. クラウド上のボードも消すときは、先に `config.json` の `boardUrl` を `claude.ai` で開いて削除します。消さなければ、再導入したときに同じ `boardUrl` から復元できます。
2. `claude plugin uninstall your-turn@your-turn` を実行します。不要なら `claude plugin marketplace remove your-turn` も実行します。
3. 手元の状態を消します。GitHub・Linear・Slack などの発生源には、プラグイン固有の設定や状態は残りません。
   - `~/.local/state/your-turn/` には、承認記録・ボードの写し・判断履歴 `decisions-*.jsonl`・`retro-state.json`・`item-snapshots.json`・`stop-check/` が入ります。
   - `~/.local/state/stop-log/stop-log.jsonl` はほかのツールのフックと共有する置き場です。`your-turn` の行は `hook` が `your-turn:` で始まる行だけなので、ファイルごと消さずにその行だけを消します。
   - 振り返りの文書を `~/.local/state/your-turn/retro/` などに残すとき:
     ```bash
     rm -rf ~/.config/your-turn ~/.local/state/board-guard ~/.local/state/your-turn/approvals ~/.local/state/your-turn/board-snapshots ~/.local/state/your-turn/stop-check ~/.local/state/your-turn/retro-state.json ~/.local/state/your-turn/item-snapshots.json ~/.local/state/your-turn/.decisions.lock && find ~/.local/state/your-turn -maxdepth 1 -name 'decisions-*.jsonl' -delete
     ```
   - 振り返りの文書も含めて消すとき:
     ```bash
     rm -rf ~/.config/your-turn ~/.local/state/your-turn ~/.local/state/board-guard
     ```
   - `stop-log.jsonl` から `your-turn` の行だけを消すとき:
     ```bash
     f=~/.local/state/stop-log/stop-log.jsonl; [ -f "$f" ] && grep -v '"hook": *"your-turn:' "$f" >"$f.tmp"; [ -f "$f.tmp" ] && mv "$f.tmp" "$f"
     ```
