# Changelog

Plugin の更新前に、各バージョンで利用者から見える挙動がどう変わるかを確認するための記録です（内部のリファクタリングやテスト整備のみの変更は載せません）。開発者向けの決まりの変更は、各版の「開発者向け」に分けて載せます。各バージョンは同名の Git タグ（`vX.Y.Z`）および GitHub Release と対応します。7.x 以前の版は GitHub Releases を参照してください。

## [13.0.2] - 2026-12-31

### 改善・修正
- **`yt.py board serve` で接続が途中で切れたときに、端末へトレースバックを出さず静かに閉じるようにしました**（`scripts/yt/board_serve.py`・`docs/configuration.md`）:
  - ブラウザの先読み接続破棄やスマートフォンのバックグラウンド移行でポート転送の TCP 接続がリセットされたとき（`ConnectionError`）、不要なスタックトレースを出力せずそのまま待ち受けを続けるようにしました。
  - `docs/configuration.md` に、スマートフォン側のバックグラウンド停止やサーバー再起動でポート転送が切れたときはターミナルアプリ側から開き直す旨を追記しました。

## [13.0.1] - 2026-12-31

### 改善・修正
- **文書・スキル・ボード画面の案内をエージェント非依存の簡潔な記述に揃えました**（`README.md`・`README.en.md`・`docs/`・`skills/`・`scripts/yt/`）:
  - `README`・`docs/daily-guide`・`docs/configuration.md`・`docs/threat-model.md`・`board.html` のトーストやヘルプ表示・`setup check` の案内から、Claude Code デスクトップアプリや Artifact 専用を前提にしていた古い表現を外し、Claude Code・Codex CLI・Antigravity のどれで使っても迷わない表記に整理しました。
  - `skills/board/references/stop-rules.md` で会話合意へのフォールバック条件が「Artifact を使えない環境」のまま残っていた箇所を、手元の `boardStore` 利用環境と矛盾しないよう「ボードを使えない環境」に修正しました。

## [13.0.0] - 2026-12-31

### 破壊的変更（窓口のステートレス化とボード項目での受け渡しへの一本化）
- **特定のエージェント固有のセッション間中継を廃止し、窓口と作業セッションの受け渡しをボードの項目に統一しました**（`scripts/yt/`・`skills/board/`・`skills/board/assets/board.html`）:
  - `yt.py board hub`（`hub.json` への窓口リモートセッション ID 登録）と `yt.py board brief forward`・`retarget`、および `skills/board/playbooks/switch.md` は無くなります。窓口はセッション固有の状態を持たないため、別のセッションや別のエージェント（Claude Code・Codex CLI・Antigravity など）に切り替えたときも引き継ぎ操作なしでそのまま続けられます。
  - `yt.py board pending --plan` の `route` から `"forward_session"` と `onHoldSessions` が無くなり、`"handle_in_hub"` は `"handle"` になります。`forwarded`・`forwardedAt` とページの `Dispatched` 表示は無くなります（既存のボード項目に古い `session`・`forwardedAt` が残っていてもそのまま読めます）。
  - 項目の重複防止と `WAITING` の `waitFor` 検査は、`session_...` ID ではなく対象 URL・課題 ID・日付・ボード項目 ID で照合します。`waitFor` が作業セッション完了待ちの `WAITING` 項目は、毎回 `updatedAt` つきで確認対象に出ます。

### 追加・改善
- **作業セッション向けの依頼文生成と書き込み範囲の保護をハーネス非依存にしました**（`scripts/yt/board_brief.py`・`scripts/yt/board_store.py`）:
  - `yt.py board brief [dispatch] --spec <ファイル|-> [--item <項目の ID>]` は、窓口 ID の登録なしで依頼文を組み立て、`--item` 指定時はそのボード項目を更新して結果を渡す案内を埋めます。
  - `yt.py board apply [--store <置き場>] --writes <ファイル> [--item <項目の ID>]` で `--item` を指定すると、`items` のその項目 1 件への `update` だけを受け付け、他項目の変更・新規作成と項番採番・削除・`archive` への書き込みを拒否します。
