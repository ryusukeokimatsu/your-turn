# YOUR TURN!!! 詳細ガイド：出力形式とデータの活用法

`yt.py board pending` / `writes` を通したボード返事は、すべてではないものの `Already done` / `済んだ` を除いてローカルの JSONL（`~/.local/state/your-turn/decisions-YYYY-MM.jsonl`）に追記専用で自動保存されます。`/your-turn:retro` と統合 CLI `yt.py retro`（各スキルの役割は [スキル一覧](skills.md) を参照）を使えば、この判断履歴とセッションログを突き合わせて**「感覚でモヤッとしていた課題」を数字と根拠に変えて改善**できます。

作者環境での推奨採用率の実測データは [実測記事](https://zenn.dev/ryskokmt/articles/db91969413acf9) が公開しています。

## このデータで何ができるか（具体的な活用例）

### 例 1: 「AI の提案を毎回ひっくり返している領域」を数値で特定する（`retro summary`）

ボード返事の履歴には「おすすめ」と「あなたが実際に選んだ答え」が記録されます。`yt.py retro summary` を叩くと、前回以降の採用率だけでなく**非採用になった判断の一覧**がそのまま出ます（構造化分母［総判断件数から自由相談 `freeform` を除いた件数］に対する未解決選択肢 `unresolved_choice` の割合が 5% を超える場合は、`summary`・`insights`・`reversals` すべてで冒頭に `⚠️ 計器異常` を警告し、旧スキーマ履歴が混ざる場合はその内訳件数も併記します。`repliedAt` は ISO 8601 形式［秒またはミリ秒精度］で表示されます）。

```markdown
# 判断履歴サマリ（前回以降（未集計・前回末尾 2026-12-01T09:00:00Z））
- 判断件数: 18 件（おすすめ付き評価対象: 14 件 / 未解決選択肢: 0 件 / 見送り: 2 件 / 自由相談: 2 件）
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

ボードで推奨どおり進めた判断でも、数日後に `git revert` や後続対応が発生することがあります。`/your-turn:retro` が集めた返事履歴・発言ファイル（JSONL）と対象リポジトリを渡して `yt.py retro reversals --replies replies.jsonl --messages messages.jsonl --repo /path/to/repo --json reversals.json` を実行すると、判定ウィンドウ（既定 7 日）を過ぎた採用推奨から**事後の手戻り**を洗い出せます（`--replies` 省略時は `decisions-*.jsonl` を直接読み込みます。なお `--messages` を省略して CLI 単体実行した場合は、後続発言による曖昧候補は走査されず、コードの修正コミットと履歴上の見送り変化のみが検出されます）。

- **計測できる範囲と限界**:
  - **コード変更（`merge` / `review`）**: `--repo`（複数指定可）や `--prs-json` の `git revert` / revert PR を確定撤回（分母は検証ソースありかつ対象紐付け済みのコード案件のみ。`--repo` に渡していない別リポジトリの PR は検証対象外となり、成熟 0 件のときは `-`、検証ソース未指定のときは `unknown`）、後続 `fix` コミットを曖昧候補として検出します。7 日未満でも既に起きた revert は「早期確定（速報・分母外）」として早期検証対象件数とともに件数サマリに並記します。
  - **非コード案件（Slack 投稿・方針決定・Issue 等）**: `git revert` に相当するハードシグナルが構造的に存在しないため、確定撤回は常時 `n/a（非コード）` と表示し、`0.0%` とは出しません。代わりに `--messages` の後続発言、および判断履歴上の見送り・取り下げへの変化（同一 ID、または同一 URL でウィンドウ内）を「曖昧候補」「見送り・取り下げ変化候補（要確認）」として出し、人が手戻りかどうかを判定します。
  - **バイアス・計器異常の明示**: サバイバーシップ・バイアスを防ぐため、`deferred`（見送り・不要提案。推奨が付いていた場合も `うち推奨付き N 件` として採用率の分母「推奨あり評価対象」から除外し別集計）と `unresolved_choice`（未解決選択肢）を完全排他で並記し、構造化分母（総件数 − 自由相談）に対する未解決率が 5% を超える場合は `insights`・`summary` と同様に `⚠️ 計器異常` を警告します（出題スナップショット導入前の旧スキーマ履歴で推奨が特定できない行は `unresolved_choice` として採用率・撤回率の母数から除外され内訳件数を表示します。そのため、確定撤回率の成熟母数が本格的に貯まるのはスナップショット導入から判定ウィンドウ［既定 7 日］経過後になります）。

```markdown
# 採用率・撤回率の集計（基準日: 2026-12-09、判定ウィンドウ: 7 日）

- 総返事数: 24 件（推奨あり評価対象: 20 件 / 未解決選択肢: 0 件 / 見送り・不要提案: 2 件 [8.3%] / 自由相談: 2 件）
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

- **ここで分かること**: コード検証可能な採用 10 件のうち、revert 確定 1 件（`pr-acme-payments-38`）と、人が確認すべき曖昧候補 2 件、履歴上の見送り・取り下げ変化候補 1 件が見つかった。末尾の個別セクション（または `--json` 出力）に出る項目 ID を確認したうえで、人が該当コミットやスレッドを見て `--cause pr-acme-payments-38=材料ミス --json reversals.json`（原因は `判断ミス` / `材料ミス` / `状況変化` の 3 択）を付けて再実行すると JSON 内に `cause` が記録され、「ボードに出す前のテスト結果の集め方が足りない（材料ミス）」といった再発防止の急所が溜まっていきます。

### 例 3: 毎ターン文脈を食う「使っていない MCP・スキル・許可」を安全に棚卸しする（`retro audit`）

MCP サーバーやルールを増やし続けると、使っていないツール定義だけで毎セッション初期コンテキストが重くなります。`yt.py retro audit --since 2026-12-01 --json` は設定ファイル定義（`configuredMcps`）および期間内セッションログから検出した MCP サーバー一覧（`discoveredMcps`）と期間内の呼び出し回数（`mcpCalls`）、および観測呼び出し 0 回の名前（`unusedMcps`）を読み取り専用で列挙します（現在の MCP 接続状態自体は確認しません。`--since` より前の過去ログにしか登場しない削除済み・別プロジェクト用の MCP は `historicalOnlyMcps` として参考分離します）。また `setup`・`help` のような初回導入・非常駐スキルは日常運用スキル（`unusedSkills`）とは分けて `unusedOnDemandSkills`（期間内 0 uses のもののみ）として参考表示します。`--since` を省略すると全期間を走査するため、過去一度でも使ったツールが未使用に出にくくなるうえ、過去の削除済み・一時 UUID MCP もすべて `discoveredMcps` に合算されます。直近の棚卸しでは必ず `--since YYYY-MM-DD` で期間を指定してください（出力ヘッダに実際の走査期間が表示されます）。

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

- **ここで分かること**: `legacy-wiki` MCP が期間中 0 回、昔の `permissions.allow` ルールも未使用候補。`retro audit` 自体は一切ファイルを消さないため、この結果を根拠にして納得した項目だけを安全に整理・削除できます。

### 例 4: ルール変更やフック導入が「本当に効いたか」を前後比較で証明する（`retro metrics`）

「この改善を足したら本当に窓口セッションが軽くなったのか？」を勘ではなくトークン数と応答数で測れます。効果測定すると決めた修正をボードやタスクの `waitFor` に登録しておき、計測日になったら `yt.py retro metrics --day YYYY-MM-DD` を導入前後で比べます（日付指定時はその日の応答に基づく指標で比較します。日によってメッセージ件数や回の種類・要約回数が変わるため、同程度の稼働日または複数日平均で比較してください。窓口セッションが複数行出る日は応答数最多の主セッション行を見るか、日全体の指標である「メッセージ 1 件あたりの読み直し」を主軸に比べます。また自動要約が多く走った日は見かけの「1 応答あたり文脈」が小さく出るため、`要約回数` 列もあわせて確認してください。下の表は小規模な日の例示であり、実運用ではセッション長や並列件数に応じて数十万〜数億トークン規模になります）。

| 指標（`retro metrics --day` の出力例） | 変更前（12/02） | 変更後（12/09） | 読み取れる変化 |
|---|---|---|---|
| 主セッションの 1 応答あたり文脈（セッション表） | 5.2万 | 2.9万 | サブエージェント委譲で 1 応答あたりの文脈負荷が減少 |
| メッセージ 1 件あたりの読み直し | 4.8万 | 2.6万 | 件数の増減をならしても読み直しコストが低下 |
| 「答えた」1 回あたりの応答数 | 9.0 | 4.5 | 手順の見直しで 1 回のやり取りが手早く完了 |
| 窓口のツール呼び出し（1 メッセージあたり） | Bash 4.20 / Artifact 2.50 | Bash 1.80 / Artifact 1.20 | サブエージェント委譲と batch 集約で窓口ツール呼び出しが削減 |

- **ここで分かること**: 効いた改善は残し、数字が動かなかった過剰な制約は潔く削る判断ができます。

### 例 5: 個人ログをきっかけにチームの CI・`CODEOWNERS`・`CLAUDE.md` へ昇格 PR を出し、個人設定から引く

例 1 のように個人の `profile.md` に 1 行足す方法は手早い反面、チーム全員・CI・別エージェントには効かず、同じ事故が別の PR でも起きます。そこで例 1・例 2 の続編として、対象リポジトリ（例: `acme/payments`）に絞った差し戻し履歴と revert 事実を整理し、対象リポジトリのチーム共通ルール・機械検査へ昇格する PR を上げます。

- **対象リポジトリへの絞り込み方**: `retro summary` にはリポジトリ絞り込みオプションが無く、非採用一覧に出るのは別案選択（`rejected`）のみで URL も含まれないため、簡易確認には `yt.py retro summary --since YYYY-MM-DD` の ID から該当 PR を拾い、URL での確実なリポジトリ絞り込みや条件付き採用（`adopted_modified`）の軌道修正まで拾う場合は補足の `jq` に `select((.url // "") | startswith("https://github.com/acme/payments/"))`（および `.outcome == "rejected" or .outcome == "adopted_modified"`）を足して抽出します。`retro reversals --repo /path/to/acme-payments` を対象リポジトリ単独で実行すると、そのリポジトリに紐づくコード検証可能件数・早期確定・revert コミットが特定できます（※全体の総返事数・採用率は全案件合算のまま出るため、対象リポジトリ単独の数字として使えるのはコード検証可能件数と revert 件数のみです）。なお本番影響の大きい revert や差し戻しは、7 日経過（成熟撤回率の確定）を待たず「早期確定」（該当があれば標準出力の `## 早期確定した撤回` セクションおよび `--json` の `earlyConfirmedReversals` に項目 ID・revert コミットが出る）や差し戻し発生時点で昇格 PR を出して構いません。
- **PR 本文での見せ方**: チームメンバーは個人の `your-turn` ログを直接見られないため、ツール出力で特定した該当 PR 番号・revert コミットを起点に**人が該当 PR や CI ログを確認して具体的事実（例: dry-run 未確認）を言語化**し、個人集計値は課題に気づいた補足として添えます。なお `⚠️ 計器異常` が出る期間（旧スキーマや `unresolved_choice` を含む期間）は未解決行が非採用抽出からも `reversals` の検証母数からも除外されるため、PR 本文に補足集計値を載せる場合はスナップショット導入後の健全な期間に絞るか、集計値は載せず個別 PR・revert の事実のみを根拠にします。

1. **昇格先を選ぶ（強い順に落とす）**: プラグイン固有ファイルではなく、チーム全員と CI に効く場所へ移す（例: **① CI でマイグレーションの dry-run 検査を必須化 ＋ `.github/CODEOWNERS` 指定 → ② 機械化できない判断境界だけ `CLAUDE.md` / `AGENTS.md` へ追記**）。
2. **個人設定から引く（スコープ確認後）**: 昇格 PR がマージされたあと、対象となる全リポジトリへの昇格が完了し、不要になった仮置きルールだけを自分の `profile.md` から消します（他リポジトリが未昇格のうちは `profile.md` 側の適用範囲を狭めるに留めます。また朝のボード収集自体はリポジトリ外の窓口で動くため、リポジトリ内 `CLAUDE.md` は作業セッションや CI レビューに効く一方、ボード出題時の推奨制御には引き続き `profile.md` 側のルールが必要な場合があります）。

> [!NOTE]
> 生の `~/.local/state/your-turn/decisions-*.jsonl` や会話ログには他案件・他リポジトリの情報が混ざるため、対象リポジトリへコミットせず、PR 本文には対象リポジトリの具体的な PR / revert 事実と抽出集計だけを貼ります。

```markdown
### 背景・根拠
- 対象リポジトリ / 期間: `acme/payments` / 2026-12-01..2026-12-09
- 該当 PR / 事実（主根拠）:
  - `#38` (revert commit `a1b2c3d4`): マイグレーション dry-run 未確認のままマージされ 2 日後に revert（原因分類: `材料ミス`）
  - `#42`: DB マイグレーション変更に対し人レビューへ差し戻し
- 補足（`your-turn` 対象リポ単独集計 `retro reversals --repo /path/to/acme-payments`）: 該当リポのコード検証可能採用のうち revert 確定 1 件
- 変更内容: CI に dry-run 必須チェックと `CODEOWNERS` を追加し、`CLAUDE.md` に自動承認外の範囲を明記
```

### 補足: 手元の `decisions-*.jsonl` を `jq` でそのまま集計する

履歴は vendor lock-in のない標準 JSONL なので、外部ツール無しで手元のターミナルから自在に集計できます（公式 CLI の採用率分母と揃えるため、見送り `deferred` を除外した評価対象で絞り込み、同時に旧スキーマ・未解決件数 `unresolvedOrLegacy` も出力してサイレントな母数欠損を防ぎます。なお旧スキーマ行［`.outcome == null`］に当時の自由相談・見送りが含まれる場合は `unresolvedOrLegacy` が公式 CLI の `unresolvedChoice` より多く出るため、厳密な一致が必要なときは `yt.py retro summary --json` を使ってください）。

```bash
# 指定した月（1 ファイル）のおすすめ採用数・採用率（%）と未解決・旧スキーマ件数を同時に出す
jq -s '{
  evaluated: (map(select(.outcome == "adopted_clean" or .outcome == "adopted_modified" or .outcome == "rejected")) | length),
  adopted: (map(select(.outcome == "adopted_clean" or .outcome == "adopted_modified")) | length),
  unresolvedOrLegacy: (map(select(.outcome == null or .outcome == "unresolved_choice")) | length)
} | . + {adoptionRatePct: (if .evaluated > 0 then ((.adopted * 1000 / .evaluated | round) / 10) else null end)}' \
  ~/.local/state/your-turn/decisions-2026-12.jsonl

