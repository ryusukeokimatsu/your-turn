<h1 align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/logo-en-dark.svg">
  <img src="images/logo-en-light.svg" alt="YOUR TURN!!!" width="760">
</picture></h1>

<p align="center"><strong>Open your board in the morning to find only the decisions waiting on you — each with sources and options ready to pick.</strong><br>A Claude Code Plugin that collects only human decisions from GitHub, Linear, Slack, and worker sessions onto one board, calibrates how you delegate, and shares rules across your team (<a href="README.md">日本語</a>).</p>

<p align="center">
  <img src="images/demo-morning.gif" width="100%" alt="Morning loop demo: pending decisions gather onto one board, get answered, and execute"><br>
  <sub><a href="demos/morning-walkthrough.md">Full walkthrough (JA)</a> · <a href="docs/architecture-and-formats.md">Lifecycle & spec breakdown (JA, reference only)</a> · <a href="images/hero.png">Static view</a></sub>
</p>

<a id="highlights"></a>
## Who It Helps & What Changes

- **Individual Engineers**: Pending calls from external tools and parallel sessions gather onto one board — pick an option and worker sessions drive the rest.
- **Team Leads**: Share baseline stop-rule floors and principles in `.your-turn/`, and graduate proven rules through PRs.
- **Managers**: With one-time setup help, daily work runs in the board and chat alone — no terminal needed (helper reference: [INSTALL.en.md](INSTALL.en.md#non-engineer-onboarding)).

<a id="install"></a>
## Quick Start in 3 Steps

**Prerequisites**: **Claude Code** on macOS / Linux (Desktop app with `claude.ai` sign-in recommended) plus `jq`, `perl`, `shasum`, and `python3`. External connectors (`gh`, Linear / Slack / Calendar MCPs) are all optional.

1. **Install the Plugin**:
   ```bash
   claude plugin marketplace add ryusukeokimatsu/your-turn
   claude plugin install your-turn@your-turn
   ```
2. **Run onboarding**: Run **`/your-turn:setup`** in a new session, accept the defaults, and confirm there are `0` `[NG]` items in the self-check.
3. **Collect & reply**: Say **"Let's start"**, pick an option on your browser board, click **`Save reply`**, and tell the chat **"Replied"**.

**Stuck in daily use? Read this 1 page**: [docs/daily-guide.en.md](docs/daily-guide.en.md) | **Reference only (not needed to adopt or use daily)**: [INSTALL.en.md](INSTALL.en.md) · [docs/architecture-and-formats.md](docs/architecture-and-formats.md) (JA) · [CONTRIBUTING.md](CONTRIBUTING.md) (JA) · [CHANGELOG.md](CHANGELOG.md)

## Before / After

| Aspect | Before | With YOUR TURN!!! |
|---|---|---|
| **Pending decisions** | Cycling through tool and session tabs to find what is blocked on you | Open `TODO` once to see every call with verified source links |
| **Delegation boundary** | Re-explaining approval boundaries each session or getting interrupted on routine steps | AI pauses on merges, outbound posts, and policy calls while routine work runs in parallel ([boundary spec](docs/architecture-and-formats.md#1-仕組みの内訳と強制手段の対応表)) |
| **Learning from corrections** | Repeating feedback in chat or bloating `CLAUDE.md` with unchecked rules | `/your-turn:flow-retro` measures adoption & reversals and prunes rules with no impact |
| **Team rollout** | Personal prompts stay siloed without a shared safety floor | Layer personal preferences safely on top of repository baseline rules |

## How Delegation Calibration Compounds

<p align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/loop-en-dark.svg">
  <img src="images/loop-en-light.svg" width="100%" alt="Collect -> Decide -> Execute -> Measure & Keep loop diagram">
</picture></p>

Production metrics are published in the [Zenn article (JA)](https://zenn.dev/ryskokmt/articles/db91969413acf9); see the [retro demo (JA)](demos/morning-walkthrough.md#2-振り返りflow-retroのひと回し) for pruning in action.

## Key Facts Before Adopting

- **Where data lives**: Board data stays in your private `claude.ai` Artifact; config and rules live locally as Markdown / JSON ([INSTALL.en.md](INSTALL.en.md#what-gets-created)).
- **Claude-specific & language**: Targets Claude Code; skill bodies are in Japanese and work in English chats (`help` replies in English or Japanese; using skills alone in other agents: [INSTALL.en.md](INSTALL.en.md)).
- **When you stop**: Disable anytime; exported rule bundles and calibration digests remain locally as plain Markdown / JSON ([INSTALL.en.md](INSTALL.en.md#pause-or-uninstall)).

<a id="usage"></a>
## Everyday Usage

| Prompt | Scan external tools | Board writes | When to use |
|---|---|---|---|
| **"Let's start" / "Update board"** | Yes | Refresh + archive finished | Start of the day, or for a full refresh and cleanup |
| **"Replied"** | No | Execute approved + update | Carry out the choices you saved on the board |
| **"What's the status?"** | Yes | No | Check pending decisions and blockers read-only |
| **"Clean up board"** | No | Archive finished only | Archive prior-day DONE items and finished sessions |

More chat-driven actions are available — run `/your-turn:help` anytime.

<a id="included-skills"></a>
## Included Skills (11)

Core skills `flow-board` (decision board), `flow-retro` (metrics & pruning), `setup` (onboarding & self-check), and `pair` (multi-model split), plus 7 workflow, review, writing, and principles skills (full list in [INSTALL.en.md](INSTALL.en.md#what-gets-created) and `/your-turn:help`).

## Contributing

Bug fixes and battle-tested rules (graduating from team `.your-turn/` or personal settings to defaults with measured numbers) are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) (Japanese).

## License

[MIT License](LICENSE). Selected principles are adapted from [pstack](https://github.com/cursor/plugins) (MIT License). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
