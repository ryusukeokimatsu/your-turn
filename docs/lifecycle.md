# YOUR TURN!!! 詳細ガイド：1 件のライフサイクル

PR のマージ判断 `acme/payments#42` が、収集から発生源への反映・較正の集計まで進む 4 段階と、各段階で生成・更新されるデータです。

## 4 段階の流れ

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../images/lifecycle-ja-dark.svg">
    <img src="../images/lifecycle-ja-light.svg" width="100%" alt="判断アイテム 1 件のライフサイクル">
  </picture>
</p>

## 段階別の入出力データ

| 段階 | 入出力と残るデータ |
|---|---|
| **1. 収集と証跡記録** | `yt.py board receipt` が `items/_receipt` に確認時刻・件数・未確認状態を記録し、`yt.py board writes` が `items/pr-acme-payments-42` に `column: "you"` と承認対象版 `state` を作成する |
| **2. 根拠と回答保存** | `detail` に `おすすめ: マージする`・`読んだもの: https://github.com/acme/payments/pull/42`・`証明の階段: 4`・`リスク: 低` を格納し、`yt.py hook board-guard` が必須欄を検査する。利用者が `board.html` で `Save reply` を押すと `reply`・`repliedAt`・`replies[]` が保存される |
| **3. 承認の記録と実行** | 「答えた」で `yt.py approval grant --from-board` が未処理の返事（`repliedAt`）と選んだ選択肢の `choiceBindings` から、項目・返事・版・対象・文面・head SHA に結び付いた操作ごとの記録を `~/.local/state/your-turn/approvals/` に作り、`yt.py hook stop-gate` が `PreToolUse` で記録と照合して実行中にし、`PostToolUse` / `PostToolUseFailure` で実行済み・未実行・結果不明のどれかにする（マージは `--match-head-commit <sha>` 必須） |
| **4. 発生源反映と較正集計** | GitHub にマージコミットが残り、ボード項目は `handledAt = repliedAt`・`column: "done"` に更新される。7 日経過後、`yt.py retro reversals` が revert の有無を照合する |
