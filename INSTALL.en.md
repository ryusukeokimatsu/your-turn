# Installing, Updating, and Uninstalling YOUR TURN!!!

[README](README.en.md) · [日本語](INSTALL.md)

## Prerequisites

- **Claude Code** (Desktop app recommended for spawning worker sessions and Artifact tools; falls back to chat output without Artifact support)
- **GitHub CLI (`gh`)** (authenticated with `gh auth login` when fetching PRs or GitHub Issues)
- **MCP (optional)**: Linear, Slack, Chatwork, Google Calendar, or other MCPs (select only what you use during `/your-turn:setup`)
- **CLI tools**: `jq`, `shasum`, `perl`, `python3`
- **Optional (for `pair`)**: Codex CLI, Antigravity CLI (`agy`). If your organization restricts sending code to external model CLIs, choose "External models (`pair`): disabled" during `/your-turn:setup` (you can also block CLI execution via `permissions.deny` in `settings.json`).

## What gets created

| Location | Details |
|---|---|
| Claude Code Plugin | 11 skills (`your-turn:<skill>`) and 3 guardrail hooks (`session-start.sh`, `board-guard.sh`, `skill-nudge.sh`; inert until setup and fail-open on unexpected errors so they never block your session, designed to catch accidental AI mistakes rather than act as a security boundary) |
| `~/.config/your-turn/` | `/your-turn:setup` writes `config.json` (hook settings) and `profile.md` (connectors, reading scopes, skill extensions) |
| claude.ai | Creates a private board Artifact during `/your-turn:setup`. **All items, reply histories, and archives live in your claude.ai Artifact DB — reinstalling or switching machines restores everything from the same `boardUrl`** |

## Install (Claude Code Plugin — Recommended)

```bash
claude plugin marketplace add ryusukeokimatsu/your-turn
claude plugin install your-turn@your-turn
```

Open a new session and run **`/your-turn:setup`** (or say **"Let's start"** / **"さあやるぞ"**) to complete setup.
If you pass a local clone path (e.g., `~/sandbox/your-turn`) to `marketplace add`, Claude Code loads the plugin in-place without copying to cache (subsequent `git pull` updates in that clone take effect directly without version bumps).

## Customizing, Extending, and Replacing

Never edit files inside the installed Plugin directory directly (they are overwritten on `claude plugin update`). Layer all personal or team preferences in **`~/.config/your-turn/config.json`** (for hooks) and **`~/.config/your-turn/profile.md`** (for AI and humans).

The easiest way is to run **`/your-turn:setup`** and tell Claude what you want to adjust (e.g., "change conversation tone", "extend `writing` with my style guide", or "disable external models in `pair`"). When updating an existing setup, only the agreed fields are edited in place — your existing custom extensions remain untouched. You can also manage these 6 axes directly in dotfiles:

| What to customize | Where | Default | How to extend or replace |
|---|---|---|---|
| **Connectors & reading scopes** | `profile.md` | Chosen from connected tools during setup | List your issue tracker, chat tool (with custom scope inclusions/exclusions), calendar, notes folder, and retrospectives folder (`none` if unused) |
| **Conversation tone** | `- Conversation tone:` in `profile.md` | Standard prose (no tone injected) | **Gal tone**: `gal tone` (optionally append adjustments such as `gal tone (keep emojis minimal)`; code, PRs, Issues, and docs remain in standard formal prose)<br>**Custom**: Describe any custom persona<br>**Standard / Disable (no injection or defer to `CLAUDE.md`)**: Leave unset, `standard`, or `none` (`off`) |
| **Stop rules (approval boundary)** | `- 優先する規則:` in `profile.md` | [stop-rules.md](skills/flow-board/references/stop-rules.md) (pauses on 4 lines only) | Point to a specific section in your `~/.claude/CLAUDE.md` or `AGENTS.md` to take precedence |
| **Skill standards (`writing`, `principles`, `pair`)** | `requiredSkills` in `config.json` + `profile.md` | Prompts AI to read bundled `writing`, `principles` (engineering principles), and `pair` before edits/commands | **Extend (both)**: `"requiredSkills": {"writing": ["your-turn:writing", "my-plugin:style"]}` using installed skill names (`<plugin>:<skill>` for plugins, `<name>` for standalone `~/.claude/skills/` skills); place extra Markdown folder paths in `profile.md`<br>**Replace**: `"requiredSkills": {"principles": ["my-principles"]}` (`[]` disables the hook nudge for that category, though keep `pair` non-empty when blocking external CLIs) |
| **External model CLIs (`pair`)** | `- 外部モデル（pair）:` in `profile.md` | Unset avoids automatic calls to external CLIs, running solo or with same-provider subagents (unless explicitly requested in chat) | Set to `使う` (enabled) to invoke Codex / Gemini `agy` (optionally with a custom `--settings` JSON path for `agy`), or `使わない` (disabled) when policy forbids external CLIs |
| **Reversal window (`flow-retro`)** | `- Reversal window:` in `profile.md` | Checks adopted recommendations for reversals within **7 days** of the reply (structural/policy changes continue to be evaluated on their individual check dates) | Set a custom day count such as `14 days` |

