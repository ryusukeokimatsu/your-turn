# YOUR TURN!!! 設定

## 前提と作られるもの

### 前提環境

- **Claude Code**: デスクトップアプリを推奨します（別セッションの起動と Artifact を使うため）。Artifact が使えない環境では、会話に Markdown で出力します。
- **必須ツール**: `python3`（3.9 以上）、`git`、`gh auth login` で認証済みの `gh`。GitHub 連携を切ると gh は不要です。
- **連携ツール**: `profile.md` に書いた連携だけ、MCP サーバーの接続とログインを済ませておきます。

### 作られるもの

| 場所 | 内容 |
|---|---|
| Claude Code Plugin | スキル（`board`・`setup`・`retro`）と同梱フック（[threat-model.md](threat-model.md)） |
| `~/.your-turn/config/` | `config.json` と `profile.md` |
| `claude.ai` | 個人専用のボード（Artifact）。項目と返事は Artifact 側に保存され、同じ `boardUrl` で別の端末からも開けます |
| `~/.your-turn/state/` | 判断履歴などの内部状態 |
| `~/.claude/settings.json` | `setup` で Auto Mode 連携を選んだときだけ、差分を追加します |

## 設定キー

`~/.your-turn/config/` の `config.json` と `profile.md` に書きます。`/your-turn:setup` で更新するか、直接編集します。

| 対象 | 書く場所 | 既定値 | 書き方 |
|---|---|---|---|
| 連携ツールと読む範囲 | `profile.md` | 接続済みのツールから自動選択 | `課題の置き場`・`連絡ツール`・`予定ツール`・`メモの置き場`・`振り返りの置き場` を書く。使わない項目は `なし` |
| 委任の強さ | `profile.md` の `- 委任の強さ:` | `標準` | `標準` は [4 条件](../skills/board/references/stop-rules.md) で止まる。`慎重` は PR の draft 解除と Issue の状態変更でも聞く。`最小委任` は外部に残る書き込み全般で聞く |
| 優先する規則 | `profile.md` の `- 優先する規則:` | なし | 4 条件に重ねる個人の決まり、またはその置き場を書く |
| 聞かずに進めてよい操作 | `profile.md` の `## 優先する規則` に書く `- 聞かずに進めてよい操作:` と、字下げした箇条書き | なし | 4 条件に当たっても聞かずに進める操作を、操作と範囲が分かる 1 行で書く。この行は AI が自分から聞くのをやめるだけで、Claude Code 本体の設定で止まる操作はボードに来ます |
| 同時作業セッション上限 | `profile.md` の `- 同時作業セッション上限:` | `5` | 同時に動かす作業セッションの数 |
| 作業の進め方 | `profile.md` の `- 作業の進め方:` | なし | 作業セッションに使わせるスキルや手順の名前。窓口が依頼文に書く |
| GitHub 連携 | `config.json` の `packs.github` | `true` | `false` で GitHub の収集と PR 操作を止める |

### 設定ファイルの最小例

`~/.your-turn/config/config.json`:

```json
{
  "boardUrl": "https://claude.ai/code/artifact/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
}
```

`~/.your-turn/config/profile.md`:

```markdown
# YOUR TURN!!! 運用プロフィール

## ボードと連携ツール
- ボード: `config.json` の `boardUrl`
- 課題の置き場: Linear、GitHub Issues
- 連絡ツール: Slack
- 予定ツール: Google Calendar
- メモの置き場: `~/notes`
- 振り返りの置き場: `~/notes/retro`

## 優先する規則
- 委任の強さ: 標準
- 優先する規則: `~/.claude/CLAUDE.md` の「範囲と承認」を `stop-rules.md` に重ねる
- 聞かずに進めてよい操作:
  - 自分の個人リポジトリ `owner/notes` の `main` への push

## その他の個人運用
- なし
```

### 確認をボードに集める `autoMode` と `permissions` の例

コマンドやツールを実行してよいかは、Claude Code 本体の `permissions` と `autoMode` が決めます。`~/.claude/settings.json` に下の設定を足すと、承認の無い操作は確認ダイアログではなく拒否として AI に返り、AI がボードの `TODO` に載せます（`/your-turn:setup` でも設定できます）。窓口が使う読み取りのツールを `permissions.allow` に入れると、巡回中の確認も減ります。

```json
{
  "permissions": {
    "defaultMode": "auto",
    "allow": [
      "Read(~/.your-turn/config/**)",
      "mcp__claude-code-remote__list_sessions",
      "mcp__claude-code-remote__get_session",
      "mcp__claude-code-remote__subscribe_pr_activity",
      "mcp__claude-code-remote__watch_url"
    ]
  },
  "autoMode": {
    "environment": [
      "$defaults",
      "**YOUR TURN!!! board**: Personal decision board managed by the your-turn plugin. Only the human user in the browser UI can write reply, replyNote, repliedAt, replies, and undoneReplies in the board DB (enforced by PreToolUse board-guard). An unhandled human reply read from the board DB via Artifact(action: \"read_db\") whose state and askVersion match the current target and whose replyNote contains no hold, question, or condition-change instruction establishes verified user consent for the specific target and choice shown on that board item."
    ]
  }
}
```

