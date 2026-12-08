# YOUR TURN!!! 詳細ガイド：出力形式

振り返りコマンド `yt.py retro reversals` の Markdown 出力形式と、旧版で作成済みの `calibration-digest.json` を `--digest` で読み戻す際の入力スキーマ（互換用）です。作者環境での推奨採用率とコンテキスト消費量の実測推移は [実測記事](https://zenn.dev/ryskokmt/articles/db91969413acf9) が公開しています。

## `yt.py retro reversals` の Markdown 出力形式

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

## `calibration-digest.json` の入力スキーマ（旧版互換 `--digest` 用）

旧版で出力済みのファイルを `yt.py retro collect` / `yt.py retro reversals` の `--digest` オプションで読み戻す際に参照する入力スキーマです（現行版では生成・更新しません）。生の返事本文や会話ログは含めず、`containsRawReplies` を `false` とし、期間ごとの集計値と剪定した仕組みの名前だけを保持します。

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
