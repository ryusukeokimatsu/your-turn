# Webhook 配信ポリシー

最終更新: 2026-10-01

## 1. アーキテクチャ
注文確定（`order.confirmed`）および出荷完了（`shipment.dispatched`）イベントを SQS キュー（`webhook-outbox`）に積み、`webhook-dispatcher`（Lambda）が各パートナーの HTTPS エンドポイントへ POST する。

## 2. 現行リトライ仕様
- タイムアウト: 10 秒
- リトライ回数: 最大 3 回（1 分 → 4 分 → 10 分、計約 15 分）
- リトライ対象: HTTP 5xx、ネットワークエラー、タイムアウト
- リトライ対象外: HTTP 4xx（429 Too Many Requests のみ対象）
- 3 回失敗後は `webhook-dlq` へ退避し、Slack 運用チャンネルへ通知する。

## 3. ヘッダ仕様
- `X-Webhook-Signature`: HMAC-SHA256 署名
- `X-Idempotency-Key`: イベント UUID（再送時も同一値）
- `X-Event-Type`: `order.confirmed` | `shipment.dispatched`

## 4. 配信量（2026 年 11 月実績）
- 1 日あたり総配信数: 約 1,800 件
- 1 日あたり一時失敗（リトライ発生）: 平均 18 件（最大 42 件）
- DLQ 行き: 月間 6 件（うち 5 件はパートナーの深夜メンテナンスによる 30〜60 分の 503）
