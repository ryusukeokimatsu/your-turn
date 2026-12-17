# YOUR TURN!!! 仕組みと承認の境界

止める操作の判定、承認で防ぐ範囲と防がない範囲、対応する実装ファイルをまとめます。詳細な条件はコードとテストが正本です。

## 前提

- 本人のマシン・本人のアカウントで 1 人が使う個人用ガードレールであり、悪意ある攻撃者を閉じ込めるサンドボックスではない。
- 承認の目的は、本人が意図していない外部操作を AI が勝手に実行しないことにある。
- 収集と実行は常駐せず、「さあやるぞ」「答えた」やボードの「Send to Claude」の合図ごとに進む。
- 止まる条件は [stop-rules.md](../skills/board/references/stop-rules.md) の 4 条件を下限とし、個人設定はその上に足すだけで緩めない。
- 環境分離・ブランチ保護・DB マイグレーション検査など対象プロジェクト固有の安全境界は、対象リポジトリの CI・Rulesets・Environments・lint・`CODEOWNERS` に置く。

## 停止ゲートの判定

停止ゲート（`scripts/yt.py` の `hook stop-gate`）は、Bash と MCP の呼び出しを実行前に判定します（`~/.config/your-turn/config.json` 作成前は動作しません）。会話の発言は承認の根拠にしません。

| 場合 | 返すもの |
|---|---|
| ボードの承認記録に一致する単一の操作（または単一の `yt.py exec <承認ID>`） | `allow`（1 回だけ通す） |
| 承認記録はあるが、版・文面・実行状態が合わない | `deny` |
| ボードに無い操作、複数の停止対象操作の抱き合わせ | `ask`（`worker-mode` 登録済みの作業セッションでは確認画面を出さず `deny`） |
| 停止の対象でない操作 | 何も返さない（Claude Code 標準の権限確認に従う） |

停止の対象は次の 4 種類です。

- **マージ**: PR のマージと自動マージ設定（`gh pr merge`・`gh api`・GitHub MCP・Linear MCP `merge_diff`）
- **強制 push**: `git push --force` など履歴を書き換える push
- **反映・削除**: デプロイ CLI・タスクランナー、`gh release` の作成・編集・削除・アセット操作、Issue 削除、Remote セッション削除
- **外部への書き込み**: PR レビュー・コメント・ラベル付与、Issue 作成・クローズ・完了系状態変更、チャット送信・投稿、参加者つき予定の作成

次の操作は承認なしで通ります（別ホスト指定・ラッパー越し・`bash -c` やコマンド置換内・複数操作の抱き合わせを除く）。

- `config.json` の `personalRepos` に登録した自分専用リポジトリへの `gh issue create|comment|edit`
- `gh pr create`・`gh pr edit`（題名・本文のみ）・自分自身の `assignees` 追加と同等な `gh api` 呼び出し
- 自分の PR で、bot と自分だけが発言しているレビュースレッドへのメンション（`@`）なし返信
- ボードが自分の担当（`assignedToMe: true`）として集めた Linear Issue への、メンションなし新規コメント（条件外は二重承認を避けるため `deny` で止め、ボード掲載を促す）

## 承認記録と構造化実行

- 窓口は `yt.py approval grant --from-board` で、ボードの保存済み返事と選んだ選択肢の `choiceBindings` から操作ごとの承認記録を `~/.local/state/your-turn/approvals/` に作る。補足（`replyNote`）つきの返事からは記録を作らない（`approvalEvidenceUrlPrefixes` に一致する証跡 URL のみの補足を除く）。
- 承認済みの GitHub 操作は `yt.py exec <承認ID>` が承認記録の構造化データから直接引数を組んで検証・実行する（`config.json` の `execPreflight` で事前検査コマンドを挟める）。
- 記録は時間では切れず、返事の取り消し・項目の書き換え・処理完了（`handled`）で失効する（ボード上の取り消しは次回の読み直し時に反映される）。
- PR のマージは base が一致し、head SHA が承認時と同一か同一 base 上の 3-dot diff が不変のときだけ通す（`"when": "ci-green"` は加えて CI 全通過を要求）。
- 実行後フック（`stop-gate-post`・`stop-gate-failure`）が状態を更新する。送信先が拒否した失敗は再試行でき、結果不明（タイムアウト等）の操作は送信先を確認して `yt.py approval resolve` するまで止まる。

## 防ぐもの・防がないもの

**防ぐもの**
- 選んだ選択肢・対象・文面と異なる操作の実行（AI の取り違え・文面のすり替わり・未承認操作の混入）
- 承認後に対象が変化した状態での実行（PR の実質差分変化後のマージなど）
- 同一承認記録の使い回し

**防がないもの**
- 本人による意図的なフック迂回、その場の確認（`ask`）での承認、本人設定の自動許可、ローカル状態やボード DB の改ざん
- `gh release` の本文（`--notes` 等）や添付ファイル内容の照合（承認はリポジトリ・サブコマンド・タグ単位）
- フックが動かない環境（Codex・Antigravity 単体利用など）やフック内部の捕捉済み例外による素通り（`PreToolUse` は `onFailure: "block"` で異常終了・タイムアウトを遮断する。`yt.py setup check` は実行時の素通りを検知しない）

## 主な実装ファイル

| 役割 | 実装 |
|---|---|
| 承認記録・構造化実行・停止ゲート | `scripts/yt/approval.py` · `scripts/yt/exec_op.py` · `scripts/yt/stop_gate.py` · `scripts/yt/packs/github.py` |
| 設定・内部状態の保護と未 push 検知 | `scripts/yt/path_guard.py` · `scripts/yt/stop_check.py` |
| ボード書き込み検査・項番・状態遷移 | `scripts/yt/board.py` · `scripts/yt/board_guard.py` · `scripts/yt/board_check.py` · `skills/board/assets/board.html` |
| 判断履歴・振り返り集計・停止ログ | `scripts/yt/decisions.py` · `scripts/yt/retro_reversals.py` · `scripts/yt/retro_metrics.py` · `scripts/yt/retro_audit.py` · `scripts/yt/stop_log.py` |
| セッション開始注入・初期設定点検 | `scripts/yt/session_start.py` · `scripts/yt/setup_check.py` |
