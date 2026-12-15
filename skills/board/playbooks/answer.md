# 返事を読んで進める

[SKILL.md](../SKILL.md) の「設計思想」「窓口の決まり」「項目の書き方」に従う。

1. ボードの項目を `read_db`（`collection: "items"`）の `out_dir` で書き出し、`python3 -B <プラグインのルート>/scripts/yt.py board pending --board <書き出したフォルダ> --plan` で、まだ進めていない返事（`repliedAt` が `handledAt` より後）とルーティング（`forward_session` / `close_only` / `hold` / `handle_in_hub`）・`session`・`url`・`work`・`state`・`ask`・`choices`・`choiceBindings`・`detail` 要約・書き出しファイルパスを **1 回の実行でまとめて取得**する。項目ごとの `cat` / `jq` で同じ情報を読み直さない（`detailTruncated: true` で全文が必要な項目だけ `--full-detail` か個別ファイルを読む）。`sessionHealth.rotateRecommended` が `true` のときは、このラウンドのボード反映完了後に [switch.md](switch.md) に従って新しいセッションでの窓口引き継ぎ（`窓口を引き継いで <このセッションの ID>`）をユーザーへ案内する。読めないときは、会話で答えてもらう。
    - 返事が「やらない」「済んだ」だけの項目は、ページが DONE に移している（`handledAt` が `repliedAt` と同じ）ので、ここには出てこない。
2. `route` が `forward_session`（`session` のある項目、作業のセッションが聞いた項目）は、窓口では `handledAt` や `column` を書き換えず、返事の中身も読まずに、該当する全セッションへ **1 応答内の並列 `send_message`** で「YOUR TURN!!! の `<項目の ID>` に返事がある（書き出しファイル: `<--plan の file パス>`）」とだけ一括送信する（作業のセッションがそのまま `--from-board <file>` で承認レコードを発行できるように `file` パスを常に添える）。送信に成功した項目は、手順 5 の末尾 `write_db(batch)` に `{"<項目の ID>": {"forwarded": true}}` のみを混ぜて `forwardedAt` を記録する（`handled` は同時に付けない。同時に指定すると `yt.py board writes` および `board-guard` が止める。ボード上で TODO の `REPLIED` から WAITING 先頭へ移り、次回の `board pending --plan` からも二重送信対象から外れる。再確認したいときは `--include-forwarded` を使う）。返事はそのセッションが読んで進め、完了・差し戻し報告を受けたあとの更新で `handled` を付ける（`yt.py board writes` が `forwardedAt` を自動でクリアする。[../worker.md](../worker.md)）。`send_message` が宛先不在で失敗したとき、または `list_sessions` でそのセッションがアーカイブ済み・エラー停止しており作業中でないと確かめられたときだけ、`forwarded` は付けずほかの項目と同じにこのセッションが引き取って進める。
3. ほかの返事のある項目（`close_only` / `hold` / `handle_in_hub`）ごとに、次のとおりに進める。承認済みの PR マージ・approve・レビュー投稿・base 取り込み・独立した調査は、窓口の長い文脈で直接コマンドを連打せず、対象項目の書き出し JSON パス・URL・承認済み SHA を渡した **サブエージェント（`Agent` ツール。リモート作業セッションを増やさず、空の文脈で賢さを落とさず並列実行できる）** へ並列委譲する。**重要: 空のサブエージェントは本手順を知らないため、委譲する操作が `stop-gate`（`merge` / `force_push` / `deploy` / `external_post`）に該当するときは、委譲プロンプトに「① 最新の版（`state` / head SHA、または同一 `base` 取り込みのみで生 3-dot diff が不変の PR）と未実行を確認 → ② 確認直後に下の `yt.py approval grant --from-board <手順 1 で書き出した項目の .json>` を実行 → ③ 本体操作を実行（実質差分が変わっていれば `grant` せず中止して報告）」の 3 段階を明記して渡す**（版未確認のまま先に `grant` せず、また無トークンで `gh pr review --approve` 等を叩かせない）。会話の経緯そのものが必要な相談は窓口本体（または担当の作業セッション）で扱う。
    - 返事が `choices` の 1 つを選んでいて、補足にほかの頼みがないとき（設定済みの証跡 URL のみが `replyNote` に貼られた場合を含む）は、その選択肢に束縛された操作（`choiceBindings` の配列または `count` で複数操作を束縛している場合はその全操作）への承認として扱って進める。進める前に、その返事の `state`（履歴の無い項目では項目の `state`）が、いま取り直した対象の版と同じであること（PR マージで同一 `base` への取り込みのみにより `headRefOid` が進み 3-dot diff が不変の場合を含む）と、その操作がまだ行われていないことを確かめる。実質差分が変わっているときは、進めずに、違いを項目に書いて、TODO で聞き直す（聞き直しや作業セッションからのエラー・版不一致差し戻しを反映するときも、古い返事に対する処理が一巡しているため `handled` に確認した返事の `repliedAt`［または手順 1 の書き出しからそのまま更新するときは `true`］を必ず入れる。入れないと `forwardedAt >= repliedAt > handledAt` が残り TODO ではなく WAITING に出てしまう）。停止ゲート（`yt.py hook stop-gate`: `merge` / `force_push` / `deploy` / `external_post`）または設定編集リース（`yt.py hook path-guard`: `config_edit`）の対象である場合は、各操作の実行直前に `python3 -B <プラグインのルート>/scripts/yt.py approval grant --action <種別> --target <対象> --from-board <手順 1 で書き出した項目の .json>`（現ターンの人間発言での直接承認時は下の「会話での承認一覧の出し方」に従い `--chat-approved --source "一覧 #<番号> 承認"`、PR マージで項目に SHA が無いときは `--head-sha <headRefOid>` を添える）で承認レコードを発行し、PR マージでは出力 JSON の `recommendedCommand`（リポジトリが許可するマージ方式フラグと `--match-head-commit` 付き）を含め **単一コマンド**（先頭の `cd <dir> &&` および単一引用符 `<<'EOF'` は可、別コマンドの `&&` 抱き合わせは `deny` でトークン温存のまま差し止められる）で実行する。信頼済み承認レコードに一致する単一操作は `stop-gate` / `path-guard` が `allow` を返すため、システム確認ポップアップ無しで一発通過する（`PreToolUse` の別ガードによる実行前停止や外部 API エラーによる非中断の実行失敗 `PostToolUseFailure` では、ボード返事が未撤回かつ有効期限内であれば承認レコードが保持されるため同じ単一操作のまま再実行でき、部分反映や内容変更を伴う場合のみ状態を確認したうえで承認を取り直す）。
    - 補足が質問のときは、調べて答える。
    - 補足が、選んだ操作とは別の頼みのときは、その頼みが [../references/stop-rules.md](../references/stop-rules.md) の「止まる所」・`profile.md` の優先規則のいずれかに当たるかを確かめる。どれにも当たらないものは進め、当たるものは案を出す。
    - 「やらない」は DONE に移す。「あとで」は、TODO のまま ON HOLD にする（`hold` を true にする）。ON HOLD の項目は、元の置き場で動きがあったとき、14 日以上経過したとき、およびユーザーが画面で戻したときに、ON HOLD から出して見直す。補足の付いた「済んだ」は、元の置き場で済んだことを確かめてから、DONE に移す。ユーザーの返事で DONE に移すときは、`doneBy` に `user` を入れる。
