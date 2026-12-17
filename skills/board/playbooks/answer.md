# 返事を読んで進める

窓口から返事 1 回分を任されたサブエージェント（[SKILL.md](../SKILL.md) の「返事を任せる」）が、手順 1〜6 を行い、手順 7 では依頼文の形で窓口に返す。この手順の「窓口」は任された側を指す（任せられなかったときは、窓口が手順 7 まで行う）。[SKILL.md](../SKILL.md) の「窓口の決まり」に従う。

ページの「Send to Claude」から届く合図（`{kind: "your-turn-replied", items: [...]}`）は、承認の根拠ではない。ページは送信前に項目の `sentAt`・`sentRepliedAt` を保存して `PROCESSING`（編集・取り消し不可、15 分超過時は `Release` 可）にし、窓口が `handled` または `forwarded` を書くと解除される。合図を受けたら「答えた」と同じに手順 1 から進め、`board pending` で保存済みの返事を読む（合図の `items` は読む項目の目安にとどめ、そこに無い返事も進める）。

1. **読む。** ボードの書き出しはサブエージェント（`model: "haiku"`）に任せ、`read_db` の一覧を窓口に入れない。サブエージェントが Artifact を使えないときだけ、窓口で同じ `read_db` を呼ぶ。

    読み出しの依頼文:

    ```text
    Artifact の read_db を 1 回だけ呼ぶ（url: <boardUrl>、db_op: "list"、collection: "items"、query: {"limit": 1000}、out_dir: <scratchpad>/board-<時刻>）。書き出したフォルダのパスだけを 1 行で返し、ほかのことはしない。
    ```

    続けて `python3 -B <プラグインのルート>/scripts/yt.py board pending --board <フォルダ> --plan` を 1 回だけ実行する。`items` に進めていない返事が古い順に、`waiting` に待ち先の照合で動かす判断が要る項目が出る。`handle_in_hub` の項目と、進めていない返事が 2 つ以上ある項目だけが `detail`・`choices`・`replies` を持つ（`detailTruncated: true` で全文が要るときだけ `file` を読む）。読めないときは、会話で答えてもらう。

2. **`route` に従う。** どこへ回すかは `board.py` が決める。

    | `route` | すること |
    |---|---|
    | `forward_session` | 返事の中身を読まず、該当する全セッションへ 1 応答内の並列 `send_message` で「YOUR TURN!!! の `<ID>` に返事がある（書き出しファイル: `<file>`）」と送る。送れた項目は手順 5 の変更に `{"forwarded": true}` だけを入れる。宛先不在で失敗したか、`list_sessions` でアーカイブ済み・エラー停止と確かめたときだけ、`handle_in_hub` と同じに窓口が引き取る |
    | `dispatch_session` | [dispatch.md](dispatch.md) に従って作業のセッションを立てる。依頼文の対象は `url`（と `work`）、手順書は `playbook`、補足は `replyNote`、項目は `file`。立てたら項目を WAITING（`waitFor` にセッションの ID）にして `handled` を付ける |
    | `close_only` | 補足の無い「やらない」「済んだ」（`reply`・`session`・`url` が出る）。元の置き場を読み直し、DONE に移すと決めてから、`session` があればそのセッションに止めてよいと `send_message` で伝える。「済んだ」は、元の置き場で済んでいなければ違いを書いて TODO で聞き直す。閉じている（マージ・クローズ済み）か元の置き場の無い項目（`chat-`・`note-`）なら DONE に移す（`doneBy: "user"`）。ユーザーが閉じられるもの（自分の Issue・PR）が開いたままなら、DONE にせず、閉じる（Issue は Canceled）かを TODO で聞き直す（`choiceBindings` で操作を束ねる）。ほかの人のもの（レビュー依頼、連絡ツールの頼まれごと）は DONE に移し、`ask` に「やらない（元は開いたまま）」と書く（DONE の列に出て、翌日以降の退避先 `archive` にも残る。`doneReason` は PR 本文の未完了チェックを意図して残す理由の欄なので使わない） |
    | `hold` | TODO のまま `hold: true` にする |
    | `handle_in_hub` | 手順 3 |

    `waiting` に挙がった項目は、[collect/waiting.md](collect/waiting.md) に従って TODO か DONE に移す。

