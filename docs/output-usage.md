# YOUR TURN!!! 詳細ガイド：出力形式とデータの活用法

`yt.py board pending` / `writes` を通したボード返事は、すべてではないものの `Already done` / `済んだ` を除いてローカルの JSONL（`~/.local/state/your-turn/decisions-YYYY-MM.jsonl`）に追記専用で自動保存されます。`/your-turn:retro` と統合 CLI `yt.py retro`（各スキルの役割は [スキル一覧](skills.md) を参照）を使えば、この判断履歴とセッションログを突き合わせて**「感覚でモヤッとしていた課題」を数字と根拠に変えて改善**できます。

作者環境での推奨採用率の実測データは [実測記事](https://zenn.dev/ryskokmt/articles/db91969413acf9) が公開しています。

## このデータで何ができるか（具体的な活用例）

### 例 1: 「AI の提案を毎回ひっくり返している領域」を数値で特定する（`retro summary`）

ボード返事の履歴には「おすすめ」と「あなたが実際に選んだ答え」が記録されます。`yt.py retro summary` を叩くと、前回以降の採用率だけでなく**非採用になった判断の一覧**がそのまま出ます。

```markdown
# 判断履歴サマリ（前回以降（未集計・前回末尾 2026-12-01T09:00:00Z））
- 判断件数: 18 件
- おすすめ付き: 14 件
- おすすめ採用: 11/14 件（78.6%）
- 非採用の内訳:
  - pr-acme-payments-42 (2026-12-03T10:15:00Z): おすすめ `マージする` → 選択 `人のレビューを頼む`
  - pr-acme-infra-19 (2026-12-05T14:30:00Z): おすすめ `マージする` → 選択 `人のレビューを頼む`
  - pr-acme-auth-07 (2026-12-07T11:05:00Z): おすすめ `マージする` → 選択 `人のレビューを頼む`
```

- **ここで分かること**: 全体の採用率は 78.6% でも、**非採用の 3 件すべてが「AI がマージ推し → 自分は人レビューに変更」**に偏っている。該当 3 件の PR を確認すると DB マイグレーションや IAM まわりなど本番影響が大きい変更に集中していた、といった傾向が見えてきます。
- **打ち手**: `profile.md`（または対象リポジトリのルール）に「課金・IAM・マイグレーション変更の PR はマージをおすすめしない」と 1 行足す。以降は最初から人レビュー推しで上がるようになり、迷いと差し戻しが減ります。

### 例 2: 「あのとき OK したけど数日後に手戻りした」サイレント事故を捕まえる（`retro reversals`）

ボードで推奨どおり進めた判断でも、数日後に `git revert` や後続対応が発生することがあります。`/your-turn:retro` が集めた返事履歴・発言ファイル（JSONL）と対象リポジトリを渡して `yt.py retro reversals --replies replies.jsonl --messages messages.jsonl --repo /path/to/repo --json reversals.json` を実行すると、判定ウィンドウ（既定 7 日）を過ぎた採用推奨から**事後の手戻り**を洗い出せます。

```markdown
# 採用率・撤回率の集計（基準日: 2026-12-09、判定ウィンドウ: 7 日）

- 総返事数: 24 件（推奨あり: 20 件）
- 推奨そのまま採用: 16 件（採用率: 80.0%）
- 判定ウィンドウ経過済みの採用: 12 件（期間未満のため分母除外: 4 件）
- 確定した撤回（revert）: 1 件（確定撤回率: 8.3%）
- 人が確定する曖昧候補（修正コミット／後続発言）: 2 件
```

- **ここで分かること**: 採用した 12 件のうち、revert 確定 1 件と、人が確認すべき曖昧候補（修正コミットまたは対象への後続発言）2 件が見つかった。人が該当コミットやスレッドを確認したうえで `--cause <項目ID>=材料ミス --json reversals.json`（原因は `判断ミス` / `材料ミス` / `状況変化` の 3 択）を付けて再実行すると JSON 内に `cause` が記録され、「ボードに出す前のテスト結果の集め方が足りない（材料ミス）」といった再発防止の急所が溜まっていきます。

### 例 3: 毎ターン文脈を食う「使っていない MCP・スキル・許可」を安全に棚卸しする（`retro audit`）

MCP サーバーやルールを増やし続けると、使っていないツール定義だけで毎セッション初期コンテキストが重くなります。`yt.py retro audit --since 2026-12-01 --json` は設定ファイルやセッションログ（`~/.claude/projects/`）・呼び出し履歴から検出した MCP サーバー一覧（`discoveredMcps`）と期間内の呼び出し回数（`mcpCalls`）、および観測呼び出し 0 回の名前（`unusedMcps`）を読み取り専用で列挙します（現在の MCP 接続状態自体は確認しません）。

```json
{
  "since": "2026-12-01",
  "discoveredMcps": ["linear", "slack", "legacy-wiki"],
  "mcpCalls": {"linear": 18, "slack": 9, "legacy-wiki": 0},
  "unusedMcps": ["legacy-wiki"],
  "ownSkills": ["board", "work", "review", "retro", "help", "setup", "pair", "principles"],
  "unusedSkills": [],
  "staleAllowCandidates": ["Bash(old-deploy-script *)"],
  "unclassifiedAllowRules": ["Read(~/.claude/rules/**)"]
}
```

- **ここで分かること**: `legacy-wiki` MCP が期間中 0 回、昔の `permissions.allow` ルールも未使用候補。`retro audit` 自体は一切ファイルを消さないため、この結果を根拠にして納得した項目だけを安全に整理・削除できます。

### 例 4: ルール変更やフック導入が「本当に効いたか」を前後比較で証明する（`retro metrics`）

「この改善を足したら本当に窓口セッションが軽くなったのか？」を勘ではなくトークン数と応答数で測れます。効果測定すると決めた修正をボードやタスクの `waitFor` に登録しておき、計測日になったら `yt.py retro metrics --day YYYY-MM-DD` を導入前後で比べます（日付指定時はその日の応答に基づく指標で比較します）。

| 指標（`retro metrics --day` の出力例） | 変更前（12/02） | 変更後（12/09） | 読み取れる変化 |
|---|---|---|---|
| 窓口の 1 応答あたり文脈 | 5.2万 | 2.9万 | サブエージェント委譲で 1 応答あたりの文脈負荷が減少 |
| メッセージ 1 件あたりの読み直し | 4.8万 | 2.6万 | 件数の増減をならしても読み直しコストが低下 |
| 「答えた」1 回あたりの応答数 | 9.0 | 4.5 | 手順の見直しで 1 回のやり取りが手早く完了 |

- **ここで分かること**: 効いた改善は残し、数字が動かなかった過剰な制約は潔く削る判断ができます。

### 例 5: 個人ログを根拠にチームの CI・`CODEOWNERS`・`CLAUDE.md` へ昇格 PR を出し、個人設定から引く

例 1 のように個人の `profile.md` に 1 行足す方法は手早い反面、チーム全員・CI・別エージェントには効かず、同じ事故が別の PR でも起きます。そこで例 1・例 2 の続編として、溜まった「マージ推奨 3 件すべてを人レビューへ差し戻した（例 1 の非採用 3 件：DB マイグレーション／IAM 変更）」「テスト未実行の `材料ミス` で revert 1 件 / 12 件（例 2 の確定撤回率 8.3%）」という定量データを根拠にして、対象リポジトリのチーム共通ルール・機械検査へ昇格する PR を上げます。

1. **昇格先を選ぶ（強い順に落とす）**: プラグイン固有ファイルではなく、チーム全員と CI に効く場所へ移す（例: **① CI でマイグレーションの dry-run 検査を必須化 ＋ `.github/CODEOWNERS` 指定 → ② 機械化できない判断境界だけ `CLAUDE.md` / `AGENTS.md` へ追記**）。
2. **個人設定から引く**: 昇格 PR がマージされたら、自分の `profile.md` に仮置きしていた 1 行を消して重複と陳腐化を防ぎます。

> [!NOTE]
> 生の `~/.local/state/your-turn/decisions-*.jsonl` や会話ログには他案件の情報が混ざるため、対象リポジトリへコミットせず、PR 本文には集計値だけを貼ります。

```markdown
### 根拠データ（your-turn retro 集計）
- 対象期間 / 判断件数: 2026-12-01..2026-12-15（例 2 の 24 件）
- 非採用の偏り: DB マイグレーション／IAM 関連の PR で推奨「マージする」を 3 件すべて差し戻し（人レビューを選択）
- 事後手戻り（`retro reversals`）: revert 確定 1 件 / 12 件（確定撤回率 8.3%、原因分類: `材料ミス` — マイグレーション dry-run 未確認）
- 変更内容: CI に dry-run 必須チェックと `CODEOWNERS` を追加し、`CLAUDE.md` に自動承認外の範囲を明記
```

### 補足: 手元の `decisions-*.jsonl` を `jq` でそのまま集計する

履歴は vendor lock-in のない標準 JSONL なので、外部ツール無しで手元のターミナルから自在に集計できます。

```bash
# 月別のおすすめ採用数と採用率（%）を出す
jq -s 'map(select(.recommended != "")) | {total: length, adopted: (map(select(.adopted)) | length)} | . + {adoptionRatePct: (if .total > 0 then ((.adopted * 1000 / .total | round) / 10) else null end)}' \
  ~/.local/state/your-turn/decisions-2026-12.jsonl

# おすすめと違う答えを選んだ案件＋補足メモだけを一覧する
jq -r 'select(.recommended != "" and .adopted == false) | "\(.repliedAt) | \(.title) | 推奨:\(.recommended) -> 選択:\(.reply) \(.replyNote)"' \
  ~/.local/state/your-turn/decisions-*.jsonl
```

## 使い方（いつ・どう出力し、どう読むか）

| 場面 | 実行するコマンド | 出力と読み方（次にすること） |
|---|---|---|
| **1. ボード返事の判断履歴を自動保存する** | `yt.py board pending --board <board-dir>` / `writes --board <board-dir> --changes <changes.json>`（または手動で `yt.py retro sync-decisions --board <board-dir>`。`<board-dir>` はボード書き出しディレクトリ） | `~/.local/state/your-turn/decisions-YYYY-MM.jsonl` に「おすすめ・選択・採用有無」が自動追記されます（`Already done` / `済んだ` は除外）。日常運用では手で叩く必要はありません |
| **2. `/retro` で未集計の採用率と育成インサイトを見る** | `yt.py retro summary`（計測確定後に `--update-cursor`） / `yt.py retro insights [--since YYYY-MM-DD] [--strict]` | `summary` は未集計の判断件数・採用率・非採用一覧を出します。`insights` は 4 象限アウトカム（無修正採用・条件付き採用・別案選択・見送り）・期間トレンド・`domain × stopReason` の委譲マップ（AI 委譲候補／要仕組み化／人間が握る領域）・計器健全性チェック（未解決選択肢 5% 超で警告、`--strict` で終了コード 1）を出します。なお未集計の判断が閾値に達すると（既定: 20 件かつ 14 日経過）、朝のボード更新報告に案内が 1 行添えられます（ボード TODO は作らず、`profile.md` で調整・無効化できます） |
| **3. 推奨採用後の手戻り（撤回）を測る** | `yt.py retro reversals [--replies <replies.jsonl>] [--since YYYY-MM-DD] [--messages <messages.jsonl>] --repo <path> --json <reversals.json>` | 判定ウィンドウ（既定 7 日）を過ぎた採用推奨のうち、Git の revert 等で確定した撤回率と、人が確認すべき曖昧候補を出します（`--replies` 省略時は `decisions-*.jsonl` を直接読み込みます）。曖昧候補を人が確定し、`--cause <ID>=<原因>`（`判断ミス` / `材料ミス` / `状況変化`）と `--json <reversals.json>` を付けて再実行すると原因が JSON に記録されます |
| **4. 未使用の MCP・スキル・許可を棚卸しする** | `yt.py retro audit --since YYYY-MM-DD` | 検出された MCP のうち期間内に呼び出し 0 回の名前・未使用の同梱スキル・未使用候補の `permissions.allow` を読み取り専用で一覧表示します（自動削除はしません） |
| **5. 仕組み変更の前後の負荷を比べる** | `yt.py retro metrics --day YYYY-MM-DD [--strict-cost]` | 窓口セッションの読み直しトークン・応答数・文脈増加・窓口 `Bash`/`Artifact` 呼び出し回数とコスト予算警告を日単位で出し、`waitFor` に計測日を書いた直しの導入前後の比較に使います |

## `decisions-YYYY-MM.jsonl` と `retro-state.json` のスキーマ

`yt.py board pending|writes` 実行時に `~/.local/state/your-turn/decisions-YYYY-MM.jsonl` へ 1 行 1 JSON で追記され、`yt.py retro summary --update-cursor` 実行時に `~/.local/state/your-turn/retro-state.json` の集計カーソルが更新されます（`last_nudged_at` は `yt.py retro nudge --record` で案内を出したときに記録されます）。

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
