# YOUR TURN!!! 1 件のライフサイクル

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
| **1. 収集と証跡記録** | `yt.py board receipt` が `items/_receipt` に確認時刻・件数・未確認状態を記録し、`yt.py board writes` が `items/pr-acme-payments-42` に `column: "you"`・`domain: "pr_merge"`・`stopReason: "irreversible"` と対象版 `state` を作成する |
| **2. 根拠と回答保存** | `detail` に `おすすめ: マージする`・`読んだもの: https://github.com/acme/payments/pull/42`・`リスク: 低` を格納し、`yt.py hook board-guard` が必須欄を検査する。利用者が `board.html` で `Save reply` を押すと `reply`・`repliedAt`・`replies[]` が保存される |
| **3. ロックと返事に基づく実行** | 「Send to Claude」または「答えた」（`yt.py board mark-sent`）で項目を `PROCESSING` にロックし、`yt.py board pending --plan` が保存された返事を読み出して `decisions-YYYY-MM.jsonl` に追記したうえで、選んだ対象・版（`state`）の操作または作業セッション起動を進める（境界は [threat-model.md](threat-model.md)） |
| **4. 発生源反映とガードレール循環** | GitHub にマージコミットが残り、ボード項目は `handledAt = repliedAt`・`column: "done"` に更新される。7 日経過後、`yt.py retro reversals` と `yt.py retro insights` が採用率・撤回率・委譲やガードレール見直し候補を集計する |
