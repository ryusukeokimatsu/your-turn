# 項目の書き方

ボードの項目を作る・書き換えるときに読む。欄の一覧と形は [../assets/board.html](../assets/board.html) のスクリプトの冒頭のコメントにある。形の誤り（ユーザーが書く欄、`recommendedChoice` と `choices` のずれ、`waitFor` の対象、投稿文の欠け、`handledAt` など）は `yt.py board writes` と `yt.py hook board-guard` が止め、直し方を 1 行で返すので、ここには判断の決まりだけを書く。

## 中身

- ID は対象ごとに決める。PR は `pr-<owner>-<リポジトリ名>-<番号>`、Issue は `issue-<Issue の ID>`（GitHub Issues は `issue-<owner>-<リポジトリ名>-<番号>`）、Slack は `slack-<チャンネルの ID>-<問いかけの発言の ts の . を - に替えたもの>`、メモは `note-<文書の名前>-<項目の短い名前>`、元の置き場を持たず会話から直接載せた項目は `chat-<短い名前>` とする。
- `title` には対象の名前を書く。見てほしい成果物（説明ページ、設計の文書など）があれば、`title` で成果物を特定できるようにし、`url` は PR などの対象を指したまま、`links` に成果物の名前と URL を入れる。`https://` で開けないローカルのファイルは、パスを `detail` に書く。
- `ask` には、ユーザーが次にすることを 1 文で書く。WAITING では、いまの状態を書く。`detail` には、何を、なぜ、どうすればよいかを書き、判断材料へのリンクを `links` に入れる。**受け入れ基準は「この項目を読むだけで、元のツールを開き直さずに決められること」。** 確かめられなかった事実は推測で埋めず **`unknown`（未確認）** と書き、リスクが低くても **`リスク: 低（理由）`** と書く。`detail` は 200〜600 字（英語は 80〜250 語）を目安とし、字数のために項目や根拠・リスクを削らない。図は最大 6 箱・各ラベル 8 語（日本語 16 字）以内とし、図の事実を本文で繰り返さない。行の頭の「おすすめ:」「根拠:」「リスク:」などは、ページが色を付けて出す。
- 項目には今の状態だけを書く。済んだことと、確かめた経緯は書かない。

## 選択肢とおすすめ

