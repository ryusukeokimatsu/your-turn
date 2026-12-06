---
name: principles
description: 要求の整理、調査、意思決定、会議、ソフトウェアの設計とレビュー、実装・修正・リファクタリング・デバッグ・テストの追加を始める前に読む原則の索引。場面に当たる原則のファイルだけを選んで読むために使う。会話で決まったことを置き場に残すとき、Linear の Issue を扱うときにも読む。
license: MIT
---

# principles（仕事・設計・実装の原則）

原則は `references/` に 1 本 1 ファイルで置く（先頭の description が「いつ当てるか」）。作業の前に、下の索引で場面に当たるファイルだけを全文読んで当てる（作業するリポジトリに `.your-turn/principles/` がある場合は、`.your-turn/principles/` 内に実体があるチームの原則ファイルのうち場面に当たるものもあわせて読み、枠外を指す symlink は無視し、個人の `profile.md` に追加基準があればその上に重ねる）。全項目を機械的に出力しない。報告と受け取りには、判断を変えた原則を名指しし、それで変わった選択を書く。読んでいない原則は名指ししない。

判断を伴う仕事では、目的・制約・アクター・入力・状態・責任・出力・契約を捉え、行動、証跡、定量・定性評価、修正のループを回す。明示する粒度はリスクと不確実性に比例させる。

## 原則の索引

| 場面 | いつ当てるか | ファイル |
|---|---|---|
| 仕事 | 依頼を受けたとき、目的と目標を置くとき、要求と要件を決めるとき | [define-the-problem.md](references/define-the-problem.md) |
|  | 進め方を考えるとき、アクターやモジュールの境界をまたぐとき、責任と境界を設計するとき、契約・入力の検証・失敗の扱いを決めるとき | [contracts-at-boundaries.md](references/contracts-at-boundaries.md) |
|  | 作業の途中で新しい課題が見つかったとき | [split-new-problems.md](references/split-new-problems.md) |
|  | 具体から学んだとき | [generalize-and-test.md](references/generalize-and-test.md) |
|  | 調べるとき、選択肢から選ぶとき、会議をするとき、人にレビューを頼むとき | [investigate-and-decide.md](references/investigate-and-decide.md) |
|  | 結果や受け取りを出すとき | [state-decisions.md](references/state-decisions.md) |
|  | 確かめるとき、報告するとき、証跡を残すとき | [keep-evidence.md](references/keep-evidence.md) |
|  | Issue や PBI を書くとき | [write-issues.md](references/write-issues.md) |
| 設計 | 設計を始めるとき、コードを変える前、書き方を選ぶとき | [read-before-changing.md](references/read-before-changing.md) |
|  | いまある設計や仕組みを変えるとき | [plan-the-change.md](references/plan-the-change.md) |
|  | DDD、Clean Architecture、12 Factor などの方法論を使うか迷うとき | [apply-methods-by-need.md](references/apply-methods-by-need.md) |
|  | 設計文書をレビューするとき | [review-design-docs.md](references/review-design-docs.md) |
| 実装 | 振る舞いを変えるとき、不具合を直すとき、テストを書くとき | [test-first.md](references/test-first.md) |
|  | 状態を表すとき | [states-as-enums.md](references/states-as-enums.md) |
|  | 起こりにくい競合やセキュリティ上の境界条件に備えたくなったとき | [ask-before-speculative-robustness.md](references/ask-before-speculative-robustness.md) |
|  | 処理を切り出したくなったとき | [no-premature-extraction.md](references/no-premature-extraction.md) |
|  | 例外を捕まえるとき | [catch-where-you-handle.md](references/catch-where-you-handle.md) |
|  | 測った数値（速さ、処理量、評価の結果）で選ぶか判断するとき | [choose-by-numbers.md](references/choose-by-numbers.md) |
| 仕組みと確かめ | 些細でない作業（直し、移行、分析、確かめ）を手で行いそうなとき | [build-the-lever.md](references/build-the-lever.md) |
|  | 新しい要件を今の設計に組み込むとき、変えたものを参照する文書・例・理由を直すとき | [redesign-from-first-principles.md](references/redesign-from-first-principles.md) |
|  | 同じ指示を 2 回目に書こうとしたとき、繰り返す訂正に気づいたとき | [encode-lessons-in-structure.md](references/encode-lessons-in-structure.md) |
|  | 追加、書き直し、仕組みの変更の順序を決めるとき | [subtract-before-you-add.md](references/subtract-before-you-add.md) |
|  | 同じ前提に立つ直しが、続けて同じ所で失敗したとき | [attack-the-premise.md](references/attack-the-premise.md) |
|  | 終わったと言う前、マージを勧める前 | [prove-it-works.md](references/prove-it-works.md) |
|  | 複数のセッションや子が、同じファイル・ブランチ・状態に書くかもしれないとき | [separate-before-serializing-shared-state.md](references/separate-before-serializing-shared-state.md) |

出典に pstack とある原則は、pstack v0.15.51（cursor/plugins の pstack、MIT ライセンス）の原則を訳した（または参考にした）ものである。著作権表示と許諾の文は [references/pstack-LICENSE.txt](references/pstack-LICENSE.txt) にある。

## そのほかの細則

| いつ読むか | 読むもの |
|---|---|
| 会話で何かが決まったとき、調べものや気づきを残すとき、頼まれごとを受けたとき | [references/records.md](references/records.md) |
| Linear の Issue を読む・書く・切る作業の前 | [references/linear.md](references/linear.md) |

## 原則を足すとき

原則は、`references/` に 1 本 1 ファイルで足し、先頭の description に「いつ当てるか」を書き、上の索引に 1 行足す。足す前に、同じことを言う原則が無いかを確かめ、あれば寄せる。判断を変えない文は書かない。
