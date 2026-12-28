# Changelog

Plugin の更新前に、各バージョンで利用者から見える挙動がどう変わるかを確認するための記録です（内部のリファクタリングやテスト整備のみの変更は載せません）。開発者向けの決まりの変更は、各版の「開発者向け」に分けて載せます。各バージョンは同名の Git タグ（`vX.Y.Z`）および GitHub Release と対応します。3.x 以前の版は GitHub Releases を参照してください。

## [9.1.0] - 2026-12-28

### 変更
- **自分が作成した PR の draft 解除を、条件なしで聞かずに行うようにしました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)・`skills/board/references/stop-rules.md`・`skills/work/playbooks/pr-fix.md`）。今までは `CODEOWNERS` による自動のレビュー依頼だけのときに限っていました。CI が通り、未確認事項を本文に書いたあとに解除します。`委任の強さ` が `慎重`・`最小委任` のときは、今までどおり解除の前に聞きます。
- **作業のセッションが、担当 Issue への記録を聞かずに行うようにしました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)・`skills/board/worker.md`）。本文の書き換え、完了・取消を除く状態の変更、人のメンションの無い記録コメントが対象です。依頼文に埋め込む決まりに書かれておらず、手元にスキルの無いセッションは進捗コメントの前で止まっていました。
- **`session-start` フックが、`CLAUDE_ENV_FILE` へ `CLAUDE_SESSION_ID`・`CLAUDE_TRANSCRIPT_PATH` を書き出さなくなりました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)・`scripts/yt/session_start.py`）。同梱のコードはこの 2 つを読みません。個人のスクリプトで使っている場合は、フック入力の `session_id`・`transcript_path` を読んでください。

