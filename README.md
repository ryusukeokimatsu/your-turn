<h1 align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
  <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
</picture></h1>
<p align="center"><img src="https://img.shields.io/badge/%E2%9C%93-macOS%20%2F%20Linux-brightgreen" alt="macOS / Linux"> <a href="https://github.com/ryusukeokimatsu/your-turn/releases/latest"><img src="https://img.shields.io/github/v/release/ryusukeokimatsu/your-turn" alt="Release"></a> <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a></p>

<p align="center"><strong>朝、ボードを開くと「自分が決めること」が根拠と選択肢つきで並んでいる。</strong><br><a href="README.en.md">English</a></p>

GitHub・Linear・Slack などの手元の連携ツールと並列の作業セッションから、自分の判断待ちをブラウザ上の個人用ボード 1 枚に集める、「判断の集約」を行う Claude Code プラグインです。ボードで選択肢を選んで保存し、ボードの「Send to Claude」ボタンを押す（またはチャットで「答えた」と伝える）と、保存した返事を Claude が読み、承認した操作や作業セッションを進めます（承認の根拠はボードに保存した返事で、ボタンは読み始めの合図です）。

推奨の採用・見送り・撤回が集計され、収集条件・止める条件・スキルが見直されていくことで、「何を任せ、どこで止めるかの判断」が育ちます。実運用での計測結果を[記事](https://zenn.dev/ryskokmt/articles/db91969413acf9)にまとめています。

<p align="center"><img src="images/hero.png" width="100%" alt="YOUR TURN!!! のボード画面"></p>

## 導入

前提: macOS / Linux の Claude Code、`python3`、`gh auth login` 済みの `gh` と `git`（GitHub を使う場合）。

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

インストール後は Claude Code のデスクトップアプリで `/your-turn:setup` を実行します。setup が設定を聞いて `~/.config/your-turn/config.json` と `profile.md` を作り、ボードを作ってその URL を出します（ブックマークしておきます）。setup が `config.json` を作るまで、マージや外部投稿を止める停止ゲートは働きません。版を固定して入れるときは [docs/configuration.md](docs/configuration.md) の「版を固定して入れる」を参照してください。

判断待ちのボードと並列の作業セッションは、デスクトップアプリのセッションで動きます。

スマホからも操作したい場合は、[スマホから操作するとき](docs/daily-guide.md#tipsスマホから操作するとき)を参照してください。

## 文書

- [docs/daily-guide.md](docs/daily-guide.md) — 毎日の使い方
- [docs/configuration.md](docs/configuration.md) — 設定
- [docs/faq.md](docs/faq.md) — よくある質問とトラブル対処
- [docs/uninstall.md](docs/uninstall.md) — 更新・持ち出し・外し方
- [docs/output-usage.md](docs/output-usage.md) — 判断履歴の活用
- [docs/threat-model.md](docs/threat-model.md) — 仕組みと承認の境界
- [docs/lifecycle.md](docs/lifecycle.md) — 1 件のライフサイクル
- [docs/skills.md](docs/skills.md) — スキル一覧
- [CONTRIBUTING.md](CONTRIBUTING.md) — 開発に参加する

## ライセンス

[MIT License](LICENSE)です。[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) に取り込み元である [pstack](https://github.com/cursor/plugins) の著作権とライセンス表示を記載しています。
