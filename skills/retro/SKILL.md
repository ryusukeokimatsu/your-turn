---
name: retro
description: ユーザーと AI の仕事の回し方を振り返る。セッションの記録から、ユーザーが AI に入れた注意を数え、2 回以上繰り返したものを、原因を確かめていちばん安く防げる場所で守らせる案にする。ユーザーが `/your-turn:retro` で呼んだときだけ起動する。
disable-model-invocation: true
license: MIT
---

# retro（仕事の回し方を振り返る）

決まりの文は読み飛ばされても何も起きない。同じ注意を 2 回受けたら、原因を確かめて、いちばん安く防げる場所で守らせる。決めごとを振り返りまで持ち越す待ちは作らず、効きを数える直しは入れた時点で YOUR TURN!!! の `waitFor` に計測日を書く（計測日が来た項目の扱いは board スキルの `playbooks/collect/waiting.md`）。

## 手順

1. **期間と置き場を決める。** `~/.config/your-turn/profile.md` の「振り返りの置き場」を読む（`なし`・`none` ならファイルを作らず会話とボードで進め、未記載なら作成か `なし` かを聞く）。前回文書があればその日から、無ければ開始日を聞く。「メモの置き場」がフォルダ指定なら未処理の仕組み直し案も読む。
2. **材料を集める。** ボードがあれば `read_db`（`out_dir` に **リポジトリ外の一時フォルダ** を指定）で `items` と `archive` を書き出し、`python3 -B <プラグインのルート>/scripts/yt.py retro collect --since <始める日> --out <リポジトリ外の一時フォルダ>`（`--board`・既存の `--digest` 付き。`--board` 省略時も `decisions-*.jsonl` を自動補完する）と `python3 -B <プラグインのルート>/scripts/yt.py retro reversals --since <始める日> --replies <リポジトリ外の一時フォルダ>/replies.jsonl --messages <リポジトリ外の一時フォルダ>/messages.jsonl --auto-repo --profile ~/.config/your-turn/profile.md --json <リポジトリ外の一時フォルダ>/reversals.json`（`--repo` 指定時はローカル履歴を優先、`--digest` 付き。`--replies` 省略時は `decisions-*.jsonl` を直接読む）を順に実行し、推奨採用率・見送り件数・確定撤回率（非コードは `n/a`）・早期確定速報・曖昧候補・再浮上候補を取得する（生の会話や返事を含むため出力先をリポジトリ内に置かない）。追記専用の判断履歴 `~/.local/state/your-turn/decisions-YYYY-MM.jsonl` を `python3 -B <プラグインのルート>/scripts/yt.py retro summary`（カーソル更新は計測・確定後の手順 7 で行う）および `python3 -B <プラグインのルート>/scripts/yt.py retro insights --since <始める日>`（4 象限アウトカム・委譲マップ・不要提案の発生源分析・計器健全性チェック・文書ルール再発監視）で確認し、未使用 MCP・未使用スキル・未使用候補 `permissions.allow` の読み取り専用一覧は `python3 -B <プラグインのルート>/scripts/yt.py retro audit --since <始める日>` で取得する。`messages.jsonl` から人の注意発言、メモの学び候補（`Accepted` / `Rejected` / `Backlog`、`description` 調整候補）を拾う。
3. **種類に分けて数える。** 注意を原因の種類ごとに数える。`reversals` の曖昧候補は AI が単独で確定せず、**人が 1 件ずつ確認して実際に手戻りだったかをこの場で確定**し、撤回確定の全項目（自動確定を含む）に人が原因（`判断ミス` / `材料ミス` / `状況変化`）を付け、`--cause <項目ID>=<原因>` を足して `yt.py retro reversals` を再実行する（件数集計は出さず、選ぶのに迷った項目と 3 分類外は人に聞く）。確定項目 ID・原因（未記入含む）・迷った項目は手順 7 で残す。
4. **繰り返しを見つける。** 2 回以上出た種類ごとに、いま守らせている仕組みの有無を確かめる。
5. **前に入れた直しを確かめる。** 計測日が来た直し（`waitFor` に計測日を書いた項目）および `yt.py retro insights` の再発監視（`watches`）ごとに、狙った注意件数の前後と、窓口の計測 `python3 -B <プラグインのルート>/scripts/yt.py retro metrics --day <日>`（読み直し・応答数・文脈増加・窓口 `Bash`/`Artifact` 呼び出し回数とコスト予算警告）を比べる（principles スキルの `references/choose-by-numbers.md` の 7 項目に照らし、同時に複数入れず 1 つずつ判定）。導入前に同じ数え方で数えた数日の最小〜最大をばらつきの幅（ベースライン）として残し、変更後数日の平均と比べる。再発 1 件以上（🔴）の `watch` は手順 6 でフィルタ・CI・検査へ押し下げ、定着または機械化済みの `watch` は `yt.py retro watch close <id> --reason <理由>` で閉じる。
   - **仕組みを足した直し**: 変更後の平均が幅の外で良くなっていれば残して待ち項目を DONE にし、それ以外（幅の中・悪化・計測不可）は外す案を TODO に出して人が決める。
   - **仕組みを外した直し**: 変更後の平均が幅の外で悪くなっていれば戻す案を出し、それ以外はそのまま維持する。
