<h1 align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
  <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
</picture></h1>
<p align="center"><img src="https://img.shields.io/badge/%E2%9C%93-macOS%20%2F%20Linux-brightgreen" alt="macOS / Linux"> <a href="https://github.com/ryusukeokimatsu/your-turn/releases/latest"><img src="https://img.shields.io/github/v/release/ryusukeokimatsu/your-turn" alt="Release"></a> <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a></p>

<p align="center"><strong>Open your board in the morning to find the decisions waiting on you — each with sources and options ready to pick.</strong><br><a href="README.md">日本語</a></p>

YOUR TURN!!! is a Claude Code plugin that gathers your pending decisions from parallel worker sessions and connected tools such as GitHub, Linear, and Slack onto one personal browser board. It performs "decision aggregation". You pick an option on the board, save your reply, and press "Send to Claude" on the board (or tell the chat "Replied") ; Claude then reads your saved replies and runs approved actions or dispatches worker sessions (the saved reply is the approval; the button only signals Claude to start reading).

Adoptions, deferrals, and later reversals of recommendations are tallied, and the collection rules, stop conditions, and skills keep being revised, so the judgment of what to delegate and where to stop grows. Production measurements are summarized in [this write-up](https://zenn.dev/ryskokmt/articles/db91969413acf9).

<p align="center"><img src="images/hero.png" width="100%" alt="YOUR TURN!!! board view"></p>

## Install

Prerequisites: Claude Code on macOS / Linux, `python3`, and `gh` (after `gh auth login`) plus `git` if you use GitHub.

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

After installing, run `/your-turn:setup` in the Claude Code desktop app. Setup asks a few questions, creates `~/.config/your-turn/config.json` and `profile.md`, creates your board, and shows its URL (bookmark it). The stop gate that holds merges and external posts does not work until setup creates `~/.config/your-turn/config.json`. To pin a release version, see "版を固定して入れる" (pinning a version) in [docs/configuration.md](docs/configuration.md#版を固定して入れる).

The decision board and parallel worker sessions run in desktop app sessions.

To also operate it from your phone, see [Operating from Your Phone](docs/daily-guide.en.md#tips-operating-from-your-phone).

## Docs

- [docs/daily-guide.en.md](docs/daily-guide.en.md) — Daily use
- [docs/configuration.md](docs/configuration.md) — Configuration (Japanese)
- [docs/faq.md](docs/faq.md) — FAQ & troubleshooting (Japanese)
- [docs/uninstall.md](docs/uninstall.md) — Update, export & uninstall (Japanese)
- [docs/output-usage.md](docs/output-usage.md) — Using your decision history (Japanese)
- [docs/threat-model.md](docs/threat-model.md) — How it works & approval boundaries (Japanese)
- [docs/lifecycle.md](docs/lifecycle.md) — Item lifecycle (Japanese)
- [docs/skills.md](docs/skills.md) — Bundled skills (Japanese)
- [CONTRIBUTING.md](CONTRIBUTING.md) — Contributing (Japanese)

## License

Licensed under the [MIT License](LICENSE). Copyright and license notices for adapted [pstack](https://github.com/cursor/plugins) material are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