# おすすめと違う答えを選んだ案件（見送り除く）＋ID・URL・補足メモを一覧する
jq -r 'select(.outcome == "rejected") | "\(.repliedAt) | \(.id) | \(.url // "") | \(.title) | 推奨:\(.recommended) -> 選択:\(.reply) \(.replyNote // "")"' \
  ~/.local/state/your-turn/decisions-*.jsonl
```

## 使い方（いつ・どう出力し、どう読むか）

| 場面 | 実行するコマンド | 出力と読み方（次にすること） |
|---|---|---|
| **1. ボード返事の判断履歴を自動保存する** | `yt.py board pending --board <board-dir>` / `writes --board <board-dir> --changes <changes.json>`（または手動で `yt.py retro sync-decisions --board <board-dir>`。`<board-dir>` はボード書き出しディレクトリ） | `~/.local/state/your-turn/decisions-YYYY-MM.jsonl` に「おすすめ・選択・採用有無」が自動追記されます（`Already done` / `済んだ` は除外）。日常運用では手で叩く必要はありません |
| **2. `/retro` で未集計の採用率と育成インサイトを見る** | `yt.py retro summary`（計測確定後に `--update-cursor`） / `yt.py retro insights [--since YYYY-MM-DD] [--strict]` | `summary` は未集計の判断件数・採用率・非採用一覧を出します。`insights` は 4 象限アウトカム（無修正採用・条件付き採用・別案選択・見送り）・期間トレンド（前期間データがある場合のみ比較表示、無い場合はその旨を表示）・`domain × stopReason` の委譲マップ（責任軸は排他 3 分類：🟢 `routine` 限定かつ評価 10 件以上かつ見送り含む無修正採用 90% 超の AI 委譲候補／🔴 停止下限＝`routine` 以外すべてまたは摩擦 30% 以上の人間維持領域／⚪ データ蓄積中、別軸で 🟡 要仕組み化・較正候補）・不要提案（見送り）の発生源分析（見送り 3 件以上または見送り率 50% 以上かつ 2 件以上の発生源を URL/ID 単位で抽出し `profile.md` の独自拡張や収集フィルタ較正につなげる）・計器健全性チェック（未解決選択肢 5% 超で警告、`--strict` で終了コード 1）を出します。なお未集計の判断が閾値に達すると（既定: 20 件かつ 14 日経過）、朝のボード更新報告に案内が 1 行添えられます（ボード TODO は作らず、`profile.md` で調整・無効化できます） |
| **3. 推奨採用後の手戻り（撤回）を測る** | `yt.py retro reversals [--replies <replies.jsonl>] [--since YYYY-MM-DD] [--messages <messages.jsonl>] --repo <path> --json <reversals.json>` | 見送り（`deferred`）を別集計で並記しつつ、コード変更（`merge`/`review`）の判定ウィンドウ（既定 7 日）経過済み採用から確定撤回率（および 7 日未満の早期確定速報）を出します。非コード案件は確定撤回を常時 `n/a（非コード）` とし、`--messages` 後続発言・履歴上の再浮上/見送り変化候補で人が確認します（`--replies` 省略時は `decisions-*.jsonl` を直接読み込みます）。曖昧候補を人が確定し、`--cause <ID>=<原因>`（`判断ミス` / `材料ミス` / `状況変化`）と `--json <reversals.json>` を付けて再実行すると原因が JSON に記録されます |
| **4. 未使用の MCP・スキル・許可を棚卸しする** | `yt.py retro audit --since YYYY-MM-DD` | 検出された MCP のうち期間内に呼び出し 0 回の名前・未使用の同梱スキル・未使用候補の `permissions.allow` を実際の走査期間つきで読み取り専用で一覧表示します（自動削除はしません） |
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
  "deferred": 0,
  "unresolvedChoice": 0,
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

## `yt.py retro insights` の Markdown 出力形式（抜粋）

構造化分母（総件数から自由相談を除いた件数）に対して 4 象限・委譲マップ・ノイズ発生源を出力します。構造化分母に対する未解決選択肢が 5% を超える場合は冒頭に `⚠️ 計器異常`（旧スキーマ履歴がある場合は内訳件数つき）を表示します。委譲マップの各セルでは、無修正採用率（%）の分母は**評価件数（＝無修正＋修正・非採用＋見送り）**であり、未解決や自由相談が含まれるセルは `評価 N 件 / 未解決 U 件 / 自由相談 F 件 / 計 T 件` の形式で内訳を表示します。また `🟡 要仕組み化・較正` の配下に列挙される個別 ID 行は全件ではなく**代表例（最大 2 件）の抜粋表示**です。

```markdown
# 判断育成インサイト（対象: 20 件 / 構造化分母: 18 件）

