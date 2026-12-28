---
name: setup
description: YOUR TURN!!! の初回キッティングと設定の更新を対話形式で行う。検出した環境に合わせた推奨値（Recommended）つきの選択 UI で、使う連携・止まる所・Auto Mode 連携の 3 問だけを聞き、~/.your-turn/config/（および希望時は ~/.claude/settings.json の Auto Mode 連携）に保存して自己点検まで完了させる。「YOUR TURN!!! をセットアップして」「キッティングして」「使うツールを変えたい」と言われたとき、または未設定時の初回案内から起動。
license: MIT
---

# setup（初回キッティングと設定の更新）

YOUR TURN!!! の初期設定と差分更新を対話形式で行い、`~/.your-turn/config/config.json`（フック用）と `~/.your-turn/config/profile.md`（AI・人間用）に保存する。聞くのは 3 問だけにし、それぞれに環境検出ベースの推奨値を用意して、選択式ツール（`AskUserQuestion` 等が使える環境では選択肢の先頭に `(Recommended)` を付けた UI、使えない環境では番号付きの選択プロンプト）で選べるようにする。ほかの項目は既定値で書き出し、変えたいと言われたときだけ聞く。既存の `~/.claude/CLAUDE.md`・スキル・`settings.json` を合意なく書き換えない。

## 手順

1. **環境と前提条件を確かめ、推奨値の土台を組み立てる。**
   - **前提条件の機械確認（最初に実行）**: `python3 -B <プラグインのルート>/scripts/yt.py setup check --prereq-only --project "$PWD"`（`python3` 不在［終了コード 127］や 3.9 未満なら先に Python 3.9+ の導入を `[承認後実行可]` として案内する）を実行し、必須ツール（`python3`、GitHub を使うなら `gh` と `git`）を確認する。
     - `[NG]` があれば、**何が・なぜ必要か** と **具体的な直し方** を示す。
     - `[承認後実行可]`（パッケージ導入など）は承認を得たうえで実行を申し出る。
     - `[本人操作・完了待ち]`（`gh auth login` など）は、**`setup` が自動で「解決する」とは書かず**、手順を案内して本人の完了後に `--prereq-only` で再確認する。
   - 既存の `~/.your-turn/config/config.json`・`profile.md`、個人の `~/.claude/CLAUDE.md`（または `AGENTS.md`）にある既存ボード URL・置き場・承認ルール節・口調指定、Artifact ツールの利用可否、接続済み MCP を読み取る（共有リポジトリ内のファイルからはボード URL を探さない）。使う連携（MCP サーバーの接続と本人ログイン、メモ・振り返りのフォルダ）は機械確認の対象外なので、このセッションで見えている接続から推奨値を決める。
   - **保護レベルと既存フックの確認**: 次の 2 点を読み取り専用で確かめ、簡潔に表示する。
     1. **保護レベルと役割分担**: 同梱フック（`session-start`・`board-guard`・`stop-check`）は **ボードの返事の保護と、未 push コミット・会話でだけ出した問いの検知** を担い、個別コマンドの実行可否は Claude Code 本体の `permissions` / `autoMode`・個人フック・対象リポジトリの CI / Rulesets が決めること、**Codex・Antigravity 単体ではフックが動かないこと**。
     2. **既存フックとの干渉候補**: `~/.claude/settings.json`（および作業リポジトリの `.claude/settings*.json`）・`~/.claude/hooks/` に、`Artifact`・`Bash`・`mcp__*` を `deny` や承認要求で止める既存フックがあれば、ボードの読み書きが止まりうることを指摘する。

