# YOUR TURN!!! 判断履歴の活用

ボードで保存した返事（推奨の採用・差し戻し・見送り・複数往復した項目）は、`Already done` / `済んだ` と `Undo reply` で取り消した返事を除き、`~/.local/state/your-turn/decisions-YYYY-MM.jsonl` に自動で追記されます。会話で合意した設計判断や AI の自律実行での失敗も `yt.py retro record` で同じ履歴に記録できます。`/your-turn:retro` と `yt.py retro` は、この履歴とセッションログ・停止ログを集計し、**対象リポジトリへのガードレール追加**・**AI への委任範囲の更新**・**不要になったガードレールやノイズ源の削減**の判断材料を出します。

## コマンド一覧

コマンドは `python3 -B <your-turnのパス>/scripts/yt.py` に続けて実行します。いずれも既存の設定やファイルを自動削除しません。

| 知りたいこと | コマンド | 出力 | 主な使い道 |
|---|---|---|---|
| 未集計分の採用率・複数往復項目・ボード外記録の件数 | `retro summary [--since YYYY-MM-DD] [--tz +09:00] [--json] [--update-cursor]` | ボード推奨採用率、複数往復した項目数（同一 ID で `askVersion` 2 個以上かつ見送り以外を含む項目）、ボード外記録、非採用一覧 | 非採用や自律失敗が出た項目を確認し、詳細分析の対象を絞る |
| 任せてよい領域・人が握る領域・仕組み化と見直しの候補 | `retro insights [--since YYYY-MM-DD] [--tz +09:00] [--strict]` | 4 象限アウトカム、`domain × stopReason` の委譲マップ、要仕組み化候補、見送りノイズ源、`watch` 監視結果 | 委任拡大、対象リポジトリへの CI / lint PR、収集条件の絞り込み、ルール押し下げを決める |
| 会話での合意や自律実行の失敗を記録する | `retro record --kind <agreed\|failed_autonomy\|other_decision> --title <要約> [--domain <domain>] [--url <URL>]` | `decisions-YYYY-MM.jsonl` への追記（ボード採用率・撤回率の分母とは分離） | 自律失敗を委譲候補からの除外（反証）と要仕組み化候補の抽出に使う |
| 追加したルールやフックの再発・停止を追跡する | `retro watch add --id <id> --label <説明> [--match <正規表現>\|--signal stop-log:<hook>\|--signal manual] [--target <置き場>]` / `list` / `close <id>` | 文書ルールの再発件数、フックの停止記録件数（0 件＝廃止点検候補）、手動点検対象（`insights` に表示） | 再発した文書ルールを CI へ押し下げ、不要化したガードレールを撤去して `close` する |
| 採用後に revert や手戻りが起きたか | `retro reversals [--repo <path>\|--auto-repo] [--since YYYY-MM-DD] [--tz +09:00] [--cause <ID>=<原因>] [--json <out.json>]` | 判定ウィンドウ（既定 7 日）経過後の確定 revert 率、期間未満の早期確定、人が判定する曖昧候補・再浮上候補 | 委譲候補に確定撤回が無いことを確かめ、原因を付与した結果を残す場合は `--cause <ID>=判断ミス\|材料ミス\|状況変化` と `--json <out.json>` を併用する |
| 使っていない MCP・スキル・許可・停止ゼロのフック | `retro audit --since YYYY-MM-DD [--tz +09:00] [--json]` | 期間内に 0 呼び出しの MCP・未使用スキル・未使用 `permissions.allow` 候補・停止ログのフック別件数 | 使っていない連携・過剰な常時許可・役目を終えた個人フックを点検して削除する |
| 設定変更の前後で窓口セッションの負荷が減ったか | `retro metrics --day YYYY-MM-DD [--tz +09:00] [--strict-cost]` | 1 日の読み取りトークン、「答えた」1 回あたりの応答数、ツール呼び出し回数 | 同規模の稼働日どうしで比較し、応答数や読み直しを増やしている手順を削る |
| ボード書き出しから手動で履歴を同期する | `retro sync-decisions --board <dir> [--reconcile]` | `decisions-YYYY-MM.jsonl` への追記（通常は `board pending` 実行時に自動同期される） | 書き出し済みの `items` / `archive` フォルダを後から取り込む |

### 集計分母の規則

- 推奨なしの報告（`no_recommendation`）・選択肢未解決（`unresolved_choice`）・自由相談（`freeform`）・見送り（`deferred`）、および `retro record` のボード外レコードは、ボード推奨採用率と撤回率の分母に含めず別集計にする（`retro insights` の 4 象限・委譲マップの評価分母は評価対象＋見送り）。
- コード履歴で revert を検証できない非コード案件（投稿・Issue 整理・方針決定など）の撤回率は `n/a（非コード）`、検証元（ローカルクローンや GitHub API のコミット履歴）を取得できない場合は `unknown`、成熟した検証可能件数が 0 件の場合は `-`、`manual` 監視や停止ログ未生成時は `unknown` と表示し、`0%` と扱わない。判定ウィンドウ未満の採用は撤回率の分母に含めない。
- 選択肢形式の返事のうち `recommended` 未解決が 5% を超えると、`summary`・`insights`・`reversals` の冒頭に `⚠️ 計器異常` を表示する。

