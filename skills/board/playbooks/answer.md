# 返事を読んで進める

窓口から返事 1 回分を任されたサブエージェント（[SKILL.md](../SKILL.md) の「返事を任せる」）が、手順 1〜6 を行い、手順 7 では依頼文の形で窓口に返す。この手順の「窓口」は任された側を指す（任せられなかったときは、窓口が手順 7 まで行う）。[SKILL.md](../SKILL.md) の「窓口の決まり」に従う。

ページの「Send to Claude」から届く合図（`{kind: "your-turn-replied", items: [...]}`）は、承認の根拠ではない。ページは送信前に項目の `sentAt`・`sentRepliedAt` を保存して `PROCESSING`（編集・取り消し不可、15 分超過時は `Release` 可）にし、窓口が `handled` または `forwarded` を書くと解除される。合図を受けたら「答えた」と同じに手順 1 から進め、`board pending` で保存済みの返事を読む（合図の `items` は読む項目の目安にとどめ、そこに無い返事も進める）。会話で「答えた」を受けたときも、手順 1 の `board mark-sent` で未ロックの `REPLIED` 項目を同じ `PROCESSING` にロックしてから処理を始める。

1. **読む（未ロック項目があれば先にロックする）。** ボードの書き出しはサブエージェント（`model: "haiku"`）に任せ、`read_db` の一覧を窓口に入れない。サブエージェントが Artifact を使えないときだけ、窓口で同じ `read_db` を呼ぶ。

    読み出しの依頼文:

    ```text
    Artifact の read_db を 1 回だけ呼ぶ（url: <boardUrl>、db_op: "list"、collection: "items"、query: {"limit": 1000}、out_dir: <scratchpad>/board-<時刻>）。書き出したフォルダのパスだけを 1 行で返し、ほかのことはしない。
    ```

    続けて `python3 -B <プラグインのルート>/scripts/yt.py board mark-sent --board <フォルダ> --out <scratchpad>/sent-<時刻>` を実行し、出力が `[]` でなければそのまま `write_db`（`db_op: "batch"`）に 1 回で渡して `REPLIED` 項目を `PROCESSING` にロックする（「Send to Claude」経由でロック済みなら `[]` が返るので `write_db` は不要）。そのうえで `python3 -B <プラグインのルート>/scripts/yt.py board pending --board <フォルダ> --plan` を 1 回だけ実行する。`items` に進めていない返事が古い順に、`waiting` に待ち先の照合で動かす判断が要る項目が出る。`handle_in_hub` の項目と、進めていない返事が 2 つ以上ある項目だけが `detail`・`choices`・`replies` を持つ（`detailTruncated: true` で全文が要るときだけ `file` を読む）。読めないときは、会話で答えてもらう。

2. **`route` に従う。** どこへ回すかは `board.py` が決める。

    | `route` | すること |
    |---|---|
    | `forward_session` | 返事の中身を読まず、該当する全セッションへ 1 応答内の並列 `send_message` で「YOUR TURN!!! の `<ID>` に返事がある（書き出しファイル: `<file>`）」と送る。送れた項目は手順 5 の変更に `{"forwarded": true}` だけを入れる。宛先不在で失敗したか、`list_sessions` でアーカイブ済み・エラー停止と確かめたときだけ、`handle_in_hub` と同じに窓口が引き取る |
    | `dispatch_session` | [dispatch.md](dispatch.md) に従って作業のセッションを立てる。依頼文の対象は `url`（と `work`）、手順書は `playbook`、補足は `replyNote`、項目は `file`。立てたら項目を WAITING（`waitFor` にセッションの ID）にして `handled` を付ける |
    | `close_only` | 補足の無い「やらない」「済んだ」（`reply`・`session`・`url` が出る）。元の置き場を読み直し、DONE に移すと決めてから、`session` があればそのセッションに止めてよいと `send_message` で伝える。「済んだ」は、元の置き場で済んでいなければ違いを書いて TODO で聞き直す。閉じている（マージ・クローズ済み）か元の置き場の無い項目（`chat-`・`note-`）なら DONE に移す（`doneBy: "user"`）。ユーザーが閉じられるもの（自分の Issue・PR）が開いたままなら、DONE にせず、閉じる（Issue は Canceled）かを TODO で聞き直す（`choiceBindings` で操作を束ねる）。ほかの人のもの（レビュー依頼、連絡ツールの頼まれごと）は DONE に移し、`ask` に「やらない（元は開いたまま）」と書く（DONE の列に出て、翌日以降の退避先 `archive` にも残る。`doneReason` は PR 本文の未完了チェックを意図して残す理由の欄なので使わない） |
    | `hold` | TODO のまま `hold: true` にする |
    | `handle_in_hub` | 手順 3 |

    `waiting` に挙がった項目は、[collect/waiting.md](collect/waiting.md) に従って TODO か DONE に移す。

