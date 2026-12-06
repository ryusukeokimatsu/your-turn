<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
    <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
  </picture>
</h1>

<p align="center">GitHub・Linear・Slack と作業セッションから「人が決めること」だけを 1 枚のボードに集め、任せ方を育てて配る Claude Code Plugin（<a href="README.en.md">English</a>）。</p>

<p align="center">
  <img src="images/hero.png" width="100%" alt="YOUR TURN!!! のデスクトップ画面（ライト）とスマホ画面（ダーク）">
</p>

<a id="特徴"></a>
## 誰の何が変わるか

- **個人開発者・IC**: 複数セッションや外部ツールに散らばる確認待ちが、根拠・選択肢・推奨つきの 1 枚のボードに集まり、選ぶだけで別セッションが作業を進める。
- **チームリード**: リポジトリの `.your-turn/` にチームの停止条件（安全の下限）と設計・実装の原則を置いて `git` で配り、メンバーの運用で育ったルールを計測値つきの PR で回収できる。
- **管理職（エンジニアによる初期設定補助つき）**: 初期設定さえ済めば、日常はブラウザまたはスマホでボードの選択肢に答えてチャットで「答えた」と伝えるだけで承認と状況確認が回り、ターミナル操作を日常に要求しない。

<a id="入れる"></a>
## 最短の始め方（3 手順）

**前提**: **Claude Code**（デスクトップアプリ推奨。別セッション起動と claude.ai Artifact を使用）および `jq`・`perl`・`shasum`・`python3`。外部ツール連携（`gh`、Linear / Slack / Calendar MCP）はすべて任意です。

1. **Plugin を入れる**:
   ```bash
   claude plugin marketplace add ryusukeokimatsu/your-turn
   claude plugin install your-turn@your-turn
   ```
2. **初期設定と自己点検を完了する**: 新しいセッションで **`/your-turn:setup`** を実行し、自動検出された既定値のまま進めて自己点検に `[NG]` が無いことを確認する（ボード利用時は全項目 `[OK]`、Artifact を使わない会話出力モードでは `boardUrl` のみ `[WARN]`）。
3. **集めて答える**: チャットで **「さあやるぞ」** と伝えて判断待ちを集め、ボードで選択肢を選んで **`Save reply`** を押し、チャットで **「答えた」** と伝える（補足なしの `Won't do` / `Already done` は押すだけで完了）。

