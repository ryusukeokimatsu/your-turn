# YOUR TURN!!! ガイド：出力形式とデータの活用法

ボードで返した判断は、`Already done` / `済んだ` を除きローカルの JSONL（`~/.local/state/your-turn/decisions-YYYY-MM.jsonl`）に自動で追記されます。`/your-turn:retro` と `yt.py retro`（各スキルの役割は [スキル一覧](skills.md) を参照）を使えば、この判断履歴とセッションログから**「感覚でモヤッとしていた課題」を数字と根拠に変えて改善**できます。

作者環境での推奨採用率の実測データは [実測記事](https://zenn.dev/ryskokmt/articles/db91969413acf9) で公開しています。

---

## このデータで何ができるか（活用例）

### 例 1: 「AI の提案を毎回ひっくり返している領域」を特定する（`retro summary`）

ボード返事の履歴には「おすすめ」と「実際に選んだ答え」が記録されます。`yt.py retro summary` を叩くと、採用率と**非採用になった判断の一覧**がそのまま出ます。

```markdown
# 判断履歴サマリ（前回以降（未集計・前回末尾 2026-12-01T09:00:00Z））
- 判断件数: 18 件（おすすめ付き評価対象: 14 件 / 未解決選択肢: 0 件 / 推奨なし・報告: 0 件 / 見送り: 2 件 / 自由相談: 2 件）
- おすすめ付き: 14 件
- おすすめ採用: 11/14 件（78.6%）
- 非採用の内訳:
  - pr-acme-payments-42 (2026-12-03T10:15:00Z): おすすめ `マージする` → 選択 `人のレビューを頼む`
  - pr-acme-infra-19 (2026-12-05T14:30:00Z): おすすめ `マージする` → 選択 `人のレビューを頼む`
  - pr-acme-auth-07 (2026-12-07T11:05:00Z): おすすめ `マージする` → 選択 `人のレビューを頼む`
```

- **分かること**: 全体の採用率は 78.6% でも、非採用の 3 件すべてが「AI がマージ推し → 自分は人レビューに変更」に偏っている。該当 PR を見ると DB マイグレーションのロック確認や IAM 変更など、今の CI が緑でも人間が毎回同じ観点を目視して差し戻している急所が見えます。
- **打ち手**: おすすめ文言を変えるだけで終わらせず、機械判定できる確認（例: DB マイグレーションのロック危険を落とす CI 検査や dry-run）を対象リポジトリ側へ足し、push 時の CI で AI 自身が安全な形へ直してからボードに上げる流れを作ります。あわせて `yt.py retro watch add` で同種の差し戻しを監視し、導入後に聞き返しと手戻りが実際に減ったかを `retro insights` で確かめます。

---

### 例 2: 「OK したけど数日後に手戻りした」サイレント事故を捕まえる（`retro reversals`）

推奨どおり進めた判断でも、数日後に `git revert` や後続修正が起きることがあります。`yt.py retro reversals --repo /path/to/repo --json reversals.json`（`/your-turn:retro` 経由なら `--replies` / `--messages` も連携）を実行すると、判定ウィンドウ（既定 7 日）を過ぎた採用推奨から**事後の手戻り**を洗い出せます。

```markdown
# 採用率・撤回率の集計（基準日: 2026-12-09、判定ウィンドウ: 7 日）

- 総返事数: 24 件（推奨あり評価対象: 20 件 / 未解決選択肢: 0 件 / 推奨なし・報告: 0 件 / 見送り・不要提案: 2 件 [8.3%] / 自由相談: 2 件）
- 推奨採用（無修正 15 + 条件付き 1）: 16 件 / 推奨あり 20 件（採用率: 80.0%。※見送り 2 件・未解決 0 件は別集計）
- 判定ウィンドウ経過済みの採用: 12 件（うちコード検証可能: 10 件） / 期間未満: 4 件（うちコード早期検証対象: 3 件）
- 確定した撤回（revert）: 成熟 1/10 件（確定撤回率: 10.0%） + 早期確定（7日未満・検証対象 3 件中）: 0 件
- 人が確定する曖昧候補（修正コミット／後続発言）: 2 件
- 見送り・取り下げ変化候補（履歴上の要確認・非コード含む）: 1 件

## 確定した撤回
- `pr-acme-payments-38` (2026-12-01, merge): revert commit a1b2c3d4 (2026-12-03): Revert "migration change (#38)"

## 曖昧な撤回候補（retro の場で人が確定）
- `pr-acme-payments-41` (2026-12-02, merge): 後続修正コミット e5f6g7h8 (2026-12-04): fix: migration timeout (#41)
```

- **分かること**: コード検証可能な採用 10 件のうち、revert 確定 1 件と人が確認すべき曖昧候補 2 件が見つかった。
- **打ち手**: 該当コミットやスレッドを確認したうえで、`--cause pr-acme-payments-38=材料ミス --json reversals.json`（`判断ミス` / `材料ミス` / `状況変化` の 3 択）を付けて再実行すると原因が JSON に記録され、再発防止の急所が溜まっていきます。

<details>
<summary>計測範囲と判定の細かいルール（非コード案件・早期確定・計器異常）</summary>

- **コード変更（`merge` / `review`）**: `--repo`（複数指定可）や `--prs-json` から `git revert` / revert PR を確定撤回、後続 `fix` コミットを曖昧候補として検出します。7 日未満でも既に起きた revert は「早期確定（速報・分母外）」として並記します。検証ソース未指定時は `unknown`、成熟コード採用が 0 件のときは `-` になります。
- **非コード案件（Slack 投稿・方針決定・Issue 等）**: `git revert` に相当するハードシグナルが無いため、確定撤回は常時 `n/a（非コード）` と表示します（`0.0%` にはしません）。代わりに `--messages` の後続発言や判断履歴上の見送り・取り下げ変化を要確認候補として出します（`--messages` を省略した CLI 単体実行時はコード修正コミットと履歴変化のみ検出）。
- **バイアスと計器異常**: 見送り（`deferred`）・推奨なし報告（`no_recommendation`）・未解決選択肢（`unresolved_choice`）・自由相談（`freeform`）は採用率分母から除外して別集計します。構造化分母（総件数 − 自由相談 − 推奨なし報告）に対する未解決率が 5% を超えると、`summary`・`insights`・`reversals` すべての冒頭に `⚠️ 計器異常` を警告します。

</details>

---

### 例 3: 毎ターン文脈を食う「使っていない MCP・スキル・許可」を棚卸しする（`retro audit`）

使っていない MCP や許可ルールを残すと、毎セッションの初期コンテキストが重くなります。`yt.py retro audit --since YYYY-MM-DD --json` で、期間内に 1 度も呼ばれていない MCP・スキル・`permissions.allow` 候補を読み取り専用で列挙できます（必ず `--since` で直近期間を指定してください）。

```json
{
  "since": "2026-12-01",
  "observedFrom": "2026-12-01",
  "observedTo": "2026-12-09",
  "observedDays": 9,
  "configuredMcps": ["linear", "slack", "legacy-wiki"],
  "discoveredMcps": ["linear", "slack", "legacy-wiki"],
  "historicalOnlyMcps": [],
  "mcpCalls": {"linear": 18, "slack": 9, "legacy-wiki": 0},
  "unusedMcps": ["legacy-wiki"],
  "ownSkills": ["board", "work", "review", "retro", "help", "setup", "pair", "principles"],
  "unusedSkills": [],
  "unusedOnDemandSkills": ["help", "setup"],
  "staleAllowCandidates": ["Bash(old-deploy-script *)"],
  "unclassifiedAllowRules": ["Read(~/.claude/rules/**)"]
}
```

- **分かること**: `legacy-wiki` MCP が期間中 0 回、昔の `permissions.allow` ルールも未使用候補。
- **打ち手**: `retro audit` 自体は一切ファイルを消さないため、結果を見て納得した項目だけを安全に整理・削除できます（`setup`・`help` のような初回導入・非常駐スキルは `unusedOnDemandSkills`、過去ログのみの MCP は `historicalOnlyMcps` として参考分離されます）。

---

### 例 4: ルール変更やフック導入が「本当に効いたか」を前後比較する（`retro metrics`）

効果測定すると決めた変更をタスクの `waitFor` に計測日つきで登録しておき、計測日に `yt.py retro metrics --day YYYY-MM-DD` を導入前後で比べます（日によって稼働量が違うため、同程度の稼働日や複数日平均、および `要約回数` もあわせて比較します）。

| 指標（`retro metrics --day` の出力例） | 変更前（12/02） | 変更後（12/09） | 読み取れる変化 |
|---|---|---|---|
| 主セッションの 1 応答あたり文脈（セッション表） | 5.2万 | 2.9万 | サブエージェント委譲で 1 応答あたりの文脈負荷が減少 |
| メッセージ 1 件あたりの読み直し | 4.8万 | 2.6万 | 件数の増減をならしても読み直しコストが低下 |
| 「答えた」1 回あたりの応答数 | 9.0 | 4.5 | 手順の見直しで 1 回のやり取りが手早く完了 |
| 窓口のツール呼び出し（1 メッセージあたり） | Bash 4.20 / Artifact 2.50 | Bash 1.80 / Artifact 1.20 | サブエージェント委譲と batch 集約で呼び出しが削減 |

- **分かること**: 効いた改善は残し、数字が動かなかった過剰な制約は潔く削る判断ができます。

---

### 例 5: 個人ログをきっかけにチームの CI・`CODEOWNERS`・`CLAUDE.md` へ昇格 PR を出す

個人の `profile.md` に 1 行足すだけではチーム全員や CI に効きません。例 1・例 2 で見つけた特定リポジトリの差し戻しや revert 事実を起点に、チーム共通の仕組みへ昇格する PR を上げます。

1. **対象リポジトリの事実を拾う**: `yt.py retro reversals --repo /path/to/acme-payments` で対象リポの revert 事実（7 日未満の早期確定も含む）を特定し、必要に応じて下の `jq` で URL ごとの非採用・軌道修正を抽出する。
2. **強い仕組みから順に昇格する**: まず CI チェックや `.github/CODEOWNERS` に落とし、機械化できない判断境界だけを `CLAUDE.md` / `AGENTS.md` に書く。
3. **導入後の効果を確かめて個人設定から引く**: 昇格時に `yt.py retro watch add` で再発監視を入れておき、数日後の `retro insights` で再発 0 件（十分な通過母数あり）を確認できたら `watch close` し、不要になった仮置きルールを自分の `profile.md` から消す。

> [!NOTE]
> 生の `decisions-*.jsonl` や会話ログには他案件が混ざるためコミットせず、PR 本文には対象リポジトリの具体的な PR / revert 事実と抽出結果だけを貼ります。

```markdown
### 背景・根拠
- 対象リポジトリ / 期間: `acme/payments` / 2026-12-01..2026-12-09
- 該当 PR / 事実（主根拠）:
  - `#38` (revert commit `a1b2c3d4`): マイグレーション dry-run 未確認のままマージされ 2 日後に revert（原因分類: `材料ミス`）
  - `#42`: DB マイグレーション変更に対し人レビューへ差し戻し
- 補足（`retro reversals --repo /path/to/acme-payments`）: 該当リポのコード検証可能採用のうち revert 確定 1 件
- 変更内容: CI に dry-run 必須チェックと `CODEOWNERS` を追加し、`CLAUDE.md` に自動承認外の範囲を明記
```

---

### 補足: `decisions-*.jsonl` を `jq` で直接集計する

履歴は標準 JSONL なので、ターミナルから `jq` で自由に集計できます。

```bash
# 指定した月のおすすめ採用数・採用率（%）と未解決・推奨なし件数を出す（reconcile 追記分は同一 id+repliedAt の最新行へ畳み込む）
jq -s 'group_by([.id, .repliedAt]) | map(last) | {
  evaluated: (map(select(.outcome == "adopted_clean" or .outcome == "adopted_modified" or .outcome == "rejected")) | length),
  adopted: (map(select(.outcome == "adopted_clean" or .outcome == "adopted_modified")) | length),
  unresolved: (map(select(.outcome == "unresolved_choice")) | length),
  noRecommendation: (map(select(.outcome == "no_recommendation")) | length)
} | . + {adoptionRatePct: (if .evaluated > 0 then ((.adopted * 1000 / .evaluated | round) / 10) else null end)}' \
  ~/.local/state/your-turn/decisions-2026-12.jsonl

