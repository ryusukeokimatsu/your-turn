# YOUR TURN!!! 仕組みと承認の境界

止める操作の判定、承認で防ぐ範囲と防がない範囲、対応する実装ファイルをまとめます。詳細な条件はコードとテストが正本です。

## 前提

- 本人のマシン・本人のアカウントで 1 人が使う個人用ガードレールであり、悪意ある攻撃者を閉じ込めるサンドボックスではない。
- 承認の目的は、本人が意図していない外部操作を AI が勝手に実行しないことと、ボードで選んだ操作が二重の確認ダイアログなしに 1 回で進むことにある。
- 収集と実行は常駐せず、「さあやるぞ」「答えた」やボードの「Send to Claude」の合図ごとに進む。
- 止まる条件は [stop-rules.md](../skills/board/references/stop-rules.md) の 4 条件を下限とし、個人設定はその上に足すだけで緩めない。
- コード差分の保護・環境分離・ブランチ保護・DB マイグレーション検査など対象プロジェクト固有の安全境界は、対象リポジトリの CI・Rulesets・Environments・必須レビュー・`CODEOWNERS` に置く。

## 停止ゲートの判定

停止ゲート（`scripts/yt.py` の `hook stop-gate`）は、Bash と MCP の呼び出しを実行前に判定します（`~/.config/your-turn/config.json` 作成前は動作しません）。会話の発言は承認の根拠にしません。

| 場合 | 返すもの |
|---|---|
| ボードの承認記録と種類・対象・構造値が一致する単一の操作（先頭 `cd <dir> &&`・`"$(cat <<'EOF'...)"`・末尾 `2>&1` を含む）、またはプラグイン自身の単一 `yt.py exec <承認ID>` | `allow`（通常操作は 1 回消費、`config_edit` と AWS 範囲束縛 `aws-delete` / `aws-deploy` は当該返事が有効なあいだ承認範囲内を通す） |
| 承認記録はあるが、種類・構造値（`kind` / `value`）・マージ先 `base`・承認時点の head SHA（`--match-head-commit`）・CI 条件・実行状態が合わない | `deny` |
| ボードに無い操作、複数の停止対象操作の抱き合わせ | `ask`（`worker-mode` 登録済みの作業セッションでは確認画面を出さず `deny`） |
| 停止の対象でない操作 | 何も返さない（Claude Code 標準の権限確認に従う） |

停止の対象は次の 4 種類です。

- **マージ**: PR のマージと自動マージ設定（`gh pr merge`・`gh api`・GitHub MCP・Linear MCP `merge_diff`）
- **強制 push**: `git push --force` など履歴を書き換える push
- **反映・削除**: デプロイ CLI・タスクランナー、AWS CLI の削除・停止系（`delete-*`・`remove-*`・`terminate-*`・`deregister-*`・`disable-*`・`detach-*`・`stop-*`・`s3 rm/rb`）と反映・権限変更系（`cloudformation deploy/execute-change-set`・`ecs update-service`・`iam put-*-policy/attach-*` 等。`describe-*`・`list-*`・`get-*`・`wait` 等の読み取りは対象外）、`gh workflow run|enable|disable` と `gh api` の workflow dispatches / `pending_deployments`（環境承認）、`gh release` の作成・編集・削除・アセット操作、Issue 削除、Remote セッション削除
- **外部への書き込み**: PR レビュー・コメント・ラベル付与、Issue 作成・クローズ・完了系状態変更、チャット送信・投稿、参加者つき予定の作成

次の操作は承認なしで通ります（別ホスト指定・ラッパー越し・`bash -c` や任意のコマンド置換内・複数操作の抱き合わせを除く）。

- `config.json` の `personalRepos` に登録した自分専用リポジトリへの `gh issue create|comment|edit`
- `gh pr create`・`gh pr edit`（題名・本文のみ）・PR ブランチへの `base` 取り込み（`PUT repos/<owner>/<repo>/pulls/<番号>/update-branch`）・自分自身の `assignees` 追加と同等な `gh api` 呼び出し
- 自分の PR で、bot と自分だけが発言しているレビュースレッドへのメンション（`@`）なし返信
- Linear の既存 Issue への、メンションなし新規コメント（`issueId` と `body` のみ。メンション・既存コメント書き換え・スレッド返信などの条件外は二重承認を避けるため `deny` で止め、ボード掲載を促す）

## 承認記録と構造化実行

