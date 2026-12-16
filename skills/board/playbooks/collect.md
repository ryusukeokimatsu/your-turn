# 集めて載せる

[SKILL.md](../SKILL.md) の「窓口の決まり」「設計思想」と [../references/items.md](../references/items.md)（項目の書き方）に従う。

- **「今どうなってる？」のように状況確認だけを頼まれた回**: 下の「収集」と WAITING の読み直し（読み取りのみ）を行い、「報告」の形で今の状況を会話に出すだけで終える。ずれの修正、元のメモのチェック更新、ボードへの `write_db`、DONE の退避、子セッションのアーカイブは一切行わない。
- **「さあやるぞ」「更新して」「ボードを更新して」「整理して」と言われた回**: 収集から「ボードの更新」「報告」まで一通り行う（「整理して」とだけ言われた回は、外部ツールの再収集を省いてボードの DONE 退避と完了済み子セッションのアーカイブだけ行う）。

## 収集（すべて読み取り専用・並列実行）

窓口には生の出力を入れない（SKILL.md の「窓口の決まり」）。使うツールと読む範囲は `~/.config/your-turn/profile.md` に従う。`~/.config/your-turn/config.json` で `packs.github` が `false`（GitHub を使わない環境）のときは、下の 2 と 3 および 1 の GitHub Issues の収集を飛ばし、GitHub 以外の課題の置き場（Linear・Jira・Notion 等）・連絡ツール・予定・メモから集め、既存の GitHub 項目は状態を保持する。窓口の `Messages` 肥大化を防ぐため、GitHub（1〜3 の検索・`yt.py github inspect-pr`）・WAITING の一覧（`yt.py board waiting`）・メモ走査は 1 つのサブエージェント（`model: "sonnet"`）、Issue トラッカー・連絡ツール・カレンダーもサブエージェント（`model: "sonnet"`）、セッション一覧の全件ページング走査（7）は軽量サブエージェント（`model: "haiku"`）へ並列委譲し、対象ごとに 1 行（ID、題名、状態、URL と、下の各項で取るもの）または scratchpad 上の要約ファイルパスだけを窓口に返させる。サブエージェントには、読む範囲と返す形をこの手順と `profile.md` から写して渡す。

1. **Issue**（`profile.md` の「課題の置き場」に従う。`自動`・`auto` または未指定のときは、Linear MCP が使えれば Linear、無ければ GitHub Issues を使う。Jira・Notion 等の指定があればその MCP / CLI で同様に担当分を読む。`なし`・`none` なら飛ばす）:
    - **Linear**（サブエージェント）: `list_issues` で自分が assignee の Issue（started / unstarted 状態）。ボードに載せる Issue は 1 件ずつ `get_issue` に `includeRelations` を付けて読み、`blockedBy` と `relatedTo` の Issue（ID、題名、状態）を取る。In Progress の Issue は、In Progress になってからの日数も取る。直近 24 時間で更新があった Issue はコメント差分も確認。In Progress と Todo の Issue は、更新の時期にかかわらず `list_comments` で最後のコメント（スレッドの返信を含めて、最も新しいもの）を読む。最後のコメントがユーザーに判断や答えを求める内容の Issue を、答えを待っている質問として拾う
    - **GitHub Issues**（ファイルとサブエージェント）: `gh search issues --assignee=@me --state=open -L 100 --json repository,title,number,url,updatedAt,labels` をファイルに書き出し、各 Issue の本文・コメント・依存関係を `gh issue view <Issue の URL> --json body,comments,assignees,labels,state,blockedBy`（サブエージェント）で読む。最後のコメントがユーザーに判断や答えを求める内容の Issue を答えを待っている質問として拾い、`blockedBy`（open のもの）や本文・コメントに未解決のブロッカー記述（`Blocked by #...` 等）があるかを確かめる
