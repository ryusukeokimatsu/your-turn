# YOUR TURN!!! 1 件のライフサイクル

PR のマージ判断 `acme/payments#42` が、収集から発生源への反映・判断履歴の集計まで進む 4 段階です。

## 4 段階の流れ

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../images/lifecycle-ja-dark.svg">
    <img src="../images/lifecycle-ja-light.svg" width="100%" alt="判断アイテム 1 件のライフサイクル">
  </picture>
</p>

## 段階別のデータ

`yt.py board receipt`・`writes`・`mark-sent`・`archive` は更新用パッチを出力し、それを Artifact `write_db`（`batch`）に渡すことでボード DB が更新されます。

| 段階 | 残るデータと動き |
|---|---|
| **1. 収集と証跡記録** | `yt.py board receipt` で `items/_receipt` に発生源ごとの確認状態を保存し、`yt.py board writes` で `items/pr-acme-payments-42` に `column: "you"`・`domain: "pr_merge"`・`stopReason: "irreversible"`・対象版 `state`・`recommendedChoice`・`askVersion` を保存する |
| **2. 根拠検査と回答保存** | `write_db` 時に `yt.py hook board-guard` が原典リンクと根拠の必須欄を検査する。利用者が `board.html` で `Save reply` を押すと `reply`・`replyNote`・`repliedAt`・`replyId`・`replies[]` が保存される（`Undo reply` 時は `undoneReplies[]` に記録） |
| **3. ロックと実行** | 「Send to Claude」の合図または「答えた」を受けた窓口が、最初に `yt.py board mark-sent` で `sentAt`・`sentRepliedAt` を保存して `PROCESSING` にロックし（ページは合図を送るだけで状態を変えない）、`yt.py board pending --plan` が未処理返事を `decisions-YYYY-MM.jsonl` に同期して進行計画を出す。計画に従い、選ばれた対象・版（`state`）の操作または作業セッション起動を進める（実行境界は [threat-model.md](threat-model.md)） |
| **4. 完了と振り返り集計** | 対象操作の完了後に `handledAt = repliedAt`・`column: "done"` へ更新する（翌日以降の収集・整理回で `yt.py board archive` により `archive` コレクションへ退避される）。`decisions-YYYY-MM.jsonl` の記録は経過日数を待たずに `retro insights` の集計対象になり、`retro reversals` だけが撤回判定ウィンドウ（既定 7 日）経過後の採用を撤回率の分母に入れる |
