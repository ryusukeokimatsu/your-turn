# YOUR TURN!!! 設定

## 前提と作られるもの

### 前提環境

- **Claude Code**: デスクトップアプリを推奨します（別セッションの起動と Artifact を使うため）。Artifact が使えない環境では、会話に Markdown で出力します。
- **必須ツール**: `python3`（3.9 以上）、`git`、`gh auth login` で認証済みの `gh`。GitHub 連携を切ると gh は不要です。
- **連携ツール**: `profile.md` に書いた連携だけ、MCP サーバーの接続とログインを済ませておきます。

### 作られるもの

| 場所 | 内容 |
|---|---|
| Claude Code Plugin | スキル（[skills.md](skills.md)）と同梱フック（[threat-model.md](threat-model.md)） |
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
| 定型の投稿操作 | `profile.md` の `## 優先する規則` に書く `- 定型の投稿操作:` と、字下げした箇条書き | なし | 手順で決まっているリアクションや定型の通知を書くと、承認を待たずに行う |
| 会話の口調 | `profile.md` の `- 会話の口調:` | 標準 | 好みの口調を書く。コード・PR・Issue・文書は常に標準の文体 |
| 同時作業セッション上限 | `profile.md` の `- 同時作業セッション上限:` | `5` | 同時に動かす作業セッションの数 |
| GitHub 連携 | `config.json` の `packs.github` | `true` | `false` で GitHub の収集と PR 操作を止める |
| 証跡 URL 接頭辞 | `config.json` の `evidenceUrlPrefixes` | `[]` | 補足メモがこの接頭辞の URL だけの返事は、振り返りの一覧に出さない |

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
- 会話の口調: 標準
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

1. リポジトリをクローンして `skills/*` をリンクし、エージェントの `AGENTS.md` から [stop-rules.md](../skills/board/references/stop-rules.md) と [records.md](../skills/board/references/records.md) を参照させます。
   - **Codex CLI**: リンク先は `~/.agents/skills/`、`AGENTS.md` は `~/.codex/AGENTS.md`
   - **Antigravity**: リンク先は `~/.gemini/config/skills/`、`AGENTS.md` は `~/.gemini/config/AGENTS.md`
   - **`gh skill`**: 下のコマンドでも入れられます。スキルのファイルだけが入るので、`scripts/yt.py` を使うスキルのためにクローンも残します。
     ```bash
     for s in setup help board work retro review; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent <対象エージェント> --scope user
     done
     ```
2. 新しいセッションで `setup` スキルを実行します。
