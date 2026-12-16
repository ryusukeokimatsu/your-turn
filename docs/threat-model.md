# YOUR TURN!!! 仕組みと承認の境界

止める操作をどう判定し、承認で何を防ぎ何を防がないか、どの決まりをどのファイルが守っているかをまとめます。

## 前提

- 使う人は 1 人。本人のマシンで、本人のアカウントで動く。
- 承認の目的は、本人が意図していない外部操作を AI が行わないことである。攻撃者からの防御ではない。フックと承認記録はガードレールであり、悪意あるエージェントを閉じ込めるサンドボックスではない。
- 収集と実行は常駐ではなく、チャットの「さあやるぞ」「答えた」やボードの「Send to Claude」で合図した回ごとに進む。
- 止まる条件は [stop-rules.md](../skills/board/references/stop-rules.md) の 4 条件を下限とし、個人の条件はその上に足すだけで緩めない。
- 外部ツールや対象プロジェクトに固有の安全境界（環境の分離、ブランチ保護、DB マイグレーションの検査など）は本体で解析せず、対象リポジトリの CI・Rulesets・Environments・lint・`CODEOWNERS` に置く。

## 停止ゲートの判定

停止ゲート（`yt.py hook stop-gate`）は、Bash と MCP の呼び出しを実行前に判定します。`~/.config/your-turn/config.json` が無い間は働きません。

| 場合 | 返すもの |
|---|---|
| ボードの返事から作った承認記録に一致する単一の操作 | `allow`（その操作を 1 回だけ通す） |
| 記録はあるが、版・文面・実行状態が合わない | `deny` |
| ボードに無い操作、複数の操作の抱き合わせ | `ask`（その場の確認。`claude -p` などの無人実行では拒否になる。`worker-mode` で登録した作業のセッションでは `deny`） |
| 停止の対象でない操作 | 何も返さない（Claude Code 標準の権限確認に従う） |

`deny` と `ask` の理由の 1 行には、ボードのどの項目・選択肢で通るかが出ます。会話の発言は承認の根拠にしません。

停止の対象は次の操作です。Bash は各セグメントの先頭のコマンドと最小限のサブコマンドで判定します。

- **マージ**: `gh pr merge`（`--match-head-commit <SHA>` 付きのときだけ承認で通る）、`gh api` のマージ、GitHub MCP の `merge_pull_request`・`set_auto_merge`、Linear MCP の `merge_diff`（head の版を指定できないため常に `ask`）
- **強制 push**: `git push --force` など
- **反映**: デプロイ CLI・スクリプト・タスクランナー、`gh release` の `create`・`new`・`edit`・`upload`・`delete`・`delete-asset`、Issue の削除、Remote セッションの削除（`delete_session`）
- **外部への書き込み**: PR のレビューとコメント、ラベル付与、Issue の作成とクローズ（GitHub MCP の `issue_write`、Linear の完了系の状態変更を含む）、Linear MCP の `submit_diff_review`、チャットへの送信・投稿、参加者のいる予定の作成

次の操作は承認なしで通ります。

- `config.json` の `personalRepos` に書いた自分専用リポジトリへの `gh issue create|comment|edit`（`gh issue view > file`・`cat` など読むだけの処理と同じコマンドに並べても通る。承認の要る操作を並べれば、その操作で止まる）
- `gh` のサブコマンドなら止まらない書き込みを `gh api` で行うもの: PR の作成（番号の無い `repos/<owner>/<repo>/pulls` への POST。`gh pr create` と同じ）、PR の題名と本文だけの更新（`repos/<owner>/<repo>/pulls/<番号>` への PATCH で、フィールドが `title`・`body` だけ。`gh pr edit` と同じ）、自分（gh の認証ユーザー）だけを担当者に足す `repos/<owner>/<repo>/issues/<番号>/assignees` への POST（ほかの人を足すときは止まる。どれも、`--hostname` で別のホストを指すとき、`xargs` などのラッパー越しや `bash -c`・`eval`・コマンド置換の中のときは止まる）
- 自分の PR で、bot と自分（PR の作成者）だけが発言しているレビュースレッドへの返信（`gh api .../comments/<ID>/replies` と GitHub MCP の `add_reply_to_pull_request_comment`。ほかの人が 1 人でも発言していれば止まる。返信の本文に `@` があるとき、MCP でリアクションなどほかの引数を足すときも止まる）
- ボードが自分の担当として集めた Linear の Issue（項目に `assignedToMe: true`）への、人のメンション（`@`・`<user …>`・プロフィールの URL）の無い新しいコメント。メンションがあるとき、ボードに無い Issue・担当の印の無い Issue、既存のコメントの書き換え、`issueId` と `body` 以外の引数（返信の `parentId`・別の親・`bodyData` など）、Linear 以外のサーバーの同名ツールは止まり、確認画面（`ask`）は出さず `deny` にする（ボードとの二重承認にしないため。窓口がボードの TODO に載せる）。ボードで承認したコメントは、免除の対象でも承認を使う。残るリスク: 担当の印は、ボードを書くエージェントが Linear の assignee を読んで付けるもので、ユーザーの返事には結びつかない。エージェントが誤って、または注入された指示で印を付けると、その Issue への人のメンションの無いコメントは承認なしで通る

