# GitHub を集める

集める手順（[../collect.md](../collect.md) の「収集」の表）で、GitHub を任されたサブエージェントが読む。窓口は読まない。すべて読み取り専用で行う。

使うツールと読む範囲は `~/.config/your-turn/profile.md` に従う。生の出力は窓口に返さず、対象ごとに 1 行（ID、題名、状態、URL と、下の各項で取るもの）または scratchpad 上の要約ファイルパスだけを返す。

1. **担当 Issue（GitHub Issues）**（ファイルとサブエージェント。課題の置き場が GitHub Issues のとき［collect.md の収集の 1 で選んだとき］だけ行う）: `gh search issues --assignee=@me --state=open -L 100 --json repository,title,number,url,updatedAt,labels` をファイルに書き出し、各 Issue の本文・コメント・依存関係を `gh issue view <Issue の URL> --json body,comments,assignees,labels,state,blockedBy`（サブエージェント）で読む。最後のコメントがユーザーに判断や答えを求める内容の Issue を答えを待っている質問として拾い、`blockedBy`（open のもの）や本文・コメントに未解決のブロッカー記述（`Blocked by #...` 等）があるかを確かめる
2. **レビュー依頼**（ファイル）: `gh search prs --review-requested=@me --state=open -L 100 --json repository,title,number,url,updatedAt,author`。人が書いた PR と、bot（Renovate など）が書いた PR に分ける
3. **自分の open PR**（ファイル）: `gh search prs --author=@me --state=open -L 100 --json repository,title,number,url,isDraft,createdAt,updatedAt,body` → 各 PR の CI/レビュー状態と差分の行数を `gh pr view <番号> -R <リポジトリ> --json statusCheckRollup,reviewDecision,latestReviews,additions,deletions,changedFiles` で確認。draft の PR は、head のコミットの SHA と base のブランチ名（`headRefOid`、`baseRefName`）も取り、課題の置き場が `なし`・`none` でなく紐づく Issue があれば読んで（Linear の ID なら `get_issue`、GitHub Issue なら `#番号` は `gh issue view <番号> -R <PR のリポジトリ>`、`owner/repo#番号` は `gh issue view <番号> -R owner/repo`、URL はそのまま `gh issue view <URL>` に `--json assignees,labels,state` を付けて渡す）、担当と状態を取る。紐づく Issue は、本文の `Closes` にある Issue とし、`Closes` がなければ題名にある Issue、題名にもなければ本文にある Issue とする
4. **WAITING の読み直し**（窓口が `yt.py board waiting` の一覧を渡したとき）: 各項目の `waitFor` に書いた PR・GitHub Issue を読み、書いた出来事が起きたか、最後の動き（だれが、いつ、何を）を返す
5. **作業のセッションが作った PR**（窓口が渡したとき）: `python3 -B <プラグインのルート>/scripts/yt.py github inspect-pr <PR の URL ...>` を 1 回だけ回し、版・CI・未チェック項目・`diffSha256`・`patchId` を返す（`gh` を PR ごとに呼ばない）