- TODO の項目には、選べる答えを `choices` に入れる。`choices` にはその項目に固有の答えだけを入れ、1 つの答えで決める方針は 1 つにする。「やらない」「済んだ」はページがどの項目にも足す選択肢（Won't do、Already done）で返り、窓口が元の置き場を確かめて進める。「あとで」は返事の欄か保留で返る。
- おすすめは `choices` の 1 つとし、`recommendedChoice` と `detail` の `おすすめ: ` に書き、根拠にした事実（CI、レビューの状態、差分の行数、Issue の状態など）と、読んだ原典（ファイル:行、URL、コマンド）を添える。事実から言えない項目には、おすすめを付けず、足りない事実を書く。
- TODO の項目には、止めた理由の区分 `stopReason`（`irreversible` / `external` / `policy` / `routine`）を書く。
- 停止ゲートまたは設定保護の操作（`merge` / `force_push` / `deploy` / `external_post` / `config_edit`）を行う選択肢には `choiceBindings` を添える。単一操作は `{"マージする": {"action": "merge", "target": "owner/repo#42"}}`、1 選択肢に複数操作を束ねるときは配列（例 `[{"action": "external_post", "target": "linear-team:ENG", "count": 2}, {"action": "external_post", "target": "ENG-10", "kind": "close", "value": "Done"}]`）にする。`external_post` は `kind`（`post`［既定: PR・Issue 全体コメント／起票／Slack 等］/ `reply`［PR レビュースレッド返信］/ `approve` / `request_changes` / `close` / `label` / `reviewer` / `ready_for_review`［PR の draft 解除］）で種類を決め、`label`・`reviewer` は `value` に名前、`reply` は `value` に返信先スレッドの先頭レビューコメントの数値 ID、`ready_for_review` は `value` 不要（下書き節も不要。自 PR の draft 解除自体は標準で承認不要だが、返信やラベル付与と 1 選択肢に束ねて `yt.py exec` で順に実行したいときに指定できる）、`close` は `value` に移す状態・理由を書く（Linear は `Done` / `Canceled`、GitHub Issue は `completed` / `not planned` / `duplicate`、GitHub PR は状態指定が無いため `value` を省く。Linear のラベル新規作成 `create_issue_label` は `target` に `linear-team:<KEY>` またはワークスペース共通の `linear-workspace`、`kind` に `label`、`value` にラベル名を指定する）。Slack チャンネルへの送信を束ねるときは `ask`・`detail`・`links` のどれかにチャンネル ID（`C07...` 等）または Slack URL を書き、`target` にそのチャンネル ID を指定する。Release の操作（`gh release create` / `delete` / `edit` / `upload` / `delete-asset`）は `deploy` で、`target` に `gh-release:owner/repo:<サブコマンド>:<タグ>`（例 `gh-release:owner/repo:edit:v4.0.0`）を書く（`edit` の下書き公開・`create`・`delete` は `yt.py exec` で直接実行できる）。AWS CLI の削除・停止系（`delete-*`・`remove-*`・`terminate-*`・`deregister-*`・`disable-*`・`detach-*`・`stop-*`・`s3 rm/rb`）および変更・反映系（`cloudformation deploy/execute-change-set`・`ecs update-service`・`iam put-*-policy/attach-*` 等）は `deploy` で、`target` に `aws:<プロファイル名または12桁アカウントID>`、`kind` に `aws-delete` または `aws-deploy`、`value` に対象リソース名や ARN のカンマ区切り（例 `{"action": "deploy", "target": "aws:111122223333", "kind": "aws-delete", "value": "old-rule,old-role"}`）を書くと、その返事が処理完了（`handled`）になるまで承認範囲内の複数操作（`describe-*` 等の読み取り確認や分割実行を含む）を確認の重ねなしで通せる。夜間委任は、マージの束縛に `"when": "ci-green"` を付けた選択肢にする。なお、Linear の既存 Issue の完了・取消以外の更新（`save_issue` / `update_issue` による期日・担当・ラベル・優先度・一括変更など）は停止ゲートの照合対象外のため、他者への担当割り当てや多数の一括変更などで判断を聞く項目でも `choiceBindings` は付けず、ボードの返事を合意として進める。起票・投稿・送信・返信・コメント・マージ・クローズを名指す選択肢に `choiceBindings` も `choiceWork` も無い書き込みは `board writes` が止める（ユーザー自身の操作の報告「送った」、しない・待つ・不要「やらない」「見送る」「マージ待ち」「返信不要」、操作の前後の作業や決め「マージ後に確認する」「閉じるか決める」、「自分で…」は止めない）。
- 選ぶと作業のセッションで進める選択肢（Issue の着手、PR への push、PR の作成）には `choiceWork` を添える（`{"始める": "build"}`。値は work スキルの `build` / `decide` / `pr-fix`）。push のあとにレビューと CI の往復がある作業は、`board pending --plan` が `dispatch_session` に振り分け、作業のセッションに渡す。同じ選択肢を `choiceBindings` と `choiceWork` の両方には書かない。
- 投稿（レビュー、コメント、レビュースレッド返信、起票、ラベル付与、Slack の文面）の承認を聞く項目は、投稿する文面そのもの（ラベルは名前）を `detail` の `---` 区切り行（例 `--- 投稿する文面 ---` … `---`）で囲んで入れる。`approve` レビューでレビュー本文を投稿しないときや `ready_for_review`（draft 解除）は区切り節を置かず（本文なしで実行される）、起票の下書きは区切り節の 1 行目に題名だけ（「題名: 」などの見出しなし）、空行、続けて本文を書く。Issue や PR を閉じる選択肢（`kind: "close"`）で理由コメントも残すときは、`detail` の `--- 閉じる理由 ---` 節にコメント全文を入れる。GitHub は `yt.py exec`（または `gh issue/pr close --comment`）を使えば `close` 単独の `choiceBindings` 1 つで理由コメント投稿とクローズが 1 回で通る（別コマンドで先にコメントするときや、Linear でメンション付きコメントを添えるときだけ、`[{"action": "external_post", "target": "<対象>"}, {"action": "external_post", "target": "<対象>", "kind": "close", "value": "<理由>"}]` の配列で両方束ねる。Linear のメンションなし理由コメントは `close` 単独束縛でそのまま通る）。複数件の投稿・返信・起票を 1 選択肢に束ねるときは、`--- 返信 1 ---` … `---` のように見出し付きの `---` 区切り行で操作数と同数の文面を順に囲む（節数と投稿・返信操作数が合わない書き込みは `board writes` が止める）。
- 本題と別に決めてほしいことや「あわせて」の案は、答えが決まらないまま残らないようにする。本題の答えのあとに続けることなら WAITING に移すときの `waitFor` に次の一手として書き、判断が要ることなら別の項目にする。

