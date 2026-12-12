# YOUR TURN!!! 詳細ガイド：仕組みの内訳

実行モデル・信頼境界の前提と、各ルールを決定的なコードとプロンプト手順のどちらが担っているかの対応表です。

## 実行モデルと信頼境界

- **ラウンド制の実行**: 収集と実行はバックグラウンドの常時監視ではなく、チャットで「さあやるぞ」「答えた」と声をかけた回ごとに進むラウンド制です。
- **停止条件の安全下限**: 止まる条件は同梱の 4 条件を安全の下限とし、個人の追加条件をその上に単調増加で重ねます。
- **ガードレールと実行時異常の扱い**: 同梱フック・承認レコードは承認確認漏れや単純再試行による誤操作を防ぐガードレールであり、悪意あるエージェントに対するセキュリティのサンドボックスではありません。`yt.py approval --chat-approved` は自己申告です。`PreToolUse` の 3 種 4 フック（`board-guard`・`stop-gate` × 2・`path-guard`）は `hooks/hooks.json` で `"onFailure": "block"` を指定し、フックプロセスの起動失敗・import エラー・非 0 終了・タイムアウト時は素通りさせずブロック側へ倒します（スクリプト内部で捕捉される例外や旧版 Claude Code・フック未起動時の fail-open は `yt.py setup check` の検査範囲外です）。`yt.py setup check` は前提コマンド・設定構文・`hooks.json` 配線・`yt.py hook session-start` 単体出力を検査し、実行時の fail-open は検知しません。
- **外部ツール固有の安全境界は使うリポジトリ側で育てる**: クラウド／Kubernetes CLI の環境分離、ブランチ保護、DB マイグレーションのロック検査、PR チェックリスト強制など外部ツールやプロジェクトに固有の制御は、YOUR TURN!!! 本体の自前パーサで追いかけません。本体は極小の標準形以外を確認画面へ倒し、繰り返し発生する確認は `/your-turn:retro` を通じて対象リポジトリの CI・Rulesets・Environments・lint・`CODEOWNERS` へ昇格提案します。
- **版管理と互換性**: 版番号は変更ごとに上がり、後方互換性の約束はまだありません。

## 強制手段の対応表