## 具体例：出力から何が分かり、どう使うか

### 例 1：繰り返す差し戻しと自律失敗を、対象リポジトリの CI に押し下げる

`yt.py retro insights` の「要仕組み化・較正」には、差し戻し（`rejected` / `adopted_modified` 2 件以上）や `retro record --kind failed_autonomy` で記録した自律失敗が領域つきで出ます。

```text
### 🟡 要仕組み化・較正（別軸のアクション候補：修正・非採用 2 件以上、見送り 3 件以上、または自律失敗 1 件以上）
- `pr_merge × irreversible`: 修正/非採用 2 件・見送り 0 件（評価 2 件） [🔴判断は人間維持・前段のフィルタ/材料集めを仕組み化] → 対象リポ `acme/payments` の CI/Rulesets/lint 強化 PR を検討
  - pr-acme-payments-45 (rejected): `INDEX 作成の CONCURRENTLY 指定漏れ`
  - pr-acme-payments-41 (rejected): `マイグレーションのロック影響が未確認`
- `pr_review × routine`: 修正/非採用 0 件・見送り 0 件・自律失敗 1 件（評価 0 件） → 自律失敗の再発防止ガードレール（lint/テスト/境界見直し）を検討
  - rec-fail-1 (failed_autonomy): `DDL を含む PR でロック確認前にレビュー依頼を出した`
```

- **分かること**: `acme/payments` のマイグレーション PR で DDL ロック確認漏れによる差し戻しが 2 件発生しており、`pr_review × routine` でも関連する自律失敗 `rec-fail-1` が 1 件記録されている（失敗レコードの `url` で同一リポジトリかを照合できる）。また `pr_merge × irreversible` には `[🔴判断は人間維持]` が付いており、マージ判断そのものではなく前段検査を機械化すべき領域だと分かる。
- **使い方**: 個人の `profile.md` に注意書きを足すのではなく、`acme/payments` リポジトリにマイグレーション lint（`CREATE INDEX` の `CONCURRENTLY` 必須検査など）を追加する PR を出す（生の `decisions-*.jsonl` はコミットせず、該当 PR の事実だけを根拠に添える）。暫定で文書ルールを置いた場合は `yt.py retro watch add --id ddl-lock-doc --label "DDL ロック確認" --match "マイグレーション|インデックス" --domain pr_merge --target CLAUDE.md` で再発監視に登録する。

### 例 2：実績とコード検証が揃った定型判断だけを AI 委任へ広げる

`yt.py retro insights` の「委譲マップ」と、同じ期間・対象の `yt.py retro reversals` を並べて確認します。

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

- **分かること**: `pr_review × routine` は 15 件中 93.3% が無修正採用であり、同じ対象の `review` 採用分のうち 7 日経過した 14 件すべてがコード検証され確定撤回が `0 (0.0%)` である（`review` 行は全 `stopReason` を含むため、他分類が混在する場合は対象 ID を照合する）。一方、`issue_triage × routine` はボード上の無修正採用が 100.0% でも、`failed_autonomy` が 1 件記録されているため自動で `🟢` から外れて `⚪` に留まっている（非コードのため撤回率欄も `0%` ではなく `n/a（非コード）` と明示される）。
- **使い方**: `pr_review × routine` の定型範囲だけを `profile.md`（または Claude Code の `autoMode` / `permissions`）で確認不要の自動進行に広げる。`issue_triage × routine` は委任を広げず、記録された自律失敗の原因を先に塞ぐ。

### 例 3：見送りが集中する通知源を確かめ、朝のボードのノイズを減らす

`yt.py retro insights` の「不要提案・見送り（ノイズ）の発生源分析」は、見送り 3 件以上（または見送り率 50% 以上かつ 2 件以上）の発生源を URL・チャンネル単位で抽出します。

```text
## 3. 不要提案・見送り（ノイズ）の発生源分析
- `slack:C01ALERTS`: 見送り 4/4 件（見送り率 100.0%）
```

- **分かること**: Slack チャンネル `C01ALERTS` 由来の 4 件すべてが見送り（`やらない`・`あとで`・`保留` 等）に分類されている。
- **使い方**: 該当項目の返事が一時保留ではなく恒久的な対応不要（`やらない`）であることを確認したうえで、`~/.config/your-turn/profile.md` の `- 連絡ツール:` から `C01ALERTS` を外すか自分宛てメンション時のみ収集する条件に絞る。

### 例 4：再発した文書ルールと、停止ゼロのフック・未使用権限を整理する

