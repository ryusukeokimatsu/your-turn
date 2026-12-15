# YOUR TURN!!! 参照ガイド：設定

前提環境、初期設定で作られるファイル、個人設定のカスタマイズ、および別環境での読み込み手順です。

## 前提と作られるもの

### 前提環境

- **Claude Code**: 別セッション起動と Artifact ツールを使うためデスクトップアプリを推奨。Artifact 非対応環境では会話への Markdown 出力で動作する
- **必須ツール**: `python3`, および `gh auth login` で認証済みの `gh` と `git`（config.json で packs.github を false にした場合は `gh`・`git` とも不要）
- **使う連携ごとの前提**: `profile.md` で有効にした連携についてのみ必要となり、使わない連携は不要
  - **MCP 連携**: `Linear`, `Jira`, `Notion`, `Slack`, `Chatwork`, `Discord`, `Teams`, `Google Calendar`, `Outlook` のうち使うものの MCP サーバー接続と本人ログイン
  - **外部モデル CLI**: config.json の packs.pair を true にした場合（未指定時は `profile.md` の `外部モデル（pair）` を `使う` にした場合）のみ `codex` または `agy` と本人ログインが必要。既定では無効（packs.pair を false にした場合は profile.md に残っていても無効）であり、`~/.claude/settings.json` の `permissions.deny` でも遮断できる
  - **ローカルの置き場**: `profile.md` で `なし` 以外を指定した場合のみ、`メモの置き場` と `振り返りの置き場` のフォルダが必要

### 作られるもの

| 場所 | 内容 |
|---|---|
| Claude Code Plugin | スキル群とガードレール用フック 5 本（`scripts/yt.py hook session-start`・`stop-gate`・`board-guard`・`path-guard`・`stop-check`） |
| `~/.config/your-turn/` | `/your-turn:setup` 実行時に `config.json` と `profile.md` を作成。個人フック `~/.claude/hooks/` などの設定は含まれない |
| `claude.ai` | 自分専用のボード用 Artifact を作成。全項目・返事履歴・アーカイブは本人の `claude.ai` Artifact DB に保存され、再導入や別端末でも同じ `boardUrl` から復元される |

## 個人設定のカスタマイズ

プラグイン本体のファイルは更新時に上書きされるため直接編集せず、`~/.config/your-turn/config.json` と `~/.config/your-turn/profile.md` に個人設定を重ねます。`/your-turn:setup` で差分更新するか、直接ファイルを編集します。

| 対象 | 書く場所 | 既定値 | 設定の書き方 |
|---|---|---|---|
| **連携ツールと読む範囲** | `profile.md` | 接続済みツールから自動選択 | `課題の置き場`・`連絡ツール`・`予定ツール`・`メモの置き場`・`振り返りの置き場` を箇条書きで指定し、使わない項目は `なし` と書く |
| **会話の口調** | `profile.md` の `- 会話の口調:` | 標準文体で注入なし | `ギャル口調` や好みの口調を記載する。未記入・`標準`・`なし` では口調を注入しない。コード・PR・Issue・文書は常に標準文体になる |
| **止まる条件と委任の強さ** | `profile.md` の `- 委任の強さ:` と `- 優先する規則:` | [stop-rules.md](../skills/board/references/stop-rules.md) を下限とし、`委任の強さ` は `標準` | `委任の強さ` は `標準`・`慎重`・`最小委任` から選ぶ。`慎重` は PR の draft 解除と Issue 状態変更でも確認し、`最小委任` は push・draft PR 作成・bot 返信でも確認する。`優先する規則` には自分のルールファイルと節名を追加制約として指定する |
| **スキルの基準** | `config.json` の `requiredSkills` と `profile.md` | 同梱の `principles`・`pair` を読ませる | 併用は `["your-turn:principles", "my-plugin:principles"]` のように実在スキル名を並べて追加フォルダを `profile.md` に書く。差し替えは自前スキル名のみを指定し、外部 CLI を禁止する環境では `pair` を空配列にしない |
| **任意機能パック** | `config.json` の `packs`（`github`・`pair`） | `github: true`、`pair: false` | `packs.github` を `false` にすると GitHub 収集・PR 操作・`gh` 検査を省略する。`packs.pair` は真偽値明示時に `profile.md` より優先され、`true` で外部モデル CLI を有効化、`false` で `profile.md` に「使う」が残っていても無効化する |
| **外部モデル連携** | `profile.md` の `- 外部モデル（pair）:` | `使わない` | Codex や `agy` を呼ぶ場合は `使う` と書き、`agy --settings` に渡す許可 JSON パスがあれば併記する |
| **`decide` ペア強制ゲート** | `config.json` の `decidePairReview` | `"auto"` | 既定 `"auto"` は外部モデル（`pair`）が有効な環境でのみ設計・方針決定（`decide`）項目に `pair` 欄を要求し、外部モデル無効の既定環境では強制しない。`"all"`（または `true`）で常時強制、`"off"`（または `false`）で常時無効化できる |
| **個人専用メモリポジトリ** | `config.json` の `personalRepos` | `[]` | `["owner/my-private-notes"]` のように自分専用の非公開リポジトリを指定すると、そのリポジトリ単体への `gh issue create\|comment\|edit` を外部投稿停止ゲートから除外する |
| **承認証跡 URL 接頭辞** | `config.json` の `approvalEvidenceUrlPrefixes` | `[]` | 事前手順完了の証跡リンク（`https://...` の接頭辞配列）を指定すると、ボードの補足メモ（`replyNote`）に該当 URL のみを添えた回答を条件変更ではなく無修正承認（証跡添付）として扱う |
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

