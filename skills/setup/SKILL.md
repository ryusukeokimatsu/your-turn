---
name: setup
description: YOUR TURN!!! の初回キッティング・設定更新・ボードの置き場の切り替え（Artifact ⇔ 手元の boardStore）を対話で行う。環境検出に基づく推奨値（Recommended）つきの選択 UI で使う連携と Auto Mode の 2 問だけを聞き、~/.your-turn/config/ に保存して自己点検まで終える。「セットアップして」「キッティングして」「使うツールを変えたい」「Artifact に切り替えて」「手元のボードに切り替えて」と言われたとき、または未設定時の初回案内から起動。
license: MIT
---

# setup（初回キッティングと設定の更新）

YOUR TURN!!! の初期設定と差分更新を対話で行い、`~/.your-turn/config/config.json`（フック用）と `~/.your-turn/config/profile.md`（AI・人間用）に保存する。聞くのは 2 問だけにし、ほかの項目は既定値で書き出して変えたいと言われたときだけ聞く。既存の `~/.claude/CLAUDE.md`・スキル・`settings.json` を合意なく書き換えない。

## 手順

1. **環境と前提条件を確かめ、推奨値の土台を組み立てる。**
   - **前提条件の機械確認（最初に実行）**: `python3 -B <プラグインのルート>/scripts/yt.py setup check --prereq-only --project "$PWD"`（`python3` 不在［終了コード 127］や 3.9 未満なら先に Python 3.9+ の導入を `[承認後実行可]` として案内）を実行する。`[NG]` があれば何が・なぜ必要かと直し方を示し、`[承認後実行可]` は承認を得て実行を申し出る。連携先へのログインなど本人操作が要るものは、`setup` が自動で「解決する」とは書かず、手順を案内して本人の完了後に再確認する。
   - 既存の `~/.your-turn/config/config.json`・`profile.md`、個人の `~/.claude/CLAUDE.md`（または `AGENTS.md`）にある既存ボード URL・置き場・承認ルール節、Artifact ツールの利用可否、接続済み MCP や CLI を読み取る（共有リポジトリ内のファイルからはボード URL を探さない）。使う連携は機械確認の対象外なので、このセッションで見えている接続から推奨値を決める。
   - **保護レベルと既存フックの確認**: 読み取り専用で確かめ、簡潔に表示する。
     1. **保護レベルと役割分担**: 同梱フック（`session-start`・`board-guard`）は運用プロフィール場所の注入とボードの返事・整合の保護を担い、個別コマンドの実行可否は Claude Code 本体の `permissions` / `autoMode`・個人フック・対象リポジトリの CI / Rulesets が決めること、**Codex・Antigravity 単体ではフックが動かないこと**（手元の正本は `yt.py board apply` が検査すること）。
     2. **既存フックとの干渉候補**: `~/.claude/settings.json`（および作業リポジトリの `.claude/settings*.json`）・`~/.claude/hooks/` に、`Artifact`・`Bash`・`mcp__*` を `deny` や承認要求で止める既存フックがあれば、ボードの読み書きが止まりうることを指摘する。

2. **2 問の選択 UI で設定を決める。**
   - `AskUserQuestion` 等の選択ツールが使える環境では選択 UI を使い（無ければ番号付き選択）、推奨値の先頭に `(Recommended)` を付ける（更新時は現在値を先頭または明示）。既存ボード URL が別所で見つかったときは取得元と URL を示し、自分専用の個人ボードかも確認する。
   1. **使う連携先（手順 1 で接続・認証済みのものを `(Recommended)` にする）**:
      - **課題の置き場**: 検出済みの課題トラッカーやリポジトリ Issues があれば `(Recommended) <検出値>`（無ければ `(Recommended) なし`）を先頭にし、ほかや `なし` を選べるようにする。
      - **コードレビュー（PR / MR）**: リポジトリ連携が使えれば `(Recommended) 使う（自分の open PR とレビュー依頼を収集）`、無ければ `(Recommended) なし` を先頭にする。
      - **連絡ツール・予定ツール**: 接続済み MCP があればそれぞれ `(Recommended) <検出ツール>`、無ければ `(Recommended) なし` を先頭にする。
   2. **確認アラートと実行境界（Claude Code Plugin 環境で、`disableAutoMode` でないときのみ提示）**:
      - `(Recommended) Auto Mode でボードに集約する（~/.claude/settings.json に defaultMode: "auto" とボード承認環境の 1 行を差分追加し、未承認操作を分類器拒否経由でボード TODO へ返す）`
      - `~/.claude/settings.json は変更しない（現在の権限モードを維持）`
   - **聞かずに既定値で書く項目（今決めなくてよい。変更を求められたときだけ聞く）**
     - **メモの置き場 / 振り返りの置き場**: 既定 `なし`（個人 `CLAUDE.md` にフォルダ指定があればそのパス）
     - **連絡ツールの読む範囲・日数**: 既定（自分宛て・DM・自発言スレッド・担当案件リンク先、直近 3 日）
     - **同時に動かす作業セッションの数**: `config.json` の `maxWorkSessions`（既定 `5`。変えたときだけ書く）
     - **ボードの正本の置き場**: 既定は Artifact。Artifact を使えない環境、複数エージェントで 1 枚を共有するとき、または手元に置きたいと言われたときは、`config.json` に `"boardStore": "~/.your-turn/board"` と `"boardUrl": "http://127.0.0.1:8787/"` を書き、手順 3 は行わず、`yt.py board serve` で開けることを伝える
     - **止まる所**: 同梱の 4 条件のまま（`profile.md` の `## 止まる所` は `- なし`）。`- 聞かずに進める:`・`- 先に聞く:` で足し引きできることを添える