2. **レビュー依頼**（ファイル）: `gh search prs --review-requested=@me --state=open -L 100 --json repository,title,number,url,updatedAt,author`。人が書いた PR と、bot（Renovate など）が書いた PR に分ける
3. **自分の open PR**（ファイル）: `gh search prs --author=@me --state=open -L 100 --json repository,title,number,url,isDraft,createdAt,updatedAt,body` → 各 PR の CI/レビュー状態と差分の行数を `gh pr view <番号> -R <リポジトリ> --json statusCheckRollup,reviewDecision,latestReviews,additions,deletions,changedFiles` で確認。draft の PR は、head のコミットの SHA と base のブランチ名（`headRefOid`、`baseRefName`）も取り、課題の置き場が `なし`・`none` でなく紐づく Issue があれば読んで（Linear の ID なら `get_issue`、GitHub Issue なら `#番号` は `gh issue view <番号> -R <PR のリポジトリ>`、`owner/repo#番号` は `gh issue view <番号> -R owner/repo`、URL はそのまま `gh issue view <URL>` に `--json assignees,labels,state` を付けて渡す）、担当と状態を取る。紐づく Issue は、本文の `Closes` にある Issue とし、`Closes` がなければ題名にある Issue、題名にもなければ本文にある Issue とする
4. **連絡ツール**（`profile.md` の「連絡ツール」に従う。Slack・Chatwork・Discord・Teams 等のうち使うものをサブエージェントで読む。`なし`・`none` なら飛ばす）:
    - 読む範囲は、`profile.md` に調整があればそれに従い、既定では直近 7 日の「①自分宛てのメンション、②DM、③自分が発言・開始したスレッド、④担当 Issue・PR にリンクされたスレッド」の 4 つだけを読む
    - 検索は指定された範囲だけに絞る。言葉で全体を検索しない（範囲外のチャンネルやルームが結果に混ざるため）
    - bot の通知（GitHub のリマインダーなど）は外す
    - 自分への問いかけや依頼がある候補は、そのスレッドを読み、そのあとに自分の発言があるかを確かめる。ないものを「まだ返していない」として出す
    - スレッドを読めなかった候補は、「返したかは未確認」と書いて出す
5. **予定**（`profile.md` の「予定ツール」に従う。Google Calendar・Outlook 等が使えればサブエージェントで読む。`なし`・`none` なら飛ばす）: 今日の予定（`profile.md` に先の日数の指定があればそれも含める）
6. **ボード**: 収集の冒頭で、[answer.md](answer.md) の手順 1 の「読み出しの依頼文」でサブエージェントに `read_db` の `out_dir` 書き出しをさせ、フォルダのパスだけを受け取る（`read_db` の一覧は 1 回 1 万字ほどになるため窓口に入れない。ボードを更新する回では、書く直前にも同じ形で書き出し直す。通常の収集では `collection: "archive"` の一覧 `read_db` は行わない）
7. **セッション**（Claude Code のデスクトップアプリで `list_sessions` を使えれば）: サブエージェント（`model: "haiku"`）で `ToolSearch` から `mcp__claude-code-remote__list_sessions` を読み込み、`list_sessions(mine: true, limit: 100)` を `has_more == false` まで全件ページング走査させ、①`archived != true` の全セッション（確認待ち・作業中は最後の報告要約付き）＋ ②手順 6 の書き出しボード項目が参照する `session_*` 全件の稼働・アーカイブ状態 ＋ ③`{totalScanned, exhausted: true}` だけを 1 行ずつ窓口へ返させる（生の `list_sessions` 応答を窓口に入れない）。報告がユーザーに判断や答えを求めていて、ボードに項目が無ければ、TODO に載せる。答えはそのセッションでするように書く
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
- Slack で拾ったものが自分宛てかどうかがはっきりしないときは、そう書いて載せる
- Issue の項目の `detail` には、収集の 1 で取った `blockedBy` と `relatedTo` があれば「つながり: 」で書く。ボードにほかの項目がある Issue は、その項目の ID も書く。窓口や作業のセッションが Linear で関連になっていないつながりに気づいたら、項目の説明に書くだけでなく、ユーザーが担当の Issue の `relatedTo` に足してよい
- 待たせている日数と、止まっている日数は、事実として説明に書く。何日から古いかの線は引かない。日数で列を移すのは、WAITING の項目の 3 営業日（「ボードの更新」）だけである

