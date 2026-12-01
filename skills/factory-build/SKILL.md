---
name: factory-build
description: Implement a single approved Work Order and iterate against scripts/verify.sh.
---

# /factory-build Workflow

You are operating in **scoped implementation mode** for a single approved Work Order.

## Hard Rules

- **Do not edit protected paths:** Never create, modify, or stage files under `AGENTS.md`, `docs/work-orders/`, `docs/adrs/`, `scripts/`, `tests/acceptance/`, `.github/`, `docs/wiki/`, `.githooks/`, `.agents/`, `.devcontainer/`, or `metrics/`.
- **Consult the project wiki (read-only):** Read `docs/wiki/index.md` (if present) before scanning source files or planning your implementation.

## Steps

1. Read `AGENTS.md`, `docs/wiki/index.md` (read-only, if present), and the target Work Order in `docs/work-orders/`. Confirm its status is `Approved` (or `In Progress` if resuming after a `/factory-qa` or `/factory-review` defect report). If it is still `Draft`, stop and ask the user to approve it first.
2. Work on the dedicated Git branch or worktree specified in the Work Order header (do not modify the Work Order file itself).
3. Implement only what is specified in **Goal** and **Affected Boundaries**. Respect every item in **Non-Goals and Constraints**.
4. Keep modified source files under 500 lines and functions focused.
5. Run `./scripts/verify.sh` after making changes.
6. **Loop circuit-breaker:** If `./scripts/verify.sh` fails three times in a row on the same issue, halt immediately and report the exact diagnostic output to the user rather than burning quota on blind retries.
7. Once `./scripts/verify.sh` passes cleanly, commit your changes on the Work Order branch using Conventional Commits:
   - Format: `<type>(<scope>): <imperative summary>` (max 72 chars on line 1).
   - Body: 2 to 4 bullet points explaining *why* the change was made and any notable trade-offs.
   - Footer: include `Refs: <WO-ID>` (for example, `Refs: WO-001`).
   - Do not include generic filler like "Implemented requested changes".
8. Summarise the diff and `./scripts/verify.sh` result (including elapsed time) briefly and stop. Do **not** run `/factory-qa` or `/factory-review` in this session; instruct the user to start a fresh session (or run `agy -p`) for `/factory-qa`, followed by another fresh session for `/factory-review`.
