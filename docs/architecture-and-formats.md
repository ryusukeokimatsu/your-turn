# 仕組みの内訳・出力形式・1 件のライフサイクル

> **位置づけ（参照資料）**: この文書は、監査する人・仕組みや出力形式を確かめたい人向けの参照資料であり、**導入や日常利用で読む必要はありません**（導入の 3 手順は [../README.md#入れる](../README.md#入れる)、日常利用で困ったときは [daily-guide.md](daily-guide.md)）。

この文書は、判断待ちを 1 枚のボードに集めて委譲ルールを較正する YOUR TURN!!! の主要機能（集約・較正・チーム配布・停止ルール）について、**どこまでが決定的なコード・検査で、どこからがプロンプト手順（prose）か**、および **振り返り（`flow-retro`）と較正ダイジェストの出力形式**、**判断アイテム 1 件の追跡例** を定義する仕様書です。

---

## 1. 仕組みの内訳と強制手段の対応表

各ルールと、それを強制しているファイルへのポインタ一覧です。

- **信頼モデル（正本）**: フック・承認レコード・リポジトリ内 `.your-turn/` は **承認確認漏れや単純再試行による誤操作を防ぐガードレールおよびプロンプト指示であり、悪意あるエージェントに対するセキュリティサンドボックス境界ではありません**。`approval.py --chat-approved` は自己申告であり、コマンド検査は列挙パターンを対象とします。`.your-turn/` は `CLAUDE.md` と同じく信頼できるリポジトリで利用してください。フックの想定外エラーは作業不能を防ぐため fail-open とします（`self-check.sh` が検査するのは前提コマンド・設定構文・`hooks.json` の配線と `session-start.sh` の単体出力までであり、実行時の fail-open は検知しません）。

| 主張・ルール | 強制の層 | コード・検査の強制手段 | prose（プロンプト手順）の境界 |
|---|---|---|---|
| **承認なき merge・force push・デプロイ・外部投稿の遮断** | コード（決定的フック）＋ prose | `hooks/stop-gate.sh` · `skills/flow-board/scripts/stop-gate-check.py` · `skills/flow-board/scripts/approval.py` · `scripts/stop-gate.test.sh` | 未列挙の独自 CLI、`--chat-approved` の誠実な運用、方針変更・範囲逸脱の意味判定: `skills/flow-board/references/stop-rules.md` |
| **ボードの返事欄偽造・根拠なき推奨・下書きなき投稿承認の遮断** | コード（決定的フック） | `skills/flow-board/scripts/board-guard.sh` · `skills/flow-board/scripts/board-guard.test.sh` | 根拠の妥当性・文章の読みやすさ: `skills/writing/SKILL.md` |
| **集約の証跡（`_receipt`）と未確認発生源・計測日超過の検出** | コード＋スキーマ検査＋ prose | `skills/flow-board/scripts/board.py` · `skills/flow-board/scripts/board-check.py` · `skills/flow-board/assets/board.html` | MCP ツール（Linear / Slack / Calendar 等）の呼び出し手順: `skills/flow-board/playbooks/collect.md` |
| **採用率・撤回率の自動集計と散文ルールの棚卸し** | コード＋人間確定 | `skills/flow-retro/scripts/collect.py` · `skills/flow-retro/scripts/reversals.py` · `skills/flow-retro/scripts/metrics.py` | 曖昧候補（fix コミット等）の確定・剪定の承認・盲検アブレーション実施: `skills/flow-retro/SKILL.md` |
| **較正資産（有効ルール束と集計推移）の Artifact 外への持ち出し** | コード（冪等 CLI） | `skills/flow-retro/scripts/calibration.py` · `skills/flow-retro/scripts/calibration.test.sh` | なし（SHA-256 破損検知・パス境界検証付きで復元） |
| **チーム初期値（`.your-turn/`）の注入・世代移行・編集前ナッジ** | コード（フック）＋ prose | `hooks/session-start.sh` · `skills/writing/scripts/skill-nudge.sh` · `skills/setup/scripts/migrate-defaults.py` | 注入された原則・停止下限の遵守: `.your-turn/stop-rules.md` · `.your-turn/principles/` |
| **初期設定の構文・配線・到達性の自己点検と履歴推定** | コード（検査 CLI） | `skills/setup/scripts/self-check.sh` · `skills/setup/scripts/estimate-profile.py` | セッション内の `read_db` 実疎通確認: `skills/setup/SKILL.md` |

---

## 2. `flow-retro` 報告と較正ダイジェストの出力形式

架空のサンプル数値は置かず、スクリプトが出力する実際の形式（スキーマ）を示します。作者の環境での実測値（推奨採用率・コンテキスト消費量の推移）は **[公開済みの実測記事（Zenn）](https://zenn.dev/ryskokmt/articles/db91969413acf9)** に公開しています。

### 2.1 `reversals.py` の Markdown 出力形式

`--repo` と `--prs-json` のいずれも渡されなかった場合、確定撤回率は `0.0%` ではなく `unknown` と出力されます。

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

### 2.2 較正ダイジェスト（`calibration-digest.json`）のスキーマ

生の返事本文や会話ログは含めず（`"containsRawReplies": false`）、期間ごとの集計値と剪定した仕組みの名前だけを保持します。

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

---

## 3. 判断アイテム 1 件のライフサイクル

合成案件（`acme/payments#42` のマージ判断）が、発生から発生源への反映・較正の集計まで進む 4 段階と、各段階で生成・更新されるデータです。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../images/lifecycle-ja-dark.svg">
    <img src="../images/lifecycle-ja-light.svg" width="100%" alt="判断アイテム 1 件のライフサイクル">
  </picture>
</p>

| 段階 | 入出力と残るデータ |
|---|---|
| **1. 収集と証跡記録** | `board.py receipt` が `items/_receipt` に確認時刻・件数（例: `name: "GitHub PRs", status: "ok", found: 1, placed: 1`、未接続なら `unverified`）を記録し、`board.py writes` が `items/pr-acme-payments-42`（`column: "you"`, `state: "<headRefOid>"`）を作成する |
| **2. 根拠と回答保存** | `detail` に `おすすめ: マージする`・`読んだもの: https://github.com/acme/payments/pull/42`・`証明の階段: 4`・`リスク: 低` を格納し、`board-guard.sh` が必須欄を検査する。利用者が `board.html` で `Save reply` を押すと `reply`・`repliedAt`・`replies[]` が保存される |
| **3. トークン検証と実行** | 「答えた」で `approval.py grant --from-board` が未処理 `repliedAt`・対象一致・承認済み `headSha`（現在 PR head との一致含む）を検証して `~/.local/state/your-turn/approvals/` に head SHA 束縛つきの一回限りトークンを発行し、`stop-gate.sh`（`stop-gate-check.py`）が `--match-head-commit <sha>` の指定と現在の PR head SHA の一致を検証して 1 回だけ通過させる |
| **4. 発生源反映と較正集計** | GitHub にマージコミットが残り、ボード項目は `handledAt = repliedAt`・`column: "done"` に更新される。7 日経過後、`reversals.py` が revert の有無を照合し、`calibration.py digest` が `calibration-digest.json` を更新する |