3. **ボードを用意する。**
   - 手順 2 で自分専用と確認された既存ボード URL があれば引き継ぐ。公開中 HTML と同梱 `<プラグインのルート>/skills/board/assets/board.html` の一致確認はサブエージェントかハッシュ比較で行い、`board.html` 全文を文脈に読み込まない。更新時は先に `out_dir` 付きで現在版を view してから、同じ `boardUrl` に同梱 `board.html` を `file_path` 指定・capabilities `{"db": {}, "user": {}, "room": {}}` で in-place 更新する。
   - 無ければ `artifact-capabilities` スキルを読み、同梱 `board.html` を同じ capabilities 付きで個人用 Artifact として公開する。Artifact 非対応環境では手元の置き場（手順 2）を使う。ボードを使わないときは `boardUrl` を空文字にする。

4. **設定を書き出し、自己点検を実行して完了を伝える。**
   - **既存設定の差分保護**: 既存ファイルは丸ごと上書きせず合意箇所だけを `Edit` する。`~/.claude/settings.json` 編集時の確認は合意した書き込みであることを示して Yes を選んでもらう。
   - 手順 2 で「Auto Mode でボードに集約する」が選ばれた場合（かつ `boardUrl` が空でない場合）のみ、`~/.claude/settings.json` の `"permissions"` に `"defaultMode": "auto"` を設定し、`"autoMode"` の `"environment"`（先頭 `"$defaults"` 保持）に YOUR TURN!!! ボード承認定義の 1 行が無ければ追加する（文面は `docs/configuration.md` を参照）。
   - `~/.your-turn/config/config.json` に正本キー（`boardUrl`、手元時は `boardStore` も）を書く。`setup check` が `[WARN]` で挙げた廃止キーや `profile.md` の旧記法は、合意のうえ削除・`## 止まる所` と `maxWorkSessions` へ書き直す。
   - 新規作成時は `~/.your-turn/config/profile.md` を次の形で書き出す（更新時は合意した行だけ `Edit` する）。
     ```markdown
     # YOUR TURN!!! 運用プロフィール

     ## 集める所
     - 課題の置き場: <選択値>
     - コードレビュー: <選択値>
     - 連絡ツール: <選択値>
       - 読む範囲: <未変更なら「自分宛てメンション、DM、自分が発言・開始したスレッド、担当 Issue・PR にリンクされたスレッド（新規収集は既定で直近 3 日・3 日以上空いたときは前回収集以降）」>
     - 予定ツール: <選択値>
     - メモの置き場: <フォルダパス または なし>
     - 振り返りの置き場: <フォルダパス または なし>

     ## 止まる所
     - なし
     ```
   - **自己点検（必須）**:
     1. `python3 -B <プラグインのルート>/scripts/yt.py setup check --project "$PWD"` を実行する。
     2. `boardStore` 環境では `yt.py board export --out <一時フォルダ>` を、Artifact 環境では `read_db`（`db_op: "list"`, `collection: "items"`）を 1 回実行し、正本への到達を確かめる。
     3. **前提条件の確認結果の要約**、点検結果（`[NG]` が無いか）、現在の **保護レベル**、ボード到達確認の結果を簡潔に出す（`[NG]` は解消してから完了）。日常はボードで選んで送るか「さあやるぞ」「答えた」だけで回ること、設定変更や置き場の切り替えは窓口または `/your-turn:setup`、一時停止は `/plugin disable your-turn` で行えることを添えて終える。

## 置き場の切り替え（Artifact ⇔ 手元の `boardStore`）

項目・項番（`_seq`）・返事履歴・`archive` を保ったまま正本の置き場を切り替える。Artifact の読み書きが要るため、どちらの向きも **Artifact ツールを使える Claude Code のセッション** で行う（使えないエージェントでは Claude Code の窓口または `/your-turn:setup` で伝えるよう案内して止まる）。未処理の返事があれば先に進めるかそのまま移すかを聞く。

- **Artifact → 手元の `boardStore`**:
  1. いまの `boardUrl` から `read_db`（`db_op: "list"`, `query: {"limit": 1000}`, `out_dir: <一時フォルダ>`）で `items` と `archive` を全件書き出す（続きのページがあれば揃える）。
  2. 切り替え先フォルダ（既定 `~/.your-turn/board`）に既存ファイルがあれば確認のうえ、`<boardStore>/items/<ID>.json` と `archive/<ID>.json` に項目オブジェクト（`{"data": ...}` の包みがあれば中身）を置く。
  3. `config.json` に `"boardStore": "<フォルダ>"` と `"boardUrl": "http://127.0.0.1:8787/"` を書き、手順 4 の自己点検を行い、`yt.py board serve` を案内する（元の Artifact は控えとして残る）。
- **手元の `boardStore` → Artifact**:
  1. `yt.py board export` で `items` と `--collection archive` を別々の一時フォルダへ書き出す。
  2. 切り替え先の Artifact URL を用意する（既存 URL 指定時は手順 3 と同じ要領で同梱 `board.html` に更新、未指定時は手順 3 で新規公開）。
  3. **`config.json` の `boardUrl` を書き換える前に**（`board-guard` が返事履歴つきの移行 `set` を止めないよう）、切り替え先 Artifact の既存 `items` を `read_db` で確かめ、`boardStore` に無い古い `items` の `delete` と書き出した全 `items`・`archive` の `set`（`file_path` 指定）を `write_db`（`db_op: "batch"`）で反映する。
  4. `config.json` から `boardStore` を外して `"boardUrl"` をその Artifact URL に書き換え、手順 4 の自己点検を行って完了を伝える。

出典: 推奨既定値つきの対話初期設定は pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示とライセンスの全文はリポジトリ直下の `THIRD_PARTY_NOTICES.md`）の `skills/setup-pstack/SKILL.md` を参考にした。