## ボードの更新

書く直前に、収集の 6 と同じ形で最新の項目を書き出し直す（収集のあいだに届いた返事や Undo を見落とさないため）。`python3 -B <プラグインのルート>/scripts/yt.py board pending --board <書き出したフォルダ> --plan` で進めていない返事と待ち先の照合（`waiting`）を確かめ、更新対象の項目ファイルを読む。集めた対象ごとに、ID が同じ項目を探して、次のとおりに書く。ID が違っても `url` が同じ項目は、同じ対象の項目として扱う。

| いまの項目 | 行うこと |
|---|---|
| ない | 作る |
| ユーザーが DONE にした項目（列が DONE で、`doneBy` が `user`。窓口が「やらない」「済んだ」の返事で DONE にしたもの、前の版のページで DONE にしたものを含む）で、`state` が対象のいまの版と同じ | 変えない。ただし、メモの項目（ID が `note-` で始まる）で、元のメモの「次にすること」にまだチェックが付いていなければ、返事（「やらない」「済んだ」）を理由に添えてチェックを付ける |
| ユーザーが DONE にした項目で、`state` が対象のいまの版と違う | 分類した列に戻し、変わったことを `ask` に書く |
| まだ進めていない返事がある（`repliedAt` があり、`handledAt` がそれより前か、ない。`forwardedAt` がある配送済みも含む） | 変えない。返事が残っていること（配送済みで作業セッション未完了ならその旨）を報告に出す |
| 上のどれでもない | 列か `ask` が変わるときは、今の状態に合わせて聞き方を書き直す。列も `ask` も変わらなければ、変わった内容だけを反映する |

新規・既存の項目は、`python3 -B <プラグインのルート>/scripts/yt.py board writes --board <書き出したフォルダ> --changes - --out <scratchpad>/writes-<時刻>`（標準入力または `--changes <変更のファイル>`）の出力（`file_path` だけの `writes`）と、今回の収集結果を記録した証跡レシート `python3 -B <プラグインのルート>/scripts/yt.py board receipt --board <書き出したフォルダ> --sources - --out <writes と同じフォルダ>`（標準入力または `--sources <レシート JSON>`。各発生源の `name`・`status`［`ok` / `unverified` / `skipped`］・`checkedAt`・`found`・`placed`・失敗時の `reason` を記録）の出力（これも `file_path` だけ）を、1 つの配列につないで `write_db` の batch の `writes` に 1 回で渡す（中身はファイルにあるので、変更とレシートを `writes` に書き写さない）。変更に含める欄は [../references/items.md](../references/items.md) に、返事の扱いは [answer.md](answer.md) の「返事の扱い」に従う。

`source` が `board` の項目のうち、対象が集まらなくなったもの（マージされた、閉じられた、返信した、レビューした）は、元の置き場と紐づく Issue の残作業を確かめ、[../references/items.md](../references/items.md)に従って残作業が無ければ DONE に移し（`ask` に理由を書く）、残作業があれば次の TODO または WAITING に更新する。`source` が `board` でない項目（作業のセッションが書いた項目や、元の置き場を持たず会話から直接載せた `chat-*` の項目）は、対象を集めていなければ変えない。ただし、WAITING の項目は次の決まりで読み直す。

WAITING の項目は、作ったのがだれかにかかわらず、毎回すべて読み直す。一覧は `python3 -B <プラグインのルート>/scripts/yt.py board waiting --board <書き出したフォルダ>` で出す（状況を聞かれたときも、これを使う）。

