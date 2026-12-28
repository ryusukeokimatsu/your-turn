## 目的 / Purpose



## 変更の種類 / Change Type

- [ ] 不具合修正・リファクタリング・ドキュメント改善 / Bug fix, refactoring, or docs improvement
- [ ] スキル・フック・スクリプトの機能変更 / Skill, hook, or script feature change
- [ ] 自分の環境で育ったルールのデフォルトへの提案 / Proposing a workflow rule for defaults

## 計測値（育ったルールの提案と、`skills/` の手順の変更） / Metrics (rules proposed for defaults, and changes to `skills/` procedures)

- [ ] 実測値を本文に添えた（対象の種類・件数と期間・人が直した件数と自律実行の失敗の件数） / Measured numbers attached (decision category, sample size & period, counts of human corrections and failed autonomous runs)
- [ ] 未計測の提案である（本文に「未計測の提案」と書き、`測り方:` の行か「測り方」の見出しで、導入後に何をどう数えるかを書いた） / Unmeasured proposal (write "Unmeasured proposal" and how to measure under `How to measure:`)
- [ ] 該当しない（`skills/` の手順を変えない不具合修正・機能改善・ドキュメントのみ等） / N/A (no change to `skills/` procedures)

## ローカル検証・安全性 / Local Checks & Safety

- [ ] `CONTRIBUTING.md` の「3. 手元での検証」の全コマンドが終了コード `0` で通過した / All local check commands in `CONTRIBUTING.md` passed
- [ ] フック・ガードレール・CI 検査を弱める／外す変更を含む場合、その対象と理由を「目的」に明記した（含まない場合はそのままチェック） / If any hook, guardrail, or CI check is weakened or removed, its scope and rationale are explicitly documented above
