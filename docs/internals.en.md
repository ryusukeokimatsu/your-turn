# YOUR TURN!!! Detail Guide: Internals

[日本語](internals.md)

Execution model, trust-boundary assumptions, and the mapping between deterministic code gates and prompt-level instructions.

## Execution Model and Trust Boundaries

- **Round-based execution**: Collection and execution run in explicit chat rounds triggered by user prompts rather than background polling.
- **Monotonic stop-rule floor**: Stop rules stack monotonically across bundled defaults, repository `.your-turn/stop-rules.md` files, and personal additions; personal settings cannot relax lower-layer stop rules.
- **Guardrails and fail-open behavior**: Bundled hooks, approval tokens, and `.your-turn/` files act as guardrails against accidental execution or unapproved retries rather than a security sandbox against a malicious agent. `approval.py --chat-approved` is self-attested, and `.your-turn/` is intended for trusted repositories. Unexpected hook errors fail open to avoid blocking work; `self-check.sh` verifies prerequisites, config syntax, `hooks.json` wiring, and standalone `session-start.sh` output, not runtime fail-open events.
- **Versioning and compatibility**: Version numbers advance on every change with no backward-compatibility guarantee yet.

## Enforcement Mapping

| Rule or Capability | Enforcement Layer | Code & Test Pointers | Prompt Instruction Boundary |
|---|---|---|---|
| **Blocking unapproved merges, force pushes, deploys, and external posts** | Code + prompt | `hooks/stop-gate.sh` · `skills/flow-board/scripts/stop-gate-check.py` · `skills/flow-board/scripts/approval.py` · `scripts/stop-gate.test.sh` — denies enumerated `git merge`, `gh pr merge`, `gh api pulls/*/merge`, force pushes, major deploy CLIs, PR reviews and comments, Issue closes, outbound Slack, Chatwork, or Gmail messages, and attendee Calendar invites without a one-time `~/.local/state/your-turn/approvals/` token, enforcing 40-to-64-hex head SHA binding and `--match-head-commit` / `sha` match at grant and consumption | Unlisted custom CLIs, good-faith `--chat-approved`, semantic policy and scope judgments: [stop-rules.md](../skills/flow-board/references/stop-rules.md) |
| **Blocking forged board replies, ungrounded recommendations, and draftless post approvals** | Code | `skills/flow-board/scripts/board-guard.sh` · `skills/flow-board/scripts/board-guard.test.sh` — denies AI writes to user reply fields and the manual TODO order `userAfter` and `userMovedAt`, future timestamps, ungrounded recommendations, and external-post approvals missing the full outgoing text, including on retries | Evidence quality and prose clarity: `skills/writing/SKILL.md` |
| **Blocking promotion PRs without numbers or an "unmeasured proposal" label** | Code + prompt | `skills/flow-build/scripts/promotion-guard.sh` · `skills/flow-build/scripts/promotion-guard.test.sh` — denies `gh pr create` (and body-changing `gh pr edit`) that changes `skills/`, `hooks/`, or `.your-turn/` when the body has neither an adoption-rate figure nor the 未計測の提案 label; a body that loosens stop conditions needs the adoption rate | Whether to trial it first: "仕組みを共通の既定へ上げる変更" in `skills/flow-board/references/stop-rules.md` |
| **Collection receipts, unverified source surfacing, and overdue check-date detection** | Code + schema + prompt | `skills/flow-board/scripts/board.py` · `skills/flow-board/scripts/board-check.py` · `skills/flow-board/assets/board.html` | MCP invocation steps: `skills/flow-board/playbooks/collect.md` |
| **Adoption and reversal calculation, decision outcomes table, and prose auditing** | Code + human confirmation | `skills/flow-retro/scripts/collect.py` · `skills/flow-retro/scripts/reversals.py` · `skills/flow-retro/scripts/outcomes.py` · `skills/flow-retro/scripts/outcomes.test.sh` · `skills/flow-retro/scripts/metrics.py` | Confirming ambiguous candidates, approving pruning, running blind ablations: `skills/flow-retro/SKILL.md` |
| **Portable export and restore of calibration assets** | Code | `skills/flow-retro/scripts/calibration.py` · `skills/flow-retro/scripts/calibration.test.sh` | Self-contained with SHA-256 manifest and path-traversal checks |
| **Team default injection, default migration, and pre-edit nudges** | Code + prompt | `hooks/session-start.sh` · `skills/writing/scripts/skill-nudge.sh` · `skills/setup/scripts/migrate-defaults.py` | Following injected principles and stop floors: `.your-turn/stop-rules.md` · `.your-turn/principles/` |
| **Setup syntax, wiring, reachability checks, and profile estimation** | Code | `skills/setup/scripts/self-check.sh` · `skills/setup/scripts/estimate-profile.py` | In-session `read_db` reachability check: `skills/setup/SKILL.md` |