### 版を固定して入れる

`claude plugin marketplace add` は既定ブランチを追います。リリース版に固定するときは、`~/.claude/settings.json` の `extraKnownMarketplaces` に `ref`（タグ）を書きます。更新するときは `ref` を書き換えて `claude plugin update your-turn@your-turn` を実行します。

```json
{
  "extraKnownMarketplaces": {
    "your-turn": {
      "source": { "source": "github", "repo": "ryusukeokimatsu/your-turn", "ref": "vX.Y.Z" }
    }
  }
}
```

## 別の形での導入

### ローカルクローンからの読み込み

`claude plugin marketplace add <ローカルパス>` を実行します。

### Codex CLI・Antigravity・Agent Skills 単体利用

スキルだけを使う形です。同梱フックは動きません。

1. リポジトリをクローンして `skills/*` をリンクし、エージェントの `AGENTS.md` から [stop-rules.md](../skills/board/references/stop-rules.md) を参照させます。
   - **Codex CLI**: リンク先は `~/.agents/skills/`、`AGENTS.md` は `~/.codex/AGENTS.md`
   - **Antigravity**: リンク先は `~/.gemini/config/skills/`、`AGENTS.md` は `~/.gemini/config/AGENTS.md`
   - **`gh skill`**: 下のコマンドでも入れられます。スキルのファイルだけが入るので、`scripts/yt.py` を使うスキルのためにクローンも残します。
     ```bash
     for s in setup board retro; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent <対象エージェント> --scope user
     done
     ```
2. 新しいセッションで `setup` スキルを実行します。

## 更新・持ち出し・外し方

### 更新する

```bash
claude plugin update your-turn@your-turn
```

ボードのページが新しくなった版では、次に窓口でボードを更新したとき（「さあやるぞ」「更新して」）に、同じ URL のままページが差し替わります。項目と返事は残ります。

### 返事履歴を持ち出す

ボードを消す前に手元へ残すときは、ボードの `items` と `archive` を `read_db`（`out_dir` 指定）で書き出して保存し、判断履歴もコピーします。

```bash
mkdir -p ~/your-turn-backup && cp -R <itemsフォルダ> <archiveフォルダ> ~/your-turn-backup/
python3 -B <your-turnのパス>/scripts/yt.py retro insights --board <itemsフォルダ> --board <archiveフォルダ> >/dev/null
cp ~/.your-turn/state/decisions-*.jsonl ~/your-turn-backup/
```

### 一時停止する

`/plugin disable your-turn` で、設定とボードを残したままスキルとフックが止まります（再開は `/plugin enable your-turn`）。`setup` で `~/.claude/settings.json` の `autoMode.environment` に `**YOUR TURN!!! board**` の行を足していたときは、止めている間はその行も外します。

### 完全アンインストールする

1. ボードも消すときは、`config.json` の `boardUrl` を `claude.ai` で開いて削除します。残しておけば、入れ直したときに同じボードを使えます。
2. `claude plugin uninstall your-turn@your-turn` を実行します（marketplace も外すときは `claude plugin marketplace remove your-turn`）。`setup` が `~/.claude/settings.json` に足した `**YOUR TURN!!! board**` の行と `"defaultMode": "auto"` を元に戻します。
3. 手元の設定と状態を消します。`~/.your-turn/` に振り返りのメモを置いているときは、先に退避します。GitHub・Linear・Slack などの連携先には何も残りません。
   ```bash
   rm -rf ~/.your-turn
   ```

## 困ったとき

### 既存のフックがボードの操作を止める

`Artifact`・`Bash`・`mcp__*` を `deny` や承認要求で止める既存のフックがあると、ボードの読み書きが止まることがあります。`/your-turn:setup` が干渉候補を示します。

### プラグインの更新後に `Plugin directory does not exist` で止まる

更新で古い版のフォルダが消えると、古い版を読み込んだままのセッションはフックを実行できずに止まります。そのセッションは続けず、新しいセッションを立て直してください（作業セッションは [dispatch.md](../skills/board/playbooks/dispatch.md) の「やり直すとき」、窓口は [switch.md](../skills/board/playbooks/switch.md)）。

### 自己点検を手で回す

`yt.py setup check` は、必須ツール・設定ファイル・ボード URL の形式を確かめ、`[NG]` と `[WARN]` の行に直し方を出します。`/your-turn:setup` の最後に実行されます。手動では次のとおりです。

```bash
python3 -B <your-turnのパス>/scripts/yt.py setup check
```
