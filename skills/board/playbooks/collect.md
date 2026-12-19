# 集めて載せる

[SKILL.md](../SKILL.md) の「窓口の決まり」「設計思想」と [../references/items.md](../references/items.md)（項目の書き方）に従う。

- **「今どうなってる？」のように状況確認だけを頼まれた回**: 下の「収集」と WAITING の読み直し（読み取りのみ）を行い、「報告」の形で今の状況を会話に出すだけで終える。ずれの修正、元のメモのチェック更新、ボードへの `write_db`、DONE の退避、子セッションのアーカイブは一切行わない。
- **「さあやるぞ」「更新して」「ボードを更新して」「整理して」と言われた回**: 収集から「ボードの更新」「報告」まで一通り行う（「整理して」とだけ言われた回は、外部ツールの再収集を省き、収集の 6（ボード書き出し＋`board pending --plan`）と 7（セッション一覧）だけを行って [collect/cleanup.md](collect/cleanup.md) の DONE 退避と完了済み子セッションのアーカイブを行う）。

## 読むファイル

この手順書は毎回読む。次のファイルは、表の条件に当たるときだけ、表の読む人が読む（窓口は、サブエージェントが読むファイルを読まない）。

| ファイル | 読む人 | 読む条件 |
|---|---|---|
| [collect/github.md](collect/github.md) | リポジトリ・PR を集めるサブエージェント | `packs.github` が `false` でない回（「収集」の表の `packs.github` 担当） |
| [collect/trackers.md](collect/trackers.md) | 課題の置き場を集めるサブエージェント | 収集の 1 で、外部の課題トラッカーを使う回 |
| [collect/chat.md](collect/chat.md) | 連絡ツールを集めるサブエージェント | 収集の 4 で、連絡ツールが `なし`・`none` でない回 |
| [collect/waiting.md](collect/waiting.md) | 窓口 | `board pending --plan` の `waiting` が空でないとき |
| [collect/rank.md](collect/rank.md) | 窓口 | この回で TODO に項目を新しく置くとき（WAITING から戻すときを含む）と、TODO の項目の前後関係が変わりうるとき（TODO の項目を書き換える［`updatedAt` が変わる］、止めている相手・期限・戻しにくさの事実が変わる） |
| [collect/cleanup.md](collect/cleanup.md) | 窓口 | 状況確認だけの回を除く、ボードを更新する回と「整理して」の回で、書き出したボードに前の日までに DONE にした項目があるとき、または DONE の項目（か対象 PR・Issue がマージ・クローズ済みの項目）に作業のセッションが紐づくとき |

## 収集（すべて読み取り専用・並列実行）

窓口には生の出力を入れない（SKILL.md の「窓口の決まり」）。使うツールと読む範囲は `~/.your-turn/config/profile.md` に従う。`~/.your-turn/config/config.json` で `packs.github` が `false`（GitHub を使わない環境）のときは、下の 2 と 3 および 1 の GitHub Issues の収集を飛ばし、既存の GitHub 項目は状態を保持する。

だれが何を集めるかは、次の表で決める。先に窓口が 6 の書き出しと `yt.py board waiting` の一覧を得てから、サブエージェントを並列に立てる。サブエージェントには、上の「読むファイル」で読むファイルのパス（`<プラグインのルート>/skills/board/playbooks/collect/<ファイル>`）と、この手順と `profile.md` から写した読む範囲（連絡ツールには手順 6 の `_receipt.updatedAt` も）を渡してファイルを読んで従うよう書き、対象ごとに 1 行（ID、題名、状態、URL と、下の各項で取るもの）か scratchpad 上の要約ファイルのパスだけを返させる。サブエージェントがファイルを読めないときだけ、窓口がそのファイルを読んで中身を写して渡す。

| 担当 | 集めるもの |
|---|---|
| 窓口 | 6（書き出しはサブエージェントに依頼する）、`yt.py board pending --plan`、`yt.py board waiting` の一覧 |
| リポジトリ・PR（`packs.github`）のサブエージェント（軽量モデル可） | 1 のリポジトリ付属の Issues と 2・3、WAITING の項目のうち PR・リポジトリ付属の Issue を待つものの読み直し（窓口が `board waiting` の一覧を渡す）、作業のセッションが作った PR の `yt.py github inspect-pr` |
| 課題の置き場・連絡ツール・予定のサブエージェント（軽量モデル可） | 1 の外部の課題トラッカー、4、5 |
| メモのサブエージェント（軽量モデル可。リポジトリ・PR のサブエージェントに兼ねさせてよい） | 8 |
| セッションのサブエージェント（軽量モデル可） | 7 |

