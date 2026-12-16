# 待ち先の照合で挙がった項目を動かす

`python3 -B <プラグインのルート>/scripts/yt.py board pending --board <書き出したフォルダ> --plan` の `waiting` が空でないときに、窓口が読む（集める手順 [../collect.md](../collect.md) の「ボードの更新」と、返事を進める手順 [../answer.md](../answer.md) の手順 2 から）。挙がった項目を、区分ごとに次のとおり TODO か DONE に移す（状況確認だけの回では移さず、報告に出す）。「取得できなかったもの」の区分は列を動かさず、報告の「取得できなかったもの」に書く。元の置き場の最後の動きから 3 営業日たった WAITING の項目を TODO に出す決まりなど、すべての WAITING の項目に当てる決まりは [../collect.md](../collect.md) の「ボードの更新」にある。連絡ツールのリンクを開く前にも現在の `profile.md` の読む範囲を当て、範囲外にした対象は開かずに今の状態を保つ。

- `waiting` の「人の動きがあった待ちの項目」「人の動きがあった ON HOLD の項目」（`yt.py check woken` と同じ判定）を読む。待つ対象（`url` と `waitFor`、どちらも無ければ `links` と `detail`）に書いた PR（および ON HOLD 項目の対象 PR・GitHub Issue）に、項目の `updatedAt`（ON HOLD は保留時刻以降）より後に人（bot でも自分でもない人）のレビューかコメントが付いた項目が挙がる。`waitFor` や `hold` にかかわらず、挙がった項目は `hold: false` にして TODO に移し、だれが何をしたか（approve、コメント）を `ask` に書く。
- 同じ `waiting` のほかの区分（`yt.py check done` と同じ判定）を読む。次の待ちの項目が挙がる
    - 待つ対象（`url` と `waitFor`）の PR がマージされたか、マージされずに閉じた（`links` と `detail` に参考に入れた PR は見ない）。マージされた項目は紐づく Issue の残作業を確かめて（[../../references/items.md](../../references/items.md)）残作業が無ければ DONE に移し、閉じた項目はほかの PR で続けるかを確かめてから DONE か TODO に移す
    - `waitFor` の日付を過ぎた（会議を待つ項目）。その会議の記録を読み、片付いていれば DONE に、残っていれば次の置き場（Issue、次の会議の日付）を `waitFor` に書き直すか、TODO に出して聞く
    - `waitFor` の日付を過ぎた（効きを数える日を待つ項目）。`waitFor` の日付を変更に含めて残したまま TODO に出し、`/retro`（Plugin 導入では `/your-turn:retro`）で数えることを書く（retro は、ユーザーが呼んだときだけ起動する。retro は `waitFor` の日付で数える対象を選ぶ）
    - 人のレビューを待つのに、PR にレビューの依頼先が無い。TODO に出して、だれに頼むかを聞く。bot が自動で始めるレビュー（CodeRabbit など）を待つ項目は挙がらない
    - CI 通過待ちの PR で全チェックが通過した。次の手順（マージ確認の TODO 化など）へ進める
    - `waitFor` に書いた別のボード項目 ID が DONE またはアーカイブ済みになっている。依存が解消していれば TODO か DONE に移す
    - セッション状態の確認が必要な待ち（`session_...` 等）。`list_sessions` / `get_session` で確かめ、稼働中（`working`）なら WAITING のまま保ち、完了・アーカイブ済み・エラー停止なら結果を確認して TODO か DONE に移す
    - 見直しが必要な ON HOLD の項目（対象 PR・GitHub Issue のクローズ、既定 14 日以上の長期保留、紐づくセッション）。対象が閉じて残作業が無ければ DONE に移し、長期保留は `hold: false` で TODO に戻して再開か見送りかを聞き、紐づくセッションは稼働状態を確認する（ON HOLD 継続中のセッションは勝手にアーカイブしない）
