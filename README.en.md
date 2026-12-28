<h1 align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
  <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
</picture></h1>
<p align="center"><img src="https://img.shields.io/badge/%E2%9C%93-macOS%20%2F%20Linux-brightgreen" alt="macOS / Linux"> <a href="https://github.com/ryusukeokimatsu/your-turn/releases/latest"><img src="https://img.shields.io/github/v/release/ryusukeokimatsu/your-turn" alt="Release"></a> <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a></p>

<p align="center"><strong>Open your board in the morning to find the decisions waiting on you — each with sources and options ready to pick.</strong><br><a href="README.md">日本語</a></p>

A Claude Code plugin that gathers the decisions waiting on you onto one personal board.

- **One board**: Pending items from GitHub, Linear, Slack, your calendar, and parallel worker sessions line up with source links, options, and a recommendation.
- **One hub**: A single hub session collects items, reads your replies, and starts worker sessions.
- **A record you can reread**: Replies, agreements, and failed autonomous runs stay in your local decision history ([examples](docs/output-usage.md) / [production decision-log study on Zenn (JA)](https://zenn.dev/ryskokmt/articles/db91969413acf9)).

Each item moves through four steps:

1. **Collect**: The hub reads your connected tools and worker sessions, and writes items to TODO.
2. **Check writes**: A bundled hook checks every write to the board and blocks writes that would overwrite your unhandled replies, as well as any AI write to the reply fields.
3. **Act on replies**: Pick an option on the board and press "Send to Claude"; the hub acts on your reply or starts a worker session.
4. **Record**: Replies stay in your decision history, and `/your-turn:retro` rereads them.

Where the AI stops to ask starts from four bundled default conditions; you add to or subtract from them in `profile.md`.

<p align="center"><img src="images/hero.png" width="100%" alt="YOUR TURN!!! board view"></p>

## Install

See [docs/configuration.md](docs/configuration.md#前提環境) for prerequisites.

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

After installing, run `/your-turn:setup` in the Claude Code desktop app. It walks you through connectors, stop conditions, and the board.

## Docs

- [docs/daily-guide.en.md](docs/daily-guide.en.md) — Daily use
- [docs/configuration.md](docs/configuration.md) — Configuration, update, export & uninstall, troubleshooting (Japanese)
- [docs/output-usage.md](docs/output-usage.md) — Using your decision history & examples (Japanese)
- [docs/threat-model.md](docs/threat-model.md) — Architecture & approval boundaries (Japanese)
- [CONTRIBUTING.md](CONTRIBUTING.md) — Contributing (Japanese)

## License

[MIT License](LICENSE). Copyright and license notices for adapted [pstack](https://github.com/cursor/plugins) material are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
