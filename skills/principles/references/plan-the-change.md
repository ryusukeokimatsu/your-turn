---
name: plan-the-change
description: "いまある設計や仕組みを変えるとき"
---

# 変え方を示す

- **いまあるものを変えるとき。** 変更対象、非変更対象、移行方法、互換性、ロールバックを必要に応じて示す。
- **呼び出し側を移せるとき。** リポジトリ外の外部利用者がいなければ、互換レイヤーや旧ラッパーを残さず、呼び出し側の移行と旧 API の削除を同じ変更で行う。移行期間の都合で一時的な互換層を残すときは、理由と消す日をコードまたは Issue・WAITING に明記する。
- **変更の途中の状態。** 1 本の PR の内側では移行途中の中間的な破損を経由してよいが、PR の境界（レビュー・マージ時点）では単独でビルド・テストが通り検証可能な状態に戻す。

出典: 呼び出し側の一括移行と PR 境界の規律は pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は pstack-LICENSE.txt）の `skills/principle-migrate-callers-then-delete-legacy-apis/SKILL.md` と `skills/principle-outcome-oriented-execution/SKILL.md` を参考にした。
