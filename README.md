<h1 align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
  <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
</picture></h1>

<p align="center"><strong>朝、ボードを開くと「自分が決めること」だけが根拠と選択肢つきで並んでいる。</strong>（<a href="README.en.md">English</a>）</p>

手元の連携ツール（GitHub・Linear・Slack など）と並列の作業セッションから、人の判断待ちだけをブラウザ上の 1 枚のボードに集める Claude Code プラグインです。ボードで選択肢を選んで保存し、チャットで「答えた」と伝えると、承認した操作や作業セッションが進みます。

収集と実行は常時監視ではなく、チャットで声をかけた回ごとに進むラウンド制です。止まる条件の規則は安全の下限であり、個人設定からは緩められません。同梱フックは誤操作を防ぐガードレールであり、セキュリティのサンドボックスではありません。版番号は変更ごとに上がり、互換性の約束はまだありません。

<p align="center"><img src="images/hero.png" width="100%" alt="YOUR TURN!!! のボード画面"></p>

## 導入

前提: macOS / Linux の Claude Code。

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

インストール後は Claude Code で `/your-turn:setup` を実行します（詳細は [INSTALL.md](INSTALL.md)）。

## 文書

- [docs/daily-guide.md](docs/daily-guide.md) — 日常操作
- [INSTALL.md](INSTALL.md) — 設定・運用

## ライセンス

[MIT License](LICENSE)。原則の一部は [pstack](https://github.com/cursor/plugins)（MIT License）をもとに構成しています（[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)）。