**詳細への案内**: [INSTALL.md](INSTALL.md)（導入・自己点検対処・個人設定・チーム配布手順） · [CONTRIBUTING.md](CONTRIBUTING.md)（貢献・ルールの卒業） · [CHANGELOG.md](CHANGELOG.md)（変更履歴） · [実測記事 (Zenn)](https://zenn.dev/ryskokmt/articles/db91969413acf9)

## Before / After

| 場面 | 導入前 | 導入後（YOUR TURN!!!） |
|---|---|---|
| **判断待ちの把握** | GitHub PR・Issue・Slack・複数の Claude Code セッションを開き直して自分の番を探す | 1 枚のボードの `TODO` に、推奨・検証済みの原典リンク・選択肢が揃って並ぶ |
| **AI への委譲境界** | 毎回どこまで任せるかをプロンプトで書き直すか、確認が多すぎて手が止まる | 止まる条件（不可逆・外部露出・方針決定・範囲外＋チーム／個人の追加条件）だけ止まり、draft PR 作成や bot 指摘修正は自動で進む |
| **訂正の蓄積と剪定** | 同じ注意を繰り返すか、`CLAUDE.md` に文を足し続けて肥大化する | 繰り返す訂正を `/your-turn:flow-retro` で仕組みに変え、採用率・撤回率を数えて効果のないルールは計測日に外す |
| **チームへの展開** | 個人のプロンプト資産が属人化し、配っても安全の下限を揃えられない | `.your-turn/stop-rules.md`（追加の停止下限）と `.your-turn/principles/` をリポジトリで共有し、個人設定はその上に重ねる |

## 育つループ

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/loop-ja-dark.svg">
    <img src="images/loop-ja-light.svg" width="100%" alt="集める → 判断する → 実行する → 測って仕組みが残る の循環図">
  </picture>
</p>

実運用での採用率やコンテキスト計測の実測値は [解説記事 (Zenn)](https://zenn.dev/ryskokmt/articles/db91969413acf9) で公開しています。

## 導入前の確認事項（データの置き場・制約・出口）

- **データはどこに置かれるか**: ボードの項目・返信履歴・アーカイブは利用者本人の **`claude.ai` Artifact DB** 内に保存されます（共有ボードではなく個人専用）。設定と個人ルールは手元の `~/.config/your-turn/`（`config.json`・`profile.md`）、チーム初期値はリポジトリの `.your-turn/` にプレーンな JSON / Markdown として置かれ、課題や PR の正本は GitHub・Linear・Slack 等の元の発生源にあります。
- **Claude 専用か**: はい。ボード画面（claude.ai Artifact）、並列セッション起動、Plugin フックは **Claude Code 専用**の設計です（Agent Skills 単体を Codex CLI や Antigravity から参照する手順のみ [INSTALL.md](INSTALL.md) に記載しています）。
- **やめるときに何が残るか**: `/plugin disable your-turn` 1 つでいつでも一時停止できます。アンインストールしても、育てたルールと設定（`~/.config/your-turn/profile.md` やリポジトリの `.your-turn/`）は通常の Markdown ファイルとして手元に残り、`claude.ai` 上の個人ボード Artifact は利用者が `claude.ai` 上で削除するまで保持されます。GitHub・Linear・Slack 等の外部ツール側には Plugin 固有の設定や常駐状態を残しません（運用中に作成した PR・コメント・Issue 更新などの通常の作業成果物はそのまま元の発生源に残ります。手順は [INSTALL.md](INSTALL.md#一時停止アンインストール)）。

<a id="使い方"></a>
## 日常の使い方

コマンドを覚えなくてもチャットでの声かけだけで回せます（現在の設定確認やヘルプ表示は `/your-turn:help`）。

| 声かけ | 外部ツール巡回（収集） | ボード項目の更新 | 前日以前 DONE 退避・完了子セッション整理 | いつ使うか |
|---|---|---|---|---|
| **「さあやるぞ」 / 「更新して」** | ○ する | ○ する | ○ する | 朝一番や、最新状況の収集と片付けをまとめて行うとき |
| **「今どうなってる？」** | ○ する（読み取りのみ） | × しない | × しない | ボードもセッションも書き換えず、確認待ち・待ち状況だけ知りたいとき |
| **「整理して」** | × しない | × しない（退避のみ） | ○ する | 外部巡回は省き、終わった DONE 項目と完了子セッション（復元可）だけ片付けるとき |

- **URL や頼まれごとを貼る**: スレッド・PR・記事の URL を貼って「確認して」「メモに残して」と伝えれば、判断が要るものはボードへ、記録は Issue やメモへ振り分ける。
- **スマホから回す**: スマホの `claude.ai` や Claude アプリからボードに回答でき、Mac 側で Remote Control（`claude rc` / `claude --rc`）を有効にすれば外出先からも進められる。
- **振り返りと設定変更**: 訂正履歴からの改善案作成と計測日の効果測定は `/your-turn:flow-retro`、設定の差分変更は `/your-turn:setup`。

<a id="スキル一覧"></a>
## 同梱スキル（11 本）

| スキル | 用途 |
|---|---|
| `setup` | 既定値つきの初回キッティング・差分更新と自己点検（`self-check.sh`） |
| `help` | 日常の声かけ・コマンド一覧と現在の設定状況（日・英）を表示する |
| `flow-board` | 判断待ちをボードに集約し、返事を受けて作業セッションを起動する |
| `flow-build` | 作るものが決まった Issue を、実装から draft PR・bot 対応まで進める |
| `flow-decide` | 決める・確かめる Issue の裏取りから選択肢提示・記録まで進める |
| `flow-pr-fix` | 自分の PR の bot レビューと CI を待ち、修正・返信する |
| `flow-pr-review` | レビュー依頼された PR を読み、指摘を絞って下書きを作る |
| `flow-retro` | 繰り返した訂正から改善案を作り、採用率・撤回率と計測日の効果を測る |
| `pair` | 自分と別のモデル（Codex・Gemini・別 Claude モデル）で設計・実装・レビューを分担する |
| `principles` | 要求・設計・実装の前に、場面に当たる原則（同梱＋`.your-turn/principles/`）だけを選んで読む |
| `writing` | 文書・PR 本文・コメントを、読む人の判断に要ることだけで書く |

## 開発と貢献

不具合修正も、運用で育ったルール（チーム `.your-turn/` を経て公開デフォルトへ還元する提案）も PR を歓迎します。手順と添える計測値は [CONTRIBUTING.md](CONTRIBUTING.md) を参照してください。

## ライセンス

[MIT License](LICENSE)。同梱の原則の一部は [pstack](https://github.com/cursor/plugins)（MIT License）を参考にしています。詳細は [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) を参照してください。