3. **窓口で進める（`handle_in_hub`）。** 1 回で終わる承認済みの操作（マージ、approve、レビュー投稿、スレッド返信、draft 解除、Release の公開、base の取り込み）と独立した調査は、項目の `file` と URL を渡したサブエージェントに並列で任せてよい。依頼文には「まず `replyNote` を確かめ、条件変更・質問・保留の指示なら実行せずに窓口へ返す。そのまま進めてよい補足（メモ・証跡 URL 等）または補足なしなら、`python3 -B <プラグインのルート>/scripts/yt.py approval grant --from-board <file>` で承認を記録し、対応している GitHub 操作（マージ・投稿・スレッド返信・クローズ・ラベル・レビュアー・draft 解除・`gh release`）は `python3 -B <プラグインのルート>/scripts/yt.py exec <granted>`（複数操作は順に実行）、それ以外の操作は出力の `ops` を 1 つずつ単一コマンドで実行する。ゲートや事前検査で止まったら `deny` のまま放置せず理由を返す。報告は 3 行以内（項目の ID、操作ごとの結果と URL、残ったこと）にする」と書く。
    - 返事が `choices` の 1 つを選んでいるときは、**実行前に必ず補足（`replyNote`）を読む**。補足が質問・文面や条件の変更・保留の指示なら、`approval grant` や操作を実行せず、内容を反映して TODO で聞き直す（`handled` は付ける）。補足が無い、または単なるメモ・報告・証跡 URL など選んだ操作をそのまま進めてよい内容なら、`choiceBindings` があれば `python3 -B <プラグインのルート>/scripts/yt.py approval grant --from-board <file>` で記録にする。承認した GitHub 操作（マージ・レビュー・コメント・スレッド返信・起票・クローズ・ラベル・レビュアー・draft 解除・`gh release` の公開／作成／削除）は `python3 -B <プラグインのルート>/scripts/yt.py exec <granted>`（複数操作は `--op <番号>` または順に実行）で実行し、Slack MCP やデプロイ CLI などそれ以外の操作は出力の `ops` を 1 つずつ単一コマンド（先頭の `cd <dir> &&`・`"$(cat <<'EOF'...)"`・末尾 `2>&1` は可）で実行する。停止ゲート・`exec`・`execPreflight` で止まったときは、`deny` で終わらせず、返った 1 行の通し方に従って直すか、ユーザーの再判断が要るなら理由と選択肢をボードの TODO に載せて聞き直す（`handled` は付ける）。
    - 送信先が受け付けなかったと分かる失敗（HTTP の 4xx・503、別のフックの差し止め）はそのまま再実行できる。受け付けたか分からない（タイムアウト・中断）操作は、送信先を読み直し、`yt.py approval resolve <記録> --op <番号> --done`（されていなければ `--not-done`）を実行してから進める。リリース用の一括スクリプトなど停止ゲートを通らない経路で完了した `pending` 操作は、送信先で完了を確かめたうえで `yt.py approval resolve <記録> --op <番号> --done --evidence <確認先URL等>` で完了にする。
    - 選択肢を選ばず補足だけが付いているとき、または補足が選んだ操作とは別の頼みのときは、質問なら調べて答え、操作なら [../references/stop-rules.md](../references/stop-rules.md) の「止まる所」・`profile.md` の優先規則に当たるかを確かめ、当たらなければ進め、当たれば TODO に選択肢を出して聞く。
    - WAITING の項目に付いた補足（ページは WAITING の項目にも返事を保存でき、REPLIED にまとめて出す）は、待ち先への言づてか質問として読み、答えるか進めてから、待ちが続くなら WAITING のまま `handled` を付ける。
    - 「済んだ」は、補足の有無にかかわらず、元の置き場で済んだことを確かめてから DONE に移す（`doneBy: "user"`）。済んでいなければ、違いを書いて TODO で聞き直す。補足の付いた「やらない」も `close_only` と同じに元の置き場を確かめる。補足が「あとで」だけなら、TODO のまま `hold: true` にする。ON HOLD の項目は、元の置き場で動きがあったとき、14 日以上たったとき、ユーザーが画面で戻したときに見直す。
    - 同じ項目に進めていない返事が 2 つ以上あるときは（`replies` に全部が出る）、古い順にすべて読んでから進める。

