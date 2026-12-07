# YOUR TURN!!! Reference Guide: Uninstall

[日本語](uninstall.md)

How to update the plugin, export or restore calibration assets and reply histories, pause temporarily, or uninstall completely.

## Updating

```bash
claude plugin update your-turn@your-turn
```

Pulls new releases when `version` in `plugin.json` advances. If `skills/flow-board/assets/board.html` changed, ask your coordinator session to republish the board Artifact to apply UI updates.

## Exporting and Restoring Calibration Assets

Effective rules and adoption or reversal trends are never locked inside the `claude.ai` Artifact and can be exported locally at any time.

- **Rule-bundle snapshot and restore**: Saves and restores `~/.config/your-turn/`, referenced personal skill overrides, and repository `.your-turn/` files with an integrity SHA-256 manifest. Personal hooks under `~/.claude/hooks/`, `hooks` entries in `settings.json`, and raw reply histories are not included; pass `--redact-url` when saving into a public dotfiles repository.
  ```bash
  python3 <path-to-your-turn>/skills/flow-retro/scripts/calibration.py snapshot --out ~/dotfiles/your-turn-bundle
  python3 <path-to-your-turn>/skills/flow-retro/scripts/calibration.py restore --bundle ~/dotfiles/your-turn-bundle
  ```
- **Calibration digest**: Each `/your-turn:flow-retro` run updates `calibration-digest.json` and `calibration-digest.md` in your retrospectives folder with category- and proof-step-level adoption and reversal rates, plus reversal counts by cause.
- **Raw reply history export**: Exports `replies.jsonl` from your exported board `items` and `archive` folders. Save outside public repositories because the file contains raw reply text, and run before deleting the cloud board if needed. Add `--since YYYY-MM-DD` to filter by date.
  ```bash
  python3 <path-to-your-turn>/skills/flow-retro/scripts/collect.py --replies-only --board <items-dir> --board <archive-dir> --out ~/your-turn-replies
  ```

## Pausing Temporarily

Run `/plugin disable your-turn` inside Claude Code to stop skills and hooks while keeping your configuration and cloud board intact. Re-enable anytime with `/plugin enable your-turn`.

## Full Uninstall

1. If you also want to delete the cloud board Artifact, open `boardUrl` from `~/.config/your-turn/config.json` on `claude.ai` and delete it first. Exported rule bundles and `calibration-digest.*` files remain intact locally.
2. Run `claude plugin uninstall your-turn@your-turn`, and optionally `claude plugin marketplace remove your-turn`.
3. Remove local state if desired with `rm -rf ~/.config/your-turn ~/.local/state/your-turn ~/.local/state/board-guard ~/.local/state/skill-nudge`. Nothing plugin-specific remains in GitHub, Linear, Slack, or other upstream tools.
