# YOUR TURN!!! の導入・設定・チーム配布・外し方

この文書は、導入から自己点検・個人設定・チーム配布・更新・アンインストールまでの手順書です（概要は [README.md](README.md)、貢献とルールの還元は [CONTRIBUTING.md](CONTRIBUTING.md)、日常のコマンド確認は `/your-turn:help` を参照。English: [INSTALL.en.md](INSTALL.en.md)）。

<a id="入れるclaude-code-plugin推奨"></a>
## 最短で最初のボードまで（3 手順）

1. **Plugin をインストールする**:
   ```bash
   claude plugin marketplace add ryusukeokimatsu/your-turn
   claude plugin install your-turn@your-turn
   ```
   ローカルクローン（例: `~/sandbox/your-turn`）を直接読ませる場合は、`marketplace add` の引数にローカルパスを渡すとキャッシュコピーなしで作業ツリーがそのまま読まれ、以降の `git pull` もそのまま反映されます。
2. **新しいセッションで `/your-turn:setup` を実行する**:
   接続済みツールやリポジトリ内の `.your-turn/` から既定値が自動設定されます。「このまま進める」と答えるだけで、`~/.config/your-turn/` の作成、自分専用のボード Artifact 公開、および最後の自己点検まで完了します（`[NG]` が 0 件であることを確認します）。
3. **「さあやるぞ」と話しかける**:
   判断待ちがボードの `TODO` に集まります。選択肢を選んで `Save reply` し、チャットで「答えた」と伝えると作業が進みます。

## 前提チェックリストと作られるもの

### 前提

- **Claude Code**（デスクトップアプリ推奨。別セッション起動と Artifact ツールを使用。Artifact 非対応環境では会話への Markdown 出力で動作）
- **必須コマンド**: `jq`, `perl`, `shasum`, `python3`（macOS 標準＋Homebrew 等で利用可能）
- **外部連携（すべて任意）**:
  - **GitHub CLI (`gh`)**: PR・GitHub Issues を取得する場合は `gh auth login` 済みであること
  - **MCP**: Linear・Slack・Chatwork・Google Calendar 等（使うものだけ自動検出または `profile.md` で指定）
  - **別モデル CLI（`pair` 利用時のみ）**: Codex CLI、Antigravity CLI（`agy`）。既定は `使わない`（自動送信なし）であり、社内規定等で実行自体も遮断する場合は `settings.json` の `permissions.deny` を併用可能

<a id="入れると作られるもの"></a>
### 作られるもの

| 場所 | 内容 |
|---|---|
| Claude Code Plugin | 11 本のスキル（`your-turn:<スキル>`）とガードレール用フック 3 本（`session-start.sh` / `board-guard.sh` / `skill-nudge.sh`。未キッティング時は無動作、想定外エラー時も作業を止めない fail-open 設計で、セキュリティ境界ではなく誤操作防止用） |
| `~/.config/your-turn/` | `/your-turn:setup` 実行時に `config.json`（フック用: `boardUrl` と任意の `requiredSkills` のみ）と `profile.md`（連携ツール・読む範囲・個人ルール）を作成 |
| `claude.ai` | 自分専用のボード用 Artifact を作成。**全項目・返信履歴・アーカイブは本人の `claude.ai` Artifact DB に保存され、入れ直しや別端末でも同じ `boardUrl` で復元される** |

## 自己点検の読み方と詰まる場所の対処

`/your-turn:setup` の最後に `skills/setup/scripts/self-check.sh` が自動実行され、各項目が `[OK]`・`[WARN]`・`[NG]` で表示されます（手動でも実行できます）。

| 表示 | 意味と対処 |
|---|---|
| `[OK]` | 設定ファイル構文・`hooks.json` の登録と `session-start.sh` の単体実行・ボード URL 形式・チーム初期値の検出を確認済みです（Claude Code セッション内では `read_db` によるボード到達確認もあわせて行います） |
| `[WARN] ボード URL が未設定（空文字）` / `旧形式の URL` | CLI 単体などの「会話出力モード」になっているか、旧 `profile.md` にのみ URL があります。ボード画面を使う場合や `config.json` へ集約する場合は、Claude Code デスクトップアプリで `/your-turn:setup` を実行してください |
| `[WARN] Plugin フックなし` | Agent Skills 単体導入モード（Plugin 非使用）です。フックも使う場合は Claude Code Plugin として導入してください |
| `[NG] 前提コマンドが不足しています` | 表示されたコマンド（`jq` 等）をインストールしてから再実行してください |
| `[NG] 設定ファイルがありません` / `プロフィールがありません` | 初期設定が未完了です。`/your-turn:setup` を実行して `config.json` と `profile.md` の両方を作成してください |
| `[NG] config.json の JSON 構文 / キー / boardUrl が不正` | `config.json` に書けるトップレベルキーは文字列の `boardUrl`（`https://<host>/<path>` または `""`）と `requiredSkills`（`writing`・`principles`・`pair` の文字列配列）だけです。その他の設定は `profile.md` に書いてください |
| `[NG] hooks.json ...` / `フック動作` | Plugin を更新・再インストール（`claude plugin update your-turn@your-turn`）し、`~/.claude/settings.json` に旧版の手動フックが残っていないかを確認してください |

