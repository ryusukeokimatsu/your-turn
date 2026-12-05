---
name: setup
description: YOUR TURN!!! の初回キッティングと設定の更新を行う。使うタスク管理・連絡（Slack / Chatwork 等）・予定ツールと読む範囲、既存スキルとの組み合わせ（拡張・差し替え）、ボードの準備を対話で決めて ~/.config/your-turn/ に保存する。「YOUR TURN!!! をセットアップして」「キッティングして」「使うツールを変えたい」と言われたとき、または未設定時の初回案内から起動。
license: MIT
---

# setup（初回キッティングと設定の更新）

YOUR TURN!!! で使うツール・読む範囲・既存スキルとの組み合わせを決め、`~/.config/your-turn/config.json`（フック用）と `~/.config/your-turn/profile.md`（AI・人間用）に保存する。すでにある `~/.claude/CLAUDE.md` や既存スキルは勝手に書き換えない。

## 手順

1. **今の環境を読み取り専用で確かめる。**
   - 既存の設定（`~/.config/your-turn/config.json` と `profile.md`）があるかを読む。
   - ユーザー個人の `~/.claude/CLAUDE.md`（または `~/.codex/AGENTS.md`・`~/.gemini/config/AGENTS.md`）があれば、既存のボード URL（「YOUR TURN!!!: <URL>」等）、課題・メモ・振り返りの置き場、自前の承認ルール節（「範囲と承認」「止まる所」等）、既存の会話の口調指定があるかを読む（共有リポジトリ内のファイルからはボード URL を探さない）。
   - 接続済みの MCP（Linear、Slack、Google Calendar 等）と `gh auth status` の有無を確かめる。
   - 既存のスキル・Plugin（`~/.claude/skills/`、`~/.agents/skills/`、`~/.claude/settings.json` の `enabledPlugins` と `hooks`）を確認し、同種のスキル（執筆・PR レビュー等）や旧版の重複フックが無いかを確かめる。

2. **おすすめを添えて 1 回で聞く。**
   手順 1 で分かった現状をもとに、次の項目をまとめて確認する（既存の設定がある更新時は、いまの設定値を示したうえで変えたい箇所だけを聞く）。
   - **課題の置き場**: `Linear` / `GitHub Issues` / `Jira` / `Notion` / `なし`（既定のおすすめは、接続済みツールに応じた自動選択）
   - **連絡ツールと読む範囲**: `Slack` / `Chatwork` / `Discord` / `Teams` / `なし`
     - 読む範囲の既定は「①自分宛てメンション、②DM、③自分が発言・開始したスレッド、④担当 Issue・PR にリンクされたスレッド」の 4 つとし、「全体メンション（`@here` 等）も入れる」「DM は読まない」「特定チャンネルを足す」などの足し引きがあればその場で調整する。
   - **予定ツール**: `Google Calendar` / `Outlook` / `なし`
   - **メモ・振り返りの置き場**: 使う場合のみフォルダパス（例: `~/notes`、`~/notes/retro`。使わなければ `なし`）
   - **既存スキル・自前ルール・外部モデルとの組み合わせ**:
     - 同種の既存スキルがある場合、`extend`（YOUR TURN!!! のスキルに加えて既存スキルやガイドラインも読む）か、`replace`（既存スキルだけを使う）かを選ぶ。
     - 自前の `CLAUDE.md` / `AGENTS.md` に承認ルール節がある場合、既定の `stop-rules.md` よりそちらを優先するかを確認する。
     - `pair` で別会社のモデル CLI（Codex / Gemini 等）を使うかを確認する（社内規定等で外部モデルへの送信を行わない場合は `profile.md` に「外部モデル（pair）: 使わない」と記録する。誤って外部 CLI を呼ぼうとしたときに `pair` の禁止規定を読ませるため、`requiredSkills.pair` は空にしない）。
   - 旧版のスキルコピーや `~/.claude/settings.json` の重複フック（`board-guard.sh`・`skill-nudge.sh`）が見つかった場合は、二重実行を防ぐための整理案もあわせて示し、承認を得たものだけ行う。
   - **v2.5.0 / v2.5.1 の既定口調が効いていた既存設定の更新時（一度だけの確認）**: 既存の `profile.md` がある更新時で、口調行が未記載・空、または追加条件を持たない旧既定値（`既定` / `デフォルト` / `default` / `既定（ギャル口調）` / `default (gal tone)`）である場合は、一度だけ「v2.5.0 / v2.5.1 ではギャル口調が既定で入っていたため、このまま続けるか標準文体に戻すか」を確認する。合意した選択に応じて既存の口調行（`- 会話の口調:` または `- Conversation tone:`。行が無ければ新規追加）を `ギャル口調`（英語なら `gal tone`）または `標準`（英語なら `standard`）に書き換える（`既定（絵文字は控えめ）` や `default (without gal tone)` のように利用者自身が追加条件や否定条件を書いた行は対象外として保持する。書き換え後は旧既定値が残らないため、2 回目以降の `setup` では再確認しない）。