- 計器健全性: OK（未解決選択肢 0 件 / 0.0%）
- 軌道修正・非採用・補足メモ付き: 4 件（条件付き採用 1 + 別案 2 + その他補足メモ付き 1）

## 1. 4 象限アウトカム（判断の質）
- 無修正採用 (`adopted_clean`): 11 件（61.1%）
- 条件付き採用 (`adopted_modified`): 1 件（5.6%）
- 別案選択 (`rejected`): 2 件（11.1%）
- 見送り・やらない (`deferred`): 4 件（22.2%）
- 未解決選択肢 (`unresolved_choice`): 0 件 / 自由相談 (`freeform`): 2 件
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
※表示条件: 見送り 3 件以上、または見送り率 50% 以上かつ 2 件以上の発生源（計 4/4 件。残りは 1 件散発）。...
- `slack:C123`: 見送り 4/4 件（見送り率 100.0%）
```

## `yt.py retro metrics` の Markdown 出力形式（抜粋）

表の後ろにメッセージ 1 件あたりの読み直し、「答えた」1 回あたりの応答数、および回の種類別（`集める`・`返事`・`報告`・`そのほか`）の文脈増え方テーブルが続きます。

```markdown
# 物差し（YYYY-MM-DD、UTC+09:00）

- 1 日の読み直しの合計: 12.3万トークン（応答 25 回。本体: 窓口 12 回・他セッション 3 回 / サブエージェント 10 回）
- うち窓口: 4.5万トークン（36%）
- サブエージェントの応答: 10 回（うち sonnet・haiku 80%）

