# 2026-11-12 インフラ費用レビュー議事録（ElastiCache / RDS）

参加者: インフラ担当、サービス A リード、財務担当

## 1. 10 月分の AWS コスト内訳（主要項目）
- RDS Aurora (prod): $1,840
- ECS Fargate (全サービス計): $1,120
- ElastiCache 合計: $420（内訳: `catalog-cache-prod` $310、`session-prod` $110）
- NAT Gateway / データ転送: $290
- CloudWatch Logs / Metrics: $185

## 2. 議論メモ
- `catalog-cache-prod` はメモリ使用率が平均 38% に留まっているため、`r6g.large` から `t4g.large` へのリサイズを検討する（月 $120 削減見込み）。
- `session-prod`（$110）はマルチ AZ 構成で安定しているが、11 月に自動フェイルオーバーが起きた際にアプリ側で一時的に 502 が数件出たため、コネクションプールの再接続設定を見直す予定。
- RDS についてはリードレプリカのオートスケーリング下限を 2 → 1 に下げる案を 12 月に再評価する。
