# YOUR TURN!!! の導入・更新・戻し方

[README](README.md) · [English](INSTALL.en.md)

## 前提

- **Claude Code**（デスクトップアプリ推奨。別セッション起動と Artifact ツールを使う。Artifact 非対応環境では会話に出力）
- **GitHub CLI (`gh`)**（`gh auth login` 済み、`gh skill` 対応版。動作確認済み: v2.106.0）
- **MCP（任意）**: Linear・Slack・Google Calendar MCP（接続済みなら自動で読む。課題管理は `gh` だけで GitHub Issues も使え、課題管理なしでも動作する）
- **コマンド**: `jq`, `shasum`, `perl`, `python3`
- **任意（`pair` 利用時）**: Codex CLI、Antigravity CLI（`agy`）。`pair` は対象コードや差分をこれらの別モデル CLI へ渡すため、社内規定等で他社モデルへの送信が不可な場合は導入ループから `pair` を外す

## 入れると変わること

| 場所 | 変更内容 |
|---|---|
| `~/.claude/skills/` | 9 本のスキルを追加（[スキル一覧](README.md#スキル一覧)） |
| `~/.claude/CLAUDE.md` | [CLAUDE.example.md](CLAUDE.example.md) のルール（止まる 4 条件・置き場・スキル表・口調）を追記。口調やフォルダは導入時に外す・変更できる |
| `~/.claude/settings.json` | フック 2 本を追加（[board-guard.sh](skills/flow-board/scripts/board-guard.sh) / [skill-nudge.sh](skills/writing/scripts/skill-nudge.sh)）。AI の誤操作を防ぐガードレールであり、想定外エラー時は作業を止めない fail-open 設計（セキュリティ境界ではない） |
| `~/notes`, `~/notes/retro` | メモと振り返りの保存先（好みのフォルダに変更可） |
| claude.ai | 初回の「さあやるぞ」で、自分だけが見られるボード用アーティファクトを作成 |

## 入れる

Claude Code にそのまま貼り付けます。

```text
ryusukeokimatsu/your-turn の INSTALL.md を gh で読んで、「入れるときに AI が行うこと」のとおりに入れて。~/.claude の CLAUDE.md と settings.json を変える前に、差分を見せて。
```

入れたら、新しいセッションで **「さあやるぞ」** と伝えてください。

<details>
<summary>入れるときに AI が行うこと（クリックで展開）</summary>

1. **既存スキルの確認とインストール**
   - 9 本のうち、すでに `ryusukeokimatsu/your-turn` から入っているスキル名を控えてユーザーに伝える（戻すときに残すため。再実行時は控え直さない）。
   - 下のコマンドで 9 本をインストールする。別の置き場から入っている同名スキルやシンボリックリンクがある場合は止まる。中身を見せて確認し、残したい場合は `~/.claude/skills-backup/<スキル>` へ退避、リンクの場合は先に `rm` してから入れ直す。1 本でも失敗したら手順 2 に進まず報告する。

   ```bash
   for s in flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles; do
     d="$HOME/.claude/skills/$s"
     if [ -e "$d" ] || [ -L "$d" ]; then
       { [ -d "$d" ] && [ ! -L "$d" ] && grep -q "github-repo: https://github.com/ryusukeokimatsu/your-turn$" "$d/SKILL.md" 2>/dev/null && grep -q "github-path: skills/$s$" "$d/SKILL.md"; } || { echo "$s は別の置き場から入っている"; exit 1; }
     fi
     gh skill install ryusukeokimatsu/your-turn "$s" --agent claude-code --scope user --force || { echo "$s を入れられなかった"; exit 1; }
   done
   ```

2. **`~/.claude/CLAUDE.md` の追記**
   - 最新コミットを取得: `gh api 'repos/ryusukeokimatsu/your-turn/commits?path=CLAUDE.example.md&per_page=1' --jq '.[0].sha'`
   - そのコミットの `CLAUDE.example.md` を取得: `gh api 'repos/ryusukeokimatsu/your-turn/contents/CLAUDE.example.md?ref=<コミット>' -H 'Accept: application/vnd.github.raw'`
   - 差分を見せて `~/.claude/CLAUDE.md` に追記する（競合箇所はユーザーに確認、口調の節は不要と言われたら外す）。末尾に `CLAUDE.example.md の版: <コミット>` を記録する。

3. **フックの登録**
   - [board-guard.sh](skills/flow-board/scripts/board-guard.sh) と [skill-nudge.sh](skills/writing/scripts/skill-nudge.sh) の冒頭の「入れ方」に従い、差分を見せてから `~/.claude/settings.json` に登録する（パスは手順 1 の配置先に合わせる）。

4. **完了案内**
   - 新しいセッションで「さあやるぞ」と伝えるよう案内する。

</details>

## 更新する

Claude Code にそのまま貼り付けます。

```text
ryusukeokimatsu/your-turn の INSTALL.md を gh で読んで、「更新するときに AI が行うこと」のとおりに更新して。~/.claude の CLAUDE.md・settings.json と、フック・許可のファイルを変える前に、差分を見せて。
```

<details>
<summary>更新するときに AI が行うこと（クリックで展開）</summary>

途中で止まってやり直す場合は `~/.claude/your-turn-update/` を消さずに手順 1 から再開する。

1. **スキルの更新確認と差分提示**
   - `gh skill update --dir ~/.claude/skills --dry-run flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles` を実行し、更新元が `ryusukeokimatsu/your-turn` のものだけを抽出してユーザーに見せる（無ければ更新しない）。
   - 対象スキルに挙動を変えるファイル（`flow-board/scripts/board-guard.sh`, `writing/scripts/skill-nudge.sh`, `pair/assets/agy-build.json`, `pair/assets/agy-review.json`, `flow-board/assets/board.html`）が含まれる場合、更新前に新しい版を `~/.claude/your-turn-update/<スキル>/` へ取得して `diff` を確認する（既存ファイルは上書きしない。配布側から削除された場合はその旨を伝える）。
   - 確認後、対象スキル名だけを指定して `gh skill update --dir ~/.claude/skills --all <対象スキル...>` を実行する。

2. **`~/.claude/CLAUDE.md` の差分反映**
   - `CLAUDE.example.md の版: <コミット>` と最新コミットの `CLAUDE.example.md` の差分を見せ、変更箇所ごとに取り込むか確認して反映し、版の行を更新する（版の行が無い場合は今の内容を基準に版の行だけ足す）。

3. **フック設定の確認**
   - `board-guard.sh`・`skill-nudge.sh` 冒頭の「入れ方」と `~/.claude/settings.json` を比べ、差分があれば見せて合わせる。

4. **許可ファイルとボードの再公開**
   - `pair` の許可ファイルを独自コピーしている場合は、配布版の増減差分を見せて反映するか確認する。
   - `flow-board/assets/board.html` に変更があれば、ボード URL（`~/.claude/CLAUDE.md` の `YOUR TURN!!!: <URL>` 行）へ再公開するか確認する。

5. **後片付け**
   - `~/.claude/your-turn-update/` を削除し、新しいセッションを開くよう伝える。

</details>

## 元に戻す

1. `~/.claude/skills/` から、`SKILL.md` に `github-repo: https://github.com/ryusukeokimatsu/your-turn`・`github-path: skills/<スキル>` の記録があるフォルダを削除する（退避した `~/.claude/skills-backup/` があれば戻す）。
2. ボードが不要なら、`~/.claude/CLAUDE.md` の `YOUR TURN!!!: <URL>` を開いて claude.ai 上で削除する。
3. `~/.claude/CLAUDE.md` から追記した節・`CLAUDE.example.md の版`・ボード URL の行を削除する。
4. `~/.claude/settings.json` から 2 本のフックを削除する。
5. 状態フォルダ `~/.local/state/board-guard` と `~/.local/state/skill-nudge`（必要なら `~/notes` も）を削除する。
