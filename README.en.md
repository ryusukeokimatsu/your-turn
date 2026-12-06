<h1 align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
  <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
</picture></h1>

<p align="center"><strong>Open your board in the morning to find only the decisions waiting on you — each with sources and options ready to pick.</strong> (<a href="README.md">日本語</a>)</p>

YOUR TURN!!! is a Claude Code plugin that gathers pending human decisions from your connected tools (such as GitHub, Linear, and Slack) and parallel worker sessions onto one browser board. You pick an option on the board, save your reply, and tell the chat "Replied" to run approved actions or dispatch worker sessions.

Collection and execution run in explicit chat rounds rather than background polling. Stop rules form a safety floor that personal settings cannot relax. Bundled hooks act as guardrails against accidental execution, not a security sandbox. Version numbers advance on every change with no backward-compatibility guarantee yet.

<p align="center"><img src="images/hero.png" width="100%" alt="YOUR TURN!!! board view"></p>

## Install

Prerequisite: Claude Code on macOS / Linux.

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

Run `/your-turn:setup` in Claude Code after installing (details in [INSTALL.en.md](INSTALL.en.md)).

## Docs

- [docs/daily-guide.en.md](docs/daily-guide.en.md) — Daily use
- [INSTALL.en.md](INSTALL.en.md) — Setup & operations

## License

[MIT License](LICENSE). Selected principles are adapted from [pstack](https://github.com/cursor/plugins) (MIT License; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).
