# Installing, Configuring, Rolling Out, and Uninstalling YOUR TURN!!!

This guide covers installation, self-check troubleshooting, personal customization, team rollout, updating, and uninstalling (see [README.en.md](README.en.md) for the overview, [CONTRIBUTING.md](CONTRIBUTING.md) for contributing rules, and `/your-turn:help` for in-session reference. 日本語: [INSTALL.md](INSTALL.md)).

<a id="install-claude-code-plugin--recommended"></a>
## Quick Start to Your First Board (3 Steps)

1. **Install the Plugin**:
   ```bash
   claude plugin marketplace add ryusukeokimatsu/your-turn
   claude plugin install your-turn@your-turn
   ```
   To load directly from a local clone (e.g., `~/sandbox/your-turn`), pass the local path to `marketplace add` so `git pull` updates take effect in place without cache copies.
2. **Run `/your-turn:setup` in a new session**:
   Connected tools and any repository `.your-turn/` defaults are detected automatically. Confirm the defaults as-is to write `~/.config/your-turn/`, publish your private board Artifact, and verify there are `0` `[NG]` items in the built-in self-check.
3. **Say "Let's start" ("さあやるぞ")**:
   Pending decisions appear in `TODO` on your board. Pick an option, click `Save reply`, and tell the chat **"Replied"** (**"答えた"**).

## Prerequisites Checklist & What Gets Created

### Prerequisites

- **Claude Code** (Desktop app recommended for spawning worker sessions and Artifact tools; falls back to chat Markdown output without Artifact support)
- **Required CLI tools**: `jq`, `perl`, `shasum`, `python3`
- **External connectors (all optional)**:
  - **GitHub CLI (`gh`)**: Authenticated via `gh auth login` when fetching PRs or GitHub Issues
  - **MCPs**: Linear, Slack, Chatwork, Google Calendar, etc. (auto-detected or configured in `profile.md`)
  - **External model CLIs (only when enabling `pair`)**: Codex CLI, Antigravity CLI (`agy`). Disabled by default (no automatic external code transmission); can also be blocked via `permissions.deny` in `settings.json`

### What Gets Created

| Location | Details |
|---|---|
| Claude Code Plugin | 11 skills (`your-turn:<skill>`) and 3 guardrail hooks (`session-start.sh`, `board-guard.sh`, `skill-nudge.sh`; inert until setup and fail-open on unexpected errors so they never block your session, designed to catch accidental AI mistakes rather than act as a security boundary) |
| `~/.config/your-turn/` | `/your-turn:setup` writes `config.json` (hook settings: `boardUrl` and optional `requiredSkills` only) and `profile.md` (connectors, reading scopes, personal rules) |
| `claude.ai` | Creates a private board Artifact. **All items, reply histories, and archives live in your own `claude.ai` Artifact DB — reinstalling or switching machines restores everything from the same `boardUrl`** |

## Reading Self-Check Results & Troubleshooting

At the end of `/your-turn:setup`, `skills/setup/scripts/self-check.sh` runs automatically and prints `[OK]`, `[WARN]`, or `[NG]` for each check (you can also run it manually).

| Output | Meaning & Fix |
|---|---|
| `[OK]` | Config file syntax, `hooks.json` registration & standalone `session-start.sh` execution, board URL format, and team defaults detection passed (live `read_db` reachability is also checked inside the Claude Code session) |
| `[WARN] ボード URL が未設定（空文字）` / `旧形式の URL` | Running in chat-output mode or reading a legacy URL from `profile.md`. Re-run `/your-turn:setup` in the Claude Code Desktop app to publish a board or consolidate into `config.json` |
| `[WARN] Plugin フックなし` | Running in standalone Agent Skills mode without the Plugin. Install as a Claude Code Plugin if you want guardrail hooks |
| `[NG] 前提コマンドが不足しています` | Install the missing CLI tool (`jq`, etc.) and re-run |
| `[NG] 設定ファイルがありません` / `プロフィールがありません` | Setup is incomplete. Run `/your-turn:setup` so both `config.json` and `profile.md` are created |
| `[NG] config.json ... 不正` / `ボード URL ... 不正` | `config.json` accepts only string `boardUrl` (`https://<host>/<path>` or `""`) and `requiredSkills` (string arrays under `writing`, `principles`, `pair`). Put all other personal settings in `profile.md` |
| `[NG] hooks.json ...` / `フック動作` | Update/reinstall the plugin (`claude plugin update your-turn@your-turn`) and ensure no duplicate v1 hooks remain in `~/.claude/settings.json` |