`yt.py retro insights` のセクション 4（`watch` 台帳）と `yt.py retro audit --since YYYY-MM-DD` で、導入後のガードレールと設定を点検します。

```text
## 4. ガードレール・文書ルール台帳と再発・廃止監視（active: 2 件）
- 🔴 `ddl-lock-doc`（DDL ロック確認の文書ルール / 2026-12-06 以降 / 置き場 `CLAUDE.md`）: **再発 1 件**（導入前ベースライン: 1 件 / 監視期間の通過判断: 1 件（対象一致 1 件））→ **2 回目到達：散文追記ではなくフィルタ・CI・検査へ押し下げ対象**
  - pr-acme-payments-45 (2026-12-08, `rejected`): 推奨 `マージする` → 返事 `やり直す` / `INDEX 作成の CONCURRENTLY 指定漏れ`
- ⚪ `staging-env-guard`（staging 環境変数フック / 2026-12-01 以降 / `staging-env-guard` / 置き場 `~/.claude/hooks/staging-env-guard.sh`）: 発火 0 件 → 不要化・廃止候補の点検対象
```

```text
# 振り返り棚卸し監査（2026-12-01、UTC+09:00）
- 集計期間: 2026-12-01 〜 2026-12-18（18 日間）

## 0 呼び出しの MCP サーバー
- `pagerduty` (0 calls)

## 未使用候補の permissions.allow ルール（読み取り専用・自動削除なし）
- `Bash(npm run db-seed *)`

## フック発火実績（stop-log / 発火数と廃止・見直し確認）
- `your-turn:board-guard`: 1 件の停止
- 期間内発火 0 件の個人フック（抑止中か不要化の点検候補）: `staging-env-guard`
```

- **分かること**: `CLAUDE.md` に置いた散文ルール `ddl-lock-doc` は、該当項目 `pr-acme-payments-45` の返事を見ると同じロック確認漏れで差し戻されており（`🔴` 2 回目到達）、文書だけでは防げていない。一方、個人フック `staging-env-guard` は 18 日間の停止ログ記録が 0 件であり（正常通過は `stop-log` に載らないため対象操作の有無もあわせて確認する）、MCP `pagerduty` と `Bash(npm run db-seed *)` の常時許可も 18 日間一度も使われていない。
- **使い方**: `ddl-lock-doc` は散文を書き足さず対象リポジトリの CI に移したうえで `CLAUDE.md` から削り、`yt.py retro watch close ddl-lock-doc --reason "acme/payments CI へ移行"` で閉じる。保護対象の環境やスクリプト自体が使われていないと確認できた `staging-env-guard.sh`・`pagerduty` MCP・不要な `permissions.allow` は設定から削除し、`yt.py retro watch close staging-env-guard --reason "staging 廃止に伴い撤去"` で台帳を閉じる。

## データの形

`retro summary --json` の出力:

```json
{
  "window": "前回以降（未集計・前回末尾 2026-12-09T01:00:00Z）",
  "total": 5,
  "withRecommendation": 4,
  "adopted": 3,
  "rejected": 1,
  "deferred": 0,
  "unresolvedChoice": 0,
  "noRecommendation": 0,
  "freeform": 1,
  "multiRoundBoardCount": 1,
  "nonBoard": {
    "total": 1,
    "agreed": 1,
    "failedAutonomy": 0,
    "otherDecision": 0,
    "items": [
      {
        "id": "rec-20261209-1",
        "kind": "agreed",
        "repliedAt": "2026-12-09T02:00:00Z",
        "domain": "design_policy",
        "stopReason": "policy",
        "title": "マイグレーションは CONCURRENTLY を必須にする",
        "note": "",
        "url": "https://github.com/acme/payments/issues/50",
        "source": "chat"
      }
    ]
  },
  "healthOk": true,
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

`decisions-YYYY-MM.jsonl` のボード回答 1 行（`outcome` は `adopted_clean`・`adopted_modified`・`rejected`・`deferred`・`unresolved_choice`・`no_recommendation`・`freeform` のいずれか）:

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

同一の `[.id, .repliedAt]` が複数行ある場合は最後の行が最新です（`Undo reply` で取り消された返事には `"undone": true` の行が追記されます）。生の履歴行を `jq` で確認するときは次のように畳み込みます（`yt.py retro` はこれに加えて同一質問への短時間の押し直しも統合します）。

```bash
# 推奨と違う選択肢を選んだ生のボード回答行を一覧する
jq -s -r 'group_by([.id, .repliedAt]) | map(last) | .[] | select(.undone != true and (.kind // "board_reply") == "board_reply" and .outcome == "rejected") | "\(.repliedAt) | \(.id) | \(.url // "") | 推奨:\(.recommended) -> 選択:\(.reply) \(.replyNote // "")"' \
  ~/.local/state/your-turn/decisions-*.jsonl
```