## 窓口

| セッション | 応答 | 1 応答あたりの文脈 | 初回応答の文脈 | 最大の文脈 | 要約回数 |
|---|---|---|---|---|---|
| 1234abcd | 12 | 3.5万 | 1.2万 | 6.0万 | 0 |

- 窓口に届いたメッセージ 1 件あたりの読み直し: ...トークン（... 件。当日開始の回のみ集計するため、日をまたぐ回やメッセージ外の応答を含む上の窓口合計とは差が出ることがある）
- 「答えた」1 回あたりの応答数: ...（... 回。その回の応答だけを数え、続いて届いた報告の回は含めない）

## 窓口の文脈の増え方（1 回あたり）
...
- 窓口のツール呼び出し（1 メッセージあたり）: Bash 1.50 回（計 12 回）・Artifact 1.00 回（計 8 回）

自動の要約を挟んだメッセージ N 件は、増え方に数えていない（要約発生の延べ回数とは異なる）。

## コスト予算警告（予算超過時のみ表示）
...
```

## `yt.py retro audit` の JSON 出力形式（`--json`）

読み取り専用監査の結果であり、実際の削除や書き換えは利用者の承認後に手動または設定変更で行います。

```json
{
  "since": "2026-12-02",
  "observedFrom": "2026-12-02",
  "observedTo": "2026-12-09",
  "observedDays": 8,
  "configuredMcps": ["linear", "slack"],
  "discoveredMcps": ["linear", "slack"],
  "historicalOnlyMcps": [],
  "mcpCalls": {"linear": 12, "slack": 0},
  "unusedMcps": ["slack"],
  "ownSkills": ["board", "work", "help", "setup"],
  "unusedSkills": [],
  "unusedOnDemandSkills": ["help", "setup"],
  "staleAllowCandidates": ["Bash(legacy-cmd *)"],
  "unclassifiedAllowRules": ["Read(~/.claude/rules/**)"]
}
```

## `yt.py retro reversals` の Markdown 出力形式

確定撤回率は `--repo` と `--prs-json` のどちらも渡されない場合は `unknown`、検証ソースありで成熟コード採用が 0 件のときは `-`、非コードカテゴリ（`post`・`issue`・`note`・`other`）は常時 `n/a（非コード）` と出力されます。

```markdown
# 採用率・撤回率の集計（基準日: YYYY-MM-DD、判定ウィンドウ: 7 日）