3. **ボードを用意する。**
   - 既存のボード URL が見つかった場合は、手順 2 で取得元と URL を示して自分の個人ボードかを確認し、承認されたものだけ引き継ぐ。
   - 無ければ、組み込みの `artifact-capabilities` スキルを読み、`flow-board` スキルの `assets/board.html` を capabilities `{"db": {}, "user": {}}` 付きで自分だけが見られる Artifact として公開する。Artifact を使えない環境（CLI 単体や Codex 等）では、ボード URL を空にし、会話への Markdown 出力で使う形にする。

4. **設定を書き出して完了を伝える。**
   - **既存の設定ファイルがある更新時の保護**: すでに `~/.config/your-turn/config.json` や `profile.md` が存在する場合は、下のテンプレートでファイルを丸ごと上書き（`Write`）せず、手順 2 で変更すると合意した項目だけを差分編集（`Edit`）する。既存ファイルにある独自の見出し構造・スキル別の個人拡張・その他の個人運用ルールを勝手に削除・要約しない。
   - `~/.config/your-turn/config.json` に、フックとボード参照が読む正本キーだけを書き出す（ボード URL の正本はこの `boardUrl` の 1 か所とし、`profile.md` には URL を重複して書かない）。
     ```json
     {
       "boardUrl": "<ボードの URL。無ければ空文字>"
     }
     ```
     - 既存スキルとの `extend`（例: `"requiredSkills": {"writing": ["your-turn:writing", "natural-japanese:natural-japanese"]}`）、`replace`（例: `"requiredSkills": {"writing": ["my-writing"]}`）、または特定カテゴリのナッジ無効化（`[]`）があるときだけ `requiredSkills` キーを足す。指定できるカテゴリキーは `skill-nudge.sh` が読む `writing`・`principles`・`pair` の 3 つのみとし、配列の各要素は導入済み Plugin または個人スキルディレクトリ（`~/.claude/skills`・`~/.agents/skills`）に実在するスキル名であることを確かめてから書く。既定のままなら `requiredSkills` 自体を書かない（単独導入と Plugin 導入の両方でそのまま動くようにするため）。
   - 新規作成時は `~/.config/your-turn/profile.md` に、AI と人間がそのまま読める箇条書きで書き出す（会話の口調は、手順 1 で自前の `CLAUDE.md` / `AGENTS.md` に既存の口調指定が見つかった場合は `なし（CLAUDE.md に従う）`、それ以外は既定の `標準` で先に書き出して setup を完了させる）。
     ```markdown
     # YOUR TURN!!! 運用プロフィール

     ## 使うツールと読む範囲
     - ボード: `config.json` の `boardUrl`（Artifact を使わない環境では「なし（会話に出力）」）
     - 課題の置き場: <Linear / GitHub Issues / Jira / Notion / なし>
     - 連絡ツール: <Slack / Chatwork / Discord / Teams / なし>
       - 読む範囲: 自分宛てメンション、DM、自分が発言・開始したスレッド、担当 Issue・PR にリンクされたスレッド（必要に応じて調整）
     - 予定ツール: <Google Calendar / Outlook / なし>
     - メモの置き場: <フォルダパス（複数可） または なし>
     - 振り返りの置き場: <フォルダパス または なし>

     ## スキルの拡張・優先する規則
     - 会話の口調: <標準 / ギャル口調 / ギャル口調（追加条件） / 好みの口調 / なし（CLAUDE.md に従う）>
     - 優先する規則: <指定があればファイルと節名。無ければ既定の stop-rules.md>
     - スキルの拡張・差し替え（writing・principles の追加基準など）: <extend / replace があれば対象とフォルダパス・スキル名。無ければ なし>
     - 外部モデル（pair）: <使う（Codex / Gemini 等。agy の許可 JSON 差し替えがあればパスも併記） または 使わない>
     - その他の個人運用: <あれば箇条書き>
     ```
   - 書き出したら、設定ファイルの場所、あとから変えたいときは再度 `setup` を呼べばよいこと、一時停止したいときは `/plugin disable your-turn` でいつでも止められることを伝えて基本設定を完了する。

5. **最後に会話の口調を任意の 1 問として案内する（setup の完了は妨げない）。**
   - 新規作成時および（手順 2 で口調を変更しなかった）更新時の最後に、手順 4 の完了案内に添えて、任意の 1 問として会話の口調（`標準` / `ギャル口調`［IQ が高くて明るい技術好きギャル。日本語ではタメ口・一人称「うち」、英語でも明るくフランクで結論ファーストにし絵文字を使う。コード・PR・Issue・連絡ツール・文書・他エージェント依頼文は標準文体］ / `カスタム（好みの口調）`）を提示する。
   - 無回答のまま別の作業に移った場合は現在保存されている値（新規作成時は手順 4 で書き出した `標準` または `なし（CLAUDE.md に従う）`、更新時は既存の値）をそのまま保って完了とし、回答で別の口調が選ばれたときだけ `profile.md` の既存の口調行（`- 会話の口調:` または `- Conversation tone:`。行が無ければ新規追加）をその場で更新する。
