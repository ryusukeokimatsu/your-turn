---
name: retro
description: ユーザーと AI の仕事の回し方を振り返る。セッションの記録と判断履歴から、ユーザーが AI に入れた注意や差し戻しを数え、2 回以上繰り返したものを、原因を確かめていちばん安く防げる場所で守らせる案にする。ユーザーが `/your-turn:retro` で呼んだときだけ起動する。
disable-model-invocation: true
license: MIT
---

# retro（仕事の回し方を振り返る）

決まりの文は読み飛ばされても何も起きない。同じ注意を 2 回受けたら、原因を確かめて、いちばん安く防げる場所で守らせる。決めごとを振り返りまで持ち越す待ちは作らず、効きを数える直しは入れた時点で YOUR TURN!!! の `waitFor` に計測日を書く（計測日が来た項目の扱いは board スキルの `playbooks/collect/waiting.md`）。

## 手順

1. **期間と置き場を決める。**
   - `~/.your-turn/config/profile.md` の「振り返りの置き場」を読む（`なし`・`none` ならファイルを作らず会話とボードで進め、未記載なら作成か `なし` かを聞く）。
   - 前回文書があればその日から、無ければ開始日を聞く。「メモの置き場」がフォルダ指定なら未処理の仕組み直し案も読む。

2. **材料を集める。** 日付境界がぶれないよう、実行環境のローカルタイムゾーン（例: `--tz +09:00`）を各コマンドで揃えて渡す。生の会話を含む出力先は **リポジトリ外の一時フォルダ** に置く。
   - ボードがあれば `read_db`（`out_dir` に一時フォルダを指定）で `items` と `archive` を書き出す。
   - `yt.py retro insights --since <始める日> --tz <TZ>`（ボード書き出しがあれば `--board <一時フォルダ>` を付与し、前回カーソル以降のみを見るときは `--since` の代わりに `--since-cursor` を使う）を実行し、判断履歴（`~/.your-turn/state/decisions-YYYY-MM.jsonl`）の推奨採用率・非採用一覧・4 象限・委譲マップ・不要提案の発生源・ルール監視（`watches`）を取得する。
   - 対象期間のボード回答が 1 件以上ある場合は `yt.py retro reversals --since <始める日> --tz <TZ> --profile ~/.your-turn/config/profile.md --json <一時フォルダ>/reversals.json`（ローカル `--repo` があれば付与）を実行し、判定ウィンドウ経過後の確定撤回率・早期確定・曖昧候補を取得する（ボード回答が 0 件の期間はスキップして次の `retro audit` へ進む）。
   - `yt.py retro audit --since <始める日> --tz <TZ> --out-messages <一時フォルダ>/messages.jsonl` を実行し、未使用の MCP・スキル・`permissions.allow`、フック発火数（`hookFires` / `zeroFireHooks`）、および期間内の人の発言一覧を取得する。
   - `messages.jsonl` から人の注意発言・複数往復で合意した設計判断・自律実行の失敗・メモの学び候補（`Accepted` / `Rejected` / `Backlog`）を拾う。

3. **撤回候補とボード外の合意・失敗を確定する。**
   - 注意を原因の種類ごとに数える。
   - `reversals` の曖昧候補は AI が単独で確定せず、**人が 1 件ずつ手戻りだったかを確定**する。撤回確定の全項目に人が原因（`判断ミス` / `材料ミス` / `状況変化`）を付け、`--cause <項目ID>=<原因>` を足して `yt.py retro reversals` を再実行する（件数集計は出さず、迷った項目と 3 分類外は人に聞く）。
   - 未記録の自律実行の失敗（`failed_autonomy`）や会話での重要合意（`agreed`）があれば、人に確認したうえで `yt.py retro record --kind <failed_autonomy|agreed|other_decision> --title <要約> --domain <domain> --source retro` で追記し、必要なら `retro insights` を再取得する。

4. **繰り返しを見つける。** 2 回以上出た種類（または重大な `failed_autonomy`）ごとに、いま守らせている仕組みの有無を確かめる。

5. **前に入れた直しと既存ガードレールの要否を確かめる。**
   - 計測日が来た項目、`retro insights` の `watches`（`watch` / `stop-log:<hook>` / `manual`）、`retro audit` の `hookFires` / `zeroFireHooks` ごとに、導入前後の注意件数・差し戻し件数・発火件数を比べる（principles スキルの `references/choose-by-numbers.md` に従い、導入前のばらつき幅と変更後の平均を比較する）。
   - 再発 1 件以上（🔴）の `watch` は手順 6 で機械的検査へ押し下げる。期間内発火 0 件（⚪）のフック・過剰摩擦を生むガード・機械計測の無い `manual` ルールは不要になっていないか点検し、定着または撤去した `watch` は `yt.py retro watch close <id> --reason <理由>` で閉じる。
   - **仕組みを足した直し**: 変更後の平均が幅の外で良くなっていれば残して待ち項目を DONE にし、それ以外（幅の中・悪化・計測不可）は外す案を TODO に出して人が決める。
   - **仕組みを外した直し**: 変更後の平均が幅の外で悪くなっていれば戻す案を出し、それ以外はそのまま維持する。

6. **案を作る（還元と廃止の両方向）。**
   - 2 回以上出た種類には散文を足さず、原因（欠落／未読／構造不備／`description` 不足）を切り分け、次の優先順で防ぐ案を作る:
     1. **対象リポジトリや開発組織の構造・型・CI・Rulesets・Environments・lint・`CODEOWNERS` への PR**
     2. **テスト、または Claude Code の `permissions` / `autoMode` / 個人フック**
     3. **機械化できない判断だけ文書**
   - 追加したガードレールや文書ルールは `yt.py retro watch add --id <ID> --label <説明>`（ボード判断は `--signal watch --match <正規表現> [--seed-id <項目ID>]`、フックは `--signal stop-log:<hook>`、機械計測不可は `--signal manual`、`--target <置き場>` 付き）に登録する。過去実例で失敗を検証してから入れ、一時例外には理由・期限（`YYYY-MM-DD`）・人の承認を必須として `waitFor` に期限を置く。
   - 発火ゼロのフック・陳腐化したガードレール・不要文書は、足す案より先に外す・まとめる案を出す。
   - 承認境界を広げる案には `yt.py retro reversals` の採用率・撤回率と該当 `domain` の `failed_autonomy` が 0 件であることを添える（ウィンドウの既定は **7 日**、`profile.md` の `- 撤回判定ウィンドウ:` / `- Reversal window:` で変更可。判定ウィンドウの日数がたっていない返事は、分母に入れず別記。採用された推奨への撤回チェックにのみ適用し、仕組み・方針の変更は `waitFor` の個別計測日で判定）。

7. **残して聞く。**
   - 集計結果・案（却下案も `Rejected` と理由を明記）・撤回確定項目の原因・迷った項目を、置き場フォルダ使用時は `<振り返りの日>.md` へ書く（`なし` のときは会話出力）。
   - 手順 5 の計測と案の提示まで終えた時点で `yt.py retro insights --since <始める日> --tz <TZ> --update-cursor`（`--since` 省略時は `--since-cursor --update-cursor`、個別計測を終えたボード項目があれば `--measured-item <項目ID>` 付き）を実行し、案ごとに採否を聞く。導入は承認された案のみ行う。

出典: 強さの階層・学びの 3 値仕分けは pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は `skills/principles/references/pstack-LICENSE.txt`）の `skills/correct/SKILL.md`・`skills/reflect/SKILL.md` を参考にした。