### 修正・改善
- **窓口が「反映済みで定型の投稿操作が未実施の DONE 項目」を進められるようにしました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)・`skills/board/playbooks/collect/waiting.md`）。`board pending --plan` が出すこの区分の進め方が、手順にありませんでした。
- **ボードの保存メッセージを直しました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)・`skills/board/assets/board.html`）。`Send to Claude` ボタンがある表示では、会話で「答えた」と送る案内を出しません。ボードのページを同じ `boardUrl` に公開し直すと反映されます。
- **`- 聞かずに進めてよい操作:`・`- 定型の投稿操作:` は `## 優先する規則` の下に書いたものだけが効くことを、設定の表と setup・retro の手順に書きました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)・`docs/configuration.md`）。別の節に書いた行は読まれません。
- **`board-guard` の表示文と `-h` の usage を、実際の動きに合わせました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)）。`board-guard` は、直すまで毎回止めます（「初回だけ止める」と読める文を直しました）。`yt.py board`・`yt.py check` の usage にコマンド群の名前が出ます。
- **README と `docs/` を、判断と操作に要ることだけに絞って短くしました**（[#329](https://github.com/ryusukeokimatsu/your-turn/pull/329)。動きは変わりません）。

## [9.0.1] - 2026-12-28

### 修正・改善
- **`yt.py setup check` と文書の、コードの動きと食い違っていた説明を直しました**（[#327](https://github.com/ryusukeokimatsu/your-turn/pull/327)。動きは変わりません）:
  - `git` の表示文と `docs/configuration.md` の必須ツール: stop-check フックの未 push 確認は、`packs.github` の値によらず `git` を使います（`git` が無いと検知は働きません）。今までは `packs.github` が有効なときだけ使うと読めました。
  - `docs/output-usage.md` と `skills/retro/SKILL.md`: `retro watch add --signal stop-log:<hook>` で発火件数を数えられるのは、同梱の `board-guard`・`stop-check` と、止めた記録を `~/.your-turn/state/stop-log.jsonl` に同じ形式で追記するフックだけです。追記しないフックは常に 0 件になるため、`manual` で登録してください。
  - `docs/faq.md` の自己点検の表に、「プロフィールが空です」「ボード URL の形式が不正です」と、`gh` の不足が `[WARN]` になる場合を足しました。
  - `docs/skills.md` の `retro` の説明、`skills/setup/SKILL.md` の廃止キーの案内、`skills/board/playbooks/dispatch.md` の依頼文の行の順、`yt.py board brief --spec` のヘルプ文（`notes`）を、実際の動きに合わせました。
  - 9.0.0 の節の記述を 1 か所直しました。`yt.py setup check` が `[WARN]` で知らせるのは `config.json` に残った廃止キーだけで、`profile.md` に残った `- 外部モデル（pair）:` は知らせません。

## [9.0.0] - 2026-12-28

### 破壊的変更（ボード・窓口・記録に要らない部品を外す）
- **`principles` スキルと `pair` スキルを同梱から外しました**（[#324](https://github.com/ryusukeokimatsu/your-turn/pull/324)・`skills/`・`docs/skills.md`）:
  - 同梱スキルは `board`・`work`・`review`・`retro`・`setup`・`help` の 6 本になります。置き場の決まり `records.md` は `skills/board/references/records.md` へ移しました（`SessionStart` が注入する参照先も変わります）。
  - `config.json` の `requiredSkills`・`decidePairReview`・`packs.pair` と、`profile.md` の `- 外部モデル（pair）:` は読まれなくなります。残っていてもエラーにはなりません（`config.json` に残ったキーは、`yt.py setup check` が `[WARN]` 1 行で知らせます）。
  - ボード項目の `pair` 欄は、検査も表示もしなくなります（`decide` のおすすめ項目に `pair` 欄を求める設定は無くなります）。項目に残っている値は消しません。
  - `pair` スキルを使い続けるときは、前の版の `skills/pair` を個人スキルの置き場（`~/.claude/skills/` など）へ写して使ってください。Codex・Antigravity へ `principles`・`pair` をリンクしている場合は、リンクを外してください。
- **`path-guard` フックを外しました**（[#324](https://github.com/ryusukeokimatsu/your-turn/pull/324)・`hooks/hooks.json`・`docs/threat-model.md`）:
  - 同梱フックは `session-start`・`board-guard`・`stop-check` の 3 本になります。`~/.your-turn/state/` の直接編集の遮断と、`~/.your-turn/config/` の編集の確認は行われなくなります。止めたいときは Claude Code の `permissions` で制限してください。
  - `yt.py hook path-guard` は終了コード 2 で終わります。個人のフックや検査から呼んでいる場合は、呼び出しを外してください。
- **`yt.py retro audit` を消し、人の発言の書き出しだけを `yt.py retro messages` として残しました**（[#324](https://github.com/ryusukeokimatsu/your-turn/pull/324)・`scripts/yt/retro_messages.py`・`skills/retro/SKILL.md`・`docs/output-usage.md`）:
  - 未使用の MCP・スキル・`permissions.allow` とフック発火数の棚卸しは無くなります。フックの発火件数は、今までどおり `retro watch` の `stop-log:<hook>` で数えられます。
  - `retro audit --since <日付> --out-messages <ファイル>` は、`retro messages --since <日付> --tz <TZ> --out <ファイル>` に置き換えてください。
- **`yt.py setup check` が確かめるものを、必須ツール・設定ファイル・ボード URL の形式だけにしました**（[#324](https://github.com/ryusukeokimatsu/your-turn/pull/324)・`scripts/yt/setup_check.py`・`docs/configuration.md`）:
  - 使う連携（MCP サーバーの接続、置き場のフォルダ）とフックの配線は確かめません。引数 `--active-mcp`・`--connectors` は使えません（指定すると終了コード 2）。
- **`/your-turn:setup` が聞くことを 3 問にしました**（[#324](https://github.com/ryusukeokimatsu/your-turn/pull/324)・`skills/setup/SKILL.md`）。使う連携、止まる条件と委任の強さ、Auto Mode 連携の 3 つです。置き場のフォルダ・連絡ツールの読む範囲・会話の口調・運用しきい値は既定値で書き出し、変えたいと言ったときだけ聞きます。

### 追加・改善
- **WAITING・DONE の行に、何と答えて進んだかを出すようにしました**（[#325](https://github.com/ryusukeokimatsu/your-turn/pull/325)・`skills/board/assets/board.html`）:
  - 行の見出しに、窓口が進めた最新の返事を「You replied（いつ）: 選んだ答え — 補足の先頭 80 字」の 1 行で出します。今までは、進めた返事は返事の欄から消え、行を開いても分かりませんでした。
  - まだ進めていない返事や配送中の返事がある行と、TODO の行には出しません。ボードのページを同じ `boardUrl` に公開し直すと反映されます（`/your-turn:setup` の再実行でも更新できます）。
- **止まる 4 条件を「下限」から「既定」に変え、聞かずに進めてよい操作を `profile.md` に書けるようにしました**（[#325](https://github.com/ryusukeokimatsu/your-turn/pull/325)・`skills/board/references/stop-rules.md`・`skills/board/worker.md`・`scripts/yt/board_brief.py`・`docs/configuration.md`）:
  - `profile.md` の `## 優先する規則` に `- 聞かずに進めてよい操作:`（続きは字下げした箇条書き）を書くと、そこに書かれた操作は 4 条件に当たっても聞かずに進め、行ったことを報告します。書かなければ今までと同じです。
  - 有効なのは、操作と範囲（対象のリポジトリ・置き場・条件）の両方が読み取れる行だけです。当てはまるか迷う操作は 4 条件に戻して聞きます。
  - `yt.py board brief dispatch` が、その行を作業のセッションへの依頼文にそのまま埋めます。作業のセッションの決まりの「マージできる状態で止まる」「ボードで承認したときだけ行う」からも、その行の操作だけを外します。
  - この行は AI が自分から聞くのをやめるだけで、Claude Code 本体の設定で止まる操作はボードに来ます。
  - `委任の強さ`（`標準`・`慎重`・`最小委任`）で既定より厳しくする設定は変わりません。

### 開発者向け
- `scripts/plugin.test.sh` の検査を、同梱スキル 6 本・`PreToolUse` フック 1 本に合わせました。`setup check` と文書の前提条件の突き合わせは、必須ツール（`python3`・`gh`・`git`）だけを対象にします（[#324](https://github.com/ryusukeokimatsu/your-turn/pull/324)）。

## [8.0.0] - 2026-12-28

### 破壊的変更（振り返りの集計を消し、読む記録の一覧と台帳だけを残す）
- **`yt.py retro insights` から、採用率・4 象限・トレンド・委譲マップ（要仕組み化候補を含む）・見送りノイズ源の集計を消しました**（[#321](https://github.com/ryusukeokimatsu/your-turn/pull/321)・`scripts/yt/decisions.py`・`docs/output-usage.md`・`skills/retro/SKILL.md`）:
  - 出すものは、修正して採用・別案・補足メモ付きの返事の一覧、ボード外の記録（合意・自律実行の失敗）の一覧、ガードレール・文書ルールの台帳の 3 つです。
  - `--json` のキーは `total`・`unresolvedChoice`・`steeringExamples`・`nonBoard`・`window`・`watches`（`--board` 指定時は `synced`・`reconcile` を追加）になります。`adoptionRate`・`overall`・`trend`・`delegationMap`・`noiseSources`・`health` などのキーは無くなります。
  - オプション `--nudge`・`--record`・`--profile`・`--days`・`--strict` を消しました（指定すると終了コード 2）。判断履歴の同期（`--board`・`--reconcile`）とカーソルの更新（`--update-cursor`・`--measured-item`）は変わりません。
  - 領域（`domain`）と結果（`outcome`）ごとの件数が要るときは、`docs/output-usage.md` の `jq` の例で `decisions-YYYY-MM.jsonl` から数えます。
- **`yt.py retro reversals` を消しました**（[#321](https://github.com/ryusukeokimatsu/your-turn/pull/321)）。`profile.md` の `- 撤回判定ウィンドウ:` は読まれなくなります（行が残っていてもエラーにはなりません）。
- **`yt.py retro watch` から、判断履歴への正規表現の監視を消しました**（[#321](https://github.com/ryusukeokimatsu/your-turn/pull/321)）:
  - `--signal watch`・`--match`・`--seed-id`・`--allow-zero-baseline`・`--reply-only` は使えません。`--signal` の既定は `manual` になり、フックの発火件数を数える `stop-log:<hook>` は今までどおり使えます。
  - 前の版で登録した正規表現の監視は消さず、`manual`（振り返りのときに人が要否を確かめる項目）として出します。
- **集める回の振り返りの催促を消しました**（[#321](https://github.com/ryusukeokimatsu/your-turn/pull/321)・`skills/board/playbooks/collect.md`）。`profile.md` の `- 振り返りの促し:` は読まれなくなります。計測日が来た待ち項目を TODO に出す動きは変わりません。
- 個人の振り返り手順書・`profile.md`・外部スクリプトが `retro reversals`、`retro insights --nudge`、消した JSON のキーを使っている場合は、`retro insights` の一覧を読む手順に置き換えてください。

### 追加・改善
- **窓口が会話でだけ人に問いを出したターンを、`stop-check` が 1 回止めるようにしました**（[#322](https://github.com/ryusukeokimatsu/your-turn/pull/322)・`scripts/yt/stop_check.py`・`docs/threat-model.md`）:
  - 窓口のセッション（`board hub set` で記録した ID が、いまの窓口の ID と同じセッション）で、最後の応答に人への問いの行があり、同じターンにボードへの書き込みが無いときに、問いを TODO に載せるよう返します。
  - 問いの行は、行末が `?` / `？`、または「〜ますか」「〜でしょうか」「〜ですか」で終わる行です。コードブロック・引用・表・見出し・ボードの項番で始まる箇条書き・「」で閉じる行は読みません。
  - 止めるのは 1 回だけです。会話ですぐ答えが返る確認だけなら、そのまま停止を続行できます。Stop フックの入力に `last_assistant_message` が無い Claude Code では働きません。

### 開発者向け
- PR テンプレートと `CONTRIBUTING.md` の計測値の項目を、「採用率と撤回」から「人が直した件数と自律実行の失敗の件数」に変えました（[#321](https://github.com/ryusukeokimatsu/your-turn/pull/321)）。

## [7.0.11] - 2026-12-25

### 修正・改善
- **優先規則が AI 実行を許した定型の投稿操作を、作業のセッションが禁止と読んで落とさないようにしました**（[#318](https://github.com/ryusukeokimatsu/your-turn/pull/318)・`docs/configuration.md`）:
  - `profile.md` の `## 優先する規則` に `- 定型の投稿操作:` を書くと、`board brief dispatch` がその箇所をそのまま依頼文に埋め、人への投稿の禁止の対象外と書きます。書かないときの依頼文は変わりません。
  - 集める回の `check done` が、反映を済ませた（`release_deploy`）DONE の項目のうち、`detail` に `定型操作: 済み` の行が無いものを出します。
- **送信の判断を聞く項目で、送る文面を `detail` に入れない書き込みを止めるようにしました**（[#318](https://github.com/ryusukeokimatsu/your-turn/pull/318)）。`ask`・`userAction`・`choices` が文面の送信判断を求めるのに、`detail` に `---` の区切り節（見出し付きの開きの行・空でない本文・閉じの行）が無い書き込みを、`board writes` と `board-guard` が止めます。本文なしの `approve` や、送信の判断を聞かない項目は止めません。

## [7.0.10] - 2026-12-25

### 修正・改善
- **ボードの問い（`ask`）の文を選んでコピーでき、中のリンクを押せるようにしました**（[#316](https://github.com/ryusukeokimatsu/your-turn/pull/316)・`skills/board/assets/board.html`）:
  - 問いの URL をリンクに、`` ` `` で囲んだ部分をコードとして出します。前の決まりで書かれた複数行の問いも、改行のまま出します。
  - 問いの上ではドラッグで行を動かさず、文を選べます。文を選んだあとのクリックでは行を開閉しません。
- **ボードに書くときに、長い問いと表にならない表を止めるようにしました**（[#316](https://github.com/ryusukeokimatsu/your-turn/pull/316)）:
  - `ask`・`userAction` を書き換える書き込みで、120 字を超えるもの、改行・URL・コードを含むものを止めます。手順・URL・コマンドは `detail`（URL は `links`）に書きます。
  - `detail` を書き換える書き込みで、区切り行の無い表、見出しと区切り行の列の数が違う表、引用の中の表、全角の `｜` を使った表を止めます。
  - これらを書き換えない書き込み（`rank` だけの更新など）では、前からある項目を止めません。

## [7.0.9] - 2026-12-25

### 修正・改善
- **作業のセッションが問いを書き換えた項目を、TODO に出すようにしました**（[#311](https://github.com/ryusukeokimatsu/your-turn/pull/311)・`skills/board/assets/board.html`）:
  - これまでは、配送した返事を作業のセッションが進めたあとに問いを書き換えると、前の配送の印が残り、新しい問いが「回し済み」として WAITING に隠れることがありました。
  - 配送した返事が処理済みで、そのあと問い（`askVersion`）が変わった項目は、回し済みとして扱わず TODO に出します。配送したばかりで問いが同じ項目は、今までどおり WAITING に出します。

## [7.0.8] - 2026-12-24

### 修正・改善
- **ボードの項目の説明（`detail`）で、表・引用・取り消し線・チェックの印を出すようにしました**（`skills/board/assets/board.html`）:
  - 2 行目が `|---|---|` のような区切りの行の表を、枠線つきの表で出します。`:---`・`---:`・`:---:` の揃え、セルの中の太字・コード・リンク、セルの中の `\|` に対応します。列の数がそろわないときは、今までどおり文のまま出します。幅が足りないときは、表だけ横にスクロールします。
  - 行頭が `>` の行は引用として、`~~ ~~` は取り消し線として出します。`- [ ]`・`- [x]` は、押せない印（☐・☑）で出します。
  - 投稿の下書きを囲む `---` の行は、表にも線にもせず、今までどおり文として出します。HTML のタグは、今までどおり要素にしません。
- **mermaid の図が描けなかったときに、その理由を図の元のコードの下に出すようにしました**（`skills/board/assets/board.html`）。描画の仕組みを読み込めなかったのか、図の書き方に誤りがあるのかが分かります。

## [7.0.7] - 2026-12-24

### 修正・改善
- **ボードの項目の説明（`detail`）に書いた mermaid の図を、図として描くようにしました**（[#305](https://github.com/ryusukeokimatsu/your-turn/pull/305)・`skills/board/assets/board.html`）:
  - 言語に `mermaid` を指定したコードの囲みを、SVG の図として出します。表示側に mermaid が無いときは、版を固定した cdnjs の mermaid 13.0.0 を、図が要るときだけ 1 回読みます（SRI 付き・`securityLevel: "strict"`）。
  - 項目がデータの更新で描き直されても、図はすぐ出たままです。明暗のテーマに合わせて色を描き分け、狭い画面では横にスクロールします。
  - 構文が誤っている図や、読み込めなかった図は、その囲みだけコードのまま出します。ほかの項目の表示は止めません。
- **作業のセッションは、流れ・分岐・前後関係・構成のように図にすると判断が速い内容を、`detail` に mermaid の図で載せるようにしました**（[#305](https://github.com/ryusukeokimatsu/your-turn/pull/305)・`skills/board/references/items.md`・`skills/board/worker.md`）。文章の箇条書きで足りるものまで図にはしません。
- **`detail` のコードの囲みを、書かれたまま整形して出すようにしました**（[#306](https://github.com/ryusukeokimatsu/your-turn/pull/306)・`skills/board/assets/board.html`）:
  - これまでは、mermaid 以外のコードの囲みが文として出ていました。そのため、改行と字下げが崩れ、中の `-` や `**` が箇条書きや太字として扱われていました。
  - 閉じた囲みは、中身を 1 つの整形済みの枠にそのまま出します。閉じていない囲みは、今までどおり文として出します。

## [7.0.6] - 2026-12-23

### 修正・改善
- **`board writes` に一部だけの書き出しを渡しても、項番の `_seq` を小さい値で書き戻さないようにしました**（[#302](https://github.com/ryusukeokimatsu/your-turn/pull/302)・`scripts/yt/board.py`）:
  - これまでは、`read_db` で 1 件だけ書き出して渡すと、その中の最大の項番で `_seq` を書き戻していました。そのまま書き込むと、次に振る項番が使った番号と重なりました。
  - 項番の付いた項目があるのに `_seq` が無い書き出しは、一部だけの書き出しと見なします。このとき `_seq` は書きません。新しく項番を振る項目があれば、全件を書き出し直すよう理由を出して止まります。
- **作業のセッションは、おすすめを左右する事実を、別のサブエージェントに反証させてから TODO に載せるようにしました**（[#301](https://github.com/ryusukeokimatsu/your-turn/pull/301)・`skills/board/worker.md`）:
  - 反証役には結論もおすすめも渡さず、主張と見るべきパスだけを渡して、反する証拠を探してもらいます。反証が出たら直し、確かめきれない主張は未確認として扱います。
  - 項目の `detail` には、`根拠:` の次の行に `反証の確認: 済み` か `反証の確認: 未確認（確かめられなかった主張）` を残します。

## [7.0.5] - 2026-12-23

### 修正・改善
- **窓口は、合図や「答えた」を受けたらすぐ返事を PROCESSING にするようにしました**（[#297](https://github.com/ryusukeokimatsu/your-turn/pull/297)・`skills/board/SKILL.md`・`skills/board/playbooks/answer.md`・`scripts/yt/board.py`）:
  - 窓口は、サブエージェントに任せる前に、`read_db`・`yt.py board mark-sent`・`write_db` の 3 手でロックします。これまでのように、サブエージェントが立ち上がるまで REPLIED のまま残り、送り直せてしまうことはありません。
  - `mark-sent` はロックの時刻を標準エラーに出します。窓口はその値を依頼文に写します。
  - 窓口のロックのあとに保存された返事は、任された側が追加でロックします。
- **作業のセッションへの連絡文に入れる窓口の ID は、yt が埋めるようにしました**（[#297](https://github.com/ryusukeokimatsu/your-turn/pull/297)・`scripts/yt/board_brief.py`・`skills/board/playbooks/dispatch.md`・`skills/board/playbooks/switch.md`）:
  - 窓口は、セッションごとに `yt.py board hub set <ID>` で自分の ID を記録します。
  - `yt.py board brief dispatch|forward|retarget` が、記録した ID を埋めた連絡文を出します。dispatch では `worker.md` の箇条書きも埋めます。`--hub` を付けると、その ID が記録と違うときに止まります。
- **PR の項目の `state` に、ブランチ名などコミットの SHA でない値が入らないようにしました**（[#297](https://github.com/ryusukeokimatsu/your-turn/pull/297)・`scripts/yt/board.py`）:
  - `state` の head が 40 桁の SHA でないとき、`board writes` が PR の URL から今の版に置き換えます。
  - 今の版を取れないときだけ、直し方を添えて止まります。

## [7.0.4] - 2026-12-23

### 修正・改善
- **ボードの「Send to Claude」は窓口に合図を送るだけになり、PROCESSING は窓口が処理を始めたときだけ出るようにしました**（[#292](https://github.com/ryusukeokimatsu/your-turn/pull/292)・`skills/board/assets/board.html`・`skills/board/playbooks/answer.md`・`skills/board/SKILL.md`・`skills/board/worker.md`）:
  - これまではページが送る前に項目を PROCESSING にしていたため、確認ダイアログで Cancel すると PROCESSING のまま残りました。いまは送っても項目の状態は変わらず、Cancel や送信の失敗のあとも REPLIED のまま、もう一度送れます。
  - `Release` ボタン（行ごとと `Release (N)`）と 30 秒の待ちを外しました。PROCESSING のまま止まった項目（旧版のページが付けた印を含む）は、窓口が次の回で読みます。REPLIED があれば「Send to Claude」、無ければ会話の「答えた」で進みます。
  - 窓口は、合図でも「答えた」でも、最初に `yt.py board mark-sent` で PROCESSING にしてから返事を読みます。ロックしたあとに書き出し直すので、ロックの直前にページで取り消した返事や書き直した返事を、古い内容のまま進めません。前の回のロックが残る項目は、元の置き場で済んでいないかを確かめてから進めます。
  - 状態ごとの書き手（REPLIED はページ、PROCESSING・Dispatched・済みは窓口）の表を、`board.html` の冒頭コメントに置きました。

## [7.0.3] - 2026-12-23

### 修正・改善
- **ユーザーが行う操作が残る項目を、TODO 以外に置けないようにしました**（[#287](https://github.com/ryusukeokimatsu/your-turn/pull/287)・`scripts/yt/board.py`・`scripts/yt/board_guard.py`・`scripts/yt/board_check.py`・`skills/board/references/items.md`・`skills/board/worker.md`）:
  - スレッドの resolve などユーザーの操作が残る項目は、その操作を `userAction` と `ask` に書いて TODO に置きます。`board writes` と `board-guard` は、`userAction` が残る項目を TODO 以外に置く書き込みと、`ask` に操作が無い書き込みを止めます。`check missing` は書き込み後の漏れを出します。
  - 返事を進めるサブエージェントの報告では、ユーザーに残った操作を `board writes` の「ユーザーの操作:」の行から書きます。
- **作業セッションが人に出す文面の下書きで、参照の URL を落とさないようにしました**（[#289](https://github.com/ryusukeokimatsu/your-turn/pull/289)・`skills/board/worker.md`・`skills/board/references/items.md`）。

## [7.0.2] - 2026-12-23

### 修正・改善
- **ボードの「Send to Claude」を確認ダイアログで Cancel しても、PROCESSING からすぐ戻せるようにしました**（[#284](https://github.com/ryusukeokimatsu/your-turn/pull/284)・`skills/board/assets/board.html`・`skills/board/playbooks/answer.md`）:
  - Cancel はページに知らされないため、これまでは項目が PROCESSING のまま 15 分戻らず、送信ボタンも消えていました。`Release` が出るまでを 30 秒に縮め、PROCESSING の区切りにも `Release (N)` を置きました。送信後の表示と PROCESSING の行で、Cancel したときの戻し方を案内します。
  - 送信の状態通知（`onStatus`）で失敗が届いたときも、送信が失敗したときと同じくロックを自動で外します。

## [7.0.1] - 2026-12-22

### 修正・改善
- **Slack 収集のチャンネル内メンション検索クエリと未検証時の扱いを明記しました**（[#281](https://github.com/ryusukeokimatsu/your-turn/pull/281)・`skills/board/playbooks/collect/chat.md`）:
  - Slack MCP（`slack_search_public_and_private` 等）でチャンネル内の自分宛てメンションを検索するとき、`<@ユーザーID>` を `filters` ではなく `keywords` に入れ、`channel_types: "public_channel,private_channel"`・`include_bots: false`・`-from:<@ユーザーID>`・`sort: "timestamp"` を指定して DM と分けて検索する手順を追加しました。
  - 検索失敗や対象範囲の未検証時に 0 件扱いせず、未確認の理由を添えてレシートの該当発生源を `status: "unverified"` として残す手順を追加しました。
- **窓口引き継ぎ時の最新状態再読込とプラグイン更新時の復旧手順を追加しました**（[#280](https://github.com/ryusukeokimatsu/your-turn/pull/280)・`skills/board/playbooks/switch.md`・`skills/board/worker.md`・`skills/board/playbooks/dispatch.md`・`docs/faq.md`）:
  - 窓口引き継ぎ時の宛先変更連絡では新窓口自身の ID のみ記載して `get_session` 戻り値と一致確認し、報告を送り直す作業セッションは PR・Issue の最新状態を読み直して（`packs.github` 有効時は `yt.py github inspect-pr` の結果を添えて）報告するよう明記しました。
  - プラグイン更新後の旧キャッシュ削除で既存セッションが `Plugin directory does not exist` で停止する事象について、原因と新しいセッションでの立て直し手順を追記しました。

## [7.0.0] - 2026-12-20

### 破壊的変更（毎 Bash フックの廃止と yt retro サブコマンドの整理）
- **`PostToolUse` / `PostToolUseFailure` の毎 `Bash` フック（`post-bash`・`post-bash-failure`）を廃止し、未 push コミット検知を `Stop` 時 1 回の増分走査へ一本化しました**（[#278](https://github.com/ryusukeokimatsu/your-turn/issues/278)・`hooks/hooks.json`・`scripts/yt/stop_check.py`・`scripts/yt/cli.py`・`scripts/yt/setup_check.py`・`skills/help/SKILL.md`・`docs/threat-model.md`）:
  - 同梱フックは `session-start`・`board-guard`・`path-guard`・`stop-check` の 4 本になり、日常の `Bash` 実行ごとの Python プロセス起動が発生しなくなります。
  - `stop-check` は `Stop` 発火時に `transcript_path`（および同一セッションの `subagents/*.jsonl`）の前回オフセット以降を増分走査してセッション内の `git commit` 実行ブランチを検出し、リモートへの未 push コミットが残っている場合のみ通知します。
- **`yt.py retro` を役割とデータ源が直交する 5 サブコマンド（`insights`・`reversals`・`audit`・`record`・`watch`）へ整理しました**（[#278](https://github.com/ryusukeokimatsu/your-turn/issues/278)・`scripts/yt/decisions.py`・`scripts/yt/retro_reversals.py`・`scripts/yt/retro_audit.py`・`scripts/yt/cli.py`・`skills/retro/SKILL.md`・`skills/board/playbooks/collect.md`・`docs/`）:
  - 旧 `retro summary`・`retro sync-decisions`・`retro nudge` を `retro insights` に統合しました（推奨採用率と非採用一覧を標準出力・JSON に含め、`--since-cursor` で前回カーソル以降の集計、`--update-cursor`・`--measured-item` でカーソル更新、`--board <dir>`・`--reconcile` でボード書き出し同期、`--nudge`・`--record` で収集末尾の振り返り促し判定を行います）。
  - 旧 `retro collect`（`replies.jsonl` 生成と重複スキル走査）および開発者向け窓口プロファイラだった `retro metrics` を削除し、期間内の人の発言抽出は `retro audit --out-messages <path>` の 1 パス走査へ統合しました。
  - `retro reversals` から旧 `--replies`・`--messages`・`--digest` オプションを廃止し、`~/.your-turn/state/decisions-YYYY-MM.jsonl` の直接読み取りに一本化しました。
  - 個人の振り返り手順書・`profile.md`・外部スクリプトで旧サブコマンドを参照している場合は、`retro summary` → `retro insights`（前回カーソル以降は `--since-cursor`）、`retro sync-decisions --board` → `retro insights --board`、`retro nudge` → `retro insights --nudge`、`retro collect` → `retro audit --out-messages`、`retro metrics` → `retro audit`（スキル・フック棚卸し）または手元のトランスクリプト集計スクリプトへ置き換えてください。

### 開発者向け
- `scripts/yt/retro_collect.py` の削除に伴い、ボード回答抽出・推奨照合・`compute_ask_version` 等の共有ヘルパーを `scripts/yt/decisions.py`（`board.py`・`board_guard.py`・`retro_reversals.py` から参照）へ、スキル利用判定と人の発言抽出ヘルパーを `scripts/yt/retro_audit.py` へ移しました。

## [6.0.0] - 2026-12-19

### 破壊的変更（設定と内部状態の `~/.your-turn/` 配下への一元化）
- **`your-turn` が手元に生成・参照する設定と内部状態の既定パスを `~/.your-turn/` 配下 1 か所に集約しました**（`scripts/yt/config.py`・`scripts/yt/stop_log.py`・`scripts/yt/path_guard.py`・`skills/`・`docs/`・`README.md`・`README.en.md`・`CONTRIBUTING.md`）:
  - 設定ファイルの既定置き場を `~/.your-turn/config/`（`config.json`・`profile.md`、旧 `~/.config/your-turn/`）へ変更しました。`path-guard` は引き続き設定の編集を本人確認（`ask`）にします。
  - 内部状態の既定置き場を `~/.your-turn/state/`（旧 `~/.local/state/your-turn/`・`~/.local/state/board-guard/`・`~/.local/state/stop-log/stop-log.jsonl`）へ統合し、判断履歴（`decisions-*.jsonl`）・ボード写し（`board-snapshots/`）・未 push 検知（`stop-check/`）・停止ログ（`stop-log.jsonl`）をすべて同フォルダ内で管理して `path-guard` が直接編集を `deny` で遮断するようにしました。
  - 旧パスへの自動フォールバックは持たず、アンインストール時のローカル削除は `rm -rf ~/.your-turn` の 1 コマンドで完結します。v5.x から更新する場合は、旧 `~/.config/your-turn/` を `~/.your-turn/config/` へ、旧 `~/.local/state/your-turn/`（および必要なら `stop-log.jsonl`）を `~/.your-turn/state/` へ移動し、`~/.claude/settings.json` の `permissions.allow` に `Read(~/.config/your-turn/**)` を設定している場合は `Read(~/.your-turn/config/**)` に書き換えてください。

## [5.0.6] - 2026-12-19

### 追加・改善
- **前日以前の DONE 退避を行う `yt.py board archive` を追加し、収集時の不要な手順書読み込みを省きました**（`scripts/yt/board.py`・`scripts/yt/cli.py`・`skills/board/playbooks/collect.md`・`skills/board/playbooks/collect/cleanup.md`）:
  - `--candidates` で時差（`--tz`）・開存対象（`--active-ids`）・同ターンの再オープン（`--changes`）・未処理返事・`--keep-user-done` を考慮した退避対象 ID を判定し、`--out` で旧形式 `repliedAt` の `replies` 配列変換と既存 `archive` 文書との履歴重複除去マージを行った `file_path` 付きの `set`（`archive`）＋`delete`（`items`）バッチを 1 回で出力できるようにしました。
  - `collect.md` の収集サブエージェント分担に軽量モデル可の指定を揃え、ボード書き出しの依頼文と未処理返事の扱いを直接記載して収集回での `answer.md` 読み込みを不要にしました。

### 修正
- **公開済み Artifact HTML の自動更新（`board.html`）・重複起票統合・同一バッチ競合・ドキュメント整合を修正しました**（`skills/board/`・`skills/setup/SKILL.md`・`skills/retro/SKILL.md`・`scripts/yt/board.py`・`scripts/yt/board_guard.py`・`scripts/yt/board_check.py`・`docs/`・`CONTRIBUTING.md`）:
  - 既存 `boardUrl` の HTML を in-place 更新する際に未閲覧による publish 拒否を避けるため、先に `out_dir` 付きで現在版を view してから `file_path` 指定で更新する手順に統一しました。
  - `yt.py board writes` で新規 ID（`column` 省略）が既存の `WAITING`・`DONE` 項目に合流した際に `column: "you"` と `askVersion` が補完されない不具合を修正し、すでに回答待ち・保留中（`TODO` / `ON HOLD`）の既存項目への別件衝突や稼働中 `session` の別 PR 待ち上書きをエラーで止めて Q1/Q2 統合を案内するようにしました（あわせて `board-guard` で同一バッチ内の同一項目への複数操作共存および並行再オープン済み非 DONE 項目の `delete` を遮断し、`#!` ハッシュバン URL の識別保持にも対応）。
  - リモートセッション ID（`session_...`）とローカル UUID の区別、`worker.md` 直接更新時の `recommendedChoice`・PR `state` 形式、`check missing --receipt` での `--out` レシート読込、および `CONTRIBUTING.md`・`docs/` の版検査箇所・`requiredSkills` 空配列不可・コマンド一覧の記載を現行実装に揃えました。

## [5.0.5] - 2026-12-19

### 追加・改善
- **ボードのヘッダーに版番号（`YOUR TURN!!! v5.0.5`）を表示し、プラグイン更新時に公開済み Artifact HTML が自動追従するようにしました**（`skills/board/assets/board.html`・`skills/board/playbooks/collect.md`・`scripts/yt/board.py`・`scripts/plugin.test.sh`・`docs/uninstall.md`）:
  - `board.html` の `YOUR TURN!!!` の右横に半角スペースあけて現在の版番号（`vX.Y.Z`）を表示し、`plugin.json` の `version` と常に一致することを `plugin.test.sh` で機械検査するようにしました。
  - `yt.py board html-status` と `yt.py board receipt --html-synced` を追加し、同梱 `board.html` の SHA-256（`htmlSha256`）が変わった版では、次回のボード更新（「さあやるぞ」「更新して」）で既存の `boardUrl` を URL と保存済み項目を保ったまま自動で in-place `update` するようにしました。

## [5.0.4] - 2026-12-19

### 修正・改善
- **`/your-turn:setup` を推奨値（`(Recommended)`）つきの 2 段インタラクティブ設定に刷新し、Auto Mode 連携もその場で選べるようにしました**（`skills/setup/SKILL.md`・`scripts/yt/setup_check.py`・`docs/configuration.md`・`docs/faq.md`・`docs/uninstall.md`）:
  - 第 1 段で好みが分かれる基本項目（Claude Code の Auto Mode ボード集約設定 `defaultMode: "auto"`・委任の強さ・GitHub PR 連携と課題トラッカー・連絡/予定ツール・外部モデル `pair`・会話の口調）を `AskUserQuestion` 等の選択 UI で選び、続けて第 2 段で希望者のみ詳細項目（置き場フォルダ・連絡の読む範囲・`decidePairReview`・同時作業セッション上限・撤回判定ウィンドウ・振り返りの促し・`requiredSkills` 等）も対話形式で設定できるようにしました。
  - `docs/configuration.md` に未承認操作を分類器拒否経由でボードの `TODO` へ集約するための `permissions.defaultMode: "auto"` と条件付き `autoMode.environment` の設定例を追加し、`yt.py setup check` で空配列の `requiredSkills` を検出するようにしました。
- **共通スキルの本線フローから特定サービス・モデル名を剥がし、末端のアダプタファイルへ隔離しました**（`skills/board/`・`skills/work/`・`skills/pair/`・`scripts/yt/`）:
  - `board/SKILL.md`・`answer.md`・`switch.md`・`dispatch.md`・`collect.md`・`items.md`・`work/SKILL.md`・`build.md`・`decide.md`・`pair/SKILL.md` の共通手順を抽象役割での記述に統一し、ツール固有の API 引数・ID 形式・CLI 呼び出し作法を `collect/` および `pair/references/partners/` の各アダプタに集約しました。あわせて `chatwork-`・`discord-`・`teams-` の連絡ツール項目 ID を `board-guard`・`board_check`・`decisions`・`retro_reversals` で `slack-` と同等に扱うようにしました。
- **全文監査で見つかった配送中項目の追伸ロック・退避履歴・棚卸し監査の不整合を修正しました**（`skills/board/assets/board.html`・`skills/board/playbooks/collect/cleanup.md`・`scripts/yt/board.py`・`scripts/yt/board_guard.py`・`scripts/yt/retro_audit.py`・`scripts/yt/retro_metrics.py`）:
  - 作業セッションへ配送中（`forwardedAt > handledAt`）の項目に新しい追伸返事（`repliedAt > forwardedAt`）が保存されたとき、`board.html` の「Send to Claude」および `yt.py board mark-sent` で送信・ロックできるようにし、作業セッションの直接 `update` で `handledAt` を完了にする際の `forwardedAt: ""` クリアを徹底しました。
  - `collect/cleanup.md` の `archive` 退避コピー対象に `undoneReplies` および v5 構造化欄を追加し、`retro_audit.py`・`retro_metrics.py` の `--tz Z` 対応と未検証個人フックの誤った「発火 0 件」計上防止を入れました。

## [5.0.3] - 2026-12-19

### 修正・改善
- **ボード返事の競合・差し替え防止と判断進行の整合を強化しました**（`hooks/hooks.json`・`scripts/yt/board.py`・`scripts/yt/board_guard.py`・`scripts/yt/setup_check.py`・`skills/board/assets/board.html`・`skills/board/worker.md`）:
  - `board-guard` の対象マッチャに `ArtifactData` を追加し、`collection: "items"` への未対応 `db_op`（`str_replace` 等）、`handledAt` の巻き戻し、および未処理返事がある項目の `url`・`state`・`diffSha256` 差し替えを遮断するようにしました。
  - `board writes` で `ask`・`column`・`choices` を変えず `handled` も指定しない部分更新では `handledAt` を出力パッチに含めないようにし、並行セッションの完了時刻を上書きしないようにしました。
  - `board pending --plan` で返事保存後に対象の `state` や `askVersion` が変わっていた場合は `stale: true` を付けて作業セッションへの自動転送を止め、窓口での再確認（`handle_in_hub`）へ回すようにしました。
  - `board.html` の `saveReply` で全列の `ask` 変更および別タブで先に保存された `repliedAt` の上書きを防止し、作業セッションが返事を自分でポーリングするときも送信確定済み（`sentAt` / `sentRepliedAt`）を確認するようにしました。
- **判断履歴・振り返り集計の計器精度を修正しました**（`scripts/yt/decisions.py`・`scripts/yt/retro_collect.py`・`scripts/yt/retro_reversals.py`）:
  - `domain` が `pr_merge` / `release_deploy` / `external_post` / `design_policy` の項目で `stopReason: "routine"` が指定されても対応する安全下限へ昇格し、マージや外部投稿が AI 委譲候補に混入しないようにしました。
  - 単一項目に対する複数回の保留（`あとで`）が見送りノイズ源（`noiseSources`）やしきい値を水増ししないよう項目 ID 単位で集計し、`retro watch` の再発件数から登録時の種項目（`seedId`）と導入前ベースライン項目の自己再発を除外しました。
  - `retro record` の同日・同一内容の重複追記を防止し、`retro reversals` で直前成熟コホートの確定撤回項目への `--cause` 指定に対応するとともに `test:` / `docs:` 等のコミット題名に含まれる `revert` 語の誤検出を除外しました。
- **スキル指示とドキュメントを簡素化しました**（`README.md`・`README.en.md`・`docs/`・`skills/`）:
  - `README.md` / `README.en.md` の価値説明と Zenn 計測記事への導線を整理し、`docs/output-usage.md` を 4 つの具体的な活用例（AI 委任・ガードレール化・他リポジトリへの横展開・不要制約とノイズの削除）から始まる構成に改訂しました。
  - `skills/` 配下から個別事象のパッチ記述・固定サブエージェントモデル指定・字数や箱数の数値縛り・移行期の旧版表現を削り、`retro` のタイムゾーン指定（`--tz`）を揃えました。

## [5.0.2] - 2026-12-19

### 修正・改善
- **ボード進行・ブラウザ UI・未 push 検知の競合と境界を修正しました**（`scripts/yt/board.py`・`scripts/yt/board_guard.py`・`scripts/yt/stop_check.py`・`skills/board/assets/board.html`・`skills/board/playbooks/answer.md`）:
  - 作業セッションへの中継記録（`forwarded: true`）だけの更新で `handledAt` を出力パッチに含めないようにし、並行して先に完了した作業セッションの `handledAt` を古い値で巻き戻さないようにしました（`board-guard` でも処理済み返事への遅れた `forwardedAt` 上書きを遮断）。
  - `board.html` の `saveReply` で開いた時点の `state`・`diffSha256` が変わっていたときも保存を止めて最新版の再確認を求めるようにし、複数件「Send to Claude」の部分失敗時は全書き込みの確定を待ってから成功分の `PROCESSING` ロックを解除するようにしました。
  - `dispatch_session` に補足（`replyNote`）が付いている場合、起動前に質問・前提変更・開始保留でないかを確認する手順を `answer.md` に明記しました。
  - `stop-check` で上流追跡（`@{u}`）が未設定の新規ブランチでも、リモートを持つリポジトリなら初回未 push コミット（`--not --remotes`）を検知するようにし、通知文面にも止まる条件・委任の強さの確認を添えました。
- **判断履歴・ガードレール監視・振り返り集計の計器精度と文書整合を改善しました**（`scripts/yt/decisions.py`・`scripts/yt/retro_collect.py`・`scripts/yt/retro_reversals.py`・`scripts/yt/retro_metrics.py`・`docs/threat-model.md`・`docs/lifecycle.md`）:
  - ボードで「Undo reply」した返事を `undoneReplies` で追跡し、すでに `decisions-YYYY-MM.jsonl` に同期済みだった場合も追記専用の取消レコード（`undone: true`）で採用率・非採用数の集計母数から除外するようにしました。
  - `yt.py retro watch` の `--signal stop-log:<hook>` で同梱フックの短縮名（`board-guard` / `path-guard` / `stop-check`）を正式記録名 `your-turn:<hook>` に正規化し、稼働中のガードが「発火 0 件（廃止候補）」と誤判定されないようにしました。
  - `multiRoundBoardCount`（複数往復合意）から見送り（`deferred`）のみの項目を除外し、`retro metrics` の窓口判定から `work` 作業セッションおよび単一項目 `get` 読み取りを除外しました。また `retro collect` / `summary` / `insights` / `reversals` に `--tz`（日付境界の時差指定）を追加しました。
  - `docs/threat-model.md` と `docs/lifecycle.md` の `board-guard` 検査欄表記を実装に合わせ、`onFailure: "block"` が有効となる Claude Code の版要件（v2.1.295 以降）を明記しました。

## [5.0.1] - 2026-12-18

### 修正・改善
- `yt.py setup check` の `git` 必須理由文と `skills/board/worker.md` の手順説明に残っていた旧停止ゲート・事前検査表記を v5.0.0 のフック構成（`stop-check`・フック/ガード遮断時の聞き直し）に揃えました。

## [5.0.0] - 2026-12-18

### 破壊的変更（外部プロダクト束縛の撤廃と「判断・ガードレール循環」への集中）
- **外部 CLI / MCP コマンド束縛（`stop-gate`・`yt.py approval`・`yt.py exec`・`choiceBindings`・`worker-mode`）を廃止し、特定の外部サービス（AWS・Linear・GitHub・Slack 等）に依存しない 3 段の判断・ガードレール循環（`setup` ⇄ `board` ⇄ `retro`）へ再設計しました**（[#267](https://github.com/ryusukeokimatsu/your-turn/issues/267)・[#268](https://github.com/ryusukeokimatsu/your-turn/issues/268)・`hooks/hooks.json`・`scripts/yt/`・`skills/`・`docs/`）:
  - `your-turn` が持つフックを **判断窓口と判断履歴の整合を守る汎用ガード**（`session-start`・`board-guard`・`path-guard`・`post-bash`・`post-bash-failure`・`stop-check`）に絞り、実行コマンド単位の承認照合やラッパー実行（`yt.py approval grant/revoke/resolve`・`yt.py exec`）を撤去しました。コマンド書き方の揺れ（自 PR の bot のみスレッドへの複数返信や `-F body=@file` 渡し等）による誤停止や、事前検査ブロック時の承認失効・ボード選び直しが構造的に発生しなくなります。
  - どの操作を人間の判断待ちにしてどこまで AI に委任するかの実行境界は、`setup` で決める `profile.md`（委任の強さ・優先規則）と Claude Code 本体の `permissions` / `autoMode` および対象リポジトリ側の CI・Rulesets・Environments・lint・`CODEOWNERS` に委ねます。
  - ボード項目の `choiceBindings` を廃止し、ツール非依存の構造化フィールド `domain`（`pr_merge` / `pr_review` / `external_post` / `issue_triage` / `design_policy` / `release_deploy` / `other`）と `stopReason`（`irreversible` / `external` / `policy` / `scope` / `routine`）を `board writes` → `board.html` → `decisions-*.jsonl` → `retro` まで一貫して引き継ぐようにしました。

### 追加・改善
- **ボード外の判断・複数往復合意・自律実行失敗も `decisions-YYYY-MM.jsonl` に蓄積し、`retro` で委譲とガードレール還元・廃止の両方向に使えるようにしました**（`scripts/yt/decisions.py`・`scripts/yt/retro_audit.py`・`scripts/yt/stop_log.py`・`skills/retro/SKILL.md`・`docs/output-usage.md`）:
  - `yt.py retro record --kind <agreed|failed_autonomy|other_decision> --title <要約>` を追加しました。`kind` によってボード回答（既定 `board_reply`）と読み口で分離されるため、既存の推奨採用率・確定撤回率の分母を一切汚さずに会話での合意や自律実行の失敗を同じ判断履歴へ蓄積でき、`failed_autonomy` は対象 `domain` の AI 委譲拡大に対する反証および仕組み化候補として `retro insights` に反映されます。
  - 同一ボード項目での複数回の聞き直し・合意（`askVersion` 2 以上）を `retro summary` / `retro insights` の `multiRoundBoardCount` として集計するようにしました。
  - `yt.py retro audit` に `stop-log.jsonl` の期間内フック発火集計（`hookFires`・`zeroFireHooks`）を追加し、`yt.py retro watch add` に `--signal <watch|stop-log:<hook>|manual>` と `--target <置き場>` を追加しました。新しいガードレールを対象リポジトリや組織ルールへ還元する提案だけでなく、発火ゼロ・過剰摩擦・陳腐化したガードレールの廃止・見直しも同じ台帳で追跡できます。

### 開発者向け
- `CLAUDE.md`・`REVIEW.md`・`CONTRIBUTING.md`・`docs/threat-model.md` を v5.0.0 の境界（外部 CLI パーサ非保持・上流 `domain`/`stopReason` スキーマ・計測の誠実さ）に更新しました。

## [4.4.8] - 2026-12-18

### 修正・改善
- **戻せない AWS CLI 操作（削除・停止・CloudFormation 反映・IAM ポリシー変更等）を停止ゲート対象に追加し、承認されたアカウント・種類・リソース範囲内の操作を聞き直しなしで通せるようにしました**（`scripts/yt/stop_gate.py`・`scripts/yt/approval.py`・`skills/board/references/items.md`・`docs/threat-model.md`）:
  - `describe-*`・`list-*`・`get-*`・`wait`・`lookup-*`・`sts`・`--dry-run` 等の読み取り・待機系は従来どおり止めず、削除・停止系（`delete-*`・`remove-*`・`terminate-*`・`deregister-*`・`disable-*`・`detach-*`・`stop-*`・`s3 rm/rb`）を `kind: "aws-delete"`、反映・権限変更系（`cloudformation deploy/execute-change-set/create-stack/update-stack`・`ecs update-service`・`iam put-*-policy/attach-*`・`s3 sync --delete` 等）を `kind: "aws-deploy"` として判定します。
  - `choiceBindings` の `{"action": "deploy", "target": "aws:<プロファイル名または12桁アカウントID>", "kind": "aws-delete" | "aws-deploy", "value": "<対象リソース名やARNのカンマ区切り>"}` で範囲承認すれば、その返事が処理完了（`handled`）になるまで承認範囲内の複数操作（分割・順番変更・途中の読み取り確認を含む）を追加の確認なしで通し、別リソース・別アカウント・別種類の操作は遮断します。
- **`board writes` を複数のサブエージェントから並行して流したときに項番（`no`）や同じ対象の項目が重複する不具合を修正しました**（[#265](https://github.com/ryusukeokimatsu/your-turn/issues/265)・`scripts/yt/board.py`・`scripts/yt/board_guard.py`）:
  - `board-guard` のスナップショット検査・更新をファイルロックで直列化したうえで、並行する書き込みで既に振られた項番との重複や古い `_seq.lastNo` への巻き戻しを `deny` で遮断し、`read_db` からのやり直しを案内するようにしました（通信エラー時の同一項目による再試行は妨げません）。
  - 新しい ID で項目を追加しようとしたとき、同じ個別対象 `url`（PR・Issue・Linear Issue・Slack メッセージ等）や稼働中 `session` を持つ既存項目が書き出し内にあれば `board writes` が自動でその既存項目の `update` に統合して警告を出し、作成前の古い書き出しから並行して別 ID の `op=set` が届いた場合も `board-guard` が遮断します。
- **承認記録と `yt.py exec` の `execPreflight` 入力に、同一ボード項目の過去の返事補足（`priorEvidenceNotes`）と同承認記録内の先行操作状態（`ops`）を含めるようにしました**（`scripts/yt/approval.py`・`scripts/yt/exec_op.py`）: 1 つの選択肢に事前投稿と後続マージ等を束ねた実行や、再質問後の実行でも事前検査スクリプトが先行操作の完了証跡や過去補足を構造化データとして参照できます。

## [4.4.7] - 2026-12-18

### 改善
- **GitHub Actions のワークフロー実行（`gh workflow run`・`dispatches` API）と環境承認（`pending_deployments` API）を `action: "deploy"` として停止ゲートと承認消費に対応させました**（`scripts/yt/stop_gate.py`・`scripts/yt/approval.py`・`docs/threat-model.md`）: `choiceBindings` の `{"action": "deploy", "target": "<owner>/<repo>"}`（複数段階は `"count"` 指定可）またはワークフロー限定の `{"action": "deploy", "target": "gh-workflow:<owner>/<repo>:<workflow>"}` で 1 操作ずつ承認・消費でき、`pending_deployments` が `external_post (opaque)` 扱いで通らなかった問題を解消しました（`gh run cancel` は日常の CI 停止を妨げないよう対象外のまま維持しています）。
- **PR のマージ承認後に `Update branch`（`base` の取り込み）で head SHA が進んだとき、PR 自身の変更差分が不変かつ現在 head の CI が緑であればボードでの選び直しなしにマージできるようにしました**（`scripts/yt/packs/github.py`・`scripts/yt/approval.py`・`scripts/yt/exec_op.py`・`skills/board/playbooks/answer.md`）: 空白やバイナリ変化を見逃す `git patch-id` ではなく、`index` 行と `@@` の行位置のみを正規化した 3-dot diff 比較（`compare/{base}...{approved}` 対 `compare/{base}...{current}`）と祖先関係・CI 全通過をすべて満たすときだけ通し、未承認のコード変更や取り込み後の CI 失敗は引き続き止めます。
- **会話で「答えた」と送ったときも、ボード上の未ロック `REPLIED` 項目を `PROCESSING` にして処理中の編集をロックするようにしました**（`scripts/yt/board.py`・`scripts/yt/board_guard.py`・`skills/board/playbooks/answer.md`・`skills/board/assets/board.html`）: `yt.py board mark-sent --board <フォルダ> --out <出力>` を追加し、`board-guard` は未処理項目の `repliedAt` と一致する現在時刻の `{sentAt, sentRepliedAt}` 単独 `update` のみを許可します（「Send to Claude」でロック済みの場合は空配列を返し余分な書き込みを行いません）。

## [4.4.6] - 2026-12-18

### 修正
- **処理済みの返事や返事後に head SHA が進んだ PR から承認記録が作られる・実行される穴を修正しました**（[#261](https://github.com/ryusukeokimatsu/your-turn/issues/261)・`scripts/yt/approval.py`・`scripts/yt/exec_op.py`・`scripts/yt/board_guard.py`・`skills/board/`・`docs/threat-model.md`）:
  - `yt.py approval grant --from-board` からローカル写し単体による `<項目ID>` 発行を廃止し、`read_db` で書き出した項目の JSON ファイル（または書き出しフォルダ）の指定を必須にしました。あわせて `board-guard` が `write_db` を許可する時点でローカル写し（`board-snapshots`）と完了済み記録の失効を即時更新し、古い書き出しファイルを渡された場合も処理済み返事からの発行を拒否します。
  - PR のマージ承認で `state`（または `headRefOid`）の 40 桁 head SHA を必須にし（現在 head へのフォールバックを廃止）、`approval grant`・`stop-gate`・`yt.py exec` のすべてで GitHub 上の現在の head SHA と `--match-head-commit` が返事時点の `headSha` と一致するときだけ通すようにしました（返事後に push や `base` 取り込みで head が変わったときは最新の `state` で選び直しを求めます）。
- **`yt.py board writes` で既存と同じ `column` と空の `waitFor` を書いたときに `column` が差分から落ちて `board-guard` に止められていた不具合を修正しました**（[#262](https://github.com/ryusukeokimatsu/your-turn/issues/262)・`scripts/yt/board.py`）: `waitFor` が変化する更新では `column` が既存と同じ値でも出力に残し、待ちでない項目の `waitFor` クリアが 1 回で通るようにしました。

## [4.4.5] - 2026-12-18

### 修正
- **`yt.py approval resolve --done` で完了にした操作の記録と確認根拠（`--evidence`）が、返事の処理完了後に承認記録ファイルが削除されても消えないよう修正しました**（`scripts/yt/approval.py`・`scripts/yt/path_guard.py`・`docs/threat-model.md`）: `handled` 更新に伴う承認記録の失効（`.json` → `.used`）で `resolvedEvidence` ごと消えていたのを、`~/.local/state/your-turn/resolved-approvals.jsonl`（権限 `0600`、`path-guard` で直接編集を保護）へ 1 行ずつ追記保持するようにし、振り返りで抜き打ち確認できるようにしました。

### 開発者向け
- **`CLAUDE.md` の停止ゲート説明を v4.4 の仕様（種類・対象・構造値＋1 回消費）に揃え、AI コードレビュー用の `REVIEW.md`（致命傷の定義・CI 検査済み項目の除外・Nit 5 件上限）を追加しました**（`CLAUDE.md`・`REVIEW.md`）。

## [4.4.4] - 2026-12-18

### 修正
- **`yt.py exec` と停止ゲートが「PR レビュースレッドへの返信（`kind: "reply"`）」と「PR の draft 解除（`kind: "ready_for_review"`）」を PR 全体コメントと明確に区別して扱うよう修正しました**（[#258](https://github.com/ryusukeokimatsu/your-turn/issues/258)・`scripts/yt/approval.py`・`scripts/yt/exec_op.py`・`scripts/yt/stop_gate.py`・`skills/board/`）:
  - `external_post` に `kind: "reply"`（`value` に返信先レビューコメントの数値 ID）を追加し、`yt.py exec` が `gh api -X POST repos/<owner>/<repo>/pulls/<番号>/comments/<ID>/replies -f body=<下書き>` を直接組み立て、停止ゲートも承認が必要なスレッド返信を同じ `kind`・コメント ID で照合するようにしました（自 PR の bot のみスレッド返信は引き続き承認不要）。
  - `gh pr ready` と同じく `gh api` の `POST repos/<owner>/<repo>/pulls/<番号>/ready_for_review`（`/ccr/ready_for_review` を含む）も停止ゲートで止めない扱いに統一して `stop-rules.md` に明記し、あわせて複数操作を 1 選択肢に束ねるときのために下書き不要の `kind: "ready_for_review"` を追加して `yt.py exec` が `gh pr ready <番号> -R <owner>/<repo>` を組み立てるようにしました（承認記録がある場合は 1 回消費し、`detail` 全文がコメント投稿される事故を防ぎます）。
- **1 つの選択肢に複数の操作を束ねたときの `detail` 下書き節の過不足・不一致を、`approval grant` ではなく `board writes` / `board-guard` の書き込み時点で検知するよう修正しました**（[#258](https://github.com/ryusukeokimatsu/your-turn/issues/258)・`scripts/yt/approval.py`・`scripts/yt/board.py`）: `detail` 単独の更新時も再検査し、`---` 区切りの無い `detail` の説明文が `close --comment` へ混入しないよう修正しました。

## [4.4.3] - 2026-12-17

### 改善
- **フックを通らない外部スクリプト等で完了した承認操作（`pending`）を、確認根拠つきで `done` にできるようにしました**（[#254](https://github.com/ryusukeokimatsu/your-turn/issues/254)・`scripts/yt/approval.py`・`skills/board/playbooks/answer.md`）: `yt.py approval resolve <記録> --op <番号> --done --evidence <確認先URL等>` で `pending` 操作を完了として消費でき、同じ選択肢の後続 `close` 操作や完了後の記録整理が詰まらないようになります（`--evidence` なしおよび `--not-done` は引き続き拒否します）。
- **「閉じる」選択肢（`kind: "close"`）で理由コメントの別送による選び直し 1 往復が起きないよう手順と停止ゲートの案内を改善しました**（[#255](https://github.com/ryusukeokimatsu/your-turn/issues/255)・`scripts/yt/approval.py`・`skills/board/references/items.md`）: `detail` の `--- 閉じる理由 ---` 節に理由を書けば GitHub は `yt.py exec`（`gh issue/pr close --comment`）で `close` 単独承認のまま 1 回で理由コメント付きクローズができ（Linear のメンションなし理由コメントも `close` 単独で通過）、誤って別コマンドのコメント投稿を先に実行したときも停止ゲートが `yt.py exec` / `close --comment` への切り替えを 1 行で案内します。

## [4.4.2] - 2026-12-17

### 改善
- **Linear のラベル作成（`create_issue_label`）でラベル名（`name`）を `kind: "label"` の構造値として照合し、チーム省略のワークスペース共通ラベル（`linear-workspace`）にも対応しました**（[#249](https://github.com/ryusukeokimatsu/your-turn/issues/249)・`scripts/yt/stop_gate.py`・`scripts/yt/approval.py`・`skills/board/references/items.md`）: 未承認で止まったときの案内が `{"action": "external_post", "target": "linear-team:<KEY>", "kind": "label", "value": "<ラベル名>"}`（チーム未指定時は `target: "linear-workspace"`）になり、承認したラベル名だけが 1 回通り、別名やワークスペースへの昇格は止まります。
- **スマホアプリなど `Send to Claude` ボタンが使えない表示で、REPLIED にチャットから「答えた」と送る案内を表示するようにしました**（[#253](https://github.com/ryusukeokimatsu/your-turn/issues/253)・`skills/board/assets/board.html`・`docs/daily-guide.md`・`docs/daily-guide.en.md`）。
- **完了・取消以外の既存 Linear Issue 更新（他者への担当割り当てや多数の一括変更など）が停止ゲートの機械照合対象外であり、ボードの返事（`choiceBindings` 不要）を合意として進める扱いを手順書に明記しました**（[#251](https://github.com/ryusukeokimatsu/your-turn/issues/251)・`skills/board/references/stop-rules.md`・`skills/board/references/items.md`）。

## [4.4.1] - 2026-12-17

### 修正
- **Linear の既存 Issue へのメンションなし新規記録コメントが、サブ Issue の束ねや `assignedToMe` の書き漏れで止まっていたのを解消しました**（`scripts/yt/stop_gate.py`・`skills/board/playbooks/collect.md`・`docs/threat-model.md`）: `save_issue` の非完了更新と同じ粒度に揃え、ボードのスナップショットや `assignedToMe` 欄に依存せず、`issueId` と `body` だけの人のメンション（`@`・`<user>`・プロフィール URL）が無い新規コメントをそのまま通します（メンションあり・既存コメント書き換え・スレッド返信・別サーバー同名ツールは引き続き止めます）。
- **`detail` の区切り見出し（`--- ...`）に他の選択肢名が含まれるのに、投稿を行う選択肢に対応する見出し節が無い項目で下書きが 0 件になっていた不具合を修正しました**（[#248](https://github.com/ryusukeokimatsu/your-turn/issues/248)・`scripts/yt/approval.py`）: `board writes` / `board-guard` の書き込み検査と `approval grant` の両方で、選択肢ごとの見出し節の不揃いを検知して 1 行の直し方を返します。
- **Linear のラベル作成（`create_issue_label`）で説明欄にラベル名を重複記入しなくてもボードの承認で 1 回通るようにし、`teamName` 指定も対象チームとして認識するようにしました**（[#249](https://github.com/ryusukeokimatsu/your-turn/issues/249)・`scripts/yt/stop_gate.py`）。

## [4.4.0] - 2026-12-17

### 改善
- **承認照合を「操作の種類・対象・構造値の一致＋1 回きり消費」に簡素化し、標準の複数行 CLI 呼び出しや補足つき返事で止まりすぎないようにしました**（[#246](https://github.com/ryusukeokimatsu/your-turn/issues/246)・`scripts/yt/approval.py`・`scripts/yt/stop_gate.py`・`scripts/yt/packs/github.py`・`docs/threat-model.md`・`skills/board/`）:
  - 停止ゲートの投稿文面の完全一致照合と PR の 3-dot 差分ハッシュ照合を外し、操作の種類（`merge` / `external_post` / `deploy` / `force_push` / `config_edit`）・対象（`owner/repo#番号`、タグ、Slack チャンネル ID 等）・構造値（`kind`、ラベル名・レビュアー名、`close` 理由、マージ先 `baseRef`、現在の `--match-head-commit`、`ci-green`）と 1 回きりの状態遷移で検証します（投稿文面はボード下書きを使う `yt.py exec`、コード差分保護は対象リポジトリのブランチ保護・必須レビュー・CI に委ねます）。
  - 補足（`replyNote`）つきの返事を `approval grant` が機械拒否しないようにし、AI が補足を読んでメモ・証跡ならそのまま実行、条件変更や質問なら TODO で聞き直す運用に統一しました。
  - 停止ゲートが二重引用符内のクォート付きヒアドキュメント置換（`"$(cat <<'EOF' ... EOF)"`）・末尾 `2>&1`・項目の `ask` / `detail` に書かれた Slack チャンネル ID（`C07...` 等）を単一操作の承認対象として直接 `allow` できるようにしました。
- **`yt.py exec` のコマンド組み立てを表引きに整理し、`deploy`（GitHub Release の下書き公開・作成・削除）に対応しました**（[#245](https://github.com/ryusukeokimatsu/your-turn/issues/245)・`scripts/yt/exec_op.py`・`scripts/yt/packs/github.py`）: `choiceBindings` の `gh-release:<owner>/<repo>:edit:<tag>` に対して、実行直前に対象リリースが下書き（`isDraft: true`）かつタグが承認と一致することを確かめたうえで `gh release edit <tag> -R <owner>/<repo> --draft=false` を実行します。

## [4.3.4] - 2026-12-17

### 修正
- **`yt.py exec` の `approve` で、区切られた下書き節が無いときは `detail` の説明文をレビュー本文に投稿せず本文なしで approve するよう修正しました**（`scripts/yt/approval.py`・`scripts/yt/exec_op.py`・`skills/board/references/items.md`）: `detail` に `---` 区切りの下書き節が無い `approve`（およびコメント投稿と束ねた選択肢で下書き節がコメント分しか無い `approve`）では `--body` を付けず、直接実行でも `detail` の説明文が投稿されないようにしました。あわせて `yt.py exec` のコメント・起票実行時に複数行の下書きの改行を保持するよう修正しました。
- **マージ承認後に `base` ブランチを取り込んだ（Update branch）だけの PR が差分変化扱いで止まらないよう修正し、`gh api` の `PUT repos/<owner>/<repo>/pulls/<番号>/update-branch` も確認なしで通すようにしました**（`scripts/yt/packs/github.py`・`scripts/yt/stop_gate.py`）: `verify_pr_diff_unchanged` で `base` 取り込みに伴って変わる `index` の blob ID と `@@` ハンク行位置のみを正規化し、PR 自身の変更行・空白・バイナリ・権限が 1 箇所でも変わった場合は引き続き止めます。
- **起票の下書きの 1 行目に「題名: 」「Title: 」などの見出しが付いていても承認照合と `yt.py exec` の起票が一致するよう修正しました**（`scripts/yt/approval.py`・`skills/board/references/items.md`）: 下書き 1 行目の見出し接頭辞を除いて題名を抽出し、`items.md` に起票下書きの標準形式を明記しました。
- **列を変えない既存項目への変更で `waitFor: ""` を含めたときに `board writes` が空の `waitFor` を落とし、`board-guard` で拒否されないよう修正しました**（`scripts/yt/board.py`）。
- **TODO の項目で `column` または `ask` を変える `board writes` に `choices`（および既存の束縛があるときの `choiceBindings`）を書き忘れた場合、警告なしに空にせずエラーで止めるようにしました**（`scripts/yt/board.py`）: 意図して空にする場合は `"choices": []`・`"choiceBindings": null` を明示します。

### 改善
- **証跡 URL 接頭辞（`approvalEvidenceUrlPrefixes`）設定時のマージ項目と `approval grant` の案内を改善しました**（`scripts/yt/approval.py`・`skills/board/references/items.md`）: 証跡が要る項目では最初から「補足には証跡の URL だけを貼る」と案内し、URL 以外の補足で止まったときも「補足を証跡の URL だけにして選び直す」案内を返します。
- **コンパクション 1 回以上で毎回出ていた窓口交代の自動勧告（`sessionHealth.rotateRecommended`）を撤去し、窓口セッションのコンテキスト肥大化を防ぐ手順を追加しました**（`scripts/yt/board.py`・`skills/board/`・`skills/setup/SKILL.md`）: 窓口の切り替えは手動の「窓口を引き継いで」（`switch.md`）に一本化し、`setup` での `board.html` 全文読み込み回避・2 件以上の子セッションアーカイブのサブエージェント委任・窓口での個別調査の委任を明記しました。
- **判断履歴（`decisions.py`）の種別・停止理由の分類で、散文への正規表現より先に `choiceBindings` の構造化フィールドを優先するようにしました**（`scripts/yt/decisions.py`・`scripts/yt/retro_collect.py`・`skills/board/assets/board.html`）。

### 開発者向け
- `.github/pull_request_template.md` にフック・停止ゲート・CI 検査を弱める／外す変更の対象と理由を明記するチェック項目を追加し、`stop_gate` の `PostToolUse` 処理で予期しない例外が発生した際に標準エラーへ警告を出すようにしました。

## [4.3.3] - 2026-12-17

### 改善
- **連絡ツールの新規収集期間の既定を直近 7 日から直近 3 日（前回の収集から 3 日以上空いたときは前回収集日以降）に短縮し、既存ボード項目が期間経過だけで消えないよう明記しました**（`skills/board/playbooks/collect/chat.md`・`skills/board/playbooks/collect.md`・`skills/setup/SKILL.md`・`docs/configuration.md`）: `profile.md` で日数の上書きが可能です。ボードに載っている既存の連絡ツール項目は新規検索の期間を過ぎただけでは DONE に移さず保持し、WAITING の再確認も日数制限を受けません。

### 修正
- **スキル手順書・欄仕様コメント・利用者文書の通読監査で見つかった実装との食い違いを解消しました**（`skills/board/`・`skills/review/SKILL.md`・`skills/work/playbooks/decide.md`・`skills/pair/`・`scripts/yt/board_guard.py`・`CLAUDE.md`・`docs/configuration.md`・`docs/faq.md`・`docs/uninstall.md`）: 非 draft を含む全 open PR での 40 桁 `headRefOid`・`baseRefName` 収集と `board.html` 欄定義コメントの現行化、`close` の `choiceBindings.value` の対象別指定（Linear・GitHub Issue・GitHub PR）、`worker.md` 直書き込み時の根拠必須条件、`review` 投稿手順の `yt.py exec` への統一、`decidePairReview` 必須条件、`execPreflight` 未設定時の表記、`faq.md` の手動 `retro` 仕様、および `uninstall.md` の `worker-sessions/` 削除手順を実装と一致させました。

## [4.3.2] - 2026-12-17

### 修正
- **停止ゲートの `yt.py exec` 自動許可をプラグイン自身の `scripts/yt.py`（シンボリックリンクおよび同一キャッシュ配下の版更新を含む）に限定しつつ、実運用の呼び出し形（先頭 `cd <dir> &&`・末尾 `2>&1`・`~` / `$HOME`・`PATH` に `~/.local/bin` が無い GUI フック環境）でも確認ダイアログが出ないようにしました**（`scripts/yt/stop_gate.py`・`scripts/yt-exec.test.sh`）: プラグイン配下でない同名の外部コマンドには `allow` を返さず、Claude Code 本体の標準権限確認に委ねます。

### 開発者向け
- 実行時フックが Python に統一されている現行構成に合わせ、`CLAUDE.md`・`CONTRIBUTING.md` から旧シェルスクリプト時代の Bash 3.2 互換要求を削除しました。

## [4.3.1] - 2026-12-17

### 修正
- **スキル手順・設定例と現行実装のずれを解消しました**（`skills/board/playbooks/answer.md`・`skills/work/playbooks/decide.md`・`skills/work/playbooks/build.md`・`skills/pair/references/partners/`・`skills/principles/references/records.md`・`skills/setup/SKILL.md`・`docs/configuration.md`）: `answer.md` の並列委任テンプレートを `yt.py exec` に揃え、`decide.md` に残っていた廃止済みの自由文 `ペア:` 行案内を除去し、`pair` 各相手の役割・見出し参照を `SKILL.md` の「役割と相手の選び方」に統一し、`records.md` で紐づく PR がある判断（完了・中断・クローズ・撤回の理由を含む）を Issue と PR の両方に残すよう明記し、`profile.md` の雛形を 3 見出し構成へ揃えました。

### 改善
- **利用者・寄稿者向け文書の重複を整理し、ボード画面とライフサイクル図を現行仕様に合わせて更新しました**（`README.md`・`README.en.md`・`docs/threat-model.md`・`docs/lifecycle.md`・`docs/faq.md`・`docs/uninstall.md`・`CONTRIBUTING.md`・`images/hero.png`・`images/ogp.png`・`images/lifecycle-ja-*.svg`）: `README` の概要・導入案内と `docs/threat-model.md`・`CONTRIBUTING.md` の重複記述を簡潔化し、旧版履歴 `docs/changelog-v3.md` を削除しました。あわせて `hero.png`・`ogp.png`・`lifecycle-ja-*.svg` を現行のボード UI（項番 `#N`・`読んだもの:`・`Send to Claude`）と `yt.py exec` の流れに更新しました。

## [4.3.0] - 2026-12-17

### 新機能
- **ボードで「Send to Claude」を押した返事を `PROCESSING`（処理中）として分け、処理中の編集・再送・取り消しをロックするようにしました**（`skills/board/assets/board.html`・`scripts/yt/board.py`・`scripts/yt/board_guard.py`・`skills/board/playbooks/answer.md`）: 合図を送る前に項目の `sentAt`・`sentRepliedAt` を DB へ保存してロックし（保存失敗時は送信しない）、ポーリング表示での古い読み直し結果や遅延応答によるロック解除・上書きも書き込み世代番号で防ぎます。窓口が `handled` または `forwarded` を書くと解除され、15 分を超えて止まったときは `Release` ボタンで `REPLIED` に戻せます。あわせて、未処理の返事が残った項目を DONE へ移す書き込みを `board writes` で拒否するようにしました。

### 修正
- **`read_db` の上限（1,000 件）に達した書き出しで、未収録の項目 ID が `op: set` で全置換されて返事履歴や項番が消えるのを防ぎました**（`scripts/yt/board.py`）: 書き出しが 1,000 件に達しているときは未収録 ID への新規 `set` を止め、個別取得または古い DONE 退避を案内します。
- **DONE の項目に残っていた旧画面即時完了時代の `Back to TODO`（`doneUndo`）を撤去しました**（`skills/board/assets/board.html`）: `rank` の無いまま TODO 最下部へ戻る経路をなくしました。

### 改善
- **旧前提の移行・メタ監査・再送バイパス機構を整理しました**（`scripts/yt/board_guard.py`・`scripts/yt/retro_reversals.py`・`scripts/yt/decisions.py`・`scripts/yt/stop_check.py`・`skills/setup/SKILL.md`・`skills/retro/SKILL.md`）: v2.5 世代移行スクリプト `setup_migrate.py`、散文棚卸し `--prose-audit`、`証明の階段` 集計、自由文 `ペア:` 行パーサ、および `board-guard` の同一不正書き込み 2 回目素通し（`.denied`）を撤去しました。

## [4.2.1] - 2026-12-17

### 修正
- **DONE にした PR を head SHA（`state`）の変化で TODO に戻していた旧規則を廃止しました**（`skills/board/playbooks/collect.md`）: 今までは PR の `state` が変わると戻していたため、「やらない」にした Renovate などの PR が rebase のたびに TODO に戻っていました。これからは、「やらない」で DONE にした項目はそのまま保ち、それ以外の PR は GitHub の収集対象（再レビュー依頼など）に挙がったときだけ載せ直します。
- **TODO に置く項目に `rank` と `rankReason` が無い書き込みを止めるようにしました**（`scripts/yt/board_guard.py`・`skills/board/references/items.md`・`skills/board/worker.md`）: `rank` の無い項目はページで `rank` のある全項目のあとに出て、人を止めている項目が埋もれていました。これからは、TODO に新しく置く書き込み、WAITING・DONE・保留から TODO へ戻す書き込み、TODO 項目の `ask` を変える書き込みに有限数の `rank` と 1 行の `rankReason` が無ければ、`yt.py board writes` と `board-guard` が止めます（返事を処理するだけの書き込みや、WAITING・DONE・項番 `_seq` の書き込みは止めません）。

## [4.2.0] - 2026-12-17

### 改善
- **`work`・`board`・`review` に残っていた全件ペア判定強制と「証明の階段」を撤廃し、`yt.py exec` への案内を統一しました**（`skills/work/`・`skills/board/`・`skills/review/SKILL.md`・`scripts/yt/config.py`・`docs/`）: `build.md` 手順 9 の全 PR での別エージェント判定必須および `diffSha256` 変化ごとの取り直しループ、`items.md` のマージ推奨前提、`decidePairReview` の既定強制（既定を `"off"` に変更）、および `review`・`items.md`・`lifecycle.md` に残っていた「証明の階段」を撤廃し、大きい変更・戻しにくい変更のみ原則 1 往復のレビューへ統一しました。また `worker.md`・`review`・`docs/` の承認済み GitHub 操作の実行案内を `yt.py exec` に揃えました。
- **`principles` スキルの一般論 10 本を間引きました**（`skills/principles/`）: 現行モデルが既知の一般原則を除き、実際の判断と検証手順を変える 15 原則＋記録規則（`records.md`）に絞りました。

### 開発者向け
- 人工ベンチマーク `evals/decide-pair-review/` を削除し、ルール・スキルの効果測定を実運用ログに基づく `yt.py retro insights` / `retro watch` に一本化しました。`setup check` と `docs/configuration.md` に `execPreflight` 設定キーを追加しました。

## [4.1.0] - 2026-12-16

### 新機能
- **ボードで承認済みの操作を承認記録から直接実行する `yt.py exec` を追加しました**（`scripts/yt/exec_op.py`・`scripts/yt/cli.py`・`scripts/yt/stop_gate.py`・`skills/board/playbooks/answer.md`）: AI が生の `gh` コマンド文字列を組み立ててフックの構文パースで二重承認（`ask`）になる問題を解消するため、承認レコードの構造化データから直接 `argv` を組んで検証・実行します。単一の `yt.py exec` 呼び出しは `stop_gate` が `allow` で通します。また、`config.json` の任意設定 `execPreflight` により、実行直前に構造化 JSON を外部ポリシー検査スクリプトへ渡せます。

### 改善
- **`pair` スキルと承認レビューの基準を簡素化しました**（`skills/pair/SKILL.md`・`docs/threat-model.md`）: 小粒な変更・文書修正・既存テストで守れる変更は単独完了を許可し、別モデルレビューは大きい変更・設計分岐・戻しにくい変更に限定しました。再レビュー強制・3 モデル強制・証明の階段を撤廃し、原則 1 往復・通常運用で実害のある問題のみ修正（nits・理論上のレアケース対象外）へ統一しました。
- **ボードの項目に、消えるまで変わらない項番を付け、`#<項番>` で開けるようにしました**（`skills/board/assets/board.html`・`scripts/yt/board.py`・`skills/board/playbooks/answer.md`・`skills/board/playbooks/collect.md`）: 窓口が報告で項目を指しても、ボードのどれかを探す手間がかかっていました。これからは、`yt.py board writes` が新しい項目と項番の無い項目に項番（`no`）を振り、ページは各カードの頭に `#<項番>` を出します。項番は並べ替えや列の移動では変わらず、DONE の退避で消えた項目の番号も使い直しません（振った最後の番号を文書 `_seq` に残します）。項番を振るのは窓口の `board writes` だけで、作業のセッションがボードに直接書いた項目は、次の窓口の `board writes` で番号が付きます。万一 2 つのセッションの書き込みで同じ番号が重なったときは、次の `board writes` が ID の順で最初の項目に番号を残し、ほかを振り直します。1,000 件を超えるボードでは、窓口の読み出し（`read_db` の `limit: 1000`）に入らない項目に番号が付きません。ボードを URL の `#<項番>`（または `#<項目の ID>`）で開くと、その項目の区分と行を開いてそこまで送ります（前の日の DONE の項目も出します）。窓口の報告は、項目を `#<項番>` に `<ボードの URL>#<項番>` へのリンクを付けて指します。更新したあと最初の `board writes` で、項番の無い今の項目すべてに項番を振る書き込みが 1 回入ります。

### 修正
- **ボードで保存した返事を「Undo reply」で TODO に戻すと、書いた補足が消えていたのを直しました**（`skills/board/assets/board.html`）: これからは、取り消した返事の補足を入力欄に残します。選んだ選択肢は外れるので、選び直して「Save reply」を押せば、補足を書き直さずに保存し直せます。補足はページを開いている間だけ残り、読み込み直すと消えます。取り消しの保存に失敗したときや、別の画面で同じ項目に答え直したときは残さず、保存されている返事を出します。

### 開発者向け
- テスト実行を並列スクリプト `scripts/test.sh` の 1 本に集約し、GitHub Actions の CI（`.github/workflows/test.yml`）を `test` と `gitleaks` の 2 ジョブへ簡素化しました。開発メタ検査（`scripts/check-approval-complexity.py`・`scripts/check-pr-metrics.py`・`.github/workflows/pr-metrics.yml`）を削除しました。

## [4.0.11] - 2026-12-16

### 修正
- **自分が担当の Linear の Issue に記録のコメントを書くと、停止ゲートの確認で止まっていたのを直しました**（`scripts/yt/stop_gate.py`・`skills/board/playbooks/collect.md`・`skills/board/references/stop-rules.md`）: ボードが自分の担当として集めた Issue（項目に `assignedToMe: true`）への、人のメンション（`@`・`<user …>`・プロフィールの URL）の無い新しいコメントは止めません。集める手順は、自分が assignee の Linear の Issue の項目にこの印を付け、担当から外れた Issue からは外します。メンションがあるとき、ボードに無い・印の無い Issue、既存のコメントの書き換え、`issueId` と `body` 以外の引数（返信の `parentId` など）があるとき、Linear 以外のサーバーの同名ツールは今までどおり止めます。そのとき、確認画面（`ask`）は出さず `deny` で止め、窓口がボードの TODO に載せるよう案内します。ボードで承認したコメントは、今までどおり承認を使います。

## [4.0.10] - 2026-12-16

### 改善
- **「答えた」で、窓口が返事の処理をサブエージェント 1 体に任せるようにしました**（`skills/board/SKILL.md`・`skills/board/playbooks/answer.md`）: 項目の読み出し、`board pending --plan` に従った操作（承認済みの操作、Linear などの更新、作業セッションへの中継・立ち上げ）、変更の書き込みを任せた側が行い、窓口は項目ごと 1 行の報告だけを受けます。窓口は `answer.md` を読みません。返事 67 件の回で窓口の文脈が 1 時間足らずで溢れたための対策です。
- **作業のセッションでは、確認画面を出さずに止めて窓口へ返すようにしました**（`scripts/yt/worker_mode.py`・`skills/board/worker.md`）: 作業のセッションが最初に `yt.py approval worker-mode` を実行すると、承認の無い操作を確認（`ask`）ではなく `deny` で止め、窓口に知らせてボードに載せるよう案内します。止める操作は変わらず、登録していないセッションは今までどおり確認で止まります。

### 修正
- **外への操作を名指す選択肢に `choiceBindings` が無い書き込みを止めるようにしました**（`scripts/yt/board_guard.py`・`skills/board/references/items.md`）: 今までは、「Linear に Issue を立てて進める」のような選択肢に操作の束縛を付け忘れても書き込みを通していました。そのため、ユーザーがボードで選んでも `approval grant` が操作に結びつかず、窓口が実行するときに停止ゲートの確認が出ていました。これからは、起票・Issue を立てる・投稿・送る・返信・コメント・マージ・閉じる（close・merge・post・send を含む）を名指す選択肢に `choiceBindings` も `choiceWork` も無ければ、`yt.py board writes` と board-guard が止め、付ける束縛の形（`action`・`target`、閉じるなら `kind: close`）を例で出します。ユーザー自身の操作の報告（「送った」「マージした」「投稿済み」）、しない・待つ・不要の選択肢（「やらない」「見送る」「マージ待ち」「返信不要」）、操作の前後の作業や決め（「マージ後に確認する」「送る前に見せて」「閉じるか決める」「返信案を作って」）、「自分で…」の選択肢、WAITING・DONE への書き込み、返事を処理するだけの書き込みは止めません。
- **`gh` のサブコマンドなら止まらない書き込みを、`gh api` で行うと止めていたのを直しました**（`scripts/yt/stop_gate.py`）: PR の作成（`POST repos/<owner>/<repo>/pulls`）、PR の題名と本文だけの更新（`PATCH repos/<owner>/<repo>/pulls/<番号>`）、自分だけを担当者に足す（`POST repos/<owner>/<repo>/issues/<番号>/assignees`）を止めません。ほかの人を担当者に足す、PR を閉じる、base を変えるなど、ほかの書き込みと、`--hostname` 付き、`xargs` などのラッパー越しや `bash -c`・`eval`・コマンド置換の中での実行は今までどおり止めます。
- **ボードで承認した `gh issue close --reason <理由>` が、承認と照合されずに確認で止まっていたのを直しました**（`scripts/yt/stop_gate.py`）: `--reason`（`-r`）の値を、選択肢の `choiceBindings` の `value`（`kind: "close"`）と照らし、同じときだけ通します。GitHub MCP の close は `state_reason`（`not_planned` は `not planned` と同じ）を照らします。違う理由で閉じるとき、承認に理由があるのに理由を省いたり空にしたりしたときは止めます（理由を省くと既定の理由で閉じるため）。
- **`personalRepos` の Issue への書き込みを、読むだけの処理と同じコマンドに並べると止めていたのを直しました**（`scripts/yt/stop_gate.py`）: `gh issue view > file && cat >> file <<'EOF' … && gh issue edit -F file` のように並べても止めません。承認の要る操作を並べたとき、`xargs` などのラッパー越しや `bash -c`・`eval`・コマンド置換の中のときは止めます。
- **自分の PR の、bot と自分だけが発言しているレビュースレッドへの返信を止めていたのを直しました**（`scripts/yt/packs/github.py`・`scripts/yt/stop_gate.py`）: 自分が対応を書いたあとの bot のスレッドへの返信も止めません。GitHub MCP の `add_reply_to_pull_request_comment` も `gh api` の返信と同じに判定します。ほかの人が 1 人でも発言していれば今までどおり止めます。返信の本文に `@`（人へのメンション）があるとき、MCP でリアクションなどほかの引数を足すときも止めます。
- **PR の項目の ID（`pr-<リポジトリ名>-<番号>`）のリポジトリ名にハイフンがあると、owner を読み違えて承認できなかったのを直しました**（`scripts/yt/approval.py`）: ID と項目の URL が同じ PR を指すときは、URL を主対象にします。項目の `repo` 欄が URL と食い違うときは、今までどおり弾きます。
- **ラベル付与とレビュー依頼で止まったときの案内に、`choiceBindings` の `value`（ラベル名・依頼先）を出します**（`scripts/yt/approval.py`）: 案内のとおりに書いた選択肢が、`value` が無いとして弾かれていました。

## [4.0.9] - 2026-12-16

### 改善
- **ボードの「Optional reason」の理由チップを、もう一度押すと補足から外せるようにしました**（`skills/board/assets/board.html`）: 「Won't do」「Already done」やおすすめ以外の選択肢を選んだときに出る理由チップ（Scope or timing など）は、今までは押すと補足に足すだけで、外すには補足の欄を手で直す必要がありました。これからは、補足に入っているチップをもう一度押すと、その理由だけを外します。先頭・途中・末尾のどこにあっても外し、手で書いた部分（字下げ・改行・区切りの `;`）はそのまま残します。

## [4.0.8] - 2026-12-16

### 改善
- **文書を短くし、重複を除いて実装に合わせました**:
  - 同じ決まりを何か所にも書いていたものを、正本 1 か所に寄せました（止まる条件、委任の強さ、証明の階段、3 回で止める上限、DONE の退避の条件など）。窓口が「更新して」で毎回読む量は、約 27,500 字から約 21,800 字に減りました。
  - `docs/internals.md` を `docs/threat-model.md`（仕組みと承認の境界）に、`docs/troubleshooting.md` を `docs/faq.md`（よくある質問とトラブル対処）にまとめ、元のファイルは消しました。`docs/output-usage.md` はコマンドと出力の表を中心に短くしました。
  - CHANGELOG の 3.x 以前を `docs/changelog-v3.md` に移しました。

### 修正
- 実装とずれていた記述を直しました。主なもの:
  - 作業のセッションへの依頼文に写す止まる条件から、「何を作るか・目的・優先順位」が抜けていました（`skills/board/worker.md`）。
  - 停止ゲートの返す判定（allow・deny・ask・何も返さない）、補足つきの返事ではその回に承認操作を実行しないこと、手元の保存先（判断の履歴・承認の記録・止めた理由の記録）を、利用者向けの文書に正しく書きました。
  - 同じ注意を 2 回受けたときに防ぐ場所の順番を、`skills/retro` の「対象リポジトリの構造・CI・lint → テスト → 文書」にそろえました（`references/stop-rules.md` は逆の順番で書いていました）。

## [4.0.7] - 2026-12-16

### 修正
- **Linear の diff のマージとレビューの提出を、停止ゲートの対象にしました**（`scripts/yt/stop_gate.py`）: 今までは `merge_diff`（Linear からの PR のマージ）と `submit_diff_review`（承認・変更依頼・コメントの提出）を、承認なしで通していました。
  - `submit_diff_review` は、ほかの投稿と同じく、ボードで承認した対象（`urlOrId`）と文面に一致すれば通り、無ければ確認（`ask`）で止まります。
  - `merge_diff` は head の版を指定できず、承認したあとに対象が変わっても気づけないため、常に確認で止まります。ボードの承認でマージするときは、`gh pr merge --match-head-commit` を使います。

## [4.0.6] - 2026-12-16

### 修正
- **連絡ツールを集めるサブエージェントが、範囲外のチャンネルの発言をまとめて読まないようにしました**（`skills/board/playbooks/collect/chat.md`）: 今までは、範囲外のチャンネル（非公開の採用チャンネルなど）で自分宛てのメンションを見つけると、そのチャンネルを検索で探して直近 7 日の発言の一覧まで読もうとすることがありました。これからは、チャンネルの候補の前後はそのスレッドだけを読み（DM は返したかを確かめるため後続の発言も読みます）、チャンネルの一覧を読むのは `profile.md` が発言の一覧まで読むと明記したチャンネルだけにします。メンション自体は、これまでどおり集めます。

## [4.0.5] - 2026-12-16

### 改善
- **窓口が集める回に読む手順を、要る分だけにしました**（`skills/board/playbooks/collect.md`・`skills/board/playbooks/collect/`）: 今までは「更新して」のたびに、集める手順の全文（約 30KB）を窓口が読んでいました。発生源ごとの集め方（GitHub、Linear などの Issue の置き場、連絡ツール）は、集めるサブエージェントが `playbooks/collect/` のファイルを読んで従うようにし、窓口は読みません。待ち先の照合で挙がった項目の扱い（`waiting.md`）、TODO の順番（`rank.md`）、DONE の退避と子セッションのアーカイブ（`cleanup.md`）は、`collect.md` の表に書いた条件に当たるときだけ窓口が読みます。決まりの中身は変えていません。返事を進める手順（`answer.md`）も、`waiting` に挙がった項目の扱いだけを読むようになりました。

## [4.0.4] - 2026-12-16

### 改善
- **フックが止めた理由を、共有の記録ファイルに 1 行ずつ残すようにしました**（`scripts/yt/stop_log.py`）: 今までは `board-guard`・`path-guard`・`stop-gate`・`stop-check` が止めた理由（`deny`・`ask`・`block`）はトランスクリプトにしか残りませんでした。これからは `{ts, hook, tool, decision, reason, session_id}` の JSON を 1 行、環境変数 `STOP_LOG_FILE`（既定 `~/.local/state/stop-log/stop-log.jsonl`）へ追記します。ほかのツールのフックも同じ形式で追記してよい共有の置き場です。記録はフックの判定と出力を変えず、書けないときは黙って諦めます。

## [4.0.3] - 2026-12-16

### 修正
- **Release の承認を、サブコマンドとタグまで照合するようにしました**（`scripts/yt/stop_gate.py`・`scripts/yt/approval.py`）: 今までは同じリポジトリの Release の承認が残っていると、別のタグの削除や本文の書き換えも承認と一致したとみなして通りました。`choiceBindings` の `deploy` の `target` は `gh-release:owner/repo:<サブコマンド>:<タグ>`（例 `gh-release:owner/repo:edit:v4.0.0`）で書きます。タグは大文字と小文字を区別し、サブコマンドの直後に書いたコマンドだけが通ります。本文（`--notes` など）と添付ファイルは照合しません。
- **`gh release new`（`create` の別名）も承認の対象にしました**: 今までは確認なしで Release を作れました。
- **「やらない」の記録を項目の問い（`ask`）に残すようにしました**（`skills/board/playbooks/answer.md`）: 4.0.2 の説明にある「`ask` に「やらない（元は開いたまま）」と残す」は、4.0.2 の公開物には入っておらず、この版から効きます。4.0.2 では、表示されずアーカイブで消える `doneReason` に書いていました。
- **互換性**: サブコマンドとタグの無い旧形式の `gh-release:owner/repo` は、ボードへの書き込みと `approval grant` で「target を読めません」と止まります。旧形式で記録済みの承認も通らなくなるので、項目を新しい形式で出し直してください。

### 改善
- **窓口が同じ中身を何度も文脈に流さないようにしました**（`scripts/yt/board.py`・`skills/board/playbooks/`）:
  - `yt.py board receipt` に `--out <フォルダ>` を足しました。`board writes --out` と同じく、中身を `<フォルダ>/_receipt.json` に置き、`write_db` の batch に渡す `file_path` だけの `writes` を出します。収集の回は、`board writes --out` とつないだ配列を `write_db` に 1 回で渡し、レシートの中身を出力と `writes` に書き写しません。
  - 作業のセッションの数を数えるとき（dispatch）と、DONE の項目のセッションを片づけるとき（answer の手順 6）の `list_sessions` を、窓口で読まずに安いサブエージェントに読ませ、セッションごとに 1 行だけ返させるようにしました。
  - 承認済みの操作をサブエージェントに任せるときの報告を、3 行以内（項目の ID、操作ごとの結果と URL、残ったこと）にしました。`board writes --out` の出力が `[]` のときは `write_db` を呼びません。

## [4.0.2] - 2026-12-16

### 修正
- **WAITING の項目にも返事を保存できるようにしました**（`skills/board/assets/board.html`）: 今までは WAITING の項目で `Save reply` を押しても「Question was updated since opened」と出て保存されず、使えるのは `Won't do`・`Already done` だけでした。保存した補足は TODO の下の REPLIED にまとまり、窓口が読んで進めたあと WAITING に戻ります。入力欄の案内も、窓口への言づてと分かる文にしました。
- **`Won't do`・`Already done` を、押しただけで DONE にしないようにしました**: 今までは入力欄が空なら、窓口を通さずページだけで DONE にしていました。元の Issue や PR が開いたまま残り、窓口も気づきませんでした。これからは選択肢の 1 つとして選んで `Save reply` で保存し、窓口が元の置き場を確かめます。閉じていれば DONE に移し、自分の Issue や PR が開いたままなら閉じるかを聞き直します。ほかの人の PR や連絡ツールの頼まれごとは、相手には何も書かずに DONE に移し、項目の問い（`ask`）に「やらない（元は開いたまま）」と残します。WAITING の項目でも選べます。
- **「やらない」「済んだ」に操作を束ねられないようにしました**（`scripts/yt/board.py`）: どの項目にも足す終わりの答えなので、`choiceBindings` に入れると `board writes` が止めます。閉じるつもりの返事が承認にならないようにするためです。補足の無い終わりの答えは、作業のセッションや `choiceWork` より先に窓口が受け取り、元の置き場を確かめます。
- **REPLIED の送るボタンを英語にしました**: 「送る（N 件）」「送った」を `Send to Claude (N)`・`Sent` にしました。

## [4.0.1] - 2026-12-16

### 修正
- **コメントや引用の中の記号で、承認が要る操作を見落とさないようにしました**（`scripts/yt/stop_gate.py`）: 引用符を含むコメント行（`# don't …`）や行の途中のコメント、引用の中の `<<EOF` のあとに書いた `gh pr merge` などを、承認なしで通していました。語の頭の `#` から行末をコメントとして読み飛ばし、引用・コメントの中の `<<` と `<<<` の末尾の `<<` をヒアドキュメントと見なくしました。前のヒアドキュメントの本文にある `'` で、後ろの本文をコマンドと読み違えることもなくなります。v3.5.0 以前からあった不具合です。
- **公開済みの Release の書き換えも承認の対象にしました**（`scripts/yt/stop_gate.py`）: `gh release edit`・`upload`・`delete-asset` を、`create`・`delete` と同じく確認で止めます。今までは本文やファイルを承認なしで書き換えられました。

### 開発者向け
- **承認まわりの複雑さ上限を上げるときの決まり**（`scripts/check-approval-complexity.py`・`scripts/check-pr-metrics.py`）: 上限を変える PR は、本文の「上限の変更」に理由を書きます。上げてよいのは `docs/threat-model.md` の「防ぐもの」の穴を塞ぐときだけで、塞ぐ穴と増えた文字数を書きます。`pr-metrics` ジョブが検査します。

## [4.0.0] - 2026-12-16

### 互換性のない変更
- **承認の根拠を、ボードに保存した返事だけにしました**（[#196](https://github.com/ryusukeokimatsu/your-turn/pull/196)・`scripts/yt/approval.py`・`scripts/yt/stop_gate.py`）:
  - 会話の発言から承認を作る仕組み（`approval grant --chat-approved`、人が打った発言かの判定、発言あたりの件数制限、5 分の期限）を外しました。フックからは、その発言を人が打ったかを確かめられないためです。
  - 承認したい操作は、ボードの項目ごとに返事を保存します。保存した返事は `REPLIED` に積まれ、窓口がまとめて処理します。
  - ボードに無い対象操作は、Claude Code 本体の確認ダイアログ（`ask`）で止まり、理由の 1 行にボードでの通し方が出ます。無人のセッションではダイアログが出せないため、ボードに載せてください。
  - `approval grant` は `--from-board`（項目のファイル・`read_db` の書き出しフォルダ・項目 ID）だけを受け付けます。

### 追加・改善
- **操作ごとの承認記録と実行状態**（[#196](https://github.com/ryusukeokimatsu/your-turn/pull/196)）:
  - 返事 1 つから、選んだ選択肢に束縛した操作ごとに 1 回きりの記録を作り、未実行・実行中・実行済み・結果不明の状態を持ちます。
  - 実行されなかった操作（外部 API のエラー、別のフックの差し止め）は、承認をやり直さずに再実行できます。結果不明の操作は、送信先を読み直して `approval resolve` で直してから再実行します。
  - 補足つきの返事は自動では通しません（許可した証跡 URL だけの補足、たとえば告知の permalink は除きます）。
  - 返事の取り消しや項目の書き換えは、窓口が次にボードを読み直したとき（`board pending`）に記録へ反映され、記録が無効になります。読み直すまでは、手元の写しにある前の返事で実行できます。
  - 窓口と作業セッションが同じ記録を同時に使っても、1 つの操作を実行できるのは片方だけです。
  - 夜間の委任: ボードで選んだ PR とその head SHA を、CI が緑になったら 1 回だけマージできます。見張りで起きたターンでも使えます。
- **止める対象の追加**（[#196](https://github.com/ryusukeokimatsu/your-turn/pull/196)）: GitHub MCP の Issue の作成・クローズ（`issue_write`）と自動マージの設定（`set_auto_merge`）を承認の対象にしました。
- **初回設定のつまずきの解消**（[#196](https://github.com/ryusukeokimatsu/your-turn/pull/196)）: 設定ファイルの新規作成・編集は確認ダイアログで進められるようにし、`packs.github` が有効なときは `setup check` が `git` の有無を確かめます。
- **窓口が読む量を減らし、「送る」ボタンと作業セッションへの振り分けを足しました**（[#198](https://github.com/ryusukeokimatsu/your-turn/pull/198)・`scripts/yt/board.py`・`skills/board/`）:
  - 窓口が 1 回に読む文字数を、「答えた」で 42,384 → 15,006、「更新して」で 59,474 → 30,596 に減らしました（`scripts/measure-hub-reads.py` で計測）。`board pending --plan` は判断が要る項目を詳しく、作業セッションに回す項目などを短い形で返し、WAITING の点検結果も同じ出力に含めます。`board writes` は同じ変更を 1 回だけ出します。
  - `skills/board/SKILL.md` を道案内と索引だけにし、コードが守っている決まりを手順書の文から外しました。
  - ボードの `REPLIED` に「送る（N 件）」ボタンを置きました。押すと、保存した返事を読むよう窓口に合図します（合図は承認の根拠にはなりません）。使うにはボードの capabilities に `room` が要ります。送れない環境ではボタンを出さず、今までどおり「答えた」と送ります。
  - push のあとにやり取りが続く作業（Issue の着手、PR への push、PR の作成）は、作業セッションに回すよう `board pending --plan` が判定します。
- **選択肢 1 つに複数の操作・ラベル付与の判定の統一・作業セッションからのボード承認・bot だけのスレッドへの返信**（[#195](https://github.com/ryusukeokimatsu/your-turn/pull/195)）。
