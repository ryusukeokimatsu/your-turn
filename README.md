<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
    <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
  </picture>
</h1>

<p align="center">人は判断だけ。あとは Claude Code が進める 1 枚のボード。</p>

<p align="center">
  <a href="#入れる"><strong>入れる</strong></a> ·
  <a href="#使い方">使い方</a> ·
  <a href="INSTALL.md">前提・更新・戻し方</a> ·
  <a href="https://zenn.dev/ryskokmt/articles/db91969413acf9">解説記事 (Zenn)</a> ·
  <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="images/hero.png" width="100%" alt="YOUR TURN!!! のデスクトップ画面（ライト）とスマホ画面（ダーク）">
</p>

**YOUR TURN!!!** は、GitHub（PR・Issues）・Linear・Slack や動いている Claude Code のセッションから「人が判断すべきこと」だけを集めて並べる、自分専用の 1 枚のボード（claude.ai アーティファクト）と 9 本の Agent Skills です。

## 特徴

- **判断を 1 か所に集約** — セッションごとに散らばる確認を TODO に集約。おすすめ・根拠・選択肢が揃って並ぶので選ぶだけ。
- **止まる条件は 4 つだけ** — 不可逆な操作・外部への操作・方針決定・合意範囲外だけ止まり、draft PR 作成や push、bot レビュー対応は聞かずに進める。
- **並列作業＆スマホ対応** — 窓口セッションが Issue ごとに作業セッションを起動。`claude rc`（Remote Control）でスマホから判断を返して進められる。
- **使いながら仕組みが育つ** — `/flow-retro` で繰り返した訂正を数え、ルールやフックに落とす改善案を作る。

## 入れる

Claude Code にそのまま貼り付けるだけで入ります（`~/.claude` を変える前に差分が表示されます）。

```text
ryusukeokimatsu/your-turn の INSTALL.md を gh で読んで、「入れるときに AI が行うこと」のとおりに入れて。~/.claude の CLAUDE.md と settings.json を変える前に、差分を見せて。
```

入れたら、新しいセッションで **「さあやるぞ」** と言うと自分専用のボードが作られます。

前提・変更されるファイル・更新・アンインストール手順は [INSTALL.md](INSTALL.md) を参照してください。

## 使い方

- **「さあやるぞ」**: GitHub・Linear・Slack・進行中セッション・メモから判断待ちを集めてボードに並べる。
- **ボードで答える**: 選択肢を選んで `Save reply` → 窓口で「答えた」と伝える（`Won't do` / `Already done` は押すだけで完了）。
- **振り返る**: `/flow-retro` で直近の訂正を集計し、仕組みの改善案を出す。
- **カスタマイズ**: 会話の口調やメモ置き場は導入時に変更可能。独自ルールは別スキルに分けて `~/.claude/CLAUDE.md` から呼ぶと `gh skill update` で上書きされない。

## スキル一覧

| スキル | 用途 |
|---|---|
| `flow-board` | 判断待ちをボードに集約し、返事を受けて作業セッションを起動する |
| `flow-build` | 作るものが決まった Issue を、実装から draft PR・bot 対応まで進める |
| `flow-decide` | 決める・確かめる Issue の裏取りから選択肢提示・記録まで進める |
| `flow-pr-fix` | 自分の PR の bot レビューと CI を待ち、修正・返信する |
| `flow-pr-review` | レビュー依頼された PR を読み、指摘を絞って下書きを作る |
| `flow-retro` | 繰り返した訂正を集計し、ルールやフックの改善案を作る |
| `pair` | Claude Code・Codex・Gemini で実装とレビューを分担する |
| `principles` | 要求・設計・実装の前に、場面に当たる原則だけを選んで読む |
| `writing` | 文書・PR 本文・コメントを、読む人の判断に要ることだけで書く |

## ライセンス

[MIT License](LICENSE)。同梱の原則の一部は [pstack](https://github.com/cursor/plugins)（MIT License）を参考にしています。詳細は [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) を参照してください。
