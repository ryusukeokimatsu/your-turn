# YOUR TURN!!! 判断履歴の活用

ボードで返した判断は、`Already done` / `済んだ` を除き、手元の `~/.local/state/your-turn/decisions-YYYY-MM.jsonl` に自動で追記されます。`/your-turn:retro` と `yt.py retro` は、この履歴とセッションログから、推奨の採用率・採用後の手戻り・使っていない設定を数字にします。各スキルの役割は [skills.md](skills.md) にあります。

## コマンドと出力

コマンドはすべて `python3 -B <your-turnのパス>/scripts/yt.py` に続けて実行します。どのコマンドもファイルを消しません。

| 知りたいこと | コマンド | 出力 | 次にすること |
|---|---|---|---|
| AI の推奨をどれだけ採用したか、どこで覆したか | `retro summary [--json] [--update-cursor]` | 未集計分の採用率と、推奨と違う答えを選んだ項目の一覧 | 非採用が偏る領域を見つけ、対象リポジトリの CI や検査に落とす |
| 任せてよい領域と人が握る領域 | `retro insights [--since YYYY-MM-DD] [--strict]` | 採用・条件付き採用・別案・見送りの割合、領域ごとの委譲候補と人が握る領域、見送りの多い発生源、再発監視の結果 | 見送りの多い発生源の収集条件を絞る。委譲候補は止める条件の見直しに使う |
| 足した決まりが効いたか | `retro watch add` / `list` / `close` | 決まりを足した後の同種の差し戻しの再発（`insights` に出る） | 十分な通過母数があり、再発 0 件で補足にも一致が無いことを確かめたら `close` し、個人設定の仮置きルールを消す |
| 採用したあとに手戻りしたか | `retro reversals --repo <path> [--messages <jsonl>] --json <out.json>` | 判定ウィンドウ（既定 7 日）を過ぎた採用のうち、確定した revert と人が確かめる候補 | 原因を `--cause <ID>=判断ミス\|材料ミス\|状況変化` で記録する |
| 使っていない MCP・スキル・許可 | `retro audit --since YYYY-MM-DD [--json]` | 期間内に一度も使っていない MCP・スキル・`permissions.allow` の候補 | 納得したものだけを自分で消す |
| 仕組みを変えた前後で窓口の負荷が減ったか | `retro metrics --day YYYY-MM-DD [--strict-cost]` | 1 日の読み直しトークン、「答えた」1 回あたりの応答数、ツール呼び出し回数 | 同じくらいの稼働日どうしで前後を比べ、動かなかった制約は外す |
| 手動で履歴を取り込む | `retro sync-decisions --board <dir>` | `decisions-YYYY-MM.jsonl` への追記（普段は `board pending` / `writes` が自動で行う） | — |

数字の読み方の決まり:

- 推奨なしの報告・選択肢を解決できなかった返事・自由相談・見送りは、採用率の分母に入れず別に数えます。
- revert のような確かな印が無い案件（投稿・方針決定など）の撤回率は `n/a` と出し、`0%` にしません。判定ウィンドウ前の採用は分母に入れません。
- 選択肢を解決できなかった返事が 5% を超えると、`summary`・`insights`・`reversals` の冒頭に `⚠️ 計器異常` が出ます。

作者の環境での実測は [公開記事](https://zenn.dev/ryskokmt/articles/db91969413acf9) にあります。

## 個人の記録からチームの仕組みへ

個人の `profile.md` に書いた決まりは、チームや CI には効きません。`summary` や `reversals` で見つけた特定リポジトリの差し戻しや revert を根拠に、そのリポジトリの CI・`CODEOWNERS`・`CLAUDE.md` に入れる PR を出します。機械で確かめられるものは CI に、確かめられない判断の境界だけを文書に書きます。生の `decisions-*.jsonl` や会話ログは他の案件が混ざるためコミットせず、PR 本文には該当する PR と revert の事実だけを貼ります。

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

`decisions-YYYY-MM.jsonl` の 1 行（`outcome` は `adopted_clean`・`adopted_modified`・`rejected`・`deferred`・`unresolved_choice`・`no_recommendation`・`freeform` のどれか）:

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

同じ項目と返事時刻の行が複数あるときは、最後の行が最新です。`jq` で集計するときは `group_by([.id, .repliedAt]) | map(last)` で畳み込みます。

```bash
# 推奨と違う答えを選んだ項目を一覧する
jq -s -r 'group_by([.id, .repliedAt]) | map(last) | .[] | select(.outcome == "rejected") | "\(.repliedAt) | \(.id) | \(.url // "") | 推奨:\(.recommended) -> 選択:\(.reply) \(.replyNote // "")"' \
  ~/.local/state/your-turn/decisions-*.jsonl
```