- **Artifact と手元の `boardStore` の双方向の切り替え手順と、スマートフォンからのポート転送利用を整えました**（`skills/board/SKILL.md`・`skills/setup/SKILL.md`・`scripts/yt/board_serve.py`・`docs/configuration.md`）:
  - Claude Code の窓口（または `/your-turn:setup`）で「Artifact に切り替えて」「手元のボードに切り替えて」と伝えると、項目・項番・返事履歴・`archive` を保ったまま正本の置き場を切り替えられます。
  - `yt.py board serve` が `127.0.0.1` と `localhost` をポート番号によらず受け付けるようになり、リモート対応ターミナルや SSH のポート転送でローカル側のポート番号が変わっても `--allow-host` なしでそのまま開けます。

## [12.1.0] - 2026-12-30

### 追加・改善
- **方針判断の選択肢と判断履歴からの還元先に、対象プロジェクトの目的・成功指標・設計原則を位置づけました**（`skills/board/references/items.md`・`skills/retro/SKILL.md`・`docs/output-usage.md`）:
  - 方針を決める項目（`stopReason: "policy"`）の `choices` では、求められたとおりに作る案だけでなく、対象リポジトリの目的・成功指標と確かめた事実に照らして、見送る案やより小さく確かめる案も当てはまれば候補に含めるようにしました。
  - `/your-turn:retro` で AI のおすすめ（`recommended`）と人の返事のずれや合意（`agreed`）を還元するとき、対象プロジェクトの目的・成功指標や設計原則の未記載が原因であれば、対象リポジトリの文書へそれらを明記する PR 案を出すようにしました。

## [12.0.0] - 2026-12-29

### 破壊的変更（外部サービス知識と会話検閲フックを本体から分離）
- **Python コアから特定の外部サービス連携（`packs.github`・`yt.py github`）を外しました**（`scripts/yt/`・`skills/setup/SKILL.md`・`docs/configuration.md`）。`your-turn` 本体の必須ツールは `python3`（3.9 以上）だけになり、どのリポジトリ・課題管理・連絡ツール・予定表を読むかはすべて `~/.your-turn/config/profile.md` の `## 集める所` と接続済みの MCP・CLI で決めます。
  - `yt.py github inspect-pr` と、`yt.py board writes`・`board pending`・`check missing` 内部からの `gh` 自動呼び出しは無くなります。`yt.py check missing` は、集めた対象の一覧ファイル（`--targets` または `--issues`）と手元のメモ（`--notes`）と収集レシート（`--receipt`）をローカルで突き合わせます。
  - `config.json` に残っている `packs` キーは無視され、`yt.py setup check` が `[WARN]` で知らせます。
- **会話の文末を正規表現で検査していた `stop-check` フックを廃止しました**（`hooks/hooks.json`・`docs/threat-model.md`）。同梱フックは `session-start`（運用プロフィールと止まる条件の場所の注入）と `board-guard`（ボードの返事欄・項番・対象重複・待ち先の保護）の 2 本になります。
- **`skills/board/` の外部サービス別・細切れの手順ファイルを `playbooks/collect.md`・`playbooks/answer.md`・`SKILL.md` に統合しました**（`skills/board/`）。

### 修正・改善
- **`yt.py board archive` で再オープン後の項目を退避するとき、旧世代の返事欄（`repliedAt` 等）がトップレベルに転写されて `board apply` が止まる不具合を修正しました**（`scripts/yt/board_archive.py`）。返事の履歴（`replies`・`undoneReplies`）は今までどおり統合されます。
- **`board-guard` が `PreToolUse` の時点で永続の `handledAt` 水位を更新していた問題を修正しました**（`scripts/yt/board_guard.py`）。書き込みが失敗したときでも未処理の返事の保護が失われません。
- **`askVersion` の算出に `ask` を含め、列を DONE に移すときは `session` と `userAction` を自動で空にするようにしました**（`scripts/yt/decisions.py`・`scripts/yt/board.py`）。

## [11.0.0] - 2026-12-29

