---
name: apply-methods-by-need
description: "DDD、Clean Architecture、12 Factor などの方法論を使うか迷うとき"
---

# 設計手法は要るときに使う

- **方法論（DDD、Clean Architecture など）を使うか迷うとき。** 名称から一律適用せず、問題の複雑さと境界の実在性に応じて使う。適用しない場合も重要な契約、不変条件、依存関係を曖昧にしない。

## DDD

業務ルール、用語、状態遷移、変更頻度が複雑な領域で使う。ユビキタス言語と境界づけられたコンテキストを先に扱い、必要な場合だけEntity、Value Object、Aggregate、Domain Service、Domain Eventを導入する。Aggregateには整合性境界と不変条件の責任を持たせる。単純なCRUDや接着処理へ形式的に適用しない。

## Clean Architecture

方針を詳細から守る必要がある場合に、依存をドメインとユースケース側へ向ける。外部サービス、DB、UI、フレームワークなど実在する境界にPortとAdapterを置く。ユースケースは目的と処理の流れを担い、外部詳細を直接所有しない。変動理由のない層やInterfaceは増やさない。

## 12 Factor

独立してデプロイするサービスでは次を評価する。

- コードベースとデプロイの対応
- 依存関係の明示
- デプロイごとに変わる設定と秘密情報のコードからの分離
- Backing Serviceの交換可能性
- Build、Release、Runの分離
- StatelessなProcess
- Port Binding
- 水平並行性
- 高速起動とGraceful Shutdown
- 開発・検証・本番の差の縮小
- LogをEvent Streamとして扱うこと
- 管理処理を同じReleaseから実行すること

既存基盤と運用契約を優先し、逸脱が必要なら理由と影響を記録する。
