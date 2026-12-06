<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
    <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
  </picture>
</h1>

<p align="center">A Claude Code Plugin that collects only human decisions onto one board, calibrates how you delegate, and shares rules across your team (<a href="README.md">日本語</a>).</p>

<p align="center">
  <img src="images/hero.png" width="100%" alt="YOUR TURN!!! desktop light view and mobile dark view">
</p>

<a id="highlights"></a>
## Who It Helps & What Changes

- **Individual Engineers**: Decisions scattered across GitHub PRs, Issues, Slack, and parallel Claude sessions gather onto one board with verified evidence, options, and a recommendation.
- **Team Leads**: Commit team stop-rule floors (`.your-turn/stop-rules.md`) and engineering principles (`.your-turn/principles/`) in git so every member gets the same baseline, and graduate proven rules via PRs.
- **Managers (with an engineer assisting initial setup)**: Once initial setup is done, daily work runs entirely in the browser/mobile board and chat — no terminal commands needed day to day.

<a id="install"></a>
## Quick Start in 3 Steps

**Prerequisites**: **Claude Code** (Desktop app recommended for worker sessions and claude.ai Artifacts) plus `jq`, `perl`, `shasum`, and `python3`. External connectors (`gh`, Linear / Slack / Calendar MCPs) are all optional.

1. **Install the Plugin**:
   ```bash
   claude plugin marketplace add ryusukeokimatsu/your-turn
   claude plugin install your-turn@your-turn
   ```
2. **Run onboarding & self-check**: In a new session, run **`/your-turn:setup`**, accept the auto-detected defaults, and confirm there are no `[NG]` items in the self-check (all `[OK]` when using a visual board, or `[WARN]` on `boardUrl` only in chat-output mode).
3. **Collect & reply**: Say **"Let's start"** (or **"さあやるぞ"**) in chat, pick an option on the board, click **`Save reply`**, and tell the session **"Replied"** (**"答えた"**) (`Won't do` and `Already done` without a note complete immediately on click).

**Further documentation**: [INSTALL.en.md](INSTALL.en.md) (setup, self-check troubleshooting, customization & team rollout) · [CONTRIBUTING.md](CONTRIBUTING.md) (Japanese: contributing & graduating rules) · [CHANGELOG.md](CHANGELOG.md) · [Field Metrics Article (Zenn, JA)](https://zenn.dev/ryskokmt/articles/db91969413acf9)

## Before / After

| Aspect | Before | With YOUR TURN!!! |
|---|---|---|
| **Tracking pending decisions** | Jumping across GitHub, Linear, Slack, and multiple Claude tabs to find what is blocked on you | Every pending decision appears in `TODO` on one board with a recommendation, source links, and options |
| **Delegation boundary** | Re-explaining what requires approval in every session or getting interrupted on trivial steps | AI pauses only on stop conditions (4 bundled floors + team/personal additions) and handles draft PRs and bot fixes automatically |
| **Learning from corrections** | Repeating the same feedback in chat or bloating `CLAUDE.md` with unchecked rules | `/your-turn:flow-retro` turns repeated corrections into mechanisms, tallies adoption & reversals, and removes rules that show no impact by their check date |
| **Team rollout** | Personal prompts stay siloed and cannot guarantee a shared safety floor | Commit `.your-turn/stop-rules.md` (additional stop floor) and `.your-turn/principles/` in git while personal rules layer on top |

## How Delegation Calibration Compounds

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/loop-en-dark.svg">
    <img src="images/loop-en-light.svg" width="100%" alt="Collect -> Decide -> Execute -> Measure & Keep loop diagram">
  </picture>
</p>

Real-world adoption rates and context-consumption measurements from production use are published in the [Zenn article (Japanese)](https://zenn.dev/ryskokmt/articles/db91969413acf9).

## Key Facts Before Adopting (Data, Scope & Exit)

- **Where your data lives**: Board items, reply histories, and archives live in your own private **`claude.ai` Artifact DB** (never on a shared board). Personal config and rules stay local in `~/.config/your-turn/` (`config.json` and `profile.md`), team defaults live in `.your-turn/` in your repo, and source tools (GitHub, Linear, Slack) remain the system of record.
- **Claude-specific by design**: Board UI (claude.ai Artifacts), worker session spawning, and Plugin hooks target **Claude Code** (standalone Agent Skills usage with Codex CLI or Antigravity is documented in [INSTALL.en.md](INSTALL.en.md)).
- **What remains if you stop**: Pause anytime with `/plugin disable your-turn`. If you uninstall, all calibrated rules (`~/.config/your-turn/profile.md` and repo `.your-turn/`) remain locally as plain Markdown files, and your private board Artifact on `claude.ai` remains until you delete it on `claude.ai`. No Plugin-specific config or persistent bot state is left in GitHub, Linear, or Slack (normal work artifacts created during use — such as PRs, review replies, or Issue updates — remain in those source tools as usual; see [INSTALL.en.md](INSTALL.en.md#pause-or-uninstall)).

<a id="usage"></a>
## Everyday Usage

Interact naturally in chat (run `/your-turn:help` anytime for English or Japanese help):

| Prompt | Scan external tools | Update board items | Archive prior-day DONE & finished sessions | When to use |
|---|---|---|---|---|
| **"Let's start" / "Update board"** | Yes | Yes | Yes | Start of the day, or whenever you want a full refresh + cleanup |
| **"What's the status?"** | Yes (read-only) | No | No | Inspect pending decisions and blockers without modifying the board or sessions |
| **"Clean up board"** | No | No (archive only) | Yes | Archive finished DONE items and completed worker sessions (restorable anytime) without re-scanning external tools |

- **Paste any URL or request**: Share a thread, PR, or article URL in chat ("check this", "save to notes") — decisions go onto the board while findings are routed to Issues or notes.
- **Drive from mobile**: Open and answer the board from `claude.ai` or the Claude app on your phone, paired with Remote Control (`claude rc` / `claude --rc`) on your Mac.
- **Reflect & adjust**: Run `/your-turn:flow-retro` to evaluate due measurement items and reversals, or `/your-turn:setup` to update settings in place.

<a id="included-skills"></a>
## Included Skills (11)

> Note: Skill instructions under `skills/` are written in Japanese. Claude Code follows them regardless of your chat language (`help` replies in English or Japanese automatically).

| Skill | Purpose |
|---|---|
| `setup` | Default-driven onboarding, in-place config updates, and `self-check.sh` verification |
| `help` | Everyday chat prompts, commands, and current config summary in English or Japanese |
| `flow-board` | Collect pending decisions onto the board, process replies, and spawn worker sessions |
| `flow-build` | Drive a well-defined Issue from implementation to draft PR and bot review fixes |
| `flow-decide` | Investigate a decision Issue, present options with a recommendation, and record the outcome |
| `flow-pr-fix` | Wait for CI and bot reviews on your PR, fix issues, and reply to threads |
| `flow-pr-review` | Review someone else's PR and draft focused comments |
| `flow-retro` | Tally repeated corrections, evaluate adoption/reversals, and prune ineffective mechanisms |
| `pair` | Split design, implementation, and review across models (Codex, Gemini, separate Claude models) |
| `principles` | Load relevant engineering principles (bundled + `.your-turn/principles/`) before design or coding |
| `writing` | Keep docs, PR descriptions, and comments concise and decision-focused |

## Contributing

Bug fixes and battle-tested rules (graduating from personal `profile.md` or team `.your-turn/` to defaults with measured numbers) are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) (Japanese).

## License

[MIT License](LICENSE). Selected principles are adapted from [pstack](https://github.com/cursor/plugins) (MIT License). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