- 窓口は `yt.py approval grant --from-board <項目ファイル>` で、`read_db` で書き出したボードの保存済み返事と選んだ選択肢の `choiceBindings` から操作ごとの承認記録を `~/.local/state/your-turn/approvals/` に作る（ローカルの写し単体からの項目 ID 発行は行わず、古い書き出しファイルを渡された場合も最新の写しと照合して処理済み返事を拒否する）。補足（`replyNote`）があれば記録の `evidenceNote` と出力の `replyNote` に残し、AI が補足を読んでメモ・証跡ならそのまま実行し、条件変更や質問なら TODO で聞き直す。
- 承認済みの GitHub 操作（マージ・レビュー・コメント・起票・クローズ・ラベル・レビュアー・`gh release` の下書き公開／作成／削除）は `yt.py exec <承認ID>` が操作種別の対応表から直接引数を組んで検証・実行する（`gh release edit` による公開は対象がまだ `draft` でタグが一致することを実行直前に確かめる。`config.json` の `execPreflight` で事前検査コマンドも挟める）。Slack MCP やデプロイ CLI など表に無い操作も、同じ承認記録で停止ゲートが単一操作を直接 `allow` する。
- 記録は時間では切れず、返事の取り消し・項目の書き換え・処理完了（`handled`）で失効する（ローカルの `write_db` は `board-guard` が即座に写しと完了済み記録を更新し、ブラウザ上の取り消しは次回の読み直し時に反映される）。
- PR のマージはマージ先 `base` ブランチが返事時点（`state`）と一致し、`--match-head-commit` が GitHub 上の現在の head SHA（40 桁）と一致したうえで、現在の head が返事時点の `headSha` と一致する（または現在の `base` を取り込んだだけで 3-dot 正規化 diff が不変かつ現在 head の CI が緑である）ときだけ通す（`"when": "ci-green"` は加えて常に CI 全通過を要求。PR 自身の差分が 1 バイトでも変わったときは最新の `state` で選び直す）。
- 実行後フック（`stop-gate-post`・`stop-gate-failure`）が状態を更新する。送信先が拒否した失敗は再試行でき、結果不明（タイムアウト等）の操作は送信先を確認して `yt.py approval resolve` するまで止まる。`approval resolve --done` で完了にした操作と確認根拠（`--evidence`）は、承認記録ファイルが失効・削除されたあとも `~/.local/state/your-turn/resolved-approvals.jsonl` に追記保持される。

## 防ぐもの・防がないもの

**防ぐもの**
- 選んだ選択肢・操作の種類・対象・構造値（レビュー種別、ラベル名・レビュアー名、`close` の状態／理由、Release のサブコマンドとタグ、マージ先 `base` ブランチと返事時点の PR head SHA）と異なる外部操作の実行
- 未承認の外部操作や、複数の停止対象操作を抱き合わせた実行
- 処理済みの返事や同一承認記録の使い回し（1 回の承認につき 1 回だけ実行）

**防がないもの**
- 投稿・コメント・起票の散文テキストの完全一致照合（文面の正確な反映はボード下書きを使う `yt.py exec` に任せ、直接コマンド実行時の文面変更は停止ゲートでは照合しない）
- 本人による意図的なフック迂回、その場の確認（`ask`）での承認、本人設定の自動許可、ローカル状態やボード DB の改ざん
- フックが動かない環境（Codex・Antigravity 単体利用など）やフック内部の捕捉済み例外による素通り（`PreToolUse` は `onFailure: "block"` で異常終了・タイムアウトを遮断する。`yt.py setup check` は実行時の素通りを検知しない）

## 主な実装ファイル

| 役割 | 実装 |
|---|---|
| 承認記録・構造化実行・停止ゲート | `scripts/yt/approval.py` · `scripts/yt/exec_op.py` · `scripts/yt/stop_gate.py` · `scripts/yt/packs/github.py` |
| 設定・内部状態の保護と未 push 検知 | `scripts/yt/path_guard.py` · `scripts/yt/stop_check.py` |
| ボード書き込み検査・項番・状態遷移 | `scripts/yt/board.py` · `scripts/yt/board_guard.py` · `scripts/yt/board_check.py` · `skills/board/assets/board.html` |
| 判断履歴・振り返り集計・停止ログ | `scripts/yt/decisions.py` · `scripts/yt/retro_reversals.py` · `scripts/yt/retro_metrics.py` · `scripts/yt/retro_audit.py` · `scripts/yt/stop_log.py` |
| セッション開始注入・初期設定点検 | `scripts/yt/session_start.py` · `scripts/yt/setup_check.py` |
