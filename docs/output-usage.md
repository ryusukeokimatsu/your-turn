# YOUR TURN!!! 判断履歴の活用

ボードで返した判断（推奨の採用・見送り・複数往復での合意）は、`Already done` / `済んだ` を除き、手元の `~/.local/state/your-turn/decisions-YYYY-MM.jsonl` に自動で追記されます。さらに会話でやり取りして合意した判断や、AI が自律で進んで失敗・訂正された事象も `yt.py retro record` で同じ履歴に蓄積できます。`/your-turn:retro` と `yt.py retro` は、この履歴とセッションログから推奨採用率・手戻り・自律失敗・使っていない設定やフックを数字にし、**対象リポジトリや開発組織のガードレールへの還元**と**不要・邪魔になったガードレールの再検討**の両方を回します。各スキルの役割は [skills.md](skills.md) にあります。

## コマンドと出力

コマンドはすべて `python3 -B <your-turnのパス>/scripts/yt.py` に続けて実行します。どのコマンドもファイルを消しません。

| 知りたいこと | コマンド | 出力 | 次にすること |
|---|---|---|---|
| AI の推奨をどれだけ採用したか、複数往復やボード外記録が何件あるか | `retro summary [--json] [--update-cursor]` | 未集計分のボード採用率・複数往復合意件数・ボード外記録（合意／自律失敗／その他判断）と非採用一覧 | 非採用や自律失敗が偏る領域を見つけ、対象リポジトリの CI・型・lint に落とす |
| 任せてよい領域・人が握る領域・仕組み化や見直しの候補 | `retro insights [--since YYYY-MM-DD] [--strict]` | 4 象限アウトカム、領域別の委譲候補（自律失敗がある領域は除外）と人が握る領域、要仕組み化候補、見送りの多い発生源、ガードレール監視結果 | 見送りの多い発生源は収集条件を絞る。委譲候補は `failed_autonomy` 0 件と撤回 0 件を確かめて止める条件を見直す |
| 会話での合意や自律実行の失敗を記録する | `retro record --kind <agreed\|failed_autonomy\|other_decision> --title <要約> [--domain <domain>]` | `decisions-YYYY-MM.jsonl` への追記（ボード採用率・撤回率の分母とは自動分離） | 開発中の重要な合意や失敗を蓄積し、次回の `retro` でガードレール案や委譲反証に使う |
| 足したガードレール・決まりが効いたか、不要になっていないか | `retro watch add [--signal watch\|stop-log:<hook>\|manual] [--target <置き場>]` / `list` / `close` | 文書ルールの再発、フックの発火件数（0 件＝廃止点検候補）、手動点検対象の一覧（`insights` に出る） | 再発した文書ルールは CI・検査へ押し下げ、発火 0 件や役目を終えたガードレールは `close` して撤去・簡素化する |
| 採用したあとに手戻りしたか | `retro reversals --repo <path> [--messages <jsonl>] --json <out.json>` | 判定ウィンドウ（既定 7 日）を過ぎた採用のうち、確定した revert と人が確かめる候補 | 原因を `--cause <ID>=判断ミス\|材料ミス\|状況変化` で記録する |
| 使っていない MCP・スキル・許可・発火ゼロのフック | `retro audit --since YYYY-MM-DD [--json]` | 期間内に未使用の MCP・スキル・`permissions.allow` と、`stop-log.jsonl` のフック別発火件数・発火ゼロ候補 | 納得したものだけを自分で消す・簡素化する |
| 仕組みを変えた前後で窓口の負荷が減ったか | `retro metrics --day YYYY-MM-DD [--strict-cost]` | 1 日の読み直しトークン、「答えた」1 回あたりの応答数、ツール呼び出し回数 | 同じくらいの稼働日どうしで前後を比べ、効いていない制約は外す |
| 手動でボード履歴を取り込む | `retro sync-decisions --board <dir>` | `decisions-YYYY-MM.jsonl` への追記（普段は `board pending` / `writes` が自動で行う） | — |

数字の読み方の決まり:

- 推奨なしの報告・選択肢を解決できなかった返事・自由相談・見送り、および `retro record` で記録したボード外レコード（`agreed`・`failed_autonomy`・`other_decision`）は、ボード推奨採用率・撤回率の分母に入れず別に数えます。
- revert のような確かな印が無い案件（投稿・方針決定など）の撤回率は `n/a` と出し、機械計測の無い `manual` 監視は `unknown` と出して `0%` に見せません。判定ウィンドウ前の採用は分母に入れません。
- 選択肢を解決できなかった返事が 5% を超えると、`summary`・`insights`・`reversals` の冒頭に `⚠️ 計器異常` が出ます。

作者の環境での実測は [公開記事](https://zenn.dev/ryskokmt/articles/db91969413acf9) にあります。

## 個人の記録からリポジトリ・開発組織のガードレールへ（還元と廃止の循環）

個人の `profile.md` に書いた決まりは、チームや CI には効きません。`summary`・`insights`・`reversals` で見つけた差し戻し・revert・`failed_autonomy` を根拠に、対象リポジトリや組織基盤の CI・型・lint・Rulesets・`CODEOWNERS`・`CLAUDE.md` に入れる PR を出します。機械で確かめられるものは CI・lint に、確かめられない判断の境界だけを文書に書きます。逆に入れたガードレールが発火ゼロになったり過剰な摩擦を生んだりしたときは、`retro audit` と `retro watch` の数字を根拠に簡素化・撤去します。生の `decisions-*.jsonl` や会話ログは他の案件が混ざるためコミットせず、PR 本文には該当する PR・revert・失敗の事実だけを貼ります。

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
    "items": []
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
