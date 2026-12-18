# YOUR TURN!!! 設定

前提環境、作られるファイル、設定キーの仕様と別の導入形態をまとめます。設定キーの既定値と意味はこの文書の「設定キー」が正本です。

## 前提と作られるもの

### 前提環境

- **Claude Code**: 別セッション起動と Artifact ツールを使うためデスクトップアプリを推奨。Artifact 非対応環境では会話への Markdown 出力で動作する
- **必須ツール**: Python 3.9 以上の `python3`, および `gh auth login` で認証済みの `gh` と `git`（config.json で packs.github を false にした場合は `gh`・`git` とも不要）
- **使う連携ごとの前提**: `profile.md` で有効にした連携についてのみ必要となり、使わない連携は不要
  - **MCP 連携**: `Linear`, `Jira`, `Notion`, `Slack`, `Chatwork`, `Discord`, `Teams`, `Google Calendar`, `Outlook` のうち使うものの MCP サーバー接続と本人ログイン
  - **外部モデル CLI**: 外部モデル連携を有効にしたときだけ、`codex` または `agy` と本人ログインが必要。`~/.claude/settings.json` の `permissions.deny` でも遮断できる
  - **ローカルの置き場**: `profile.md` で `なし` 以外を指定した場合のみ、`メモの置き場` と `振り返りの置き場` のフォルダが必要

### 作られるもの