1. **Issue**（`profile.md` の「課題の置き場」に従う。`自動`・`auto` または未指定のときは、[collect/trackers.md](collect/trackers.md) の外部課題トラッカー MCP が使えればそれを、無ければ `packs.github` のリポジトリ付属 Issues を使う。`なし`・`none` なら飛ばす）:
    - **外部の課題トラッカー**（サブエージェント）: [collect/trackers.md](collect/trackers.md) に従う
    - **リポジトリ付属の Issues**（ファイルとサブエージェント）: [collect/github.md](collect/github.md) の 1 に従う
2. **レビュー依頼**（ファイル）: [collect/github.md](collect/github.md) の 2 に従う（人が書いた PR と、bot が書いた PR に分ける）
3. **自分の open PR**（ファイル）: [collect/github.md](collect/github.md) の 3 に従う
4. **連絡ツール**（`profile.md` の「連絡ツール」に従い、有効なツールをサブエージェントで読む。`なし`・`none` なら飛ばす）: [collect/chat.md](collect/chat.md) に従う。WAITING の項目の連絡ツールリンクを開くときも chat.md の対象範囲（日数制限を除く）を当てる
5. **予定**（`profile.md` の「予定ツール」に従い、有効なカレンダー連携をサブエージェントで読む。`なし`・`none` なら飛ばす）: 今日の予定（`profile.md` に先の日数の指定があればそれも含める）
6. **ボード**: 収集の冒頭で、サブエージェント（軽量モデル可）に「`Artifact` の `read_db` を 1 回だけ呼ぶ（`url: <boardUrl>`、`db_op: "list"`、`collection: "items"`、`query: {"limit": 1000}`、`out_dir: <scratchpad>/board-<時刻>`）。書き出したフォルダのパスだけを 1 行で返し、ほかのことはしない」と頼んで書き出させ、フォルダのパスだけを受け取る（`read_db` の一覧は 1 回 1 万字ほどになるため窓口に入れない。サブエージェントが Artifact を使えないときだけ窓口で呼ぶ。通常の収集では `collection: "archive"` の一覧 `read_db` は行わない）
7. **セッション**（Claude Code のデスクトップアプリで `list_sessions` を使えれば）: サブエージェントで `ToolSearch` から `mcp__claude-code-remote__list_sessions` を読み込み、`list_sessions(mine: true, limit: 100)` を `has_more == false` まで全件ページング走査させ、①`archived != true` の全セッション（確認待ち・作業中は最後の報告要約付き）＋ ②手順 6 の書き出しボード項目が参照する `session_*` 全件の稼働・アーカイブ状態 ＋ ③`{totalScanned, exhausted: true}` だけを 1 行ずつ窓口へ返させる（生の `list_sessions` 応答を窓口に入れない）。報告がユーザーに判断や答えを求めていて、ボードに項目が無ければ、TODO に載せる。答えはそのセッションでするように書く
8. **メモ**: `profile.md` の「メモの置き場」にフォルダの指定（複数可）があれば、各フォルダ配下（サブフォルダを含む。`archive/` の中は除く）の `.md` 文書の「次にすること」（または `Next actions`）のうち、チェックの付いていないもの。指定が無いか `なし`・`none` なら読まない
9. （会話中に特定の案件への言及があれば、その Issue/リポジトリを優先的に深掘り）

## 分類

| 列 | 載せるもの |
|---|---|
| TODO（`you`） | 設計判断、確定/未確定の判定、承認。答えを待っている質問（Issue の最後のコメント）。マージできる状態の自分の PR（draft でなく、CI が通り、承認がある）。ユーザーの番の draft の PR。人が書いたレビュー依頼の PR。まだ返していない頼まれごと。準備のできた Issue（[dispatch.md](dispatch.md) の条件）で、ボードに項目が無いもの（作業のセッションで始めるかを聞く） |
| WAITING（`waiting`） | blockedBy のある Issue。相手の番と、AI が進める番の draft の PR。ほかの人や、作業のセッションの作業を待っているもの |
| DONE（`done`） | ユーザーが「やらない」「済んだ」と返事した項目。元の置き場で終わったことを確かめた項目 |

