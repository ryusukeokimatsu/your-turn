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

## Existing Skills and Hooks

### Q. I already have AGENTS.md, personal skills, and hooks. Will they conflict?
No. Plugin hooks do not edit `settings.json`, and all hooks stay inert until `setup` configures `~/.config/your-turn/`. Default migration via `migrate-defaults.py` is idempotent: it updates only untouched legacy defaults while preserving your custom values, headings, code blocks, symlinks, and permissions. Existing personal skills can be layered alongside bundled skills as `extend` or substituted as `replace` under `writing`, `principles`, and `pair` in `requiredSkills`. Only legacy manually registered `your-turn` hooks require manual removal.

### Q. Where do personal skills and personal hooks live, and does setup create them automatically?
`setup` never creates them automatically, and they live in Claude Code's standard user directories: personal skills in `~/.claude/skills/`, personal hooks in `~/.claude/hooks/`, and `your-turn` settings in `~/.config/your-turn/`. When the same correction repeats twice during use, converting it into a skill or hook is proposed and implemented in a separate session after approval, together with a scheduled measurement date.

### Q. Are my existing skills and hooks automatically calibrated or optimized?
No. Calibration tracks only board recommendation adoption and reversal rates plus changes registered with a measurement date. Existing skills and hooks enter review only when repeated corrections point to them, and any resulting change is kept or reverted on its measurement date. Prose auditing via `reversals.py --prose-audit` can inspect any skill directory for bloat or mechanizable rules, and is never applied to existing skills automatically.

## Runtime Environment and Protection

### Q. Can I use it with Codex or Antigravity alone?
You can use the workflow skills. Guardrail hooks and the stop gate rely on Claude Code's plugin hook system, so no hooks exist in standalone Codex or Antigravity sessions. Do not operate under the assumption that stop-gate hooks are enforcing boundaries there.

### Q. Where is my data stored?
Board items and reply histories live in your own `claude.ai` Artifact DB. Calibration assets such as configuration, rule bundles, and reply histories can be exported and restored locally via `calibration.py` and `collect.py --replies-only`. For confidential or NDA-governed work, confirm compliance with your organization's policy before onboarding.

### Q. Can a team share a single board?
No. The board is designed per individual so authorship of every decision remains unambiguous. Teams share baseline stop rules and principles through `.your-turn/` in the repository, and team settings cannot relax an individual's stricter stop conditions.

### Q. What happens if I stop using it?
You can pause or completely uninstall at any time; steps are in [uninstall.en.md](uninstall.en.md). Calibration assets can be exported as a snapshot bundle containing configuration, profile settings, personal skill overrides referenced from `requiredSkills`, and `.your-turn/`; personal hooks are not included.