## 使うツールと読む範囲
- ボード: `config.json` の `boardUrl`
- 課題の置き場: Linear、GitHub Issues
- 連絡ツール: Slack
- 予定ツール: Google Calendar
- メモの置き場: `~/notes`
- 振り返りの置き場: `~/notes/retro`

## スキルの拡張・優先する規則
- 委任の強さ: 標準
- 会話の口調: 標準
- 優先する規則: `~/.claude/CLAUDE.md` の「範囲と承認」を `stop-rules.md` に重ねる
- スキルの拡張・差し替え: `principles` で `~/dotfiles/principles/` もあわせて読む
- 外部モデル（pair）: 使わない
```

### 確認を減らす `permissions.allow` の例

停止ゲートは、ボードに無い停止対象の操作だけをその場の確認（`ask`）で止め、それ以外は何も返しません。何も返さない操作には Claude Code 標準の権限確認が出るため、窓口で毎回使う読み取りとセッション操作は `~/.claude/settings.json` の `permissions.allow` に入れておくと確認が減ります。停止対象の操作（`gh pr merge`、`git push --force`、外部への投稿など）は入れません。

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

## 別形態での導入と旧版からの移行

### ローカル開発クローンからの読み込み

リポジトリのローカルクローンをキャッシュコピーなしで直接読ませ、`git pull` をそのまま反映させる開発運用では `claude plugin marketplace add <ローカルパス>` を実行します。

### Codex CLI・Antigravity・Agent Skills 単体利用

1. リポジトリをクローンして `skills/*` を既存のスキルと混ざらないようスキル単位でリンクするか、`gh skill install` で導入します。
   - **Codex CLI**: `~/.agents/skills/` に `your-turn/skills/*` をリンクし、`~/.codex/AGENTS.md` から止まる条件の [stop-rules.md](../skills/board/references/stop-rules.md) と、置き場の決まりの [records.md](../skills/principles/references/records.md) を参照させる
   - **Antigravity**: `~/.gemini/config/skills/` に `your-turn/skills/*` をリンクし、`~/.gemini/config/AGENTS.md` から同じ 2 つ（止まる条件と置き場の決まり）を参照させる
   - **`gh skill` 個別導入**: 既存の同名スキルがないことを確認したうえで次を実行する（ただし `gh skill install` は `skills/*` のみを配置し、リポジトリ最上位の補助 CLI `scripts/yt.py` は含まれないため、補助 CLI・フックを使う場合はプラグイン導入またはリポジトリクローンを併用する）
     ```bash
     for s in setup help board work retro principles review pair; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent claude-code --scope user
     done
     ```
2. 新しいセッションで `setup` スキルを実行して `~/.config/your-turn/config.json` と `profile.md` を作成します。単体導入ではフックは自動実行されません。

### 旧手動登録版からの移行

1. `~/.claude/settings.json` の `hooks` から旧版の `board-guard.sh` と `skill-nudge.sh` を削除する。
2. `~/.claude/skills/` から旧版の `ryusukeokimatsu/your-turn` 由来スキルフォルダを削除する。
3. `~/.claude/CLAUDE.md` に旧見本から転記した不要な節を削除する。既存の `boardUrl` とクラウド上のデータはそのまま引き継がれます。