<a id="カスタマイズ拡張差し替え"></a>

## 個人設定のカスタマイズ（拡張・差し替え）

Plugin 本体のファイルは編集せず（更新時に上書きされます）、個人の設定は **`~/.config/your-turn/config.json`** と **`~/.config/your-turn/profile.md`** に重ねます。`/your-turn:setup` で変えたい点だけを差分更新するか、直接ファイルを編集します。

| 変えられる対象 | 書く場所 | 既定の挙動 | 拡張（`extend`）・差し替え（`replace`）の書き方 |
|---|---|---|---|
| **連携ツールと読む範囲** | `profile.md` | 接続済みツールから自動選択 | `課題の置き場`・`連絡ツール`（読む範囲の足し引き含む）・`予定ツール`・`メモの置き場`・`振り返りの置き場` を箇条書きで指定（不要なら `なし`） |
| **会話の口調** | `profile.md` の `- 会話の口調:` | 標準文体のまま（口調の注入なし） | **ギャル口調**: `ギャル口調`（条件を足す場合は `ギャル口調（絵文字は控えめ）` 等。コード・PR・Issue・文書等は標準文体）<br>**カスタム**: 好みの口調を記載<br>**標準・無効化（注入なし / `CLAUDE.md` に委ねる）**: 未記入、`標準`、または `なし`（`off`） |
| **止まる条件と委任の強さ** | `profile.md` の `- 委任の強さ:` と `- 優先する規則:` | 同梱の [stop-rules.md](skills/flow-board/references/stop-rules.md)（4 条件）とリポジトリの `.your-turn/stop-rules.md` を下限とし、`委任の強さ` は `標準` | **単一ノブ（`委任の強さ`）**: `標準`（既定）／`慎重`（PR の draft 解除・Issue 状態変更も確認）／`最小委任`（push・draft PR 作成・bot 返信等の外部書き込み全般も確認）<br>**個別ルール（`優先する規則`）**: 自分のルールファイルと節名を追加制約として指定（下位の停止条件は緩めない） |
| **スキルの基準（`writing`・`principles`・`pair`）** | `config.json` の `requiredSkills` ＋ `profile.md` | 同梱の `writing`・`principles`（＋リポジトリの `.your-turn/principles/`）・`pair` を編集・実行前に読ませる | **拡張（併用）**: `"requiredSkills": {"writing": ["your-turn:writing", "my-plugin:style"]}` のように実在スキル名を並べ、Markdown フォルダパスは `profile.md` に記載<br>**差し替え**: `"requiredSkills": {"principles": ["my-principles"]}` のように自前スキルだけを指定（`[]` でナッジ無効化［`.your-turn/principles/` のナッジも停止］。ただし外部 CLI 禁止時は `pair` を `[]` にしない） |
| **外部モデル連携（`pair`）** | `profile.md` の `- 外部モデル（pair）:` | `使わない`（別会社の CLI に自動送信せず、単独または同一環境のサブエージェントで実行） | Codex・Gemini（`agy`）を呼ぶ場合は `使う` を明記（リポジトリ・言語別の `agy` 許可 JSON があればパスも併記） |
| **撤回判定ウィンドウ（`flow-retro`）** | `profile.md` の `- 撤回判定ウィンドウ:` | 採用された推奨への撤回（手戻り）チェックを返事から **7 日** 以内で判定（仕組み・方針の変更は変更ごとの個別の計測日で判定） | `14日` のように日数を記載 |

<details>
<summary>設定ファイルの最小例（クリックで展開）</summary>

`~/.config/your-turn/config.json`:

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
<!-- your-turn-defaults: 2 -->

## 使うツールと読む範囲
- ボード: `config.json` の `boardUrl`
- 課題の置き場: Linear、GitHub Issues
- 連絡ツール: Slack（自分宛てメンション、DM、自分が発言・開始したスレッド、担当 Issue・PR にリンクされたスレッド）
- 予定ツール: Google Calendar（今日の予定）
- メモの置き場: `~/notes`
- 振り返りの置き場: `~/notes/retro`

