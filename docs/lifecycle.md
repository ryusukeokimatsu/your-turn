# YOUR TURN!!! 詳細ガイド：1 件のライフサイクル

[English](lifecycle.en.md)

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
| **1. 収集と証跡記録** | `board.py receipt` が `items/_receipt` に確認時刻・件数・未確認状態を記録し、`board.py writes` が `items/pr-acme-payments-42` に `column: "you"` と承認対象版 `state` を作成する |
| **2. 根拠と回答保存** | `detail` に `おすすめ: マージする`・`読んだもの: https://github.com/acme/payments/pull/42`・`証明の階段: 4`・`リスク: 低` を格納し、`board-guard.sh` が必須欄を検査する。利用者が `board.html` で `Save reply` を押すと `reply`・`repliedAt`・`replies[]` が保存される |
| **3. トークン検証と実行** | 「答えた」で `approval.py grant --from-board` が未処理 `repliedAt`・対象一致・現在 PR head との SHA 一致を検証して `~/.local/state/your-turn/approvals/` に head SHA 束縛つきの一回限りトークンを発行し、`stop-gate.sh` と `stop-gate-check.py` が `--match-head-commit <sha>` の指定と現在 PR head SHA の一致を検証して 1 回だけ通過させる |
| **4. 発生源反映と較正集計** | GitHub にマージコミットが残り、ボード項目は `handledAt = repliedAt`・`column: "done"` に更新される。7 日経過後、`reversals.py` が revert の有無を照合し、`calibration.py digest` が `calibration-digest.json` を更新する |
