# 項目の書き方

ボードの項目を作る・書き換えるときに読む。欄の一覧と形は [../assets/board.html](../assets/board.html) のスクリプト冒頭のコメントにある。形の誤り（返事欄の混入、`recommendedChoice` と `choices` の不一致、`waitFor` の対象欠落、`handledAt` など）は `yt.py board writes` と `yt.py hook board-guard` が止めて直し方を 1 行で返すため、ここには判断の決まりだけを書く。

## 中身

- ID は対象ごとに決める。PR は `pr-<owner>-<リポジトリ名>-<番号>`、Issue は `issue-<Issue の ID>`（リポジトリ付属の Issue は `issue-<owner>-<リポジトリ名>-<番号>`）、連絡ツールは `<ツール名>-<チャンネル/ルーム ID>-<問いかけの発言 ID>`（詳細は [../playbooks/collect/chat.md](../playbooks/collect/chat.md)）、メモは `note-<文書の名前>-<項目の短い名前>`、会話から直接載せた項目は `chat-<短い名前>` とする。
- `title` には対象の名前を書く。見てほしい成果物（説明ページ、設計文書など）があれば `title` で特定できるようにし、`url` は PR 等の対象を指したまま `links` に成果物の名前と URL を入れる。`https://` で開けないローカルファイルはパスを `detail` に書く。
- `ask` にはユーザーが次にすることを短い 1 文で書く（WAITING では今の状態を書く）。`detail` には何を・なぜ・どうすればよいかを簡潔に書き、判断材料へのリンクを `links` に入れる。**受け入れ基準は「この項目を読むだけで、元のツールを開き直さずに決められること」。** 未確認の事実は推測で埋めず **`unknown`（未確認）** と書き、リスクが低くても **`リスク: 低（理由）`** と書く。図を添えるときは図の事実を本文で繰り返さない。流れ・分岐・前後関係・構成のように図にすると判断が速くなる内容は、`detail` に ```` ```mermaid ```` の囲みで図を積極的に載せる（ページが図に描き、描けないときはコードのまま出す）。文章の箇条書きで足りるものまで図にしない。行頭の「おすすめ:」「根拠:」「リスク:」などはページが色を付けて出す。表は見出しの行の直後に、同じ列の数の区切り行（`|---|---|`）を置いて半角の `|` と `-` で書く。
- 項目には今の状態だけを書く。済んだことと、確かめた経緯は書かない。

## 選択肢とおすすめ

- TODO の項目には選べる答えを `choices` に入れる。その項目に固有の答えだけを入れ、1 つの選択肢で決める方針は 1 つにする。「やらない」「済んだ」はページが全項目に足す選択肢（Won't do / Already done）で返り、窓口が元の置き場を確かめて進める。「あとで」は補足または保留で返る。
- おすすめは `choices` の 1 つとし、`recommendedChoice` に書く。事実から言えない項目にはおすすめを付けず、足りない事実を書く。
- TODO の項目には、止めた理由 `stopReason`（`irreversible` / `external` / `policy` / `scope` / `routine`）を添える。
- 選ぶと作業のセッションで進める選択肢（Issue 着手、PR への push、PR 作成）には `choiceWork` を添える（例: `{"始める": "build"}`。値は `build` / `decide` / `pr-fix`）。
- 投稿（レビュー、コメント、スレッド返信、起票、連絡ツールへの文面）や理由付きクローズの承認を聞く項目は、送る文面そのもの（参照の URL を落とさない）を `detail` の `---` 区切り行（例: `--- 投稿する文面 ---` … `---`、クローズ理由は `--- 閉じる理由 ---` … `---`）で囲んで全文入れる。
- 優先規則に `- 定型の投稿操作:` があるとき、反映を済ませた項目（`domain: release_deploy`）は、定型の投稿操作を済ませたら `detail` に `定型操作: 済み` の行を書いてから DONE にする。この行の無い DONE の項目は、`board pending --plan` の `waiting` が「反映済みで定型の投稿操作が未実施の DONE 項目」として出す（ユーザーが DONE にした項目は出さない）。
- 本題と別に決めることや「あわせて」の案を混ぜない。本題のあとに続ける作業なら WAITING の `waitFor` に次の一手として書き、別対象・別セッションの独立した判断なら別の項目にする。ただし、1 個別対象 URL・1 稼働 `session` につきアクティブ項目は 1 件とし、その既存項目がすでに `TODO` で未回答のまま同じ対象 URL または同じ稼働 `session` で別の判断が生じたときは、前の問いを上書きで消さず既存項目に Q1/Q2 として統合する。`ask` は両方をまとめた短い 1 文にし、Q1/Q2 の中身は `detail` に、答えは `choices` に書く。

## 順番

- TODO の項目には並べる順番の `rank` を付ける（[../playbooks/collect/rank.md](../playbooks/collect/rank.md)）。

## 列を移すとき

- 列か `ask` を変えるときは、`title`・`ask`・`detail`・`choices`・`links` を今の状態に合わせ、引き続き使う欄は変更に含める（TODO に置くなら `rank` も書き直す）。
- WAITING に移すのは、ユーザーがする手順が残っていないときだけにする。ユーザー自身が行う操作（スレッドの resolve など）が残る項目は、その操作を `userAction` と `ask` に書いて TODO に置き、済んだら `userAction` を空文字にしてから移す。
- WAITING の `waitFor` には、待つ対象（PR・Issue・文書の URL か ID、作業セッションのリモート ID `session_...`、置き場の無い待ちは日付 `YYYY-MM-DD`）と何が起きたら動かすかを書く。人のレビューを待つときは PR に依頼先が入っていることを確かめてから置く（無ければ誰に頼むかを TODO で聞く）。
- DONE に移す前（PR マージ後を含む）に、紐づく Issue と PR に残作業が無いことを確かめる。残作業があれば DONE にせず次の TODO か WAITING にし、完了済み Issue を戻すか別 Issue に切るかは TODO で聞く。メモの項目（`note-`）は元のメモの「次にすること」にチェックと理由を添える。
- 起票によって項目を DONE に移すときは、同じ書き込みで起票した Issue の項目を作る。すぐ始められる Issue（[../playbooks/dispatch.md](../playbooks/dispatch.md)）は `choiceWork` 付きの TODO にし、`blockedBy` が残る Issue は `waitFor` にブロッカーを書いて WAITING に置く。

## 作った人

- 集める手順で作った項目には `source: "board"` を入れ、ほかの手順やセッションが作った項目（`chat-*` を含む）には入れない。
- 作業のセッションが自分の仕事について聞く項目には、`session` にそのリモートセッション ID（`session_...` 等。ローカル UUID は不可）を、`state` に聞いた時点の対象の版を入れる（[../worker.md](../worker.md)）。PR の項目で `state` の head が 40 桁の SHA でない（ブランチ名など）ときは、`board writes` が PR の URL から今の版（`<head の SHA>:<base>:<draft|ready>`）に置き換え、取れなければ直し方を添えて止まる。

出典: 受け入れ基準と `unknown` の明記は pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は `skills/board/references/pstack-LICENSE.txt`）の `skills/ketchup/SKILL.md` を参考に構成した。
