<h1 align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
  <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
</picture></h1>
<p align="center"><img src="https://img.shields.io/badge/%E2%9C%93-macOS%20%2F%20Linux-brightgreen" alt="macOS / Linux"> <a href="https://github.com/ryusukeokimatsu/your-turn/releases/latest"><img src="https://img.shields.io/github/v/release/ryusukeokimatsu/your-turn" alt="Release"></a> <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a></p>

<p align="center"><strong>朝、ボードを開くと「自分が決めること」が根拠と選択肢つきで並んでいる。</strong><br><a href="README.en.md">English</a></p>

人の判断待ちを、個人用のボード 1 枚に集めるスキルです（Claude Code・Codex CLI・Antigravity 対応）。

- **ボード 1 枚にまとまる**: 課題管理・コードレビュー・連絡・予定と作業セッションの確認待ちが、根拠・選択肢・おすすめつきで並びます。
- **どの窓口からでも回る**: どのエージェントからでも同じボードを見て、集める・返事を読む・作業セッションと結果を受け渡す、を回せます。
- **記録が残り、読み返せる**: 返事・合意・自律実行の失敗が、手元の判断履歴に残ります（[活用例](docs/output-usage.md) / [実運用での判断ログ計測（Zenn）](https://zenn.dev/ryskokmt/articles/db91969413acf9)）。

<p align="center"><img src="images/hero.png" width="100%" alt="YOUR TURN!!! のボード画面"></p>

## 導入

前提環境は [docs/configuration.md](docs/configuration.md#前提環境) を参照してください。

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

Claude Code は導入後に `/your-turn:setup` を実行します。Codex CLI・Antigravity などは [別の形での導入](docs/configuration.md#別の形での導入) を参照してください。

## 文書

- [docs/daily-guide.md](docs/daily-guide.md) — 毎日の使い方
- [docs/configuration.md](docs/configuration.md) — 設定、更新・持ち出し・外し方、困ったとき
- [docs/output-usage.md](docs/output-usage.md) — 判断履歴の活用と具体例
- [docs/threat-model.md](docs/threat-model.md) — 仕組みと承認の境界
- [CONTRIBUTING.md](CONTRIBUTING.md) — 開発に参加する

## ライセンス

[MIT License](LICENSE)。取り込み元である [pstack](https://github.com/cursor/plugins) の著作権とライセンス表示は [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) に記載しています。
