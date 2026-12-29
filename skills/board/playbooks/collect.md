# 集めて載せる

[SKILL.md](../SKILL.md) の「窓口の決まり」「設計思想」と [../references/items.md](../references/items.md)（項目の書き方）に従う。`config.json` に `boardStore` があるときは、`read_db` / `write_db` を `yt.py board export` / `yt.py board apply` に読み替える。

- **「今どうなってる？」のように状況確認だけを頼まれた回**: 下の「収集」と WAITING の読み直し（読み取りのみ）を行い、「報告」の形で今の状況を会話に出すだけで終える。ずれの修正、元のメモのチェック更新、ボードへの書き込み、DONE の退避、子セッションのアーカイブは一切行わない。
- **「さあやるぞ」「更新して」「ボードを更新して」「整理して」と言われた回**: 収集から「ボードの更新」「報告」まで一通り行う（「整理して」とだけ言われた回は、外部ツールの再収集を省き、ボード書き出し＋`board pending --plan` とセッション一覧だけを行って、下の「DONE の退避と子セッションのアーカイブ」を行う）。

## 収集（すべて読み取り専用・並列実行）

窓口には生の出力を入れない（[SKILL.md](../SKILL.md) の「窓口の決まり」）。使う連携先と読む範囲は `~/.your-turn/config/profile.md` の `## 集める所` に従う（`なし`・`none` の項目は飛ばす）。先に窓口がボードの書き出しと `yt.py board waiting` の一覧を得てから、有効な連携先ごとにサブエージェント（軽量モデル可）を並列に立て、対象ごとに 1 行（ID または URL、題名、状態、待たせている日数や次の手に要る事実）か scratchpad 上の要約ファイルのパスだけを返させる。

1. **ボード**: サブエージェント（軽量モデル可）に `read_db`（`url: <boardUrl>`、`db_op: "list"`、`collection: "items"`、`query: {"limit": 1000}`、`out_dir: <scratchpad>/board-<時刻>`）を 1 回だけ呼ばせてフォルダパスだけを受け取り、`yt.py board pending --board <フォルダ> --plan` と `yt.py board waiting --board <フォルダ>` を実行する（サブエージェントが Artifact を使えないときだけ窓口で呼ぶ。通常の収集では `collection: "archive"` の一覧 `read_db` は行わない）。
2. **課題の置き場**（`profile.md` で有効な課題トラッカーやリポジトリ付属 Issues）: 自分が担当で完了・取消でない課題を集め、各課題の本文・最新コメント・`blockedBy` / `relatedTo`・紐づく PR の有無を確かめる。
3. **コードレビュー（PR / MR）**（`profile.md` で有効なとき）: ①自分がレビューを頼まれている open PR（自分の最新レビュー後に push や返信があったかを含む）と、②自分の open PR（draft 状態、CI の成否、未解決のレビュー指摘や承認有無、head コミット SHA と base ブランチ）を集める。あわせて `board waiting` に出た PR・課題の現在の状態（マージ・クローズ、新しい人のレビューやコメント、CI 全通過、依頼先の欠落）も読み直す。
4. **連絡ツール**（`profile.md` で有効なとき）: `profile.md` の「読む範囲」（未指定なら自分宛てメンション・DM・自発言スレッド・担当案件にリンクされたスレッド、新規収集は直近 3 日・3 日以上空いたときは前回の `_receipt.updatedAt` 以降）で検索し、自分の返事や対応がまだ済んでいない問いかけ・依頼だけを拾う（自分が最後に返して相手の返事待ちになったものは WAITING、完了したものは除外する。対象範囲外のチャンネルリンクは開かない）。
5. **予定**（`profile.md` で有効なとき）: 今日の予定（先の日数の指定があればそれも含める）を時刻順に読む。
6. **セッション**（`list_sessions` が使えるとき）: サブエージェントで `list_sessions(mine: true, limit: 100)` を `has_more == false` まで全件走査させ、①アーカイブされていない全セッション（確認待ち・作業中は最後の報告要約付き）、②書き出しボード項目が参照する `session_*` 全件の稼働・アーカイブ状態、③`{totalScanned, exhausted}` だけを 1 行ずつ返させる。報告が判断を求めていてボードに項目が無ければ TODO に載せる。
7. **メモ**: `profile.md` の「メモの置き場」にフォルダ指定（複数可）があれば、各フォルダ配下（`archive/` は除く）の `.md` 文書の「次にすること」（または `Next actions`）のうち未チェックの項目を読む。
8. 会話中に特定の案件への言及があれば、その対象を優先して深掘りする。

