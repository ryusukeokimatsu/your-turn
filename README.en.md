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
  <a href="INSTALL.en.md#customizing-extending-and-replacing">Customize</a> ·
  <a href="INSTALL.en.md">Setup, Update & Uninstall</a> ·
  <a href="CONTRIBUTING.md">Contributing</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="https://zenn.dev/ryskokmt/articles/db91969413acf9">Article (Japanese)</a> ·
  <a href="README.md">日本語</a>
</p>

<p align="center">
  <img src="images/hero.png" width="100%" alt="YOUR TURN!!! desktop light view and mobile dark view">
</p>

**YOUR TURN!!!** is a personal decision board (a claude.ai Artifact) and a Claude Code Plugin (11 Agent Skills + guardrail hooks) that collect everything waiting on your decision across GitHub (PRs & Issues), Linear, Slack / Chatwork, and active sessions. Pick an answer on the board, and AI executes the work in a separate session.

As you use it, how you delegate grows with you. Repeated corrections turn into mechanisms, delegated decisions are tallied by category, and rules that show no effect default to removal at their check date. What remains is a calibrated boundary for what to delegate — making your next decision faster.

## Highlights

- **All decisions in one place** — Every TODO item shows a recommendation, verified evidence, and selectable options.
- **Zero-friction install & disable** — Installs cleanly as a Plugin without manually editing `~/.claude/CLAUDE.md` or `settings.json`; pause anytime with `/plugin disable your-turn`.
- **Tailored onboarding (`/your-turn:setup`)** — Configure your issue tracker, chat tool (with custom thread scopes), calendar, and how to extend or replace bundled skills and principles, with an optional choice for conversation tone (standard prose by default, or switch to an upbeat tech-savvy gal tone or custom persona) ([customization guide](INSTALL.en.md#customizing-extending-and-replacing)).
- **Only 4 stop rules** — AI pauses only for irreversible actions, external actions, direction decisions, and out-of-scope changes.
- **Parallel sessions & self-pruning workflow** — Spawn worker sessions per Issue and run `/your-turn:flow-retro` to turn repeated corrections into structural fixes that default to removal if metrics show no improvement by their check date.
- **Delegation calibration compounds** — Delegated decisions are tallied by category for adoption and reversals (`flow-retro`), repeated corrections become mechanisms, and mechanisms without measured impact are removed.
- **Shareable baseline rules** — Stop rules (`stop-rules.md`) and engineering principles (`principles`) live as portable files that can serve as a team baseline, while personal differences layer on top in `~/.config/your-turn/`.

## Install

Install as a Claude Code Plugin in two commands:

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

Then start a new session and run **`/your-turn:setup`** (or say **"Let's start"** / **"さあやるぞ"**) to configure your tools and create your private board.

All external connectors are optional — YOUR TURN!!! works with GitHub alone or with no connectors at all. See [INSTALL.en.md](INSTALL.en.md) for prerequisites (Claude Code, `jq`, etc.), Codex / Antigravity setup, updating, and uninstalling.

## Usage

Interact naturally in chat (run `/your-turn:help` anytime for a quick reference in English or Japanese):

| Prompt | Scan external tools | Update board items | Archive prior-day DONE & finished sessions | When to use |
|---|---|---|---|---|
| **"Let's start" / "Update board"** | Yes | Yes | Yes | Start of the day, or whenever you want a full refresh + cleanup |
| **"What's the status?"** | Yes (read-only) | No | No | Inspect pending decisions and blockers without touching the board or sessions |
| **"Clean up board"** | No | No (archive only) | Yes | Archive finished DONE items and completed worker sessions (restorable anytime) without re-scanning external tools |

- **Paste any link or note in chat**: Drop a thread, PR, or article URL in chat ("check this", "save to notes") — decisions go onto the board while findings are routed to Issues or notes.
- **Answer on the board & say "Replied"**: Pick an option → `Save reply` → tell the coordinator "Replied" (`Won't do` and `Already done` without a note complete immediately on click; defer items anytime with `Put on hold`).
- **Drive from your phone**: Open and answer the board from `claude.ai` or the Claude app on your phone. With Remote Control running on your Mac (`claude rc` or Desktop remote settings to also spawn and inspect worker sessions from mobile, or `claude --rc` for a single session), you can steer your workflow on the go.
- **Reconfigure, customize, pause, or reflect**: Run `/your-turn:setup` to adjust tools, tone, or skill coexistence without overwriting your custom extensions (see [Customizing in INSTALL.en.md](INSTALL.en.md#customizing-extending-and-replacing) for manual config), `/plugin disable your-turn` to pause, or `/your-turn:flow-retro` to evaluate due measurement items and harden rules/hooks.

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
| `flow-retro` | Tally repeated corrections, propose structural fixes, and evaluate due measurement items |
| `pair` | Split design, implementation, and review across different models (Codex, Gemini, separate Claude models) |
| `principles` | Load only the relevant engineering principles before design or coding |
| `writing` | Keep docs, PR descriptions, and comments concise and decision-focused |

## Contributing

Pull requests are welcome — both bug fixes and rules that have grown in your own workflow. When proposing a battle-tested rule for the defaults, include your measured numbers (decision category, sample size and period, adoption rate, and reversals). See [CONTRIBUTING.md](CONTRIBUTING.md) (Japanese) for guidelines and local checks.

## License

[MIT License](LICENSE). Selected principles are adapted from [pstack](https://github.com/cursor/plugins) (MIT License). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