次のものは、次のとおりに扱う。

- bot が書いたレビュー依頼の PR は、中身を読み、approve してよいかの判断の形にして、TODO に載せる
- base のブランチに遅れているだけの自分の PR では、base の取り込みを「AI に任せられる作業」に出さない。取り込みは、ユーザーがマージすると決めてから行う（回数と止める条件は work の `playbooks/pr-fix.md` の手順 5）
- ずれ（着手のまま更新が止まっている Issue、WAITING に置く項目の Issue が未着手のままのもの、更新が止まっている PR、その PR のマージですべて完了する Issue なのに本文に `Closes` がない draft の PR）は、承認の要らない操作で直せるものは直して報告に書く。マージ後にチェックボックスや残作業が残る Issue には `Closes` を付けない。直すのにユーザーの判断が要るもの（非 draft PR の更新や、残作業を別 Issue に切り出すか等）は、TODO に載せる

- draft の PR は、誰の番かで分け、分けた根拠（紐づく Issue、その担当と状態）を項目の説明に添える
    - 紐づく Issue の担当がユーザーでなく（担当がいないものを含む）、Issue が完了も取り消しもされていないものは、相手の番とする
    - 紐づく Issue の担当がユーザーで、Issue が完了も取り消しもされていないものは、AI が進める番とする。bot のレビューと CI への対応が済んでいれば、draft の解除（work の `playbooks/pr-fix.md` の手順 7）を、報告の「AI に任せられる作業」に出す
    - 紐づく Issue が完了または取り消しのもの、紐づく Issue がないものは、ユーザーの番とする（閉じるか、続けるかを決める）
    - 紐づく Issue が複数あって担当が分かれるものと、Issue を読めなかったものは、そう書いてユーザーの番とする
- メモの「次にすること」で付いていないものは、TODO に載せる（ID は `note-<文書の名前>-<項目の短い名前>`）。同じものが Issue やボードの項目にあれば載せない
- 連絡ツールで拾ったものが自分宛てかどうかがはっきりしないときは、そう書いて載せる
- Issue の項目の `detail` には、収集の 1 で取った `blockedBy` と `relatedTo` があれば「つながり: 」で書く。ボードにほかの項目がある Issue は、その項目の ID も書く。窓口や作業のセッションが課題トラッカー上で未登録の関連に気づいたら、項目の説明に書くだけでなく、ユーザーが担当の Issue の `relatedTo` に足してよい
- 待たせている日数と、止まっている日数は、事実として説明に書く。何日から古いかの線は引かない。日数で列を移すのは、WAITING の項目の 3 営業日（「ボードの更新」）と、ON HOLD の項目の 14 日（[collect/waiting.md](collect/waiting.md)）だけである

## ボードの更新

書く直前に、収集の 6 と同じ形で最新の項目を書き出し直す（収集のあいだに届いた返事や Undo を見落とさないため）。`python3 -B <プラグインのルート>/scripts/yt.py board pending --board <書き出したフォルダ> --plan` で進めていない返事と待ち先の照合（`waiting`）を確かめ、更新対象の項目ファイルを読む。集めた対象ごとに、ID が同じ項目を探して、次のとおりに書く。ID が違っても個別対象 `url` または稼働中の `session` が同じ項目は同じ対象の項目として扱い、すでに `TODO` で回答待ちの既存項目とは別の判断が増えたときは前の問いを上書きで消さず既存 ID に Q1/Q2 として統合する。

| いまの項目 | 行うこと |
|---|---|
| ない | 作る |
| ユーザーが DONE にした項目（列が DONE で、`doneBy` が `user`）で、最新の返事が「やらない」のもの、または PR 以外で `state` が対象のいまの版と同じもの | 変えない。ただし、メモの項目（ID が `note-` で始まる）で、元のメモの「次にすること」にまだチェックが付いていなければ、返事（「やらない」「済んだ」）を理由に添えてチェックを付ける |
| まだ進めていない返事がある（`repliedAt` があり、`handledAt` がそれより前か、ない。`forwardedAt` がある配送済みも含む） | 変えない。返事が残っていること（配送済みで作業セッション未完了ならその旨）を報告に出す |
| 上のどれでもない | 列か `ask` が変わるときは、今の状態に合わせて聞き方を書き直す。列も `ask` も変わらなければ、変わった内容だけを反映する |