| 場所 | 内容 |
|---|---|
| Claude Code Plugin | スキル群（[skills.md](skills.md)）と `hooks/hooks.json` の同梱フック（[threat-model.md](threat-model.md)） |
| `~/.config/your-turn/` | `/your-turn:setup` 実行時に `config.json` と `profile.md` を作成。個人フック `~/.claude/hooks/` などの設定は含まれない |
| `claude.ai` | 個人専用のボード用 Artifact。項目・返事履歴・アーカイブは本人の Artifact DB に保存され、再導入や別端末でも同じ `boardUrl` から復元される |
| `~/.local/state/` | 判断履歴・ボード写し・排他ロック・未 push 検知などのローカル状態（パス一覧は [uninstall.md](uninstall.md#完全アンインストールする)） |

## 設定キー

設定は `~/.config/your-turn/config.json` と `profile.md` に書きます（`/your-turn:setup` で差分更新するか直接編集します）。

| 対象 | 書く場所 | 既定値 | 設定の書き方 |
|---|---|---|---|
| **連携ツールと読む範囲** | `profile.md` | 接続済みツールから自動選択（連絡ツールの新規収集は直近 3 日、3 日超空き時は前回収集以降） | `課題の置き場`・`連絡ツール`（対象範囲や収集日数の上書きも可）・`予定ツール`・`メモの置き場`・`振り返りの置き場` を箇条書きで指定し、使わない項目は `なし` と書く |
| **会話の口調** | `profile.md` の `- 会話の口調:` | 標準文体（注入なし） | `ギャル口調` や任意の口調を書く。未記入・`標準`・`なし` では注入しない。コード・PR・Issue・文書は常に標準文体になる |
| **止まる条件と委任の強さ** | `profile.md` の `- 委任の強さ:` と `- 優先する規則:` | [stop-rules.md](../skills/board/references/stop-rules.md) の 4 条件を下限とし、`委任の強さ` は `標準` | `標準` は 4 条件で止まり、draft PR 作成や bot レビュー対応は聞かずに進める。`慎重` は加えて PR の draft 解除と Issue の状態変更で確認する。`最小委任` は加えてブランチ push・draft PR 作成・bot スレッド返信など外部に残る書き込みをすべて確認する。`優先する規則` には追加の個人ルールファイルと節名を書く |
| **スキルの基準** | `config.json` の `requiredSkills` と `profile.md` | 同梱の `principles`・`pair` | 併用は `["your-turn:principles", "my-plugin:principles"]` のように並べ、追加パスを `profile.md` に書く。差し替えは自前スキル名のみを指定する（外部 CLI を禁止する環境でも `pair` は空配列にしない） |
| **任意機能パック** | `config.json` の `packs`（`github`・`pair`） | `github: true`、`pair: false` | `packs.github: false` で GitHub の収集・PR 操作・`gh` 点検を無効化する。`packs.pair` は外部モデル CLI 利用の有効・無効で、真偽値を指定した場合は `profile.md` の `外部モデル（pair）` より優先する |
| **外部モデル連携** | `profile.md` の `- 外部モデル（pair）:` | `使わない` | `packs.pair` 未指定時に参照する。`codex` や `agy` を呼ぶ場合は `使う` と書き、`agy --settings` に渡す許可 JSON パスがあれば併記する |
| **`decide` ペア強制ゲート** | `config.json` の `decidePairReview` | `"off"` | `"off"` は TODO に出す `decide` のおすすめ項目（「残す先:」を含む項目）に `pair` 欄を強制しない。`"all"`（または `true`）で常時要求、`"auto"` で外部モデル（`pair`）有効時のみ要求する |
| **証跡 URL 接頭辞** | `config.json` の `evidenceUrlPrefixes` | `[]` | `https://...` の接頭辞配列。`retro` の判断分類で、補足（`replyNote`）がこの URL のみの返事を無修正採用（`adopted_clean`）として扱う |
| **撤回判定ウィンドウ** | `profile.md` の `- 撤回判定ウィンドウ:` | `7日` | `retro reversals` が検証可能な採用を撤回率の分母に入れるまでの経過日数を `14日` のように指定する（期間未満の確定 revert は分母外の早期確定として表示） |
| **振り返りの促し** | `profile.md` の `- 振り返りの促し:` | `20件 / 14日`（未集計件数かつ経過日数の AND） | ボード更新報告に `/your-turn:retro` の案内を 1 行添えるしきい値を `30件 / 30日` のように指定する。無効化は `なし` |
| **同時作業セッション上限** | `profile.md` の `- 同時作業セッション上限:` | `5`（窓口以外の稼働中セッション数） | 同時に起動する作業セッション数の上限を整数で指定する。上限到達分は枠が空いてから起動する |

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

個別コマンド・ツールの実行可否は Claude Code 本体の `permissions` と `autoMode` が判定します（境界は [threat-model.md](threat-model.md)）。窓口が使う読み取り系の操作を `~/.claude/settings.json` の `permissions.allow` に登録すると都度の確認を省けます。`permissions.allow` は `autoMode` の審査も省略するため、マージ・外部投稿・セッション作成など副作用のある操作は入れません。

```json
{
  "permissions": {
    "allow": [
      "Read(~/.config/your-turn/**)",
      "mcp__claude-code-remote__list_sessions",
      "mcp__claude-code-remote__get_session",
      "mcp__claude-code-remote__subscribe_pr_activity",
      "mcp__claude-code-remote__watch_url"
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
   - **Codex CLI**: `~/.agents/skills/` に `your-turn/skills/*` をリンクし、`~/.codex/AGENTS.md` から [stop-rules.md](../skills/board/references/stop-rules.md) と [records.md](../skills/principles/references/records.md) を参照させる
   - **Antigravity**: `~/.gemini/config/skills/` に `your-turn/skills/*` をリンクし、`~/.gemini/config/AGENTS.md` から同じ 2 ファイルを参照させる
   - **`gh skill` で導入する**: `--agent` には対象エージェント（`claude-code` や `codex` など）を指定する。`gh skill` はスキルファイルのみを配置し `scripts/yt.py` と同梱フックを含まないため、`setup` や `board` / `retro` のスクリプトを使う場合は手元のクローンも残して併用する
     ```bash
     for s in setup help board work retro principles review pair; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent <対象エージェント> --scope user
     done
     ```
2. 新しいセッションで `setup` スキルを実行して `config.json` と `profile.md` を作成します。単体利用ではプラグイン同梱フックは動作しません。
