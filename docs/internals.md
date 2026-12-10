# YOUR TURN!!! 詳細ガイド：仕組みの内訳

実行モデル・信頼境界の前提と、各ルールを決定的なコードとプロンプト手順のどちらが担っているかの対応表です。

## 実行モデルと信頼境界

- **ラウンド制の実行**: 収集と実行はバックグラウンドの常時監視ではなく、チャットで「さあやるぞ」「答えた」と声をかけた回ごとに進むラウンド制です。
- **停止条件の安全下限**: 止まる条件は同梱の 4 条件を安全の下限とし、個人の追加条件をその上に単調増加で重ねます。
- **ガードレールと fail-open**: 同梱フック・承認レコードは承認確認漏れや単純再試行による誤操作を防ぐガードレールであり、悪意あるエージェントに対するセキュリティのサンドボックスではありません。`yt.py approval --chat-approved` は自己申告です。フックの想定外エラーは作業不能を防ぐため fail-open になります。`yt.py setup check` は前提コマンド・設定構文・`hooks.json` 配線・`yt.py hook session-start` 単体出力を検査し、実行時の fail-open は検知しません。
- **版管理と互換性**: 版番号は変更ごとに上がり、後方互換性の約束はまだありません。

## 強制手段の対応表

| 主張・ルール | 強制の層 | コード・検査の強制手段 | 手順指示の境界 |
|---|---|---|---|
| **承認なき merge・force push・デプロイ・外部投稿の遮断** | コード＋手順指示 | `scripts/yt.py` · `scripts/yt/stop_gate.py` · `scripts/yt/approval.py` · `scripts/yt/packs/github.py` · `scripts/stop-gate.test.sh` — 列挙された `gh pr merge`・`gh api pulls/*/merge`・force push・主要デプロイ CLI（`aws cloudformation|amplify|ecs|lambda` を含む）・PR レビューとコメント・Issue クローズ・Slack や Chatwork や Gmail 送信・参加者付き予定作成を `~/.local/state/your-turn/approvals/` の 2 相一回限りトークン（`PreToolUse` でロック期限・応答期限付きで仮予約し、`PostToolUse` およびツール開始後の `PostToolUseFailure` では外部副作用の未完了を保証できないため fail-closed で確定削除。`AVAILABLE` へ戻すのは未実行の `PreToolUse` 一部承認ロールバックのみとし、ロック競合や回収失敗時も期限内に回収件数を報告して `deny`、事後フック未到達時は 600 秒以上リース失効後に整理）が無いときは、`permissionDecision: "ask"` でユーザーに画面で確認し、`claude -p` では確認画面が出せないため、権限要求を受ける仕組みが無ければ実行しない。PR マージは 40〜64 桁 head SHA 束縛・`baseRef`・`baseRepo` 必須検証・`--match-head-commit` / `sha` 一致を発行時と消費時の両方で強制し、承認後の同一 base リポジトリ・ブランチからの純粋なベースマージのみ、`GIT_ATTR_NOSYSTEM=1` 等による環境隔離・`git >= 2.43` 確認・`merge.*.driver` / `merge.default` / `info/attributes` 検出付きの `git merge-tree --write-tree` 優先・GitHub Git Trees API（`truncated: false`・`mode`/`type`/`sha` 一致・木内および差分間の D/F 衝突と孤立 tree 拒否）フォールバックで `PreToolUse` 時点で許容する（サーバー側は head SHA を束縛） | 未列挙の独自 CLI・`--chat-approved` の誠実な運用・方針変更や範囲逸脱の意味判定: [stop-rules.md](../skills/board/references/stop-rules.md) |
| **状態・設定ファイル保護と未 push コミット検出** | コード | `scripts/yt/path_guard.py` · `scripts/yt/stop_check.py` · `hooks/hooks.json` · `scripts/yt-path-guard.test.sh` · `scripts/yt-stop-check.test.sh` — `Edit|Write|MultiEdit` による内部状態ファイル・ディレクトリ（`approvals/`・`stop-check/`・`decisions-*.jsonl`・`retro-state.json`・`board-guard/`）への直接編集を `deny`（利用者の `retro/` 等の個人サブディレクトリは許可）・設定ディレクトリを `ask`、セッション中に `git commit` した上流追跡付きリポジトリの未 push コミット残存を `Stop` で 1 回通知 | Git 追跡外ブランチや作業外変更の扱い |
| **ボードの返事欄偽造・根拠なき推奨・ペアに当てていない decide の推奨・下書きなき投稿承認の遮断** | コード | `scripts/yt/board_guard.py` · `scripts/yt-board-guard.test.sh` — 返事欄と手で並べた位置 `userAfter`・`userMovedAt` への AI 書き込み・未来時刻・原典と `detail` 内の具体的根拠の双方を欠く推奨（URL のみアリバイを含む）・全文下書きを欠いた外部投稿承認・決まった形の 1 行 `ペア: 相手=… / 採否=…`（または `ペア: 対象外=…`）を欠く decide のおすすめ（`残す先:` のある項目）を再試行込みで `deny` | 根拠の妥当性・文章の読みやすさ: `skills/board/SKILL.md`。decide の `ペア:` は、決まった形の 1 行だけを読み、欄の並び（区切りは前後に空白のある ` / ` と欄名と `=`。重複・順番・日英の混在・空の欄・先頭の余分な `/` を止める。値の中に「 / 採否=」のような区切りと同じ並びを書くと、欄の区切りと読む。「 / peer == 1」のように欄名と「=」の間に空白がある並びや、大文字・小文字を無視した照合で欄名と同じになる字（点のない ı など）も、欄と読んで正しい行を止めることがある）と、相手が空・自分・呼べなかった相手でないことと、採否に採否の語があることまでを見る（指摘ごとの採否がそろっているか、値の意味は見ない。例: 語の一覧に無い「却下」は止まる。「採用するかは未定」「自分だけ」、代わりと呼べなかった相手が同じもの、理由の無い `呼べなかった=` は通る。列を書かない update は、今の列が分からないので見ない。構造化は #81 の続き） |
| **集約の証跡と未確認発生源・計測日超過の検出** | コード＋スキーマ検査＋手順指示 | `scripts/yt/board.py` · `scripts/yt/board_check.py` · `scripts/yt/packs/github.py` · `skills/board/assets/board.html` | MCP ツールの呼び出し手順: `skills/board/playbooks/collect.md` |
| **不変な判断履歴・採用率と撤回率・未集計履歴に基づく振り返り案内判定・読み取り専用棚卸し** | コード＋人間確定 | `scripts/yt/decisions.py`（`yt.py retro nudge` を含む） · `scripts/yt/retro_collect.py` · `scripts/yt/retro_reversals.py` · `scripts/yt/retro_metrics.py` · `scripts/yt/retro_audit.py` · `scripts/yt-decisions.test.sh` · `scripts/yt-retro-audit.test.sh` | 曖昧候補の確定・剪定の承認・盲検アブレーション実施: `skills/retro/SKILL.md` |
| **プロフィール注入と世代移行** | コード | `scripts/yt/session_start.py` · `scripts/yt/setup_migrate.py` | 個人ルールや優先規則の遵守: `skills/setup/SKILL.md` |
| **初期設定の構文・配線・到達性の自己点検** | コード | `scripts/yt/setup_check.py` · `scripts/yt-arch.test.sh` | セッション内の `read_db` 実疎通確認: `skills/setup/SKILL.md` |
