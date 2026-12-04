# 集めて載せる

[SKILL.md](../SKILL.md) の「設計思想」「窓口の決まり」「項目の書き方」に従う。

## 収集（すべて読み取り専用・並列実行）

窓口には生の出力を入れない（SKILL.md の「窓口の決まり」）。`gh` の出力は scratchpad のファイルに書き出して `jq` で要る欄だけを読む。Linear、Slack、カレンダーは、サブエージェント（`model: "sonnet"`）に読ませ、対象ごとに 1 行（ID、題名、状態、URL と、下の各項で取るもの）で返させる。サブエージェントには、読む範囲と返す形をこの手順から写して渡す。

1. **Issue**（`~/.claude/CLAUDE.md` の「課題の置き場」または `Issue tracker` に従う。`自動`・`auto` または行が無いときは、Linear MCP が使えれば Linear、無ければ GitHub Issues を使う。`なし`・`none` なら飛ばす）:
    - **Linear**（サブエージェント）: `list_issues` で自分が assignee の Issue（started / unstarted 状態）。In Progress の Issue は 1 件ずつ `get_issue` に `includeRelations` を付けて読み、In Progress になってからの日数と、blockedBy の有無を取る。直近 24 時間で更新があった Issue はコメント差分も確認。In Progress と Todo の Issue は、更新の時期にかかわらず `list_comments` で最後のコメント（スレッドの返信を含めて、最も新しいもの）を読む。最後のコメントがユーザーに判断や答えを求める内容の Issue を、答えを待っている質問として拾う
    - **GitHub Issues**（ファイルとサブエージェント）: `gh search issues --assignee=@me --state=open -L 100 --json repository,title,number,url,updatedAt,labels` をファイルに書き出し、各 Issue の本文・コメント・依存関係を `gh issue view <Issue の URL> --json body,comments,assignees,labels,state,blockedBy`（サブエージェント）で読む。最後のコメントがユーザーに判断や答えを求める内容の Issue を答えを待っている質問として拾い、`blockedBy`（open のもの）や本文・コメントに未解決のブロッカー記述（`Blocked by #...` 等）があるかを確かめる
2. **レビュー依頼**（ファイル）: `gh search prs --review-requested=@me --state=open -L 100 --json repository,title,number,url,updatedAt,author`。人が書いた PR と、bot（Renovate など）が書いた PR に分ける
3. **自分の open PR**（ファイル）: `gh search prs --author=@me --state=open -L 100 --json repository,title,number,url,isDraft,createdAt,updatedAt,body` → 各 PR の CI/レビュー状態と差分の行数を `gh pr view <番号> -R <リポジトリ> --json statusCheckRollup,reviewDecision,latestReviews,additions,deletions,changedFiles` で確認。draft の PR は、head のコミットの SHA と base のブランチ名（`headRefOid`、`baseRefName`）も取り、課題の置き場が `なし`・`none` でなく紐づく Issue があれば読んで（Linear の ID なら `get_issue`、GitHub Issue なら `#番号` は `gh issue view <番号> -R <PR のリポジトリ>`、`owner/repo#番号` は `gh issue view <番号> -R owner/repo`、URL はそのまま `gh issue view <URL>` に `--json assignees,labels,state` を付けて渡す）、担当と状態を取る。紐づく Issue は、本文の `Closes` にある Issue とし、`Closes` がなければ題名にある Issue、題名にもなければ本文にある Issue とする
4. **Slack**（使えれば。サブエージェント）: 直近 7 日の、自分宛てのメンション、DM、自分が書いた・始めたスレッドだけを読む
    - 検索は、自分宛てのメンション、DM、自分の発言に絞ったものだけを使う。言葉で全体を検索しない（範囲の外のチャンネルが結果に混ざるため）
    - bot の通知（GitHub のリマインダーなど）は外す
    - 自分への問いかけや依頼がある候補は、そのスレッドを読み、そのあとに自分の発言があるかを確かめる。ないものを「まだ返していない」として出す
    - スレッドを読めなかった候補は、「返したかは未確認」と書いて出す