## 分類と TODO の順番

| 列 | 載せるもの |
|---|---|
| TODO（`you`） | 設計判断、確定/未確定の判定、承認。答えを待っている質問。マージできる状態の自分の PR（非 draft・CI 通過・承認済み）。レビュー依頼の PR。まだ返していない頼まれごと。準備のできた未着手 Issue（[dispatch.md](dispatch.md) の条件）でボードに項目が無いもの（作業セッションで始めるかを聞く） |
| WAITING（`waiting`） | `blockedBy` のある Issue。マージできる状態でない自分の PR（draft・CI 待ち・レビュー待ち）。ほかの人や作業セッションの作業を待っているもの |
| DONE（`done`） | ユーザーが「やらない」「済んだ」と返事した項目。元の置き場で終わったことを確かめた項目 |

- ずれ（着手のまま止まっている Issue、WAITING 項目の Issue が未着手のもの等）は、承認の要らない操作で直せるものは直して報告に書く。判断が要るものは TODO に載せる。
- メモの未チェック項目は TODO に載せる（ID は `note-<文書名>-<短い名前>`）。同じものが Issue やボードの別項目にあれば載せない。
- Issue 項目の `detail` には `blockedBy`・`relatedTo` があれば「つながり: 」で書く。待たせている日数と止まっている日数は事実として書き、日数で列を移すのは ON HOLD の 14 日だけにする。
- **TODO の順番（`rank`）**: TODO に項目を置く・書き換えるときは、上から順に ①**ほかの人や作業を止めているか**（人のレビュー待ち、マージ順待ち、`blockedBy` の原因、作業セッションの確認待ち）、②**期限や会議の日付が近いか**、③**戻しにくさ・セキュリティに関わるか**、④**TODO で待っている長さ（`updatedAt` の古さ）** を当てて `rank`（小さいほど上）と 1 行の `rankReason` を付ける。`rank` と `rankReason` だけの更新では `updatedAt` は変わらず、ユーザーが画面で手並べした位置（`userAfter`・`userMovedAt`）が優先される。

## ボードの更新と待ち先の照合

書く直前に最新の項目を書き出し直し、`yt.py board pending --board <書き出したフォルダ> --plan` で未処理の返事と待ち先の照合（`waiting`）を確かめる。個別対象 `url` または稼働中 `session` が同じ項目は同一対象として扱い、すでに TODO で未回答の既存項目に別の判断が増えたときは前の問いを上書きで消さず Q1/Q2 として統合する。

| いまの項目 | 行うこと |
|---|---|
| ない | 作る |
| ユーザーが DONE にした項目（`doneBy: "user"`）で、最新の返事が「やらない」のもの、または PR 以外で `state` が対象のいまの版と同じもの | 変えない。メモの項目（`note-`）で元のメモにまだチェックが無ければ、返事を理由に添えてチェックを付ける |
| まだ進めていない返事がある（`repliedAt > handledAt`、または配送済み `forwardedAt` あり） | 変えない。返事が残っていることを報告に出す |
| 上のどれでもない | 列か `ask` が変わるときは今の状態に合わせて聞き方を書き直す。どちらも変わらなければ変わった欄だけ反映する |

- **WAITING と ON HOLD の照合**: `source` にかかわらず WAITING の全項目と `pending --plan` の `waiting` を確かめる。
  - 対象の PR・課題に新しい人のレビューやコメント、CI 失敗、またはレビュー依頼先の欠落があれば、`hold: false` にして TODO に移し何が起きたかを `ask` に書く（bot が自動で始めるレビュー待ちは依頼先欠落としない）。
  - 対象の PR・課題がマージまたはクローズされていれば、紐づく Issue に残作業が無いことを確かめて DONE（別 PR で続けるかを聞くなら TODO）に移す。連絡ツールの既存項目は検索期間を過ぎただけでは消さず、元のスレッドで返信・完了を確かめたときだけ DONE に移す。
  - `waitFor` の日付を過ぎた項目は結果を確認して DONE か次の待ち先・TODO に更新する。参照先ボード項目が DONE・不在になった待ちは依存解消を確認して進める。`session_...` 待ちは稼働中なら WAITING を保ち、完了・停止なら結果を確認して TODO か DONE に移す。
  - 14 日以上経過した長期保留の ON HOLD 項目は `hold: false` で TODO に戻して再開か見送りかを聞く（ON HOLD 継続中のセッションは勝手にアーカイブしない）。
  - `subscribe_pr_activity` が使える窓口では人の動きを待つ WAITING の PR を購読し（閉じた PR は `unsubscribe_pr_activity` で外す）、動かす日時が決まっている待ちには `create_trigger`（または `send_later`）を置いてよい。