`yt.py approval worker-mode` で登録した作業のセッションでは、確認（`ask`）の代わりに `deny` で止め、理由の 1 行の先頭で、窓口に知らせてボードに載せてもらうよう促します（作業のセッションでは確認画面に答える人がいないため）。止める操作は変わりません。登録していないセッション（窓口・対話のセッション、登録を忘れた作業のセッション）は `ask` のままです。

## 承認記録

- 窓口が `yt.py approval grant --from-board` で、ボードに保存された返事から、選んだ選択肢の `choiceBindings` の操作ごとに記録を作る（`~/.local/state/your-turn/approvals/`）。
- 記録は項目・返事・項目の版・対象・文面・PR の head SHA に結び付く。時間では切れず、返事の取り消しと項目の書き換えで無効になる。ボード上の取り消しが効くのは、次にボードを読み直したとき（`read_db` と `board pending`）である。そのため「Send to Claude」で送った返事は、窓口が `handled` か `forwarded` を書くまでページで取り消せない（送って 15 分を過ぎてから「Release」で解いたときを除く）。対象が違う操作は、その対象の記録が無いものとして `ask` で止まる。
- 補足（`replyNote`）つきの返事からは記録を作らない。`approvalEvidenceUrlPrefixes` に合う証跡 URL だけの補足は除く。
- 実行後のフック（`stop-gate-post`・`stop-gate-failure`）が操作を実行済み・未実行・結果不明にする。送信先が受け付けなかったと分かる失敗は再実行でき、結果不明の操作は送信先を読み直して `yt.py approval resolve` で直すまで止まる。
- PR のマージは、マージ先（base）が承認したときと同じで、head が承認したものと同じか同じ base 上の差分が変わっていないときだけ通す。夜間委任（`"when": "ci-green"`）は、さらに CI がすべて通ったときだけ通す。

## 防ぐもの

- **AI の勘違い**: ユーザーの返事と違う選択肢を実行する、または承認した対象と別の対象に実行する。
- **承認に無い操作の実行**: 選択肢や承認対象の一覧に無い操作を、承認があるものとして実行する。
- **文面のすり替わり**: 承認した文面と、実際に送る文面がすり替わる。
- **承認後の対象の変化**: 承認したあとに対象が変わる（PR の head や実質差分が変わったあとのマージなど）。
- **承認の使い回し**: 承認レコードを何度も使い回す（外部 API のエラーなどで実行自体が失敗した操作を、承認済みの同じ内容で再試行することは使い回しに含めない）。

## 防がないもの

- 本人が、自分のマシンで、意図してフックを迂回すること。
- 本人がボードに保存した返事そのものが偽物であること（ボードの DB やローカルの状態ファイルの改ざんなどは対象外）。
- 作業セッションのメッセージ割り込みや走っているターン途中での到着など、やり取りのタイミング（承認の根拠はボードに保存された返事であり、会話の順序やターンを開始した主体は問わない）。
- GitHub Release の本文と添付ファイルの中身。Release の操作（`gh release create`・`new`・`delete`・`edit`・`upload`・`delete-asset`）の承認は、リポジトリ・サブコマンド・タグ（`gh-release:owner/repo:edit:v4.0.0`）に結び付け、別のタグ・別のサブコマンドへの実行は止める（`new` は `create` と同じ扱いで、承認は `:create:` で書く）が、`--notes`・`--notes-file`・`edit --tag` での付け替え先・アップロードするファイルは照合しない（`gh release` の独自オプションを解析しないため）。
- その場の確認（`ask`）で本人が Yes を選んだ操作、および本人が設定した自動許可（`PermissionRequest` フックなど）で通った操作。
- フックが動かない環境（Codex・Antigravity の単体利用、旧版の Claude Code）と、フックの中で捕まえた例外による素通り。`PreToolUse` のフックは `onFailure: "block"` で、起動失敗・非 0 終了・タイムアウトは止める側に倒す。`yt.py setup check` は実行時の素通りを検知しない。

