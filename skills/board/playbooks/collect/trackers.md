# Issue の置き場を集める（GitHub Issues 以外）

集める手順（[../collect.md](../collect.md) の「収集」の 1）で、課題の置き場が Linear・Jira・Notion 等のときに、Issue の置き場を任されたサブエージェントが読む。窓口は読まない。すべて読み取り専用で行う。GitHub Issues は [github.md](github.md) で読む。

使うツールと読む範囲は `~/.your-turn/config/profile.md` に従う。生の出力は窓口に返さず、対象ごとに 1 行（ID、題名、状態、URL と、下で取るもの）または scratchpad 上の要約ファイルパスだけを返す。

- **Linear**: 最初に `ToolSearch` で読み込んだ `list_issues` の実スキーマ（`status` の文字列指定など、引数名と型）を確かめてから呼び、自分が assignee の Issue（started / unstarted 状態）を取る。ボードに載せるか着手する Issue は 1 件ずつ `get_issue` に `includeRelations` を付けて読み、`blockedBy` と `relatedTo` の Issue（ID、題名、状態）およびサブ Issue（`list_issues` に `parentId` を渡す）を取る。In Progress の Issue は、In Progress になってからの日数も取る。直近 24 時間で更新があった Issue はコメント差分も確認。In Progress と Todo の Issue は、更新の時期にかかわらず `list_comments` で最後のコメント（スレッドの返信を含めて、最も新しいもの）を読む。最後のコメントがユーザーに判断や答えを求める内容の Issue を、答えを待っている質問として拾う
- **Jira・Notion 等**: `profile.md` に指定があるとき（または `自動`・`auto` で該当 MCP が接続されているとき）は、その MCP / CLI で Linear と同様に担当分・サブ課題・ブロック関係・最後のコメントを読む
