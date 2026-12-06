# YOUR TURN!!! Detail Guide: Item Lifecycle

[日本語](lifecycle.md)

How a single PR merge decision `acme/payments#42` moves through four stages from collection to upstream execution and calibration, along with the data written at each stage.

## Four-Stage Flow

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../images/lifecycle-en-dark.svg">
    <img src="../images/lifecycle-en-light.svg" width="100%" alt="Single decision item lifecycle">
  </picture>
</p>

## Data Written at Each Stage

| Stage | Inputs, Checks, and Stored Data |
|---|---|
| **1. Collection & receipt** | `board.py receipt` records check timestamps, item counts, and any `unverified` sources in `items/_receipt`, and `board.py writes` creates `items/pr-acme-payments-42` with `column: "you"` and target `state` |
| **2. Grounding & reply save** | `detail` stores `Recommended: Merge`, `Sources: https://github.com/acme/payments/pull/42`, `Proof step: 4`, and `Risk: Low`, validated by `board-guard.sh`. Clicking `Save reply` in `board.html` writes `reply`, `repliedAt`, and `replies[]` |
| **3. Token grant & gated execution** | On "Replied", `approval.py grant --from-board` verifies unhandled `repliedAt`, target match, and live PR head SHA match to issue a one-time head-SHA-bound token under `~/.local/state/your-turn/approvals/`; `stop-gate.sh` and `stop-gate-check.py` verify `--match-head-commit <sha>` and live PR head match before allowing execution once |
| **4. Upstream state & calibration** | GitHub records the merge commit and the board item updates to `handledAt = repliedAt` and `column: "done"`. After 7 days, `reversals.py` checks for reverts and `calibration.py digest` updates `calibration-digest.json` |