### 破壊的変更（`profile.md` を 2 節にする）
- **`~/.your-turn/config/profile.md` を、「集める所」と「止まる所」の 2 節にしました**（[#347](https://github.com/ryusukeokimatsu/your-turn/pull/347)・`scripts/yt/config.py`・`skills/board/references/stop-rules.md`・`skills/setup/SKILL.md`・`docs/configuration.md`）。止まる所の足し引きは、`## 止まる所` に 1 行に 1 つ、`- 聞かずに進める: <操作と範囲>` か `- 先に聞く: <操作と範囲>` で書きます。この節の行は、そのまま作業セッションへの依頼文に入ります。今までの `profile.md` は、次のように置き換えてください:
  - `## ボードと連携ツール` の見出しは `## 集める所` にします。中のキー（`課題の置き場`・`連絡ツール` など）は変わりません。`- ボード:` の行は消します。
  - `- 委任の強さ: 標準` は消します。`慎重` は `- 先に聞く: PR の draft 解除と Issue の状態変更`、`最小委任` は `- 先に聞く: 外部に残る書き込み全般（ブランチへの push、draft PR の作成・更新、bot スレッドへの返信、Issue 本文の書き換え）` と書きます。
  - `- 聞かずに進めてよい操作:` の下の箇条書きは、1 行ずつ `- 聞かずに進める: <操作と範囲>` にします。
  - `- 優先する規則:` は無くなります。足したい決まりは、上の 2 つの形で書きます。
  - `- 同時作業セッション上限: <数>` は、`config.json` の `"maxWorkSessions": <数>` に移します。
  - `- 作業の進め方:` は無くなります。作業セッションに使わせるスキルや手順は、ユーザーが指定したときに窓口が依頼文に書きます。
  - `## その他の個人運用` は無くなります。
- **古い書き方が残っている間は、聞く側に倒します**（[#347](https://github.com/ryusukeokimatsu/your-turn/pull/347)・`scripts/yt/session_start.py`・`scripts/yt/board_brief.py`・`scripts/yt/setup_check.py`）。`## 優先する規則` の節か上のキーが残っていると、セッションの開始時に書き直しを促して、書き直すまで外部に残る書き込みの前に聞きます。`yt.py board brief dispatch` は依頼文を出さずに止まり、`yt.py setup check` は `[WARN]` を出します。
- **`/your-turn:setup` が聞くことを 2 問にしました**（[#347](https://github.com/ryusukeokimatsu/your-turn/pull/347)・`skills/setup/SKILL.md`）。使う連携と、Auto Mode 連携の 2 つです。止まる所は、同梱の 4 条件のまま書き出します。

### 追加
- **ボードの正本を、手元のフォルダにも置けるようにしました**（[#345](https://github.com/ryusukeokimatsu/your-turn/pull/345)・[#346](https://github.com/ryusukeokimatsu/your-turn/pull/346)・[#348](https://github.com/ryusukeokimatsu/your-turn/pull/348)・`scripts/yt/board_store.py`・`scripts/yt/board_serve.py`）。Claude Code 以外のエージェント（Codex CLI など）を窓口にするための置き場です。`config.json` に `boardStore` を書かなければ、今までどおり Artifact を使います。
  - `config.json` の `boardStore` に手元のフォルダを書くと、正本をそこに置きます。`boardUrl` には、下の `board serve` が出す URL を書きます。
  - `yt.py board export` が正本を書き出し、`yt.py board apply` が書き込みます。`apply` は、`board-guard` と同じ検査を、書く直前の正本に対して行います。
  - `yt.py board serve` が、同じボードのページを `http://127.0.0.1:8787/` で配ります。止めるまで動きます。ページから書けるのは、返事・保留・並べ替えだけです。返事を保存したら、チャットで「答えた」と伝えます。
  - `stop-check` は、`board apply` もボードへの書き込みとして数えます。
  - 手順は `docs/configuration.md` の「Codex CLI・Antigravity・Agent Skills 単体利用」にあります。

### 修正・改善
- **`docs/output-usage.md` の活用例から、振り返りの手順に無い「チームへ広げる」を外しました**（[#344](https://github.com/ryusukeokimatsu/your-turn/pull/344)）。
- **`README.md`・`README.en.md` から、1 件が進む流れの説明を消しました**（[#342](https://github.com/ryusukeokimatsu/your-turn/pull/342)）。

## [10.1.0] - 2026-12-28

### 変更
- **`yt.py github inspect-pr` の出力から `patchId`・`patchIdError` が無くなりました**（[#339](https://github.com/ryusukeokimatsu/your-turn/pull/339)・`scripts/yt/packs/github.py`）。この値を使う手順もボードの欄もありませんでした。`gh pr diff` に失敗したときは `diffError` に理由が入ります。差分が空のときは、今までどおり `diffSha256` が空文字になります。

### 修正・改善
- **`skills/board/playbooks/dispatch.md` の「やり直すとき」を、やり直す手順だけにしました**（[#339](https://github.com/ryusukeokimatsu/your-turn/pull/339)）。プラグインの更新後にフックエラーで止まったときの説明は、`docs/configuration.md` にあります。
- **`docs/threat-model.md` の「主な実装ファイル」の表の行名を、中身に合わせました**（[#340](https://github.com/ryusukeokimatsu/your-turn/pull/340)）。

### 開発者向け
- **`README.md`・`README.en.md`・`docs/`・`SKILL.md` にサイズの上限を置きました**（[#338](https://github.com/ryusukeokimatsu/your-turn/pull/338)・`tests/plugin.test.sh`）。`README` は各 3,700 bytes、`docs/*.md` は合計 29,000 bytes、`skills/*/SKILL.md` は合計 35,000 bytes です。超えるときは、ほかを削るか、上限を上げて PR に理由を書きます。

## [10.0.0] - 2026-12-28

### 破壊的変更（ボード・窓口・記録だけを残す）
- **同梱スキルを `board`・`setup`・`retro` の 3 本にしました**（[#334](https://github.com/ryusukeokimatsu/your-turn/pull/334)・`skills/`）:
  - `/your-turn:work`・`/your-turn:review`・`/your-turn:help` は無くなります。Issue の進め方と PR の読み方は、利用者が自分のスキルや手順として持ちます。`work`・`review` を使い続けるときは、前の版の `skills/work`・`skills/review` を個人スキルの置き場（`~/.claude/skills/` など）へ写してください。使い方は `/your-turn:setup` と `docs/daily-guide.md` にあります。
  - 作業のセッションへの依頼文は、対象の URL を渡します。`profile.md` に `- 作業の進め方:`（使うスキルや手順の名前）を書くと、その名前を 1 行足します。
  - 項目の `choiceWork` の値は、決まった 3 つの名前から、任意の 1 行の文字列になります。既存の項目の `build`・`decide`・`pr-fix` はそのまま読め、選ばれるとその名前を作業のセッションに渡します。
  - 作業のセッションの報告は、変えたこと、確かめたことと証拠、行えなかったこと、次にユーザーが行う操作の 4 つです。
  - `yt.py watch-pr` を消しました。
- **書き方と進め方のためのガードと決まりを外しました**（[#333](https://github.com/ryusukeokimatsu/your-turn/pull/333)・`scripts/yt/board_guard.py`・`scripts/yt/stop_check.py`）。どう書くか、どう確かめるか、どこで止まるかは、`profile.md` と自分のリポジトリの決まりで決めます:
  - `stop-check` は、未 push のコミットを知らせなくなります。窓口が会話でだけ質問したときの検知は残ります。
  - `board-guard` は、書き方（表の形、見出しの文字数、おすすめの原典と根拠、`userAction`、言い回し）を検査しなくなります。型・列挙・必須欄の検査と、返事のあとの問いや承認済みの文面の差し替えを止める検査は残ります。
  - PR 本文の未チェック項目が残ると DONE にさせない仕組みと、欄 `doneReason`・`doneUncheckedDigest`・`donePrUrls` を消しました。
  - `rankReason` は任意になります。TODO に順位を必ず付けさせるガードと、順位の付け直しは無くなります。
  - 判断の分類 `domain` を消しました。`stopReason` とおすすめ（`recommendedChoice`）は、書かれた値だけを使います。`recommendedChoice` の無い項目は、ページにも振り返りにも「おすすめ無し」として出ます。
  - `config.json` の `evidenceUrlPrefixes`、`profile.md` の `- 会話の口調:`・`- 定型の投稿操作:` は読まれなくなります。残っていてもエラーにはなりません。定型の投稿操作と同じことは、`- 聞かずに進めてよい操作:` に書けます。
  - 置き場の決まり（`records.md`）を、全セッションの開始時に渡さなくなります。
  - 自分の PR は、マージできる状態なら TODO、それ以外（draft を含む）は WAITING に入ります。レビュー依頼の PR は、書き手が人でも bot でも TODO に入ります。
  - `yt.py check missing --today`、`retro record --domain`、`retro watch add --domain`、`retro insights --measured-item` は無くなります。`yt.py github inspect-pr` の出力から `body`・`uncheckedChecklist` が無くなります。
  - 外した欄を持つ既存の項目と記録は、そのまま読めます。
- **手順から呼ばれないコマンドと、旧版への互換を消しました**（[#332](https://github.com/ryusukeokimatsu/your-turn/pull/332)・`scripts/yt/`）:
  - `yt.py check woken`・`check done`、`board hub show`、`board pending` の `--plan` なしの出力と `--include-forwarded`・`--full-detail`、`check missing` の `--linear`・`--max-receipt-age-hours`、`github inspect-pr --no-diff`、`retro insights --reconcile`、`retro record --note` は無くなります。`board pending` は `--plan` が必須です。
  - ボードの URL は `config.json` の `boardUrl` からだけ読みます。`profile.md` の `ボード:` 行にだけ書いている場合は、`boardUrl` に書き直してください。
  - `retro messages`・`retro insights` の `--tz` の既定は、`+09:00` 固定から実行環境の時差になります。
  - 既存の TODO と問いが違う連絡ツールの項目を同じ対象に足す書き込みは、例外なく止めて、既存の項目への統合を求めます。
  - 項目の `choiceBindings` は使わない欄になります。残っている項目はそのまま更新できます。
- **`docs/` を `configuration.md`・`output-usage.md`・`daily-guide.md`（日英）・`threat-model.md` の 4 本にしました**（[#334](https://github.com/ryusukeokimatsu/your-turn/pull/334)）。アンインストールと FAQ の、判断と操作に要る部分は `configuration.md` にあります。`REVIEW.md` を消しました。

### 修正・改善
- **旧版から持ち越した項目の `detail` を、返事のあとに更新できるようにしました**（[#336](https://github.com/ryusukeokimatsu/your-turn/pull/336)・`scripts/yt/board.py`・`scripts/yt/board_guard.py`）。投稿文（`---` 区切り）を含む項目と、投稿を尋ねる問いの項目は、今までどおり返事のあとの差し替えを止めます。
- **`README.md`・`README.en.md` に、1 件が進む流れ（集める・書き込みを検査する・返事を進める・記録する）を足しました**（[#334](https://github.com/ryusukeokimatsu/your-turn/pull/334)）。
- ボードのページ（`board.html`）が変わったため、版を上げたあとの最初の更新で、ページの差し替えを 1 回聞きます。

### 開発者向け
- **`scripts/` を実行時のコードだけにしました**（[#335](https://github.com/ryusukeokimatsu/your-turn/pull/335)）。テストは `tests/`、CI 用の補助は `tools/` にあります。全テストの実行は `bash tests/test.sh` です。
- **スキルの `description` の上限を 1,024 字にしました**（[#334](https://github.com/ryusukeokimatsu/your-turn/pull/334)・`tools/check-skills.sh`）。
- **PR に計測値を求める決まりを外しました**（[#333](https://github.com/ryusukeokimatsu/your-turn/pull/333)・PR テンプレート・`CONTRIBUTING.md`）。

## [9.1.0] - 2026-12-28

### 変更
- **自分が作成した PR の draft 解除を、条件なしで聞かずに行うようにしました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)・`skills/board/references/stop-rules.md`・`skills/work/playbooks/pr-fix.md`）。今までは `CODEOWNERS` による自動のレビュー依頼だけのときに限っていました。CI が通り、未確認事項を本文に書いたあとに解除します。`委任の強さ` が `慎重`・`最小委任` のときは、今までどおり解除の前に聞きます。
- **作業のセッションが、担当 Issue への記録を聞かずに行うようにしました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)・`skills/board/worker.md`）。本文の書き換え、完了・取消を除く状態の変更、人のメンションの無い記録コメントが対象です。依頼文に埋め込む決まりに書かれておらず、手元にスキルの無いセッションは進捗コメントの前で止まっていました。
- **`session-start` フックが、`CLAUDE_ENV_FILE` へ `CLAUDE_SESSION_ID`・`CLAUDE_TRANSCRIPT_PATH` を書き出さなくなりました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)・`scripts/yt/session_start.py`）。同梱のコードはこの 2 つを読みません。個人のスクリプトで使っている場合は、フック入力の `session_id`・`transcript_path` を読んでください。

### 修正・改善
- **窓口が「反映済みで定型の投稿操作が未実施の DONE 項目」を進められるようにしました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)・`skills/board/playbooks/collect/waiting.md`）。`board pending --plan` が出すこの区分の進め方が、手順にありませんでした。
- **ボードの保存メッセージを直しました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)・`skills/board/assets/board.html`）。`Send to Claude` ボタンがある表示では、会話で「答えた」と送る案内を出しません。ボードのページを同じ `boardUrl` に公開し直すと反映されます。
- **`- 聞かずに進めてよい操作:`・`- 定型の投稿操作:` は `## 優先する規則` の下に書いたものだけが効くことを、設定の表と setup・retro の手順に書きました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)・`docs/configuration.md`）。別の節に書いた行は読まれません。
- **`board-guard` の表示文と `-h` の usage を、実際の動きに合わせました**（[#330](https://github.com/ryusukeokimatsu/your-turn/pull/330)）。`board-guard` は、直すまで毎回止めます（「初回だけ止める」と読める文を直しました）。`yt.py board`・`yt.py check` の usage にコマンド群の名前が出ます。
- **README と `docs/` を、判断と操作に要ることだけに絞って短くしました**（[#329](https://github.com/ryusukeokimatsu/your-turn/pull/329)。動きは変わりません）。

## [9.0.1] - 2026-12-28

### 修正・改善
- **`yt.py setup check` と文書の、コードの動きと食い違っていた説明を直しました**（[#327](https://github.com/ryusukeokimatsu/your-turn/pull/327)。動きは変わりません）:
  - `git` の表示文と `docs/configuration.md` の必須ツール: stop-check フックの未 push 確認は、`packs.github` の値によらず `git` を使います（`git` が無いと検知は働きません）。今までは `packs.github` が有効なときだけ使うと読めました。
  - `docs/output-usage.md` と `skills/retro/SKILL.md`: `retro watch add --signal stop-log:<hook>` で発火件数を数えられるのは、同梱の `board-guard`・`stop-check` と、止めた記録を `~/.your-turn/state/stop-log.jsonl` に同じ形式で追記するフックだけです。追記しないフックは常に 0 件になるため、`manual` で登録してください。
  - `docs/faq.md` の自己点検の表に、「プロフィールが空です」「ボード URL の形式が不正です」と、`gh` の不足が `[WARN]` になる場合を足しました。
  - `docs/skills.md` の `retro` の説明、`skills/setup/SKILL.md` の廃止キーの案内、`skills/board/playbooks/dispatch.md` の依頼文の行の順、`yt.py board brief --spec` のヘルプ文（`notes`）を、実際の動きに合わせました。
  - 9.0.0 の節の記述を 1 か所直しました。`yt.py setup check` が `[WARN]` で知らせるのは `config.json` に残った廃止キーだけで、`profile.md` に残った `- 外部モデル（pair）:` は知らせません。

## [9.0.0] - 2026-12-28

### 破壊的変更（ボード・窓口・記録に要らない部品を外す）
- **`principles` スキルと `pair` スキルを同梱から外しました**（[#324](https://github.com/ryusukeokimatsu/your-turn/pull/324)・`skills/`・`docs/skills.md`）:
  - 同梱スキルは `board`・`work`・`review`・`retro`・`setup`・`help` の 6 本になります。置き場の決まり `records.md` は `skills/board/references/records.md` へ移しました（`SessionStart` が注入する参照先も変わります）。
  - `config.json` の `requiredSkills`・`decidePairReview`・`packs.pair` と、`profile.md` の `- 外部モデル（pair）:` は読まれなくなります。残っていてもエラーにはなりません（`config.json` に残ったキーは、`yt.py setup check` が `[WARN]` 1 行で知らせます）。
  - ボード項目の `pair` 欄は、検査も表示もしなくなります（`decide` のおすすめ項目に `pair` 欄を求める設定は無くなります）。項目に残っている値は消しません。
  - `pair` スキルを使い続けるときは、前の版の `skills/pair` を個人スキルの置き場（`~/.claude/skills/` など）へ写して使ってください。Codex・Antigravity へ `principles`・`pair` をリンクしている場合は、リンクを外してください。
- **`path-guard` フックを外しました**（[#324](https://github.com/ryusukeokimatsu/your-turn/pull/324)・`hooks/hooks.json`・`docs/threat-model.md`）:
  - 同梱フックは `session-start`・`board-guard`・`stop-check` の 3 本になります。`~/.your-turn/state/` の直接編集の遮断と、`~/.your-turn/config/` の編集の確認は行われなくなります。止めたいときは Claude Code の `permissions` で制限してください。
  - `yt.py hook path-guard` は終了コード 2 で終わります。個人のフックや検査から呼んでいる場合は、呼び出しを外してください。
- **`yt.py retro audit` を消し、人の発言の書き出しだけを `yt.py retro messages` として残しました**（[#324](https://github.com/ryusukeokimatsu/your-turn/pull/324)・`scripts/yt/retro_messages.py`・`skills/retro/SKILL.md`・`docs/output-usage.md`）:
  - 未使用の MCP・スキル・`permissions.allow` とフック発火数の棚卸しは無くなります。フックの発火件数は、今までどおり `retro watch` の `stop-log:<hook>` で数えられます。
  - `retro audit --since <日付> --out-messages <ファイル>` は、`retro messages --since <日付> --tz <TZ> --out <ファイル>` に置き換えてください。
- **`yt.py setup check` が確かめるものを、必須ツール・設定ファイル・ボード URL の形式だけにしました**（[#324](https://github.com/ryusukeokimatsu/your-turn/pull/324)・`scripts/yt/setup_check.py`・`docs/configuration.md`）:
  - 使う連携（MCP サーバーの接続、置き場のフォルダ）とフックの配線は確かめません。引数 `--active-mcp`・`--connectors` は使えません（指定すると終了コード 2）。
- **`/your-turn:setup` が聞くことを 3 問にしました**（[#324](https://github.com/ryusukeokimatsu/your-turn/pull/324)・`skills/setup/SKILL.md`）。使う連携、止まる条件と委任の強さ、Auto Mode 連携の 3 つです。置き場のフォルダ・連絡ツールの読む範囲・会話の口調・運用しきい値は既定値で書き出し、変えたいと言ったときだけ聞きます。

### 追加・改善
- **WAITING・DONE の行に、何と答えて進んだかを出すようにしました**（[#325](https://github.com/ryusukeokimatsu/your-turn/pull/325)・`skills/board/assets/board.html`）:
  - 行の見出しに、窓口が進めた最新の返事を「You replied（いつ）: 選んだ答え — 補足の先頭 80 字」の 1 行で出します。今までは、進めた返事は返事の欄から消え、行を開いても分かりませんでした。
  - まだ進めていない返事や配送中の返事がある行と、TODO の行には出しません。ボードのページを同じ `boardUrl` に公開し直すと反映されます（`/your-turn:setup` の再実行でも更新できます）。
- **止まる 4 条件を「下限」から「既定」に変え、聞かずに進めてよい操作を `profile.md` に書けるようにしました**（[#325](https://github.com/ryusukeokimatsu/your-turn/pull/325)・`skills/board/references/stop-rules.md`・`skills/board/worker.md`・`scripts/yt/board_brief.py`・`docs/configuration.md`）:
  - `profile.md` の `## 優先する規則` に `- 聞かずに進めてよい操作:`（続きは字下げした箇条書き）を書くと、そこに書かれた操作は 4 条件に当たっても聞かずに進め、行ったことを報告します。書かなければ今までと同じです。
  - 有効なのは、操作と範囲（対象のリポジトリ・置き場・条件）の両方が読み取れる行だけです。当てはまるか迷う操作は 4 条件に戻して聞きます。
  - `yt.py board brief dispatch` が、その行を作業のセッションへの依頼文にそのまま埋めます。作業のセッションの決まりの「マージできる状態で止まる」「ボードで承認したときだけ行う」からも、その行の操作だけを外します。
  - この行は AI が自分から聞くのをやめるだけで、Claude Code 本体の設定で止まる操作はボードに来ます。
  - `委任の強さ`（`標準`・`慎重`・`最小委任`）で既定より厳しくする設定は変わりません。

### 開発者向け
- `scripts/plugin.test.sh` の検査を、同梱スキル 6 本・`PreToolUse` フック 1 本に合わせました。`setup check` と文書の前提条件の突き合わせは、必須ツール（`python3`・`gh`・`git`）だけを対象にします（[#324](https://github.com/ryusukeokimatsu/your-turn/pull/324)）。

## [8.0.0] - 2026-12-28

### 破壊的変更（振り返りの集計を消し、読む記録の一覧と台帳だけを残す）
- **`yt.py retro insights` から、採用率・4 象限・トレンド・委譲マップ（要仕組み化候補を含む）・見送りノイズ源の集計を消しました**（[#321](https://github.com/ryusukeokimatsu/your-turn/pull/321)・`scripts/yt/decisions.py`・`docs/output-usage.md`・`skills/retro/SKILL.md`）:
  - 出すものは、修正して採用・別案・補足メモ付きの返事の一覧、ボード外の記録（合意・自律実行の失敗）の一覧、ガードレール・文書ルールの台帳の 3 つです。
  - `--json` のキーは `total`・`unresolvedChoice`・`steeringExamples`・`nonBoard`・`window`・`watches`（`--board` 指定時は `synced`・`reconcile` を追加）になります。`adoptionRate`・`overall`・`trend`・`delegationMap`・`noiseSources`・`health` などのキーは無くなります。
  - オプション `--nudge`・`--record`・`--profile`・`--days`・`--strict` を消しました（指定すると終了コード 2）。判断履歴の同期（`--board`・`--reconcile`）とカーソルの更新（`--update-cursor`・`--measured-item`）は変わりません。
  - 領域（`domain`）と結果（`outcome`）ごとの件数が要るときは、`docs/output-usage.md` の `jq` の例で `decisions-YYYY-MM.jsonl` から数えます。
- **`yt.py retro reversals` を消しました**（[#321](https://github.com/ryusukeokimatsu/your-turn/pull/321)）。`profile.md` の `- 撤回判定ウィンドウ:` は読まれなくなります（行が残っていてもエラーにはなりません）。
- **`yt.py retro watch` から、判断履歴への正規表現の監視を消しました**（[#321](https://github.com/ryusukeokimatsu/your-turn/pull/321)）:
  - `--signal watch`・`--match`・`--seed-id`・`--allow-zero-baseline`・`--reply-only` は使えません。`--signal` の既定は `manual` になり、フックの発火件数を数える `stop-log:<hook>` は今までどおり使えます。
  - 前の版で登録した正規表現の監視は消さず、`manual`（振り返りのときに人が要否を確かめる項目）として出します。
- **集める回の振り返りの催促を消しました**（[#321](https://github.com/ryusukeokimatsu/your-turn/pull/321)・`skills/board/playbooks/collect.md`）。`profile.md` の `- 振り返りの促し:` は読まれなくなります。計測日が来た待ち項目を TODO に出す動きは変わりません。
- 個人の振り返り手順書・`profile.md`・外部スクリプトが `retro reversals`、`retro insights --nudge`、消した JSON のキーを使っている場合は、`retro insights` の一覧を読む手順に置き換えてください。

### 追加・改善
- **窓口が会話でだけ人に問いを出したターンを、`stop-check` が 1 回止めるようにしました**（[#322](https://github.com/ryusukeokimatsu/your-turn/pull/322)・`scripts/yt/stop_check.py`・`docs/threat-model.md`）:
  - 窓口のセッション（`board hub set` で記録した ID が、いまの窓口の ID と同じセッション）で、最後の応答に人への問いの行があり、同じターンにボードへの書き込みが無いときに、問いを TODO に載せるよう返します。
  - 問いの行は、行末が `?` / `？`、または「〜ますか」「〜でしょうか」「〜ですか」で終わる行です。コードブロック・引用・表・見出し・ボードの項番で始まる箇条書き・「」で閉じる行は読みません。
  - 止めるのは 1 回だけです。会話ですぐ答えが返る確認だけなら、そのまま停止を続行できます。Stop フックの入力に `last_assistant_message` が無い Claude Code では働きません。

### 開発者向け
- PR テンプレートと `CONTRIBUTING.md` の計測値の項目を、「採用率と撤回」から「人が直した件数と自律実行の失敗の件数」に変えました（[#321](https://github.com/ryusukeokimatsu/your-turn/pull/321)）。
