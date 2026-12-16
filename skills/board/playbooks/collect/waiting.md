# 待ち先の照合で挙がった項目を動かす

`python3 -B <プラグインのルート>/scripts/yt.py board pending --board <書き出したフォルダ> --plan` の `waiting` が空でないときに、窓口が読む（集める手順 [../collect.md](../collect.md) の「ボードの更新」と、返事を進める手順 [../answer.md](../answer.md) の手順 2 から）。挙がった項目を、区分ごとに次のとおり動かす（状況確認だけの回では動かさず、報告に出す）。「取得できなかったもの」の区分は列を動かさず、報告の「取得できなかったもの」に書く（ただし「判定できない」の行は下の「人の動きがあったユーザーの DONE の PR」に従う）。すべての WAITING の項目に当てる決まり（3 営業日など）は [../collect.md](../collect.md) の「ボードの更新」にある。連絡ツールのリンクは、読む範囲（[chat.md](chat.md)）の外なら開かずに今の状態を保つ。

- `waiting` の「人の動きがあった待ちの項目」「人の動きがあった ON HOLD の項目」（`yt.py check woken` と同じ判定）を読む。待つ対象（`url` と `waitFor`、どちらも無ければ `links` と `detail`）に書いた PR（および ON HOLD 項目の対象 PR・GitHub Issue）に、項目の `updatedAt`（ON HOLD は保留時刻以降）より後に人（bot でも自分でもない人）のレビューかコメントが付いた項目が挙がる。`waitFor` や `hold` にかかわらず、挙がった項目は `hold: false` にして TODO に移し、だれが何をしたか（approve、コメント）を `ask` に書く。
- `waiting` の「人の動きがあったユーザーの DONE の PR」（`yt.py check woken` と同じ判定）を読む。ユーザーが DONE にした項目（`doneBy` が `user`）の PR（`url`）に、DONE にした返事の時刻より後に人（bot でも自分でもない人）の push（force push を含む）か、自分かチームへのレビュー依頼があった項目が挙がる（チームの顔ぶれは確かめない。閉じた PR は挙がらない）。push は、項目の `state` の版（残っていなければ最後の force push の版）より後に積まれた commit、人が committer で DONE より後に作られた commit、force push の実行者で数える。挙がった項目は、[../collect.md](../collect.md) の「分類」で分けた列に戻し、だれが何をしたか（push、レビュー依頼）を `ask` に書く。Renovate などの bot の push だけで head が変わった PR と、「やらない」で DONE にした PR は挙がらない（「やらない」の PR は閉じるまで戻さない）。項目の版が履歴に無く、人の commit（author か committer が人）が履歴にある PR と、commit が 250 件（API が返す上限）以上ある PR は、人の push がいつ積まれたかを見分けられないので、「取得できなかったもの」に「判定できない」として挙がる。その項目は TODO に戻し、DONE のあとに人の push があったかを判定できないことと、行の［］の中（履歴にある人、または commit の件数）を `ask` に書いて、PR を見て続けるか DONE に戻すかを聞く。
- 同じ `waiting` のほかの区分（`yt.py check done` と同じ判定）を読む。次の待ちの項目が挙がる
    - 待つ対象（`url` と `waitFor`）の PR がマージされたか、マージされずに閉じた（`links` と `detail` に参考に入れた PR は見ない）。マージされた項目は紐づく Issue の残作業を確かめて（[../../references/items.md](../../references/items.md)）残作業が無ければ DONE に移し、閉じた項目はほかの PR で続けるかを確かめてから DONE か TODO に移す
    - `waitFor` の日付を過ぎた（会議を待つ項目）。その会議の記録を読み、片付いていれば DONE に、残っていれば次の置き場（Issue、次の会議の日付）を `waitFor` に書き直すか、TODO に出して聞く
    - `waitFor` の日付を過ぎた（効きを数える日を待つ項目）。`waitFor` の日付を変更に含めて残したまま TODO に出し、`/your-turn:retro` で数えることを書く（retro は、ユーザーが呼んだときだけ起動する。retro は `waitFor` の日付で数える対象を選ぶ）
    - 人のレビューを待つのに、PR にレビューの依頼先が無い。TODO に出して、だれに頼むかを聞く。bot が自動で始めるレビュー（CodeRabbit など）を待つ項目は挙がらない
    - CI 通過待ちの PR で全チェックが通過した。次の手順（マージ確認の TODO 化など）へ進める
    - `waitFor` に書いた別のボード項目 ID が DONE またはアーカイブ済みになっている。依存が解消していれば TODO か DONE に移す
    - セッション状態の確認が必要な待ち（`session_...` 等）。`list_sessions` / `get_session` で確かめ、稼働中（`working`）なら WAITING のまま保ち、完了・アーカイブ済み・エラー停止なら結果を確認して TODO か DONE に移す
    - 見直しが必要な ON HOLD の項目（対象 PR・GitHub Issue のクローズ、既定 14 日以上の長期保留、紐づくセッション）。対象が閉じて残作業が無ければ DONE に移し、長期保留は `hold: false` で TODO に戻して再開か見送りかを聞き、紐づくセッションは稼働状態を確認する（ON HOLD 継続中のセッションは勝手にアーカイブしない）
- `waiting` の「PR 本文に未チェックの確認項目が残る DONE 項目」（`doneBy` が `user` でないもの）。PR を読み、済んだ項目には根拠を添えてチェックを付ける。残作業があれば TODO か WAITING（`waitFor` に残った確認と前提）に戻し、テンプレートの選択外など意図して残すものだけ `doneReason` に理由を書いて DONE のままにする（[../../references/items.md](../../references/items.md) の「列を移すとき」）
