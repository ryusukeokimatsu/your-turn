# YOUR TURN!!! の導入・更新・戻し方

YOUR TURN!!! の概要と使い方は [README.md](README.md) にある。この文書には、前提、入れると変わること、導入・更新・戻し方の手順をまとめる。

## 前提

- Claude Code のデスクトップアプリ（窓口が作業のセッションを立てるため）。ターミナルでも、セッションを作る道具（`create_session` など）を使えれば、作業のセッションを立てられる
- Claude Code で Artifact のツールを使えること。使えない環境では、ボードの代わりに、同じ分け方で会話に出る
- `gh auth login` 済みの GitHub CLI。`gh skill` を使う。この手順を確かめたのは 2.106.0 である
- Linear の MCP（Claude Code から Linear の担当 Issue を読めること）。Slack とカレンダーの MCP は、つながっていれば読む
- jq、shasum、perl（フックが使う）、python3（flow-board と flow-retro のスクリプトが使う）
- pair（Codex・Gemini と実装とレビューを分担するスキル）を使うなら Codex CLI。Gemini にもレビューさせるなら、Antigravity CLI（`agy`）を入れてサインインしておく

## 入れると何が変わるか

| 場所 | 変わること |
|---|---|
| `~/.claude/skills/` | [README.md](README.md#スキルの一覧) の 9 本が入る |
| `~/.claude/CLAUDE.md` | [CLAUDE.example.md](CLAUDE.example.md) の節が足される。このファイルはすべてのプロジェクトのセッションが読むので、どのリポジトリでも AI の振る舞いが変わる。AI が止まって聞くのは、戻せない・人の目や時間を使う・方針を決める・合わせた範囲を超える、の 4 つに当たるときだけになり、ほかは聞かずに進めて報告する（draft の PR の作成、自分の PR のブランチへの push、bot だけが発言しているスレッドへの返信、自分が担当の Issue の本文の書き換えと、完了・取消を除く状態の変更を含む）。会話の口調をギャルの口調にする節（「会話の口調（好みで）」）も入っているので、要らなければ入れるときに外すよう伝える。更新のために、足した CLAUDE.example.md の版を記す行（「CLAUDE.example.md の版: <コミット>」）も足される。初めて「さあやるぞ」と言ったときに、ボードの URL の行を足してよいかも聞かれる |
| claude.ai | 初めて「さあやるぞ」と言ったときに、ボードのアーティファクトが自分だけが見られる形で作られる。ボードには、集めた Issue・PR・Slack の題名と、AI が書いた説明が保存される |
| `~/.claude/settings.json` | フック（Claude Code がツールを使う前後に動かすスクリプト）が 2 本足される。[board-guard.sh](skills/flow-board/scripts/board-guard.sh) は、AI がボードに書くときに、人が保存した返事を書き換える・消えて見せる書き込みと、読み直せる対象の無い待ちの項目を止める（止めるものの一覧はスクリプトの冒頭にある）。[skill-nudge.sh](skills/writing/scripts/skill-nudge.sh) は、コードや文書を、当たるスキル（principles、writing、pair）を読まずに変え始めたときと、Codex や Gemini を pair を読まずに呼んだときに、1 回止めて読ませる |
| `~/notes`、`~/notes/retro` | CLAUDE.example.md の「置き場」の節で、メモの置き場（`~/notes`）と振り返りの置き場（`~/notes/retro`）が決まる。AI は、置き場の無い調べものと気づき、窓口で出た仕組みを直す案を、メモの置き場に `<テーマ>.md` として書く。flow-board は、その「次にすること」を読んでボードに載せ、済んだらチェックを付ける。flow-retro は、振り返りの置き場に振り返りの文書を書く。別のフォルダにしたければ、入れるときに伝える |

## 入れる

Claude Code に、次をそのまま頼む。

```text
ryusukeokimatsu/your-turn の INSTALL.md を gh で読んで、「入れるときに AI が行うこと」のとおりに入れて。~/.claude の CLAUDE.md と settings.json を変える前に、差分を見せて。
```

入れたら、新しいセッションで「さあやるぞ」と言う。初めてのときは、flow-board がボードを作る。

### 入れるときに AI が行うこと

1. 入れる前に、9 本のうち、`~/.claude/skills/<スキル>/SKILL.md` に ryusukeokimatsu/your-turn から入れた記録（`github-repo` と `github-path`）があるものの名前を控え、ユーザーに伝える（戻すときに残すため）。下のコマンドを動かし直すときは、控え直さない。そのあと、次でスキルを入れる。

    ```bash
    for s in flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles; do
      d="$HOME/.claude/skills/$s"
      if [ -e "$d" ] || [ -L "$d" ]; then
        { [ -d "$d" ] && [ ! -L "$d" ] && grep -q "github-repo: https://github.com/ryusukeokimatsu/your-turn$" "$d/SKILL.md" 2>/dev/null && grep -q "github-path: skills/$s$" "$d/SKILL.md"; } || { echo "$s は別の置き場から入っている"; exit 1; }
      fi
      gh skill install ryusukeokimatsu/your-turn "$s" --agent claude-code --scope user --force || { echo "$s を入れられなかった"; exit 1; }
    done
    ```

    まだ無いスキルと、ryusukeokimatsu/your-turn から入っているスキルは、`--force` で入れ直すので、同じコマンドをもう一度動かせば、書きかけのスキルも入れ直る。同じ名前のスキルが別の置き場から入っているか、記録の無いフォルダ（入れる途中の通信の失敗で、SKILL.md を書く前に残ったものを含む）やリンクがあれば、そこで止まる。その中身をユーザーに見せ、上書きしてよいと言われたら、そのスキルだけを `--force` で入れてから、同じコマンドをもう一度動かす。上書きすると元の中身は戻らないので、残したいと言われたら、先にそのフォルダを `~/.claude/skills-backup/<スキル>` に移す。リンクのときは、先にリンクだけを消す（`rm "$HOME/.claude/skills/<スキル>"`。消さずに入れると、リンク先のフォルダに書き込まれる）。1 本でも入らなかったら、手順 2 に進まず、ユーザーに伝える。

2. [CLAUDE.example.md](CLAUDE.example.md) の最新の版のコミット（`gh api 'repos/ryusukeokimatsu/your-turn/commits?path=CLAUDE.example.md&per_page=1' --jq '.[0].sha'`）を取り、そのコミットの CLAUDE.example.md を gh で読んで（`gh api 'repos/ryusukeokimatsu/your-turn/contents/CLAUDE.example.md?ref=<コミット>' -H 'Accept: application/vnd.github.raw'`）、`~/.claude/CLAUDE.md` に足す。すでにある決まりとぶつかる所は、ユーザーに聞く。口調の節は、ユーザーが要らないと言えば外す。足したら、同じコミットを、「CLAUDE.example.md の版: <コミット>」の行として `~/.claude/CLAUDE.md` に書く。
3. 2 本のフックを `~/.claude/settings.json` に足す。足す形は、[board-guard.sh](skills/flow-board/scripts/board-guard.sh) と [skill-nudge.sh](skills/writing/scripts/skill-nudge.sh) の冒頭の「入れ方」にある。パスは、手順 1 でスキルが置かれた場所を確かめて合わせる。
4. ユーザーに、新しいセッションで「さあやるぞ」と言うよう伝える。

## 更新する

Claude Code に、次をそのまま頼む。

```text
ryusukeokimatsu/your-turn の INSTALL.md を gh で読んで、「更新するときに AI が行うこと」のとおりに更新して。~/.claude の CLAUDE.md・settings.json と、フック・許可のファイルを変える前に、差分を見せて。
```

### 更新するときに AI が行うこと

1. `gh skill update --dir ~/.claude/skills --dry-run flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles` で更新があるスキルを確かめ、ユーザーに見せる。出力の括弧に出る更新元が `ryusukeokimatsu/your-turn` のものだけを名前に挙げ、`--dry-run` を `--all` に替えて更新する（同じ名前のスキルを別のリポジトリから入れていると、そのリポジトリから更新されるため）。挙げる名前が無ければ、更新しない（名前の無い `--all` は、置き場のすべてのスキルを更新する）。更新する前に、挙げたスキルのうち、手元の動きを変えるファイル（`flow-board/scripts/board-guard.sh`、`writing/scripts/skill-nudge.sh`、`pair/assets/agy-build.json`、`pair/assets/agy-review.json`、`flow-board/assets/board.html`）の差分を見せる。新しい版を `~/.claude/your-turn-update/<スキル>/` に取り（保存先の親フォルダを含めて `mkdir -p` で作る。`gh api 'repos/ryusukeokimatsu/your-turn/contents/skills/<スキル>/<ファイル>' -H 'Accept: application/vnd.github.raw' > ~/.claude/your-turn-update/<スキル>/<ファイル>`）、取れたときだけ `diff ~/.claude/skills/<スキル>/<ファイル> ~/.claude/your-turn-update/<スキル>/<ファイル>` で比べ、その差分も同じフォルダに残す。このフォルダにすでにあるファイルは、取り直さず、上書きしない。取れなかったら、取りかけたファイルを消す。そのうえで、同じスキルの親のフォルダの一覧（`gh api 'repos/ryusukeokimatsu/your-turn/contents/skills/<スキル>/<親のフォルダ>' --jq '.[].name'`）が取れて、そこにファイルが無ければ、配布の版から消えている。更新すると手元からも消えると伝え、消えるのがフックのスクリプトなら、手順 3 で settings.json のその項目を外す案を出して続ける。一覧も取れなければ（通信や権限の失敗）、そのスキルを更新せずに止まる。手元に無いファイルは、新しい版の全文を、足されるファイルとして見せる。`--dir` が無いと、ほかのエージェントの置き場にある同じ名前のスキルも更新する。`--all` が無いと、端末の無い実行では確認を求めて更新しない（`--all` に名前を添えると、名前を挙げたスキルだけを更新する）。
2. `~/.claude/CLAUDE.md` の「CLAUDE.example.md の版: <コミット>」の行のコミットと、「入れるときに AI が行うこと」の手順 2 のコマンドで取った最新のコミットで、[CLAUDE.example.md](CLAUDE.example.md) を、同じ手順 2 のコマンドで読み、2 つの版の差分をユーザーに見せる。`~/.claude/CLAUDE.md` に入れるか、どう入れるかは、変わった所ごとにユーザーに聞く。変わっていない所は、ユーザーが外した節や直した記述も含めて、そのままにする。済んだら、行のコミットを最新に書き換える。行が無ければ（この行ができる前に入れたときは）、今の `~/.claude/CLAUDE.md` をそのまま基準とし、変えずに、最新のコミットで行だけを書く。
3. [board-guard.sh](skills/flow-board/scripts/board-guard.sh) と [skill-nudge.sh](skills/writing/scripts/skill-nudge.sh) の冒頭の「入れ方」を、`~/.claude/settings.json` の hooks と比べる。違っていれば、差分を見せてから、「入れ方」に合わせる。
4. ユーザーが pair の許可のファイルを写した自分用のファイル（pair の SKILL.md にある、断られた検証のコマンドを足すための写し）を使っていれば、手順 1 で残した許可のファイルの差分（更新の前と後の配布の版の差分）のうち、増えた許可と減った許可を見せ、同じ変更を自分用のファイルにも入れるかをユーザーに聞く。自分用のファイルとは直接比べない（自分で足した許可まで、減った許可に見えるため）。
5. 手順 1 で残した差分で `flow-board/assets/board.html` が変わっていたら、ボードを同じ URL に公開し直すかをユーザーに聞く。公開し直すときは、Artifact の道具に、ボードの URL（`~/.claude/CLAUDE.md` の「YOUR TURN!!!: <URL>」の行。無ければ、前の名前の「YOUR TURN?: <URL>」「やることボード: <URL>」の行の順）と新しい board.html を渡す（capabilities は flow-board の SKILL.md の「ボード」のとおり）。公開済みのボードは、公開し直さないと変わらない。
6. `~/.claude/your-turn-update/` を消し、ユーザーに、新しいセッションを開くよう伝える。

途中で止まって頼み直されたときは、`~/.claude/your-turn-update/` を消さずに、手順 1 から同じように進める。手順 1 の `--dry-run` で、更新元が ryusukeokimatsu/your-turn のスキルに更新が残っていなければ、手順 1 は済んでいる。残っていれば、そのスキルだけを更新する。フォルダにすでにある差分は上書きしないので、更新の前に取った差分を、手順 4・5 でそのまま使える。

## 元に戻す

1. `~/.claude/skills/` の 9 本のスキルのフォルダのうち、SKILL.md に ryusukeokimatsu/your-turn から入れた記録（`github-repo` が ryusukeokimatsu/your-turn、`github-path` が `skills/<スキルの名前>`）があるものを消す。別の置き場から入っていた同じ名前のスキルと、入れる前から ryusukeokimatsu/your-turn から入れて使っていたスキルは残す。入れるときに `~/.claude/skills-backup/` に移したスキルがあれば、消したあとに `~/.claude/skills/` へ戻す（`gh skill` にスキルを消すコマンドは無い）。
2. ボードが要らなければ、`~/.claude/CLAUDE.md` の「YOUR TURN!!!: <URL>」の行（無ければ、前の名前の「YOUR TURN?: <URL>」か「やることボード: <URL>」の行）の URL を開き、claude.ai でそのアーティファクトを消す。
3. `~/.claude/CLAUDE.md` から、CLAUDE.example.md の見出しの節として足したものと、「CLAUDE.example.md の版」の行と、ボードの URL の行を消す。
4. `~/.claude/settings.json` から、2 本のフックの項目を消す。
5. フックが残した状態のフォルダ `~/.local/state/board-guard` と `~/.local/state/skill-nudge` を消す。
6. flow-retro が振り返りの置き場に書いた文書と、AI がメモの置き場に書いたメモは、要らなければ消す。