## スキルの拡張・優先する規則
- 委任の強さ: 標準
- 会話の口調: 標準
- 優先する規則: `~/.claude/CLAUDE.md` の「範囲と承認」を `stop-rules.md` に重ねる
- スキルの拡張・差し替え: `writing` で `~/dotfiles/writing-guidelines/` もあわせて読む
- 外部モデル（pair）: 使う（Go リポジトリで `agy` を呼ぶときは `--settings` に `~/dotfiles/agy-build-go.json` を渡す）
```

</details>

## チームで配る（リード向け手順）

チームで共有するのは **停止条件と原則の初期値** であり、共有ボードは作りません（ボードは個人の判断置き場とし、チーム全体の進捗・議論の可視性は GitHub や Linear 等の発生源がそのまま担います）。

1. **リポジトリの `.your-turn/` にチーム初期値を置いてコミットする**:
   - **`.your-turn/stop-rules.md`**（任意）: そのリポジトリ固有の追加の停止条件（例: 本番マイグレーション、特定の認証・課金モジュール、リリース手順）を書く（`.your-turn/` 内の実ファイルで配置し、`.your-turn/` 外へのシンボリックリンクは読み込まれません）。
   - **`.your-turn/principles/`**（任意）: チームの設計・実装原則を 1 テーマ 1 ファイル（`.md`）で置く（索引 `SKILL.md` を併置しても、個別 `.md` だけを置いても動作します）。
2. **優先順位と「安全の下限」の積み上げ**:
   - 原則・設定の優先順位は **個人設定（`~/.config/your-turn/profile.md`） ＞ チーム初期値（`.your-turn/`） ＞ 同梱デフォルト** です。
   - **止まる条件は単調増加の下限（同梱の 4 条件 ⊆ チームの `.your-turn/stop-rules.md` ⊆ 個人の追加条件）** として積み上げる規約になっています。リポジトリの `.your-turn/stop-rules.md` が同梱の 4 条件（不可逆・外部露出・方針決定・範囲外）を緩めたり、メンバー個人の `profile.md` がチームが追加した停止条件を緩めたりしない扱いとします（`.your-turn/` のファイルはリポジトリの `CLAUDE.md` と同じ信頼モデルでエージェントに読ませるプロンプト指示であり、実行環境のサンドボックス境界ではありません。信頼できるリポジトリで利用してください）。
   - Plugin の `session-start.sh` がリポジトリの `.your-turn/` を自動注入し、`skill-nudge.sh` がファイル編集前に `.your-turn/stop-rules.md` と `.your-turn/principles/` の該当ファイルを読むよう促します。
3. **メンバーへの案内**:
   - メンバーは上の「最短で最初のボードまで」の 3 手順を実行するだけです。`/your-turn:setup` が `.your-turn/` を自動検出するため、チーム初期値の選択に迷わず既定値のまま完了します。
4. **メンバーの環境で育ったルールをチーム・公開デフォルトへ戻す**:
   - メンバー個人の `profile.md` で試して効果が出たルールや、チームが追加した停止条件を見直す提案は、`/your-turn:flow-retro` で測った採用率・撤回率を添えてリポジトリの `.your-turn/` へ Pull Request を出します（寄稿形式と公開デフォルトへの卒業手順は [CONTRIBUTING.md](CONTRIBUTING.md#2-育ったルールの寄稿形式チーム初期値公開デフォルトへの卒業) を参照）。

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
   - **Codex CLI**: `~/.agents/skills/` に `your-turn/skills/*` をリンクし、常時ルールとして [skills/flow-board/references/stop-rules.md](skills/flow-board/references/stop-rules.md)（およびリポジトリの `.your-turn/stop-rules.md`）を参照するよう `~/.codex/AGENTS.md` に記載します。
   - **Antigravity**: `~/.gemini/config/skills/` に `your-turn/skills/*` をリンクし、同様に `~/.gemini/config/AGENTS.md` から参照させます。
   - **`gh skill` で個別導入する場合**（既存の同名スキルがある場合は上書き前に確認してください）:
     ```bash
     for s in setup help flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent claude-code --scope user
     done
     ```
2. セッションを開き、`setup` スキルに従って `~/.config/your-turn/config.json` と `profile.md` を作成します（Plugin を使わない単体導入ではフックは自動実行されず、`self-check.sh` ではフック項目が `[WARN]` と表示されます）。

</details>

## 更新する

```bash
claude plugin update your-turn@your-turn
```

リリースごとに `plugin.json` のバージョンが上がった分を取り込みます。`skills/flow-board/assets/board.html` に画面更新があった場合は、窓口セッションでボードの再公開を行うと新しい画面が反映されます。v2.5.0 / v2.5.1 から更新した場合、`profile.md` で口調が未指定または `既定` 単体の環境は更新直後から標準文体に戻り（`既定（ギャル口調）` や追加条件を書いている環境は維持）、更新後に `/your-turn:setup` を実行すると既存の既定口調利用者へ一度だけ継続か標準文体かを確認します。

## 一時停止・アンインストール

- **一時停止（設定とボードを残したままスキル・フックを止める）**:
  Claude Code 内で `/plugin disable your-turn`（再開は `/plugin enable your-turn`）
- **完全アンインストール**:
  1. クラウド上のボードも削除したい場合は、先に `~/.config/your-turn/config.json` の `boardUrl` を開いて `claude.ai` 上で削除する（残しておけば再導入時にそのまま復元できます）
  2. `claude plugin uninstall your-turn@your-turn`（必要に応じて `claude plugin marketplace remove your-turn`）
  3. 手元の設定ファイルを残す場合は `~/.config/your-turn/profile.md` がそのまま Markdown のルール控えとして残り、すべて消す場合は `rm -rf ~/.config/your-turn ~/.local/state/your-turn ~/.local/state/board-guard ~/.local/state/skill-nudge` を実行します（外部ツールに Plugin 固有の設定や常駐状態は残りません。運用中に作成した PR・コメント・Issue 更新などの通常の作業成果物はそのまま元の発生源に残ります）