2. **3 問の選択 UI で設定を決める。**
   - 選択ツール（`AskUserQuestion` 等）が使える環境では必ず選択 UI を使い、各設問の推奨選択肢の先頭に `(Recommended)` を付ける（更新時は現在値を先頭または明示する）。既存ボード URL が別所で見つかった場合は、取得元と URL を示して自分専用の個人ボードかもあわせて確認する。
   1. **使う連携ツール（手順 1 で接続・認証済みのものを `(Recommended)` にする。PR 利用と課題トラッカーは独立に選ぶ）**:
      - **GitHub PR・リポジトリ連携（`packs.github`）**: `gh` が認証済みなら `(Recommended) 使う（PR レビュー依頼・自分の open PR を収集）` / `使わない（packs.github: false。非エンジニアや GitHub 非利用環境）`
      - **課題の置き場**: 検出済みトラッカー（`Linear` / `GitHub Issues` / 併用、未検出時は `なし`）を推奨にし、`Jira`・`Notion`・`なし` も選べるようにする（「課題は Linear、PR は GitHub」の構成では `packs.github: true` のまま課題の置き場を `Linear` にする）。
      - **連絡ツール・予定ツール**: 接続済み MCP（`Slack` / `Chatwork` / `Discord` / `Teams`、`Google Calendar` / `Outlook`）があればそれを推奨、無ければ `なし` を推奨にして選ぶ。
   2. **止まる条件と委任の強さ**:
      - `(Recommended) 標準（同梱 4 条件で止まり、draft PR 作成や bot 対応は自動で進める）`
      - `慎重（標準に加え、PR の draft 解除と Issue の状態変更の前にもボードで確認する）`
      - `最小委任（標準に加え、push・draft PR・bot 返信など外部に残る書き込み全般で確認する）`
      - 選択肢のあとに、4 条件は既定であり、聞かずに進めてよい操作は使いながら `profile.md` の `- 聞かずに進めてよい操作:` に足していけることを添える（この行は AI が自分から聞くのをやめるだけで、Claude Code 本体の設定で止まる操作はボードに来る）。
   3. **確認アラートと実行境界（Claude Code Plugin かつ Artifact ボード利用環境で、`disableAutoMode` でないときのみ提示）**:
      - `(Recommended) Auto Mode でボードに集約する（~/.claude/settings.json に defaultMode: "auto" とボード承認環境の 1 行を差分追加し、未承認操作を分類器拒否経由でボード TODO へ返す）`
      - `~/.claude/settings.json は変更しない（現在の権限モードを維持）`
   - **聞かずに既定値で書く項目（今決めなくてよい。変えたいと言われたとき、または更新時に該当項目の変更を求められたときだけ選択 UI で聞く）**
     - **メモの置き場 / 振り返りの置き場**: 既定 `なし`（個人 `CLAUDE.md` にフォルダの指定があればそのパス）
     - **連絡ツールの読む範囲・日数**: 既定（自分宛て・DM・自発言スレッド・担当案件リンク先、直近 3 日）
     - **会話の口調**: 既定 `標準（変更なし）`（個人 `CLAUDE.md` に口調指定があれば `なし（CLAUDE.md に従う）`）。`ギャル口調`（明るく結論ファーストな技術好きギャル。コード・PR・Issue・文書・依頼文は標準文体）や好みの口調も書ける
     - **個人ルールの重ね合わせ**: 個人 `CLAUDE.md` の承認ルール節を `- 優先する規則:` に載せるか（既定は載せない）
     - **運用しきい値**: `profile.md` に独立行で書く `- 同時作業セッション上限:`（既定 `5`）、および `config.json` に書く `evidenceUrlPrefixes`（既定 `[]`）

3. **ボードを用意する。**
   - 手順 2 で自分専用と確認された既存ボード URL があれば引き継ぐ。公開中の HTML と同梱 `<プラグインのルート>/skills/board/assets/board.html` の一致確認はサブエージェントかハッシュ比較で行い、`board.html` 全文を会話文脈に読み込まない。更新が必要なときは未閲覧による publish 拒否を避けるため先に `out_dir` 付きで現在版を view してから、同じ `boardUrl` に `<プラグインのルート>/skills/board/assets/board.html` を `file_path` 指定・capabilities `{"db": {}, "user": {}, "room": {}}` で in-place 更新し、URL と保存済み項目を保つ。
   - 無ければ `artifact-capabilities` スキルを読み、`<プラグインのルート>/skills/board/assets/board.html` を `file_path` 指定・capabilities `{"db": {}, "user": {}, "room": {}}` 付きで個人用 Artifact として公開する。Artifact 非対応環境では `boardUrl` を空文字にし、会話への Markdown 出力で使う。

