# 朝のひと回し（長尺ウォークスルー）とデモの再生成手順

このページは、[README.md](../README.md) 冒頭の短いデモ GIF に対応する **8 ステップの完全版ウォークスルー** と、合成サンプルデータから全デモ画像を再生成する手順です（実データ・社内データは一切使用していません）。

## 1. 朝のひと回し（完全版・全 8 ステップ）

![朝のひと回し完全版デモ](../images/demo-morning-full.gif)

1. **`STEP 1`（集約とレシート記録）**: チャットで「さあやるぞ」と送ると、GitHub PR・Linear・Slack を巡回し、ボード上部の `#receipt` に確認時刻・確認元・件数（`GitHub PRs: 1→1 · Linear: 1→1 · Slack: 1→1`）を残して `TODO` に 3 件を並べます。
2. **`CHECK`（未確認発生源の浮上）**: トークン期限切れ等で取得できなかった発生源がある場合、「0 件」として黙殺せず赤字の `unverified` と `board-check.py missing` で警告します。
3. **`STEP 2`（その場だけで決められる判断材料）**: 項目を開くと、`おすすめ:`・`根拠:`・戻しにくい変更での `証明の階段:`（1〜5 / `unproven`）・`確認済み:`・`リスク:`・原典リンクが 1 画面に揃います。
4. **`DRAFT`（外部投稿の全文提示）**: Slack や PR コメントの承認項目には送信される文面そのものが含まれます（文面を欠いた承認項目は `board-guard.sh` が再試行込みで遮断します）。
5. **`STEP 3`（選んで `Save reply` → 「答えた」）**: 利用者はボード上で選択肢ボタンを押して `Save reply` を押し、チャットに「答えた」と 1 回送ります。
6. **`GATE`（停止ルールの決定的ゲート）**: `hooks/stop-gate.sh` が `PreToolUse` で動作し、ボード承認のない `gh pr merge` / force push / デプロイ / 外部投稿は再試行しても毎回 `deny` します。未処理の承認返事から `approval.py grant --from-board` で発行された一回限りトークンがある操作だけが 1 回通過します。
7. **`STEP 4`（実行と別セッション起動）**: `acme/payments#42` が `--match-head-commit` 付きでマージされ、`PAY-108` は独立した作業セッション（`flow-build`）が引き継ぎます。
8. **`STEP 5`（発生源への反映と片付いたボード）**: マージ結果は GitHub に残り、ボードの `TODO` は `0` になります。7 日経過後、`/your-turn:flow-retro` の `reversals.py` が revert の有無を自動集計します。

---

## 2. 振り返り（`flow-retro`）のひと回し

![flow-retro デモ](../images/demo-retro.gif)

- 計測日が到来した仕組み変更を `board-check.py missing` が検出し、`reversals.py` が推奨採用率・7 日経過後の確定撤回率・散文バイト数（`--prose-audit`）を出力します。
- 数字で改善が出ていない散文ルールは既定で外し、有効なルール束（`calibration.py snapshot`）と生履歴を含まない集計推移（`calibration-digest.json` / `.md`）を Artifact の外（ローカル）に保存します。

---

## 3. デモ画像の再現手順（撮り直し）

サンプルデータ一式は [fixtures/morning-board.json](fixtures/morning-board.json) と [fixtures/retro-session.json](fixtures/retro-session.json) にあり、外部パッケージ不要（macOS 標準の `python3` と `osascript` のみ）で再生成できます。

```bash
python3 demos/render_demos.py
```
