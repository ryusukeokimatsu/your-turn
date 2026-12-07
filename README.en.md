<h1 align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
  <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
</picture></h1>
<p align="center"><img src="https://img.shields.io/badge/%E2%9C%93-macOS-brightgreen" alt="macOS"> <a href="https://github.com/ryusukeokimatsu/your-turn/releases/latest"><img src="https://img.shields.io/github/v/release/ryusukeokimatsu/your-turn" alt="Release"></a> <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a></p>

<p align="center"><strong>Open your board in the morning to find only the decisions waiting on you — each with sources and options ready to pick.</strong><br><a href="README.md">日本語</a></p>

YOUR TURN!!! is a Claude Code plugin that gathers pending human decisions from parallel worker sessions and connected tools such as GitHub, Linear, and Slack onto one browser board. It performs "decision aggregation". You pick an option on the board, save your reply, and tell the chat "Replied" to run approved actions or dispatch worker sessions.

Adoptions and later reversals of recommendations are tallied, and the stop conditions and skills keep being revised, so the judgment of what to delegate and where to stop grows. Production measurements are summarized in the [2026-12-03 write-up](https://zenn.dev/ryskokmt/articles/db91969413acf9).

<p align="center"><img src="images/hero.png" width="100%" alt="YOUR TURN!!! board view"></p>

## Install

Prerequisite: Claude Code on macOS / Linux.

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

After installing, run `/your-turn:setup` in the Claude Code desktop app.

The decision board and parallel worker sessions run in desktop app sessions.

To also operate it from your phone, see [Operating from Your Phone](docs/daily-guide.en.md#tips-operating-from-your-phone).

## Docs

- [docs/daily-guide.en.md](docs/daily-guide.en.md) — One-Page Guide: Daily use
- [docs/configuration.en.md](docs/configuration.en.md) — Reference Guide: Configuration
- [docs/troubleshooting.en.md](docs/troubleshooting.en.md) — Reference Guide: Troubleshooting
- [docs/team-rollout.en.md](docs/team-rollout.en.md) — Reference Guide: Team rollout
- [docs/uninstall.en.md](docs/uninstall.en.md) — Reference Guide: Update, export & uninstall
- [docs/faq.en.md](docs/faq.en.md) — Reference Guide: FAQ
- [docs/internals.en.md](docs/internals.en.md) — Detail Guide: Internals
- [docs/output-formats.en.md](docs/output-formats.en.md) — Detail Guide: Output formats
- [docs/lifecycle.en.md](docs/lifecycle.en.md) — Detail Guide: Item lifecycle
- [docs/skills.en.md](docs/skills.en.md) — Skills: Bundled skills & roles

## License

Licensed under the [MIT License](LICENSE). Copyright and license notices for adapted [pstack](https://github.com/cursor/plugins) material are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
