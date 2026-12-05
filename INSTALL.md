# YOUR TURN!!! の導入・更新・外し方

[README](README.md) · [English](INSTALL.en.md)

## 前提

- **Claude Code**（デスクトップアプリ推奨。別セッション起動と Artifact ツールを使う。Artifact 非対応環境では会話に出力）
- **GitHub CLI (`gh`)**（PR・GitHub Issues の取得で利用する場合は `gh auth login` 済み）
- **MCP（任意）**: Linear・Slack・Chatwork・Google Calendar 等の MCP（使うものだけ `/your-turn:setup` で選ぶ。連携なしでも動作する）
- **コマンド**: `jq`, `shasum`, `perl`, `python3`
- **任意（`pair` 利用時）**: Codex CLI、Antigravity CLI（`agy`）。別モデル CLI へのコード送信を行わない環境では `/your-turn:setup` で「外部モデル（pair）: 使わない」を選ぶ（実行自体も遮断する場合は `settings.json` の `permissions.deny` で制限可能）

## 入れると作られるもの

| 場所 | 内容 |
|---|---|
| Claude Code Plugin | 11 本のスキル（`your-turn:<スキル>`）とガードレール用フック 3 本（`session-start.sh` / `board-guard.sh` / `skill-nudge.sh`。未キッティング時は無動作、想定外エラー時も作業を止めない fail-open 設計で、セキュリティ境界ではなく誤操作防止用） |
| `~/.config/your-turn/` | `/your-turn:setup` 実行時に `config.json`（フック用設定）と `profile.md`（連携ツール・読む範囲・スキル拡張）を作成 |
| claude.ai | `/your-turn:setup` で自分専用のボード用アーティファクトを作成。**全項目と返信履歴・アーカイブは claude.ai 側の DB に保存されるため、入れ直しや別端末でも同じ `boardUrl` でそのまま復元される** |

## 入れる（Claude Code Plugin・推奨）

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

新しいセッションを開き、**`/your-turn:setup`**（または **「さあやるぞ」**）を実行して初期設定を行います。
自分のローカルクローン（例: `~/sandbox/your-turn`）を直接読ませたい場合は、`marketplace add` の引数にローカルパスを指定するとキャッシュコピーなしで元の作業ツリーがそのまま読まれます（以降の更新もそのクローンでの `git pull` がそのまま反映されます）。

<details>
<summary>旧バージョン（gh skill + settings.json 手動登録）から移行する場合（クリックで展開）</summary>

Plugin 版と旧版のスキル・フックが二重に動くのを防ぐため、Plugin を入れたあと `/your-turn:setup` の案内に従って次を整理します（ボードの URL とクラウド上のデータはそのまま引き継げます）。

1. `~/.claude/settings.json` の `hooks` から、旧版の `board-guard.sh` と `skill-nudge.sh` の行を外す。
2. `~/.claude/skills/` から、旧版の `ryusukeokimatsu/your-turn` 由来のスキルフォルダを削除する。
3. `~/.claude/CLAUDE.md` に旧見本から追記していた節があれば、不要な分を削除する（自前の承認ルールとして残したい節は `/your-turn:setup` で優先規則に指定できます）。

</details>

<details>
<summary>Codex CLI・Antigravity・Agent Skills 単体で使う場合（クリックで展開）</summary>

1. リポジトリをクローンして `skills/*` を個別にリンクするか（既存の別スキルと混ぜないためスキル単位でリンク）、`gh skill install` で導入します。
   - **Codex CLI**: `~/.agents/skills/` に `your-turn/skills/*` をリンクし、常時ルールとして [skills/flow-board/references/stop-rules.md](skills/flow-board/references/stop-rules.md) を参照する（または転記する）よう `~/.codex/AGENTS.md` に記載します。
   - **Antigravity**: `~/.gemini/config/skills/` に `your-turn/skills/*` をリンクし、同様に `~/.gemini/config/AGENTS.md` から [skills/flow-board/references/stop-rules.md](skills/flow-board/references/stop-rules.md) を参照させます。
   - **`gh skill` で個別導入する場合**（既存の同名スキルがある場合は上書き前に確認してください）:
     ```bash
     for s in setup help flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent claude-code --scope user
     done
     ```
2. セッションを開き、`setup` スキルに従って `~/.config/your-turn/config.json` と `profile.md` を作成します。

</details>

## 更新する

```bash
claude plugin update your-turn@your-turn
```

リリースごとに `plugin.json` のバージョンが上がった分を取り込みます。`skills/flow-board/assets/board.html` に画面更新があった場合は、窓口セッションでボードの再公開を行うと新しい画面が反映されます。

## 一時停止・アンインストール

- **一時停止（設定を残したままスキル・フックを止める）**:
  Claude Code 内で `/plugin disable your-turn`（再開は `/plugin enable your-turn`）
- **完全アンインストール**:
  1. クラウド上のボードも削除したい場合は、先に `~/.config/your-turn/config.json` の `boardUrl` を開いて claude.ai 上で削除する（残しておけば再導入時にそのまま復元できる）
  2. `claude plugin uninstall your-turn@your-turn`（必要に応じて `claude plugin marketplace remove your-turn`）
  3. 手元の設定と状態を消す場合は `rm -rf ~/.config/your-turn ~/.local/state/board-guard ~/.local/state/skill-nudge`
