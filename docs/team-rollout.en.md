# YOUR TURN!!! Reference Guide: Team Rollout

[日本語](team-rollout.md)

How to distribute repository-level stop rules and engineering principles across a team and graduate proven rules back into shared defaults.

## What Teams Share

Teams share baseline stop rules and engineering principles, never a shared board. Each person keeps a private decision board while GitHub, Linear, and Slack provide team-wide visibility.

## Rollout Steps

1. **Commit team defaults under `.your-turn/` in your repository**:
   - **`.your-turn/stop-rules.md`**: Repository-specific stop conditions such as production migrations, auth or billing modules, and release steps, stored as regular files inside `.your-turn/`. Symlinks pointing outside `.your-turn/` are ignored
   - **`.your-turn/principles/`**: Team engineering principles stored as one `.md` file per topic
2. **Preserve precedence and monotonic safety floors**:
   - Overall precedence for principles and preferences is Personal `~/.config/your-turn/profile.md` > Team `.your-turn/` > Bundled defaults
   - Stop rules stack monotonically: Bundled 4 conditions ⊆ Team `.your-turn/stop-rules.md` ⊆ Personal additions. `.your-turn/stop-rules.md` never relaxes the 4 bundled conditions, and personal `profile.md` settings never relax team stop conditions. [internals.en.md](internals.en.md) defines the enforcement boundary
   - `session-start.sh` injects `.your-turn/` rules at session start, and `skill-nudge.sh` prompts agents to read them before editing repository files
3. **Onboard team members**:
   - Members run the install commands in [README.en.md](../README.en.md#install). `/your-turn:setup` detects `.your-turn/` automatically and finishes with default selections
4. **Graduate proven rules back to the team**:
   - When a rule tested in a member's `profile.md` proves effective, or when revising a team-added stop condition, open a PR to `.your-turn/`, attaching `/your-turn:flow-retro` adoption and reversal rates if you have them. [CONTRIBUTING.md](../CONTRIBUTING.md) defines the graduation format
5. **Onboard non-engineer teammates**:
   - Unassisted terminal setup by non-engineers is out of scope; an engineer assists the one-time plugin install, connector setup, and `/your-turn:setup`
   - Once `self-check.sh` reports zero `[NG]` items and the browser page opens, daily use requires only [daily-guide.en.md](daily-guide.en.md)
