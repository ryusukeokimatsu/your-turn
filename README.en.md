<h1 align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
  <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
</picture></h1>
<p align="center"><img src="https://img.shields.io/badge/%E2%9C%93-macOS%20%2F%20Linux-brightgreen" alt="macOS / Linux"> <a href="https://github.com/ryusukeokimatsu/your-turn/releases/latest"><img src="https://img.shields.io/github/v/release/ryusukeokimatsu/your-turn" alt="Release"></a> <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a></p>

<p align="center"><strong>Open your board in the morning to find the decisions waiting on you — each with sources and options ready to pick.</strong><br><a href="README.md">日本語</a></p>

YOUR TURN!!! is a Claude Code plugin that gathers pending human decisions from connected tools (GitHub, Linear, Slack, calendar, etc.) and parallel worker sessions onto one personal board. A single hub session collects the items, reads your replies, and dispatches worker sessions. Review the linked sources, recommendation, and full outgoing draft, save your choice, and press "Send to Claude" (or send "Replied" in chat) to run approved actions or dispatch worker sessions from your saved reply. Where the AI stops to ask starts from four bundled default conditions, and you add to or subtract from them in `profile.md`.

Daily replies, agreements, and failed autonomous runs stay in your local decision history so you can reread them later. Reread the replies you corrected and the failures to turn recurring failures into guardrails, spread effective rules across repositories or teams, retire constraints you no longer need, and widen what you hand to AI starting from areas where failures can be detected ([Decision History Examples](docs/output-usage.md) / [Production Decision-Log Study on Zenn (JA)](https://zenn.dev/ryskokmt/articles/db91969413acf9)).

<p align="center"><img src="images/hero.png" width="100%" alt="YOUR TURN!!! board view"></p>

## Install

See [docs/configuration.md](docs/configuration.md#前提環境) for prerequisites.

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

After installing, run `/your-turn:setup` in the Claude Code desktop app to configure your connectors, human decision boundary (`~/.your-turn/config/config.json`, `profile.md`), and board URL (version pinning: [docs/configuration.md](docs/configuration.md#版を固定して入れる); mobile use: [docs/daily-guide.en.md](docs/daily-guide.en.md#tips-operating-from-your-phone)).

## Docs

- [docs/daily-guide.en.md](docs/daily-guide.en.md) — Daily use
- [docs/configuration.md](docs/configuration.md) — Configuration (Japanese)
- [docs/faq.md](docs/faq.md) — FAQ & troubleshooting (Japanese)
- [docs/uninstall.md](docs/uninstall.md) — Update, export & uninstall (Japanese)
- [docs/output-usage.md](docs/output-usage.md) — Using your decision history & examples (Japanese)
- [docs/threat-model.md](docs/threat-model.md) — Architecture & approval boundaries (Japanese)
- [docs/lifecycle.md](docs/lifecycle.md) — Item lifecycle (Japanese)
- [docs/skills.md](docs/skills.md) — Bundled skills (Japanese)
- [CONTRIBUTING.md](CONTRIBUTING.md) — Contributing (Japanese)

## License

[MIT License](LICENSE). Copyright and license notices for adapted [pstack](https://github.com/cursor/plugins) material are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
