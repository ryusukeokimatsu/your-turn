---
name: setup
description: YOUR TURN!!! の初回キッティングと設定の更新を行う。全項目に既定値を与えて最初のボード作成と自己点検まで迷わず到達させ、使うツール・読む範囲・既存スキルやチーム初期値との組み合わせを ~/.config/your-turn/ に保存する。「YOUR TURN!!! をセットアップして」「キッティングして」「使うツールを変えたい」と言われたとき、または未設定時の初回案内から起動。
license: MIT
---

# setup（初回キッティングと設定の更新）

YOUR TURN!!! の初期設定と差分更新を行い、`~/.config/your-turn/config.json`（フック用）と `~/.config/your-turn/profile.md`（AI・人間用）に保存する。全項目に既定値を用意し、初見の利用者が既定値のまま最初のボードと自己点検まで完了できるようにする。すでにある `~/.claude/CLAUDE.md` や既存スキルは勝手に書き換えない。

## 手順

1. **今の環境と前提条件を早い段階で機械的に確かめ、不足の解決案内と既定値の組み立てを行う。**
   - **前提条件の機械確認（最初に実行）**: `bash <このスキルのフォルダ>/scripts/self-check.sh --prereq-only --project "$PWD" --active-mcp "<このセッションで利用可能な MCP 名のカンマ区切り。1 つも無ければ none>"`（使う連携の希望がすでに出ていれば `--connectors "<連携名カンマ区切り>"` も付与）を実行し、必須ツール（`jq` / `perl` / `shasum` / `python3` / `gh` と `gh auth status` の認証状態）および使う連携に必要な前提だけを機械的に確認する（使わない連携は必須にしない）。
     - 不足（`[NG]` または使う連携に対する `[WARN]`）が見つかった場合は、手順を進める前に **何が・なぜ必要か** と **具体的な直し方（コマンドや手順）** を提示する。
     - `[承認後実行可]` の項目（`brew install ...` 等のパッケージ導入や `mkdir -p` によるローカル置き場フォルダ作成など、安全に実行できる操作）は、無断実行せず通常の承認フローを通して「こちらで実行するか」を申し出る。
     - `[本人操作・完了待ち]` の項目（`gh auth login`、Claude Code の Connectors や `/mcp` での OAuth 認可・ログイン、外部モデル CLI の本人ログインなど、本人がやるしかない操作）は、**`setup` が自動で「解決する」とは書かず**、未認証・未接続を検出して手順を案内し、本人の完了を待ってから `--prereq-only` で再確認する（その連携を使わない設定にする場合は `なし` を選べることも添える）。
   - 既存の設定（`~/.config/your-turn/config.json` と `profile.md`）があるかを読む。
   - 作業中のリポジトリにチーム初期値（`.your-turn/stop-rules.md`・`.your-turn/principles/`）があるかを確かめる。
   - ユーザー個人の `~/.claude/CLAUDE.md`（または `~/.codex/AGENTS.md`・`~/.gemini/config/AGENTS.md`）があれば、既存のボード URL（「YOUR TURN!!!: <URL>」等）、課題・メモ・振り返りの置き場、自前の承認ルール節（「範囲と承認」「止まる所」等）、既存の会話の口調指定があるかを読む（共有リポジトリ内のファイルからはボード URL を探さない）。
   - 接続済みの MCP（Linear、Slack、Chatwork、Google Calendar、Outlook 等）と `gh auth status`、既存のスキル・Plugin（`~/.claude/skills/`、`~/.agents/skills/`、`~/.claude/settings.json` の `enabledPlugins` と `hooks`）を確かめる。初回作成時は `python3 <このスキルのフォルダ>/scripts/estimate-profile.py --project "$PWD"`（[scripts/estimate-profile.py](scripts/estimate-profile.py)）も実行し、同一ワークスペース内の履歴で 2 スライス以上に現れた連携パターンがあれば既定値候補に反映して、次の既定値を組み立てる（コードの PR / Issue を使わない管理職・非エンジニア環境でも、Slack・Chatwork・Linear・カレンダーを標準の収集対象としてそのまま選べる）。
   - **保護レベルと既存フックの棚卸し（「いまの設定状況」に含める）**: 現在の実行環境で停止ゲート（`stop-gate.sh`）とフック（`board-guard.sh`・`skill-nudge.sh`・`session-start.sh`）が実際に効いているか（Claude Code Plugin として有効か、`/plugin disable` で停止中か、Codex・Antigravity・単体スキル環境で未動作か）を確かめる。あわせて `~/.claude/settings.json`（および作業リポジトリの `.claude/settings.json`・`.claude/settings.local.json`）の `hooks` と `~/.claude/hooks/` を読み取り専用で調べ、調査報告（「いまの設定状況」）に次の 2 点を必ず含める（自動での削除・書き換え・競合解決は行わない）。
     1. **保護レベル**: 現在の実行環境で停止ゲートとフックが実際に効いているかに加え、**Codex・Antigravity 単体ではフック不在であること**、および **実行時 fail-open の検知は `self-check` の範囲外であること** を同じ表示で明示する。
     2. **既存フックの一覧と干渉候補の指摘**: 登録されている既存フックの一覧（イベント・matcher・スクリプト）と、YOUR TURN!!! の動作と干渉しうる物（`Artifact`・`Bash`・`Edit|Write`・`mcp__*` に対する `deny` 系・承認要求系のフック、および旧版の重複フック）の指摘。
   - **既存スキルへの散文棚卸しの提案（自動実行はしない）**: `~/.claude/skills/` や `~/.agents/skills/` に `your-turn` 以外の既存個人スキルが見つかった場合は、その場での `reversals.py --prose-audit` の自動実行はしない（既存スキルやフックを存在するだけで計測待ちに登録もしない）。代わりに「既存スキルへの散文棚卸し（`python3 <このスキルのフォルダ>/../flow-retro/scripts/reversals.py --prose-audit --skills <個人スキルフォルダ>`）の実施」を **ボード TODO 1 件**（会話出力モードでは会話の TODO 候補 1 件）として載せることを提案する。棚卸しから出た直しを実装したときは、通常どおり `waitFor` に計測日を登録して扱う。

   | 項目 | 既定値 | 後から変える場所（今決めなくてよいもの） |
   |---|---|---|
   | **止まる条件と委任の強さ（必須確認）** | 同梱の `stop-rules.md`（4 条件）とリポジトリの `.your-turn/stop-rules.md` を安全の下限とし、委任の強さは単一ノブで **`標準`**（4 条件＋チーム下限で止まり、draft PR や bot 対応は自動で進める。厳しくしたい場合は `慎重`［draft 解除・Issue 状態変更も確認］または `最小委任`［push・draft PR 作成等の外部書き込みもすべて確認］を選べる） | `profile.md` の `- 委任の強さ:` と `- 優先する規則:`（同梱およびチームの止まる条件は緩めない） |
   | **課題・承認の置き場（標準収集対象）** | Linear MCP が使えれば `Linear`、`gh auth status` が成功すれば `GitHub Issues`（両方あれば併用可）、どちらも無ければ `なし`（連絡・予定ツールのみで運用可） | 今決めなくてよい（`profile.md` の `- 課題の置き場:`） |
   | **連絡ツールと読む範囲（標準収集対象）** | 接続済みの MCP（`Slack` / `Chatwork` 等）があれば自動選択（読む範囲は既定の 4 範囲: ①自分宛てメンション、②DM、③自分が発言・開始したスレッド、④担当 Issue・PR にリンクされたスレッド）、無ければ `なし` | 今決めなくてよい（`profile.md` の `- 連絡ツール:` と `読む範囲:`） |
   | **予定ツール（標準収集対象）** | 接続済みのカレンダー MCP（`Google Calendar` / `Outlook` 等）があれば自動選択、無ければ `なし` | 今決めなくてよい（`profile.md` の `- 予定ツール:`） |
   | **メモ・振り返り・ルール束の置き場** | 個人 `CLAUDE.md` に記載があれば引き継ぎ、無ければメモ・振り返りは `なし`、較正ルール束の書き出し先は `~/.config/your-turn/bundle` | 今決めなくてよい（`profile.md` の `- メモの置き場:` / `- 振り返りの置き場:` / `- ルール束の書き出し先:`） |
   | **原則・スキル基準** | リポジトリに `.your-turn/principles/` があれば同梱 `principles` と併用、それ以外は同梱の既定スキル | 今決めなくてよい（`config.json` の `requiredSkills` と `profile.md` の `- スキルの拡張・差し替え:`） |
   | **外部モデル（`pair`）** | `使わない`（会話で明示指定したときを除き別会社の CLI に自動送信しない安全側既定） | 今決めなくてよい（`profile.md` の `- 外部モデル（pair）:`） |
   | **会話の口調** | 自前 `CLAUDE.md` に口調指定があれば `なし（CLAUDE.md に従う）`、無ければ `標準`（注入なし） | 今決めなくてよい（完了後の任意 1 問、または `profile.md` の `- 会話の口調:`） |