<a id="customizing-extending-and-replacing"></a>

## Customizing Personal Settings (Extending & Replacing)

Never edit files inside the installed Plugin directory directly (they are overwritten on update). Layer personal preferences in **`~/.config/your-turn/config.json`** and **`~/.config/your-turn/profile.md`**, either via `/your-turn:setup` (in-place diff edit) or directly in dotfiles:

| What to customize | Where | Default | How to extend or replace |
|---|---|---|---|
| **Connectors & reading scopes** | `profile.md` | Auto-selected from connected tools | List your issue tracker, chat tool (with scope adjustments), calendar, notes folder, and retrospectives folder (`none` if unused) |
| **Conversation tone** | `- Conversation tone:` in `profile.md` | Standard prose (no tone injected) | **Gal tone**: `gal tone` (optionally append adjustments such as `gal tone (keep emojis minimal)`; code, PRs, Issues, and docs remain in standard formal prose)<br>**Custom**: Describe any custom persona<br>**Standard / Disable**: Leave unset, `standard`, or `none` (`off`) |
| **Stop rules & delegation level** | `- 委任の強さ:` and `- 優先する規則:` in `profile.md` | Bundled [stop-rules.md](skills/flow-board/references/stop-rules.md) (4 floors) + repo `.your-turn/stop-rules.md` if present; delegation level `標準` (`standard`) | **Single knob (`委任の強さ`)**: `標準` (default) / `慎重` (also pause before unmarking draft PRs & Issue status changes) / `最小委任` (also pause before pushes, draft PR creation, bot thread replies & Issue body edits)<br>**Custom rules (`優先する規則`)**: Point to a section in `~/.claude/CLAUDE.md` or `AGENTS.md` as an additive stop rule |
| **Skill standards (`writing`, `principles`, `pair`)** | `requiredSkills` in `config.json` + `profile.md` | Prompts AI to read bundled `writing`, `principles` (+ repo `.your-turn/principles/`), and `pair` | **Extend**: `"requiredSkills": {"writing": ["your-turn:writing", "my-plugin:style"]}` + extra Markdown paths in `profile.md`<br>**Replace**: `"requiredSkills": {"principles": ["my-principles"]}` (`[]` disables nudges, including `.your-turn/principles/` nudges; keep `pair` non-empty when blocking external CLIs) |
| **External model CLIs (`pair`)** | `- 外部モデル（pair）:` in `profile.md` | `使わない` (disabled; no automatic external CLI calls) | Set to `使う` (enabled) to invoke Codex / Gemini `agy` (optionally with a custom `--settings` JSON path) |
| **Reversal window (`flow-retro`)** | `- Reversal window:` in `profile.md` | Checks adopted recommendations for reversals within **7 days** of the reply (structural/policy changes use individual check dates) | Set a custom day count such as `14 days` |

<details>
<summary>Minimal configuration example (click to expand)</summary>

`~/.config/your-turn/config.json`:

```json
{
  "boardUrl": "https://claude.ai/code/artifact/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
  "requiredSkills": {
    "writing": ["your-turn:writing", "my-style-plugin:writing"]
  }
}
```

`~/.config/your-turn/profile.md`:

```markdown
# YOUR TURN!!! Profile
<!-- your-turn-defaults: 2 -->

## 使うツールと読む範囲
- ボード: `config.json` の `boardUrl`
- 課題の置き場: Linear, GitHub Issues
- 連絡ツール: Slack (direct mentions, DMs, threads started/replied by me, threads linked to my Issues/PRs)
- 予定ツール: Google Calendar (today's events)
- メモの置き場: `~/notes`
- 振り返りの置き場: `~/notes/retro`

## スキルの拡張・優先する規則
- 委任の強さ: 標準
- Conversation tone: standard
- 優先する規則: Layer "Approval Rules" in `~/.claude/CLAUDE.md` on top of `stop-rules.md`
- スキルの拡張・差し替え: Also read `~/dotfiles/writing-guidelines/` when using `writing`
- 外部モデル（pair）: 使う (pass `~/dotfiles/agy-build-go.json` to `agy --settings` in Go repos)
```

</details>