| 主張・ルール | 強制の層 | コード・検査の強制手段 | 手順指示の境界 |
|---|---|---|---|
| **承認なき merge・force push・デプロイ・外部投稿の遮断** | コード＋手順指示 | `scripts/yt.py` · `scripts/yt/stop_gate.py` · `scripts/yt/approval.py` · `scripts/yt/packs/github.py` · `scripts/stop-gate.test.sh` — `gh pr merge`・`gh api pulls/*/merge`・force push・主要デプロイ CLI・PR レビューとコメント・Issue クローズ・外部書き込み系 MCP を `~/.local/state/your-turn/approvals/` の 2 相一回限りトークン（`PreToolUse` で仮予約し、`PostToolUse` およびツール開始後の `PostToolUseFailure` では fail-closed で確定削除。`AVAILABLE` へ戻すのは未実行の `PreToolUse` 一部承認ロールバックのみ）が無いときは `permissionDecision: "ask"`（SHA 省略や `--auto`、承認発行コマンド同居は `deny`）で停止する。自動許可（`permissionDecision: "allow"`）は、メタ文字・リダイレクト・heredoc を含まない単一標準コマンド 2 パターン（`gh pr merge <N> -R <owner/repo> ... --match-head-commit <SHA>`、`git push --force-with-lease origin <branch>`）かつボード由来（`--from-board`, `boardScoped=True`）トークン一致時のみに限定し、外部投稿・デプロイ・MCP・複合コマンド・`--chat-approved` は外部 CLI/MCP 仕様を深追いせずパススルー（Claude Code 本体の確認）へ委ねる。PR マージは 40〜64 桁 head SHA の厳密一致を強制し、head SHA が変化した場合は再確認を要求する（自動マージは対象リポジトリの GitHub Auto-merge / Merge Queue 等に委ねる） | 未列挙の独自 CLI・外部ツール固有の環境分離やブランチ保護（対象リポジトリの CI / Rulesets / Environments / 権限へ委譲）・`--chat-approved` の誠実な運用・方針変更や範囲逸脱の意味判定: [stop-rules.md](../skills/board/references/stop-rules.md) |
| **状態・設定ファイル保護と未 push コミット検出** | コード | `scripts/yt/path_guard.py` · `scripts/yt/stop_check.py` · `hooks/hooks.json` · `scripts/yt-path-guard.test.sh` · `scripts/yt-stop-check.test.sh` — `Edit|Write|MultiEdit` による内部状態ファイル・ディレクトリ（`approvals/`・`stop-check/`・`decisions-*.jsonl`・`retro-state.json`・`item-snapshots.json`・`board-guard/`）への直接編集を `deny`（利用者の `retro/` 等の個人サブディレクトリは許可）・設定ディレクトリを `ask`、セッション中に `git commit` した上流追跡付きリポジトリの未 push コミット残存を `Stop` で 1 回通知 | Git 追跡外ブランチや作業外変更の扱い |
| **ボードの返事欄偽造・根拠なき推奨・ペアに当てていない decide の推奨・下書きなき投稿承認の遮断** | コード | `scripts/yt/board_guard.py` · `scripts/yt-board-guard.test.sh` — 返事欄と手で並べた位置 `userAfter`・`userMovedAt` への AI 書き込み・未来時刻・原典と `detail` 内の具体的根拠の双方を欠く推奨（URL のみアリバイを含む）・全文下書きを欠いた外部投稿承認・構造化 `pair` 欄（`peer` / `outcome` / `exempt` 等）または決まった形の 1 行 `ペア: 相手=… / 採否=…`（または `ペア: 対象外=…`）を欠く decide のおすすめ（`残す先:` のある項目、`column` 省略 `update` も既存文書から実効値を検証）を再試行込みで `deny` | 根拠の妥当性・文章の読みやすさ: `skills/board/SKILL.md`。decide のペア証跡は構造化 `pair` 欄または 1 行 `ペア:` の形式・相手（空・自分・呼べなかった相手でないこと）・採否語の妥当性までを機械検証し、指摘ごとの採否の妥当性や意味内容は手順指示で担保する |
| **集約の証跡と未確認発生源・計測日超過の検出** | コード＋スキーマ検査＋手順指示 | `scripts/yt/board.py` · `scripts/yt/board_check.py` · `scripts/yt/packs/github.py` · `skills/board/assets/board.html` | MCP ツールの呼び出し手順: `skills/board/playbooks/collect.md` |
| **不変な判断履歴・採用率と撤回率・未集計履歴に基づく振り返り案内判定・読み取り専用棚卸し** | コード＋人間確定 | `scripts/yt/decisions.py`（`yt.py retro nudge`・`insights`・`watch` を含む） · `scripts/yt/retro_collect.py` · `scripts/yt/retro_reversals.py` · `scripts/yt/retro_metrics.py` · `scripts/yt/retro_audit.py` · `scripts/yt-decisions.test.sh` · `scripts/yt-retro-audit.test.sh` | 曖昧候補・再浮上候補の確定・剪定の承認・盲検アブレーション実施: `skills/retro/SKILL.md` |
| **手順変更の再現可能な盲検 A/B 評価ハーネス** | コード＋人手確認 | `evals/decide-pair-review/run.py` · `evals/decide-pair-review/probes/` · `evals/decide-pair-review/rubric.md` — `decide` 手順のペアレビュー段の効果を凍結プローブと伏せ字採点で比較する開発者向け評価ハーネス | 採点根拠の妥当性確認と残置判断: `evals/decide-pair-review/README.md` |
| **プロフィール注入と世代移行** | コード | `scripts/yt/session_start.py` · `scripts/yt/setup_migrate.py` | 個人ルールや優先規則の遵守: `skills/setup/SKILL.md` |
| **初期設定の構文・配線・到達性の自己点検** | コード | `scripts/yt/setup_check.py` · `scripts/yt-arch.test.sh` | セッション内の `read_db` 実疎通確認: `skills/setup/SKILL.md` |
