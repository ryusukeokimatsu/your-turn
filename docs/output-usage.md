# YOUR TURN!!! 判断履歴の活用

ボードで保存した返事は `~/.your-turn/state/decisions-YYYY-MM.jsonl` に自動で追記されます（`Already done` / `済んだ` と `Undo reply` で取り消した返事は除外）。会話での合意や自律実行の失敗も `yt.py retro record` で同じ履歴に残せます。`/your-turn:retro`（内部で `yt.py retro` を実行）を使うと、この履歴から次の 4 つの見直しを行えます。

## 活用例

### 1. 採用率の高い判断を AI に任せる

`yt.py retro insights` の委譲マップと `yt.py retro reversals` の撤回率を並べて見ます。

```text
## 2. 委譲マップ（domain × stopReason / 責任軸は排他 3 分類・漏れなし）
### 🟢 AI 委譲候補（routine 限定・評価 10 件以上・見送り含む無修正採用 > 90%。確定撤回 0 件は retro reversals で別途確認）
- `pr_review × routine`: 無修正採用 93.3%（評価 15 件）
### ⚪ データ蓄積・様子見（routine で委譲基準未達、または自律失敗の反証あり）
- `issue_triage × routine`: 評価 12 件（無修正 100.0% / 修正・非採用 0 件 / 見送り 0 件 / ⚠️自律失敗 1 件）
```

```text
# 採用率・撤回率の集計（基準日: 2026-12-12、判定ウィンドウ: 7 日）
- 確定した撤回（revert）: 成熟 0/14 件（確定撤回率: 0.0%） + 早期確定（7日未満・検証対象 1 件中）: 0 件

| 種類 | 推奨あり | 見送り | 採用数（採用率） | 判定対象採用数（検証可能） | 確定撤回数（撤回率） |
|---|---|---|---|---|---|
| issue | 12 | 0 | 12 (100.0%) | 12 (0) | n/a（非コード） |
| review | 15 | 0 | 15 (100.0%) | 14 (14) | 0 (0.0%) |
```

- **分かること**: `pr_review × routine` は無修正採用 93.3% かつ 7 日経過後の確定 revert も 0 件である一方、`issue_triage × routine` は自律失敗が 1 件あるため委譲候補から自動で外れている。
- **すること**: `pr_review × routine` の定型範囲だけを `profile.md` や Claude Code の `permissions` で自動進行に広げ、`issue_triage` は失敗の原因を先に直す。

### 2. 繰り返す失敗や差し戻しをガードレールにする

`yt.py retro insights` の「要仕組み化・較正」には、差し戻し 2 件以上または自律失敗 1 件以上の領域が出ます。

```text
### 🟡 要仕組み化・較正（別軸のアクション候補：修正・非採用 2 件以上、見送り 3 件以上、または自律失敗 1 件以上）
- `pr_merge × irreversible`: 修正/非採用 2 件・見送り 0 件（評価 2 件） [🔴判断は人間維持・前段のフィルタ/材料集めを仕組み化] → 対象リポ `acme/payments` の CI/Rulesets/lint 強化 PR を検討
  - pr-acme-payments-45 (rejected): `INDEX 作成の CONCURRENTLY 指定漏れ`
  - pr-acme-payments-41 (rejected): `マイグレーションのロック影響が未確認`
- `pr_review × routine`: 修正/非採用 0 件・見送り 0 件・自律失敗 1 件（評価 0 件） → 自律失敗の再発防止ガードレール（lint/テスト/境界見直し）を検討
  - rec-fail-1 (failed_autonomy): `DDL を含む PR でロック確認前にレビュー依頼を出した`
```

- **分かること**: `acme/payments` のマイグレーション PR で DDL ロック確認漏れが繰り返し起きており、マージ判断自体は人間が握ったまま前段の検査を機械化すべきだと分かる。
- **すること**: `profile.md` に注意書きを足すのではなく、`acme/payments` に `CONCURRENTLY` 必須 lint の PR を出し、`yt.py retro watch add` で再発監視に登録する。

### 3. 効いたルールをリポジトリやチームへ広げる

導入したルールや前段の検査を `yt.py retro watch add` に登録しておくと、`yt.py retro insights` でボード判断の通過件数と再発件数を追跡できます。

```text
## 4. ガードレール・文書ルール台帳と再発・廃止監視（active: 2 件）
- ✅ `ddl-lock-pr-check`（マイグレーション PR のロック確認 / 2026-12-06 以降 / 置き場 `acme/payments PR テンプレート・lint`）: 再発 0 件（導入前ベースライン: 2 件 / 監視期間の通過判断: 8 件（対象一致 4 件））
- 🔴 `api-breaking-doc`（破壊的変更の確認 / 2026-12-06 以降 / 置き場 `CLAUDE.md`）: **再発 1 件**（導入前ベースライン: 1 件 / 監視期間の通過判断: 2 件（対象一致 1 件））→ **2 回目到達：散文追記ではなくフィルタ・CI・検査へ押し下げ対象**
```