<details>
<summary>Minimal configuration example (click to expand)</summary>

`~/.config/your-turn/config.json` (set `"boardUrl": ""` if not using claude.ai Artifacts; `requiredSkills` accepts only `writing`, `principles`, and `pair`, and can be omitted entirely to keep defaults):

```json
{
  "boardUrl": "https://claude.ai/code/artifact/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
  "requiredSkills": {
    "writing": ["your-turn:writing", "my-style-plugin:writing"]
  }
}
```

`~/.config/your-turn/profile.md` (keeping the Japanese heading/field labels generated by `/your-turn:setup` ensures unambiguous matching with the bundled skill instructions while values can be written in English):

```markdown
# YOUR TURN!!! Profile

## 使うツールと読む範囲
- ボード: `config.json` の `boardUrl`
- 課題の置き場: Linear, GitHub Issues
- 連絡ツール: Slack (direct mentions, DMs, threads started/replied by me, threads linked to my Issues/PRs)
- 予定ツール: Google Calendar (today's events)
- メモの置き場: `~/notes`
- 振り返りの置き場: `~/notes/retro`

## スキルの拡張・優先する規則
- Conversation tone: standard
- 優先する規則: Prioritize "Approval Rules" in `~/.claude/CLAUDE.md` over `stop-rules.md`
- スキルの拡張・差し替え: Also read `~/dotfiles/writing-guidelines/` when using `writing`
- 外部モデル（pair）: 使う (pass `~/dotfiles/agy-build-go.json` to `agy --settings` in Go repos)
```

</details>

<details>
<summary>Migrating from v1 (gh skill + manual settings.json hooks) (click to expand)</summary>

To avoid running duplicate skills and hooks alongside the Plugin, clean up legacy v1 entries during `/your-turn:setup` (your existing `boardUrl` and all cloud board data carry over as-is):

1. Remove legacy `board-guard.sh` and `skill-nudge.sh` entries from `hooks` in `~/.claude/settings.json`.
2. Remove legacy `ryusukeokimatsu/your-turn` skill folders from `~/.claude/skills/`.
3. Remove any sections copied from legacy example files in `~/.claude/CLAUDE.md` if no longer needed (or point to your custom rules section during `/your-turn:setup`).

</details>

<details>
<summary>Using with Codex CLI, Antigravity, or standalone Agent Skills (click to expand)</summary>

1. Clone this repository and symlink individual skills under `skills/*` (so existing skills in the target directory are preserved), or install via `gh skill`:
   - **Codex CLI**: Symlink `your-turn/skills/*` into `~/.agents/skills/`, and reference (or adapt) [skills/flow-board/references/stop-rules.md](skills/flow-board/references/stop-rules.md) in `~/.codex/AGENTS.md`.
   - **Antigravity**: Symlink `your-turn/skills/*` into `~/.gemini/config/skills/`, and reference [skills/flow-board/references/stop-rules.md](skills/flow-board/references/stop-rules.md) in `~/.gemini/config/AGENTS.md`.
   - **Via `gh skill`** (check for same-named skills before installing):
     ```bash
     for s in setup help flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent claude-code --scope user
     done
     ```
2. Run the `setup` skill in a new session to create `~/.config/your-turn/config.json` and `profile.md` (note that Plugin hooks such as `session-start.sh`, `board-guard.sh`, and `skill-nudge.sh` do not run automatically in standalone mode; reference your rules directly from `AGENTS.md` when needed).

</details>

## Update

```bash
claude plugin update your-turn@your-turn
```

Pulls new releases when `version` in `plugin.json` advances. If `skills/flow-board/assets/board.html` was updated, ask your coordinator session to republish the board Artifact to pick up UI changes. When updating from v2.5.0 or v2.5.1, setups with no tone set or bare `default` return to standard prose immediately (while explicit `default (gal tone)` or custom adjustments are preserved), and running `/your-turn:setup` prompts existing default-tone users once whether to keep the gal tone or switch to standard prose.

## Pause or Uninstall

- **Pause temporarily (keeps config)**:
  Run `/plugin disable your-turn` inside Claude Code (re-enable anytime with `/plugin enable your-turn`).
- **Full uninstall**:
  1. If you also want to delete the cloud board Artifact, open `boardUrl` from `~/.config/your-turn/config.json` on claude.ai and delete it first (keep it if you may reinstall later).
  2. `claude plugin uninstall your-turn@your-turn` (and optionally `claude plugin marketplace remove your-turn`)
  3. Remove local config and state: `rm -rf ~/.config/your-turn ~/.local/state/board-guard ~/.local/state/skill-nudge`
