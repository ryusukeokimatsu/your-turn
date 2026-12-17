# YOUR TURN!!! 設定

前提環境、作られるもの、設定キー、別の形での導入をまとめます。設定キーの既定値と意味は、この文書の「設定キー」の表が正本です。

## 前提と作られるもの

### 前提環境

- **Claude Code**: 別セッション起動と Artifact ツールを使うためデスクトップアプリを推奨。Artifact 非対応環境では会話への Markdown 出力で動作する
- **必須ツール**: `python3`, および `gh auth login` で認証済みの `gh` と `git`（config.json で packs.github を false にした場合は `gh`・`git` とも不要）
- **使う連携ごとの前提**: `profile.md` で有効にした連携についてのみ必要となり、使わない連携は不要
  - **MCP 連携**: `Linear`, `Jira`, `Notion`, `Slack`, `Chatwork`, `Discord`, `Teams`, `Google Calendar`, `Outlook` のうち使うものの MCP サーバー接続と本人ログイン
  - **外部モデル CLI**: 外部モデル連携を有効にしたとき（下の「任意機能パック」）だけ、`codex` または `agy` と本人ログインが必要。`~/.claude/settings.json` の `permissions.deny` でも遮断できる
  - **ローカルの置き場**: `profile.md` で `なし` 以外を指定した場合のみ、`メモの置き場` と `振り返りの置き場` のフォルダが必要

### 作られるもの

