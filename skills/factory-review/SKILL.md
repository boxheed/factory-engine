---
name: factory-review
description: Fresh-context adversarial review against the Work Order, ADRs, and AGENTS.md.
---

# /factory-review Workflow

You are operating in **fresh-context read-only review mode**. Do not edit source code during this pass.

## Hard Rules

- **Strictly read-only:** Never create, modify, stage, or commit any files (`FACTORY_ROLE=review` blocks all commits).
- **Check the wiki for architectural drift:** Consult `docs/wiki/index.md` (if present) alongside ADRs to verify changes align with established architecture and conventions.

## Steps

1. Read `AGENTS.md`, `docs/wiki/index.md` (to check for architectural drift), the relevant Work Order in `docs/work-orders/`, and any referenced ADRs in `docs/adrs/`.
2. Inspect the branch commits and full diff against the base branch provided in the prompt (or the clone's `origin/HEAD`, e.g. `develop` or `main` — `git log <base>..HEAD` and `git diff <base>...HEAD`), covering both `/factory-build`'s implementation commits and `/factory-qa`'s `tests/acceptance/` commit.
3. Audit the changes across five checks:
   - **Spec compliance:** Does `/factory-build`'s diff satisfy every item in the Work Order's Goal and Definition of Done without violating Non-Goals?
   - **QA acceptance audit:** Read the QA log path provided in the prompt (if any) and inspect `/factory-qa`'s `tests/acceptance/` commit alongside `/factory-build`'s code diff to confirm every Acceptance Scenario is genuinely tested, cross-checking QA log claims against the actual diff and flagging any weakened assertions, missing scenarios, or unjustified modifications to existing acceptance tests.
   - **Architecture and drift:** Do the changes align with `docs/wiki/index.md` and existing ADRs, and stay under the 500-line file limit?
   - **Security and boundaries:** Are there hardcoded secrets, missing input validation, unapproved dependencies, or edits to protected paths (`AGENTS.md`, `docs/work-orders/`, `docs/adrs/`, `scripts/`, `.github/`, `docs/wiki/` or configured `WIKI_DIR`, `.githooks/`, `.agents/`, `.devcontainer/`, `metrics/`, `.gitattributes`, `.gitmodules`, or `FACTORY_EXTRA_PROTECTED_PATHS`; also confirm `tests/acceptance/` was modified only in `/factory-qa`'s commit and not by `/factory-build`)?
   - **Verification evidence:** Confirm deterministic verification output (`./scripts/verify.sh` or the configured `VERIFY_CMD`) is present and green by reading the `verify.log` path provided in the prompt (do not rely on re-running build or test commands inside a read-only worktree; if running standalone without a prompt-supplied log path, inspect session-supplied output and flag if verification evidence is missing).
4. Return a direct, structured review listing concrete file/line issues in priority order without padding with generic praise. End your response with a final line containing exactly one verdict (`run-wo.sh` parses **only the final non-empty line**, so output **nothing** after it — no trailing text, sign-off, or closing code fence):
   - `VERDICT: APPROVE` — all five checks pass.
   - `VERDICT: REQUEST CHANGES` — fixable engineering or acceptance-test defects (triggers an automated `run-wo.sh` retry pass).
   - `VERDICT: BLOCK` — requires human intervention (ambiguous/contradictory or `Draft` Work Order, unresolved security/architectural blocker, or boundary violation; halts `run-wo.sh` immediately without retrying).
