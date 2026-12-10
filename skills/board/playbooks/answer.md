# 返事を読んで進める

[SKILL.md](../SKILL.md) の「設計思想」「窓口の決まり」「項目の書き方」に従う。

1. ボードの項目を `read_db`（`collection: "items"`）の `out_dir` で書き出し、`python3 -B <プラグインのルート>/scripts/yt.py board pending --board <書き出したフォルダ> --plan` で、まだ進めていない返事（`repliedAt` が `handledAt` より後）とルーティング（`forward_session` / `close_only` / `hold` / `handle_in_hub`）・`session`・`url`・`work`・書き出しファイルパスを **1 回の実行でまとめて取得**する。項目ごとの `cat` / `jq` で同じ情報を読み直さない（`detail` など追加の欄が必要な項目だけを読む）。読めないときは、会話で答えてもらう。
    - 返事が「やらない」「済んだ」だけの項目は、ページが DONE に移している（`handledAt` が `repliedAt` と同じ）ので、ここには出てこない。
2. `route` が `forward_session`（`session` のある項目、作業のセッションが聞いた項目）は、窓口では `handledAt` を書き換えず、返事の中身も読まずに、該当する全セッションへ **1 応答内の並列 `send_message`** で「YOUR TURN!!! の `<項目の ID>` に返事がある」とだけ一括送信する（作業のセッションが Artifact を持たないときは、`--plan` の `file` パスも添える）。返事はそのセッションが読んで進め、`handledAt` を更新する（[../worker.md](../worker.md)）。`send_message` が宛先不在で失敗したとき、または `list_sessions` でそのセッションがアーカイブ済み・エラー停止しており作業中でないと確かめられたときだけ、ほかの項目と同じにこのセッションが引き取って進める。
3. ほかの返事のある項目（`close_only` / `hold` / `handle_in_hub`）ごとに、次のとおりに進める。承認済みの PR マージ・base 取り込み・独立した調査は、窓口の長い文脈で直接コマンドを連打せず、対象項目の書き出し JSON パス・URL・承認済み SHA を渡した **サブエージェント（`Agent` ツール。リモート作業セッションを増やさず、空の文脈で賢さを落とさず並列実行できる）** へ並列委譲する。会話の経緯そのものが必要な相談は窓口本体（または担当の作業セッション）で扱う。
    - 返事が `choices` の 1 つを選んでいて、補足にほかの頼みがないときは、その 1 つの操作への承認として扱って進める。進める前に、その返事の `state`（履歴の無い項目では項目の `state`）が、いま取り直した対象の版と同じであることと、その操作がまだ行われていないことを確かめる。違うときは、進めずに、違いを項目に書いて、TODO で聞き直す。版の一致を確かめた操作が停止ルールの決定的ゲート（`yt.py hook stop-gate`: `merge` / `force_push` / `deploy` / `external_post`）の対象である場合は、実行の直前に `python3 -B <プラグインのルート>/scripts/yt.py approval grant --action <種別> --target <対象> --from-board <手順 1 で書き出した項目の .json>`（`<対象>` は PR/GitHub Issue なら `owner/repo#番号` または URL［PR の `merge` は承認済み head SHA が束縛されるため、会話承認時などで項目に SHA が無いときは `--head-sha <headRefOid>`、ベースブランチ名を明示するときは `--base-ref <branch>` を添える］、リポジトリへの Issue 起票なら `owner/repo`、Slack なら `<channel_id>`、Linear なら `<ISSUE-ID>`、GitHub Release なら `gh-release:<owner/repo>`、force push なら `<owner/repo>@<ブランチ>` または `<リポジトリパス>@<ブランチ>`、ローカルデプロイなら `<リポジトリパス>`。会話のみで承認を得た場合は `--chat-approved --source "<承認発言の要約>"`）を実行してローカルの一回限り承認レコードを発行してからコマンドまたは MCP ツールを呼ぶ。トークンは `PreToolUse` で仮予約（リース 600 秒以上）され、`PostToolUse` およびツール開始後の `PostToolUseFailure` で fail-closed に確定削除される。`AVAILABLE` へ戻るのは未実行の `PreToolUse` 一部承認ロールバック時のみ（事後フック自体が届かない場合も `leaseUntil` 失効後に期限切れ整理されるため、実行開始後に失敗した操作を再試行するときは状態を確認したうえで承認を取り直す）。
    - 補足が質問のときは、調べて答える。
    - 補足が、選んだ操作とは別の頼みのときは、その頼みが [../references/stop-rules.md](../references/stop-rules.md) の「止まる所」・`profile.md` の優先規則のいずれかに当たるかを確かめる。どれにも当たらないものは進め、当たるものは案を出す。
    - 「やらない」は DONE に移す。「あとで」は、TODO のまま ON HOLD にする（`hold` を true にする）。ON HOLD の項目は、元の置き場で動きがあったときと、ユーザーが画面で戻したときに、ON HOLD から出す。補足の付いた「済んだ」は、元の置き場で済んだことを確かめてから、DONE に移す。ユーザーの返事で DONE に移すときは、`doneBy` に `user` を入れる。