4. その操作に続く別の操作（直したあとにマージするなど）に承認が要るかは、「止まる所」に従う。マージすると決まった PR が base のブランチに遅れていれば、base の取り込みは、このときに行う（回数と止める条件は work の `playbooks/pr-fix.md` の手順 5）。base の取り込みのみで同じ `base` 上の 3-dot diff が変わらず CI が通過した場合は、`yt.py approval grant` および `stop-gate` が差分不変を検証して同じボード承認のまま新しい `headRefOid`（`--match-head-commit <新 OID>`）でのマージを通すため、ボードで聞き直さずに進めてよい。衝突解決や追加変更で PR の実質差分が変わった場合のみ、新しい `state`（`headRefOid`）にボード項目を更新して再確認を得てから進める（繰り返し遅れが生じるリポジトリでは GitHub Auto-merge / Merge Queue の導入を提案する）。PR をマージしたあとは、紐づく Issue のチェックボックスと残作業を読み直し、[SKILL.md](../SKILL.md) の「項目の書き方」に従って DONE にするか次の TODO / WAITING に更新するかを決める。Slack 等の連絡ツールへの投稿は、文面を返すところまでにする。
5. 1 ターン内のボード読み書きは **先頭の `read_db` 1 回と末尾の `write_db(batch)` 1 回に集約**し、1 件処理するたびに小刻みにボードを更新しない。進めた全項目の変更を 1 つの JSON にまとめ、今の状態に合わせて列、`ask`、`detail` などを書く。質問への答えは `detail` に書き、ユーザーが次にすることが残る項目は TODO に置く。手順 1 で読んだ最新の返事まで進めたら、変更に `"handled": true` を入れる。途中までなら、`handled` に最後に進めた返事の `repliedAt` を指定する。
    - `python3 -B <プラグインのルート>/scripts/yt.py board writes --board <手順 1 で書き出したフォルダ> --changes -`（標準入力から JSON を渡すか、`--changes <変更のファイル>` を指定）の出力を、`write_db` の `db_op: "batch"` **1 回**で一括適用する（項目ごとの単発 `write_db` や一時ファイル往復の `Bash` を連打しない）。同じ書き出しを使うと、そのあとに届いた返事は未処理のまま残る。
