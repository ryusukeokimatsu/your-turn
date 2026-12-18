# YOUR TURN!!! 1 件のライフサイクル

PR のマージ判断 `acme/payments#42` が、収集から発生源への反映・判断履歴の集計まで進む 4 段階と、各段階で生成・更新されるデータです。

## 4 段階の流れ

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../images/lifecycle-ja-dark.svg">
    <img src="../images/lifecycle-ja-light.svg" width="100%" alt="判断アイテム 1 件のライフサイクル">
  </picture>
</p>

## 段階別の入出力データ

段階 1・3・4 の `yt.py board receipt`・`writes`・`mark-sent` は更新用パッチを出力し、それを Artifact `write_db`（`batch`）に渡すことでボード DB が更新されます。

| 段階 | 入出力と残るデータ |
|---|---|
| **1. 収集と証跡記録** | `yt.py board receipt` の出力で `items/_receipt` に確認時刻・件数・確認状態を保存し、`yt.py board writes` の出力で `items/pr-acme-payments-42` に `column: "you"`・`domain: "pr_merge"`・`stopReason: "irreversible"`・対象版 `state`・`recommendedChoice`・`askVersion` を保存する |
| **2. 根拠と回答保存** | `detail` に `おすすめ: マージする`・`読んだもの: https://github.com/acme/payments/pull/42`・根拠を格納し、`write_db` 実行時に `yt.py hook board-guard` が必須欄を検査する。利用者が `board.html` で `Save reply` を押すと `reply`・`replyNote`・`repliedAt`・`replyId`・`replies[]` が保存される（`Undo reply` で取り消した場合は `undoneReplies[]` に記録される） |
| **3. ロックと返事に基づく実行** | 「Send to Claude」（ブラウザ書き込み）またはチャットでの「答えた」（`yt.py board mark-sent` → `write_db`）で項目に `sentAt`・`sentRepliedAt`（`PROCESSING` ロック）を保存し、`yt.py board pending --plan --board <書き出し先>` が未処理の返事を `decisions-YYYY-MM.jsonl` に同期して進行計画を出力する。計画に従い、選ばれた対象・版（`state`）の操作または作業セッション起動を進める（実行境界は [threat-model.md](threat-model.md)） |
| **4. 発生源反映と振り返り集計** | GitHub にマージコミットが作成され、`yt.py board writes` → `write_db` で項目が `handledAt = repliedAt`・`column: "done"` に更新される。`decisions-YYYY-MM.jsonl` に同期された判断は、経過日数を待たずに `yt.py retro summary` と `yt.py retro insights` の採用率・委譲マップ・要仕組み化候補・`watch` 監視の集計対象になる。一方、`yt.py retro reversals` は対象リポジトリの履歴を照合する際、撤回判定ウィンドウ（既定 7 日）を経過した検証可能な採用だけを撤回率の分母に入れ、期間未満の確定 revert は分母外の早期確定として表示する |