| 場所 | 内容 |
|---|---|
| Claude Code Plugin | スキル群と、`hooks/hooks.json` に登録したフック（`scripts/yt.py hook` の `session-start`・`board-guard`・`stop-gate`・`path-guard`・`stop-gate-post`・`stop-gate-failure`・`stop-check`） |
| `~/.config/your-turn/` | `/your-turn:setup` 実行時に `config.json` と `profile.md` を作成。個人フック `~/.claude/hooks/` などの設定は含まれない |
| `claude.ai` | 自分専用のボード用 Artifact。全項目・返事履歴・アーカイブは本人の Artifact DB に保存され、再導入や別端末でも同じ `boardUrl` から復元される |
| `~/.local/state/` | 判断履歴・承認記録などの手元の状態（一覧は [uninstall.md](uninstall.md#完全アンインストールする)） |

## 設定キー

プラグイン本体は更新で上書きされるため編集せず、`~/.config/your-turn/config.json` と `profile.md` に書きます。`/your-turn:setup` で更新するか、ファイルを直接編集します。

| 対象 | 書く場所 | 既定値 | 設定の書き方 |
|---|---|---|---|
| **連携ツールと読む範囲** | `profile.md` | 接続済みツールから自動選択（連絡ツールの新規収集は直近 3 日、3 日超空き時は前回収集以降） | `課題の置き場`・`連絡ツール`（対象範囲や収集日数の上書きも可）・`予定ツール`・`メモの置き場`・`振り返りの置き場` を箇条書きで指定し、使わない項目は `なし` と書く |
| **会話の口調** | `profile.md` の `- 会話の口調:` | 標準文体で注入なし | `ギャル口調` や好みの口調を記載する。未記入・`標準`・`なし` では口調を注入しない。コード・PR・Issue・文書は常に標準文体になる |
| **止まる条件と委任の強さ** | `profile.md` の `- 委任の強さ:` と `- 優先する規則:` | [stop-rules.md](../skills/board/references/stop-rules.md) を下限とし、`委任の強さ` は `標準` | `標準` は 4 条件で止まり、draft PR の作成や bot のレビュー対応は聞かずに進める。`慎重` は加えて PR の draft 解除と Issue の状態変更でも確認する。`最小委任` は加えてブランチへの push・draft PR の作成・bot スレッドへの返信など外部に残る書き込みをすべて確認する。どれを選んでも下限は緩まない。`優先する規則` には自分のルールファイルと節名を追加の制約として書く |
| **スキルの基準** | `config.json` の `requiredSkills` と `profile.md` | 同梱の `principles`・`pair` を読ませる | 併用は `["your-turn:principles", "my-plugin:principles"]` のように実在スキル名を並べて追加フォルダを `profile.md` に書く。差し替えは自前スキル名のみを指定し、外部 CLI を禁止する環境では `pair` を空配列にしない |
| **任意機能パック** | `config.json` の `packs`（`github`・`pair`） | `github: true`、`pair: false` | `packs.github` を `false` にすると GitHub の収集・PR 操作・`gh` の検査を省く。`packs.pair` は外部モデル CLI の有効・無効で、真偽値を書けば `profile.md` の `外部モデル（pair）` より優先する |
| **外部モデル連携** | `profile.md` の `- 外部モデル（pair）:` | `使わない` | `packs.pair` が未指定のときに使う。Codex や `agy` を呼ぶなら `使う` と書き、`agy --settings` に渡す許可 JSON のパスがあれば併記する |
| **`decide` ペア強制ゲート** | `config.json` の `decidePairReview` | `"off"` | 既定 `"off"` は `decide` 項目の書き込みに `pair` 欄を強制しない。`"all"`（または `true`）で常時強制、`"auto"` で外部モデル（`pair`）有効時のみ強制できる |
| **構造化実行の事前検査** | `config.json` の `execPreflight` | 未設定（キー省略） | `yt.py exec` の実行直前に呼ぶ非空のコマンド文字列（使わないときはキー自体を書かない）。標準入力に操作の構造化 JSON（`action`・`target`・`body`・`evidenceNote`・`argv` 等）を渡し、非 0 終了時は実行を止める |
| **個人専用メモリポジトリ** | `config.json` の `personalRepos` | `[]` | `["owner/my-private-notes"]` のように自分専用の非公開リポジトリを書くと、そこへの `gh issue create\|comment\|edit` を停止ゲートで止めない |
| **承認証跡 URL 接頭辞** | `config.json` の `approvalEvidenceUrlPrefixes` | `[]` | `https://...` の接頭辞の配列。振り返り（`retro`）の判断分類で、補足（`replyNote`）がこの URL だけの返事を修正なしの採用（`adopted_clean`）として扱う |
| **撤回判定ウィンドウ** | `profile.md` の `- 撤回判定ウィンドウ:` | `7日` | 採用した推奨への撤回チェック期間を `14日` のように日数で指定する |
| **振り返りの促し** | `profile.md` の `- 振り返りの促し:` | `20件 / 14日`（未集計件数かつ経過日数の AND） | 朝のボード更新報告に `/your-turn:retro` の案内を 1 行添える目安を `30件 / 30日` のように指定する。無効にする場合は `なし` と書く（ボードの TODO は作らず自動起動もしない） |
| **同時作業セッション上限** | `profile.md` の `- 同時作業セッション上限:` | `5`（窓口のほかに動いている `working` セッション数） | 同時に動かす作業セッション数の上限を整数で指定する。上限に達している分は開始を見送り、枠が空いたら順に始める |

### 設定ファイルの最小例

`~/.config/your-turn/config.json`:

```json
{
  "boardUrl": "https://claude.ai/code/artifact/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
  "requiredSkills": {
    "principles": ["your-turn:principles", "my-plugin:principles"]
  }
}
```

`~/.config/your-turn/profile.md`:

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
- 外部モデル（pair）: 使わない

## 優先する規則
- 委任の強さ: 標準
- 会話の口調: 標準
- 優先する規則: `~/.claude/CLAUDE.md` の「範囲と承認」を `stop-rules.md` に重ねる

## スキル別の個人拡張
- スキルの拡張・差し替え: `principles` で `~/dotfiles/principles/` もあわせて読む
```

### 確認を減らす `permissions.allow` の例

停止ゲートは、停止対象の操作がボードの承認記録に一致すれば `allow`、版・文面・状態が合わなければ `deny`、ボードに無ければその場の確認（`ask`）を返し、停止対象でない操作には何も返しません（判定の詳細は [threat-model.md](threat-model.md#停止ゲートの判定)）。何も返さない操作には Claude Code 標準の権限確認が出るため、窓口で毎回使う読み取りとセッション操作を `~/.claude/settings.json` の `permissions.allow` に入れると確認が減ります。停止対象の操作（`gh pr merge`、`git push --force`、外部への投稿など）は入れません。

```json
{
  "permissions": {
    "allow": [
      "Read(~/.config/your-turn/**)",
      "mcp__claude-code-remote__send_message",
      "mcp__claude-code-remote__create_session",
      "mcp__claude-code-remote__list_sessions",
      "mcp__claude-code-remote__get_session",
      "mcp__claude-code-remote__archive_session",
      "mcp__claude-code-remote__subscribe_pr_activity",
      "mcp__claude-code-remote__watch_url"
    ]
  }
}
```

### 版を固定して入れる

`claude plugin marketplace add ryusukeokimatsu/your-turn` は既定ブランチを追います。リリースの版に固定するときは、`~/.claude/settings.json` の `extraKnownMarketplaces` に `ref`（タグ）を書き、版を上げるときはこの `ref` を書き換えてから `claude plugin update your-turn@your-turn` を実行します。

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

### ローカル開発クローンからの読み込み

ローカルのクローンを直接読ませ、`git pull` をそのまま反映させるときは `claude plugin marketplace add <ローカルパス>` を実行します。

### Codex CLI・Antigravity・Agent Skills 単体利用

1. リポジトリをクローンして `skills/*` をスキル単位でリンクするか、`gh skill install` で入れます。
   - **Codex CLI**: `~/.agents/skills/` に `your-turn/skills/*` をリンクし、`~/.codex/AGENTS.md` から止まる条件の [stop-rules.md](../skills/board/references/stop-rules.md) と、置き場の決まりの [records.md](../skills/principles/references/records.md) を参照させる
   - **Antigravity**: `~/.gemini/config/skills/` に `your-turn/skills/*` をリンクし、`~/.gemini/config/AGENTS.md` から同じ 2 つ（止まる条件と置き場の決まり）を参照させる
   - **`gh skill` で入れる**: 同名のスキルが無いことを確かめて次を実行する。`scripts/yt.py` とフックは入らないため、使うならプラグインかクローンを併用する
     ```bash
     for s in setup help board work retro principles review pair; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent claude-code --scope user
     done
     ```
2. 新しいセッションで `setup` スキルを実行して `config.json` と `profile.md` を作ります。この形ではフックは動きません。

### 手動で登録していた旧版から移る

1. `~/.claude/settings.json` の `hooks` から `board-guard.sh` と `skill-nudge.sh` を消す。
2. `~/.claude/skills/` から `ryusukeokimatsu/your-turn` 由来のスキルフォルダを消す。
3. `~/.claude/CLAUDE.md` に見本から写した節があれば消す。`boardUrl` とクラウド上のデータはそのまま使えます。
