# YOUR TURN!!! 判断履歴の活用

ボードで保存した返事は、判断履歴（`~/.your-turn/state/decisions-YYYY-MM.jsonl`）に残ります。会話での合意や自律実行の失敗は、`yt.py retro record` で同じ履歴に残せます。`/your-turn:retro` は、この履歴を読み返して次の 4 つを見直します。

## 活用例

### 1. 人が直した返事と失敗を読み、任せる範囲を見直す

`yt.py retro insights` は、人が直した返事（修正して採用・別案・補足メモ付き）と、ボード外の記録（合意・自律実行の失敗）を一覧にします。

```text
# 振り返りで読む記録（期間: 2026-12-06 以降 / ボードの返事: 27 件）

## 1. 修正して採用・別案・補足メモ付きの返事（2 件）
- pr-acme-payments-45 (2026-12-10, `pr_merge × irreversible`, `rejected`): おすすめ `マージする` → 返事 `人のレビューを頼む` / メモ `INDEX 作成の CONCURRENTLY 指定漏れ`
- pr-acme-payments-41 (2026-12-08, `pr_merge × irreversible`, `rejected`): おすすめ `マージする` → 返事 `人のレビューを頼む` / メモ `マイグレーションのロック影響が未確認`

## 2. ボード外の記録（1 件: 合意 `agreed` 0 件 / 自律実行の失敗 `failed_autonomy` 1 件 / その他の判断 `other_decision` 0 件）
- rec-fail-1 (2026-12-09, `failed_autonomy`, `pr_review`): DDL を含む PR でロック確認前にレビュー依頼を出した
```

- **分かること**: 返事 27 件のうち人が直したのは `pr_merge` の 2 件で、どちらもマイグレーションの確認漏れ。`pr_review` には自律実行の失敗が 1 件ある。
- **すること**: 一覧に出てこず、失敗を CI やテストで検出できる領域から、`profile.md` の `聞かずに進めてよい操作` に足す。`pr_review` は失敗の原因を先に直す。

### 2. 繰り返す直しや失敗をガードレールにする

活用例 1 の一覧で、同じ内容の直しや失敗が 2 回出た箇所を探します。

- **分かること**: `acme/payments` のマイグレーション PR で、DDL のロック確認漏れが 2 回指摘されている。
- **すること**: 注意書きを足すのではなく、`acme/payments` に `CONCURRENTLY` 必須の lint を入れる PR を出し、`yt.py retro watch add` で台帳に登録する。

### 3. 入れた直しが効いたかを確かめ、リポジトリやチームへ広げる

台帳に登録した直しは、`yt.py retro insights` の末尾に導入日つきで並びます。導入日以降の一覧に、同じ直しがまだ出ているかを読みます。

```text
## 3. ガードレール・文書ルールの台帳（active: 2 件）
- ⏳ `ddl-lock-pr-check`（マイグレーション PR のロック確認 / 2026-12-06 以降 / 置き場 `acme/payments PR テンプレート・lint`）: 手動点検対象（機械計測 `unknown` — 振り返り時に要否を確認）
- ⏳ `api-breaking-doc`（破壊的変更の確認 / 2026-12-06 以降 / 置き場 `CLAUDE.md`）: 手動点検対象（機械計測 `unknown` — 振り返り時に要否を確認）
```

- **分かること**: ロック確認漏れの直しは、導入後は出ていない。破壊的変更の確認漏れは、`CLAUDE.md` に文書ルールを足したあとも 1 件出ている。
- **すること**: 効いた lint と PR テンプレートを、別のリポジトリや組織のテンプレートへ広げる。`api-breaking-doc` は OpenAPI 差分の CI に移し、文書から削る。

### 4. 不要になった制約を外す

台帳に出る、フックが止めた件数を読みます。

```text
## 3. ガードレール・文書ルールの台帳（active: 1 件）
- ⚪ `staging-env-guard`（staging 環境変数フック / 2026-12-01 以降 / `staging-env-guard` / 置き場 `~/.claude/hooks/staging-env-guard.sh`）: 発火 0 件 → 不要化・廃止候補の点検対象
```

- **分かること**: 個人フック `staging-env-guard` は、導入後に 1 回も止めていない。
- **すること**: 守る対象の環境がもう無いことを確かめ、フックを設定から削除して `yt.py retro watch close` で台帳を閉じる。

## コマンド一覧

`python3 -B <your-turnのパス>/scripts/yt.py <コマンド>` で実行します。オプションは `-h` で確認できます。

| コマンド | 出るもの | 主な使い道 |
|---|---|---|
| `retro insights` | 人が直した返事の一覧、ボード外の記録の一覧、台帳 | 読み返して、任せる範囲・ガードレール化・横展開・廃止を決める |
| `retro messages` | 期間内に人が打った発言の一覧 | AI への注意や差し戻しを拾い、繰り返しを数える |
| `retro record` | 会話での合意（`agreed`）や自律実行の失敗（`failed_autonomy`）の追記 | ボードの外で起きたことを、読み返す一覧に載せる |
| `retro watch` | 入れた直しの台帳への登録（`add`）・一覧（`list`）・終了（`close`） | 入れた直しを振り返りのたびに点検し、定着か廃止を決める |

### 一覧の前提

- ボード外の記録は、ボードの返事の件数と一覧に混ぜず、別の一覧（`nonBoard`）に出します。
- おすすめと照合できなかった返事は、直したかどうかを判定せず、件数を `unresolvedChoice` に出します。
- フックが止めた件数を数えるのは、`--signal stop-log:<hook>` で登録し、停止ログ（`~/.your-turn/state/stop-log.jsonl`）に記録を書くフックです。同梱の `board-guard` と `stop-check` は自動で書きます。停止ログを読めないときは `unknown` と出し、0 件とは扱いません。

## データの形

`retro insights --since-cursor --json` の出力例:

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
  "state": "8c1d2e3f4a5b6c7d8e9f0a1b2c3d4e5f6a7b8c9d:main:ready",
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

同じ `[.id, .repliedAt]` の行が複数あるときは、末尾の行が最新です。取り消した返事は `"undone": true` の行が足されます。領域（`domain`）と結果（`outcome`）ごとの件数を数える例:

```bash
jq -s -r 'group_by([.id, .repliedAt]) | map(last) | map(select(.undone != true and (.kind // "board_reply") == "board_reply")) | group_by([.domain, .outcome]) | .[] | "\(.[0].domain) | \(.[0].outcome) | \(length) 件"' \
  ~/.your-turn/state/decisions-*.jsonl
```
