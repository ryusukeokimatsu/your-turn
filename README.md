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
  <a href="INSTALL.md#カスタマイズ拡張差し替え">カスタマイズ</a> ·
  <a href="INSTALL.md">前提・更新・外し方</a> ·
  <a href="CONTRIBUTING.md">貢献する</a> ·
  <a href="CHANGELOG.md">変更履歴</a> ·
  <a href="https://zenn.dev/ryskokmt/articles/db91969413acf9">解説記事 (Zenn)</a> ·
  <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="images/hero.png" width="100%" alt="YOUR TURN!!! のデスクトップ画面（ライト）とスマホ画面（ダーク）">
</p>

**YOUR TURN!!!** は、GitHub（PR・Issues）・Linear・Slack / Chatwork 等や動いているセッションから「人が判断すべきこと」だけを集めて並べる、自分専用の 1 枚のボード（claude.ai アーティファクト）と Claude Code Plugin（Agent Skills 11 本＋ガードレールフック）です。

使っていると、任せ方そのものが育ちます。同じ訂正を繰り返すと仕組みに変わり、任せた判断は種類ごとに数えられ、効いていないルールは計測日が来たら外す対象になります。残るのは「どこまで任せてよいか」の較正で、それが次の判断を速くします。

## 特徴

- **判断を 1 か所に集約** — セッションごとに散らばる確認を TODO に集約。おすすめ・根拠・選択肢が揃って並ぶので選ぶだけ。
- **着脱が軽く、既存設定を汚さない** — Plugin として入れるだけ。`~/.claude/CLAUDE.md` や `settings.json` の手編集は不要で、`/plugin disable your-turn` 1 つでいつでも一時停止できる。
- **初回キッティングで自分の環境に合わせる** — `/your-turn:setup` で課題管理・連絡ツール（読む範囲の調整含む）・予定・既存スキルや設計原則との共存（拡張 `extend`・差し替え `replace`）を対話設定でき、任意で会話の口調（標準のまま・明るい技術好きギャル口調・好みの口調）も選べる（[カスタマイズ詳細](INSTALL.md#カスタマイズ拡張差し替え)）。
- **止まる条件は 4 つだけ** — 不可逆な操作・外部への操作・方針決定・合意範囲外だけ止まり、draft PR 作成や push、bot レビュー対応は聞かずに進める。
- **並列作業＆肥大化しない自己改善** — 窓口セッションが Issue ごとに作業セッションを起動する。繰り返した訂正は `/your-turn:flow-retro` で仕組み化し、計測日に数字で効果が出ていなければ外すのを既定にする。
- **任せ方の較正が溜まる** — 任せた判断は種類ごとに採用率と撤回を数えられ（`flow-retro`）、繰り返しの訂正は仕組みになる。効いていない仕組みは計測して外す。
- **較正済みのルールを配れる** — 止まる条件（`stop-rules.md`）と原則（`principles`）はファイルとして持ち出せてチームの初期値にできる。個人の違いは `~/.config/your-turn/` の上書きとして重なる。

## 入れる

Claude Code Plugin として 2 コマンドで入ります。

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

入れたら、新しいセッションで **`/your-turn:setup`**（または **「さあやるぞ」**）を実行すると、使うツールと自分専用ボードの初期設定が行われます。

連携ツールはすべて任意で、GitHub だけでも連携なしでも動きます。Codex CLI・Antigravity 等での利用方法や、前提（Claude Code・`jq` 等）・更新・アンインストール手順は [INSTALL.md](INSTALL.md) を参照してください。

## 使い方

決まったコマンドを覚えなくても、普段のチャットで話しかけるだけで回せます（迷ったら `/your-turn:help` でいつでも確認できます）。

| 声かけ | 外部ツール巡回（収集） | ボード項目の更新 | 前日以前 DONE 退避・完了子セッション整理 | いつ使うか |
|---|---|---|---|---|
| **「さあやるぞ」 / 「更新して」** | ○ する | ○ する | ○ する | 朝一番や、最新状況を集めて片付けもまとめて行いたいとき |
| **「今どうなってる？」** | ○ する（読み取りのみ） | × しない | × しない | ボードもセッションも一切書き換えず、今の確認待ち・待ち状況だけ知りたいとき |
| **「整理して」** | × しない | × しない（退避のみ） | ○ する | 外部ツールの巡回は省き、終わった DONE 項目と完了子セッション（アーカイブから復元可）だけ片付けたいとき |

- **リンクや頼まれごとをそのまま貼る**: チャットにスレッドや記事・PR の URL を貼って「確認して」「メモに残して」と話しかければ、判断が要るものはボードへ、記録は Issue やメモへ振り分ける。
- **ボードで答えて「答えた」**: 選択肢を選んで `Save reply` → 窓口で「答えた」と伝える（補足なしの `Won't do` / `Already done` はボタンを押すだけで完了。保留にしたい項目は `Put on hold` で退避可能）。
- **スマホから回す**: スマホのブラウザ（`claude.ai`）や Claude アプリからボードを開いて回答できる。Mac 側で Remote Control（作業セッションの起動・確認までスマホで行うなら `claude rc` またはデスクトップアプリのリモート設定、窓口 1 つだけ繋ぐなら `claude --rc`）を有効にしておけば、外出先でもスマホから回せる。
- **設定を変える / 拡張・差し替えする / 止める / 振り返る**: 連携ツール・口調・スキル共存の変更は `/your-turn:setup`（既存の個人拡張を消さずに差分更新。手動設定の書き方は [INSTALL.md のカスタマイズ節](INSTALL.md#カスタマイズ拡張差し替え)）、一時停止は `/plugin disable your-turn`、訂正履歴からの改善案作成と計測日の効果測定は `/your-turn:flow-retro`。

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
| `flow-retro` | 繰り返した訂正から改善案を作り、計測日が来た仕組みの効果を測る |
| `pair` | 自分と別のモデル（Codex・Gemini・別 Claude モデル等）で設計・実装・レビューを分担する |
| `principles` | 要求・設計・実装の前に、場面に当たる原則だけを選んで読む |
| `writing` | 文書・PR 本文・コメントを、読む人の判断に要ることだけで書く |

## 開発と貢献

直すところも、自分の環境で育ったルールも、PR を歓迎します。育ったルールをデフォルトへ上げる PR には、測った数字（種類・件数と期間・採用率と撤回）を添えてください。出し方は [CONTRIBUTING.md](CONTRIBUTING.md) にあります。

## ライセンス

[MIT License](LICENSE)。同梱の原則の一部は [pstack](https://github.com/cursor/plugins)（MIT License）を参考にしています。詳細は [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) を参照してください。