5. **カレンダー**（使えれば。サブエージェント）: 今日の予定
6. **ボード**: いまの項目をすべて読む。`read_db` に `out_dir`（scratchpad の下）を付けて、項目をファイルに書き出す
7. **セッション**（Claude Code のデスクトップアプリで `list_sessions` を使えれば）: アーカイブされていない自分のセッションのうち、確認待ちか作業中のものの最後の報告を読む。報告がユーザーに判断や答えを求めていて、ボードに項目が無ければ、TODO に載せる。答えはそのセッションでするように書く
8. **メモ**: `~/.claude/CLAUDE.md` に「メモの置き場: <フォルダ>」の行があれば、そのフォルダの直下の文書の「次にすること」のうち、付いていないもの。`archive/` の中は読まない。行が無ければ読まない
9. （会話中に特定の案件への言及があれば、その Issue/リポジトリを優先的に深掘り）

## 分類

| 列 | 載せるもの |
|---|---|
| TODO（`you`） | 設計判断、確定/未確定の判定、承認。答えを待っている質問（Issue の最後のコメント）。マージできる状態の自分の PR（draft でなく、CI が通り、承認がある）。ユーザーの番の draft の PR。人が書いたレビュー依頼の PR。まだ返していない頼まれごと。準備のできた Issue（[dispatch.md](dispatch.md) の条件）で、ボードに項目が無いもの（作業のセッションで始めるかを聞く） |
| WAITING（`waiting`） | blockedBy のある Issue。相手の番と、AI が進める番の draft の PR。ほかの人や、作業のセッションの作業を待っているもの |
| DONE（`done`） | ユーザーが「やらない」「済んだ」と返事した項目。元の置き場で終わったことを確かめた項目 |

次のものは、次のとおりに扱う。

- bot が書いたレビュー依頼の PR は、中身を読み、approve してよいかの判断の形にして、TODO に載せる
- base のブランチに遅れているだけの自分の PR では、base の取り込みを「AI に任せられる作業」に出さない。取り込みは、ユーザーがマージすると決めてから行う（回数と止める条件は flow-pr-fix の手順 5）
- ずれ（着手のまま更新が止まっている Issue、WAITING に置く項目の Issue が未着手のままのもの、更新が止まっている PR、課題の置き場が `なし`・`none` でないのに本文に `Closes` のない PR）は、承認の要らない操作で直せるものは直して報告に書く。直すのにユーザーの判断が要るものだけ、TODO に載せる

- draft の PR は、誰の番かで分け、分けた根拠（紐づく Issue、その担当と状態）を項目の説明に添える
    - 紐づく Issue の担当がユーザーでなく（担当がいないものを含む）、Issue が完了も取り消しもされていないものは、相手の番とする
    - 紐づく Issue の担当がユーザーで、Issue が完了も取り消しもされていないものは、AI が進める番とする。bot のレビューと CI への対応が済んでいれば、draft の解除（flow-pr-fix の手順 7）を、報告の「AI に任せられる作業」に出す
    - 紐づく Issue が完了または取り消しのもの、紐づく Issue がないものは、ユーザーの番とする（閉じるか、続けるかを決める）
    - 紐づく Issue が複数あって担当が分かれるものと、Issue を読めなかったものは、そう書いてユーザーの番とする
- メモの「次にすること」で付いていないものは、TODO に載せる（ID は `note-<文書の名前>-<項目の短い名前>`）。同じものが Issue やボードの項目にあれば載せない
- Slack で拾ったものが自分宛てかどうかがはっきりしないときは、そう書いて載せる
- 待たせている日数と、止まっている日数は、事実として説明に書く。何日から古いかの線は引かない。日数で列を移すのは、WAITING の項目の 3 営業日（「ボードの更新」）だけである

## ボードの更新

書く直前に、`read_db` の `out_dir` でボードの項目を書き出す。`python3 scripts/board.py pending --board <書き出したフォルダ>` で進めていない返事を確かめ、書く項目のファイルを読み直す。集めた対象ごとに、ID が同じ項目を探して、次のとおりに書く。ID が違っても `url` が同じ項目は、同じ対象の項目として扱う。