- **HTML 同期と書き込み**:
  1. `yt.py board html-status --board <書き出したフォルダ>` の出力が空でなければ、`boardStore` でない Artifact 環境では既存の `boardUrl` を `out_dir` 付きで view したうえで同梱 `skills/board/assets/board.html` で capabilities `{"db": {}, "user": {}, "room": {}}` のまま in-place `update` し、次の `board receipt` に `--html-synced` を付ける。
  2. 集めた開いている対象（Issue キー、`owner/repo#番号`、PR や連絡ツールの URL）を 1 行 1 件でファイルに書き出し、`yt.py check missing --board <書き出したフォルダ> --changes <変更 JSON> --receipt <今回のレシート JSON> --expected-sources <設定された発生源のカンマ区切り> --targets <集めた対象のファイル>`（メモがあれば `--notes <フォルダ>`）で載せ漏れと未確認の発生源を確かめ、漏れがあれば同じ変更 JSON に足す。
  3. `yt.py board writes --board <書き出したフォルダ> --changes <変更 JSON> --out <scratchpad>/writes-<時刻>`、`yt.py board receipt --board <書き出したフォルダ> --sources <レシート JSON> [--html-synced] --out <同じフォルダ>`、および退避がある回は下の `yt.py board archive` の出力を 1 つの配列につないで `write_db`（`db_op: "batch"`）に 1 回で渡す。

## DONE の退避と子セッションのアーカイブ

- **前日以前の DONE 項目の退避**:
  1. `yt.py board archive --board <書き出したフォルダ> [--changes <変更 JSON>] [--active-ids <開いている対象のファイル>] [--keep-user-done] [--verified-closed <ファイル>] --candidates` を実行する（「整理して」単体回や取得失敗ソースがある回は `--keep-user-done` を付ける）。出力が空なら退避は行わない。
  2. 候補 ID が出た回だけ、その ID についてのみ `collection: "archive"` から既存の退避文書があるかを確かめ（Artifact では `db_op: "get"`、`boardStore` では `board export --collection archive`）、あったものだけ `<scratchpad>/existing-archive/<ID>.json` に置く。
  3. `--candidates` を外した同じ引数に `[--existing-archive <scratchpad>/existing-archive] --out <writes と同じフォルダ>` を付けて `yt.py board archive` を実行し、`set`（`archive`）と `delete`（`items`）のバッチを得る。
- **完了した子セッションのアーカイブ**: `archive_session` が使える環境では、対象項目が ON HOLD ではなく DONE（または対象 PR・Issue が完了し残作業なし）で、作業中でも確認待ちでもないと確かめたリンク済み作業セッションだけを `archive_session` でアーカイブし、名前を報告に書く（`delete_session` は行わない）。

## 報告

ボードに載せないものと、この回で変わったことを、会話に出す。Artifact も手元の正本も使えない環境では、分類の表の内容も続けて出す。

```markdown
ボード: <URL>（TODO N 件、ON HOLD N 件、WAITING N 件）

## 今
<今日の予定（時刻順）、進行中の Issue>

## 変わったこと
<この回でボードに足した項目、列を移した項目、DONE にした項目（例: `[#12](https://claude.ai/code/artifact/<ボードの ID>#12) PR #34 のマージ` → DONE）。自分の PR の CI の失敗・approve・コメント、担当 Issue のステータス変化>
<あなたの確認を待っているもの: N 件、最も古いものは D 日前>

## AI に任せられる作業
<手順が明確で判断を含まない作業に、そのままコピペで指示できるプロンプトを添える>
- <作業内容> → 指示例: 「...」

## 取得できなかったもの
<認証エラー等で確認できなかったソース。無ければ「なし」>
```

ボードの項目を指すときは、`#<no>` に `<boardUrl>#<no>` へのリンクを付けた項番のリンクと `title` で指す（開くとボードのその項目が開く）。項番は書き出しの `no`、この回で振った項目は `board writes` が標準エラーに出す `項番:` の行にある。