2. **必須の確認だけを 1 回で聞く（既定値のまま進めてよい形にする）。**
   - **新規作成時**:
     - リポジトリに `.your-turn/` がある場合は、そのリポジトリのチーム初期値（`.your-turn/stop-rules.md`・`.your-turn/principles/`）が自動で適用されるためチーム初期値に関する質問は省く（ただし `profile.md` は全リポジトリ共通のため、手順 1 で個人の `CLAUDE.md` / `AGENTS.md` に自前の承認ルール節が見つかった場合は、それを `- 優先する規則:` に記録するかの確認を含める）。
     - 手順 1 で確認した「いまの設定状況」（保護レベルと既存フック一覧・干渉候補の指摘）、組み立てた既定値の一覧、適用される **止まる条件と委任の強さ（`標準` / `慎重` / `最小委任`）**、既存のボード URL が見つかった場合は **その取得元と URL を示して自分専用の個人ボードかの確認**、既存個人スキルが見つかった場合は **散文棚卸し（`reversals.py --prose-audit`）をボード TODO 1 件として追加する提案**（および旧版の重複フック整理案がある場合はその内容）だけを簡潔に示し、「**このまま既定値で進めてよいか**（変えたい項目があるときだけ指定。連絡範囲・メモ置き場・スキル拡張などは今決めなくてよく、あとから `profile.md` で変えられる）」と 1 回で聞く。
   - **既存設定の更新時（世代マーカーによる既定値移行）**:
     - 先に `python3 <このスキルのフォルダ>/scripts/migrate-defaults.py ~/.config/your-turn/profile.md --project "$PWD"`（[scripts/migrate-defaults.py](scripts/migrate-defaults.py)）を読み取り専用（`--apply` 無し）で実行し、世代マーカー（`<!-- your-turn-defaults: 2 -->`）から置換予定の旧既定値・補完予定の新既定値・チーム `.your-turn/` の変更有無・保持される個人設定を確認する。
     - **v2.5.0 / v2.5.1 の既定口調が効いていた既存設定の更新時（一度だけの確認）**: 既存の `profile.md` がある更新時で、口調行が未記載・空、または追加条件を持たない旧既定値（`既定` / `デフォルト` / `default` / `既定（ギャル口調）` / `default (gal tone)`）である場合（`migrate-defaults.py` が `要確認（一度だけ）` を出したとき）に限り、一度だけ「v2.5.0 / v2.5.1 ではギャル口調が既定で入っていたため、このまま続けるか標準文体に戻すか」をあわせて聞く（`既定（絵文字は控えめ）` や `default (without gal tone)` のように利用者自身が追加条件や否定条件を書いた行、およびすでに `標準` 等が保存されている v2.6.0 以降の環境は対象外として保持し、2 回目以降の `setup` では再確認しない）。
     - 手順 1 で確認した「いまの設定状況」（保護レベルと既存フック一覧・干渉候補の指摘・いまの設定値）と `migrate-defaults.py` のプレビュー結果（既存個人スキルがあり未提案なら散文棚卸し TODO 1 件の提案も）を示したうえで、既定値移行の反映およびほかに変えたい箇所があるかを 1 回で聞く（既存のボード URL を別所から引き継ぐ場合は取得元と URL を示して自分専用の個人ボードかを確認する）。

