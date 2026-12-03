<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
    <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
  </picture>
</h1>

<p align="center">人は判断だけ。あとは Claude Code が進める 1 枚のボード。</p>

<p align="center">
  <a href="#入れる"><strong>入れる</strong></a> ·
  <a href="#使う">使い方</a> ·
  <a href="INSTALL.md">前提・更新・戻し方</a> ·
  <a href="#スキルの一覧">スキル一覧</a> ·
  <a href="https://zenn.dev/ryskokmt/articles/db91969413acf9">解説記事 (Zenn)</a>
</p>

<p align="center">
  <img src="images/hero.png" width="100%" alt="YOUR TURN!!! のデスクトップ画面（ライト）とスマホ画面（ダーク）。TODO に PR のマージ判断とライブラリの選択肢が並び、おすすめ・根拠・リスクと選べる答えのボタン、WAITING の作業中タスクが表示されている">
</p>

YOUR TURN!!! は、Linear・GitHub・Slack や動いている Claude Code のセッションから「人の番のもの」だけを集めて並べる、自分専用の 1 枚のページ（claude.ai のアーティファクト）である。TODO で選んで答えると、答えを受けた作業は AI が別のセッションで進める。

画面の項目は試し用の架空のものである。区分は TODO（人が答える）、ON HOLD（後にする）、WAITING（ほかの人や AI を待つ）、DONE（今日済んだ）の 4 つに分かれる。

## 何ができるか

- **確認を 1 か所で答える。** セッションを並べるほど確認が会話ごとに散らばる。TODO にはおすすめ・根拠・選べる答えが揃って載るので、1 枚の画面で選ぶだけでよい。
- **止まる所は 4 つだけ。** 戻せない操作・人の目や時間を使う操作・方針を決める判断・合わせた範囲を超える変更だけ止まる。draft の PR 作成、push、bot のレビュー対応は聞かずに進める。
- **作業を別のセッションに任せる。** 「さあやるぞ」と言った窓口のセッションが、始めると答えた Issue ごとに作業のセッションを立て、実装から draft PR、bot の指摘対応まで進める。
- **スマホからそのまま進める。** Mac で `claude rc`（Remote Control）を動かしておけば、スマホの Claude アプリとボードから判断を返して作業を進められる。
- **Codex・Gemini と分担する。** 同梱の `pair` スキルで、実装やレビューを別モデルに振って見落としを減らせる。
- **使いながら仕組みが育つ。** `/flow-retro` で会話の訂正を数え、繰り返した注意から `~/.claude/CLAUDE.md` の決まりやスキルを直す案が出る。
- **入れる前に差分を確認でき、綺麗に戻せる。** 変更するファイルとアンインストール手順をすべて [INSTALL.md](INSTALL.md) に明記している。

## 入れる

Claude Code に、次をそのまま頼む。`~/.claude` を変える前に差分が出る。

```text
ryusukeokimatsu/your-turn の INSTALL.md を gh で読んで、「入れるときに AI が行うこと」のとおりに入れて。~/.claude の CLAUDE.md と settings.json を変える前に、差分を見せて。
```

入れたら、新しいセッションで「さあやるぞ」と言う。初めてのときは、flow-board が自分専用のボードを作る。

前提（Claude Code・`gh`・Linear MCP 等）、変わる場所の一覧、AI が行う詳しい手順は [INSTALL.md](INSTALL.md) にある。

## 使う

- **「さあやるぞ」**: Linear、GitHub、Slack、動いているセッションの確認待ち、メモの「次にすること」を集めて、ボードの TODO と WAITING に載せる。このセッションが窓口になる。
- **ボードで答える**: 項目を開いて答えを選び、「Save reply」を押して窓口で「答えた」と伝える。「Won't do」「Already done」は補足が無ければ押すだけで DONE に移り、会話で伝えなくてよい。「Put on hold」は ON HOLD に移す。
- **会話で決まったことを残す**: 決まったことと気づきは、そのターンのうちに Issue・設計の文書・メモに残す案が出る。メモの「次にすること」は、次の「さあやるぞ」でボードに載る。
- **振り返る**: `/flow-retro` と打つ。
- **スマホから**: Mac で `claude rc` を動かしておけば、スマホの Claude アプリから続きを指示でき、ボードもスマホで開ける。

## 環境は汚れないか / 自分に合わせられるか

入れると変わるのは `~/.claude/skills/`（9 本）、`~/.claude/CLAUDE.md`（止まる所と置き場）、`~/.claude/settings.json`（フック 2 本）、メモ置き場（`~/notes`）、claude.ai の自分専用ボードだけである。会話のギャル口調（`CLAUDE.example.md` の「会話の口調（好みで）」）やメモのフォルダは、入れるときに外す・変えるよう伝えれば反映される。不要になったら [INSTALL.md](INSTALL.md#元に戻す) の手順で元に戻せる。

ここにあるのは作者の使い方を元にした形である。原則や書き方の好みは、入れたスキルを書き換えずに自分のスキルに書き、`~/.claude/CLAUDE.md` のスキルの表から呼ぶ（入れたスキルを書き換えると `gh skill update` で作者の版に戻る）。自分のスキルも、止まるときに「何を決めたいか、根拠、選べる答え、おすすめ」の形で問いを出せばボードに載る。

## 更新する

Claude Code に、次をそのまま頼む。手元の動きを変えるファイルは、更新前に差分や削除の確認が出る。

```text
ryusukeokimatsu/your-turn の INSTALL.md を gh で読んで、「更新するときに AI が行うこと」のとおりに更新して。~/.claude の CLAUDE.md・settings.json と、フック・許可のファイルを変える前に、差分を見せて。
```

詳しい手順と途中で止まったときの再開方法は [INSTALL.md](INSTALL.md#更新する) にある。

## スキルの一覧

| スキル | 用途 |
|---|---|
| flow-board | 人の番のものをボードに集め、返事を読んで進め、作業のセッションを立てる |
| flow-build | 作るものが決まった Issue 1 件を、実装から draft の PR と bot のレビューへの対応まで進める |
| flow-decide | 決める・確かめる Issue 1 件を、選択肢とおすすめを出して、決めた内容を残すまで進める |
| flow-pr-fix | 自分の PR に push したあと、bot のレビューと CI を待って直し、返信する |
| flow-pr-review | 頼まれた PR を読み、指摘を絞ってレビューの下書きを作る |
| flow-retro | `/flow-retro` で呼ぶと、繰り返した訂正を数え、いちばん安く防げる場所で守らせる案を出す |
| pair | Claude Code・Codex・Gemini で実装とレビューを分担する |
| principles | 要求・設計・実装を始める前に、場面に当たる原則を索引から選んで読む |
| writing | 文書・PR の本文・コードコメントを、読む人の判断に要ることだけで書く |

## ライセンス

[MIT License](LICENSE)。同梱の原則の一部は [pstack](https://github.com/cursor/plugins)（MIT License）を参考にしている。詳細は [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) を参照。
