---
name: board
description: YOUR TURN!!!（TODO・WAITING・DONE を並べた 1 枚）に、担当 Issue、レビュー依頼と自分の PR、連絡ツールの頼まれごと、今日の予定、動いているセッションの確認待ち、メモの「次にすること」を集めて載せ、ボードの返事を読んで進め、Issue の作業を別のセッションで始める。「さあやるぞ」「今どうなってる」「ボードを更新して」「ボードを整理して」「ボードに載せて」のようにボードや窓口の操作を頼まれたとき、および窓口セッションで「更新して」「整理して」「答えた」「始めて」「窓口を引き継いで」と言われたときに起動。
license: MIT
---

# board（YOUR TURN!!!）

複数の案件を並べて進めるときに、ユーザーが見る場所を 1 つにするためのスキル。ユーザーは、ボードの「TODO」を見て、答える。このファイルは振り分けと索引だけを持つ。手順は、行う手順のファイルを、その回に 1 つだけ読む（手順のファイルが条件付きで指すファイルは、その条件に当たるときだけ読む）。

始める前に、未読なら `~/.config/your-turn/profile.md` を読み、使うツール・読む範囲・個人運用の指定に従う。`config.json` と `profile.md` のどちらかが無ければ、「今どうなってる？」のような状況確認だけの回は何も書き換えずに未設定であることと `/your-turn:setup` を案内して終え、それ以外は先に `setup` スキルで初回キッティング（または不足分の補完）を行う。

## 手順

| 言われたこと・届いたもの | 読むファイル |
|---|---|
| 「さあやるぞ」「更新して」「ボードを更新して」「整理して」「今どうなってる？」 | [playbooks/collect.md](playbooks/collect.md)、[references/items.md](references/items.md) |
| 「答えた」、またはボードの「送る」から合図（`your-turn-replied`）が届いた | [playbooks/answer.md](playbooks/answer.md) |
| 「始めて」、または `board pending --plan` の `route` が `dispatch_session` | [playbooks/dispatch.md](playbooks/dispatch.md) |
| 「窓口を引き継いで」、または `sessionHealth.rotateRecommended: true` | [playbooks/switch.md](playbooks/switch.md) |
| 作業のセッションが自分の仕事の項目を書き換える | 下の「自分の項目を書き換える」 |

ほかのセッションで Issue を始めるよう言われたときは、ボードを集めず、そのセッションで work スキルを使う。

## 索引（要るときだけ読む）

- 項目の書き方（ID、`ask`・`detail`、`choices`・`choiceBindings`・`choiceWork`、`rank`、WAITING と DONE の決まり）: [references/items.md](references/items.md)
- 止まる所（承認が要る操作の下限）: [references/stop-rules.md](references/stop-rules.md)。`profile.md` の優先規則を重ねる
- 返事の扱い（`handled`、承認の記録、結果不明の操作）: [playbooks/answer.md](playbooks/answer.md)
- 待ちを見張る（PR の購読、時刻での起動）: [references/watch.md](references/watch.md)
- 作業のセッションの決まり: [worker.md](worker.md)
- 欄の形: [assets/board.html](assets/board.html) のスクリプトの冒頭

## ボード

- `~/.config/your-turn/config.json` の `boardUrl`（空なら `profile.md` の記載）があれば、そのボードを使う。無ければ `setup` スキルの手順で [assets/board.html](assets/board.html) を capabilities `{"db": {}, "user": {}, "room": {}}` 付きで自分だけが見られる Artifact として公開し、`boardUrl` に保存する。Artifact を使えない環境では、同じ分け方で会話に出す。
- 項目は collection `items` に、対象 1 つにつき 1 文書を置く。

## 窓口の決まり

窓口（YOUR TURN!!! を集めるセッション）は 1 日じゅう続き、返事のたびに呼ばれる。文脈は小さく保つ。

- **聞く場所を分ける。** 承認（止まる所・優先規則に当たるもの）、選択肢と根拠を並べて決めるもの、あとで答えてよいものはボードの TODO に載せて聞く（会話で出たものも、ユーザーがその場の即実行を求めたときを除いてボードに載せる）。いまの会話の続きですぐ答えが返るもの（言葉の確かめ、会話に出した文面の直し）だけを会話で聞く。承認の根拠はボードに保存された返事だけで、会話の発言では通らない。Artifact を使えないときやその場の即実行を求められたときは、操作をそのまま実行し、停止ゲートの確認でユーザーに Yes を選んでもらう。
- **生の出力を窓口に入れない。** 大きくなりうる出力（`gh` の一覧、Linear・Slack の検索、`list_sessions`、`read_db` の一覧）はファイルに書き出すか、サブエージェントに読ませ、窓口は要約と判断に要る項目だけを読む。
- **ボードの定型処理は `scripts/yt.py board` に任せる。** 返事と待ち先は `pending --plan`、書き込みは `writes --out`。
- **定型のサブエージェントには安いモデル**（`sonnet` か `haiku`）を指定する。判断を伴う裏取りには指定しない。
- **窓口で仕組みを変えない。** 仕組み（規則、`profile.md`、スキル、フック、ボードのページ）を直す案は、メモの「次にすること」（`profile.md` に置き場の指定があるとき）かボードの TODO に 1 行で出し、別のセッションで直す（足すより先に、外せる仕組みを探す）。

## 設計思想（変更禁止）

- **集める手順が書くのは、ユーザーだけが見られるボードの項目と、ずれの直しだけである。** ずれの直しは、「止まる所」で承認を待たずに行う操作に限る。コメント投稿、Slack への投稿、ユーザーが決める操作は行わない。
- 状態は元の置き場（GitHub、Linear、Slack、カレンダー）に置いたままにする。ボードには、元の置き場から読んだいまの状態と、ユーザーの返事を載せる。元の置き場から読めることは、ボードより元の置き場に従う。
- 収集した事実と、分類を出す。TODO の項目には、事実から言えるおすすめも出す。優先順位と、流す量の最終判断は人間。
- 取得に失敗したソースがあっても止まらず、「取得できなかったもの」として明示して続行する。

## 自分の項目を書き換える

- 仕事の状態が変わったセッションは、その仕事の項目 1 件を書き換える。ユーザーの判断や操作が要るようになったときは TODO に、ほかの人や bot を待つようになったときは WAITING に置く（書き方は [references/items.md](references/items.md)）。
- ボードを書く道具（Artifact）を持たないセッションは、自分を作ったセッションに知らせ、そのセッションが書き換える。
