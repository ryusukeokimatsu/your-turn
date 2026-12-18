# Code Review Rules

## Critical (Must Block)
- **Board Reply Loss or State Tampering**: Overwriting or dropping unhandled user replies (`repliedAt > handledAt` in `board-guard`), or allowing direct `Edit` / `Write` / `MultiEdit` to internal `state_dir()` files (`path-guard`), or weakening a hook/CI check without explicit disclosure in the PR description.
- **Decision Metric Contamination**: Letting non-board records (`agreed`, `failed_autonomy`, `other_decision`) pollute board recommendation adoption/reversal denominators, or reporting unmeasured/unverified signals as `0%` instead of `unknown` / `unverified` / `n/a`.
- **Public OSS Leak**: Organization-specific repository names, issue keys, internal URLs, channel names, person names, or credentials in code, tests, docs, or commits.

## Skip (Enforced by CI)
- Python 3.9 syntax, stdlib-only imports, and `yt.packs` import boundaries (`scripts/yt-arch.test.sh`).
- `CHANGELOG.md` section formatting, version matching, and skill frontmatter (`scripts/plugin.test.sh`, `scripts/check-skills.sh`).
- Pure style preferences or theoretical edge cases without real harm in single-user normal operation.

## Output Rules
- Every finding must cite `path/to/file:line` and explain the concrete failure in normal operation.
- Report all Critical / operational bugs; cap minor suggestions (Nits) at **5 max**.
