# ElastiCache Redis 台帳

最終更新: 2026-11-28

## クラスタ一覧

### 1. `catalog-cache-prod`
- ノードタイプ: `cache.r6g.large` × 2（レプリケーショングループ）
- 月額目安: $310
- 用途: 商品カタログ・検索結果・ランキングのキャッシュ（TTL 10 分〜1 時間）
- 接続元: `service-a-web`, `search-api`, `catalog-importer`
- 障害時影響: DB へフォールバック可能（レイテンシ一時悪化のみ）

### 2. `session-prod`
- ノードタイプ: `cache.t4g.medium` × 2（マルチ AZ 有効、フェイルオーバー自動）
- 月額目安: $110
- 用途: サービス A のログインセッション保持（TTL 24 時間）
- 接続元:
  - `service-a-web`（読み書き: `session:data:*`, `session:active:*`, `session:revoked:*`）
  - `billing-worker`（読み取り専用: `session:active:*` を 5 分間隔でスキャンし、テナント別の同時接続ピーク数を集計）
- 障害時影響: 全ユーザーの一時再ログイン、および課金ピーク集計の欠損

### 3. `rate-limit-staging`
- ノードタイプ: `cache.t4g.micro` × 1
- 月額目安: $14
- 用途: ステージング環境の API レートリミット検証
- 接続元: `api-gateway-stg`

## メンテナンス履歴
- 2026-08-10: `catalog-cache-prod` エンジン 7.0 → 7.1 アップグレード完了（無停止）
- 2026-10-03: `session-prod` パラメータグループ調整（`maxmemory-policy: volatile-lru`）
- 2026-11-18: `session-prod` メンテナンスウィンドウで自動フェイルオーバー発生（復旧 42 秒、ユーザー影響軽微）
