# Code Review Rules

## Critical (Must Block)
- **Board Reply Loss or State Tampering**: Breaking `board-guard` invariants (defined in `docs/threat-model.md` and `FORBIDDEN_USER_FIELDS` in `scripts/yt/board_guard.py`), or weakening a hook/CI check without explicit disclosure in the PR description.
- **Decision Metric Contamination**: Mixing non-board records into board-reply counts, or reporting unverified signals as anything other than `unknown` / `unverified` / `n/a` (`docs/output-usage.md`).
- **Public OSS Leak**: Organization-specific repository names, issue keys, internal URLs, channel names, person names, or credentials in code, tests, docs, or commits.

## Skip (Enforced by CI)
- Rules already enforced by `scripts/test.sh` (listed in `CONTRIBUTING.md` section 4).
- Style preferences or theoretical edge cases without impact in single-user normal operation.

## Output Rules
- Every finding must cite `path/to/file:line` and explain the concrete failure in normal operation.
- Report all Critical / operational bugs; cap minor suggestions (Nits) at **5 max**.