4. その操作に続く別の操作（直したあとにマージするなど）に承認が要るかは、「止まる所」に従う。マージすると決まった PR が base のブランチに遅れていれば、base の取り込みは、このときに行う（回数と止める条件は work の `playbooks/pr-fix.md` の手順 5）。base の取り込みで PR の `headRefOid` が変わったとき、承認時点と同一の base リポジトリ・ブランチからの純粋なベースマージのみであれば元の `merge` トークンでも通過できるが、それ以外の差分変化・rebase・コンフリクト解消・base 変更・追加コミットが入った場合は、CI の通過を確かめたうえで新しい `state`（`headRefOid`）にボード項目を更新して再確認（または新しい `headRefOid` を明示した会話承認）を得てから `yt.py approval grant` と `gh pr merge --match-head-commit <OID>` を実行する。PR をマージしたあとは、紐づく Issue のチェックボックスと残作業を読み直し、[SKILL.md](../SKILL.md) の「項目の書き方」に従って DONE にするか次の TODO / WAITING に更新するかを決める。Slack 等の連絡ツールへの投稿は、文面を返すところまでにする。
5. 1 ターン内のボード読み書きは **先頭の `read_db` 1 回と末尾の `write_db(batch)` 1 回に集約**し、1 件処理するたびに小刻みにボードを更新しない。進めた全項目の変更を 1 つの JSON にまとめ、今の状態に合わせて列、`ask`、`detail` などを書く。質問への答えは `detail` に書き、ユーザーが次にすることが残る項目は TODO に置く。手順 1 で読んだ最新の返事まで進めたら、変更に `"handled": true` を入れる。途中までなら、`handled` に最後に進めた返事の `repliedAt` を指定する。
    - `python3 -B <プラグインのルート>/scripts/yt.py board writes --board <手順 1 で書き出したフォルダ> --changes <変更のファイル>` の出力を、`write_db` の `db_op: "batch"` **1 回**で一括適用する（項目ごとの単発 `write_db` を連打しない）。同じ書き出しを使うと、そのあとに届いた返事は未処理のまま残る。
6. 進めた項目が DONE になり（PR のマージ完了や「やらない」等）、Claude Code のデスクトップアプリで `list_sessions` と `archive_session` が使え、その仕事のために立てたリンク済みの作業セッションが残っていれば、`list_sessions` で作業中でも別の確認待ちでもなく残作業が無いことを確かめたうえで、対象セッションを **並列 `archive_session`** で一括アーカイブする（あとで同じ仕事をやり直すときは、戻さずに新しく立てる。[dispatch.md](dispatch.md) の「やり直すとき」）。ツールが使えない環境では飛ばし、完全削除（`delete_session`）は行わない。
7. 進めた結果（アーカイブした作業セッションがあればその名前も）を、項目ごとに会話で報告する。返事のない項目には触れない。
8. 返事で決まったことは、principles スキルの `references/records.md` に従って置き場に残す案を出す。ボードの返事は、置き場の代わりにしない。

## 返事の扱い

ボードの返事の扱いは、ここに書く。ほかの手順とスキルは、ここを指す。

- 項目を書き換える直前に、その項目を読み直す。まだ進めていない返事があれば、集める手順では、その項目を変えずに報告に出す（[collect.md](collect.md) の「ボードの更新」）。ほかの手順では、その返事を先に進める。
- ページは、`handledAt` が `repliedAt` 以降の返事を処理済みとして扱う。進めた返事があれば `handledAt` にその `repliedAt` を、無ければ読み直した `handledAt`（無ければ空の文字列）を入れる。
- `ask`・`column`・`choices` を変える書き込みに `handledAt` を入れ忘れることと、今より先の時刻を書くことを、`yt.py hook board-guard`（実装: `scripts/yt/board_guard.py`）が Claude Code のフックとして止める。入れ方は、手順 5 の `handled` にある（進めた返事が無い書き込みでは `handled` を書かない。どちらも `yt.py board writes` が `handledAt` を入れる）。
