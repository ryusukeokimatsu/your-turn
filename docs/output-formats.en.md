# YOUR TURN!!! Detail Guide: Output Formats

[日本語](output-formats.md)

Markdown report schema produced by `reversals.py` and JSON schemas for `calibration-digest.json` and `decision-outcomes.json` / `decision-outcomes.md`. Production adoption and context-consumption measurements from the author's setup are published in the [metrics article](https://zenn.dev/ryskokmt/articles/db91969413acf9).

## `reversals.py` Markdown Output

When neither `--repo` nor `--prs-json` is supplied, the verified reversal rate is reported as `unknown` rather than `0.0%`.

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

## `calibration-digest.json` Schema

Stores only per-period aggregate rates and pruned mechanism names with `containsRawReplies` set to `false`, omitting raw reply text and chat transcripts.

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

`reversalCauses` counts human-confirmed reversals by cause: `judgment` means the recommendation itself was wrong, `information` means the information behind it was wrong or missing, `circumstance` means the premise changed afterwards, and `unclassified` counts automatically confirmed reversals with no cause given. Ambiguous candidates are counted only when a cause is given. It is recorded only for periods where `reversals.py` received `--cause`.

## `outcomes.py` Summary Table and `decision-outcomes.json` Schema

Written to the retrospective directory with `containsRawReplies` set to `false`, omitting raw reply notes and individual repository slugs. `overall` and `byCategory` entries share the same bucket structure as `calibration-digest.json`. Reversals retain the label "撤回" because they include changed assumptions or circumstances; "扱った文脈の数" and "まとめ答えの規模" are reported explicitly as proxy indicators; and the table footnote states that difficult decision counts are summed mechanically by category classification.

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
