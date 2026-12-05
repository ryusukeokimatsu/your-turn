<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
    <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
  </picture>
</h1>

<p align="center">人は判断だけ。あとは AI が進める 1 枚のボード。</p>

<p align="center">
  <a href="#入れる"><strong>入れる</strong></a> ·
  <a href="#使い方">使い方</a> ·
  <a href="INSTALL.md">前提・更新・外し方</a> ·
  <a href="https://zenn.dev/ryskokmt/articles/db91969413acf9">解説記事 (Zenn)</a> ·
  <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="images/hero.png" width="100%" alt="YOUR TURN!!! のデスクトップ画面（ライト）とスマホ画面（ダーク）">
</p>

**YOUR TURN!!!** は、GitHub（PR・Issues）・Linear・Slack / Chatwork 等や動いているセッションから「人が判断すべきこと」だけを集めて並べる、自分専用の 1 枚のボード（claude.ai アーティファクト）と Claude Code Plugin（Agent Skills 11 本＋ガードレールフック）です。

## 特徴

- **判断を 1 か所に集約** — セッションごとに散らばる確認を TODO に集約。おすすめ・根拠・選択肢が揃って並ぶので選ぶだけ。
- **着脱が軽く、既存設定を汚さない** — Plugin として入れるだけ。`~/.claude/CLAUDE.md` や `settings.json` の手動編集は不要で、入れた直後は無動作、不要時は `/plugin disable your-turn` 1 つで止められる。
- **初回キッティングで自分の環境に合わせる** — `/your-turn:setup` でタスク管理（Linear / GitHub Issues / Jira / Notion / なし）、連絡（Slack / Chatwork / Discord / Teams / なし、読む範囲の足し引き）、予定、既存スキルとの共存（拡張・差し替え）を設定できる。
- **止まる条件は 4 つだけ** — 不可逆な操作・外部への操作・方針決定・合意範囲外だけ止まり、draft PR 作成や push、bot レビュー対応は聞かずに進める。
- **並列作業＆自己改善** — 窓口セッションが Issue ごとに作業セッションを起動し、`/your-turn:flow-retro` で繰り返した訂正からルールやフックの改善案を作る。

## 入れる

Claude Code Plugin として 2 コマンドで入ります。

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

入れたら、新しいセッションで **`/your-turn:setup`**（または **「さあやるぞ」**）を実行すると、使うツールと自分専用ボードの初期設定が行われます。

Codex CLI・Antigravity 等での利用方法や、前提・更新・アンインストール手順は [INSTALL.md](INSTALL.md) を参照してください。

## 使い方

決まったコマンドを覚えなくても、普段のチャットで話しかけるだけで回せます（迷ったら `/your-turn:help` でいつでも確認できます）。

- **「さあやるぞ」 / 「更新して」**: 設定したタスク管理・連絡ツール・進行中セッション・メモから判断待ちを集めてボードを最新化する（前日以前の DONE の退避と、完了済み子セッションのアーカイブも行う）。
- **リンクや頼まれごとをそのまま貼る**: チャットにスレッドや記事・PR の URL を貼って「確認して」「メモに残して」と話しかければ、判断が要るものはボードへ、記録は Issue やメモへ振り分ける。
- **ボードで答えて「答えた」**: 選択肢を選んで `Save reply` → 窓口で「答えた」と伝える（補足なしの `Won't do` / `Already done` はボタンを押すだけで完了。保留にしたい項目は `Put on hold` で退避可能）。
- **「今どうなってる？」 / 「整理して」**: 書き換えずに状況だけ聞くときは「今どうなってる？」、完了項目や終わった子セッション（アーカイブから復元可）を片付けるときは「整理して」。
- **設定を変える / 止める / 振り返る**: 連携ツールや読む範囲の変更は `/your-turn:setup`、一時停止は `/plugin disable your-turn`、訂正履歴からの改善案作成は `/your-turn:flow-retro`。

## スキル一覧

| スキル | 用途 |
|---|---|
| `setup` | 初回キッティングと連携ツール・読む範囲・既存スキル共存の設定 |
| `help` | 使える声かけ・コマンド一覧と現在の設定状況を日本語／英語で表示する |
| `flow-board` | 判断待ちをボードに集約し、返事を受けて作業セッションを起動する |
| `flow-build` | 作るものが決まった Issue を、実装から draft PR・bot 対応まで進める |
| `flow-decide` | 決める・確かめる Issue の裏取りから選択肢提示・記録まで進める |
| `flow-pr-fix` | 自分の PR の bot レビューと CI を待ち、修正・返信する |
| `flow-pr-review` | レビュー依頼された PR を読み、指摘を絞って下書きを作る |
| `flow-retro` | 繰り返した訂正を集計し、ルールやフックの改善案を作る |
| `pair` | 自分と別のモデル（Codex・Gemini・別 Claude モデル等）で設計・実装・レビューを分担する |
| `principles` | 要求・設計・実装の前に、場面に当たる原則だけを選んで読む |
| `writing` | 文書・PR 本文・コメントを、読む人の判断に要ることだけで書く |

## ライセンス

[MIT License](LICENSE)。同梱の原則の一部は [pstack](https://github.com/cursor/plugins)（MIT License）を参考にしています。詳細は [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) を参照してください。
