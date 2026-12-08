# YOUR TURN!!! 詳細ガイド：仕組みの内訳

実行モデル・信頼境界の前提と、各ルールを決定的なコードとプロンプト手順のどちらが担っているかの対応表です。

## 実行モデルと信頼境界

- **ラウンド制の実行**: 収集と実行はバックグラウンドの常時監視ではなく、チャットで「さあやるぞ」「答えた」と声をかけた回ごとに進むラウンド制です。
- **停止条件の安全下限**: 止まる条件は同梱の 4 条件を安全の下限とし、個人の追加条件をその上に単調増加で重ねます。
- **ガードレールと fail-open**: 同梱フック・承認レコードは承認確認漏れや単純再試行による誤操作を防ぐガードレールであり、悪意あるエージェントに対するセキュリティのサンドボックスではありません。`approval.py --chat-approved` は自己申告です。フックの想定外エラーは作業不能を防ぐため fail-open になります。`self-check.sh` は前提コマンド・設定構文・`hooks.json` 配線・`session-start.sh` 単体出力を検査し、実行時の fail-open は検知しません。
- **版管理と互換性**: 版番号は変更ごとに上がり、後方互換性の約束はまだありません。

## 強制手段の対応表

| 主張・ルール | 強制の層 | コード・検査の強制手段 | 手順指示の境界 |
|---|---|---|---|
| **承認なき merge・force push・デプロイ・外部投稿の遮断** | コード＋手順指示 | `hooks/stop-gate.sh` · `skills/flow-board/scripts/stop-gate-check.py` · `skills/flow-board/scripts/approval.py` · `scripts/stop-gate.test.sh` — 列挙された `gh pr merge`・`gh api pulls/*/merge`・force push・主要デプロイ CLI・PR レビューとコメント・Issue クローズ・Slack や Chatwork や Gmail 送信・参加者付き予定作成を `~/.local/state/your-turn/approvals/` の一回限りトークンが無いときは、`permissionDecision: "ask"` でユーザーに画面で確認し、`claude -p` では確認画面が出せないため、権限要求を受ける仕組みが無ければ実行しない。PR マージは 40〜64 桁 head SHA 束縛と `--match-head-commit` / `sha` 一致を発行時・消費時の両方で強制する（SHA を指定しないマージは、承認記録が無ければ画面で確認せず拒否する） | 未列挙の独自 CLI・`--chat-approved` の誠実な運用・方針変更や範囲逸脱の意味判定: [stop-rules.md](../skills/flow-board/references/stop-rules.md) |
| **ボードの返事欄偽造・根拠なき推奨・下書きなき投稿承認の遮断** | コード | `skills/flow-board/scripts/board-guard.sh` · `skills/flow-board/scripts/board-guard.test.sh` — 返事欄と手で並べた位置 `userAfter`・`userMovedAt` への AI 書き込み・未来時刻・原典リンクの無い推奨・全文下書きを欠いた外部投稿承認を再試行込みで `deny` | 根拠の妥当性・文章の読みやすさ: `skills/flow-board/SKILL.md` |
| **集約の証跡と未確認発生源・計測日超過の検出** | コード＋スキーマ検査＋手順指示 | `skills/flow-board/scripts/board.py` · `skills/flow-board/scripts/board-check.py` · `skills/flow-board/assets/board.html` | MCP ツールの呼び出し手順: `skills/flow-board/playbooks/collect.md` |
| **採用率・撤回率の自動集計、散文ルールの棚卸し** | コード＋人間確定 | `skills/flow-retro/scripts/collect.py` · `skills/flow-retro/scripts/reversals.py` · `skills/flow-retro/scripts/metrics.py` | 曖昧候補の確定・剪定の承認・盲検アブレーション実施: `skills/flow-retro/SKILL.md` |
| **プロフィール注入と世代移行** | コード | `hooks/session-start.sh` · `skills/setup/scripts/migrate-defaults.py` | 個人ルールや優先規則の遵守: `skills/setup/SKILL.md` |
| **初期設定の構文・配線・到達性の自己点検** | コード | `skills/setup/scripts/self-check.sh` | セッション内の `read_db` 実疎通確認: `skills/setup/SKILL.md` |
