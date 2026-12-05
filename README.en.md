<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
    <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
  </picture>
</h1>

<p align="center">You only make decisions. AI handles the rest on a single board.</p>

<p align="center">
  <a href="#install"><strong>Install</strong></a> ·
  <a href="#usage">Usage</a> ·
  <a href="INSTALL.en.md">Setup, Update & Uninstall</a> ·
  <a href="https://zenn.dev/ryskokmt/articles/db91969413acf9">Article (Japanese)</a> ·
  <a href="README.md">日本語</a>
</p>

<p align="center">
  <img src="images/hero.png" width="100%" alt="YOUR TURN!!! desktop light view and mobile dark view">
</p>

**YOUR TURN!!!** is a personal decision board (a claude.ai Artifact) and a Claude Code Plugin (11 Agent Skills + guardrail hooks) that collect everything waiting on your decision across GitHub (PRs & Issues), Linear, Slack / Chatwork, and active sessions. Pick an answer on the board, and AI executes the work in a separate session.

## Highlights

- **All decisions in one place** — Every TODO item shows a recommendation, verified evidence, and selectable options.
- **Zero-friction install & disable** — Installs cleanly as a Plugin without manually editing `~/.claude/CLAUDE.md` or `settings.json`. Inert until setup; pause anytime with `/plugin disable your-turn`.
- **Tailored onboarding (`/your-turn:setup`)** — Choose your issue tracker (`Linear`, `GitHub Issues`, `Jira`, `Notion`, `none`), chat tool (`Slack`, `Chatwork`, `Discord`, `Teams`, `none` + custom thread scopes), calendar, and how to extend or replace existing skills.
- **Only 4 stop rules** — AI pauses only for irreversible actions, external actions, direction decisions, and out-of-scope changes.
- **Parallel sessions & self-improving workflow** — Spawn worker sessions per Issue and run `/your-turn:flow-retro` to turn repeated corrections into structural fixes.

## Install

Install as a Claude Code Plugin in two commands:

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

Then start a new session and run **`/your-turn:setup`** (or say **"Let's start"** / **"さあやるぞ"**) to configure your tools and create your private board.

See [INSTALL.en.md](INSTALL.en.md) for Codex / Antigravity setup, prerequisites, updating, and uninstalling.

## Usage

Interact naturally in chat (run `/your-turn:help` anytime for a quick reference in English or Japanese):

- **"Let's start" / "Update board"**: Pull pending decisions onto the board and archive prior-day DONE items and completed worker sessions.
- **Paste any link or note in chat**: Drop a thread, PR, or article URL in chat ("check this", "save to notes") — decisions go onto the board while findings are routed to Issues or notes.
- **Answer on the board & say "Replied"**: Pick an option → `Save reply` → tell the coordinator "Replied" (`Won't do` and `Already done` without a note complete immediately on click; defer items anytime with `Put on hold`).
- **"What's the status?" / "Clean up board"**: Check status read-only without modifying the board, or archive finished items and completed worker sessions (restorable anytime from Archived sessions).
- **Reconfigure, pause, or reflect**: Run `/your-turn:setup` to adjust tools/scopes, `/plugin disable your-turn` to pause, or `/your-turn:flow-retro` to harden rules and hooks.

## Included Skills

> Note: Skill instructions under `skills/` are written in Japanese. Claude Code follows them regardless of your conversation language (`help` automatically replies in English or Japanese to match your chat).

| Skill | Purpose |
|---|---|
| `setup` | Interactive onboarding for connectors, reading scopes, and skill coexistence |
| `help` | Show everyday chat prompts, commands, and current config in English or Japanese |
| `flow-board` | Collect pending decisions onto the board, process replies, and spawn worker sessions |
| `flow-build` | Drive a well-defined Issue from implementation to draft PR and bot review fixes |
| `flow-decide` | Investigate a decision Issue, present options with a recommendation, and record the outcome |
| `flow-pr-fix` | Wait for CI and bot reviews on your PR, fix issues, and reply to threads |
| `flow-pr-review` | Review someone else's PR and draft focused comments |
| `flow-retro` | Tally repeated corrections and propose the cheapest structural fix |
| `pair` | Split design, implementation, and review across different models (Codex, Gemini, separate Claude models) |
| `principles` | Load only the relevant engineering principles before design or coding |
| `writing` | Keep docs, PR descriptions, and comments concise and decision-focused |

## License

[MIT License](LICENSE). Selected principles are adapted from [pstack](https://github.com/cursor/plugins) (MIT License). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
