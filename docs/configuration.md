# YOUR TURN!!! 設定

前提環境、作られるファイル、設定キーの仕様と別の導入形態をまとめます。設定キーの既定値と意味はこの文書の「設定キー」が正本です。

## 前提と作られるもの

### 前提環境

- **Claude Code**: 別セッション起動と Artifact ツールを使うためデスクトップアプリを推奨。Artifact 非対応環境では会話への Markdown 出力で動作する
- **必須ツール**: Python 3.9 以上の `python3`, および `gh auth login` で認証済みの `gh` と `git`（config.json で packs.github を false にした場合、`gh` は不要で、`git` は点検しない。`git` が無いと stop-check フックの未 push 検知は働かない）
- **使う連携ごとの前提**: `profile.md` に書いた連携だけに必要で、使わない連携は不要。課題の置き場・連絡ツール・予定ツールは MCP サーバーの接続と本人ログイン、メモと振り返りの置き場はフォルダの用意を、利用者が済ませておく（`setup check` は確かめない）

### 作られるもの

| 場所 | 内容 |
|---|---|
| Claude Code Plugin | スキル群（[skills.md](skills.md)）と `hooks/hooks.json` の同梱フック（[threat-model.md](threat-model.md)） |
| `~/.your-turn/config/` | `/your-turn:setup` 実行時に `config.json` と `profile.md` を作成。個人フック `~/.claude/hooks/` は含まれない（`~/.claude/settings.json` は `setup` で Auto Mode 連携を選んだときのみ差分追加） |
| `claude.ai` | 個人専用のボード用 Artifact。項目・返事履歴・アーカイブは本人の Artifact DB に保存され、再導入や別端末でも同じ `boardUrl` から復元される |
| `~/.your-turn/state/` | 判断履歴・ボード写し・排他ロック・未 push 検知・停止ログなどの内部状態（パス一覧は [uninstall.md](uninstall.md#完全アンインストールする)） |

## 設定キー

設定は `~/.your-turn/config/config.json` と `profile.md` に書きます（`/your-turn:setup` で差分更新するか直接編集します）。

| 対象 | 書く場所 | 既定値 | 設定の書き方 |
|---|---|---|---|
| **連携ツールと読む範囲** | `profile.md` | 接続済みツールから自動選択 | `課題の置き場`・`連絡ツール`・`予定ツール`・`メモの置き場`・`振り返りの置き場` を箇条書きで指定し、使わない項目は `なし` と書く |
| **会話の口調** | `profile.md` の `- 会話の口調:` | 標準文体（注入なし） | `ギャル口調` や任意の口調を書く。未記入・`標準`・`なし` では注入せず、コード・PR・Issue・文書は常に標準文体になる |
| **止まる条件と委任の強さ** | `profile.md` の `- 委任の強さ:` と `- 優先する規則:` | [stop-rules.md](../skills/board/references/stop-rules.md) の 4 条件を既定とし、`標準` | `標準` は 4 条件で止まり draft PR 作成や bot 対応は自動で進める。`慎重` は PR の draft 解除と Issue の状態変更でも確認し、`最小委任` は外部に残る書き込み全般で確認する |
| **聞かずに進めてよい操作** | `profile.md` の `## 優先する規則` 配下の `- 聞かずに進めてよい操作:`（続きは字下げした箇条書き） | なし | 4 条件に当たっても聞かずに進めてよい操作を、操作と範囲（対象のリポジトリ・置き場・条件）が分かる形で 1 行ずつ書く（例: 「自分の個人リポジトリ `owner/notes` の `main` への push」）。操作か範囲が読み取れない行は使われず、当てはまるか迷う操作は 4 条件に戻して聞く。`board brief dispatch` がそのまま依頼文に埋める。この行は AI が自分から聞くのをやめるだけで、Claude Code 本体の設定で止まる操作はボードに来ます |
| **GitHub 連携** | `config.json` の `packs.github` | `true` | `false` で GitHub 収集・PR 操作・`gh` 点検を省略する |
| **証跡 URL 接頭辞** | `config.json` の `evidenceUrlPrefixes` | `[]` | `https://...` の接頭辞配列。補足（`replyNote`）がこの URL のみの返事を、補足メモ付きの返事として扱わない（`outcome` は `adopted_clean` になり、`retro insights` の一覧に出ない） |
| **定型の投稿操作** | `profile.md` の `## 優先する規則` 配下の `- 定型の投稿操作:`（続きは字下げした箇条書き） | なし | 優先規則が AI 実行を許した、手順に定められたリアクション・定型の通知を書く。`board brief dispatch` がそのまま依頼文に埋めて人への投稿の禁止の対象外と書き、`check done` が `定型操作: 済み` の無い反映済み（`release_deploy`）の DONE 項目を出す。無ければどちらも今のまま |
| **同時作業セッション上限** | `profile.md` の `- 同時作業セッション上限:` | `5` | 窓口以外に同時稼働させる作業セッションの上限数。上限到達分は枠が空いてから起動する |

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
<!-- your-turn-defaults: 2 -->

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

### 確認アラートを減らしボードに集約する `autoMode` と `permissions` の例

個別コマンド・ツールの実行可否は Claude Code 本体の `permissions` と `autoMode` が判定します（境界は [threat-model.md](threat-model.md)）。`~/.claude/settings.json` で `"defaultMode": "auto"` と `autoMode.environment` を設定すると（`/your-turn:setup` の推奨選択肢でも設定可）、`permissions.ask` 対象外かつ連続拒否上限に達していない未承認の副作用操作は確認ダイアログではなく分類器の拒否エラーとして Claude に返り、ボードの `TODO` に集約されます。あわせて窓口の読み取り系ツールを `permissions.allow` に入れると巡回時の確認も省けます（副作用のある操作は `permissions.allow` に入れません）。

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

`claude plugin marketplace add ryusukeokimatsu/your-turn` は既定ブランチを追跡します。特定のリリース版に固定する場合は、`~/.claude/settings.json` の `extraKnownMarketplaces` に `ref`（タグ）を指定し、更新時は `ref` を書き換えてから `claude plugin update your-turn@your-turn` を実行します。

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

手元のクローンを直接読み込ませる場合は `claude plugin marketplace add <ローカルパス>` を実行します。

### Codex CLI・Antigravity・Agent Skills 単体利用

1. リポジトリをクローンして `skills/*` をリンクするか、`gh skill install` で導入します。
   - **Codex CLI**: `~/.agents/skills/` に `your-turn/skills/*` をリンクし、`~/.codex/AGENTS.md` から [stop-rules.md](../skills/board/references/stop-rules.md) と [records.md](../skills/board/references/records.md) を参照させる
   - **Antigravity**: `~/.gemini/config/skills/` に `your-turn/skills/*` をリンクし、`~/.gemini/config/AGENTS.md` から同じ 2 ファイルを参照させる
   - **`gh skill` で導入する**: `--agent` には対象エージェント（`claude-code` や `codex` など）を指定する。`gh skill` はスキルファイルのみを配置し `scripts/yt.py` と同梱フックを含まないため、`setup` や `board` / `retro` のスクリプトを使う場合は手元のクローンも残して併用する
     ```bash
     for s in setup help board work retro review; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent <対象エージェント> --scope user
     done
     ```
2. 新しいセッションで `setup` スキルを実行して `config.json` と `profile.md` を作成します。単体利用ではプラグイン同梱フックは動作しません。
