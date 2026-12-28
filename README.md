<h1 align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
  <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
</picture></h1>
<p align="center"><img src="https://img.shields.io/badge/%E2%9C%93-macOS%20%2F%20Linux-brightgreen" alt="macOS / Linux"> <a href="https://github.com/ryusukeokimatsu/your-turn/releases/latest"><img src="https://img.shields.io/github/v/release/ryusukeokimatsu/your-turn" alt="Release"></a> <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a></p>

<p align="center"><strong>朝、ボードを開くと「自分が決めること」が根拠と選択肢つきで並んでいる。</strong><br><a href="README.en.md">English</a></p>

GitHub・Linear・Slack・予定表などの連携ツールと並列の作業セッションから、人間の判断待ちを個人用ボード 1 枚に集める Claude Code プラグインです。窓口のセッション 1 つが、集めること・返事を読むこと・作業セッションを立てることを受け持ちます。原典リンク・推奨案・送信前の下書き全文を見て選択肢を保存し、「Send to Claude」を押す（またはチャットで「答えた」と送る）と、保存済みの返事に基づいて承認操作や作業セッションが進みます。どこで止まって聞くかは、同梱の 4 条件を既定に、利用者が `profile.md` で足し引きします。

日々の返事や合意、自律実行の失敗は手元の判断履歴に残り、あとで読み返せます。人が直した返事と失敗を読み返して、繰り返す失敗はガードレールにし、効いたルールはリポジトリやチームへ広げ、不要になった制約は外し、任せる範囲は失敗を検出できる領域から人が広げます（[判断履歴の活用例](docs/output-usage.md) / [実運用での判断ログ計測（Zenn）](https://zenn.dev/ryskokmt/articles/db91969413acf9)）。

<p align="center"><img src="images/hero.png" width="100%" alt="YOUR TURN!!! のボード画面"></p>

## 導入

前提環境は [docs/configuration.md](docs/configuration.md#前提環境) を参照してください。

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

導入後は Claude Code デスクトップアプリで `/your-turn:setup` を実行し、連携ツール・人間が判断する境界（`~/.your-turn/config/config.json`・`profile.md`）とボード URL を作成します（版固定は [docs/configuration.md](docs/configuration.md#版を固定して入れる)、スマートフォンからの操作は [docs/daily-guide.md](docs/daily-guide.md#tipsスマホから操作するとき)）。

## 文書

- [docs/daily-guide.md](docs/daily-guide.md) — 毎日の使い方
- [docs/configuration.md](docs/configuration.md) — 設定
- [docs/faq.md](docs/faq.md) — よくある質問とトラブル対処
- [docs/uninstall.md](docs/uninstall.md) — 更新・持ち出し・外し方
- [docs/output-usage.md](docs/output-usage.md) — 判断履歴の活用と具体例
- [docs/threat-model.md](docs/threat-model.md) — 仕組みと承認の境界
- [docs/lifecycle.md](docs/lifecycle.md) — 1 件のライフサイクル
- [docs/skills.md](docs/skills.md) — スキル一覧
- [CONTRIBUTING.md](CONTRIBUTING.md) — 開発に参加する

## ライセンス

[MIT License](LICENSE)。取り込み元である [pstack](https://github.com/cursor/plugins) の著作権とライセンス表示は [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) に記載しています。