## Team Rollout (Guide for Tech Leads)

Teams share **baseline stop rules and engineering principles**, never a shared board (each person keeps a private decision board while GitHub, Linear, and Slack provide team-wide visibility).

1. **Commit team defaults under `.your-turn/` in your repository**:
   - **`.your-turn/stop-rules.md`** (optional): Repository-specific stop conditions (e.g., production migrations, auth/billing modules, release steps; symlinks pointing outside `.your-turn/` are ignored).
   - **`.your-turn/principles/`** (optional): Team engineering principles as `.md` files (either flat `.md` files or with an index `SKILL.md`).
2. **Precedence and monotonic safety floors**:
   - Overall precedence for principles and preferences is **Personal (`~/.config/your-turn/profile.md`) > Team (`.your-turn/`) > Bundled defaults**.
   - **Stop rules stack monotonically by policy (Bundled 4 conditions ⊆ Team `.your-turn/stop-rules.md` ⊆ Personal additions)**: repository `.your-turn/stop-rules.md` files are treated as additive above the 4 bundled stop conditions, and personal `profile.md` settings are treated as additive above team stop conditions (like repository `CLAUDE.md`, `.your-turn/` files are prompt-level instructions loaded into the agent rather than a sandbox boundary — use in trusted repositories).
   - `session-start.sh` automatically injects `.your-turn/` rules at session start, and `skill-nudge.sh` prompts agents to read `.your-turn/stop-rules.md` and `.your-turn/principles/` before editing files in that repository.
3. **Onboarding team members**:
   - Members follow the 3-step Quick Start above. `/your-turn:setup` detects `.your-turn/` automatically and skips team-rule prompts.
4. **Graduating proven rules back to the team**:
   - When a rule tested in a member's `profile.md` proves effective — or when the team wants to revise a team-added stop condition based on measured adoption & reversal rates — open a PR to `.your-turn/` with `/your-turn:flow-retro` metrics (see [CONTRIBUTING.md](CONTRIBUTING.md#2-育ったルールの寄稿形式チーム初期値公開デフォルトへの卒業) for graduating rules).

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
   - **Codex CLI**: Symlink `your-turn/skills/*` into `~/.agents/skills/`, and reference [skills/flow-board/references/stop-rules.md](skills/flow-board/references/stop-rules.md) (plus repo `.your-turn/stop-rules.md`) in `~/.codex/AGENTS.md`.
   - **Antigravity**: Symlink `your-turn/skills/*` into `~/.gemini/config/skills/`, and reference the same stop rules in `~/.gemini/config/AGENTS.md`.
   - **Via `gh skill`** (check for same-named skills before installing):
     ```bash
     for s in setup help flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent claude-code --scope user
     done
     ```
2. Run the `setup` skill in a new session to create `~/.config/your-turn/config.json` and `profile.md` (Plugin hooks do not run automatically in standalone mode, and `self-check.sh` reports `[WARN]` for the hook item).

</details>

## Update

```bash
claude plugin update your-turn@your-turn
```

Pulls new releases when `version` in `plugin.json` advances. If `skills/flow-board/assets/board.html` was updated, ask your coordinator session to republish the board Artifact to pick up UI changes. When updating from v2.5.0 or v2.5.1, setups with no tone set or bare `default` return to standard prose immediately (while explicit `default (gal tone)` or custom adjustments are preserved), and running `/your-turn:setup` prompts existing default-tone users once whether to keep the gal tone or switch to standard prose.

## Pause or Uninstall

- **Pause temporarily (keeps config and board)**:
  Run `/plugin disable your-turn` inside Claude Code (re-enable anytime with `/plugin enable your-turn`).
- **Full uninstall**:
  1. If you also want to delete the cloud board Artifact, open `boardUrl` from `~/.config/your-turn/config.json` on `claude.ai` and delete it first.
  2. `claude plugin uninstall your-turn@your-turn` (and optionally `claude plugin marketplace remove your-turn`).
  3. Keep `~/.config/your-turn/profile.md` if you want your Markdown rules for reference, or remove all local state with `rm -rf ~/.config/your-turn ~/.local/state/your-turn ~/.local/state/board-guard ~/.local/state/skill-nudge` (no Plugin-specific config or persistent bot state is left in external tools; normal work artifacts created during use, such as PRs, review replies, or Issue updates, remain in GitHub/Linear as usual).