新規・既存の項目は、変更 JSON とレシート JSON を scratchpad のファイルに書き出したまま（中身を標準出力に出して窓口の文脈に流さず）、まず `python3 -B <プラグインのルート>/scripts/yt.py board html-status --board <書き出したフォルダ>` を実行する。出力が空でなければ（プラグイン更新等で同梱 `board.html` が変わったとき）、未閲覧による publish 拒否を避けるため先に `Artifact` で既存の `boardUrl` を `out_dir: <scratchpad>/live-html` 付きで view して現在版を確認済みにしたうえで（`board.html` 全文は会話に読み込まない）、同梱 `<プラグインのルート>/skills/board/assets/board.html` の `file_path` 指定で既存の `boardUrl` を capabilities `{"db": {}, "user": {}, "room": {}}` のまま in-place `update` し、下の `board receipt` に `--html-synced` を付ける（URL と保存済み項目を保ったまま公開 HTML とヘッダーの版表示を最新化する）。そのうえで、`python3 -B <プラグインのルート>/scripts/yt.py board writes --board <書き出したフォルダ> --changes <変更 JSON ファイル> --out <scratchpad>/writes-<時刻>` の出力（`file_path` だけの `writes`）と、今回の収集結果を記録した証跡レシート `python3 -B <プラグインのルート>/scripts/yt.py board receipt --board <書き出したフォルダ> --sources <レシート JSON ファイル> [--html-synced] --out <writes と同じフォルダ>`（各発生源の `name`・`status`［`ok` / `unverified` / `skipped`］・`checkedAt`・`found`・`placed`・失敗時の `reason` を記録）の出力（これも `file_path` だけ）、および退避対象がある回は [collect/cleanup.md](collect/cleanup.md) の手順 1〜3 で出した `yt.py board archive` の出力を、1 つの配列につないで `write_db` の batch の `writes` に 1 回で渡す（中身はファイルにあるので、変更・レシート・退避を `writes` に書き写さない）。変更に含める欄は [../references/items.md](../references/items.md) に従い、進めていない返事がある項目は上の表のとおり変えずに報告に出す。

`source` が `board` の項目のうち、対象が集まらなくなったもの（マージされた、閉じられた、返信した、レビューした）は、元の置き場と紐づく Issue の残作業を確かめ、[../references/items.md](../references/items.md)に従って残作業が無ければ DONE に移し（`ask` に理由を書く）、残作業があれば次の TODO または WAITING に更新する（連絡ツールの既存項目が新規検索の期間を過ぎて検索結果から外れただけでは変えずそのまま残し、元のスレッドで返信・完了を確かめたときだけ DONE に移す）。`source` が `board` でない項目（作業のセッションが書いた項目や、元の置き場を持たず会話から直接載せた `chat-*` の項目）は、対象を集めていなければ変えない。ただし、WAITING の項目は次の決まりで読み直す。

WAITING の項目は、作ったのがだれかにかかわらず、毎回すべて読み直す。一覧は `python3 -B <プラグインのルート>/scripts/yt.py board waiting --board <書き出したフォルダ>` で出す（状況を聞かれたときも、これを使う。読み直しの担当は「収集」の表）。

- `waitFor`（何が起きたら動かすか）と、元の置き場（`url`、`links`、作業のセッション）を読み、起きていれば、TODO か DONE に移す（連絡ツールのリンクは、対象チャンネル範囲の外なら開かずに今の状態を保つ）
- `board pending --plan` の `waiting`（ボードを更新する回は書く直前に実行したもの。状況確認だけの回でも 1 回実行して読む）が空でなければ、[collect/waiting.md](collect/waiting.md) に従って、挙がった項目を動かす
- ボードを更新する回で `packs.github` が有効かつ `subscribe_pr_activity` が使える窓口では、[../references/watch.md](../references/watch.md) に従って、人の動きを待つ WAITING の PR のうちこの窓口でまだ購読していないものを購読する（ほかのセッションが購読中と出たものはそのまま任せる）
- `waitFor` の無い WAITING の項目には、元の置き場から読み取って書く。読み取れなければ、TODO に出して聞く
- 元の置き場の最後の動きから 3 営業日たっていれば、止まっていることを書いて、TODO に出す（催促するか、やめるかを聞く）

