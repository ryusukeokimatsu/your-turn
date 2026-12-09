# YOUR TURN!!! 詳細ガイド：出力形式と使い方

`/your-turn:retro` および振り返り補助コマンド（`yt.py retro`）の使い方、生成される成果物・状態ファイルのスキーマ、および旧版互換入力スキーマです。作者環境での推奨採用率とコンテキスト消費量の実測推移は [実測記事](https://zenn.dev/ryskokmt/articles/db91969413acf9) が公開しています。

## 使い方（いつ・どう出力し、どう読むか）

| 場面 | 実行するコマンド | 出力と読み方（次にすること） |
|---|---|---|
| **1. ボード返事の判断履歴を自動保存する** | `yt.py board pending` / `writes`（または手動で `yt.py retro sync-decisions`） | `~/.local/state/your-turn/decisions-YYYY-MM.jsonl` に「おすすめ・選択・採用有無」が自動追記されます（`Already done` / `済んだ` は除外）。日常運用では手で叩く必要はありません |
| **2. `/retro` で未集計の採用率と非採用を見る** | `yt.py retro summary`（計測確定後に `--update-cursor`） | 前回までに集計していない判断（または `--since` 以降の判断）の件数・おすすめ採用率・非採用一覧を出します。非採用に偏りがあれば基準見直しの材料にします |
| **3. 推奨採用後の手戻り（撤回）を測る** | `yt.py retro reversals --replies ... --messages ... --repo ...` | 判定ウィンドウ（既定 7 日）を過ぎた採用推奨のうち、Git の revert 等で確定した撤回率と、人が確認すべき曖昧候補を出します。曖昧候補を人が確定し、`--cause <ID>=<原因>`（`判断ミス` / `材料ミス` / `状況変化`）を付けて再実行します |
| **4. 未使用の MCP・スキル・許可を棚卸しする** | `yt.py retro audit --since YYYY-MM-DD` | 期間内に呼び出し 0 回の MCP サーバー・未使用の同梱スキル・未使用候補の `permissions.allow` を読み取り専用で一覧表示します（自動削除はしません） |
| **5. 仕組み変更の前後の負荷を比べる** | `yt.py retro metrics --day YYYY-MM-DD` | 窓口セッションの読み直しトークン・応答数・文脈増加を日単位で出し、`waitFor` に計測日を書いた直しの導入前後の比較に使います |

## `decisions-YYYY-MM.jsonl` と `retro-state.json` のスキーマ

`yt.py board pending|writes` 実行時に `~/.local/state/your-turn/decisions-YYYY-MM.jsonl` へ 1 行 1 JSON で追記され、`yt.py retro summary --update-cursor` 実行時に `~/.local/state/your-turn/retro-state.json` の集計カーソルが更新されます。

```json
{
  "id": "pr-acme-payments-42",
  "repliedAt": "2026-12-09T01:00:00Z",
  "reply": "マージする",
  "replyNote": "",
  "recommended": "マージする",
  "adopted": true,
  "title": "acme/payments#42 バグ修正",
  "url": "https://github.com/acme/payments/pull/42",
  "work": "",
  "state": "abc1234",
  "doneBy": "",
  "source": "board",
  "recordedAt": "2026-12-09T01:01:00Z"
}
```

```json
{
  "last_retro_at": "2026-12-09T01:00:00Z",
  "last_run_at": "2026-12-09T02:00:00Z",
  "summarized_keys": ["pr-acme-payments-42\u00002026-12-09T01:00:00Z"]
}
```

## `yt.py retro summary --json` の JSON 出力形式

```json
{
  "window": "前回以降（未集計・前回末尾 2026-12-09T01:00:00Z）",
  "total": 5,
  "withRecommendation": 4,
  "adopted": 3,
  "rejected": 1,
  "adoptionRate": 75.0,
  "nonAdopted": [
    {
      "id": "pr-acme-payments-42",
      "repliedAt": "2026-12-09T01:00:00Z",
      "recommended": "マージする",
      "reply": "人のレビューを頼む"
    }
  ]
}
```

## `yt.py retro metrics` の Markdown 出力形式（抜粋）

表の後ろにメッセージ 1 件あたりの読み直し、「答えた」1 回あたりの応答数、および回の種類別（`集める`・`返事`・`報告`・`そのほか`）の文脈増え方テーブルが続きます。

```markdown
# 物差し（YYYY-MM-DD、UTC+09:00）

- 1 日の読み直しの合計: 12.3万トークン（応答 25 回。本体とサブエージェント）
- うち窓口: 4.5万トークン（36%）
- サブエージェントの応答: 10 回（うち sonnet・haiku 80%）

## 窓口

| セッション | 応答 | 1 応答あたりの文脈 | 最初の文脈 | 最大の文脈 | 自動の要約 |
|---|---|---|---|---|---|
| 1234abcd | 12 | 3.5万 | 1.2万 | 6.0万 | 0 |

- 窓口に届いたメッセージ 1 件あたりの読み直し: ...トークン（... 件。届いた件数で仕事の量の差をならす）
- 「答えた」1 回あたりの応答数: ...（... 回。その回の応答だけを数え、続いて届いた報告の回は含めない）

## 窓口の文脈の増え方（1 回あたり）
...
```

## `yt.py retro audit` の JSON 出力形式（`--json`）

読み取り専用監査の結果であり、実際の削除や書き換えは利用者の承認後に手動または設定変更で行います。

```json
{
  "since": "2026-12-02",
  "discoveredMcps": ["linear", "slack"],
  "mcpCalls": {"linear": 12, "slack": 0},
  "unusedMcps": ["slack"],
  "ownSkills": ["board", "work"],
  "unusedSkills": [],
  "staleAllowCandidates": ["Bash(legacy-cmd *)"],
  "unclassifiedAllowRules": ["Read(~/.claude/rules/**)"]
}
```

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
