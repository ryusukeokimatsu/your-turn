## 目的 / Purpose



## 変更の種類 / Change Type

- [ ] 不具合修正・リファクタリング・ドキュメント改善 / Bug fix, refactoring, or docs improvement
- [ ] スキル・フック・スクリプトの機能変更 / Skill, hook, or script feature change
- [ ] 自分の環境で育ったルールのデフォルトへの提案 / Proposing a workflow rule for defaults

## 計測値（育ったルールの提案と、`skills/` の手順の変更） / Metrics (rules proposed for defaults, and changes to `skills/` procedures)

- [ ] 実測値を本文に添えた（対象の種類・件数と期間・採用率と採用後の手戻り/撤回） / Measured numbers attached (decision category, sample size & period, adoption rate & post-adoption reversals)
- [ ] 未計測の提案である（本文に「未計測の提案」と書き、`測り方:` の行か「測り方」の見出しで、導入後に何をどう数えるかを書いた。`skills/` の手順を変える PR では必須） / Unmeasured proposal (write "Unmeasured proposal" in the body and how to measure under a `How to measure:` line or heading; required for PRs that change `skills/` procedures)
- [ ] 該当しない（`skills/` の手順・スキル（`SKILL.md`・`playbooks`・`references` など）を変えない、不具合修正・機能改善・ドキュメントのみ等。手順・スキルを変える PR は選べない。CI の `pr-metrics` が止める） / N/A (no change to `skills/` procedures or skills; bug fix, general improvement, or docs only. PRs that change skills cannot pick this; the `pr-metrics` CI check fails)

<!-- 承認まわりの複雑さ上限（scripts/check-approval-complexity.py）を変える PR だけ、次の見出しを足して、塞ぐ穴と増えた文字数（下げるだけならその旨）を書く。CI の pr-metrics が確かめる。
## 上限の変更 / Cap change
-->

<!-- 検査・フックを足す PR（scripts/check-*.py、hooks/ のテスト以外のファイル、scripts/yt/*guard*.py を新しく足すか、hooks/hooks.json に command を足す）だけ、次の 2 行を書く。CI の pr-metrics が確かめる。
外せるもの: <外した検査・フック、または外せない理由 / Removable checks: what was removed, or why nothing could be>
守るシナリオ: <*.test.sh の「テスト名」 / Protected scenario: the test name of the scenario it protects>
-->

## ローカル検証 / Local Checks

- [ ] `CONTRIBUTING.md` の「3. 手元での検証」の全コマンドが終了コード `0` で通過した / All local check commands in `CONTRIBUTING.md` passed