DONE の項目が画面に出るのは、DONE にした日のあいだだけである。前日以前の DONE の退避と、完了した子セッションのアーカイブは、上の「読むファイル」の条件に当たるときに [collect/cleanup.md](collect/cleanup.md) に従って行う。TODO の順番の付け方は [collect/rank.md](collect/rank.md) にある。

## 載せ漏れの突き合わせ

変更 JSON をまとめたら、`write_db` の前に集めた対象がボードのどこかに載っているかを 1 回で確かめる（「今どうなってる？」の読み取り専用回や、「整理して」単体の回では飛ばす）。

1. 収集の 1 で担当 Issue を集めていれば、1 行に 1 件、行の頭に Issue の ID（`ABC-123` または `owner/repo#42`）を書いて scratchpad のファイルに書き出す。
2. `python3 -B <プラグインのルート>/scripts/yt.py check missing --board <書く直前に書き出したフォルダ> --changes <変更 JSON> --receipt <今回のレシート JSON> --expected-sources <設定された発生源のカンマ区切り> --today <YYYY-MM-DD>`（Issue があれば `--issues <Issue のファイル>`、メモの置き場に `なし`・`none` 以外のフォルダ指定があればフォルダごとに `--notes <フォルダ>` を付ける）を回す。メモの「次にすること」の付いていない項目、担当 Issue、自分の開いている PR、レビューを頼まれた PR のうちどの項目にも載っていないものに加え、**未確認の発生源（連携切れ・取得失敗・レシート未記録）**および**計測日が来たのに `retro` 未実施の待ち項目**が挙がる。
3. 挙がった対象は、「分類」に従って同じ変更 JSON へ追加してから `yt.py board writes` → `write_db(batch)` を 1 回で適用する（未確認の発生源は「起きたことが 0 件」と誤認させないよう再認証・接続確認の TODO 項目またはボードの `_receipt` 未確認表示と報告に明示し、計測日到来の項目は `/your-turn:retro` 実施の TODO に出す）。ほかの項目と同じものだと分かったものは、その項目の `links` か `detail` に対象を書き足す（次の回から挙がらなくなる）。
4. `python3 -B <プラグインのルート>/scripts/yt.py retro insights --nudge --record` を実行する（未集計の判断が既定 20 件かつ 14 日経過していれば 1 行だけ出力し、`retro-state.json` の `last_nudged_at` を記録してスルー時の連日通知を抑止する。出力が空なら何もしない）。出力があればボードの TODO には載せず、下の「報告」の末尾に 1 行だけそのまま添える（`/your-turn:retro` は手動起動のみ）。

## 報告

ボードに載せないものと、この回で変わったことを、会話に出す。Artifact を使えない環境では、分類の表の内容も、同じ markdown に続けて出す。

```markdown
ボード: <URL>（TODO N 件、ON HOLD N 件、WAITING N 件）

## 今
<今日の予定（時刻順）、In Progress の Issue>

## 変わったこと
<この回でボードに足した項目、列を移した項目、DONE にした項目（例: `[#12](https://claude.ai/code/artifact/<ボードの ID>#12) PR #34 のマージ` → DONE）。自分の PR の CI の失敗・approve・コメント、担当 Issue のステータス変化>
<あなたの確認を待っているもの: N 件、最も古いものは D 日前（マージできる状態の自分の PR と、ユーザーの番の draft の PR を数える。日数は PR を作ってからの日数）>

## AI に任せられる作業
<各項目に、そのままコピペで指示できるプロンプトを添える。使うべきスキルがあれば明記する>
- <作業内容> → 指示例: 「...」

## 取得できなかったもの
<認証エラー等で確認できなかったソース。無ければ「なし」>
```

ボードの項目を指すときは、`#<no>` に `<boardUrl>#<no>` へのリンクを付けた項番のリンクと `title` で指す（開くとボードのその項目が開く）。項番は書き出しの `no`、この回で振った項目は `board writes` が標準エラーに出す `項番:` の行にある。

AI に任せられる作業は、手順が明確で判断を含まない作業（ビルドエラー解決、テスト追加、ドラフト作成、整合性チェック等）とする。
