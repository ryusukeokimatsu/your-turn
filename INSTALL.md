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

## カスタマイズ（拡張・差し替え）

Plugin 本体のファイルを書き換える必要はありません（本体を編集すると `claude plugin update` で上書きされます）。個人やチームの好み・既存ルールはすべて **`~/.config/your-turn/config.json`**（フック用）と **`~/.config/your-turn/profile.md`**（AI・人間用）に重ねて持ちます。

一番簡単な方法は、Claude Code で **`/your-turn:setup`** を実行して変えたい点（「会話の口調を変えたい」「自前の執筆ガイドラインも併用したい」「外部モデル `pair` を無効にしたい」など）を伝えることです。既存の設定がある場合は、変更した項目だけを差分更新し、すでにある個人拡張はそのまま保たれます。手や dotfiles で直接書く場合は、次の 6 つを指定できます。

| 変えられる対象 | 書く場所 | 既定の挙動 | 拡張（`extend`）・差し替え（`replace`）の書き方 |
|---|---|---|---|
| **連携ツールと読む範囲** | `profile.md` | 導入時に接続済みツールから選択 | `課題の置き場`・`連絡ツール`（読む範囲の足し引き含む）・`予定ツール`・`メモの置き場`・`振り返りの置き場` を箇条書きで指定（不要なら `なし`） |
| **会話の口調** | `profile.md` の `- 会話の口調:` | 標準文体のまま（口調の注入なし） | **ギャル口調**: `ギャル口調`（条件を足す場合は `ギャル口調（絵文字は控えめ）` 等。コード・PR・Issue・文書等は標準文体）<br>**カスタム**: 好みの口調を記載<br>**標準・無効化（注入なし / `CLAUDE.md` に委ねる）**: 未記入、`標準`、または `なし`（`off`） |
| **止まる条件（承認ルール）** | `profile.md` の `- 優先する規則:` | [stop-rules.md](skills/flow-board/references/stop-rules.md)（4 条件のみ停止） | `~/.claude/CLAUDE.md` の「範囲と承認」を優先、のように自分のルールファイルと節名を指定 |
| **スキルの基準（`writing`・`principles`・`pair`）** | `config.json` の `requiredSkills` ＋ `profile.md` | 同梱の `writing`・`principles`（設計・実装の原則）・`pair` を編集・実行前に読ませる | **拡張（併用）**: `"requiredSkills": {"writing": ["your-turn:writing", "my-plugin:style"]}` のように実在スキル名（Plugin は `<plugin>:<skill>`、個人スキル `~/.claude/skills/` 等は `<name>`）を並べ、Markdown フォルダパス（`~/dotfiles/...`）は `profile.md` 側に記載<br>**差し替え**: `"requiredSkills": {"principles": ["my-principles"]}` のように自前スキルだけを指定（`[]` でフックの促しを無効化。ただし外部 CLI 禁止時は `pair` を `[]` にしない） |
| **外部モデル連携（`pair`）** | `profile.md` の `- 外部モデル（pair）:` | 未指定時は別会社の CLI に自動送信せず、単独または同一環境のサブエージェントで行う（会話で明示指定したときを除く） | Codex・Gemini（`agy`）を呼ぶ場合は `使う` を明記（リポジトリ・言語別の `agy` 許可 JSON があればパスも併記）。社内規定等で禁じる場合は `使わない` を明記 |
| **撤回判定ウィンドウ（`flow-retro`）** | `profile.md` の `- 撤回判定ウィンドウ:` | 採用された推奨への撤回（手戻り）チェックを返事から **7 日** 以内で判定（仕組み・方針の変更は変更ごとの個別の計測日で判定） | `14日` のように日数を記載 |

<details>
<summary>設定ファイルの最小例（クリックで展開）</summary>

`~/.config/your-turn/config.json`（Artifact を使わない環境や未作成時は `"boardUrl": ""` にする。`requiredSkills` に指定できるキーは `writing`・`principles`・`pair` の 3 つのみで、既定のままなら省略可）:

```json
{
  "boardUrl": "https://claude.ai/code/artifact/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
  "requiredSkills": {
    "writing": ["your-turn:writing", "natural-japanese:natural-japanese"]
  }
}
```

`~/.config/your-turn/profile.md`:

```markdown
# YOUR TURN!!! 運用プロフィール

## 使うツールと読む範囲
- ボード: `config.json` の `boardUrl`
- 課題の置き場: Linear、GitHub Issues
- 連絡ツール: Slack（自分宛てメンション、DM、自分が発言・開始したスレッド、担当 Issue・PR にリンクされたスレッド）
- 予定ツール: Google Calendar（今日の予定）
- メモの置き場: `~/notes`
- 振り返りの置き場: `~/notes/retro`

## スキルの拡張・優先する規則
- 会話の口調: 標準
- 優先する規則: `~/.claude/CLAUDE.md` の「範囲と承認」を `stop-rules.md` より優先する
- スキルの拡張・差し替え: `writing` で `~/dotfiles/writing-guidelines/` もあわせて読む
- 外部モデル（pair）: 使う（Go リポジトリで `agy` を呼ぶときは `--settings` に `~/dotfiles/agy-build-go.json` を渡す）
```

</details>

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
2. セッションを開き、`setup` スキルに従って `~/.config/your-turn/config.json` と `profile.md` を作成します（Plugin を使わない単体導入では `session-start.sh`・`board-guard.sh`・`skill-nudge.sh` のフックは自動実行されないため、必要に応じて `AGENTS.md` 等から直接参照してください）。

</details>

## 更新する

```bash
claude plugin update your-turn@your-turn
```

リリースごとに `plugin.json` のバージョンが上がった分を取り込みます。`skills/flow-board/assets/board.html` に画面更新があった場合は、窓口セッションでボードの再公開を行うと新しい画面が反映されます。v2.5.0 / v2.5.1 から更新した場合、`profile.md` で口調が未指定または `既定` 単体の環境は更新直後から標準文体に戻り（`既定（ギャル口調）` や追加条件を書いている環境は維持）、更新後に `/your-turn:setup` を実行すると既存の既定口調利用者へ一度だけ継続か標準文体かを確認します。

## 一時停止・アンインストール

- **一時停止（設定を残したままスキル・フックを止める）**:
  Claude Code 内で `/plugin disable your-turn`（再開は `/plugin enable your-turn`）
- **完全アンインストール**:
  1. クラウド上のボードも削除したい場合は、先に `~/.config/your-turn/config.json` の `boardUrl` を開いて claude.ai 上で削除する（残しておけば再導入時にそのまま復元できる）
  2. `claude plugin uninstall your-turn@your-turn`（必要に応じて `claude plugin marketplace remove your-turn`）
  3. 手元の設定と状態を消す場合は `rm -rf ~/.config/your-turn ~/.local/state/board-guard ~/.local/state/skill-nudge`
