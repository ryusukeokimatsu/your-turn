---
name: separate-before-serializing-shared-state
description: "同時に動く者が、同じファイル、ブランチ、キー、状態に書くかもしれないとき。まず共有をなくす。1 つの書き手が本当の不変条件のときだけ、構造で順番に書かせる。"
---

# 共有する前に分ける（pstack の Separate Before Serializing Shared State）

同時に動く者が同じ対象に書くかもしれないときは、まず、1 つの共有の対象が要るのか、それぞれ独立した事実を出しているのかを問う。既定は、者ごとに自分のファイル、キー、ブランチ、状態の置き場を持たせ、読む所でだけまとめる。2 つの者が 1 つの `state.json` にそれぞれの欄を書くのも、共有の書き換えである。

1 つの共有の書き先が本当の不変条件のときだけ、構造で順番に書かせる（ロックファイル、書き手を 1 つにする、段階を順に並べる、比べて入れ替える）。指示は同時実行の制御にならない。「ロックが要る」は、まず疑うべき兆しである。

出典: pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は pstack-LICENSE.txt）の `skills/principle-separate-before-serializing-shared-state/SKILL.md` を訳した。
