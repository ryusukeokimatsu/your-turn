<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
    <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
  </picture>
</h1>

<p align="center">You only make decisions. Claude Code handles the rest on a single board.</p>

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

**YOUR TURN!!!** is a personal decision board (a claude.ai Artifact) and a suite of 9 Agent Skills that collect everything waiting on your decision across GitHub (PRs & Issues), Linear, Slack, and active Claude Code sessions. Pick an answer on the board, and AI executes the work in a separate session.

## Highlights

- **All decisions in one place** — Stops confirmations from scattering across sessions. Every TODO item shows a recommendation, evidence, and selectable options.
- **Only 4 stop rules** — AI only pauses for irreversible actions, external actions, direction decisions, and out-of-scope changes. Draft PRs, pushes, and bot review fixes proceed autonomously.
- **Parallel sessions & mobile ready** — A coordinator session spawns a worker session per Issue. Pair with `claude rc` (Remote Control) to answer from your phone.
- **Self-improving workflow** — Run `/flow-retro` to tally repeated corrections and propose targeted rule or hook updates.

## Install

Paste this into Claude Code (it shows diffs before modifying `~/.claude`):

```text
Read INSTALL.en.md from ryusukeokimatsu/your-turn via gh and follow "Agent installation steps". Show me the diffs before editing ~/.claude/CLAUDE.md or ~/.claude/settings.json.
```

Once installed, open a new session and say **"Let's start"** (or **"さあやるぞ"**) to create your personal board.

See [INSTALL.en.md](INSTALL.en.md) for prerequisites, modified files, updating, and uninstalling.

## Usage

- **Collect & triage**: Start a coordinator session to pull pending decisions from GitHub, Linear, Slack, active sessions, and notes onto the board.
- **Answer on the board**: Pick an option → `Save reply` → tell the coordinator you replied (`Won't do` and `Already done` move to DONE immediately).
- **Retrospective**: Run `/flow-retro` to review recurring corrections and harden rules or hooks.
- **Customize**: Adjust tone or notes folder during install. Put personal overrides in your own skills referenced from `~/.claude/CLAUDE.md` so `gh skill update` will not overwrite them.

## Included Skills

> Note: Skill instructions under `skills/` are written in Japanese. Claude Code follows them regardless of your conversation language.

| Skill | Purpose |
|---|---|
| `flow-board` | Collect pending decisions onto the board, process replies, and spawn worker sessions |
| `flow-build` | Drive a well-defined Issue from implementation to draft PR and bot review fixes |
| `flow-decide` | Investigate a decision Issue, present options with a recommendation, and record the outcome |
| `flow-pr-fix` | Wait for CI and bot reviews on your PR, fix issues, and reply to threads |
| `flow-pr-review` | Review someone else's PR and draft focused comments |
| `flow-retro` | Tally repeated corrections and propose the cheapest structural fix |
| `pair` | Split implementation and review across Claude Code, Codex, and Gemini |
| `principles` | Load only the relevant engineering principles before design or coding |
| `writing` | Keep docs, PR descriptions, and comments concise and decision-focused |

## License

[MIT License](LICENSE). Selected principles are adapted from [pstack](https://github.com/cursor/plugins) (MIT License). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
