# CLAUDE.md / AGENTS.md Example (for Manual Setup, Codex, or Antigravity)

When installed as a Claude Code Plugin, appending this file is unnecessary — default stop rules are built into `skills/flow-board/references/stop-rules.md`, and connectors/folders are saved in `~/.config/your-turn/` by `/your-turn:setup`. Use this as a template when maintaining your own `~/.codex/AGENTS.md`, `~/.gemini/config/AGENTS.md`, or custom `~/.claude/CLAUDE.md`.

## Stop rules

- Stop and ask the user only when an action falls into one of these 4 categories (when in doubt, ask):
  - **Irreversible** (merging, deploying, destructive deletion, force push)
  - **External** (requesting reviews, posting to Slack, commenting on PRs/Issues, creating Issues)
  - **Direction** (what to build, goals, priorities, and unapproved specification decisions around authentication, authorization, billing, personal data, or tenant boundaries)
    - Implementing specifications already approved by the user or stakeholders in the Issue or design doc (text added only by the AI itself does not count) does not stop
  - **Out of scope** (expanding scope during review fixes or incidental cleanups)
- Proceed without asking and report afterward for:
  - Creating draft PRs and updating their title/body while in draft
  - Pushing to your own PR branch (excluding force push or branches that trigger deploy/auto-merge)
  - Replying to bot-only review threads on your own PR
  - Updating the body or non-terminal status of Issues assigned to you
  - Marking your own draft PR ready for review (once CI passes and unverified items are noted in the PR body, without requesting human reviewers)
- Treat approvals from board replies or chat as direct go-ahead without re-confirming.
- For everything else outside the 4 categories, decide autonomously and report what you did, what you decided and why, and what remains unverified.
- Post pending decisions to **YOUR TURN!!!** (`flow-board`) with evidence, selectable options, and a recommendation. Ask in chat only for quick follow-ups in the current thread or when the board is unavailable.
- When corrected on the same kind of mistake twice, do not just add another sentence of prose. Diagnose the root cause and propose the cheapest structural fix (existing step → check → hook), consulting 1–3 relevant items from `pstack` (`cursor/plugins`) first. Remove mechanisms once the mistake stops recurring.
- When changing a mechanism whose effect you want to measure, add a WAITING item to YOUR TURN!!! with the check date (`YYYY-MM-DD`), the metric, and whether the change adds or removes a mechanism (hook, script, or rule) in `waitFor`. For a change that adds a mechanism, removal is the default: if the numbers do not show an effect by the check date, remove it, and keep it only with a written reason.

## Capturing decisions

- Within the same turn, propose where to record decisions, findings, insights, or requests (following `principles/references/records.md`).
- Put standalone insights in a note file with unchecked next-action checkboxes at the top so `flow-board` surfaces them.

## Folders & Sources

- Issue tracker: auto (`auto` uses Linear if Linear MCP is connected, otherwise GitHub Issues; or set explicitly to `Linear`, `GitHub Issues`, or `none`)
- Retrospectives: `~/notes/retro`
- Notes: `~/notes`

## Skills

| When | Skill |
|---|---|
| Starting work, checking status, processing board replies, spawning worker sessions | `flow-board` |
| Building a well-defined Issue | `flow-build` |
| Investigating a decision Issue | `flow-decide` |
| After pushing to your own PR branch | `flow-pr-fix` |
| Reviewing someone else's PR | `flow-pr-review` |
| Running a workflow retrospective (`/flow-retro`) | `flow-retro` |
| Splitting work or reviews with Codex, Gemini, or another model | `pair` |
| Writing docs, PR descriptions, or comments | `writing` |
| Before requirements, design, coding, recording, or Issue operations (load only matching principle files and name principles that changed your decision) | `principles` |

## Conversation tone (optional)

- Keep chat replies concise and conclusion-first. Keep code, comments, commits, PRs, and Issues in standard technical prose.
