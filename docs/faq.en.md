# YOUR TURN!!! Reference Guide: FAQ

[日本語](faq.md)

Answers on onboarding prerequisites, coexistence with existing skills and hooks, runtime environments, and data boundaries.

## Onboarding

### Q. Can I use it without an existing AGENTS.md or CLAUDE.md?
Yes. `setup` does not create a new `AGENTS.md` or `CLAUDE.md`. It creates only the two configuration files `config.json` and `profile.md` under `~/.config/your-turn/` plus the decision board. Only one confirmation is required, and everything else proceeds with defaults.

### Q. Can non-engineers such as PMs use it?
Non-engineers can review options and submit replies on the board. Unassisted terminal setup by non-engineers is out of scope, as noted in step 5 of [team-rollout.en.md](team-rollout.en.md#rollout-steps). An engineer assists initial onboarding, and daily decisions run on the board.

### Q. Does it work on Windows?
No. Windows is explicitly unsupported; only macOS and Linux are supported.

### Q. What is delegation strength?
A single knob chosen during `setup` that decides, on top of the stop conditions, how far work proceeds without asking. You can change it by rerunning `setup`. The standard level, `標準`, stops at the four bundled conditions and the team floor, and creates draft PRs and handles bot reviews without asking. The cautious level, `慎重`, also confirms before taking a PR out of draft and before changing an Issue's status. The minimal delegation level, `最小委任`, confirms every external write, including pushes to a branch and creating draft PRs. No level relaxes the stop conditions themselves.

### Q. How do help and self-check differ?
`self-check` is a script that mechanically inspects required tools, integrations, configuration files, hook wiring, and the board URL, and reports `[OK]` / `[WARN]` / `[NG]`. `help` is the entry point that shows those results together with your current settings, protection level, and usage. `help` calls `self-check` internally and keeps displaying even when something is missing.

### Q. What happens when I rerun setup?
Existing configuration files are never overwritten wholesale. Old defaults you have not touched are shown in a migration preview from `migrate-defaults.py` and replaced only after a single confirmation. Values you changed are kept. If you change nothing, setup only shows the current status and runs the checks.

## Existing Skills and Hooks

### Q. I already have AGENTS.md, personal skills, and hooks. Will they conflict?
`your-turn` will not overwrite or break your existing settings and assets, though strict user-defined hooks can block `your-turn` operations in the reverse direction. Plugin hooks do not edit `settings.json`, and all hooks stay inert until `setup` configures `~/.config/your-turn/`. Default migration of `profile.md` via `migrate-defaults.py` is idempotent: it updates only untouched legacy defaults while preserving your custom values, headings, code blocks, symlinks, and permissions. Existing personal skills can be listed alongside bundled skills or substituted in their place under `writing`, `principles`, and `pair` in `requiredSkills` as documented in [configuration.en.md](configuration.en.md). Conversely, existing `deny` or approval-prompt hooks matching `Artifact`, `Bash`, `Edit|Write`, or `mcp__*`, as well as legacy manually registered `your-turn` hooks, may intercept `your-turn` actions; `setup` surfaces these during its hook inventory without modifying or deleting them automatically so you can adjust them yourself.

### Q. Where do personal skills and personal hooks live, and does setup create them automatically?
`setup` never creates them automatically, and they live in Claude Code's standard user directories: personal skills in `~/.claude/skills/`, personal hooks in `~/.claude/hooks/`, and `your-turn` settings in `~/.config/your-turn/`. When the same correction repeats twice during use, converting it into a skill or hook is proposed and implemented in a separate session after approval. If you decide to measure its effect, the date to count is registered as well.

### Q. Are my existing skills and hooks automatically revised or optimized?
No. Calibration — the process that revises stop conditions and skills based on recommendation adoption and reversal rates plus scheduled measurement dates — tracks only board decision history and changes registered with a measurement date. Existing skills and hooks enter review only when repeated corrections point to them, and any resulting change is kept or reverted based on its measurement date. Prose auditing via `reversals.py --prose-audit` can inspect any skill directory for bloat or mechanizable rules, and is never applied to existing skills automatically.

## Runtime Environment and Protection

### Q. Can I use it with Codex or Antigravity alone?
You can use the workflow skills. Guardrail hooks and the stop gate rely on Claude Code's plugin hook system, so no hooks exist in standalone Codex or Antigravity sessions. Do not operate under the assumption that stop-gate hooks are enforcing boundaries there.

### Q. What is the protection level?
A status display, not a setting, that shows whether the stop gate and hooks are actually active in the current runtime. `setup` and `help` show it. They are active when installed as a Claude Code plugin; standalone Codex or Antigravity sessions have no hooks. A fail-open caused by a hook's runtime error is outside what `self-check` can detect.

### Q. Where is my data stored?
Board items and reply histories live in your own `claude.ai` Artifact DB. Configuration, rule bundles, and reply histories can be exported and restored locally via `calibration.py` and `collect.py --replies-only`. For confidential or NDA-governed work, confirm compliance with your organization's policy before onboarding.

### Q. Can a team share a single board?
No. The board is designed per individual so authorship of every decision remains unambiguous. Teams share baseline stop rules and principles through `.your-turn/` in the repository, and personal settings cannot relax the team's stop conditions.

### Q. What happens if I stop using it?
You can pause or completely uninstall at any time; steps are in [uninstall.en.md](uninstall.en.md). Your configuration and evolved rules can be exported as a snapshot bundle containing configuration, profile settings, personal skill overrides referenced from `requiredSkills`, and `.your-turn/`; personal hooks are not included.