- 総返事数: <N> 件（推奨あり評価対象: <M> 件 / 未解決選択肢: <U> 件 / 見送り・不要提案: <D> 件 [<D_RATE>%] / 自由相談: <F> 件）
- 推奨採用（無修正 <A_CLEAN> + 条件付き <A_MOD>）: <A> 件 / 推奨あり <M> 件（採用率: <RATE>%。※見送り <D> 件・未解決 <U> 件は別集計）
- 判定ウィンドウ経過済みの採用: <A_MATURED> 件（うちコード検証可能: <A_OBS> 件） / 期間未満: <A_IMMATURE> 件（うちコード早期検証対象: <A_EARLY_OBS> 件）
- 確定した撤回（revert）: 成熟 <R>/<A_OBS> 件（確定撤回率: <REV_RATE>%） + 早期確定（7日未満・検証対象 <A_EARLY_OBS> 件中）: <R_EARLY> 件
- 人が確定する曖昧候補（修正コミット／後続発言）: <C> 件
- 見送り・取り下げ変化候補（履歴上の要確認・非コード含む）: <REOPEN> 件

## 種類別の内訳

| 種類 | 推奨あり | 見送り | 採用数（採用率） | 判定対象採用数（検証可能） | 確定撤回数（撤回率） |
|---|---|---|---|---|---|
| merge | <M_1> | 0 | <A_1> (<RATE_1>%) | <MAT_1> (<OBS_1>) | <R_1> (<REV_1>%) |
| post | <M_2> | <D_2> | <A_2> (<RATE_2>%) | <MAT_2> (0) | n/a（非コード） |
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
