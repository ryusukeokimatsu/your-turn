---
name: retro
description: ユーザーと AI の仕事の回し方を振り返る。セッションの記録から、ユーザーが AI に入れた注意を数え、2 回以上繰り返したものを、原因を確かめていちばん安く防げる場所で守らせる案にする。ユーザーが `/retro` で呼んだときだけ起動する。
disable-model-invocation: true
license: MIT
---

# retro（仕事の回し方を振り返る）

決まりの文は読み飛ばされても何も起きない。同じ注意を 2 回受けたら、原因を確かめて、いちばん安く防げる場所で守らせる。決めごとを振り返りまで持ち越す待ちは作らず、効きを数える直しは入れた時点で YOUR TURN!!! の `waitFor` に計測日を書く（board スキルの `references/stop-rules.md`）。

## 手順

1. **期間と置き場を決める。** `~/.config/your-turn/profile.md` の「振り返りの置き場」を読む（`なし`・`none` ならファイルを作らず会話とボードで進め、未記載なら作成か `なし` かを聞く）。前回文書があればその日から、無ければ開始日を聞く。「メモの置き場」がフォルダ指定なら未処理の仕組み直し案も読む。
2. **材料を集める。** ボードがあれば `read_db`（`out_dir` 指定）で `items` と `archive` を一時フォルダへ書き出し、`python3 -B <プラグインのルート>/scripts/yt.py retro collect --since <始める日> --out <一時フォルダ>`（`--board`・既存の `--digest` 付き）と `python3 -B <プラグインのルート>/scripts/yt.py retro reversals --replies <一時フォルダ>/replies.jsonl --messages <一時フォルダ>/messages.jsonl --profile ~/.config/your-turn/profile.md --json <一時フォルダ>/reversals.json`（`--repo`・`--digest` 付き）を順に実行し、推奨採用率・確定撤回率・曖昧候補を取得する。`messages.jsonl` から人の注意発言、メモの学び候補（`Accepted` / `Rejected` / `Backlog`、`description` 調整候補）、未使用スキル一覧を拾う。
3. **種類に分けて数える。** 注意を原因の種類ごとに数える。`reversals` の曖昧候補を 1 件ずつ確認して手戻りかを確定し、撤回確定の全項目に人が原因（`判断ミス` / `材料ミス` / `状況変化`）を付け、`--cause <項目ID>=<原因>` を足して `yt.py retro reversals` を再実行する（件数集計は出さない。迷った項目と 3 分類外は人に聞く）。確定項目 ID・原因（未記入含む）・迷った項目は手順 7 で残す。
4. **繰り返しを見つける。** 2 回以上出た種類ごとに、いま守らせている仕組みの有無を確かめる。
5. **前に入れた直しを確かめる。** 計測日が来た直し（`waitFor` に計測日を書いた項目）ごとに、狙った注意件数の前後と、窓口の計測 `python3 -B <プラグインのルート>/scripts/yt.py retro metrics --day <日>`（読み直し・応答数・文脈増加）を、導入前ベースラインの幅と比較する（principles スキルの `references/choose-by-numbers.md` の 7 項目に照らし、同時に複数入れず 1 つずつ判定）。効果が出た仕組みは残して待ち項目を DONE にし、幅内・計測不可・悪化のものは外す／戻す案を TODO に出す。
6. **案を作る。** 2 回以上出た種類には散文を足さず、原因（欠落／未読／構造不備／`description` 不足）を切り分け、安さの軸と強さの階層（①構造排除 → ②lint・CI・フック → ③テスト → ④還元不能な判断のみ文書）で防ぐ案を作る（過去実例で失敗を検証してから入れ、一時例外には理由・期限・承認を必須とする）。止めても直すものがない仕組みや不要文書は、足す案より先に消す・まとめる案を出す。承認境界を広げる案には `yt.py retro reversals` の採用率・撤回率を添える（返事履歴 `replies`・`detail` のおすすめ行と `choices` 選択の一致で判定。ウィンドウは既定は **7 日**、`profile.md` の `- 撤回判定ウィンドウ:` / `- Reversal window:` で変更可。判定ウィンドウの日数がたっていない返事は、分母に入れず別記。採用された推奨への撤回チェックにのみ適用し、仕組み・方針の変更は `waitFor` の個別計測日で判定）。
7. **残して聞く。** 集計結果・案（却下案も `Rejected` と理由を明記）・撤回確定項目の原因・迷った項目を、置き場フォルダ使用時は `<振り返りの日>.md` へ書き（`なし` のときは会話出力）、案ごとに採否を聞く。導入は承認された案のみ行う。

## 散文の棚卸しモード（四半期・大きな改訂時）

1. 評価用再現課題と剪定基準を用意し、`python3 -B <プラグインのルート>/scripts/yt.py retro reversals --prose-audit --skills <skills フォルダ> --projects ~/.claude/projects` を実行する。
2. 散文ルールを ①コード・型の言い換え（そのまま削る）、②機械化可能（lint・テスト・フックへ移し実違反検証後に削る）、③還元できない判断、へ分類する。
3. ③は盲検アブレーション（現行全文／ドメイン原則のみ／最小ルートのみ、各 3 試行・別会社モデル judge）にかけ、基準未達の散文を削除する。

出典: 強さの階層・学びの 3 値仕分け・散文の盲検アブレーションは pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は `skills/principles/references/pstack-LICENSE.txt`）の `skills/correct/SKILL.md`・`skills/reflect/SKILL.md`・`skills/no-prose/SKILL.md` を参考にした。