# おすすめと違う答えを選んだ案件（見送り除く）＋URL・補足メモを一覧する（最新行へ畳み込み済み）
jq -s -r 'group_by([.id, .repliedAt]) | map(last) | .[] | select(.outcome == "rejected") | "\(.repliedAt) | \(.id) | \(.url // "") | \(.title) | 推奨:\(.recommended) -> 選択:\(.reply) \(.replyNote // "")"' \
  ~/.local/state/your-turn/decisions-*.jsonl
```

---

## コマンド早見表

| 場面 | コマンド | 出力と次にすること |
|---|---|---|
| **1. 判断履歴を自動保存する** | `yt.py board pending` / `writes`（手動は `retro sync-decisions`） | `~/.local/state/your-turn/decisions-YYYY-MM.jsonl` に自動追記。普段は手で叩く必要なし |
| **2. 採用率と育成インサイト・再発監視を見る** | `yt.py retro summary [--update-cursor]` / `yt.py retro insights [--since YYYY-MM-DD] [--strict]` / `yt.py retro watch add\|list\|close` | 未集計の採用率・非採用一覧、4 象限・委譲マップ（🟢委譲候補 / 🔴人間維持 / ⚪蓄積中 / 🟡要仕組み化）・不要提案の発生源・文書ルール導入後の再発監視を出す（未集計が既定 20 件かつ 14 日経過で朝報告に 1 行案内） |
| **3. 採用後の手戻り（撤回）を測る** | `yt.py retro reversals --repo <path> [--messages <jsonl>] --json <out.json>` | コード変更の確定撤回率・早期確定と、人が確認すべき曖昧候補を出す。`--cause <ID>=<原因>` で原因分類を記録 |
| **4. 未使用 MCP・スキル・許可を棚卸し** | `yt.py retro audit --since YYYY-MM-DD` | 期間内 0 回の MCP・未使用スキル・古い `permissions.allow` 候補を読み取り専用で一覧 |
| **5. 仕組み変更の前後の負荷を比べる** | `yt.py retro metrics --day YYYY-MM-DD [--strict-cost]` | 窓口の読み直しトークン・応答数・ツール呼び出し回数とコスト警告を日単位で出力 |

---

## スキーマ・詳細出力リファレンス（折りたたみ）

<details>
<summary><code>decisions-YYYY-MM.jsonl</code> と <code>retro-state.json</code> のスキーマ</summary>

`yt.py board pending|writes` 実行時に `~/.local/state/your-turn/decisions-YYYY-MM.jsonl` へ 1 行 1 JSON で追記され、`yt.py retro summary --update-cursor` 実行時に `~/.local/state/your-turn/retro-state.json` の集計カーソルが更新されます（`last_nudged_at` は `yt.py retro nudge --record` で記録）。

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

```json
{
  "last_retro_at": "2026-12-09T01:00:00Z",
  "last_run_at": "2026-12-09T02:00:00Z",
  "last_nudged_at": "2026-12-09T02:00:00Z",
  "summarized_keys": ["pr-acme-payments-42\u00002026-12-09T01:00:00Z"],
  "watches": [{"id": "db-mig", "label": "DBロック差し戻し", "since": "2026-12-10T00:00:00Z", "match": "マイグレーション", "domain": "pr_merge", "seedId": "pr-acme-payments-42", "status": "active", "closedAt": "", "closedReason": ""}]
}
```

</details>

<details>
<summary><code>yt.py retro summary --json</code> の JSON 出力形式</summary>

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

</details>

<details>
<summary><code>yt.py retro insights</code> の出力形式と分類基準</summary>

総件数から自由相談（`freeform`）と推奨なし報告（`no_recommendation`）を除いた**構造化分母**で計器健全性（未解決選択肢 5% 超で `⚠️ 計器異常`、`--strict` で終了コード 1）を判定し、4 象限アウトカム（`adopted_clean` / `adopted_modified` / `rejected` / `deferred`）の割合は**評価分母**（4 象限の合計）で算出します。委譲マップの責任軸は排他 3 分類（🟢 `routine` 限定かつ評価 10 件以上かつ無修正採用 90% 超 / 🔴 停止下限＝`routine` 以外すべてまたは摩擦 30% 以上 / ⚪ データ蓄積中）、別軸で 🟡 要仕組み化・較正候補（代表例を最大 2 件抜粋）と再発監視（`⏳` 未観測 / `🟡` 初回発生・補足一致 / `🔴` 2 回目到達 / `✅` 通過あり・再発 0 件）を出します。

```markdown
# 判断育成インサイト（対象: 20 件 / 構造化分母: 18 件 / 評価分母: 18 件）