- `waitFor`（何が起きたら動かすか）と、元の置き場（`url`、`links`、作業のセッション）を読み、起きていれば、TODO か DONE に移す（連絡ツールのリンクを開く前にも現在の `profile.md` の読む範囲を当て、範囲外にした対象は開かずに今の状態を保つ）
- `board pending --plan` の `waiting` の「人の動きがあった待ちの項目」「人の動きがあった ON HOLD の項目」（`yt.py check woken` と同じ判定）を読む。待つ対象（`url` と `waitFor`、どちらも無ければ `links` と `detail`）に書いた PR（および ON HOLD 項目の対象 PR・GitHub Issue）に、項目の `updatedAt`（ON HOLD は保留時刻以降）より後に人（bot でも自分でもない人）のレビューかコメントが付いた項目が挙がる。`waitFor` や `hold` にかかわらず、挙がった項目は `hold: false` にして TODO に移し、だれが何をしたか（approve、コメント）を `ask` に書く。あわせて、ボードを更新する回で `packs.github` が有効かつ `subscribe_pr_activity` が使える窓口では、[../references/watch.md](../references/watch.md) に従って、人の動きを待つ WAITING の PR のうちこの窓口でまだ購読していないものを購読する（ほかのセッションが購読中と出たものはそのまま任せる）
- 同じ `waiting` のほかの区分（`yt.py check done` と同じ判定）を読む。次の待ちの項目が挙がる
    - 待つ対象（`url` と `waitFor`）の PR がマージされたか、マージされずに閉じた（`links` と `detail` に参考に入れた PR は見ない）。マージされた項目は紐づく Issue の残作業を確かめて（[../references/items.md](../references/items.md)）残作業が無ければ DONE に移し、閉じた項目はほかの PR で続けるかを確かめてから DONE か TODO に移す
    - `waitFor` の日付を過ぎた（会議を待つ項目）。その会議の記録を読み、片付いていれば DONE に、残っていれば次の置き場（Issue、次の会議の日付）を `waitFor` に書き直すか、TODO に出して聞く
    - `waitFor` の日付を過ぎた（効きを数える日を待つ項目）。`waitFor` の日付を変更に含めて残したまま TODO に出し、`/retro`（Plugin 導入では `/your-turn:retro`）で数えることを書く（retro は、ユーザーが呼んだときだけ起動する。retro は `waitFor` の日付で数える対象を選ぶ）
    - 人のレビューを待つのに、PR にレビューの依頼先が無い。TODO に出して、だれに頼むかを聞く。bot が自動で始めるレビュー（CodeRabbit など）を待つ項目は挙がらない
    - CI 通過待ちの PR で全チェックが通過した。次の手順（マージ確認の TODO 化など）へ進める
    - `waitFor` に書いた別のボード項目 ID が DONE またはアーカイブ済みになっている。依存が解消していれば TODO か DONE に移す
    - セッション状態の確認が必要な待ち（`session_...` 等）。`list_sessions` / `get_session` で確かめ、稼働中（`working`）なら WAITING のまま保ち、完了・アーカイブ済み・エラー停止なら結果を確認して TODO か DONE に移す
    - 見直しが必要な ON HOLD の項目（対象 PR・GitHub Issue のクローズ、既定 14 日以上の長期保留、紐づくセッション）。対象が閉じて残作業が無ければ DONE に移し、長期保留は `hold: false` で TODO に戻して再開か見送りかを聞き、紐づくセッションは稼働状態を確認する（ON HOLD 継続中のセッションは勝手にアーカイブしない）
- `waitFor` の無い WAITING の項目には、元の置き場から読み取って書く。読み取れなければ、TODO に出して聞く
- 元の置き場の最後の動きから 3 営業日たっていれば、止まっていることを書いて、TODO に出す（催促するか、やめるかを聞く）

DONE の項目が画面に出るのは、DONE にした日のあいだだけである。前日以前の DONE の退避と、完了した子セッションの整理は、「今どうなってる？」のような状況確認だけの回では行わず、**「さあやるぞ」「更新して」「ボードを更新して」「整理して」と言われた回**（子セッションの整理は `answer.md` で完了にした直後も含む）で行う。

