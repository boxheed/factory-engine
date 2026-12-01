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
2. Inspect the branch commits and full diff (`git log main..HEAD` and `git diff main...HEAD`), covering both `/factory-build`'s implementation commits and `/factory-qa`'s `tests/acceptance/` commit.
3. Audit the changes across five checks:
   - **Spec compliance:** Does `/factory-build`'s diff satisfy every item in the Work Order's Goal and Definition of Done without violating Non-Goals?
   - **QA acceptance audit:** Inspect `/factory-qa`'s `tests/acceptance/` commit alongside `/factory-build`'s code diff to confirm every Acceptance Scenario is genuinely tested, and flag any weakened assertions, missing scenarios, or unjustified modifications to existing acceptance tests.
   - **Architecture and drift:** Do the changes align with `docs/wiki/index.md` and existing ADRs, and stay under the 500-line file limit?
   - **Security and boundaries:** Are there hardcoded secrets, missing input validation, unapproved dependencies, or edits to protected paths (`AGENTS.md`, `docs/work-orders/`, `docs/adrs/`, `scripts/`, `.github/`, `docs/wiki/`, `.githooks/`, `.agents/`, `.devcontainer/`, `metrics/`)?
   - **Verification evidence:** Confirm `./scripts/verify.sh` output is present and green.
4. Return a direct, structured review listing concrete file/line issues in priority order without padding with generic praise. End your response with a final line containing exactly: `VERDICT: APPROVE`, `VERDICT: REQUEST CHANGES`, or `VERDICT: BLOCK`.
