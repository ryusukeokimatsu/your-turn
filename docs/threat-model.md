# YOUR TURN!!! 仕組みと承認の境界

`your-turn` が機械的に守る範囲と、Claude Code 本体や対象リポジトリに任せる範囲です。

## 役割分担

- 1 人が自分のマシンとアカウントで使う個人用のプラグインです。悪意ある実行者を隔離するサンドボックスではありません。
- **人が判断する境界**: `profile.md` で決めます。[stop-rules.md](../skills/board/references/stop-rules.md) の 4 条件が既定です。
- **コマンドやツールの実行制限**: Claude Code の `permissions` / `autoMode`、個人フック、対象リポジトリの CI・Rulesets・Environments・`CODEOWNERS` が担います。`your-turn` は実行のゲートを持ちません。
- **同梱フックが守るもの**: 下の表の 3 本です。

## 同梱フック

登録は `hooks/hooks.json` にあります。

| フック | イベント | すること |
|---|---|---|
| `board-guard` | `PreToolUse`（Artifact への書き込み） | 人の未処理の返事を上書き・削除する書き込み、AI による返事欄の書き込み、項番や対象の重複、待ち先が欠けた項目を止める。正本を手元に置くとき（`boardStore`）は、同じ検査を `yt.py board apply` が行う |
| `stop-check` | `Stop` | 窓口が人への問いを会話にだけ書き、ボードに載せていなければ、1 回止める |
| `session-start` | `SessionStart` | `profile.md`・`stop-rules.md` の場所を、セッションに渡す |

## 守らないもの

- 本人によるフックの迂回、確認画面での許可、`~/.your-turn/` や Artifact の直接編集。止めたいときは Claude Code の `permissions` で制限します。
- Codex・Antigravity などのスキル単体利用では、同梱フックは動きません。

## 主な実装ファイル

| 役割 | 実装 |
|---|---|
| 会話でだけ出した問いの検知 | `scripts/yt/stop_check.py` |
| ボードの書き込みと検査・項番・DONE の退避・依頼文・ページ | `scripts/yt/board.py` · `scripts/yt/board_archive.py` · `scripts/yt/board_brief.py` · `scripts/yt/board_guard.py` · `scripts/yt/board_store.py` · `scripts/yt/board_serve.py` · `scripts/yt/board_check.py` · `skills/board/assets/board.html` |
| GitHub PR の一括照会（任意パック） | `scripts/yt/packs/github.py` |
| 判断履歴・振り返り・停止ログ | `scripts/yt/decisions.py` · `scripts/yt/retro.py` · `scripts/yt/retro_messages.py` · `scripts/yt/stop_log.py` |
| セッション開始注入・初期設定点検 | `scripts/yt/session_start.py` · `scripts/yt/setup_check.py` |