4. **設定を書き出し、自己点検を実行して完了を伝える。**
   - **既存設定の差分保護**: 既存ファイルがある場合は丸ごと上書き（`Write`）せず、合意した箇所だけを差分編集（`Edit`）し、既存の個人追記や他設定を消さない。`~/.claude/settings.json` 編集時の確認が出たら、手順 2 で合意した書き込みであることを示して Yes を選んでもらう。
   - 手順 2 で「Auto Mode でボードに集約する」が選ばれた場合（かつ `boardUrl` が空でない場合）のみ、`~/.claude/settings.json` の既存キーを保ったまま `"permissions"` に `"defaultMode": "auto"` を設定し、`"autoMode"` の `"environment"`（先頭 `"$defaults"` を保持）に YOUR TURN!!! ボード承認定義の 1 行が無ければ追加する（文面は `docs/configuration.md` を参照）。
   - `~/.your-turn/config/config.json` に正本キーを書き出す（ボード URL は `config.json` の `boardUrl` 1 か所のみに書く）。`packs.github`（既定 `true`）と `evidenceUrlPrefixes` は既定から変えたときだけ書く。**既存 `config.json` の更新時は、既定値に戻されたキー（例: `packs.github: false` から「使う」に戻したとき）も忘れず更新するかキーを削除して `profile.md` と食い違わないようにし、廃止されたキー（`setup check` が `[WARN]` で挙げたもの。`requiredSkills`・`decidePairReview`・`packs.pair` など）は合意のうえ削除する。**
     ```json
     {
       "boardUrl": "<ボードの URL。無ければ空文字>"
     }
     ```
   - 新規作成時は `~/.your-turn/config/profile.md` を次の形で書き出す（更新時は合意した行だけ `Edit` する。運用しきい値を変更した場合は `## 優先する規則` 配下に必ず正式キー名 `- 同時作業セッション上限: <整数>` の独立した箇条書き行として書く）。
     ```markdown
     # YOUR TURN!!! 運用プロフィール
     <!-- your-turn-defaults: 2 -->

     ## ボードと連携ツール
     - ボード: `config.json` の `boardUrl`（Artifact を使わない環境では「なし（会話に出力）」）
     - 課題の置き場: <選択値>
     - 連絡ツール: <選択値>
       - 読む範囲: <選択した読む範囲。未変更なら「自分宛てメンション、DM、自分が発言・開始したスレッド、担当 Issue・PR にリンクされたスレッド（新規収集は既定で直近 3 日・3 日以上空いたときは前回収集以降）」>
     - 予定ツール: <選択値>
     - メモの置き場: <フォルダパス または なし>
     - 振り返りの置き場: <フォルダパス または なし>

     ## 優先する規則
     - 委任の強さ: <標準 / 慎重 / 最小委任>
     - 会話の口調: <標準 / ギャル口調 / カスタム口調 / なし（CLAUDE.md に従う）>
     - 優先する規則: <指定があればファイルと節名。無ければ既定（同梱 stop-rules.md の 4 条件）>
     - 聞かずに進めてよい操作: なし

     ## その他の個人運用
     - <あれば箇条書き。無ければ なし>
     ```
   - **自己点検（必須）**:
     1. `python3 -B <プラグインのルート>/scripts/yt.py setup check --project "$PWD"` を実行する（必須ツール・`config.json`・`profile.md`・ボード URL の形式を確かめる）。
     2. `boardUrl` がある環境では Artifact `read_db`（`db_op: "list"`, `collection: "items"`）を 1 回実行し、ボード DB への到達を確かめる。
     3. 完了報告には、**前提条件の確認結果の要約**、点検結果（`[NG]` が無いか）、現在の **保護レベル**（手順 1 で確かめた同梱フックの有無と役割分担）、ボード到達確認の結果を簡潔に出す。`[NG]` が残っていれば解消を確認してから完了とする。
   - 最後に、日常運用はボードで選んで「Send to Claude」を押す（またはチャットで「さあやるぞ」「答えた」と送る）だけで完結すること、設定変更はいつでも `/your-turn:setup` の再実行で行えること、一時停止は `/plugin disable your-turn` で行えることを添えて終える。

出典: 推奨既定値つきの対話初期設定は pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は `skills/board/references/pstack-LICENSE.txt`）の `skills/setup-pstack/SKILL.md` を参考にした。
