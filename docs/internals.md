# YOUR TURN!!! 詳細ガイド：仕組みの内訳

[English](internals.en.md)

実行モデル・信頼境界の前提と、各ルールを決定的なコードとプロンプト手順のどちらが担っているかの対応表です。

## 実行モデルと信頼境界

- **ラウンド制の実行**: 収集と実行はバックグラウンドの常時監視ではなく、チャットで「さあやるぞ」「答えた」と声をかけた回ごとに進むラウンド制です。
- **停止条件の安全下限**: 止まる条件は同梱の 4 条件・チームの `.your-turn/stop-rules.md`・個人の追加条件の順に単調増加で積み上がり、個人設定からは下位の停止条件を緩められません。
- **ガードレールと fail-open**: 同梱フック・承認レコード・`.your-turn/` は承認確認漏れや単純再試行による誤操作を防ぐガードレールであり、悪意あるエージェントに対するセキュリティのサンドボックスではありません。`approval.py --chat-approved` は自己申告であり、`.your-turn/` は信頼できるリポジトリで利用します。フックの想定外エラーは作業不能を防ぐため fail-open になります。`self-check.sh` は前提コマンド・設定構文・`hooks.json` 配線・`session-start.sh` 単体出力を検査し、実行時の fail-open は検知しません。
- **版管理と互換性**: 版番号は変更ごとに上がり、後方互換性の約束はまだありません。

## 強制手段の対応表

| 主張・ルール | 強制の層 | コード・検査の強制手段 | 手順指示の境界 |
|---|---|---|---|
| **承認なき merge・force push・デプロイ・外部投稿の遮断** | コード＋手順指示 | `hooks/stop-gate.sh` · `skills/flow-board/scripts/stop-gate-check.py` · `skills/flow-board/scripts/approval.py` · `scripts/stop-gate.test.sh` — 列挙された `git merge`・`gh pr merge`・`gh api pulls/*/merge`・force push・主要デプロイ CLI・PR レビューとコメント・Issue クローズ・Slack や Chatwork や Gmail 送信・参加者付き予定作成を `~/.local/state/your-turn/approvals/` の一回限りトークンなしでは再試行でも `deny` し、PR マージは 40〜64 桁 head SHA 束縛と `--match-head-commit` / `sha` 一致を発行時・消費時の両方で強制 | 未列挙の独自 CLI・`--chat-approved` の誠実な運用・方針変更や範囲逸脱の意味判定: [stop-rules.md](../skills/flow-board/references/stop-rules.md) |
| **ボードの返事欄偽造・根拠なき推奨・下書きなき投稿承認の遮断** | コード | `skills/flow-board/scripts/board-guard.sh` · `skills/flow-board/scripts/board-guard.test.sh` — 返事欄と手で並べた位置 `userAfter`・`userMovedAt` への AI 書き込み・未来時刻・原典リンクの無い推奨・全文下書きを欠いた外部投稿承認を再試行込みで `deny` | 根拠の妥当性・文章の読みやすさ: `skills/writing/SKILL.md` |
| **共通の既定へ上げる PR の、数字か未計測の明記なしの作成の遮断** | コード＋手順指示 | `skills/flow-build/scripts/promotion-guard.sh` · `skills/flow-build/scripts/promotion-guard.test.sh` — `skills/`・`hooks/`・`.your-turn/` を変える `gh pr create` と本文を変える `gh pr edit` を、本文に採用率の数字も「未計測の提案」の明記も無ければ `deny`（止まる条件を緩めると書いた本文は採用率が必須） | 試すべきかの判断: `skills/flow-board/references/stop-rules.md` の「仕組みを共通の既定へ上げる変更」 |
| **集約の証跡と未確認発生源・計測日超過の検出** | コード＋スキーマ検査＋手順指示 | `skills/flow-board/scripts/board.py` · `skills/flow-board/scripts/board-check.py` · `skills/flow-board/assets/board.html` | MCP ツールの呼び出し手順: `skills/flow-board/playbooks/collect.md` |
| **採用率・撤回率の自動集計、成果表の出力、散文ルールの棚卸し** | コード＋人間確定 | `skills/flow-retro/scripts/collect.py` · `skills/flow-retro/scripts/reversals.py` · `skills/flow-retro/scripts/outcomes.py` · `skills/flow-retro/scripts/outcomes.test.sh` · `skills/flow-retro/scripts/metrics.py` | 曖昧候補の確定・剪定の承認・盲検アブレーション実施: `skills/flow-retro/SKILL.md` |
| **較正資産の Artifact 外への持ち出しと復元** | コード | `skills/flow-retro/scripts/calibration.py` · `skills/flow-retro/scripts/calibration.test.sh` | SHA-256 マニフェストとパス境界検証つきで自己完結 |
| **チーム初期値の注入・世代移行・編集前ナッジ** | コード＋手順指示 | `hooks/session-start.sh` · `skills/writing/scripts/skill-nudge.sh` · `skills/setup/scripts/migrate-defaults.py` | 注入された原則・停止下限の遵守: `.your-turn/stop-rules.md` · `.your-turn/principles/` |
| **初期設定の構文・配線・到達性の自己点検と履歴推定** | コード | `skills/setup/scripts/self-check.sh` · `skills/setup/scripts/estimate-profile.py` | セッション内の `read_db` 実疎通確認: `skills/setup/SKILL.md` |