- 計器健全性: OK（未解決選択肢 0 件 / 0.0%）
- 軌道修正・非採用・補足メモ付き: 4 件（条件付き採用 1 + 別案 2 + その他補足メモ付き 1）

## 1. 4 象限アウトカム（判断の質 / 分母: 評価対象＋見送り 18 件）
- 無修正採用 (`adopted_clean`): 11 件（61.1%）
- 条件付き採用 (`adopted_modified`): 1 件（5.6%）
- 別案選択 (`rejected`): 2 件（11.1%）
- 見送り・やらない (`deferred`): 4 件（22.2%）
- 未解決選択肢 (`unresolved_choice`): 0 件 / 推奨なし・報告 (`no_recommendation`): 0 件 / 自由相談 (`freeform`): 2 件
- 期間トレンド（直近 7 日 vs 前 7 日）: 比較対象の前期間データなし

## 2. 委譲マップ（domain × stopReason / 責任軸は排他 3 分類・漏れなし）
### 🟢 AI 委譲候補（routine 限定・評価 10 件以上・見送り含む無修正採用 > 90%。確定撤回 0 件は retro reversals で別途確認）
- （該当なし）
### 🔴 人間が握るべき領域（停止下限＝routine 以外すべて、または摩擦 30% 以上）
- `external_post × external`: 評価 5 件（無修正 20.0% / 修正・非採用 0 件 / 見送り 4 件）
### ⚪ データ蓄積・様子見（routine で委譲基準未達）
- `pr_review × routine`: 評価 4 件（無修正 100.0% / 修正・非採用 0 件 / 見送り 0 件）
### 🟡 要仕組み化・較正（別軸のアクション候補：修正・非採用 2 件以上、または見送り 3 件以上）
- `external_post × external`: 修正/非採用 0 件・見送り 4 件（評価 5 件） [🔴判断は人間維持・前段のフィルタ/材料集めを仕組み化]
  - slack-C123-001 (deferred): `やらない`