6. 進めた項目が DONE になり（PR のマージ完了や「やらない」等）、Claude Code のデスクトップアプリで `list_sessions` と `archive_session` が使え、その仕事のために立てたリンク済みの作業セッションが残っていれば、`list_sessions` と `--plan` の `onHoldSessions` で作業中でも別の確認待ち・ON HOLD 紐づきでもなく残作業が無いことを確かめたうえで、対象セッションを **並列 `archive_session`** で一括アーカイブする（あとで同じ仕事をやり直すときは、戻さずに新しく立てる。[dispatch.md](dispatch.md) の「やり直すとき」）。ツールが使えない環境では飛ばし、完全削除（`delete_session`）は行わない。
7. 進めた結果（アーカイブした作業セッションがあればその名前も）を、項目ごとに会話で報告する。返事のない項目には触れない。
8. 返事で決まったことは、principles スキルの `references/records.md` に従って置き場に残す案を出す。ボードの返事は、置き場の代わりにしない。

## 返事の扱い

ボードの返事の扱いは、ここに書く。ほかの手順とスキルは、ここを指す。

- 項目を書き換える直前に、その項目を読み直す。まだ進めていない返事があれば、集める手順では、その項目を変えずに報告に出す（[collect.md](collect.md) の「ボードの更新」）。ほかの手順では、その返事を先に進める。
- ページは、`handledAt` が `repliedAt` 以降の返事を処理済みとして扱う。進めた返事があれば `handledAt` にその `repliedAt` を、無ければ読み直した `handledAt`（無ければ空の文字列）を入れる。
- `ask`・`column`・`choices` を変える書き込みに `handledAt` を入れ忘れることと、今より先の時刻を書くことを、`yt.py hook board-guard`（実装: `scripts/yt/board_guard.py`）が Claude Code のフックとして止める。入れ方は、手順 5 の `handled` にある（進めた返事が無い書き込みでは `handled` を書かない。どちらも `yt.py board writes` が `handledAt` を入れる）。

## 会話での承認一覧の出し方

会話の中で停止対象操作（`merge`・`force_push`・`deploy`・`external_post`・`config_edit`）の承認をユーザーに聞くとき（Artifact を使えない環境や、いまの会話の続きで複数件まとめて確認するとき）は、1 件ずつ順番に聞かず **1 つの番号付き一覧**にまとめて出す。`yt.py approval grant --chat-approved` は直前のアシスタント発言の番号付き一覧と人間の返信を照合し、選択された番号・対象・操作種別・文面だけに 1 回限りの承認レコードを発行する。

- **1 行に書く要素**: `<番号>. <操作種別>: <対象> <文面・件名・ラベル>` の形で、操作種別・完全な対象（`owner/repo#番号`、`linear-team:<TEAM>`、`<Issue ID>`、`owner/repo@<ブランチ>` など）・送る文面全文を 1 項目ごとに明記する。起票は件名を `「…」` で囲み本文を ` — ` の後ろに続け、文面のない状態変更や本文なし Approve は対象まで書く。
- **出し方の例**:
  ```text
  以下の操作を実行してよいですか？（「全部OK」または「1, 3 OK」「1はOK、2は保留」のように番号で答えてください）
  1. Approve: acme/webapp#101 「LGTM です。テスト通過を確認しました。」
  2. 起票: linear-team:ENG 「ログイン失敗時の再試行を整理する」 — 401 応答時のトークン更新順序を揃えます。
  3. Done: ENG-10
  4. コメント: acme/webapp#55 「対応方針を Issue に追記しました。」
  5. ラベル付与: acme/webapp#61 needs-triage
  6. マージ: acme/webapp#42
  ```
- **返信後の発行と実行**: ユーザーが `全部OK` や `1, 3 OK` と答えたら、選択された番号ごとに実行直前に `python3 -B <プラグインのルート>/scripts/yt.py approval grant --action <種別> --target <対象> --chat-approved --source "一覧 #<番号> 承認"`（`merge` は `--head-sha <40桁SHA>` を添える）を発行し、1 件ずつ単一コマンド（または単一 MCP 呼び出し）で実行する。一覧に載せていない対象・選ばれていない番号・一覧と異なる文面は発行または `stop-gate` で拒否されるため、内容を変えるときは一覧を出し直して承認を取り直す。