3. **窓口で進める（`handle_in_hub`）。** 1 回で終わる承認済みの操作（マージ、approve、レビュー投稿、base の取り込み）と独立した調査は、項目の `file` と URL を渡したサブエージェントに並列で任せてよい。依頼文には「`python3 -B <プラグインのルート>/scripts/yt.py approval grant --from-board <file>` で承認を記録し、GitHub 操作は `python3 -B <プラグインのルート>/scripts/yt.py exec <granted>`（複数操作は順に実行）、それ以外の操作は出力の `ops` を 1 つずつ単一コマンドで実行する。報告は 3 行以内（項目の ID、操作ごとの結果と URL、残ったこと）にする」と書く。
    - 返事が `choices` の 1 つを選び補足が無い（設定済みの証跡 URL だけの補足を含む）ときは、`choiceBindings` があれば `python3 -B <プラグインのルート>/scripts/yt.py approval grant --from-board <file>` で記録にする。承認した GitHub 操作（マージ・レビュー・コメント・起票・クローズ・ラベル・レビュアー）は、コマンド構文の揺れや二重承認を避けるため `python3 -B <プラグインのルート>/scripts/yt.py exec <granted>`（複数操作は `--op <番号>` または順に実行）で実行する。それ以外の操作は出力の `ops` を 1 つずつ単一コマンド（先頭の `cd <dir> &&` と `<<'EOF'` は可）で実行する。通らないときは、返った 1 行の通し方に従う。head が変わって実質差分も変わったなど前提が違うときは、進めずに違いを項目に書いて TODO で聞き直す（`handled` は付ける）。
    - 送信先が受け付けなかったと分かる失敗（HTTP の 4xx・503、別のフックの差し止め）はそのまま再実行できる。受け付けたか分からない（タイムアウト・中断）操作は、送信先を読み直し、`yt.py approval resolve <記録> --op <番号> --done`（されていなければ `--not-done`）を実行してから進める。
    - 補足が質問なら、調べて答える。選んだ操作と別の頼みなら、[../references/stop-rules.md](../references/stop-rules.md) の「止まる所」・`profile.md` の優先規則に当たるかを確かめ、当たらなければ進め、当たれば案を出す。
    - WAITING の項目に付いた補足（ページは WAITING の項目にも返事を保存でき、REPLIED にまとめて出す）は、待ち先への言づてか質問として読み、答えるか進めてから、待ちが続くなら WAITING のまま `handled` を付ける。
    - 「済んだ」は、補足の有無にかかわらず、元の置き場で済んだことを確かめてから DONE に移す（`doneBy: "user"`）。済んでいなければ、違いを書いて TODO で聞き直す。補足の付いた「やらない」も `close_only` と同じに元の置き場を確かめる。補足が「あとで」だけなら、TODO のまま `hold: true` にする。ON HOLD の項目は、元の置き場で動きがあったとき、14 日以上たったとき、ユーザーが画面で戻したときに見直す。
    - 同じ項目に進めていない返事が 2 つ以上あるときは（`replies` に全部が出る）、古い順にすべて読んでから進める。

4. **続く操作。** 続く操作（直したあとのマージなど）の承認は「止まる所」に従う。マージすると決まった PR が base に遅れていれば、このときに取り込む（回数と止める条件は work の `playbooks/pr-fix.md` の手順 5）。取り込みで同じ base 上の 3-dot diff が変わらなければ、同じ承認のまま新しい head でマージできる。実質差分が変わったときだけ、新しい `state` にして聞き直す。マージ後は紐づく Issue を読み直し、[../references/items.md](../references/items.md) の「列を移すとき」に従う。連絡ツールへの投稿は、文面を返すところまでにする。

5. **書く（1 ターンに 1 回）。** 進めた全項目の変更を 1 つの JSON にまとめる（質問への答えは `detail` に、ユーザーの次の手が残る項目は TODO に）。手順 1 で読んだ最新の返事まで進めたら `"handled": true`、途中までなら最後に進めた返事の `repliedAt` を入れる。`python3 -B <プラグインのルート>/scripts/yt.py board writes --board <手順 1 のフォルダ> --changes - --out <scratchpad>/writes-<時刻>` の出力（`file_path` だけの `writes`）を、そのまま `write_db` の `db_op: "batch"` の `writes` に 1 回で渡す（出力が `[]` なら `write_db` を呼ばない）。同じ書き出しを使うので、そのあとに届いた返事は未処理のまま残る。

6. **片づける。** DONE になった項目のために立てた作業セッションは、[collect/cleanup.md](collect/cleanup.md) の「完了した子セッションのアーカイブ」に従ってアーカイブする。`--plan` の `onHoldSessions` に挙がったセッション（ON HOLD の項目に紐づく）はアーカイブしない。`list_sessions` はサブエージェント（`model: "haiku"`）に読ませ、対象のセッションごとに 1 行（ID、`status_bucket`、アーカイブ済みか、最後の報告が判断を求めているか残作業があるか）だけ返させる。

7. **報告する。** 任された側は、依頼文の形で窓口に返す。窓口は、進めた結果（アーカイブしたセッションの名前を含む）を項目ごとに会話で出す。項目は、`#<no>` に `<boardUrl>#<no>` へのリンクを付けた項番のリンクと `title` で指す（例: `[#12](https://claude.ai/code/artifact/<ボードの ID>#12) PR #34 のマージ`。開くとボードのその項目が開く）。項番は書き出しの `no` か `pending --plan` の `no`、この回で振った項目は `board writes` が標準エラーに出す `項番:` の行にある。返事のない項目には触れない。返事で決まったことは、principles スキルの `references/records.md` に従って置き場に残す案を出す（ボードの返事は置き場の代わりにしない）。

## 返事の扱い

ほかの手順とスキルは、ここを指す。

- 項目を書き換える直前に、その項目を読み直す。進めていない返事があれば、集める手順ではその項目を変えずに報告に出し、ほかの手順ではその返事を先に進める。
- 承認の記録は、返事の取り消し・項目の書き換え・`handled` で切れる。書き換えたあとに進めるには、ボードで選び直してもらう。
