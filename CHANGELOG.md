# Changelog

Plugin の更新前に、各バージョンで利用者から見える挙動がどう変わるかを確認するための記録です（内部のリファクタリングやテスト整備のみの変更は載せません）。各バージョンは同名の Git タグ（`vX.Y.Z`）および GitHub Release と対応します。

## [Unreleased]

## [4.0.7] - 2026-12-16

### 修正
- **Linear の diff のマージとレビューの提出を、停止ゲートの対象にしました**（`scripts/yt/stop_gate.py`）: 今までは `merge_diff`（Linear からの PR のマージ）と `submit_diff_review`（承認・変更依頼・コメントの提出）を、承認なしで通していました。
  - `submit_diff_review` は、ほかの投稿と同じく、ボードで承認した対象（`urlOrId`）と文面に一致すれば通り、無ければ確認（`ask`）で止まります。
  - `merge_diff` は head の版を指定できず、承認したあとに対象が変わっても気づけないため、常に確認で止まります。ボードの承認でマージするときは、`gh pr merge --match-head-commit` を使います。

## [4.0.6] - 2026-12-16

### 修正
- **連絡ツールを集めるサブエージェントが、範囲外のチャンネルの発言をまとめて読まないようにしました**（`skills/board/playbooks/collect/chat.md`）: 今までは、範囲外のチャンネル（非公開の採用チャンネルなど）で自分宛てのメンションを見つけると、そのチャンネルを検索で探して直近 7 日の発言の一覧まで読もうとすることがありました。これからは、チャンネルの候補の前後はそのスレッドだけを読み（DM は返したかを確かめるため後続の発言も読みます）、チャンネルの一覧を読むのは `profile.md` が発言の一覧まで読むと明記したチャンネルだけにします。メンション自体は、これまでどおり集めます。

## [4.0.5] - 2026-12-16

### 改善
- **窓口が集める回に読む手順を、要る分だけにしました**（`skills/board/playbooks/collect.md`・`skills/board/playbooks/collect/`）: 今までは「更新して」のたびに、集める手順の全文（約 30KB）を窓口が読んでいました。発生源ごとの集め方（GitHub、Linear などの Issue の置き場、連絡ツール）は、集めるサブエージェントが `playbooks/collect/` のファイルを読んで従うようにし、窓口は読みません。待ち先の照合で挙がった項目の扱い（`waiting.md`）、TODO の順番（`rank.md`）、DONE の退避と子セッションのアーカイブ（`cleanup.md`）は、`collect.md` の表に書いた条件に当たるときだけ窓口が読みます。決まりの中身は変えていません。返事を進める手順（`answer.md`）も、`waiting` に挙がった項目の扱いだけを読むようになりました。

## [4.0.4] - 2026-12-16

### 改善
- **フックが止めた理由を、共有の記録ファイルに 1 行ずつ残すようにしました**（`scripts/yt/stop_log.py`）: 今までは `board-guard`・`path-guard`・`stop-gate`・`stop-check` が止めた理由（`deny`・`ask`・`block`）はトランスクリプトにしか残りませんでした。これからは `{ts, hook, tool, decision, reason, session_id}` の JSON を 1 行、環境変数 `STOP_LOG_FILE`（既定 `~/.local/state/stop-log/stop-log.jsonl`）へ追記します。ほかのツールのフックも同じ形式で追記してよい共有の置き場です。記録はフックの判定と出力を変えず、書けないときは黙って諦めます。

## [4.0.3] - 2026-12-16

### 修正
- **Release の承認を、サブコマンドとタグまで照合するようにしました**（`scripts/yt/stop_gate.py`・`scripts/yt/approval.py`）: 今までは同じリポジトリの Release の承認が残っていると、別のタグの削除や本文の書き換えも承認と一致したとみなして通りました。`choiceBindings` の `deploy` の `target` は `gh-release:owner/repo:<サブコマンド>:<タグ>`（例 `gh-release:owner/repo:edit:v4.0.0`）で書きます。タグは大文字と小文字を区別し、サブコマンドの直後に書いたコマンドだけが通ります。本文（`--notes` など）と添付ファイルは照合しません。
- **`gh release new`（`create` の別名）も承認の対象にしました**: 今までは確認なしで Release を作れました。
- **「やらない」の記録を項目の問い（`ask`）に残すようにしました**（`skills/board/playbooks/answer.md`）: 4.0.2 の説明にある「`ask` に「やらない（元は開いたまま）」と残す」は、4.0.2 の公開物には入っておらず、この版から効きます。4.0.2 では、表示されずアーカイブで消える `doneReason` に書いていました。
- **互換性**: サブコマンドとタグの無い旧形式の `gh-release:owner/repo` は、ボードへの書き込みと `approval grant` で「target を読めません」と止まります。旧形式で記録済みの承認も通らなくなるので、項目を新しい形式で出し直してください。

### 改善
- **窓口が同じ中身を何度も文脈に流さないようにしました**（`scripts/yt/board.py`・`skills/board/playbooks/`）:
  - `yt.py board receipt` に `--out <フォルダ>` を足しました。`board writes --out` と同じく、中身を `<フォルダ>/_receipt.json` に置き、`write_db` の batch に渡す `file_path` だけの `writes` を出します。収集の回は、`board writes --out` とつないだ配列を `write_db` に 1 回で渡し、レシートの中身を出力と `writes` に書き写しません。
  - 作業のセッションの数を数えるとき（dispatch）と、DONE の項目のセッションを片づけるとき（answer の手順 6）の `list_sessions` を、窓口で読まずに安いサブエージェントに読ませ、セッションごとに 1 行だけ返させるようにしました。
  - 承認済みの操作をサブエージェントに任せるときの報告を、3 行以内（項目の ID、操作ごとの結果と URL、残ったこと）にしました。`board writes --out` の出力が `[]` のときは `write_db` を呼びません。

## [4.0.2] - 2026-12-16

### 修正
- **WAITING の項目にも返事を保存できるようにしました**（`skills/board/assets/board.html`）: 今までは WAITING の項目で `Save reply` を押しても「Question was updated since opened」と出て保存されず、使えるのは `Won't do`・`Already done` だけでした。保存した補足は TODO の下の REPLIED にまとまり、窓口が読んで進めたあと WAITING に戻ります。入力欄の案内も、窓口への言づてと分かる文にしました。
- **`Won't do`・`Already done` を、押しただけで DONE にしないようにしました**: 今までは入力欄が空なら、窓口を通さずページだけで DONE にしていました。元の Issue や PR が開いたまま残り、窓口も気づきませんでした。これからは選択肢の 1 つとして選んで `Save reply` で保存し、窓口が元の置き場を確かめます。閉じていれば DONE に移し、自分の Issue や PR が開いたままなら閉じるかを聞き直します。ほかの人の PR や連絡ツールの頼まれごとは、相手には何も書かずに DONE に移し、項目の問い（`ask`）に「やらない（元は開いたまま）」と残します。WAITING の項目でも選べます。
- **「やらない」「済んだ」に操作を束ねられないようにしました**（`scripts/yt/board.py`）: どの項目にも足す終わりの答えなので、`choiceBindings` に入れると `board writes` が止めます。閉じるつもりの返事が承認にならないようにするためです。補足の無い終わりの答えは、作業のセッションや `choiceWork` より先に窓口が受け取り、元の置き場を確かめます。
- **REPLIED の送るボタンを英語にしました**: 「送る（N 件）」「送った」を `Send to Claude (N)`・`Sent` にしました。

## [4.0.1] - 2026-12-16

### 修正
- **コメントや引用の中の記号で、承認が要る操作を見落とさないようにしました**（`scripts/yt/stop_gate.py`）: 引用符を含むコメント行（`# don't …`）や行の途中のコメント、引用の中の `<<EOF` のあとに書いた `gh pr merge` などを、承認なしで通していました。語の頭の `#` から行末をコメントとして読み飛ばし、引用・コメントの中の `<<` と `<<<` の末尾の `<<` をヒアドキュメントと見なくしました。前のヒアドキュメントの本文にある `'` で、後ろの本文をコマンドと読み違えることもなくなります。v3.5.0 以前からあった不具合です。
- **公開済みの Release の書き換えも承認の対象にしました**（`scripts/yt/stop_gate.py`）: `gh release edit`・`upload`・`delete-asset` を、`create`・`delete` と同じく確認で止めます。今までは本文やファイルを承認なしで書き換えられました。

### 開発者向け
- **承認まわりの複雑さ上限を上げるときの決まり**（`scripts/check-approval-complexity.py`・`scripts/check-pr-metrics.py`）: 上限を変える PR は、本文の「上限の変更」に理由を書きます。上げてよいのは `docs/threat-model.md` の「防ぐもの」の穴を塞ぐときだけで、塞ぐ穴と増えた文字数を書きます。`pr-metrics` ジョブが検査します。

## [4.0.0] - 2026-12-16