6. **案を作る。** 2 回以上出た種類には散文を足さず、原因（欠落／未読／構造不備／`description` 不足）を切り分け、防ぐ場所の順（① **対象リポジトリ側の構造・CI・Rulesets・Environments・lint・`CODEOWNERS` への PR 提案を第 1 優先** → ②テスト → ③還元できない判断だけ文書。この順の正本はここで、board スキルの `references/stop-rules.md` の「仕組みの直し」は同じ順を写す。外部 CLI やプロジェクト固有の安全境界を `your-turn` 本体のパーサへ抱え込まず、使うリポジトリ自体を育てる。③で文書を足す場合は同じ変更で `yt.py retro watch add --seed-id <項目ID> ...` を登録する）で防ぐ案を作る（過去実例で失敗を検証してから入れ、一時例外には理由・期限（YYYY-MM-DD）・人間の承認を必須とし、承認済み例外の期限を WAITING 項目の `waitFor` に置く）。止めても直すものがない仕組みや不要文書は、足す案より先に消す・まとめる案を出す。承認境界を広げる案には `yt.py retro reversals` の採用率・撤回率を添える（返事履歴 `replies`・`detail` のおすすめ行と `choices` 選択の一致で判定。ウィンドウは既定は **7 日**、`profile.md` の `- 撤回判定ウィンドウ:` / `- Reversal window:` で変更可。判定ウィンドウの日数がたっていない返事は、分母に入れず別記。採用された推奨への撤回チェックにのみ適用し、仕組み・方針の変更は `waitFor` の個別計測日で判定）。
7. **残して聞く。** 集計結果・案（却下案も `Rejected` と理由を明記）・撤回確定項目の原因・迷った項目を、置き場フォルダ使用時は `<振り返りの日>.md` へ書き（`なし` のときは会話出力）、手順 5 の計測と案の提示まで完了した時点で `python3 -B <プラグインのルート>/scripts/yt.py retro summary --update-cursor`（個別計測を完了したボード項目があれば `--measured-item <項目ID>` を添える）を実行して `retro-state.json` のカーソルと実施時刻を更新したうえで、案ごとに採否を聞く。導入は承認された案のみ行う。

## 散文の棚卸しモード（四半期・大きな改訂時）

1. 評価用再現課題と剪定基準を用意し、`python3 -B <プラグインのルート>/scripts/yt.py retro reversals --prose-audit --skills <skills フォルダ> --projects ~/.claude/projects` を実行する。
2. 散文ルールを ①コード・型の言い換え（そのまま削る）、②機械化可能（lint・テスト・フックへ移し実違反検証後に削る）、③還元できない判断、へ分類する。
3. ③は盲検アブレーション（現行全文／ドメイン原則のみ／最小ルートのみ、各 3 試行）で検証する。採点（judge）は `config.json` の `packs.pair`（未指定時のみ `profile.md` の `外部モデル（pair）: 使う`）が有効なときだけ別会社モデルを使い、無効時は会話経緯を渡さない同一社の独立サブエージェントで採点するか「別会社 judge 未実施」と明記したうえで、基準未達の散文を削除する。

出典: 強さの階層・学びの 3 値仕分け・散文の盲検アブレーションは pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は `skills/principles/references/pstack-LICENSE.txt`）の `skills/correct/SKILL.md`・`skills/reflect/SKILL.md`・`skills/no-prose/SKILL.md` を参考にした。
