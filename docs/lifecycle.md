# YOUR TURN!!! 1 件のライフサイクル

PR のマージ判断 `acme/payments#42` が、収集から発生源への反映・判断履歴への記録まで進む 4 段階です。

## 4 段階の流れ

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../images/lifecycle-ja-dark.svg">
    <img src="../images/lifecycle-ja-light.svg" width="100%" alt="判断アイテム 1 件のライフサイクル">
  </picture>
</p>

## 段階ごとに起きること

| 段階 | 起きること |
|---|---|
| **1. 届き、証跡が残る** | 窓口が発生源を読み、何を確認したかの記録と一緒に、項目を TODO に書きます。項目には、対象の版・おすすめ・止めた理由が付きます |
| **2. その場で確認し選ぶ** | 書き込みのときに `board-guard` が原典リンクと根拠の欄を検査します。人がボードで選択肢を選んで `Save reply` を押すと、返事が項目に保存されます |
| **3. ロックと返事で実行** | 「Send to Claude」か「答えた」で、窓口が項目を PROCESSING にして返事を読みます。返事した時点の対象と版に対して操作するか、作業セッションを立てます（実行の境界は [threat-model.md](threat-model.md)） |
| **4. 発生源と履歴に残る** | 操作が済むと項目は DONE に移り、翌日以降にアーカイブされます。返事は判断履歴に残り、人が直した返事は振り返りで読む一覧に出ます |

項目の欄の名前と書き方は [items.md](../skills/board/references/items.md) にあります。