## 順番

- TODO の項目には、上から並べる順番の `rank` と、どの事実で上にしたかを 1 行で書いた `rankReason` を付ける。付け方は [../playbooks/collect/rank.md](../playbooks/collect/rank.md) にある。

## 列を移すとき

- 列か `ask` を変えるときは、`title`、`ask`、`detail`、`choices`、`links` を今の状態に合わせ、引き続き使う欄は変更に含める（書かなかった聞き方の欄と `rank`・`rankReason` は `board writes` が空にする。TODO に置くなら `rank`・`rankReason` も書き直す）。
- WAITING に移すのは、ユーザーがする手順が残っていないときだけにする。ユーザーがすると言った操作（投稿など）は、済んだと返事が来るまで TODO に置く。
- WAITING の `waitFor` には、待つ対象（PR・Issue・文書の URL か ID、作業のセッションの ID、読み直す置き場の無い待ちは日付）と、何が起きたら動かすかを書く。人のレビューを待つときは、PR に依頼先が入っていることを確かめてから置く（入っていなければ、だれに頼むかを TODO で聞く）。bot が自動で始めるレビューは、依頼先を確かめない。
- DONE に移す前（PR のマージ後を含む）に、紐づく Issue と PR の本文・チェックボックス・サブ Issue を読み直す。済んだことに当たるチェックボックスには根拠を添えて付ける。未完了のチェックボックスや残作業が残るときは DONE にせず、開いている Issue で続けるなら着手中のまま次の TODO か WAITING にし、完了済みの Issue を戻すか残作業を別 Issue に切り出すかは TODO で聞く（テンプレートの選択外項目など意図して残すときだけ `doneReason` に理由を書く）。メモの項目（`note-`）は、元のメモの「次にすること」のチェックを付けて理由を添える（principles の `references/records.md`）。
- 起票したことで項目を DONE に移すときは、同じ書き込みで起票した Issue の項目を作る。始められる Issue（[../playbooks/dispatch.md](../playbooks/dispatch.md) の「準備のできた Issue」）は、作業のセッションで始めるかを聞く TODO（選択肢に `choiceWork`）にする。`blockedBy` が残る Issue は WAITING に置き、`waitFor` に `blockedBy` の Issue を書く。親とサブに分けて起票したときは、親の項目 1 件にまとめてよい。

## 作った人

- 集める手順で作った項目には `source` に `board` を入れ、ほかの手順やセッションが作った項目（`chat-*` を含む）には入れない（次の集める回で対象不在として自動で DONE にされないため）。
- 作業のセッションが自分の仕事について聞く項目には、`session` にそのセッションの ID を、`state` に聞いたときの対象の版を入れる。その返事は作業のセッションが自分で読んで進める（[../worker.md](../worker.md)）。

出典: 受け入れ基準・`unknown` の明記・字数と図の制約は pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は `skills/principles/references/pstack-LICENSE.txt`）の `skills/ketchup/SKILL.md` を参考に構成した。
