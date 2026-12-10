# 外部連携パートナー一覧

最終更新: 2026-11-25

| パートナー名 | 連携イベント | 認証方式 | 深夜メンテ頻度 | 備考 |
|---|---|---|---|---|
| FastShip | `shipment.dispatched` | HMAC-SHA256 | 月 1 回（30 分） | べき等キー対応済み（24 時間保持） |
| CloudWMS | `order.confirmed`, `shipment.dispatched` | HMAC-SHA256 | 月 2 回（45 分） | べき等キー対応済み（7 日間保持） |
| PayLink | `order.confirmed` | HMAC-SHA256 | なし | べき等キー対応済み（48 時間保持） |
| LegacyERP | `order.confirmed` | HMAC-SHA256 | 週 1 回（20 分） | 個別仕様あり（`legacy-erp.md` 参照） |
