# YOUR TURN!!! 参照ガイド：外し方

[English](uninstall.en.md)

プラグインの更新、較正資産と返事履歴のローカル持ち出し・復元、一時停止、および完全アンインストールの手順です。

## 更新する

```bash
claude plugin update your-turn@your-turn
```

リリースごとに `plugin.json` のバージョンが上がった分を取り込みます。`skills/flow-board/assets/board.html` に画面更新があった場合は、窓口セッションでボードの再公開を行うと新しい画面が反映されます。

## 較正資産と返事履歴を持ち出す・復元する

育ったルール一式と採用率・撤回率の推移は `claude.ai` の Artifact に閉じ込められず、ローカルファイルとしていつでも持ち出せます。

- **有効なルール束のスナップショットと復元**: `~/.config/your-turn/`・参照されている個人スキル差分・リポジトリの `.your-turn/` を SHA-256 マニフェスト付きの束として保存・復元します。個人フック `~/.claude/hooks/` や `settings.json` の `hooks` 設定、および生の返事履歴は含まれません。公開リポジトリに置く場合は `--redact-url` で `boardUrl` を空にします。
  ```bash
  python3 <your-turnのパス>/skills/flow-retro/scripts/calibration.py snapshot --out ~/dotfiles/your-turn-bundle
  python3 <your-turnのパス>/skills/flow-retro/scripts/calibration.py restore --bundle ~/dotfiles/your-turn-bundle
  ```
- **較正ダイジェスト**: `/your-turn:flow-retro` を回すたびに、種類別・証明の階段別の採用率と撤回率の推移と、撤回の原因ごとの件数だけを記録した `calibration-digest.json` と `calibration-digest.md` が振り返りの置き場に残ります。
- **生の返事履歴の書き出し**: `read_db` の `out_dir` で書き出した `items`・`archive` フォルダから `replies.jsonl` を手元に保存します。返事本文を含むため公開リポジトリの外に保存し、クラウド上のボードを削除する場合は削除前に実行します。期間を絞る場合は `--since YYYY-MM-DD` を付けます。
  ```bash
  python3 <your-turnのパス>/skills/flow-retro/scripts/collect.py --replies-only --board <itemsフォルダ> --board <archiveフォルダ> --out ~/your-turn-replies
  ```

## 一時停止する

設定とクラウド上のボードを残したままスキルとフックだけを止める場合は、Claude Code 内で `/plugin disable your-turn` を実行します。再開は `/plugin enable your-turn` です。

## 完全アンインストールする

1. クラウド上のボードも削除する場合は、先に `~/.config/your-turn/config.json` の `boardUrl` を `claude.ai` で開いて削除します。削除しない場合は再導入時に同じ `boardUrl` から復元でき、削除しても書き出し済みのルール束と `calibration-digest.*` は手元に残ります。
2. `claude plugin uninstall your-turn@your-turn` を実行し、不要であれば `claude plugin marketplace remove your-turn` も実行します。
3. ローカル状態もすべて消す場合は `rm -rf ~/.config/your-turn ~/.local/state/your-turn ~/.local/state/board-guard ~/.local/state/skill-nudge` を実行します。GitHub・Linear・Slack などの発生源にはプラグイン固有の設定や常駐状態は一切残りません。