- **分かること**: `acme/payments` のマイグレーション判断 4 件でロック確認漏れの差し戻しが再発 0 件に収まった一方、`CLAUDE.md` の文書ルール `api-breaking-doc` は同じ差し戻しが再発している。
- **すること**: 差し戻しが止まった `acme/payments` の lint・PR テンプレートを別リポジトリや組織テンプレートへ横展開し、`api-breaking-doc` は OpenAPI 差分 CI へ押し下げて文書から削る。

### 4. 不要になった制約やノイズを外す

`yt.py retro insights` のノイズ分析・`watch` 台帳と、`yt.py retro audit` の未使用一覧を見ます。

```text
## 3. 不要提案・見送り（ノイズ）の発生源分析
- `slack:C01ALERTS`: 見送り 4/4 件（見送り率 100.0%）

## 4. ガードレール・文書ルール台帳と再発・廃止監視（active: 1 件）
- ⚪ `staging-env-guard`（staging 環境変数フック / 2026-12-01 以降 / `staging-env-guard` / 置き場 `~/.claude/hooks/staging-env-guard.sh`）: 発火 0 件 → 不要化・廃止候補の点検対象
```

```text
# 振り返り棚卸し監査（2026-12-01、UTC+09:00）
- 集計期間: 2026-12-01 〜 2026-12-18（18 日間）
## 0 呼び出しの MCP サーバー
- `pagerduty` (0 calls)
## 未使用候補の permissions.allow ルール（読み取り専用・自動削除なし）
- `Bash(npm run db-seed *)`
```

- **分かること**: Slack の `C01ALERTS` は全件見送りになっており、MCP `pagerduty` と `db-seed` の常時許可は 18 日間 0 回、個人フック `staging-env-guard` も停止記録が 0 件である（正常通過は停止ログに載らないため、保護対象の環境自体が廃止済みかをあわせて確認する）。
- **すること**: `profile.md` の収集対象から `C01ALERTS` を絞り、不要になったフック・未使用 MCP・`permissions.allow` を設定から削除して `yt.py retro watch close` で台帳を閉じる。

## コマンド一覧

各コマンドは `python3 -B <your-turnのパス>/scripts/yt.py <コマンド>` で実行します（オプションの詳細は `-h` で確認できます）。既存の設定やファイルを自動削除することはありません。

| コマンド | 出るもの | 主な使い道 |
|---|---|---|
| `retro insights` | 推奨採用率・非採用一覧、4 象限アウトカム、委譲マップ、要仕組み化候補、見送りノイズ源、`watch` 監視結果（`--board` で同期、`--update-cursor` でカーソル更新、`--nudge` で振り返り促し判定） | 全体像の確認、委任拡大、CI / lint 化、横展開、ノイズ削減を決める |
| `retro reversals` | 判定ウィンドウ（既定 7 日）経過後の確定 revert 率、早期確定、曖昧候補 | 委譲候補に手戻りが無いことを確かめ、`--cause` で撤回原因を残す |
| `retro audit` | 期間内に 0 呼び出しの MCP、未使用スキル、未使用 `permissions.allow`、フック停止件数（`--out-messages` で人の発言抽出） | 使っていない連携・権限・フックを棚卸しし、注意発言を抽出する |
| `retro record` | 会話での合意（`agreed`）や自律失敗（`failed_autonomy`）の履歴追記 | ボード外の重要合意や自律失敗を振り返り集計に載せる |
| `retro watch` | ルールやフックの再発・発火監視の登録（`add`）・一覧（`list`）・終了（`close`） | 入れた直しの効きを数え、定着や廃止を判定する |

### 集計の前提

- 推奨なし・選択肢未解決・自由相談・見送り、および `retro record` で追記したボード外記録は、ボード推奨採用率と撤回率の分母に含めず別集計にします。
- コード履歴で revert を検証できない非コード案件は `n/a（非コード）`、履歴未取得は `unknown`、判定ウィンドウ（既定 7 日）未満の採用は分母外とし、いずれも `0%` として扱いません。
- 選択肢形式の返事で推奨の解決失敗が 5% を超えると、出力の冒頭に `⚠️ 計器異常` を出します。

## データの形

`retro insights --since-cursor --json` の出力例（`--board` を指定した場合はあわせて `synced`・`reconcile` キーが追加されます）:

```json
{
  "total": 2,
  "structured": 2,
  "withRecommendation": 2,
  "adopted": 1,
  "rejected": 1,
  "deferred": 0,
  "unresolvedChoice": 0,
  "noRecommendation": 0,
  "freeform": 0,
  "adoptionRate": 50.0,
  "nonAdopted": [
    {
      "id": "pr-acme-payments-42",
      "repliedAt": "2026-12-10T02:00:00Z",
      "recommended": "マージする",
      "reply": "人のレビューを頼む"
    }
  ],
  "healthOk": true,
  "multiRoundBoardCount": 0,
  "nonBoard": {
    "total": 1,
    "agreed": 1,
    "failedAutonomy": 0,
    "otherDecision": 0,
    "items": [
      {
        "id": "rec-20261210-1",
        "kind": "agreed",
        "repliedAt": "2026-12-10T03:00:00Z",
        "domain": "design_policy",
        "stopReason": "policy",
        "title": "マイグレーションは CONCURRENTLY を必須にする",
        "note": "",
        "url": "https://github.com/acme/payments/issues/50",
        "source": "chat"
      }
    ]
  },
  "health": {
    "ok": true,
    "unresolvedChoice": 0,
    "legacySchemaUnresolved": 0,
    "unresolvedRatePct": 0.0,
    "steeringWithNoteOrReject": 1,
    "steeringOtherNote": 0
  },
  "overall": {
    "total": 2,
    "structured": 2,
    "evaluated": 2,
    "counts": {
      "adopted_clean": 1,
      "adopted_modified": 0,
      "rejected": 1,
      "deferred": 0,
      "unresolved_choice": 0,
      "no_recommendation": 0,
      "freeform": 0
    },
    "cleanPct": 50.0,
    "modifiedPct": 0.0,
    "rejectedPct": 50.0,
    "deferredPct": 0.0
  },
  "trend": {
    "windowDays": 7,
    "minSample": 3,
    "sufficientSample": false,
    "recent": {
      "total": 2,
      "structured": 2,
      "evaluated": 2,
      "counts": {
        "adopted_clean": 1,
        "adopted_modified": 0,
        "rejected": 1,
        "deferred": 0,
        "unresolved_choice": 0,
        "no_recommendation": 0,
        "freeform": 0
      },
      "cleanPct": 50.0,
      "modifiedPct": 0.0,
      "rejectedPct": 50.0,
      "deferredPct": 0.0
    },
    "previous": {
      "total": 0,
      "structured": 0,
      "evaluated": 0,
      "counts": {
        "adopted_clean": 0,
        "adopted_modified": 0,
        "rejected": 0,
        "deferred": 0,
        "unresolved_choice": 0,
        "no_recommendation": 0,
        "freeform": 0
      },
      "cleanPct": null,
      "modifiedPct": null,
      "rejectedPct": null,
      "deferredPct": null
    }
  },
  "delegationMap": {
    "delegateCandidates": [],
    "humanOwned": [
      {
        "domain": "pr_merge",
        "stopReason": "irreversible",
        "total": 2,
        "evaluated": 2,
        "unresolvedCount": 0,
        "noRecommendationCount": 0,
        "freeformCount": 0,
        "cleanRate": 0.5,
        "frictionCount": 1,
        "deferredCount": 0,
        "failedAutonomyCount": 0,
        "historicalFailedAutonomyCount": 0,
        "blockedByFailedAutonomy": false,
        "humanOwnedOverlap": true,
        "repos": [
          "acme/payments"
        ],
        "frictionRepos": [],
        "examples": [
          {
            "id": "pr-acme-payments-42",
            "repliedAt": "2026-12-10T02:00:00Z",
            "domain": "pr_merge",
            "stopReason": "irreversible",
            "outcome": "rejected",
            "recommended": "マージする",
            "reply": "人のレビューを頼む",
            "replyNote": ""
          }
        ]
      }
    ],
    "monitoring": [],
    "automateCandidates": []
  },
  "noiseSources": [],
  "steeringExamples": [
    {
      "id": "pr-acme-payments-42",
      "repliedAt": "2026-12-10T02:00:00Z",
      "domain": "pr_merge",
      "stopReason": "irreversible",
      "outcome": "rejected",
      "recommended": "マージする",
      "reply": "人のレビューを頼む",
      "replyNote": ""
    }
  ],
  "window": "前回以降（未集計・前回末尾 2026-12-09T01:00:00Z）",
  "watches": []
}
```

`decisions-YYYY-MM.jsonl` のボード回答 1 行（`outcome` は `adopted_clean`・`adopted_modified`・`rejected`・`deferred`・`unresolved_choice`・`no_recommendation`・`freeform`）:

```json
{
  "schemaVersion": 2,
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
  "recordedAt": "2026-12-09T01:01:00Z",
  "choices": ["マージする", "人のレビューを頼む"],
  "outcome": "adopted_clean",
  "domain": "pr_merge",
  "stopReason": "irreversible",
  "recommendedStatus": "resolved"
}
```

同じ `[.id, .repliedAt]` が複数行ある場合は末尾の行が最新です（取り消された返事には `"undone": true` が追記されます）。生の JSONL から差し戻し行だけを抜き出す例:

```bash
jq -s -r 'group_by([.id, .repliedAt]) | map(last) | .[] | select(.undone != true and (.kind // "board_reply") == "board_reply" and .outcome == "rejected") | "\(.repliedAt) | \(.id) | \(.url // "") | 推奨:\(.recommended) -> 選択:\(.reply) \(.replyNote // "")"' \
  ~/.your-turn/state/decisions-*.jsonl
```