## 3. 不要提案・見送り（ノイズ）の発生源分析
※表示条件: 見送り 3 件以上、または見送り率 50% 以上かつ 2 件以上の発生源
- `slack:C123`: 見送り 4/4 件（見送り率 100.0%）

## 4. 文書ルール再発監視（active: 1 件 / ボード判断対象）
- ✅ `db-mig`（DBロック差し戻し / 2026-12-10 以降）: 再発 0 件（導入前ベースライン: 1 件 / 監視期間の通過判断: 3 件（対象一致 1 件））
```

</details>

<details>
<summary><code>yt.py retro metrics</code> の出力形式（抜粋）</summary>

```markdown
# 物差し（YYYY-MM-DD、UTC+09:00）

- 1 日の読み直しの合計: 12.3万トークン（応答 25 回。本体: 窓口 12 回・他セッション 3 回 / サブエージェント 10 回）
- うち窓口: 4.5万トークン（36%）
- サブエージェントの応答: 10 回（うち sonnet・haiku 80%）

## 窓口

| セッション | 応答 | 1 応答あたりの文脈 | 初回応答の文脈 | 最大の文脈 | 要約回数 |
|---|---|---|---|---|---|
| 1234abcd | 12 | 3.5万 | 1.2万 | 6.0万 | 0 |

- 窓口に届いたメッセージ 1 件あたりの読み直し: ...トークン
- 「答えた」1 回あたりの応答数: ...

## 窓口の文脈の増え方（1 回あたり）
- 窓口のツール呼び出し（1 メッセージあたり）: Bash 1.50 回（計 12 回）・Artifact 1.00 回（計 8 回）

## コスト予算警告（予算超過時のみ表示）
```

</details>

<details>
<summary><code>calibration-digest.json</code> の入力スキーマ（旧版互換 <code>--digest</code> 用）</summary>

旧版で出力済みのファイルを `yt.py retro collect` / `yt.py retro reversals` の `--digest` オプションで読み戻す際に参照する入力スキーマです（現行版では生成・更新しません）。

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

</details>