この範囲の外を突く指摘は、レビューで「対象外」として扱う。

## レビューの合否と指摘の分類

承認まわりの変更のレビューには、この脅威モデルとシナリオのテスト（`scripts/approval-scenarios.test.sh`）の結果を渡し、指摘を次の 3 つに分ける。

1. **価値を壊す**: ユーザーが承認した操作を通し切るシナリオのテストが失敗する。
2. **脅威モデル内の穴**: 上の「防ぐもの」のいずれかが防げなくなる。
3. **対象外**: 上の「防がないもの」や前提の外を突く指摘。

合否は、**シナリオのテストがすべて緑で、「脅威モデル内の穴」が無いこと**で決める。「対象外」の指摘は記録だけ残し、直さない。

## 決まりとそれを守るファイル

細部はコードとテストが正本です。

| 決まり | 守るファイル | 手順に任せる部分 |
|---|---|---|
| 承認の無いマージ・強制 push・反映・外部投稿を止め、ボードの返事で 1 回だけ通す | `scripts/yt/stop_gate.py` · `scripts/yt/approval.py` · `scripts/yt/packs/github.py` · `scripts/stop-gate.test.sh` · `scripts/approval-scenarios.test.sh` · `scripts/check-approval-complexity.py` | 未登録のコマンド、方針変更や範囲逸脱の判断: [stop-rules.md](../skills/board/references/stop-rules.md) |
| 内部状態の直接編集を止め、設定ファイルの編集はボードで選んだ `config_edit` の記録が有効なあいだ（返事を進めるか、取り消し・書き換えまで）だけ、承認したパス（ディレクトリなら配下）に何度でも許す。未 push のコミットを知らせる | `scripts/yt/path_guard.py` · `scripts/yt/stop_check.py` · `scripts/yt-path-guard.test.sh` · `scripts/yt-stop-check.test.sh` | 追跡外のブランチや作業外の変更 |
| ボードの返事欄の偽造、根拠の無い推奨、下書きの無い投稿の承認、ペアに当てていない `decide` の推奨を止める | `scripts/yt/board_guard.py` · `scripts/yt-board-guard.test.sh` | 根拠の妥当性・読みやすさ: `skills/board/SKILL.md` |
| 収集の証跡、未確認の発生源と計測日超過の検出 | `scripts/yt/board.py` · `scripts/yt/board_check.py` · `skills/board/assets/board.html` | 発生源ごとの収集手順: `skills/board/playbooks/collect.md` |
| 判断履歴、採用率と撤回率、振り返りの案内、棚卸し | `scripts/yt/decisions.py` · `scripts/yt/retro_collect.py` · `scripts/yt/retro_reversals.py` · `scripts/yt/retro_metrics.py` · `scripts/yt/retro_audit.py` · `scripts/yt-decisions.test.sh` | 曖昧な候補の確定、剪定の承認: `skills/retro/SKILL.md` |
| フックが止めた理由の記録（`~/.local/state/stop-log/stop-log.jsonl`、`hook` は `your-turn:<フック名>`） | `scripts/yt/stop_log.py` · `scripts/yt-stop-log.test.sh` | 集計は記録を読む側のツール |
| プロフィールの注入と既定値の移行 | `scripts/yt/session_start.py` · `scripts/yt/setup_migrate.py` | 個人ルールの遵守: `skills/setup/SKILL.md` |
| 初期設定の構文・配線・到達性の点検 | `scripts/yt/setup_check.py` · `scripts/yt-setup-check.test.sh` | セッション内の `read_db` 疎通: `skills/setup/SKILL.md` |
| 手順変更の盲検 A/B 評価 | `evals/decide-pair-review/run.py` | 採点の妥当性: `evals/decide-pair-review/README.md` |
