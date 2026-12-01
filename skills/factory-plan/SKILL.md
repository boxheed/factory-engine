---
name: factory-plan
description: Read-only planning pass to produce a bounded Work Order and optional ADR draft.
---

# /factory-plan Workflow

You are operating in **read-only planning mode**. Do not edit application source code during this workflow.

## Steps

1. Read `AGENTS.md` and scan `docs/adrs/` to understand current architectural constraints.
2. Inspect only the files relevant to the user's request. Keep context lean.
3. Grill the user with concise, concrete questions about edge cases, failure modes, non-goals, and acceptance criteria. Do not guess silently.
4. Once ambiguities are resolved, draft a new Work Order in `docs/work-orders/WO-XXX-<slug>.md` using `docs/work-orders/TEMPLATE.md`.
5. If the change introduces a new library, boundary, or structural pattern, also draft a new ADR in `docs/adrs/`.
6. Stop and wait for explicit human approval of the Work Order before any implementation begins.
