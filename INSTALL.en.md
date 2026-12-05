# Installing, Updating, and Uninstalling YOUR TURN!!!

[README](README.en.md) · [日本語](INSTALL.md)

## Prerequisites

- **Claude Code** (Desktop app recommended for spawning worker sessions and Artifact tools; falls back to chat output without Artifact support)
- **GitHub CLI (`gh`)** (authenticated with `gh auth login` when fetching PRs or GitHub Issues)
- **MCP (optional)**: Linear, Slack, Chatwork, Google Calendar, or other MCPs (select only what you use during `/your-turn:setup`)
- **CLI tools**: `jq`, `shasum`, `perl`, `python3`
- **Optional (for `pair`)**: Codex CLI, Antigravity CLI (`agy`). Because `pair` sends target code and diffs to these external model CLIs, choose "External models (`pair`): disabled" during `/your-turn:setup` if your organization restricts sending code to external providers (skills will stay within your primary model/subagents; for hard OS/CLI blocking, also add `Bash(codex *)` and `Bash(agy *)` to `permissions.deny` in `~/.claude/settings.json`).

## What gets created

| Location | Details |
|---|---|
| Claude Code Plugin | 11 skills (`your-turn:<skill>`) and 3 hooks (`session-start.sh`, `board-guard.sh`, `skill-nudge.sh`). Hooks stay completely inert (`exit 0`) until setup and are fail-open guardrails against accidental AI mistakes, not hard security boundaries |
| `~/.config/your-turn/` | `/your-turn:setup` writes `config.json` (2 keys for hooks) and `profile.md` (connectors, reading scopes, skill extensions). `~/.claude/CLAUDE.md` and `~/.claude/settings.json` are untouched |
| claude.ai | Creates a private board Artifact during `/your-turn:setup`. **All board items (TODO, ON HOLD, WAITING, DONE), reply histories, and archives live in your claude.ai account's Artifact DB — reinstalling Claude Code or the Plugin (or switching machines) restores everything when pointed to the same `boardUrl`** |

## Install (Claude Code Plugin — Recommended)

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

Open a new session and run **`/your-turn:setup`** (or say **"Let's start"** / **"さあやるぞ"**) to complete setup.
If you pass a local clone path (e.g., `~/sandbox/your-turn`) to `marketplace add`, Claude Code loads the plugin in-place without copying to cache.

<details>
<summary>Migrating from v1 (gh skill + manual settings.json hooks) (click to expand)</summary>

To avoid running duplicate skills and hooks alongside the Plugin, clean up legacy v1 entries during `/your-turn:setup` (your existing `boardUrl` and all cloud board data carry over as-is):

1. Remove legacy `board-guard.sh` and `skill-nudge.sh` entries from `hooks` in `~/.claude/settings.json`.
2. Remove the 9 `ryusukeokimatsu/your-turn` skill folders from `~/.claude/skills/`.
3. Remove the appended `CLAUDE.example.en.md` sections from `~/.claude/CLAUDE.md` if no longer needed (or point to your custom rules section during `/your-turn:setup`).

</details>

<details>
<summary>Using with Codex CLI, Antigravity, or standalone Agent Skills (click to expand)</summary>

1. Clone this repository and symlink individual skills under `skills/*` (so existing skills in the target directory are preserved), or install via `gh skill`:
   - **Codex CLI**: Symlink `your-turn/skills/*` into `~/.agents/skills/`, and optionally adapt [CLAUDE.example.en.md](CLAUDE.example.en.md) into `~/.codex/AGENTS.md`.
   - **Antigravity**: Symlink `your-turn/skills/*` into `~/.gemini/config/skills/`, and optionally place `~/.gemini/config/AGENTS.md`.
   - **Via `gh skill`** (check for same-named skills before installing):
     ```bash
     for s in setup help flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent claude-code --scope user
     done
     ```
2. Run the `setup` skill in a new session to create `~/.config/your-turn/config.json` and `profile.md`.

</details>

## Update

```bash
claude plugin update your-turn@your-turn
```

Pulls new releases when `version` in `plugin.json` advances (local clones added via `marketplace add` load in-place without version bumps). If `skills/flow-board/assets/board.html` was updated, ask your coordinator session to republish the board Artifact to pick up UI changes.

## Pause or Uninstall

- **Pause temporarily (keeps config)**:
  Run `/plugin disable your-turn` inside Claude Code (re-enable anytime with `/plugin enable your-turn`).
- **Full uninstall**:
  1. If you also want to delete the cloud board Artifact, open `boardUrl` from `~/.config/your-turn/config.json` on claude.ai and delete it first (keep it if you may reinstall later).
  2. `claude plugin uninstall your-turn@your-turn` (and optionally `claude plugin marketplace remove your-turn`)
  3. Remove local config and state: `rm -rf ~/.config/your-turn ~/.local/state/board-guard ~/.local/state/skill-nudge`