3. **ボードを用意する。**
   - 既存のボード URL が見つかった場合は、手順 2 で自分専用の個人ボードとして確認・承認されたものだけを `config.json` の `boardUrl` に引き継ぐ。
   - 無ければ、組み込みの `artifact-capabilities` スキルを読み、`flow-board` スキルの `assets/board.html` を capabilities `{"db": {}, "user": {}}` 付きで自分だけが見られる Artifact として公開する。Artifact を使えない環境（CLI 単体や Codex 等）では、ボード URL を空にし、会話への Markdown 出力で使う形にする。

4. **設定を書き出し、自己点検を実行して完了を伝える。**
   - **既存の設定ファイルがある更新時の反映と保護**: すでに `~/.config/your-turn/config.json` や `profile.md` が存在する場合は、下のテンプレートでファイルを丸ごと上書き（`Write`）しない。まず `migrate-defaults.py` に未反映の移行やチーム `.your-turn/` の変更がある場合は `python3 <このスキルのフォルダ>/scripts/migrate-defaults.py ~/.config/your-turn/profile.md --apply --project "$PWD"`（旧既定口調の選択を行った場合は `--tone gal` または `--tone standard` を付与）を実行して、置換・補完・保持された内容をそのまま報告し、続けて手順 2 で利用者が追加で変更すると合意した項目だけを差分編集（`Edit`）する。既存ファイルにある独自の見出し構造・スキル別の個人拡張・その他の個人運用ルールを勝手に削除・要約しない。
   - `~/.config/your-turn/config.json` に、フックとボード参照が読む正本キーだけを書き出す（ボード URL の正本はこの `boardUrl` の 1 か所とし、`profile.md` には URL を重複して書かない）。
     ```json
     {
       "boardUrl": "<ボードの URL。無ければ空文字>"
     }
     ```
     - 既存スキルとの `extend`、`replace`、または特定カテゴリのナッジ無効化（`[]`。ただし外部 CLI 禁止時は `pair` を `[]` にしない）があるときだけ `requiredSkills` キーを足す。指定できるカテゴリキーは `skill-nudge.sh` が読む `writing`・`principles`・`pair` の 3 つのみとし、配列の各要素は導入済み Plugin または個人スキルディレクトリ（`~/.claude/skills`・`~/.agents/skills`）に実在するスキル名であることを確かめてから書く。既定のままなら `requiredSkills` 自体を書かない。
   - 新規作成時は `~/.config/your-turn/profile.md` に、世代マーカー（`<!-- your-turn-defaults: 2 -->`）を添えて、AI と人間がそのまま読める箇条書きで書き出す（リポジトリに `.your-turn/` がある場合は書き出し後に `migrate-defaults.py --apply --project "$PWD"` を 1 回実行してリポジトリ別のチーム初期値ハッシュも記録する。会話の口調は手順 1 の既定値 `標準` または `なし（CLAUDE.md に従う）` で先に書き出す）。
     ```markdown
     # YOUR TURN!!! 運用プロフィール
     <!-- your-turn-defaults: 2 -->

     ## 使うツールと読む範囲
     - ボード: `config.json` の `boardUrl`（Artifact を使わない環境では「なし（会話に出力）」）
     - 課題の置き場: <Linear / GitHub Issues / Jira / Notion / なし>
     - 連絡ツール: <Slack / Chatwork / Discord / Teams / なし>
       - 読む範囲: 自分宛てメンション、DM、自分が発言・開始したスレッド、担当 Issue・PR にリンクされたスレッド（必要に応じて調整）
     - 予定ツール: <Google Calendar / Outlook / なし>
     - メモの置き場: <フォルダパス（複数可） または なし>
     - 振り返りの置き場: <フォルダパス または なし>
     - ルール束の書き出し先: <フォルダパス（既定は ~/.config/your-turn/bundle）>

     ## スキルの拡張・優先する規則
     - 委任の強さ: <標準（4 条件＋チーム下限で止まり、draft PR や bot 対応は自動で進める） / 慎重 / 最小委任>
     - 会話の口調: <標準 / ギャル口調 / ギャル口調（追加条件） / 好みの口調 / なし（CLAUDE.md に従う）>
     - 優先する規則: <指定があればファイルと節名。無ければ既定（同梱 stop-rules.md と .your-turn/stop-rules.md を下限とする）>
     - スキルの拡張・差し替え（writing・principles の追加基準など）: <extend / replace があれば対象とフォルダパス・スキル名。無ければ なし>
     - 外部モデル（pair）: <使う（Codex / Gemini 等。agy の許可 JSON 差し替えがあればパスも併記） または 使わない>
     - その他の個人運用: <あれば箇条書き>
     ```
   - **自己点検（必須）**:
     1. `bash <このスキルのフォルダ>/scripts/self-check.sh --project "$PWD" --active-mcp "<このセッションで利用可能な MCP 名のカンマ区切り。無ければ none>"`（[scripts/self-check.sh](scripts/self-check.sh)）を実行し、必須ツール（`jq` / `perl` / `shasum` / `python3` / `gh` と認証状態）・使う連携ごとの前提・`config.json`・`profile.md`・フック登録と `session-start.sh` 単体実行・チーム初期値・ボード URL の点検結果を取得する。
     2. ボード URL（`config.json` の `boardUrl`、または旧 `profile.md` から引き継いだ URL）を使う環境では、その URL に対して Artifact ツールの `read_db`（`db_op: "list"`, `collection: "items"`）を 1 回実行し、ボード DB に実際に到達できるかも確かめる。
     3. 完了報告には、**前提条件の確認結果の要約**（必須ツール 5 件と今回使う連携ごとの確認結果）、点検結果（`[NG]` が無いか。ボード利用時は全項目 `[OK]`、会話出力モードや単体スキル導入時は該当項目のみ `[WARN]`）、現在の実行環境での **保護レベル**（停止ゲートとフックが実際に効いているか、Codex・Antigravity 単体ではフック不在であること、実行時 fail-open の検知は `self-check` の範囲外であること）、およびボード到達確認の結果を含めてユーザーに表示する（手順 2 で既存スキルの散文棚卸し TODO 追加が承認された場合は、ここでボードの `you` 列に TODO 1 件を作成する）。`[NG]` があれば原因と直し方をその場で案内し、`[承認後実行可]` は承認を経て実行・`[本人操作・完了待ち]` は本人の完了を待って解消を確認してから完了とする。
   - **日常運用のターミナル不要確認**: 完了案内では、以降の日常運用は **ボード画面（ブラウザまたはスマホアプリ）で選択肢に答えてチャットで「さあやるぞ」「答えた」と伝えるだけで完結し、ターミナル操作を日常に要求しない** こと（非エンジニア利用者には `docs/daily-guide.md` の 1 枚案内を渡せること）、後から変えたい項目は `~/.config/your-turn/profile.md` の該当行の編集または `/your-turn:setup` の再実行でいつでも変えられること、一時停止は `/plugin disable your-turn` で行えることを伝えて基本設定を完了する。

