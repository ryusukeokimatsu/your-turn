# YOUR TURN!!! 詳細ガイド：出力形式

[English](output-formats.en.md)

振り返りスクリプト `reversals.py` の Markdown 出力形式、較正ダイジェスト `calibration-digest.json`、および成果提示用の `decision-outcomes.json` / `decision-outcomes.md` のスキーマです。作者環境での推奨採用率とコンテキスト消費量の実測推移は [実測記事](https://zenn.dev/ryskokmt/articles/db91969413acf9) が公開しています。

## `reversals.py` の Markdown 出力形式

`--repo` と `--prs-json` のどちらも渡されない場合、確定撤回率は `0.0%` ではなく `unknown` と出力されます。

```markdown
# 採用率・撤回率の集計（基準日: YYYY-MM-DD、判定ウィンドウ: 7 日）

- 総返事数: <N> 件（推奨あり: <M> 件）
- 推奨そのまま採用: <A> 件（採用率: <RATE>%）
- 判定ウィンドウ経過済みの採用: <A_MATURED> 件（期間未満のため分母除外: <A_IMMATURE> 件）
- 確定した撤回（revert）: <R> 件（確定撤回率: <REV_RATE>%）
- 人が確定する曖昧候補（修正コミット／後続発言）: <C> 件

## 種類別の内訳

| 種類 | 推奨あり | 採用数（採用率） | 判定対象採用数 | 確定撤回数（撤回率） |
|---|---|---|---|---|
| merge | <M_1> | <A_1> (<RATE_1>%) | <MAT_1> | <R_1> (<REV_1>%) |
| review | <M_2> | <A_2> (<RATE_2>%) | <MAT_2> | <R_2> (<REV_2>%) |
```

## `calibration-digest.json` の JSON スキーマ

生の返事本文や会話ログは含めず、`containsRawReplies` を `false` とし、期間ごとの集計値と剪定した仕組みの名前だけを保持します。

```json
{
  "schemaVersion": 1,
  "containsRawReplies": false,
  "periods": [
    {
      "period": "YYYY-MM-DD..YYYY-MM-DD",
      "recordedAt": "YYYY-MM-DDTHH:MM:SSZ",
      "windowDays": 7,
      "overall": {
        "totalReplies": 0,
        "withRecommendation": 0,
        "adopted": 0,
        "adoptionRate": null,
        "maturedAdopted": 0,
        "reversalVerified": true,
        "reversed": 0,
        "reversalRate": null
      },
      "byCategory": {},
      "byProofStep": {},
      "prunedMechanisms": [],
      "reversalCauses": {"judgment": 0, "information": 0, "circumstance": 0, "unclassified": 0}
    }
  ]
}
```

`reversalCauses` は、人が確定した撤回の原因ごとの件数です。`judgment` は推奨そのものの誤り、`information` は判断に使った情報の誤りや不足、`circumstance` はあとから前提が変わったもの、`unclassified` は原因を付けていない、自動で確定した撤回です。曖昧な撤回候補は、原因を付けたものだけを数えます。`reversals.py` に `--cause` を渡した期間にだけ記録されます。

## `outcomes.py` の成果表と `decision-outcomes.json` のスキーマ

生の返事本文や個別リポジトリ名は含めず、`containsRawReplies` を `false` として振り返りの置き場に出力します。`overall` と `byCategory` の各要素は `calibration-digest.json` と同じバケット構造を持ちます。撤回は前提や状況の変化を含むため「撤回」のまま表記し、「扱った文脈の数」と「まとめ答えの規模」を代理指標として出力し、「難しい判断の件数」が種類分類に基づく機械的合算である旨を表の注記に明記します。

```markdown
# 判断の仕事の成果表

| 期間 | 判断件数 | 推奨採用数（採用率） | 撤回件数（撤回率） | 難しい判断の件数（方針・好み / 不可逆・対外） | 扱った文脈の数（代理指標） | まとめ答えの規模（代理指標） |
|---|---|---|---|---|---|---|
| YYYY-MM-DD..YYYY-MM-DD | <N> | <A> / <M> (<RATE>%) | <R> / <MAT> (<REV_RATE>%) | <D>（<POL> / <IRR>） | 発生源 <S> / プロジェクト <P> / リポジトリ <REPO> | <AVG> 件/回（収集 <C> 回） |
```

```json
{
  "schemaVersion": 1,
  "containsRawReplies": false,
  "periods": [
    {
      "period": "YYYY-MM-DD..YYYY-MM-DD",
      "recordedAt": "YYYY-MM-DDTHH:MM:SSZ",
      "windowDays": 7,
      "overall": {},
      "byCategory": {},
      "difficultDecisions": {
        "total": 0,
        "policyPreference": 0,
        "irreversibleExternal": 0,
        "policyPreferenceCategories": ["issue", "note"],
        "irreversibleExternalCategories": ["merge", "review", "post"],
        "classificationBasis": "mechanical_by_category"
      },
      "contexts": { "systems": 0, "projects": 0, "repositories": 0 },
      "batchScale": { "averageDecisions": 0.0, "collectRounds": 0, "replyBatches": 0, "basis": "collect_messages" }
    }
  ]
}
```
