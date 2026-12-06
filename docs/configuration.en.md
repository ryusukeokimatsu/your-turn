# YOUR TURN!!! Reference Guide: Configuration

[日本語](configuration.md)

Prerequisites, files created during setup, personal customization options, and alternative installation modes.

## Prerequisites and Created Resources

### Environment Prerequisites

- **Claude Code**: Desktop app recommended for spawning worker sessions and Artifact tools. Environments without Artifact support fall back to chat Markdown output
- **Required tools**: `jq`, `perl`, `shasum`, `python3`, and `gh` authenticated via `gh auth login`
- **Per-connector prerequisites**: Checked only for connectors enabled in `profile.md`; unused connectors are not required
  - **MCP servers**: Server connection and user sign-in only for enabled connectors among `Linear`, `Jira`, `Notion`, `Slack`, `Chatwork`, `Discord`, `Teams`, `Google Calendar`, and `Outlook`
  - **External model CLIs**: `codex` or `agy` and user sign-in only when `外部モデル（pair）` in `profile.md` is set to `使う`. Disabled by default and blockable via `permissions.deny` in `~/.claude/settings.json`
  - **Local folders**: Accessible directories for `Notes folder` and `Retrospectives folder` only when set to a path other than `none` in `profile.md`

### Created Resources

| Location | Details |
|---|---|
| Claude Code Plugin | 11 skills and 4 guardrail hooks: `session-start.sh`, `stop-gate.sh`, `board-guard.sh`, `skill-nudge.sh` |
| `~/.config/your-turn/` | `/your-turn:setup` writes `config.json` and `profile.md`. `calibration.py snapshot` exports this directory, personal skill overrides referenced from `requiredSkills`, and repository `.your-turn/` files; personal hooks such as `~/.claude/hooks/` are not included |
| `claude.ai` | Private board Artifact. All items, reply histories, and archives live in your own `claude.ai` Artifact DB and restore from the same `boardUrl` across machines |

## Customizing Personal Settings

Plugin directory files are overwritten on update. Layer personal settings in `~/.config/your-turn/config.json` and `~/.config/your-turn/profile.md` via `/your-turn:setup` or direct file edits.

| Setting | Location | Default | How to configure |
|---|---|---|---|
| **Connectors & scopes** | `profile.md` | Auto-selected from connected tools | List your issue tracker, chat tool, calendar, notes folder, and retrospectives folder; write `none` for unused items |
| **Conversation tone** | `- Conversation tone:` in `profile.md` | Standard prose without injection | Set `gal tone` or a custom persona. Leave unset, `standard`, or `none` for no injection. Code, PRs, Issues, and docs always use standard formal prose |
| **Stop rules & delegation** | `- 委任の強さ:` and `- 優先する規則:` in `profile.md` | [stop-rules.md](../skills/flow-board/references/stop-rules.md) and `.your-turn/stop-rules.md` as floors, with `標準` | Choose `標準`, `慎重`, or `最小委任` for `委任の強さ`. `慎重` also pauses before unmarking draft PRs and Issue status edits; `最小委任` also pauses before pushes, draft PR creation, and bot replies. Point `優先する規則` to an additive rule section in `CLAUDE.md` or `AGENTS.md` |
| **Skill standards** | `requiredSkills` in `config.json` plus `profile.md` | Prompts AI to read bundled `writing`, `principles`, `pair`, and `.your-turn/principles/` | Extend with `["your-turn:writing", "my-plugin:style"]` plus Markdown paths in `profile.md`. Replace by listing only your skill, or set `[]` to disable nudges. Keep `pair` non-empty when blocking external CLIs |
| **External model CLIs** | `- 外部モデル（pair）:` in `profile.md` | `使わない` | Set `使う` to allow Codex or `agy` calls, plus an optional `--settings` JSON path |
| **Reversal window** | `- Reversal window:` in `profile.md` | `7 days` | Set a custom day count such as `14 days` for post-adoption reversal checks |

### Minimal Configuration Example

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
- 連絡ツール: Slack
- 予定ツール: Google Calendar
- メモの置き場: `~/notes`
- 振り返りの置き場: `~/notes/retro`

## スキルの拡張・優先する規則
- 委任の強さ: 標準
- Conversation tone: standard
- 優先する規則: Layer "Approval Rules" in `~/.claude/CLAUDE.md` on top of `stop-rules.md`
- スキルの拡張・差し替え: Also read `~/dotfiles/writing-guidelines/` when using `writing`
- 外部モデル（pair）: 使わない
```

## Alternative Modes and Legacy Migration

### Loading from a Local Clone

Run `claude plugin marketplace add <local-path>` when loading directly from a local repository clone so `git pull` updates apply in place without cache copies.

### Codex CLI, Antigravity, and Standalone Agent Skills

1. Clone this repository and symlink individual skills under `skills/*`, or install via `gh skill`:
   - **Codex CLI**: Symlink `your-turn/skills/*` into `~/.agents/skills/` and reference [stop-rules.md](../skills/flow-board/references/stop-rules.md) plus `.your-turn/stop-rules.md` in `~/.codex/AGENTS.md`
   - **Antigravity**: Symlink `your-turn/skills/*` into `~/.gemini/config/skills/` and reference the same stop rules in `~/.gemini/config/AGENTS.md`
   - **Via `gh skill`**: Check for same-named skills first, then run:
     ```bash
     for s in setup help flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles; do
       gh skill install ryusukeokimatsu/your-turn "$s" --agent claude-code --scope user
     done
     ```
2. Run `setup` in a new session to create `~/.config/your-turn/config.json` and `profile.md`. Plugin hooks do not run automatically in standalone mode.

### Migrating from Legacy Manual Hooks

1. Remove legacy `board-guard.sh` and `skill-nudge.sh` entries from `hooks` in `~/.claude/settings.json`.
2. Remove legacy `ryusukeokimatsu/your-turn` skill folders from `~/.claude/skills/`.
3. Remove obsolete template sections from `~/.claude/CLAUDE.md`. Existing `boardUrl` values and cloud board items carry over unchanged.