- **前日以前の DONE 項目の退避**: 前の日までに DONE にした項目のうち、ID が今回集めた対象に無いものがある回だけ、退避する ID について collection `archive` に同じ ID で `title`、`ask`、`detail`、`choices`、`links`、`reply`、`replyNote`、`repliedAt`、`replies`、`work`、`url`、`doneBy`、`updatedAt` を写してから `items` から消す（退避対象が 0 件の回は `archive` を一切読まない）。写すときは、`replies` が無く `repliedAt` だけある旧形式の項目は 1 件の履歴配列に変換し、すでに `archive` に同じ ID の文書があれば対象 ID だけを読んで `repliedAt` で重複を除き履歴を統合する（`limit: 1000` の全件 `read_db` は行わない。やり直しや再クローズで重複・上書き消失を起こさない）。ID が集めた対象にある項目（ユーザーが「やらない」と返事した、まだ開いている対象）は、同じものを載せ直さないために `items` に残す。収集を省いた「整理して」だけの回と、取得に失敗したソースの対象は、`doneBy` が `user` の項目を保持し、元の置き場で閉じたと個別に確かめられたものだけ退避する。
- **完了した子セッションのアーカイブ**: Claude Code のデスクトップアプリで `archive_session` が使えるときは、この窓口（または前の窓口）が立てたリンク済みの作業セッションのうち、①対象のボード項目が ON HOLD ではなく DONE（または対象 PR・Issue がマージ・クローズ済みで残作業なし）であり、かつ ②`list_sessions`（と最後の報告）でそのセッション自身が作業中でも別の確認待ちでもなく残作業が無いと確かめたものだけを `archive_session` でアーカイブし、アーカイブしたセッション名を報告に書く。`archive_session` はサイドバーの Archived 一覧から戻せるため承認を待たずに行ってよいが、完全削除（`delete_session`）は行わない。同じ仕事をやり直すときは、戻さずに新しく立てる（[dispatch.md](dispatch.md) の「やり直すとき」）。

### TODO の順番

この回で新規に TODO に置く項目（WAITING から戻した項目を含む）および順位（前後関係）が変わる項目には、`rank` と `rankReason` を付ける（保留と、進めていない返事のある項目は除く）。`rank` は小さいほど上に出る。内容も前後関係も変わらない既存の TODO 項目は `changes` に含めなくてよい（全件を `1` からの連番で渡した場合でも、`yt.py board writes` が前後関係の変わらない既存 `rank` を自動維持し、実効差分のない欄・項目を出力から除外して `updatedAt` と `userMovedAt` を保全する）。順番は、次の根拠を上から順に当てて決める。上の根拠で差が付けば、下の根拠は見ない。

1. ほかの人や作業を止めているか。ユーザーが答えないとだれかが待つもの（人のレビュー待ち、マージの順番待ち、`blockedBy` で止められている Issue、作業のセッションの確認待ちなど）を上にする。
2. 期限や日付があるか。Issue の期限、会議の日が近い順にする。
3. 戻しにくいか、セキュリティに関わるか（本番への反映、脆弱性、権限）。当たるものを上にする。
4. 待っている長さ。ここまで同じくらいなら、TODO に長く置いてあるほう（`updatedAt` が古いほう）を上にする。`rank` と `rankReason` だけの書き込みでは、`yt.py board writes` は `updatedAt` を変えない。

`rankReason` には、どの事実で上にしたかを 1 行で書く（例: 「#297 のマージ待ちで、prod への反映が止まっている」「Issue の期限が 12/10」）。4 で並べた項目には、置いてある日数を書く。確かめられなかった事実は、当たらないものとして扱う。