4. **続く操作。** 続く操作（直したあとのマージなど）の承認は「止まる所」に従う。マージすると決まった PR が base に遅れていれば、このときに取り込む（回数と止める条件は work の `playbooks/pr-fix.md` の手順 5）。同じ `base` ブランチへの純粋な取り込み（3-dot 正規化 diff が不変）であり、かつ取り込み後の現在 head で必須チェック（CI・plan）がすべて緑になっていれば、同じ承認のまま現在の head SHA でマージできる（PR の変更差分が変わったとき、マージ先 `base` が変わったとき、競合解消が入ったときは新しい `state` にして TODO で聞き直す）。マージ後は紐づく Issue を読み直し、[../references/items.md](../references/items.md) の「列を移すとき」に従う。連絡ツールへの投稿は、`profile.md` や組織規則で AI 実行が許可されてボードで承認された操作を除き、文面を返すところまでにする。

5. **書く（1 ターンに 1 回）。** 進めた全項目の変更を 1 つの JSON にまとめる（質問への答えは `detail` に、ユーザーの次の手が残る項目は TODO に）。手順 1 で読んだ最新の返事まで進めたら `"handled": true`、途中までなら最後に進めた返事の `repliedAt` を入れる。`python3 -B <プラグインのルート>/scripts/yt.py board writes --board <手順 1 のフォルダ> --changes - --out <scratchpad>/writes-<時刻>` の出力（`file_path` だけの `writes`）を、そのまま `write_db` の `db_op: "batch"` の `writes` に 1 回で渡す（出力が `[]` なら `write_db` を呼ばない）。同じ書き出しを使うので、そのあとに届いた返事は未処理のまま残る。

6. **片づける。** DONE になった項目のために立てた作業セッションは、[collect/cleanup.md](collect/cleanup.md) の「完了した子セッションのアーカイブ」に従ってアーカイブする。`--plan` の `onHoldSessions` に挙がったセッション（ON HOLD の項目に紐づく）はアーカイブしない。`list_sessions` はサブエージェント（`model: "haiku"`）に読ませ、対象のセッションごとに 1 行（ID、`status_bucket`、アーカイブ済みか、最後の報告が判断を求めているか残作業があるか）だけ返させる。

7. **報告する。** 任された側は、依頼文の形で窓口に返す。窓口は、進めた結果（アーカイブしたセッションの名前を含む）を項目ごとに会話で出す。項目は、`#<no>` に `<boardUrl>#<no>` へのリンクを付けた項番のリンクと `title` で指す（例: `[#12](https://claude.ai/code/artifact/<ボードの ID>#12) PR #34 のマージ`。開くとボードのその項目が開く）。項番は書き出しの `no` か `pending --plan` の `no`、この回で振った項目は `board writes` が標準エラーに出す `項番:` の行にある。返事のない項目には触れない。返事で決まったことは、principles スキルの `references/records.md` に従って置き場に残す案を出す（ボードの返事は置き場の代わりにしない）。

## 返事の扱い

ほかの手順とスキルは、ここを指す。

- 項目を書き換える直前に、その項目を読み直す。進めていない返事があれば、集める手順ではその項目を変えずに報告に出し、ほかの手順ではその返事を先に進める。
- 承認の記録は、返事の取り消し・項目の書き換え・`handled` で切れる。書き換えたあとに進めるには、ボードで選び直してもらう。
