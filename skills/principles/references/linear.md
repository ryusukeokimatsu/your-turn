# Linear の細則

Linear の Issue を読む・書く・切る作業の前に読む。

- 作るものが決まっている作業は、PR のマージで Done になってよい単位で Issue を切る。PR 1 本で終わる作業をサブ Issue 1 件にし、apply・デプロイ後の確認など、マージのあとに残る作業は親 Issue のチェックボックスに書く。マージのあとに残る作業がなければ、親は作らず 1 件でよい。
- `blockedBy` に指定するのは、終わるまで着手できない Issue だけにする。着手はできるが、マージの前に終わっている必要がある Issue は、本文に「マージ条件」として書く。
- 何を作るかを探している作業は、先にサブ Issue に切らない。手を付けるときに、題名を「〜を決める」「〜を確かめる」にした Issue を切る案を出す。
- In Progress は、動いている Issue に付ける。着手したときと、人に聞いたり頼んだりしたときに In Progress にし、返事や作業を待っている間もそのままにする。自分も相手も手を付けずに置くと決めたら、Todo に戻す。
- 途中で止めるときは、どこまで進んだか、次の一手、待っているものを Issue のコメントに残す。続きのセッションは、Issue を読んで始める。
- PR の本文には `Closes <その PR で終わる Issue の ID>` を書き、題名やブランチ名に入れる Issue ID もその ID だけにする（親の ID を入れると、親もマージで Done になる）。
- Issue を読むときは、サブ Issue も読む（Linear MCP の `get_issue` はサブ Issue を返さないので、`list_issues` に `parentId` を渡す）。blocks・blockedBy の関係は、`get_issue` に `includeRelations` を付けて読む。
