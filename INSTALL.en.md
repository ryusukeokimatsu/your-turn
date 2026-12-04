# Installing, Updating, and Uninstalling YOUR TURN!!!

[README](README.en.md) · [日本語](INSTALL.md)

## Prerequisites

- **Claude Code** (Desktop app recommended for spawning worker sessions and Artifact tools; falls back to chat output without Artifact support)
- **GitHub CLI (`gh`)** (authenticated with `gh auth login`, with `gh skill` support; verified on v2.106.0)
- **MCP (optional)**: Linear, Slack, and Google Calendar MCPs (read automatically if connected; issue tracking also works with GitHub Issues via `gh`, or without an issue tracker)
- **CLI tools**: `jq`, `shasum`, `perl`, `python3`
- **Optional (for `pair`)**: Codex CLI, Antigravity CLI (`agy`). Because `pair` sends target code and diffs to these external model CLIs, omit `pair` from the install loop if your organization restricts sending code to other providers.

## What gets modified

| Location | Change |
|---|---|
| `~/.claude/skills/` | Installs 9 skills ([Included Skills](README.en.md#included-skills)) |
| `~/.claude/CLAUDE.md` | Appends rules from [CLAUDE.example.en.md](CLAUDE.example.en.md) (4 stop rules, folders, skill table, optional tone) |
| `~/.claude/settings.json` | Registers 2 hooks ([board-guard.sh](skills/flow-board/scripts/board-guard.sh) and [skill-nudge.sh](skills/writing/scripts/skill-nudge.sh)). These act as fail-open guardrails against accidental AI mistakes, not hard security boundaries |
| `~/notes`, `~/notes/retro` | Default folders for notes and retrospectives (customizable during install) |
| claude.ai | Creates a private board Artifact on first run |

## Install

Paste this into Claude Code:

```text
Read INSTALL.en.md from ryusukeokimatsu/your-turn via gh and follow "Agent installation steps". Show me the diffs before editing ~/.claude/CLAUDE.md or ~/.claude/settings.json.
```

Then start a new session and say **"Let's start"** (or **"さあやるぞ"**).

<details>
<summary>Agent installation steps (click to expand)</summary>

1. **Check existing skills and install**
   - Note any of the 9 skills already installed from `ryusukeokimatsu/your-turn` and report them to the user (so uninstall preserves pre-existing ones; do not overwrite this list on retries).
   - Run the loop below. If a same-named skill exists from another source or as a symlink, stop and show its contents. Back up to `~/.claude/skills-backup/<skill>` if the user wants to keep it, or `rm` the symlink first before reinstalling. Stop if any skill fails.

   ```bash
   for s in flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles; do
     d="$HOME/.claude/skills/$s"
     if [ -e "$d" ] || [ -L "$d" ]; then
       { [ -d "$d" ] && [ ! -L "$d" ] && grep -q "github-repo: https://github.com/ryusukeokimatsu/your-turn$" "$d/SKILL.md" 2>/dev/null && grep -q "github-path: skills/$s$" "$d/SKILL.md"; } || { echo "$s is installed from another source"; exit 1; }
     fi
     gh skill install ryusukeokimatsu/your-turn "$s" --agent claude-code --scope user --force || { echo "Failed to install $s"; exit 1; }
   done
   ```

2. **Update `~/.claude/CLAUDE.md`**
   - Fetch the latest commit SHA: `gh api 'repos/ryusukeokimatsu/your-turn/commits?path=CLAUDE.example.en.md&per_page=1' --jq '.[0].sha'`
   - Fetch the file at that SHA: `gh api 'repos/ryusukeokimatsu/your-turn/contents/CLAUDE.example.en.md?ref=<sha>' -H 'Accept: application/vnd.github.raw'`
   - Show the diff and append to `~/.claude/CLAUDE.md` (ask the user about any conflicts or optional tone section). Record `CLAUDE.example.en.md version: <sha>` at the bottom.

3. **Register hooks**
   - Follow the setup header in [board-guard.sh](skills/flow-board/scripts/board-guard.sh) and [skill-nudge.sh](skills/writing/scripts/skill-nudge.sh), match the installed paths, show the diff, and add them to `~/.claude/settings.json`.

4. **Finish**
   - Tell the user to open a new session and say "Let's start" (or "さあやるぞ").

</details>

## Update

Paste this into Claude Code:

```text
Read INSTALL.en.md from ryusukeokimatsu/your-turn via gh and follow "Agent update steps". Show me diffs before changing ~/.claude/CLAUDE.md, ~/.claude/settings.json, hooks, or permission files.
```

<details>
<summary>Agent update steps (click to expand)</summary>

If resuming an interrupted update, keep `~/.claude/your-turn-update/` and restart from step 1.

1. **Check and preview skill updates**
   - Run `gh skill update --dir ~/.claude/skills --dry-run flow-board flow-build flow-decide flow-pr-fix flow-pr-review flow-retro pair writing principles` and filter only skills whose source is `ryusukeokimatsu/your-turn` (skip if none).
   - For skills changing runtime files (`flow-board/scripts/board-guard.sh`, `writing/scripts/skill-nudge.sh`, `pair/assets/agy-build.json`, `pair/assets/agy-review.json`, `flow-board/assets/board.html`), fetch the new version into `~/.claude/your-turn-update/<skill>/` (do not overwrite existing files) and show diffs before updating.
   - Update only the filtered skills via `gh skill update --dir ~/.claude/skills --all <skills...>`.

2. **Sync `~/.claude/CLAUDE.md`**
   - Diff `CLAUDE.example.en.md` between the recorded version SHA and latest commit, confirm each change with the user, and update the version line.

3. **Verify hooks**
   - Compare `~/.claude/settings.json` hooks against the headers in `board-guard.sh` and `skill-nudge.sh`; show diffs if updated.

4. **Permission files & board republish**
   - If the user maintains custom copies of `pair` permission files, show upstream additions/removals and ask whether to apply them.
   - If `flow-board/assets/board.html` changed, ask whether to republish to the board URL recorded in `~/.claude/CLAUDE.md`.

5. **Clean up**
   - Remove `~/.claude/your-turn-update/` and ask the user to open a new session.

</details>

## Uninstall

1. Remove folders under `~/.claude/skills/` whose `SKILL.md` records `github-repo: https://github.com/ryusukeokimatsu/your-turn` and `github-path: skills/<skill>` (restore any backups from `~/.claude/skills-backup/`).
2. If you no longer need the board, open the `YOUR TURN!!!: <URL>` link from `~/.claude/CLAUDE.md` and delete the Artifact on claude.ai.
3. Remove the appended sections, version line, and board URL line from `~/.claude/CLAUDE.md`.
4. Remove the 2 hook entries from `~/.claude/settings.json`.
5. Delete `~/.local/state/board-guard` and `~/.local/state/skill-nudge` (and `~/notes` if no longer needed).
