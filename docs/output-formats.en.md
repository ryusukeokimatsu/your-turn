# YOUR TURN!!! Detail Guide: Output Formats

[日本語](output-formats.md)

Markdown report schema produced by `reversals.py` and JSON schema for `calibration-digest.json`. Production adoption and context-consumption measurements from the author's setup are published in the [metrics article](https://zenn.dev/ryskokmt/articles/db91969413acf9).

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
      "prunedMechanisms": []
    }
  ]
}
```