### 互換性のない変更
- **承認の根拠を、ボードに保存した返事だけにしました**（[#196](https://github.com/ryusukeokimatsu/your-turn/pull/196)・`scripts/yt/approval.py`・`scripts/yt/stop_gate.py`）:
  - 会話の発言から承認を作る仕組み（`approval grant --chat-approved`、人が打った発言かの判定、発言あたりの件数制限、5 分の期限）を外しました。フックからは、その発言を人が打ったかを確かめられないためです。
  - 承認したい操作は、ボードの項目ごとに返事を保存します。保存した返事は `REPLIED` に積まれ、窓口がまとめて処理します。
  - ボードに無い対象操作は、Claude Code 本体の確認ダイアログ（`ask`）で止まり、理由の 1 行にボードでの通し方が出ます。無人のセッションではダイアログが出せないため、ボードに載せてください。
  - `approval grant` は `--from-board`（項目のファイル・`read_db` の書き出しフォルダ・項目 ID）だけを受け付けます。

### 追加・改善
- **操作ごとの承認記録と実行状態**（[#196](https://github.com/ryusukeokimatsu/your-turn/pull/196)）:
  - 返事 1 つから、選んだ選択肢に束縛した操作ごとに 1 回きりの記録を作り、未実行・実行中・実行済み・結果不明の状態を持ちます。
  - 実行されなかった操作（外部 API のエラー、別のフックの差し止め）は、承認をやり直さずに再実行できます。結果不明の操作は、送信先を読み直して `approval resolve` で直してから再実行します。
  - 補足つきの返事は自動では通しません（許可した証跡 URL だけの補足、たとえば告知の permalink は除きます）。
  - 返事の取り消しや項目の書き換えは、窓口が次にボードを読み直したとき（`board pending`）に記録へ反映され、記録が無効になります。読み直すまでは、手元の写しにある前の返事で実行できます。
  - 窓口と作業セッションが同じ記録を同時に使っても、1 つの操作を実行できるのは片方だけです。
  - 夜間の委任: ボードで選んだ PR とその head SHA を、CI が緑になったら 1 回だけマージできます。見張りで起きたターンでも使えます。
- **止める対象の追加**（[#196](https://github.com/ryusukeokimatsu/your-turn/pull/196)）: GitHub MCP の Issue の作成・クローズ（`issue_write`）と自動マージの設定（`set_auto_merge`）を承認の対象にしました。
- **初回設定のつまずきの解消**（[#196](https://github.com/ryusukeokimatsu/your-turn/pull/196)）: 設定ファイルの新規作成・編集は確認ダイアログで進められるようにし、`packs.github` が有効なときは `setup check` が `git` の有無を確かめます。
- **窓口が読む量を減らし、「送る」ボタンと作業セッションへの振り分けを足しました**（[#198](https://github.com/ryusukeokimatsu/your-turn/pull/198)・`scripts/yt/board.py`・`skills/board/`）:
  - 窓口が 1 回に読む文字数を、「答えた」で 42,384 → 15,006、「更新して」で 59,474 → 30,596 に減らしました（`scripts/measure-hub-reads.py` で計測）。`board pending --plan` は判断が要る項目を詳しく、作業セッションに回す項目などを短い形で返し、WAITING の点検結果も同じ出力に含めます。`board writes` は同じ変更を 1 回だけ出します。
  - `skills/board/SKILL.md` を道案内と索引だけにし、コードが守っている決まりを手順書の文から外しました。
  - ボードの `REPLIED` に「送る（N 件）」ボタンを置きました。押すと、保存した返事を読むよう窓口に合図します（合図は承認の根拠にはなりません）。使うにはボードの capabilities に `room` が要ります。送れない環境ではボタンを出さず、今までどおり「答えた」と送ります。
  - push のあとにやり取りが続く作業（Issue の着手、PR への push、PR の作成）は、作業セッションに回すよう `board pending --plan` が判定します。
- **選択肢 1 つに複数の操作・ラベル付与の判定の統一・作業セッションからのボード承認・bot だけのスレッドへの返信**（[#195](https://github.com/ryusukeokimatsu/your-turn/pull/195)）。

## [3.5.0] - 2026-12-15

### 追加・改善
- **窓口の一覧承認・割り込み耐性・失敗再試行・区切り行つき下書きへの対応**（[#192](https://github.com/ryusukeokimatsu/your-turn/pull/192)・`scripts/yt/approval.py`・`scripts/yt/stop_gate.py`）:
  - 窓口でアシスタントが提示した番号付き操作一覧に対し、「全部OK」などの 1 回の返事（または番号・対象を指定した部分承認）で、選択した複数の操作を項目単位で実行できるようにしました（未選択項目・別対象・文面改変・再利用は拒否）。
  - 途中で作業セッションの完了通知が割り込んだ場合や、実行中のターン途中にユーザーの追加発言が届いた場合でも、直近の人間発言を根拠としてチャット承認を実行できるようにしました。
  - ユーザーの発言に英単語 `"close"` が含まれなくても、`Done`・`Cancel` などの操作種別に応じて Issue・課題の完了・キャンセルへの状態更新を実行できるようにしました（`Done` と `Canceled` の取り違え防止を含む）。
  - 外部 API の一時エラー（ユーザー中断を除く実行失敗）で操作が失敗したときは、承認をやり直さずに承認済みの同一内容で再実行できるようにしました（再試行時の文面改変やチャットでの撤回後は拒否）。
  - ボード項目の `detail` が `---` 区切り行で囲まれた文面（複数段落や本文内の水平線を含む）でも選択肢承認から外部投稿を実行できるようにし、終了線より後ろの内部メモは投稿候補から除外するようにしました。
- **承認の脅威モデル・シナリオテスト・複雑さ上限検査の追加**（[#191](https://github.com/ryusukeokimatsu/your-turn/pull/191)・`docs/threat-model.md`・`scripts/approval-scenarios.test.sh`・`scripts/check-approval-complexity.py`）:
  - 承認フックが防ぐものと防がないものの境界およびレビューの 3 分類合否基準を `docs/threat-model.md` に定義し、6 つの実運用シナリオを一連の承認フロー全体で検証する `scripts/approval-scenarios.test.sh` と、承認まわりの肥大化を検知する `scripts/check-approval-complexity.py` を追加しました。
- **承認まわりの複雑さ上限を行数から文字数へ変更**（`scripts/check-approval-complexity.py`・`scripts/check-approval-complexity.test.sh`・`CLAUDE.md`）:
  - 1 行あたりの文字数を増やして行数上限を回避できないよう、`scripts/yt/approval.py` と `scripts/yt/stop_gate.py` のサイズ上限を行数からファイル全体の文字数へ置き換えました（拒否理由の数の上限は維持）。

## [3.4.2] - 2026-12-15

### 追加・改善
- **承認の一発伝播とシステム確認ダイアログ（`permissionDecision: "ask"`）の完全撤廃**（`scripts/yt/stop_gate.py`・`scripts/yt/path_guard.py`・`scripts/yt/approval.py`・`skills/board/playbooks/{answer,dispatch,collect,switch}.md`・`skills/board/worker.md`・`skills/setup/SKILL.md`）:
  - ボード承認（`--from-board`、外部投稿は操作種別 `close`/`approve`/`request_changes`/`post`/`reviewer` 分離とメタ行除外下書き段落・件名一致を検証）および `CLAUDE_TRANSCRIPT_PATH` の現ターン人間発言（`origin.kind == "human"`・非サブセッション・同一ターン相乗り防止・リプレイ防止）を検証した `--chat-approved` トークン／短命リース（`config_edit` を追加）に一致し、単一実行エンベロープ（先頭 `cd <dir> &&` と非展開単一引用 `<<'EOF'` のみ許容）を満たす操作では、`merge`・`force_push`・`external_post`・`deploy`・`config_edit` の全 5 種別で二重確認なしに一発 `allow` を返すようにしました。
  - 未承認・未検証トークン・複合コマンド抱き合わせ・混在 `MultiEdit` の停止対象操作は、`stop-gate`・`path-guard` とも `ask` を一切出さずトークン未予約のまま `deny` に統一し、作業セッションからは窓口への `send_message` 経由でボード（`TODO`）へ集約するようにしました。
- **誤爆ゼロのクォート・リダイレクト・ヒアドキュメント境界分離＋先頭 `argv[0]` 検知**（`scripts/yt/stop_gate.py`・`scripts/yt-arch.test.sh`）:
  - コマンド全文の生正規表現走査を廃止し、クォート・リダイレクト・ヒアドキュメント／here-string 境界を分離したセグメント先頭 `argv[0]`・位置サブコマンド判定に刷新しました（非シェルコマンドの単一引用 heredoc 本文や `kubectl get pod apply` 等での誤検知を解消しつつ、制御予約語・引用リダイレクト内 `$()`・シェルへの `<<<`・`bash ./deploy.sh` を検知）。あわせて実 Python 3.9 ランタイムでの `py_compile` 検査を追加しました。
- **窓口コンテキスト圧縮（疎ランク安定化・No-Op 除去・全件ページングのサブエージェント分離）**（`scripts/yt/board.py`・`scripts/yt/board_guard.py`・`skills/board/playbooks/{collect,switch}.md`・`skills/board/SKILL.md`）:
  - `yt.py board writes` で未変更項目アンカー統合 LIS＋2 進分数中間値により前後関係が変わらない既存 TODO 項目の `rank` を維持し、実効差分のない欄・項目を出力から除外するようにしました（`forwarded: true` や旧項目 `ORDER_ONLY` 更新を含め `updatedAt`・`userMovedAt` を保全、全体再採番時の同時更新欄保持、旧項目の `recommendedChoice`・`askVersion` バックフィル対応）。
  - `collect.md`・`switch.md` で全件ページング `list_sessions`（`has_more == false`）を `haiku` サブエージェントへ、GitHub・WAITING・メモ走査を `sonnet` サブエージェントへ分離し、定常収集での `archive` 全件 `read_db` を廃止して完全性と計器価値を維持したまま窓口セッションの `Messages` 消費を削減しました。

## [3.4.1] - 2026-12-15

### 修正・整合
- **`decide` ペアレビューの既定値を外部モデル（`pair`）有効状態と連動する `"auto"` に整合**（`scripts/yt/config.py`・`scripts/yt/setup_check.py`・`skills/work/playbooks/decide.md`・`skills/setup/SKILL.md`・`docs/configuration.md`・`evals/decide-pair-review/README.md`）:
  - 同一社サブエージェントによるペア段の盲検 A/B 評価結果（発見率の差なしで費用のみ約 2.15 倍、#81 / #103）に合わせ、`decidePairReview` 未指定時の既定を `"auto"`（外部モデル連携が有効な環境でのみ必須、外部モデル無効の公開既定環境では強制しない。`"all"` / `"off"` で明示上書き可）に変更しました。
  - `profile.md` の `外部モデル（pair）` 有効判定を `setup check` と `board-guard` で単一化しました。
- **手順書・参照文書の `v3.4.0` 仕様同期**（`skills/board/playbooks/switch.md`・`skills/board/playbooks/answer.md`・`skills/board/worker.md`・`docs/internals.md`・`docs/lifecycle.md`・`docs/uninstall.md`・`scripts/yt/board.py`）:
  - `switch.md` および `board.py --session-log` ヘルプに残っていた旧交代条件記述をコンパクション発生基準へ統一し、`answer.md`・`worker.md`・`internals.md`・`lifecycle.md`・`uninstall.md` の承認トークン回復・差分不変 `update-branch` 継続・ON HOLD 確認・`board-snapshots` 削除手順を現行実装に同期しました。

## [3.4.0] - 2026-12-15

### 追加・改善
- **上流スキーマ・`board-guard` の整合強制と古いネストキー自動削除**（`scripts/yt/board.py`・`scripts/yt/board_guard.py`・`scripts/yt/approval.py`）:
  - `yt.py board writes` の `update` 生成時に、`choiceBindings` と `pair` から削除されたキーへ `{"__delete__": true}` を自動補完し、`op=set` ではリテラルの削除マーカー混入を上流で拒否するようにしました。
  - 項目の主対象番号と `choiceBindings[*].target` の番号不一致（参考 `links` 経由の別 PR 相乗りを含む）、`choices` キー不一致、`external_post` `choiceBindings` の全文欠落、未処理返事がある項目の `choiceBindings` / 投稿本文の無断変更、および既存項目への直接 `op=set` 上書きを上流で阻止するようにしました。
  - `approval grant` で回答保存時点の `askVersion` と現在の `choiceBindings`・外部投稿本文の整合を検証するようにしました。
- **承認トークンの実行前拒否回復・`update-branch` 差分不変継続・マージ方式事前検証**（`scripts/yt/approval.py`・`scripts/yt/stop_gate.py`・`scripts/yt/packs/github.py`）:
  - 別 `PreToolUse` フックが実行前に拒否した場合（トランスクリプト上の `PreToolUse` フック拒否証跡が確認でき、ボード返事が有効なままの場合）のみ未実行の承認トークンを `AVAILABLE` へ回復し、ツール起動後の `PostToolUse` / `PostToolUseFailure` では fail-closed で恒久消費するようにしました。
  - 承認時点の `base` ブランチが記録されており、現在の `base` を取り込み済み（`behind_by == 0`）かつ生の 3-dot unified diff バイト列（SHA-256）が不変の `update-branch` 後は再質問なしで承認を継続するようにしました。
  - 明示されたマージ方式フラグ（`--merge` / `--squash` / `--rebase`）がリポジトリ設定で許可と確認できない場合はトークン予約前に `deny` し、`approval grant` 出力に `allowedMergeFlags` と `recommendedCommand` を追加しました。
- **ON HOLD 項目の死角解消・内部ノイズ削減・交代判定改善**（`skills/board/assets/board.html`・`scripts/yt/board_check.py`・`scripts/yt/board.py`・`scripts/yt/stop_gate.py`・`scripts/yt/config.py`・`scripts/yt/setup_check.py`・`docs/configuration.md`）:
  - `board.html` の保留操作で `holdAt` を記録し、`check woken`・`check done`・`board pending --plan` で ON HOLD 項目の対象 PR/GitHub Issue クローズ・人の動き・14 日以上の長期保留・紐づくセッションを検出するようにしました。
  - `sessionHealth.rotateRecommended` を応答数ではなく実コンパクション発生時（`compactions >= 1`）のみ `true` に変更しました。
  - 正式 2 表記の `claude-code-remote` 内部操作（`delete_session` を除く）と、`config.json` の `personalRepos` に明示指定された単発 `gh issue create` / `comment` / `edit` を `stop-gate` の停止対象から除外し、非個人リポの `gh issue edit` や混在サーバ名の `delete_session` は `ask` で停止するようにしました。
- **計器（`decisions` / `retro`）の `links` 保全・証跡 URL 判定・期間トレンド精度改善**（`skills/board/assets/board.html`・`skills/board/playbooks/collect.md`・`scripts/yt/decisions.py`・`scripts/yt/retro_reversals.py`）:
  - `board.html` の `saveReply`（`replies[]`）と `collect.md` の `archive` で `links` を保全し、`config.json` の `approvalEvidenceUrlPrefixes` に厳密一致する証跡 URL のみの `replyNote` を `choiceBindings` 自動発行および `adopted_clean` として扱うようにしました。
  - `retro insights --since` の期間トレンドを `--since` 絞り込み前の `as_of_rows` から算出し標本数 `N`・標本不足注記・欠損期間別ラベルを明示、`retro reversals` に適用 `since` を出力するようにしました。

## [3.3.23] - 2026-12-14

### 検証・テスト修正
- **フックテスト 5 本の非 0 終了・壊れた出力による空振り合格を修正**（`scripts/stop-gate.test.sh`・`scripts/yt-board-guard.test.sh`・`scripts/yt-path-guard.test.sh`・`scripts/yt-stop-check.test.sh`・`scripts/plugin.test.sh`）:
  - `stop-gate`・`board-guard`・`path-guard`・`stop-check`・`session-start` の各テストでフックの終了コード・単一 JSON オブジェクト出力・前段フック成否を明示的に検証するようにし、異常終了や壊れた出力が素通り扱い（`passthrough` / `none` / `allow` / `empty`）で合格する不具合を解消しました。

## [3.3.22] - 2026-12-14

### 修正
- **`stop-gate` で `claude-code-remote` のセッション間 `send_message` が外部投稿扱いになる誤判定を修正**（`scripts/yt/stop_gate.py`）:
  - `mcp__claude-code-remote__send_message` と `mcp__claude_code_remote__send_message` の 2 完全名のみを外部投稿対象から除外し（自動 `allow` なし・パススルーのみ）、別サーバ名・表記揺れ・大小文字違いは引き続き `ask` で停止するようにしました。

## [3.3.21] - 2026-12-13

### セキュリティ・修正
- **`stop-gate` の環境変数プレフィックス素通り修正と `gh pr edit --add-reviewer` 検出**（`scripts/yt/stop_gate.py`）:
  - 先頭の環境変数代入（`NAME=VALUE`）を読み飛ばしてコマンド本体を検査するようにし、環境変数プレフィックス付きコマンドは自動 `allow` せず `ask` / `deny` に倒すようにしました。
  - `gh pr edit` を read-only 短絡から外し、`gh pr edit --add-reviewer` を外部通知として検出するようにしました。
- **`board-guard` のスクリプト内 fail-open 解消**（`scripts/yt/board_guard.py`）:
  - `session_id` が空またはドットを含む場合でも hard deny 検査を必ず実行し（soft deny 状態ファイル名のみ安全にハッシュ退避）、`write_db` の `file_path` が読取・パース不可のときはスキップせず fail-closed（終了コード 1）で止めるようにしました。
- **`links` の返事履歴・スナップショット・`retro reversals` 結線**（`scripts/yt/retro_collect.py`・`scripts/yt/decisions.py`・`scripts/yt/retro_reversals.py`）:
  - `links` を返事履歴・スナップショット復元・`--reconcile` 統合で保持し、`retro reversals` で `links` / `detail` 内の一意な PR URL から `pr_ref` を解決できるようにしました。

## [3.3.20] - 2026-12-13

### 修正
- **`retro reversals` の PR 参照解決と未紐付け件数の明示**（`scripts/yt/retro_reversals.py`）:
  - トップレベル `url` に PR URL が無い場合でも、`work` や `detail` に一意な PR URL があれば `pr_ref` を解決して検証対象に含めるようにしました（複数ある場合は推測せず除外）。
  - PR URL 未紐付けのコード採用件数を JSON（`unverifiedNoPrRef`）および Markdown 出力へ明示し、検証分母からの無言の脱落を解消しました。

## [3.3.19] - 2026-12-13

### 修正・改善
- **上流スキーマのスキル・UI・集計配線を完結**（`skills/board/SKILL.md`・`skills/board/assets/board.html`・`scripts/yt/retro_collect.py`）:
  - `skills/board/SKILL.md` に `stopReason`・`choiceBindings` の書き方と列/`ask` 変更時のクリア対象欄を追記し、`board.html` で `recommendedChoice` を優先参照、`retro_collect.py` の統合経路で `domain`・`stopReason`・`stopReasonExplicit`・`recommendedChoice`・`askVersion`・`replyId` を欠落なく保持するようにしました。
- **`retro reversals` のページネーション対応と曖昧候補の重複排除**（`scripts/yt/packs/github.py`・`scripts/yt/retro_reversals.py`）:
  - GitHub API 自動リポ解決で最大 5 ページ（500 コミット）までページネーションし、活発リポでの検証カバレッジを改善しました（上限到達時は最終ページ末尾時刻以降のみを検証可能とし偽 `0%` を防止）。
  - 曖昧な撤回候補の同一 `(id, evidence)` 重複を畳み込むようにしました。
- **設定調整と文書注記**（`scripts/yt/config.py`・`scripts/yt/board_guard.py`・`skills/setup/SKILL.md`・`skills/work/playbooks/decide.md`・`docs/configuration.md`・`docs/daily-guide.md`）:
  - `config.json` の `decidePairReview`（`"all"` 既定 / `"off"` または `false`）で `decide` 項目のペア必須ゲートを調整できるようにしました。
  - `docs/daily-guide.md` に `--permission-mode auto` 時の口頭承認に関する注記を追記しました。

## [3.3.18] - 2026-12-13

### セキュリティ・修正
- **`stop-gate` のバックスラッシュ改行（`\\\n`）素通り修正と `git` 先頭オプション対応**（`scripts/yt/stop_gate.py`）:
  - エスケープ直後の改行をメタ文字扱いとして `shlex.split` 短絡や自動 `allow` に入れないようにし、フォールバック検出前に POSIX 行継続（`\\\r?\n`）を結合するようにしました。
  - 単一行 `git` 短絡で先頭グローバルオプション（`-C` 等）を読み飛ばしつつ、安全な組込みローカルサブコマンド群のみを短絡対象に限定しました。
- **`retro` 計器の誠実性と手順配線の整合修正**（`scripts/yt/retro_reversals.py`・`skills/retro/SKILL.md`・`scripts/yt/decisions.py`・`CLAUDE.md`）:
  - `retro reversals` で `--auto-repo` や複数リポ検証時に PR URL を持たない案件がリポ未取得・100 件打切チェックを素通りして検証可能分母へ混入しないよう修正しました。
  - `skills/retro/SKILL.md` の `reversals` コマンドに `--since --auto-repo` を明記し、`--replies` 併用時でも `--auto-repo` / `--repo` / `--prs-json` と `--since` があれば直前成熟コホート（`matureCohort`）を補完するようにしました。
  - `retro insights` の文書ルール再発監視（`watches`）で `対象一致 0 件` を `✅` ではなく `⏳ 未観測` で表示するようにしました。

## [3.3.17] - 2026-12-12

### 修正・改善
- **境界原則の機械化と `retro` 計器・`board-guard` の整合修正**（`CLAUDE.md`・`scripts/yt-arch.test.sh`・`scripts/yt/packs/github.py`・`scripts/yt/retro_reversals.py`・`scripts/yt/decisions.py`・`scripts/yt/board_guard.py`・`scripts/yt/board.py`・`scripts/yt/retro_collect.py`）:
  - リポジトリ直下に開発境界原則（`CLAUDE.md`）を配置し、`yt-arch.test.sh` で `stop_gate.py <= 700` 行を機械検査するようにしました。
  - `yt.py retro reversals` で `--repo` 未指定時の GitHub API 自動リポ解決（`packs/github.py` 注入・100 件上限打切時の未検証降格）と直前成熟コホート（`matureCohort`）補完を追加しました。
  - `yt.py retro insights` で対象リポ CI/Rulesets/lint 強化 PR 提案を摩擦 2 件以上のリポ（`frictionRepos`）に限定し、見送り由来セルは収集フィルタ較正候補へ分離しました。
  - `board-guard` / `yt.py board writes` で `detail` におすすめがあり `choices` 未解決かつ `recommendedChoice` 未指定の書き込みをブロック（一意解決時は自動補完、`detail` 更新時は旧値残留を防止）し、`yt.py retro collect` の採用表示統一と未展開変数・相対脱出パス除外を行いました。
- **窓口セッションの文脈肥大化対策**（`scripts/yt/board.py`・`scripts/yt/session_start.py`・`skills/board/SKILL.md`・`skills/board/playbooks/{answer.md,collect.md,switch.md}`）:
  - `yt.py board pending --plan` に `state`・`ask`・`choices`・`recommendedChoice`・`choiceBindings`・`detail` 要約（`external_post` 項目と `--full-detail` 指定時は全文）を同梱し、`yt.py board writes --changes -` / `board receipt --sources -` で標準入力 JSON を受理できるようにしました。
  - `SessionStart` フックが `session_id` / `transcript_path` を `CLAUDE_ENV_FILE` へ書き出し、`board pending --plan` / `writes` で重複排除済み実応答数（80 回以上）またはコンパクション発生時に `switch.md` による窓口引き継ぎを案内するようにしました。

## [3.3.16] - 2026-12-12

### 設計刷新・改善
- **上流スキーマの整備とボード更新・承認境界の強化**（`scripts/yt/board.py`・`scripts/yt/approval.py`・`skills/board/assets/board.html`・`scripts/yt/decisions.py`・`scripts/yt/retro_collect.py`）:
  - 質問版（`askVersion` 自動算出）・返事一意 ID（`replyId`）・上流 `stopReason`・上流 `recommendedChoice`・最小 `choiceBindings`（`{選択肢: {action, target}}`）を導入し、2 タブ同時返事や `Back to TODO` 競合・別質問おすすめ誤注入・非承認選択肢や条件付き `replyNote` からの自動発行を構造的に防止しました。
  - ボードの `Undo` / 再回答 / 項目削除に連動して未消費の承認トークンを自動失効する仕組み（`board pending` 経由および `stop-gate` 予約時のリアルタイム検証）を追加しました。
- **外部ツール依存パーサの撤去と極小ゲートへの簡素化**（`scripts/yt/stop_gate.py`・`scripts/yt/packs/github.py`・`scripts/yt/retro_audit.py`・`CONTRIBUTING.md`・`docs/internals.md`）:
  - `stop_gate.py` から外部 CLI・外部 MCP の個別オプション／スキーマ解析・3 重 Bash/heredoc パーサ・単独 Bash 状態保護ブラックリスト・Git 内部仕様を撤去（4,506 行 → 650 行）し、自動許可をメタ文字ゼロの単一標準コマンド 2 パターン（`gh pr merge ... --match-head-commit <SHA>`、`git push --force-with-lease origin <branch>`）のみに限定しました。
  - `verify_pure_base_merge` を撤去して PR マージを `approved_sha == current_sha` の厳密一致へ統一し、`retro_collect.py` の文字 bi-gram 類似度推測と `retro_audit.py` の重複シェルパーサを削減しました。
  - 外部ツール固有の安全境界は対象リポジトリ側の CI・Rulesets・Environments・lint で育てる原則を `CONTRIBUTING.md`・`docs/internals.md`・`skills/retro/SKILL.md`・`yt.py retro insights` に反映しました。
- **レビュー済み差分照合と個別計測記録の強化**（`scripts/yt/packs/github.py`・`scripts/yt/board_check.py`・`skills/work/playbooks/build.md`）:
  - `yt.py github inspect-pr` に生 diff の SHA-256（`diffSha256`）を追加し、空白・インデント変更も検出できるようにしました（`patchId` 互換維持）。
  - `yt.py check missing` で `watchId`・`measuredItems`・`measuredAt` による個別計測判定を導入し、`yt.py retro summary --measured-item <ID>` で完了記録を残せるようにしました。

## [3.3.15] - 2026-12-12

### 修正・改善
- **計器・パーサ・監視・診断の SSOT 統一と精度改善**（`scripts/yt/markdown_util.py`・`scripts/yt/decisions.py`・`scripts/yt/retro_collect.py`・`scripts/yt/retro_reversals.py`・`scripts/yt/retro_metrics.py`・`scripts/yt/retro_audit.py`・`scripts/yt/packs/github.py`・`scripts/yt/setup_check.py`）:
  - CommonMark 4.5 準拠のコードフェンス・HTML コメント除去を `markdown_util.py` へ単一化し、全 6 モジュールを統一しました。
  - `classify_outcome` と `EXCLUDED_REPLIES`（`Already done` / `済んだ`）を単一化し、全集計経路で `coalesce_replies`（UTC epoch 順）→除外の順に統一して `summary` / `insights` / `reversals` の分母・採用率を一致させました。
  - `retro reversals` で `--repo` 取得失敗を `failedRepos` 分離（欠測から `0.0%` を出さない）、未マージ revert PR の曖昧候補化、分子＞分母防止、2 文字 `work` 無境界部分一致の廃止、`profile.md` 既定読込を実装しました。
  - `decisions.py` で保存済み `"routine"` 短絡を廃止して ASCII 境界付き環境語×操作語共起および非フェンス `証明の階段:` の下限ガードを導入し、委譲マップに `noRecommendationCount`、再発監視に `matchedExposureCount` と `⏳` / `🟡` / `✅` 分離を追加しました。
  - `watch-pr` で `TIMED_OUT` / `CANCELLED` / `ERROR` 検知・失敗集合差分・全エンドポイント成功時基準確定を実装し、`inspect-pr` の re-run 重複を最新 1 件へ畳み込みました。
  - `retro metrics` の公式起動語同期と resume 時 `tool_use` 重複排除、`retro audit` の 0 件ログ `confidence: no_data`、`setup check` の現在プロジェクト限定 local MCP 判定と `PreToolUse` `onFailure: "block"` 検証を追加しました。
- **ドキュメント同期と構造契約テストの追加**（`docs/output-usage.md`・`docs/internals.md`・`docs/faq.md`）:
  - 出力例・JSON スキーマ例・`jq` 最新行畳み込み例・フック稼働状態の説明を現行実装へ同期し、JSON キー集合・7 種 `outcome`・分母契約テストを CI へ固定しました。

## [3.3.14] - 2026-12-12

### セキュリティ・修正
- **PreToolUse フックの fail-closed 化と内部状態保護の強化**（`scripts/yt/stop_gate.py`・`scripts/yt/board_guard.py`・`scripts/yt/path_guard.py`・`docs/uninstall.md`）:
  - 3 つの PreToolUse フックで例外・空入力・非 JSON オブジェクト入力時に終了コード 1 を返し、`hooks.json` の `onFailure: "block"` が有効に機能するよう修正しました。
  - `path-guard` と `docs/uninstall.md` の保護・削除対象に `item-snapshots.json` を追加しました。
- **`stop-gate` のバイパス経路を修正**（`scripts/yt/stop_gate.py`）:
  - deploy 系 CLI（`terraform` / `kubectl` / `helm` / `fly` / `wrangler` / `vercel` / `pulumi` / `gcloud` / `npm` / `cargo`）のターゲット解決を単一確定 `cand_cwds` と相対ディレクトリ指定へ統一しました。
  - `gh pr` / `gh issue` / `gh release` のオプション解析をコマンド別に分離し、`-R` 結合・未知連結短オプション・値位置および `--` 以降の `--help` を fail-closed 化しました。
  - `pulls/*/comments/*/replies` の無条件 `optional` 免除を削除し、`draft` MCP 免除を作成・保存専用ツールのみに厳格化しました。
  - 単独の `Bash` コマンドによる承認ディレクトリ・内部状態ファイル・`config.json` 改ざん（リダイレクト・ネスト実行・glob・祖先削除・`find -delete`・スクリプト書き込み）を検出してブロックするようにしました。
- **ボードデータ整合性・CLI `--help`・`retro --replies-only` の安全化**（`scripts/yt/board.py`・`scripts/yt/board_guard.py`・`skills/board/assets/board.html`・`scripts/yt/cli.py`・`scripts/yt/retro_collect.py`）:
  - Python と `board.html` の ISO 8601 時刻比較・並び順をタイムゾーン補完＋マイクロ秒精度の epoch 比較へ統一しました。
  - `board writes` の `--board` 読み込みを走査エラー・非 dict JSON で fail-closed 化し、`ORDER_ONLY` 更新から `handledAt` を省略、`existing_items` による decide 実効値事前検査を導入しました。
  - `board.html` の `Back to TODO` でページ即時完了（`doneUndo`）の 1 件と直前 `handledAt` のみを巻き戻すようにしました。
  - 2 階層サブコマンド（`retro` / `setup` / `hook`）の `--help` 転送を修正し、`retro collect --replies-only` に欠損/破損入力の fail-closed と原子書き込みを導入しました。

## [3.3.13] - 2026-12-12

### 追加・改善
- **一回限り承認トークンの失効条件を強化**（`scripts/yt/approval.py`・`scripts/yt/board_guard.py`・`scripts/yt/cli.py`）:
  - `approval grant` の既定 `--ttl` を `1800` 秒から `300` 秒（5 分）へ短縮し、明示的に未消費（`AVAILABLE`）トークンを失効できる `yt.py approval revoke [--doc-id ...] [--token-id ...]` を追加しました（実行中の `RESERVED` トークンは保護）。
  - `board-guard` が `write_db` を許可する境界で、`handledAt` 更新や `column`・`ask`・`choices` 変更を伴う項目の未消費トークンを自動失効するようにしました（`forwardedAt` のみの更新や deny 時は温存）。
- **`decide` 項目への構造化 `pair` 欄 JSON を追加**（`scripts/yt/board_guard.py`・`scripts/yt/board.py`・`skills/board/assets/board.html`・`skills/board/SKILL.md`・`skills/work/playbooks/decide.md`）:
  - ボード項目に `{peer, verdict[, unreached]}` または `{exempt}` の構造化 `pair` 欄を追加し、`board-guard` 検証・`board writes` の `CLEAR`・`board.html` 描画に対応しました（従来の `detail` 内 1 行 `ペア:` も後方互換で受理）。

## [3.3.12] - 2026-12-12

### 修正・改善
- **`yt retro watch` / `yt retro insights` の誤検知防止と精度・入力検証を改善**（`scripts/yt/decisions.py`）:
  - 推奨採用＋補足メモ（`adopted_modified`）を `watch` の再発判定（`rejected` / `deferred`）から切り離し、`freeformHits` と同様の参考枠（`modifiedHits`）へ分離しました。URL や完了メモを貼っただけの採用が再発（🔴）に誤計上されるのを防ぎます。
  - `watch add` と `evaluate_watches` の正規表現照合を大文字小文字無視（`re.IGNORECASE`）へ統一し、空文字や空白・改行のみに一致する広すぎる正規表現（末尾 `|`、`.*`、`\s+` 等）と未知の `--domain` 値を登録時に exit 2 で拒否するようにしました。
  - `--allow-zero-baseline`（導入前ベースライン 0 件）での初回発生時は「🔴 2 回目到達」ではなく「🟡 初回発生（累計 1 件）」と表示するようにしました。
  - `yt retro insights --now <日時>` 指定時に、指定時刻より未来のレコードを全体集計と `watch` 評価の両方から除外するようにしました。

## [3.3.11] - 2026-12-12

### 修正・改善
- **`yt retro watch add` の登録時セルフテストで AI 提案側 3 欄への一致を強制**（`scripts/yt/decisions.py`）:
  - `--match` 正規表現が人間の返事欄（`reply` / `replyNote`）のみに一致し、AI 提案側 3 欄（`title` / `recommended` / `url`）に 0 件一致する場合は既定で exit 2 拒否するようにしました（意図的に返事文言のみを狙う場合は `--reply-only` で明示解除可能）。
  - `watch add` の標準出力 JSON に `baselineCount` と `proposalMatchCount` を追加し、登録時点でベースライン件数と提案側一致件数を確認できるようにしました。

## [3.3.10] - 2026-12-12

### 追加・改善
- **文書ルール導入後の再発監視 `yt retro watch` を追加**（`scripts/yt/decisions.py`・`scripts/yt/cli.py`・`skills/retro/SKILL.md`・`docs/output-usage.md`・`docs/internals.md`）:
  - `yt.py retro watch add | list | close` を追加し、既存の `retro-state.json`（`watches` キー）で文書ルールや対策導入後の再発を監視できるようにしました。登録時に `--seed-id`（押し戻し outcome・5 欄一致・`repliedAt < since`）または導入前ベースライン >= 1 件のセルフテストを強制し、嘘の「再発 0 件」を防ぎます。
  - `yt.py retro insights` に `## 4. 文書ルール再発監視` を追加し、`detail` を除いた 5 欄（`title`・`recommended`・`reply`・`replyNote`・`url`）に対して導入前ベースライン件数・再発件数（🔴 2 回目到達）・監視期間の通過母数（exposure）・自由記述参考一致を自動表示するようにしました。
  - `docs/output-usage.md` の例 1・例 5 を、差し戻し履歴から CI・検査へ押し下げて `watch` で効果確認する一周へ更新しました。

## [3.3.9] - 2026-12-12

### 追加・改善
- **窓口の PR 一括照会・事前検証・載せ漏れ 1 パス化を追加**（`scripts/yt/packs/github.py`・`scripts/yt/cli.py`・`scripts/yt/board_guard.py`・`scripts/yt/board.py`・`scripts/yt/board_check.py`・`skills/board/SKILL.md`・`skills/board/playbooks/collect.md`・`skills/board/playbooks/dispatch.md`）:
  - `yt.py github inspect-pr <PR>...` を追加し、PR の版（`headRefOid`）・CI 集計・未チェック `- [ ]`・隔離環境での `patchId` を 1 回の実行で取得できるようにしました。
  - `yt.py board writes` に `board-guard` の事前検証（`validate_write_docs` 共通化）を組み込み、hard 違反は Artifact 書き込み前に停止し、soft 違反は `stderr` へ事前警告するようにしました。
  - `yt.py check missing` に `--changes`（`board.CLEAR` 規則を再現したメモリ合成）と `--receipt` を追加し、`collect.md` の載せ漏れ突合を `write_db` 前の 1 パスに統合しました。
- **個人用ボード前提を冒頭へ明記**（`README.md`・`README.en.md`）: 冒頭説明で個人用の 1 枚のボード（personal browser board）であることを明記しました。

## [3.3.8] - 2026-12-11

### 修正・改善
- **`yt retro` 全体の集計・分類・監査精度を改善**（`scripts/yt/retro_collect.py`・`scripts/yt/decisions.py`・`scripts/yt/retro_reversals.py`・`scripts/yt/retro_metrics.py`・`scripts/yt/retro_audit.py`・`docs/output-usage.md`）:
  - **推奨案の抽出とスキーマ整合**: `extract_recommendation` に 5 状態（`resolved` / `explicit_none` / `absent` / `missing_detail` / `unmatched`）を導入し、括弧付き選択肢・記号付き見出し・極性対・単一選択肢などを正確に照合できるようにしました。`decisions-*.jsonl` に `schemaVersion: 2` と `detail` を保存し、非破壊の追記照合 `sync-decisions --reconcile` を追加しました。
  - **分類と指標の一貫性**: 選択肢を選ばない自由記述（`reply == ""` かつ `replyNote` のみ）を `rejected` から `freeform` へ分離し、推奨なしの項目を `no_recommendation` として採択率分母・未解決率ゲートから除外しました。短時間の重複・押し直し返事を `coalesce_replies` で統合し、`summary`・`insights`・`reversals` 間の件数・分母を一致させました。
  - **切り戻し検証（`reversals`）**: Issue 起票由来の PR マージが `issue-` 接頭辞で非コード扱いへ漏れる不具合を修正し、ローカル未確認リポジトリを `0%` 切り戻しへ混ぜず `unverifiedRepos` に明示するようにしました。
  - **トークン計測（`metrics`）**: ストリーミング途中チャンクの `usage` 過小評価・`compact` の対象日フィルタ漏れ・ツール呼び出しのターン紐付け漏れ・セッション分類の重複を修正し、返事ターンの中央値・最大値出力を追加しました。
  - **棚卸し監査（`audit`）**: `--tz`（既定 `+09:00`）を追加して JST 深夜帯の取りこぼしを修正し、観測日数が 14 日未満の場合に `low_sample_window` 警告を付与しました。またコネクタ自動注入 MCP と設定 MCP の分離、`Bash(cmd *)` の引数なしコマンドや環境変数前置の照合漏れを修正しました。

## [3.3.7] - 2026-12-11

### 修正
- **中継返事への `handled` 同時指定を止め、配送中表示を保全**（`scripts/yt/board.py`・`scripts/yt/board_guard.py`・`skills/board/assets/board.html`・`skills/board/playbooks/answer.md`）: 作業セッションへ中継（`forward_session`）した返事に `forwarded: true` と `handled` を同時に付けると未回答 TODO に戻って見える不具合（Issue #125）を修正しました。`yt.py board writes` と `board-guard`（同一 batch 分割を含む）で同時指定および処理済み項目への `forwarded: true` を機械的に止め、処理完了・DONE 移行時のみ `forwardedAt` をクリアします。また `board.html` の `isDispatched` を `done` 以外の `forwardedAt >= repliedAt` へ拡張し、誤って `handledAt` が付いた場合でも未回答 TODO に戻らないようにしました。

## [3.3.6] - 2026-12-11

### 追加・改善
- **PR 本文に未チェックの確認項目が残る DONE 遷移を機械的に止めるガードを追加**（`scripts/yt/pr_checklist.py`・`scripts/yt/board.py`・`scripts/yt/board_check.py`・`scripts/yt/packs/github.py`・`skills/board/SKILL.md`・`skills/work/playbooks/build.md`）: `yt.py board writes` で `column: "done"` へ移す際、紐づく PR 本文に `- [ ]`（コードフェンス・HTML コメント・引用・打ち消し線のみは除外）が残っているか取得失敗した場合は `doneReason` が無ければ fail-closed で停止し、`column: "waiting"` と `waitFor` への残置を案内します。あわせて `donePrUrls` と `doneUncheckedDigest` を保存し、`yt.py check done` でも未チェック項目が残る DONE 項目を検出できるようにしました（Issue #122）。

## [3.3.5] - 2026-12-11

### 改善
- **成果物付きボード項目の題名とリンクの書き方を明記**（`skills/board/SKILL.md`）: ユーザーに見てほしい成果物（説明ページや設計文書など）がある項目は `title` で成果物を特定できるようにし、`url` は PR 等の対象のまま維持したうえで `links` に成果物の `label`・`url`（ローカルファイルは `detail` にパス）を書くルールを追加しました。

## [3.3.4] - 2026-12-11

### 修正
- **未処理返事がある項目の `column`/`ask`/`choices` 変更で `handled` 指定を必須化**（`scripts/yt/board.py`・`skills/board/playbooks/answer.md`・`skills/board/worker.md`）: 作業セッションへ配送済みの項目を版不一致やエラーで聞き直す際に `handled` を入れ忘れて TODO 項目が WAITING に出続ける不具合（Issue #117）を、`yt.py board writes` 側の fail-closed ガード（確認すべき `repliedAt` を案内）と手順書の明記で防ぐようにしました。

## [3.3.3] - 2026-12-11

### 追加・改善
- **自 PR 宛ての安全な bot コマンド単体 `gh pr comment` を `stop-gate` 対象外に**（`scripts/yt/stop_gate.py`）: 認証ユーザー本人の PR に対する `@coderabbitai` の読み取り・チェック系コマンド（`review` / `full review` / `summary` / `run pre-merge checks` / `help`）の 1 行リテラル単体投稿のみ、`stop-gate` の確認を不要にしました（他者 PR・照会失敗・`approve`/`resolve` 等の状態変更コマンド・人メンション混入・インライン環境変数上書き・`-F`/`--edit-last`/複数 `-R` 等はすべて fail-closed で確認へ回します）。

## [3.3.2] - 2026-12-11

### 修正
- **WAITING 列へ移った配送済み項目の表示を簡潔化**（`skills/board/assets/board.html`・`skills/board/playbooks/answer.md`）: 作業セッションへ配送済みで WAITING 列の先頭へ移った項目から `REPLIED` バッジと `DISPATCHED` 見出し行を取り除き、通常の WAITING 項目と同じ見た目で並ぶようにしました（裏の状態管理と進行中配送の Undo ガードは維持）。

## [3.3.1] - 2026-12-11

### 修正・改善
- **サブエージェント委譲と Linear 新規 Issue 起票のボード承認連携を修正**（`scripts/yt/approval.py`・`scripts/yt/stop_gate.py`・`skills/board/playbooks/answer.md`）: 空のサブエージェントへ `stop-gate` 対象操作を委譲する際の 3 段階手順（版確認→`yt.py approval grant --from-board`→本体操作）を明記し、Linear 新規起票（`save_issue` / `create_issue`）を単一 `linear-team:<KEY>` スコープと初期状態ホワイトリストで自動承認に対応しました（不正型・空/終了状態・複数 ID 矛盾・ID 不在時は一致不能ターゲットへ fail-closed 化）。
- **ボード返事の `forwardedAt` 3 状態管理を追加**（`scripts/yt/board.py`・`scripts/yt/board_guard.py`・`skills/board/assets/board.html`・`skills/board/playbooks/answer.md`・`skills/board/playbooks/collect.md`）: 作業セッションへ配送済みの返事に `forwardedAt` を記録し、未通知の返事（`REPLIED`）は TODO 下に残しつつ配送済み（`DISPATCHED`）を WAITING 先頭へ表示（進行中配送の Undo 破壊も防止）・`pending --plan` の二重配送を除外できるようにしました。
- **出力ガイドの可読性を改善**（`docs/output-usage.md`）: 活用例 1〜5・出力サンプル・`jq` 集計式・早見表の構成を残しつつ、タイトル・導入文・見出し・説明文を簡潔に書き直し、長文注釈やスキーマ・旧版互換仕様を折りたたみ表示へ整理しました。

## [3.3.0] - 2026-12-11

### 追加・改善
- **不要提案（見送り）の発生源分析と委譲マップの安全強化**（`scripts/yt/decisions.py`・`skills/retro/SKILL.md`）: `yt retro insights` に URL 優先・ID フォールバックでノイズ源（見送り集中発生源）を特定するセクションを新設し、停止下限（`stopReason != "routine"`）をすべて人間維持（🔴）へ固定、基準未達の `routine` を様子見（⚪）として全件合計の漏れを無くしました。あわせて `issue-` 項目の誤分類を修正し、`yt retro summary` にも計器異常警告（未解決 5% 超）と排他内訳を追加しています。
- **事後手戻り計測（`yt retro reversals`）の非コード分離・早期確定速報・完全排他化**（`scripts/yt/retro_reversals.py`）: 非コードカテゴリ（`post`・`issue`・`note`・`other`）の確定撤回を常時 `n/a（非コード）` とし、全体確定撤回率の分母を検証ソースありのコード案件のみに厳格化しました。あわせて見送り・未解決の重複計上を解消し、7 日未満の早期確定速報と履歴上の見送り・取り下げ変化候補の検出を追加しています。
- **窓口負荷計測（`yt retro metrics`）と棚卸し監査（`yt retro audit`）の精度・透明性を改善**（`scripts/yt/retro_metrics.py`・`scripts/yt/retro_audit.py`）: コスト予算超過時の自動桁拡張による丸め矛盾解消と応答内訳の明記、`retro audit` での実走査期間表示・設定定義/過去ログ専用 MCP の分離・非常駐スキル（`setup`・`help`）の分離を追加しました。
- **文書と実測仕様の同期**（`README.md`・`README.en.md`・`docs/output-usage.md`・`docs/internals.md`）: `docs/output-usage.md` の全活用例・出力形式・`jq` 集計式を実測仕様と同期し、`docs/internals.md` に `evals/decide-pair-review/` の位置づけを追記しました。

## [3.2.0] - 2026-12-10

### 追加・改善
- **判断育成インサイト `yt retro insights` と出題スナップショット復元・表記揺れ照合を追加**（`scripts/yt/decisions.py`・`scripts/yt/retro_collect.py`・`scripts/yt/cli.py`・`skills/retro/SKILL.md`・`docs/output-usage.md`）: `recommended` 抽出に先頭キー正規化照合（`案 A` / `Option A` / `①`→`1` 等）と未回答 `column == "you"` 項目の出題スナップショット（`item-snapshots.json`）復元を追加し、列移動や表記揺れによる欠損を防ぎました。あわせて `decisions-*.jsonl` へ後方互換の `choices`・`outcome`（4 象限＋未解決選択肢＋自由相談）・`domain`・`stopReason`・`recommendedStatus` を記録し、4 象限アウトカム・期間トレンド・`domain × stopReason` 委譲マップ・仕組み化候補・計器健全性チェック（`--strict`）を出す `yt retro insights` を追加しています。
- **窓口の応答数・読み直しトークンを圧縮する `yt board pending --plan`・空文脈サブエージェント並列委譲・コスト予算警告を追加**（`scripts/yt/board.py`・`skills/board/playbooks/answer.md`・`scripts/yt/retro_metrics.py`）: `yt board pending --plan` でルーティング（`forward_session` / `close_only` / `hold` / `handle_in_hub`）・`session`・`url`・ファイルパスを 1 発取得し、`answer.md` で承認済み PR マージ・調査をモデルを落とさず空の文脈のサブエージェント（`Agent` ツール）へ並列委譲・ボード読み書きを先頭 1 回／末尾 `write_db(batch)` 1 回へ集約しました。あわせて `yt retro metrics` に窓口 `Bash` / `Artifact` 回数（`tool_use.id` 重複排除）とコスト予算警告・`--strict-cost` を追加しています。
- **`decide` ペア手順の eval に大資料プローブ 2 本を追加**（`evals/decide-pair-review/`）: 複数文書に前提の食い違いが埋もれたプローブ `04-large-premise-auth-migration`・`05-large-premise-webhook-retry` を追加し、再計測結果を記録しました。

## [3.1.5] - 2026-12-10

### 追加・修正
- **`yt retro` の窓口検出・判断履歴自動読込・システムタグ除外と `yt --version` を追加**（`scripts/yt/retro_metrics.py`・`scripts/yt/retro_collect.py`・`scripts/yt/retro_reversals.py`・`scripts/yt/cli.py`）: `yt retro metrics` の窓口セッション判定を日本語フレーズ依存から `Skill(your-turn:board)` / `Artifact(read_db, write_db)` による構造判定へ拡張し（ワーカー誤検出を防止）、`yt retro collect` / `reversals` が `--board` / `--replies` 省略時も `decisions-*.jsonl` を UTC 時系列順で自動読み込みできるようにしました。あわせて `<artifact-view-context>` 等のシステム自動注入タグを除去してから発言判定するようにし、`yt --version` / `-V` を追加しています。

## [3.1.4] - 2026-12-10

### 追加・修正
- **`PreToolUse` フック 4 本に `onFailure: "block"` を設定し、障害時もフェイルクローズで保護**（`hooks/hooks.json`・`scripts/plugin.test.sh`・`docs/internals.md`）: `stop-gate`（Bash / MCP）・`board-guard`・`path-guard` がエラー終了した際に素通りせずブロックするようにし、プラグイン検証（`claude plugin validate`）と文書を同期しました。あわせて `worker.md` の純粋ベースマージ順序と `collect.md` の WAITING PR 購読条件を整合しています。
- **`decide` おすすめのペア報告ガードと `skills/` 変更 PR の計測欄チェックを追加**（`scripts/yt/board_guard.py`・`scripts/check-pr-metrics.py`・`.github/workflows/pr-metrics.yml`・`skills/work/playbooks/decide.md`）: `残す先:` のある decide 項目で定型 `ペア:` 1 行を必須検証するようにし（バッククォート付きラベルも検出）、`skills/` 配下の `.md` を変える PR では計測欄の「該当しない」選択や空の測り方・コードブロック内記述の誤認を防ぐ CI チェックを追加しました。
- **`stop-gate` のコマンド置換内 heredoc 追跡とラッパオプション解析を補強**（`scripts/yt/stop_gate.py`）: `_parse_heredoc_delim` による行継続・空クォートデリミタ対応、`_find_cmdsub_end` の内部 heredoc 追跡と算術式内 `<<` 除外、未解決コマンド置換の fail-closed 継続、`command` / `time` / `exec` のオプションおよび `--` 処理を修正しました。
- **版上げ PR マージ時の自動タグ・GitHub Release 作成ワークフローを追加**（`.github/workflows/release.yml`）: `main` への版上げマージ時に検証・`CHANGELOG.md` 抽出を経て注釈付きタグと GitHub Release を自動作成するようにしました。

## [3.1.3] - 2026-12-10

### 修正・改善
- **`stop-gate` シェルパーサの検出バイパスを修正**（`scripts/yt/stop_gate.py`・`scripts/stop-gate.test.sh`）: `process_heredocs` を生正規表現からクォート・`#` コメント・`$(...)` を追跡するパーサへ置き換え、コメント内・クォート内の偽 heredoc、サブシェル先頭コマンド置換 `$((cmd); ...)`、ANSI-C クォート `$'...'` による検出バイパスを解消しました。
- **同時作業セッション上限・`board writes` ガード・`check done` の WAITING 読み直し拡充を追加**（`scripts/yt/board.py`・`scripts/yt/board_check.py`・`scripts/yt/packs/github.py`・`skills/board/playbooks/dispatch.md`・`collect.md`・`docs/configuration.md`）: 同時作業セッションの上限（既定 5、`profile.md` で変更可）を明文化し、`yt.py board writes` に古い書き出しの拒否（`--max-age-minutes` 既定 30）と `column`/`ask` 変更時の既存 `detail` 消失防止ガードを追加しました。また `yt.py check done` で PR 文脈の `owner/repo#N`・CI 通過待ち・参照先ボード項目 ID（DONE/アーカイブ済み）・セッション ID 待ちを拾えるように拡張しています。

## [3.1.2] - 2026-12-10

### 修正・改善
- **ボード承認済み操作の二重 Allow を解消し、作業セッションへの承認レコード発行手順を追記**（`scripts/yt/approval.py`・`scripts/yt/stop_gate.py`・`skills/board/worker.md`・`docs/internals.md`）: ボード由来（`--from-board`）かつスコープ検証済みの一回限り承認レコードに一致し、安全境界（Bash は非展開クォート付き heredoc と先頭の単純な `cd <dir> &&` を除く単一裸コマンド、MCP はサービス別の閉じた必須宛先検証、削除系除外）を満たす操作で `PreToolUse` の `permissionDecision: "allow"` を返すようにしました（`--chat-approved` や条件外コマンドは従来どおりパススルー）。あわせて PR レビューコメント返信 API（`pulls/<n>/comments/<id>/replies`）をオプトイン消費とし、`worker.md` に `yt.py approval grant --from-board` の手順を追記しています。
- **作業セッションへの返事転送・立て直し手順と参照の重複を整理**（`skills/board/playbooks/answer.md`・`dispatch.md`・`collect.md`・`scripts/yt/session_start.py`）: 作業セッションへの返事転送時の `handledAt` 更新順やセッション起動確認・やり直し時の新規セッション起動条件を整理し、置き場と返事扱いの参照を正本への直接参照へ揃えました。

## [3.1.1] - 2026-12-10

### 修正・改善
- **`work` の decide で、判断が残る Issue のおすすめを出す前にペアへ当てるように変更**（`skills/work/playbooks/decide.md`・`skills/work/SKILL.md`）: 選択肢・おすすめ・根拠を、おすすめを作っていないエージェントに当ててから出すようにしました（事実を確かめれば終わる Issue には課しません）。相手の選び方・依頼・指摘の扱いは `pair` の「提案を出す前のレビュー」に従い、`packs.pair` が無効・未指定で外部モデルを使うと明記していない、または呼べない環境では、会話の経緯を渡さないサブエージェントに当てます。ボードで 1 回で聞くときと、作業の終わりの報告に、当てた相手と指摘ごとの採否を載せます。

## [3.1.0] - 2026-12-09

### 追加・変更
- **未集計の判断履歴に基づく軽い振り返り案内（`yt.py retro nudge`）を追加**（`scripts/yt/decisions.py`・`scripts/yt/cli.py`・`skills/board/playbooks/collect.md`）: 未集計の判断が既定 **20 件以上かつ 14 日以上経過**したとき（初回は最古の未集計 `repliedAt` 起点）、ボード更新回の収集報告末尾に `/your-turn:retro` の案内を 1 行だけ（非採用件数付きで）添えるようにしました。ボード TODO は作らず、`--record` で `retro-state.json` の `last_nudged_at` を記録してスルー時も同じ日数だけ連日通知を抑止します。しきい値調整・無効化は `profile.md` の `- 振り返りの促し:`（または `- Retro nudge:`）で行えます。
- **個人ログからチーム共通チェックへ昇格 PR を出す活用例（例 5）と設定仕様を文書化**（`docs/output-usage.md`・`docs/configuration.md`・`docs/internals.md`）: 例 1・例 2 の判断履歴・撤回率を根拠にリポジトリの CI・`CODEOWNERS`・`CLAUDE.md` へ昇格 PR を出し、マージ後に個人 `profile.md` の仮ルールを削除する手順と PR 集計テンプレート（生 JSONL 非コミット注記付き）を追加しました。

## [3.0.2] - 2026-12-09

### 修正・改善
- **`yt.py setup check` の MCP 名空白照合とメモ置き場パスの誤検知を修正**（`scripts/yt/setup_check.py`）: `--active-mcp` 判定（`mcp_matches`）で空白文字も `_` に正規化し、`claude.ai Google Calendar` 等が誤って `[NG]` になる不具合を解消しました。あわせて `_extract_local_paths` を節単位で判定し、`メモの置き場` 内の `owner/repo` 形式の GitHub Issues や URL をローカルディレクトリ不足 `[WARN]` として誤検知しないようにしました。`python3` 不足時の案内文も現行 5 フック一覧に更新しています。
- **出力ガイドを `docs/output-usage.md` へ改名し具体的な活用例を追加**（`docs/output-usage.md`・`README.md`・`README.en.md`・`scripts/plugin.test.sh`）: 旧 `docs/output-formats.md` を改名し、`retro summary` / `reversals` / `audit` / `metrics` と `jq` を使った 4+1 の実運用シナリオを冒頭に追加しました。

## [3.0.1] - 2026-12-09

### 修正・改善
- **`path-guard` がユーザー設定の振り返りサブディレクトリを遮断しないよう修正**（`scripts/yt/path_guard.py`）: `~/.local/state/your-turn` 配下の内部ファイル（`retro-state.json`・`.decisions.lock`・`.retro-state.*`・`decisions-*.jsonl`・`approvals/`・`stop-check/`）のみを `deny` し、同配下にユーザーが配置した振り返り用サブディレクトリ（`~/.local/state/your-turn/retro/` 等）への書き込みは許可するようにしました。
- **`stop-gate` / `stop-check`・`board.py`・`board_guard.py`・`board_check.py` の検知漏れを解消**（`scripts/yt/`）: `aws amplify start-job` のデプロイ検知追加、`PostToolUseFailure` 経由の複合コマンド（`git commit && ...`）でのコミット記録追加、`board writes` での直接 `handledAt` 指定の明示拒否、`waitFor` で TODO 項目 ID 無しにユーザー自身を待つ書き込みの遮断、`yt.py check missing` による `retro-state.json` ベースの計測日到来チェック連携を追加しました。
- **文書・ガイド・OGP 画像を v3 仕様へ同期**（`docs/`・`skills/`・`images/`）: フック 5 本一覧、`packs` 説明、画面内 `Help` ボタン案内、2 相承認ライフサイクル、既存ボード HTML の in-place 更新手順、`docs/output-formats.md` の使い方ガイドと `summary` / `audit` / `metrics` スキーマ、`images/ogp.png`（`8 Agent Skills`）とライフサイクル SVG を更新しました。

## [3.0.0] - 2026-12-09

### 追加・変更
- **2 相承認トークンと純粋なベースマージ検証**（`scripts/yt/approval.py`・`scripts/yt/stop_gate.py`・`scripts/yt/packs/github.py`・`hooks/hooks.json`）: `PreToolUse` ではトークンを削除せず `RESERVED` 状態（リース 600 秒以上、既定 900 秒）へ仮予約し、`PostToolUse`・`PostToolUseFailure` のいずれでもコマンド開始後は外部副作用の未完了を証明できないため fail-closed で確定削除します。`AVAILABLE` へ戻すのは未実行の `PreToolUse` 多段拒否ロールバック時のみとし、ロック獲得は期限付きで競合時も回収件数を報告して `deny` します（事後フック自体が届かない場合のみ `leaseUntil` 失効後に整理）。承認後に同一 base リポジトリ・ブランチからの純粋なベースマージのみが入った PR は、設定・環境変数（`GIT_ATTR_NOSYSTEM=1`・`GIT_ATTR_SOURCE` 除去・`git >= 2.43` 検査・`merge.default` 含む）を隔離した `git merge-tree --write-tree` 優先（該当時は API 検証へフォールバック）・GitHub Git Trees API（厳格な `mode`/`type`/`sha`・`truncated: false`・木内 D/F 衝突と孤立 tree 拒否）比較フォールバックで元の承認を通します（発行・消費とも `baseRef`・`baseRepo` を必須検証、サーバー側は head SHA を束縛）。AWS のデプロイ検出を `amplify`・`ecs`・`lambda` へ拡張し、グローバル真偽オプション誤認や大文字小文字区別を含むディレクトリ束縛を修正しました。
- **`path-guard` と `stop-check` フックを追加**（`scripts/yt/path_guard.py`・`scripts/yt/stop_check.py`・`hooks/hooks.json`）: `Edit|Write|MultiEdit` が `~/.local/state/your-turn/**` と `~/.local/state/board-guard/**` を指すときは `deny`、`~/.config/your-turn/**` は `ask` とします。`Stop` フックは、セッション中に `git commit` した上流追跡付きリポジトリに未 push コミット（`@{u}..HEAD`）が残っていれば 1 回だけ止めて通知します。
- **URL アリバイの穴を閉鎖**（`scripts/yt/board_guard.py`）: TODO でおすすめを書く場合、`links` に URL を置くだけでは通さず、原典と `detail` 内の具体的な根拠の両方を必須にしました。
- **不変な判断履歴と読み取り専用の棚卸し**（`scripts/yt/decisions.py`・`scripts/yt/retro_audit.py`・`scripts/yt/board.py`）: `board pending|writes` 実行時に `~/.local/state/your-turn/decisions-YYYY-MM.jsonl`（追記専用・`Already done` / `済んだ` 除外）へ自動同期し、`yt.py retro summary` と `yt.py retro audit`（0 呼び出し MCP・未使用スキル・未使用候補 `permissions.allow` の読み取り専用一覧）を追加しました。
- **統合 CLI `yt.py` とスキル整理（v3）**（`scripts/yt.py`・`scripts/yt/`・`skills/`）: スクリプト群を `yt.py` 配下へ統合し、スキル構成を `board`・`work`・`review`・`retro`・`help`・`setup`・`pair`・`principles` の 8 スキルへ再編しました。

## [2.10.0] - 2026-12-08

### 変更
- **停止ゲートが、承認の記録が無い操作を拒否せず、画面で確認するように変更**（`skills/flow-board/scripts/stop-gate-check.py`・`skills/flow-board/scripts/approval.py`・`hooks/stop-gate.sh`・`docs/internals*.md`）: これまで、承認の記録が無い merge・force push・デプロイ・外部投稿などは `deny` で止めていました。本版からは `permissionDecision: "ask"` を返し、Claude Code の確認画面で人が許可できます。`claude -p` では確認画面を出せないため、`ask` は拒否と同じ結果になり、コマンドは実行されません。版（head の SHA）を特定できない PR の merge は、これまでどおり `deny` です。
- **停止ゲートの検出を縮小**（`skills/flow-board/scripts/stop-gate-check.py`）: ローカルの `git merge` の検出、REST での Issue の PATCH のうち本文系のフィールド（`body`・`title`・`assignees`・`labels`・`milestone`）だけを更新するもの、MCP の `add_comment_to_pending_review`（未提出のレビューへのコメントの追加）を止めなくし、重複していた判定の関数を消しました。`state` を含む PATCH（Issue の終了など）は、これまでどおり止めます。外した操作は、停止ゲートでは止まらなくなります。
- **停止ゲートの判定の補足**（`skills/flow-board/scripts/stop-gate-check.py`）: `approval.py grant` と同じ Bash 呼び出しに入れた操作は、`ask` でなく `deny` のままです。PR の番号を省いた `gh pr comment` と `gh pr review` は、`ask` になります。
- **「個人で緩めない」を、チームの止まる条件だけに変更**（`skills/flow-board/references/stop-rules.md`・`hooks/session-start.sh`・`skills/flow-board/SKILL.md`・`skills/setup/SKILL.md`・`skills/setup/scripts/migrate-defaults.py`・`docs/`）: これまで、同梱の 4 条件とチームの条件の両方を、個人の `profile.md` で緩めないとしていました。本版からは、緩められないのはチームの `.your-turn/stop-rules.md` の条件だけです。同梱の 4 条件は、引き続き積み上げの下限です。
- **公開の既定に置く条件を、守る 4 つのためのものに限定**（`CONTRIBUTING.md`・`skills/flow-retro/SKILL.md`・`skills/flow-board/references/stop-rules.md`・`skills/setup/SKILL.md`）: 寄稿の数字の要件を「あると採否の助けになる」程度にし、計測日の登録と pstack の参照を、必須から外しました。効きを数えると決めた直しだけ、数える日を `waitFor` に書きます。
- **`pair` に、役割の表と役割ごとのモデルの表を追加**（`skills/pair/SKILL.md`・`skills/pair/references/partners/codex.md`・`skills/pair/references/partners/gemini.md`・`skills/flow-build/SKILL.md`）: 仕事を役割に当て、役割を相手に当てる手順を入れました。レビュー役を別の会社にする決まり、呼ぶセッションと窓口の例外、呼べないときの扱い、使い捨て作業ツリーでの検証を含みます。役割ごとのモデルは、相手ごとの呼び方のファイルの表に置きます。従来の「相手を選ぶ」の節は、この表にまとめました。
- **ボードの返事の扱いと置き場の決まりを 1 か所に集約**（`skills/flow-board/playbooks/answer.md`・`skills/principles/references/records.md`）: 返事の扱いを `answer.md` の「返事の扱い」に、残す先の表と archive の決まりを `records.md` に寄せました。文書の形を固定していた `plugin.test.sh` の検査 3 件（画像参照と孤児アセット、docs の行数上限、FAQ の問数と setup の棚卸しの確認）は外しました。

## [2.9.0] - 2026-12-07

### 追加
- **ボードの TODO を、窓口が付けたおすすめの順に並べ、順番の理由を 1 行で出すように変更**（`skills/flow-board/assets/board.html`・`skills/flow-board/playbooks/collect.md`・`skills/flow-board/SKILL.md`）: これまで TODO は更新の新しい順に並ぶだけでした。窓口は集める回で、TODO の項目すべてに順番 `rank` と理由 `rankReason` を付けます。順番の根拠は、ほかの人や作業を止めているか、期限や日付、戻しにくさとセキュリティ、待っている長さの順に当てます。ページは `rank` の小さい順に並べ、することの下に理由を 1 行で出します。`rank` の無い項目は、そのあとに更新の新しい順で出ます。WAITING と DONE の並びは変わりません。
- **TODO をドラッグで手で並べ替えられるように変更**（`skills/flow-board/assets/board.html`）: 手で動かした項目は、すぐ上に置いた項目の直後に出て、「Moved by you」と表示されます。手で置いた位置は、窓口がその項目を書き換えるまで続き、書き換えたあとは窓口の順番に戻ります。ON HOLD の項目を TODO の行に落とすと、保留を外してその位置に戻します。「Use Claude's order」のボタンで、手で置いた位置をすべて消して窓口の順番に戻せます。
- **手で並べた位置を、AI の書き込みから守るように変更**（`skills/flow-board/scripts/board-guard.sh`）: 手で並べた位置の欄（`userAfter`・`userMovedAt`）を Claude が書くと、返事の欄と同じく止めます。
- **`board.py writes` が `rank` と `rankReason` を扱うように変更**（`skills/flow-board/scripts/board.py`）: `rank` は有限の数か `null` だけを通し、`rank` を書くときは改行の無い 1 行の `rankReason` を求めます。順番と理由だけを書く変更では `updatedAt` を変えません。列か `ask` が変わるときは、書かなかった `rank` と `rankReason` を空にします。

## [2.8.9] - 2026-12-07

### 変更
- **停止ゲートが Linear の `save_issue` の Done/Canceled を Issue の ID で照合するよう変更**（`skills/flow-board/scripts/stop-gate-check.py`）: Linear の `save_issue` は Issue の ID を `id` で渡しますが、これまで照合の対象に入っていませんでした。このため、ボードの項目の承認（`ABC-298` など）が照合されず、ツール名で出し直した承認がどの Issue の Done にも効いていました。Issue の ID（`id`・`issueId`・`issue_id`）があるときは、照合の対象をその Issue の ID だけにしました。ID の無い新規作成は、これまでどおりツール名で照合します。
- **スマホから操作する手順の説明を Remote Control の流れに変更**（`docs/daily-guide.md`・`docs/daily-guide.en.md`・`README.md`・`README.en.md`・`skills/help/SKILL.md`）: パソコンで `claude rc` を実行してできたセッションを、スマホの Claude アプリから操作する流れに説明を直しました。README の「導入」から、この説明（daily-guide の Tips）へのリンクを足しました。
- **ボードのレシート行を 2 行の表示に変更**（`skills/flow-board/assets/board.html`）: 1 行目に「Synced 2 h ago — found → on board:」と数の意味を示し、2 行目に発生源ごとの「見つけた数 → ボードに載せた数」を並べるようにしました。未確認の発生源は、これまでどおり赤い `name: unverified (reason)` で出ます。画面幅が狭いときは、2 行目が発生源の区切りで折り返します。

## [2.8.8] - 2026-12-07

### 変更
- **`flow-retro` の撤回の原因を件数にせず記録だけに変更**（`skills/flow-retro/scripts/reversals.py`・`skills/flow-retro/scripts/calibration.py`・`skills/flow-retro/SKILL.md`・`docs/output-formats*.md`・`docs/uninstall*.md`）: 2.8.7 で足した原因ごとの件数（`reversalCauses`）を、`reversals.json` にも `calibration-digest.json` にも出さないようにしました。人が付けた原因は、`reversals.json` の `confirmedReversals` と `ambiguousCandidates` の各項目の `cause` にだけ記録されます。2.8.7 で `calibration-digest.json` に記録した期間の `reversalCauses` は、そのまま残ります。
- **`flow-retro` の振り返りの日の文書に撤回の原因を残す手順を追加**（`skills/flow-retro/SKILL.md`）: `reversals.json` は一時フォルダに置かれ次の回まで残らないため、手順 7 で書く `<振り返りの日>.md` に、撤回と確定した全項目の原因（付いていなければ `未記入`）と、原因を選ぶのに迷った項目を書くようにしました。迷った項目は、手順 3 で原因を付けたあとに人に聞きます。

## [2.8.7] - 2026-12-07

### 追加・変更
- **`flow-retro` に期間別の判断の仕事の成果表を追加**（`skills/flow-retro/scripts/outcomes.py`・`skills/flow-retro/SKILL.md`・`docs/output-formats*.md`・`docs/internals*.md`）: 返事履歴・`reversals.py` の判定 JSON・較正ダイジェストから、種類別の判断件数・採用率・撤回件数と撤回率・難しい判断の件数・扱った文脈の数・まとめ答えの規模を期間ごとに `decision-outcomes.json` と `decision-outcomes.md` へ出力する手順を、手順 7 に追加しました。生の返事本文や案件 ID は出力しません。
- **`flow-retro` に撤回の原因分類を追加**（`skills/flow-retro/scripts/reversals.py`・`skills/flow-retro/scripts/calibration.py`・`skills/flow-retro/SKILL.md`・`docs/output-formats*.md`・`docs/uninstall*.md`）: 手順 3 で撤回と確定した項目に、人が原因を 1 つ（判断ミス・材料ミス・状況変化）付けるようにしました。`reversals.py --cause <項目ID>=<原因>` で `reversals.json` に残り、`calibration-digest.json` に期間ごとの件数（`reversalCauses`）として引き継がれます。成果表への内訳表示はありません。
- **`setup`・`self-check`・`help` に必須ツールと使う連携の機械確認を追加**（`skills/setup/scripts/self-check.sh`・`skills/setup/SKILL.md`・`skills/help/SKILL.md`・`docs/configuration*.md`・`docs/troubleshooting*.md`）: `self-check.sh --prereq-only` で必須ツールと `gh` の認証、`profile.md` で有効にした連携だけを確かめ、不足には直し方を `[承認後実行可]` と `[本人操作・完了待ち]` に分けて出します。`setup` は手順 1 の最初にこの確認を行い、`help` の設定状況にも不足を表示します。
- **FAQ に 4 問を追加**（`docs/faq.md`・`docs/faq.en.md`）: 保護レベル、委任の強さ、`help` と `self-check` の違い、`setup` の再実行の 4 問を日英に足し、14 問にしました。
- **`README` 日英の先頭に shields.io バッジを追加**（`README.md`・`README.en.md`）。

## [2.8.6] - 2026-12-07

### 変更・追加
- **`README` 導入手順の実行先明記と `daily-guide` へのスマホ操作 Tips 追加**（`README.md`・`README.en.md`・`docs/daily-guide.md`・`docs/daily-guide.en.md`）: 日英の `README` 導入手順で `/your-turn:setup` の実行先および判断待ちのボード・並列作業セッションの稼働先が Claude Code のデスクトップアプリであることを明記しました。あわせて日英の `daily-guide` 末尾に、遠隔再接続できるターミナル（Rex 推奨）で `claude rc --permission-mode auto` を実行してスマホから操作する Tips と、`--permission-mode auto` 下でもプラグインの停止ゲート用フックが優先して遮断する範囲および停止ゲートの対象外となる範囲を追記しました。

## [2.8.5] - 2026-12-07

### 追加・変更・修正
- **保護レベルの可視化・`setup` 棚卸し提案・`help` の `.your-turn/` 非失敗確認**（`skills/setup/SKILL.md`・`skills/setup/scripts/self-check.sh`・`skills/help/SKILL.md`）: `setup`・`help` の「いまの設定状況 / Current Configuration」および `self-check.sh` に、現在の実行環境で停止ゲート（`stop-gate.sh`）とフックが実際に効いているか、Codex・Antigravity 単体ではフック不在であること、実行時 fail-open の検知は `self-check` の範囲外であることを明示しました。あわせて `setup` 手順 1 に既存フック一覧と干渉候補（`deny` 系・承認要求系・旧版重複）の指摘と既存個人スキルへの散文棚卸し（`reversals.py --prose-audit`）をボード TODO 1 件として提案する導線（自動実行なし）を追加し、`help` の `.your-turn/` 確認を不在・サブディレクトリ・非 Git 環境でも終了コード `0` を返し symlink 境界を守る手順に改めました。
- **FAQ 文書（日・英 10 問）の追加・`snapshot` 範囲明示・`README` 冒頭 2 段落化・外部参照画像の復元**（`docs/faq.md`・`docs/faq.en.md`・`docs/configuration*.md`・`docs/uninstall*.md`・`README.md`・`README.en.md`・`CONTRIBUTING.md`・`images/*.png`）: 導入条件・既存スキル／フックとの双方向の共存範囲・「較正」の定義と対象範囲・動作環境とデータ境界をまとめた FAQ（3 節・10 問）を日英で追加して `README` 索引に掲載し、`calibration.py snapshot` に個人フックが含まれないことを設定・アンインストール文書に明記しました。あわせて日英 `README` の冒頭説明を「判断の集約」と採用・撤回集計による見直しの 2 段落構成に差し替え、2026-12-03 公開記事から raw URL で外部参照されている画像 3 枚（`images/decision-queue.png`・`images/acceptance-rate.png`・`images/morning.png`）を復元しました。

## [2.8.4] - 2026-12-07

### 変更・修正
- **文書の責務別分割と `README` の索引特化・孤児アセット検査の追加**（`README.md`・`README.en.md`・`docs/*.md`・`scripts/plugin.test.sh`・`CONTRIBUTING.md`・`skills/help/SKILL.md`）: ルートの旧 `INSTALL.md` / `INSTALL.en.md` と `docs/architecture-and-formats.md` を廃止して `docs/` 配下の 4 系統・日英 18 文書（一枚ガイド `daily-guide`、参照ガイド `configuration` / `troubleshooting` / `team-rollout` / `uninstall`、詳細ガイド `internals` / `output-formats` / `lifecycle`、スキル一覧 `skills`）へ責務ごとに小分けし、日英の `README` を「判断の集約」レイヤーの実測記録リンクと索引に徹する構成に整理しました。あわせて未使用画像 7 点を削除し、`scripts/plugin.test.sh` に文書単位の行数上限・索引掲載・括弧補足禁止・`images/` および `assets/` の孤児アセット禁止検査を追加しました。

## [2.8.3] - 2026-12-06

### 変更・修正
- **PR マージ承認トークンを発行時・消費時の両方で head SHA に束縛し、`gh api` エンドポイント正規化を強化**（`skills/flow-board/scripts/approval.py`・`skills/flow-board/scripts/stop-gate-check.py`・`skills/flow-board/playbooks/answer.md`）: 承認トークン発行後に通常 push で未レビューコミットが追加された際に別コードがマージされるのを防ぐため、PR マージ承認レコードを 40〜64 桁の head SHA 付きキー（`pr-merge-v1:`）に束縛して発行時・消費時の両方で GitHub 上の現在 PR head SHA と照合するようにしました（`gh pr merge` の `--match-head-commit`、`gh api pulls/*/merge` の `-f sha=`、`mcp__*__merge_pull_request` の `sha` を必須化し、`--auto` およびドットセグメント・パーセントエンコード等の非標準エンドポイント表記をフェイルクローズで `deny` します。未消費の旧形式 PR マージ承認トークンは再承認が必要です）。
- **返事履歴の単体書き出し（`collect.py --replies-only`）と状態欄保持・`self-check` 文書整合**（`skills/flow-retro/scripts/collect.py`・`INSTALL`・`docs/architecture-and-formats.md`）: ボードの `items`・`archive` 書き出しフォルダから期間指定やセッション記録走査なしで生の返事履歴（`replies.jsonl`）を手元に保存できる `--replies-only`（および `--since` 省略・`state`/`doneBy`/単発返信スナップショット保持・複数経路の補完マージ）を追加し、`self-check.sh` の検査範囲記述を実装実態（前提コマンド・設定構文・`hooks.json` 配線・`session-start.sh` 単体出力）に揃えました。
- **`README.md` / `README.en.md` の 32 行再構成と合成デモ GIF 群の廃止**（`README.md`・`README.en.md`・`scripts/plugin.test.sh`）: 日英の `README` を朝のつかみ・役割と制約 4 点・`images/hero.png`・導入手順・文書リンク 2 件・ライセンスのみの 32 行に縮めて行数上限を 41 行に締め、生成フレームの合成デモ GIF 群（`images/demo-*.gif`）と `demos/` を廃止しました。

## [2.8.2] - 2026-12-06

### 変更・修正
- **`git push --force` の承認トークンをリポジトリ＋単一宛先ブランチ/ref に束縛し、全シェルスクリプトに `unset CDPATH` を横展開**（`skills/flow-board/scripts/approval.py`・`skills/flow-board/scripts/stop-gate-check.py`・`skills/flow-board/playbooks/answer.md`・全 `.sh`）: 従来リポジトリパス単体や素の ref 名にも一致し得て別リポジトリ・別ブランチへ流用され得た `force_push` の一回限り承認レコードを、`<owner/repo>@<宛先ref>` または `<Git作業ツリーパス>@<宛先ref>`（発行時の `origin` 実効 push URL 込み）に束縛し、単体名・現在ブランチ依存指定・多段/設定 `alias`・`-c` 設定・`remote.*.mirror`/`+push`・`submodule.recurse`・`:` 付き非完全修飾宛先・fork PR 誤発行等をフェイルクローズ（`deny`）する形に改めました（更新前に発行済み・未消費の旧形式 `force_push` トークンは再承認が必要です）。あわせて全シェルスクリプト（計 23 本）に `unset CDPATH` と `mktemp -d` 失敗ガードを揃えました。

## [2.8.1] - 2026-12-06

### 変更・修正
- **ローカル `git merge` の承認トークンをリポジトリ＋単一ブランチ/ref に束縛**（`skills/flow-board/scripts/approval.py`・`skills/flow-board/scripts/stop-gate-check.py`・`hooks/stop-gate.sh`・`skills/flow-board/playbooks/answer.md`）: 従来ブランチ名単体でも消費でき別リポジトリの同名ブランチに流用され得たローカル `git merge` の一回限り承認レコードを、`<owner/repo>@<単一ref>` または `<Git作業ツリーパス>@<単一ref>` の組に束縛し、ブランチ単体・リポジトリ単体・非 Git ディレクトリ・複数マージ元になり得る `FETCH_HEAD`・未解決の作業ディレクトリ変更や省略長オプションをフェイルクローズ（`deny`）する形に改めました（更新前に発行済み・未消費の旧形式ローカル merge トークンは再承認が必要です）。
- **文書群の読者 2 層分離と重複削除・`writing` 読み手試験の拡張・デモ GIF の遷移速度修正**（`README`・`docs/daily-guide`・`INSTALL`・`docs/architecture-and-formats.md`・`skills/writing/SKILL.md`・`demos/render_demos.py`・`images/demo-*.gif`）: 人間が通読する文書を `README` と `docs/daily-guide` の 2 本に絞り、`INSTALL` と `docs/architecture-and-formats.md` を参照資料と明記してクイックスタートと信頼モデル注記の重複を正本へ集約しました。あわせて `writing` の読み手試験に「10 秒読んで何の道具か 1 文で言えるか」を追加し、高速すぎたデモ GIF を 1 コマ 4.8〜5.5 秒表示・無限ループに修正しました。

## [2.8.0] - 2026-12-06

### 追加・変更
- **停止ルールの決定的ゲート `stop-gate.sh` と一回限り承認トークン `approval.py`・`board-guard.sh` の再試行遮断**（`hooks/stop-gate.sh`・`skills/flow-board/scripts/stop-gate-check.py`・`hooks/hooks.json`・`skills/flow-board/scripts/approval.py`・`skills/flow-board/scripts/board-guard.sh`・`INSTALL`）: `PreToolUse` で列挙された `git merge` / `gh pr merge`、force push、主要デプロイ CLI、外部投稿（PR レビュー・コメント投稿、Issue クローズ、Slack/Chatwork/Gmail 送信等。シェルラッパ・コマンド置換内部も検査し `_draft` 系は除外）を検出し、ボードの未処理承認返事から発行した一回限りのローカル承認レコード（`~/.local/state/your-turn/approvals/`）が無ければ再試行でも毎回 `deny` する誤操作防止ガードレールを追加しました。あわせて `board-guard.sh` でも返事欄の AI 書き込み・未来時刻・原典なき推奨・文面なき外部投稿承認を再試行込みで遮断し、機械と prose の境界を `INSTALL` と `docs/architecture-and-formats.md` に明記しました。
- **較正資産の持ち出しスナップショットと較正ダイジェスト `calibration.py`・出口手順の整備**（`skills/flow-retro/scripts/calibration.py`・`skills/flow-retro/scripts/collect.py`・`flow-retro`・`INSTALL`・`README`）: 有効なルール束（`~/.config/your-turn/`・個人スキル差分・`.your-turn/`）を破損検知用 SHA-256 マニフェスト付きで書き出し・復元する `snapshot` / `restore` と、生履歴を含めず種類別・証明の階段別の採用率と撤回率推移だけを保存・読み戻す `calibration-digest.json` / `.md` を追加しました。
- **集約の証跡（`_receipt`）と未確認発生源・計測日超過の検出**（`skills/flow-board/scripts/board.py`・`skills/flow-board/scripts/board-check.py`・`skills/flow-board/assets/board.html`・`flow-board`）: 収集時刻・発生源別の検出／配置件数・3 値学び候補（`Accepted` / 理由付き `Rejected` / `Backlog`、次回以降も追記保持）を記録する `board.py receipt` とボード上部の `#receipt` 表示を追加し、連携切れ等の `unverified` 発生源および計測日到来の `flow-retro` 未実施項目を `board-check.py missing` で浮上させるようにしました。
- **撤回率計算・散文監査スクリプト `reversals.py` と振り返り・提示・証明規格の拡充**（`skills/flow-retro/scripts/reversals.py`・`flow-retro`・`flow-board`・`flow-pr-review`・`pair`・`help`・`principles/references/choose-by-numbers.md`・`flow-decide`）: 返事スナップショットと git 履歴から推奨採用率・確定撤回率（revert。未検証時は `unknown`）・期間未満除外・人間確定用の曖昧候補および散文バイト数監査（`--prose-audit`）を出力する `reversals.py`、盲検アブレーション棚卸しモード、強さの 4 階層と例外期限、ボード項目の「その場だけで決められる」提示規格、戻しにくい変更での 5 段階「証明の階段」（`1`〜`5` / `unproven`＋`確認済み`）、子セッションで承認を水増ししない規約（`worker.md`）、測定妥当性 7 問を追加しました。
- **非エンジニア導入路と 1 枚案内・設定推定・再現可能デモ・`README` の役割別圧縮**（`setup`・`skills/setup/scripts/estimate-profile.py`・`docs/daily-guide*.md`・`docs/architecture-and-formats.md`・`demos/`・`images/demo-*.gif`・`images/lifecycle-*.svg`・`README`・`INSTALL`・`help`）: Slack / Chatwork・Linear・Google Calendar を標準収集対象として選べる導線と専門用語を除いた 1 枚案内（日・英）、同一ワークスペース内 2 セッション以上の `tool_use` 履歴から設定案を推定する `estimate-profile.py`、仕組みの内訳表と出力スキーマ仕様書、合成データから再生成できる朝のひと回し／`flow-retro` デモ GIF と 1 件ライフサイクル図を追加し、`README`（日・英）を初見の窓口として圧縮して運用詳細を `INSTALL` と `help` に集約しました。

## [2.7.0] - 2026-12-06

### 変更（移行上の注意）
- **停止条件の積み上げ規則の統一**（`hooks/session-start.sh`・`flow-board/references/stop-rules.md`・`setup`）: 従来は `profile.md` の `優先する規則` を同梱 `stop-rules.md` の差し替えとも解釈できる文面でしたが、本版から止まる条件は「同梱の 4 条件 ⊆ チームの `.your-turn/stop-rules.md` ⊆ 個人の `委任の強さ`・`優先する規則`」の単調増加の積み上げに統一しました（どの層も下位の停止条件を緩めない扱いになります。チームが追加した停止条件を見直す場合は計測値を添えて `.your-turn/` へ PR を出します）。

### 追加・変更
- **リポジトリ内のチーム初期値（`.your-turn/`）対応**（`hooks/session-start.sh`・`skills/writing/scripts/skill-nudge.sh`・`flow-board`・`flow-build`・`flow-decide`・`flow-pr-fix`・`pair`・`principles`・`help`・`INSTALL`・`CONTRIBUTING`）: リポジトリの `.your-turn/stop-rules.md` と `.your-turn/principles/`（`.your-turn/` 内の実ファイルのみ対象）をセッション開始時および対象リポジトリのファイル編集前フックで自動検出・促すようにし、3 層（個人／チーム `.your-turn/`／公開デフォルト）の配布・卒業手順を `INSTALL` と `CONTRIBUTING` に明記しました。
- **`setup` の全項目既定値化・単一ノブ・既定値移行スクリプト `migrate-defaults.py`・自己点検 `self-check.sh` の追加**（`setup`・`flow-board`・`help`・`INSTALL`）: 初回キッティングで全項目に既定値を与えて必須確認 1 回（止まる条件と単一ノブ `委任の強さ: 標準 / 慎重 / 最小委任`。子セッション依頼文へも転記）で最初のボードまで到達できるようにしました。更新時は世代マーカー（`<!-- your-turn-defaults: 2 -->`）を読んで未変更の旧既定値だけを新既定値へ置換し利用者の選択・symlink・権限を保持して報告する `skills/setup/scripts/migrate-defaults.py` と、前提コマンド・設定構文・フック配線と `session-start.sh` 単体出力・ボード URL 形式を検査する `skills/setup/scripts/self-check.sh`（およびセッション内での `read_db` 到達確認）を実行します。
- **`README`・`INSTALL` の再構成と「育つループ」図の追加**（`README`・`INSTALL`・`images/loop-*.svg`）: ペルソナ別の変化・3 手順の導入・Before/After・4 段階の循環図（ライト／ダーク対応 SVG）・データの置き場と出口の説明を最初の画面で確認できる構成に改め、文書間の役割分担と旧見出しアンカー互換を整備しました。
- **設計・実装・検証原則の拡充と第三者ライセンス表記の整備**（`principles`・`flow-build`・`flow-decide`・`flow-board`・`THIRD_PARTY_NOTICES.md`）: 根本原因修正と納品単位の順序証明（`flow-build`）、振る舞いテストの 2 編集判定（`test-first.md`）、冪等性の差分適用と再実行検証（`contracts-at-boundaries.md`）、呼び出し側一括移行と PR 境界の規律（`plan-the-change.md`）、感触判断での条件付き試作比較（`flow-decide`）、評価試行の完走・再現性確認（`choose-by-numbers.md`）を追加し、`pstack v0.15.51` の出典バージョン併記を揃えました。

## [2.6.0] - 2026-12-06

### 変更・追加
- **会話の口調を既定注入なし（setup 時の任意選択）に変更**（`hooks/session-start.sh`・`setup`・`help`・`README`・`INSTALL`）: `profile.md` に口調指定が無いときや `標準` のときは口調を注入せず標準文体のままとし、`/your-turn:setup` の最後に任意の 1 問（標準／ギャル口調／カスタム）として選択する形に改めました。v2.5.0 / v2.5.1 で既定注入の対象だった既存設定では、更新後に `/your-turn:setup` を実行した際に一度だけ継続するか標準文体に戻すかを確認します。
- **採用された推奨への撤回判定ウィンドウを既定 7 日に変更**（`flow-retro`・`INSTALL`）: 推奨をそのまま採用した返事に対する撤回（手戻り）の判定ウィンドウ既定値を 30 日から 7 日に変更し、`profile.md` の `- 撤回判定ウィンドウ:`（英語 `- Reversal window:`）で日数を変更できるようにしました（仕組み・方針の変更は従来どおり個別の計測日で判定します）。
- **macOS（Bash 3.2）の CI ジョブと `board.html` の検証テストを追加**（`.github/workflows/test.yml`・`flow-board`）: GitHub Actions に `macos-latest`（システム標準 Bash 3.2）で全スクリプトテストを実行する `scripts-macos` ジョブを追加し、`board.html` の DOM・スキーマ整合およびインライン JS の状態遷移を検証する `board-html.test.sh` を追加しました。

## [2.5.1] - 2026-12-06

### 修正
- **任意の置き場（メモ・振り返り・課題）を使わない設定時のフォールバック統一**（`flow-board`・`flow-retro`・`principles`）: `profile.md` で「メモの置き場」「振り返りの置き場」が未指定または `なし`（`none`）のとき、および「課題の置き場」が `なし`（`none`）のときに、勝手にフォルダやファイルを作らずボードの TODO・対象 PR・会話出力へ振り分ける規則を統一し、元の置き場を持たず会話から直接載せたボード項目（`chat-<名前>`・`source` 無し）が次の収集回で自動 DONE にならないよう明記しました。

## [2.5.0] - 2026-12-06

### 追加・変更
- **会話のギャル口調の既定化と拡張・差し替え対応**（`hooks/session-start.sh`・`setup`・`help`）: キッティング済み（`profile.md` あり）のセッションで、明るく結論ファーストな技術好きギャル口調（コード・PR・Issue・文書等は標準文体）を既定で注入するようにしました（既存の `v2.x` 利用者も更新後から有効になります。標準文体への切り替えや無効化は `/your-turn:setup`、または `~/.config/your-turn/profile.md` に `- 会話の口調: 標準（丁寧・簡潔）` や `- 会話の口調: なし` を追記するだけで行えます。未セットアップ時は従来どおり何も注入しません）。
- **設定更新時の既存 `profile.md` 保護とカスタマイズ手順の文書化**（`setup`・`INSTALL`・`README`）: `/your-turn:setup` で既存設定を更新する際にテンプレート上書きで個人拡張を消さず差分編集する規則を明記し、口調・スキル（`writing`・`principles`・`pair` の `extend`／`replace`）・停止ルールの拡張と差し替え方法を `INSTALL.md`（および `INSTALL.en.md`）にまとめて `README` から誘導するようにしました。
- **位置づけの明記とコントリビューションガイド・PR テンプレートの追加**（`README`・`CONTRIBUTING`・`.github/pull_request_template.md`）: 使い続けることで任せ方の較正が溜まりチームへ配れる位置づけを `README`（日・英）に追記し、検査スクリプトの作法一覧および実運用で育ったルールを計測値つきでデフォルトへ提案する寄稿形式を `CONTRIBUTING.md` にまとめました。

## [2.4.1] - 2026-12-05

### 修正
- **`/your-turn:help` へのメモ・振り返り置き場の表示追加**（`help`）: 現在の設定状況に `profile.md` のメモ・振り返りの置き場（設定がある場合）も表示するようにしました。
- **Gemini 呼び出し時の許可設定ファイルの差し替え受け口**（`pair`）: `profile.md` にリポジトリ・言語別の許可 JSON 指定がある場合、`agy` の `--settings` にそちらを渡す手順を `references/partners/gemini.md` に明記しました。

## [2.4.0] - 2026-12-05

### 追加・変更
- **ON HOLD の期限到来検出を機械化**（`flow-board`）: `board-check.py done` が `remindAt` の日付になった ON HOLD 項目（`hold: true`）を検出し、画面の `Back to TODO` 操作時も含めて解除時に古い `remindAt` をクリアするようにしました。
- **スマホからの運用手順の明記と停止ルール正典の一本化**（`README`・`INSTALL`・`setup`）: Claude モバイルアプリ＋Remote Control（`claude rc` / `claude --rc`）での運用方法を `README` に追加し、旧見本 `CLAUDE.example*.md` を廃止して停止ルールの参照先を `skills/flow-board/references/stop-rules.md` に統一しました。あわせて `config.json` の `requiredSkills` に指定できる 3 カテゴリ（`writing`・`principles`・`pair`）と実在スキル確認を `setup` に明記しました。

### 修正
- **`board.py writes` での返事欄の除外**（`flow-board`）: 変更入力に誤って `reply`・`replyNote`・`repliedAt`・`replies` が含まれていた場合でも、`writes` の出力から明示的に除外するようにしました。

## [2.3.0] - 2026-12-05

### 追加・変更
- **差し戻しの単位と上限（3 回）の統一**（`flow-build`・`flow-pr-fix`・`pair`）: チェックの失敗や検証の不合格を直すときは、失敗したチェック・触ってよい範囲（scope）・試行回数（N/3）を明示し、すでに通っている箇所の書き直しや scope 外の隣接箇所の変更を禁じるようにしました。同一のチェック失敗の修正または `flow-pr-fix` の修正 push が 3 回に達しても合格しない場合は 4 回目を試さず、計画・前提・分割の見直しとしてボードの TODO（未使用時は会話）に上げて止まります（ローカル環境の事情で確認自体を実行できない項目は、従来どおり PR 本文に未確認項目として残します）。
- **ボード URL の単一正本化**（`setup`・`help`・`flow-board`）: ボード URL の正本を `~/.config/your-turn/config.json` の `boardUrl` の 1 か所に統一し、`help` でも `config.json` から URL を表示するようにしました（`boardUrl` が空のときは `board-guard.sh` も含めて既存の `profile.md` 記載へフォールバックする後方互換を維持）。

### 修正
- **子セッションへの優先規則の伝播**（`flow-board`）: `profile.md` に優先する規則の指定がある場合、既定の `stop-rules.md` / `worker.md` との差分を作業セッションへの依頼文にも転記し、連絡ツールへの投稿は子セッションでも文面提示で止まるように揃えました。
- **`requiredSkills` の拡張・差し替え時の整合**（`writing/scripts/skill-nudge.sh`・各スキル）: Plugin 利用時に `principles` を名前空間なしで `extend` した場合も Plugin の原則ファイル Read で通過できるようにし、`~/.claude/skills` / `~/.agents/skills` の個人スキルや別スキルへ `replace` した際は止める文面と各スキルの参照が既定スキルの章構成を前提にしないようにしました。
- **メモ置き場の複数フォルダ・サブフォルダ対応の統一**（`flow-board`）: `collect.md` の手順記述を `board-check.py` の実装（複数フォルダ指定可、`archive/` を除くサブフォルダ再帰走査）に揃えました。

## [2.2.0] - 2026-12-05

### 変更
- **高リスク領域の仕様判断を停止条件とレビュー対象に明記**（`flow-board`・`pair`）: 未合意の認証・認可・決済・個人情報・テナント境界の仕様判断では必ず止まって聞き、受け取り前に相手モデルのレビューも通すようにしました（Issue や設計書で人が承認済みの仕様を実装する作業は止めません）。

## [2.1.1] - 2026-12-05

### 変更
- **声かけフレーズ 3 種の動作差と効果測定ループの明示**（`README`・`help`）: 「さあやるぞ / 更新して」（再収集＋更新＋整理）、「今どうなってる？」（読み取り専用）、「整理して」（再収集なしの DONE 退避・完了子セッション整理）の違いを表で明記し、`waitFor` の計測日による仕組みの自己剪定ループと Plugin 版 OGP 画像を反映しました。

## [2.1.0] - 2026-12-05

### 追加・変更
- **ボード突き合わせ・作業セッション共通規約・振り返り集計スクリプトの同梱**（`flow-board`・`flow-retro`）: 載せ漏れや待ち解消を検出する `board-check.py`、子セッションに埋め込む `worker.md`、セッション記録と返事履歴を集計する `flow-retro/scripts/collect.py` を追加しました。
- **第三者検証と PR 作法の強化**（`flow-build`・`flow-pr-fix`・`pair`・`writing`）: マージ推奨前の書いていないエージェントによる判定（`patch-id` 記録）、`watch-pr.sh` での人と bot の区別、相手別呼び出しリファレンスとテーブル駆動の `skill-nudge.sh`、コミットリンク列挙・画面証跡・更新直前の本文再取得・読み手の試験を統合しました。

## [2.0.0] - 2026-12-05

### 追加・変更
- **Claude Code Plugin 化**: `/plugin marketplace add` と `/plugin install` の 2 コマンドで導入でき、`~/.claude/CLAUDE.md` や `settings.json` の手動編集なしでフックと 11 本のスキルが動くようにしました。未キッティング時はフックが無動作で通過し、`/plugin disable your-turn` でいつでも一時停止できます。
- **`setup` / `help` スキルと個人設定の分離**: `/your-turn:setup` で課題管理（Linear / GitHub Issues / Jira / Notion / なし）・連絡ツールと読む範囲・予定ツール・既存スキルとの拡張（`extend`）/ 差し替え（`replace`）を対話設定し、`~/.config/your-turn/` に保存できるようにしました。`/your-turn:help` で日英の使い方と設定状況を確認できます。
- **残作業がある Issue の自動完了防止とボード整理**: 未完了のチェックボックスや残作業が残る Issue に `Closes` を付けない運用と、更新・整理時のみの前日以前 DONE 退避および完了済み子セッションのアーカイブを追加しました。

### 修正
- **ボードの保留（Put on hold）維持**: `column` を省略した更新で保留状態が消える不具合を修正しました。