| いまの項目 | 行うこと |
|---|---|
| ない | 作る |
| ユーザーが DONE にした項目（列が DONE で、`doneBy` が `user`。ページの「Won't do」「Already done」で DONE にしたものを含む）で、`state` が対象のいまの版と同じ | 変えない。ただし、メモの項目（ID が `note-` で始まる）で、元のメモの「次にすること」にまだチェックが付いていなければ、返事（「やらない」「済んだ」）を理由に添えてチェックを付ける |
| ユーザーが DONE にした項目で、`state` が対象のいまの版と違う | 分類した列に戻し、変わったことを `ask` に書く |
| まだ進めていない返事がある（`repliedAt` があり、`handledAt` がそれより前か、ない） | 変えない。返事が残っていることを報告に出す |
| 上のどれでもない | 列か `ask` が変わるときは、今の状態に合わせて聞き方を書き直す。列も `ask` も変わらなければ、変わった内容だけを反映する |

新規・既存の項目は、`python3 scripts/board.py writes --board <書き出したフォルダ> --changes <変更のファイル>` の出力を `write_db` の batch の `writes` に渡す。変更に含める欄と `handledAt` の決め方は、[SKILL.md](../SKILL.md) の「項目の書き方」に従う。

`source` が `board` の項目のうち、対象が集まらなくなったもの（マージされた、閉じられた、返信した、レビューした）は、元の置き場で理由を確かめて、DONE に移し、`ask` に理由を書く。`source` が `board` でない項目は、作業のセッションが書いた項目なので、対象を集めていなければ変えない。ただし、WAITING の項目は次の決まりで読み直す。

WAITING の項目は、作ったのがだれかにかかわらず、毎回すべて読み直す。一覧は `python3 scripts/board.py waiting --board <書き出したフォルダ>` で出す（状況を聞かれたときも、これを使う）。

- `waitFor`（何が起きたら動かすか）と、元の置き場（`url`、`links`、作業のセッション）を読み、起きていれば、TODO か DONE に移す
- `waitFor` の日付を過ぎた項目は、待っていたもので分ける
    - 会議を待つ項目は、その会議の記録を読み、片付いていれば DONE に、残っていれば次の置き場（Issue、次の会議の日付）を `waitFor` に書き直すか、TODO に出して聞く
    - 効きを数える日を待つ項目は、`waitFor` の日付を変更に含めて残したまま TODO に出し、`/flow-retro` で数えることを書く（flow-retro は、ユーザーが呼んだときだけ起動する。flow-retro は `waitFor` の日付で数える対象を選ぶ）。仕組みを足した変更で、効きを数字で示した振り返りの文書がまだ無ければ、おすすめを「外す」にし、`choices` を「外す」と「残す（理由を補足に書く）」にする（`~/.claude/CLAUDE.md` の「止まる所」）
- 人のレビューを待つ項目で、PR にレビューの依頼先が無いものは、TODO に出して、だれに頼むかを聞く。bot が自動で始めるレビュー（CodeRabbit など）を待つ項目は、依頼先を見ない
- PR がマージされたか閉じたかで済んだと見るのは、待つ対象（`url` と `waitFor`）の PR だけにする。`links` と `detail` には、参考に入れたマージ済みの PR もあるため
- `waitFor` の無い WAITING の項目には、元の置き場から読み取って書く。読み取れなければ、TODO に出して聞く
- 元の置き場の最後の動きから 3 営業日たっていれば、止まっていることを書いて、TODO に出す（催促するか、やめるかを聞く）

ON HOLD の項目（TODO で `hold` が true）は、`remindAt` の日になったら `hold` を外す。

DONE の項目が画面に出るのは、DONE にした日のあいだだけである。前の日までに DONE にした項目のうち、ID が今回集めた対象に無いものは、作ったのがだれかにかかわらず消す。消す項目に返事（`replies` か `repliedAt`）があれば、消す前に、collection `archive` に同じ ID で、`title`、`ask`、`detail`、`choices`、`reply`、`replyNote`、`repliedAt`、`replies`、`work`、`url` を写す（flow-retro が、おすすめがそのまま採られた割合と逆向きの数字を数える材料にする。返事のときに出ていたおすすめと選べる答えは、`replies` の各返事に残っている）。ID が集めた対象にある項目（ユーザーが「やらない」と返事した、まだ開いている対象）は、同じものを載せ直さないために残す。

## 報告

ボードに載せないものと、この回で変わったことを、会話に出す。Artifact を使えない環境では、分類の表の内容も、同じ markdown に続けて出す。

```markdown
ボード: <URL>（TODO N 件、WAITING N 件）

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

AI に任せられる作業は、手順が明確で判断を含まない作業（ビルドエラー解決、テスト追加、ドラフト作成、整合性チェック等）とする。