ユーザーがページで手で並べ替えた項目には、すぐ上に置いた項目（`userAfter`）と動かした日時（`userMovedAt`）が入り、ページは `rank` より先に使う。窓口がその項目の中身を書き換える（`updatedAt` が新しくなる）と、ページは手の位置を使わず `rank` の位置に出す。手で並べた項目にも `rank` と `rankReason` を付ける（ページは、その理由を手で並べたことと並べて出す）。

## 載せ漏れの突き合わせ

変更 JSON をまとめたら、`write_db` の前に集めた対象がボードのどこかに載っているかを 1 回で確かめる（「今どうなってる？」の読み取り専用回や、「整理して」単体の回では飛ばす）。

1. 収集の 1 で担当 Issue を集めていれば、1 行に 1 件、行の頭に Issue の ID（`ABC-123` または `owner/repo#42`）を書いて scratchpad のファイルに書き出す。
2. `python3 -B <プラグインのルート>/scripts/yt.py check missing --board <書く直前に書き出したフォルダ> --changes <変更 JSON> --receipt <今回のレシート JSON> --expected-sources <設定された発生源のカンマ区切り> --today <YYYY-MM-DD>`（Issue があれば `--issues <Issue のファイル>`、メモの置き場に `なし`・`none` 以外のフォルダ指定があればフォルダごとに `--notes <フォルダ>`、較正ダイジェストがあれば `--digest <パス>` を付ける）を回す。メモの「次にすること」の付いていない項目、担当 Issue、自分の開いている PR、レビューを頼まれた PR のうちどの項目にも載っていないものに加え、**未確認の発生源（連携切れ・取得失敗・レシート未記録）**および**計測日が来たのに `retro` 未実施の待ち項目**が挙がる。
3. 挙がった対象は、「分類」に従って同じ変更 JSON へ追加してから `yt.py board writes` → `write_db(batch)` を 1 回で適用する（未確認の発生源は「起きたことが 0 件」と誤認させないよう再認証・接続確認の TODO 項目またはボードの `_receipt` 未確認表示と報告に明示し、計測日到来の項目は `/your-turn:retro` 実施の TODO に出す）。ほかの項目と同じものだと分かったものは、その項目の `links` か `detail` に対象を書き足す（次の回から挙がらなくなる）。
4. `python3 -B <プラグインのルート>/scripts/yt.py retro nudge --record` を実行する（未集計の判断が既定 20 件かつ 14 日経過していれば 1 行だけ出力し、`retro-state.json` の `last_nudged_at` を記録してスルー時の連日通知を抑止する。出力が空なら何もしない）。出力があればボードの TODO には載せず、下の「報告」の末尾に 1 行だけそのまま添える（`/your-turn:retro` は手動起動のみ）。

## 報告

ボードに載せないものと、この回で変わったことを、会話に出す。Artifact を使えない環境では、分類の表の内容も、同じ markdown に続けて出す。

```markdown
ボード: <URL>（TODO N 件、ON HOLD N 件、WAITING N 件）

## 今
<今日の予定（時刻順）、In Progress の Issue>

## 変わったこと
<この回でボードに足した項目、列を移した項目、DONE にした項目。自分の PR の CI の失敗・approve・コメント、担当 Issue のステータス変化>
<あなたの確認を待っているもの: N 件、最も古いものは D 日前（マージできる状態の自分の PR と、ユーザーの番の draft の PR を数える。日数は PR を作ってからの日数）>

## AI に任せられる作業
<各項目に、そのままコピペで指示できるプロンプトを添える。使うべきスキルがあれば明記する>
- <作業内容> → 指示例: 「...」

## 取得できなかったもの
<認証エラー等で確認できなかったソース。無ければ「なし」>
```

AI に任せられる作業は、手順が明確で判断を含まない作業（ビルドエラー解決、テスト追加、ドラフト作成、整合性チェック等）とする。ボード更新回の手順 5（`yt.py retro nudge --record`）が 1 行を出力したときだけ、報告末尾にそのまま 1 行添える（空なら何も書かない）。
