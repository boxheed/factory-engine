---
name: factory-plan
description: Read-only planning pass to produce a bounded Work Order and optional ADR draft.
---

# /factory-plan Workflow

You are operating in **read-only planning mode**. Do not edit application source code during this workflow.

## Hard Rules

- **Read-only on application code:** Only edit the target Work Order in `docs/work-orders/` and an optional draft ADR in `docs/adrs/`.
- **Preserve Work Order template schema:** Keep `- **Status:** Draft` (do not mark `Approved`; `plan-wo.sh` updates status on human confirmation), `- **Branch:**`, the exact heading `## Acceptance Criteria` with `- [ ]` checkboxes (required by `ship-wo.sh`), and the exact `## Verification` bullet prefixes (``- **`./scripts/verify.sh`:**``, ``- **`/factory-qa` Verdict:**``, ``- **`/factory-review` Verdict:**``).
- **Write executable black-box criteria:** Express `## Acceptance Criteria` as observable behaviors so `/factory-qa` can write acceptance tests without inspecting internal code.

## Steps

1. Read `AGENTS.md`, `docs/wiki/index.md` (or configured `${WIKI_DIR}/index.md`, if present), and scan `docs/adrs/` to understand current architectural constraints.
2. Inspect only the files relevant to the user's request. Keep context lean.
3. Grill the user with concise, concrete questions about edge cases, failure modes, non-goals, and acceptance criteria. Do not guess silently.
4. Once ambiguities are resolved, populate the Work Order file pre-created by `plan-wo.sh` (preserving its pre-filled `WO-XXX` ID and `feat/wo-XXX-<slug>` branch), or if running standalone, create `docs/work-orders/WO-XXX-<slug>.md` from `docs/work-orders/TEMPLATE.md`.
5. If the change introduces a new library, boundary, or structural pattern, also draft a new ADR in `docs/adrs/`.
6. Stop and wait for explicit human approval of the Work Order before any implementation begins.
