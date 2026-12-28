# YOUR TURN!!! 判断履歴の活用

ボードで保存した返事は `~/.your-turn/state/decisions-YYYY-MM.jsonl` に自動で追記されます（`Already done` / `済んだ` と `Undo reply` で取り消した返事は除外）。会話での合意や自律実行の失敗も `yt.py retro record` で同じ履歴に残せます。`/your-turn:retro`（内部で `yt.py retro` を実行）を使うと、この履歴を読み返して次の 4 つの見直しを行えます。

## 活用例

### 1. 人が直した返事と失敗を読み、任せる範囲を見直す

`yt.py retro insights` は、おすすめを修正して採用した返事・別案を選んだ返事・補足メモ付きの返事と、ボード外の記録（合意・自律実行の失敗）を一覧にします。

```text
# 振り返りで読む記録（期間: 2026-12-06 以降 / ボードの返事: 27 件）

## 1. 修正して採用・別案・補足メモ付きの返事（2 件）
- pr-acme-payments-45 (2026-12-10, `pr_merge × irreversible`, `rejected`): おすすめ `マージする` → 返事 `人のレビューを頼む` / メモ `INDEX 作成の CONCURRENTLY 指定漏れ`
- pr-acme-payments-41 (2026-12-08, `pr_merge × irreversible`, `rejected`): おすすめ `マージする` → 返事 `人のレビューを頼む` / メモ `マイグレーションのロック影響が未確認`

## 2. ボード外の記録（1 件: 合意 `agreed` 0 件 / 自律実行の失敗 `failed_autonomy` 1 件 / その他の判断 `other_decision` 0 件）
- rec-fail-1 (2026-12-09, `failed_autonomy`, `pr_review`): DDL を含む PR でロック確認前にレビュー依頼を出した
```

- **分かること**: 期間内の返事 27 件のうち人が直したのは `pr_merge` の 2 件だけで、どちらもマイグレーションの確認漏れである。`pr_review` には自律実行の失敗が 1 件ある。
- **すること**: 一覧に出てこず、失敗を検出する方法（CI・テスト・lint など）がある領域から、人が `profile.md` や Claude Code の `permissions` で自動進行に広げる。`pr_review` は失敗の原因を先に直す。

### 2. 繰り返す直しや失敗をガードレールにする

活用例 1 の一覧で、同じ内容の直しや失敗が 2 回出た箇所を探します。

- **分かること**: `acme/payments` のマイグレーション PR で、DDL のロック確認漏れが 2 回指摘されている。マージの判断は人が持ったまま、前段の検査を機械に任せられる。
- **すること**: `profile.md` に注意書きを足すのではなく、`acme/payments` に `CONCURRENTLY` 必須 lint の PR を出し、`yt.py retro watch add` で台帳に登録する。

### 3. 入れた直しが効いたかを確かめ、リポジトリやチームへ広げる

導入したルールや前段の検査を `yt.py retro watch add` で台帳に登録しておくと、`yt.py retro insights` の末尾に導入日つきで並びます。導入日以降の一覧（活用例 1）に同じ直しが出ているかを読んで確かめます。

```text
## 3. ガードレール・文書ルールの台帳（active: 2 件）
- ⏳ `ddl-lock-pr-check`（マイグレーション PR のロック確認 / 2026-12-06 以降 / 置き場 `acme/payments PR テンプレート・lint`）: 手動点検対象（機械計測 `unknown` — 振り返り時に要否を確認）
- ⏳ `api-breaking-doc`（破壊的変更の確認 / 2026-12-06 以降 / 置き場 `CLAUDE.md`）: 手動点検対象（機械計測 `unknown` — 振り返り時に要否を確認）
```

- **分かること**: 導入日以降の一覧に、ロック確認漏れの直しは出ていない。破壊的変更の確認漏れは、`CLAUDE.md` に文書ルールを足したあとも 1 件出ている。
- **すること**: 直しが出なくなった `acme/payments` の lint・PR テンプレートを別リポジトリや組織テンプレートへ広げる。`api-breaking-doc` は OpenAPI 差分の CI へ移し、文書から削る。

### 4. 不要になった制約を外す

`yt.py retro insights` の台帳（フックの発火件数）と、`yt.py retro audit` の未使用一覧を読みます。

```text
## 3. ガードレール・文書ルールの台帳（active: 1 件）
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

- **分かること**: MCP `pagerduty` と `db-seed` の常時許可は 18 日間 0 回、個人フック `staging-env-guard` も停止記録が 0 件である（正常に通過した操作は停止ログに載らないため、保護対象の環境自体が廃止済みかをあわせて確認する）。
- **すること**: 不要になったフック・未使用 MCP・`permissions.allow` を設定から削除し、`yt.py retro watch close` で台帳を閉じる。

## コマンド一覧

各コマンドは `python3 -B <your-turnのパス>/scripts/yt.py <コマンド>` で実行します（オプションの詳細は `-h` で確認できます）。既存の設定やファイルを自動削除することはありません。

| コマンド | 出るもの | 主な使い道 |
|---|---|---|
| `retro insights` | 修正して採用・別案・補足メモ付きの返事の一覧、ボード外の記録の一覧、台帳（`--board` で同期、`--update-cursor` でカーソル更新） | 読み返して、任せる範囲の見直し、CI / lint 化、横展開、廃止を決める |
| `retro audit` | 期間内に 0 呼び出しの MCP、未使用スキル、未使用 `permissions.allow`、フック停止件数（`--out-messages` で人の発言抽出） | 使っていない連携・権限・フックを棚卸しし、注意発言を抽出する |
| `retro record` | 会話での合意（`agreed`）や自律失敗（`failed_autonomy`）の履歴追記 | ボード外の重要合意や自律失敗を、振り返りで読む一覧に載せる |
| `retro watch` | ルールやフックの台帳への登録（`add`）・一覧（`list`）・終了（`close`）。`--signal stop-log:<hook>` で登録したフックは発火件数を数える | 入れた直しを振り返りのたびに点検し、定着や廃止を決める |

### 一覧の前提

- `retro record` で追記したボード外の記録は、ボードの返事の件数（`total`）と一覧（`steeringExamples`）に含めず、別の一覧（`nonBoard`）に出します。
- 選択肢形式の返事でおすすめを照合できなかったものは、直した返事かどうかを判定できません。件数を `unresolvedChoice` と出力冒頭の `⚠️` で示します。
- フックの停止ログを読めない台帳項目は `unknown` とし、発火 0 件として扱いません。

## データの形

`retro insights --since-cursor --json` の出力例（`--board` を指定した場合はあわせて `synced`・`reconcile` キーが追加されます）:

```json
{
  "total": 2,
  "unresolvedChoice": 0,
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

同じ `[.id, .repliedAt]` が複数行ある場合は末尾の行が最新です（取り消された返事には `"undone": true` が追記されます）。領域（`domain`）と結果（`outcome`）ごとの件数を生の JSONL から数える例:

```bash
jq -s -r 'group_by([.id, .repliedAt]) | map(last) | map(select(.undone != true and (.kind // "board_reply") == "board_reply")) | group_by([.domain, .outcome]) | .[] | "\(.[0].domain) | \(.[0].outcome) | \(length) 件"' \
  ~/.your-turn/state/decisions-*.jsonl
```