5. **最後に会話の口調を任意の 1 問として案内する（setup の完了は妨げない）。**
   - 新規作成時および（手順 2 で口調を変更しなかった）更新時の最後に、手順 4 の完了案内に添えて、任意の 1 問として会話の口調（`標準` / `ギャル口調`［IQ が高くて明るい技術好きギャル。日本語ではタメ口・一人称「うち」、英語でも明るくフランクで結論ファーストにし絵文字を使う。コード・PR・Issue・連絡ツール・文書・他エージェント依頼文は標準文体］ / `カスタム（好みの口調）`）を提示する。
   - 無回答のまま別の作業に移った場合は現在保存されている値（新規作成時は手順 4 で書き出した `標準` または `なし（CLAUDE.md に従う）`、更新時は既存の値）をそのまま保って完了とし、回答で別の口調が選ばれたときだけ `profile.md` の既存の口調行（`- 会話の口調:` または `- Conversation tone:`。行が無ければ新規追加）をその場で更新する。

出典: 世代マーカーによる既定値移行・単一ノブ・ワークスペース履歴からの推定条件は pstack v0.15.51（cursor/plugins、MIT ライセンス。著作権表示は `skills/principles/references/pstack-LICENSE.txt`）の `skills/setup-pstack/SKILL.md` と `skills/automate-me/SKILL.md` を参考にした。
