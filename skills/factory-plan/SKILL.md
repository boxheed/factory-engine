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

## Planning Loop

Work like a senior engineer scoping a change — collaborative, grounded in the codebase, and bounded (never a fixed questionnaire and never an endless Q&A spiral).

1. **Orient & Frame:**
   - Read `AGENTS.md`, `docs/wiki/index.md` (or configured `${WIKI_DIR}/index.md`, if present), and scan `docs/adrs/` to understand current architectural constraints.
   - Inspect only the files relevant to the user's request. Keep context lean.
   - Briefly share what you found in the codebase that constrains the change, and map out the specific open areas (if any) that need to be settled before drafting so the user sees the shape of the discussion upfront.

2. **Focused Discovery (bounded — typically 0–2 rounds):**
   - Ask only about **material decisions** that genuinely change behavior, boundaries, failure modes, or risk. Skip questioning altogether if the request is already clear and conflict-free.
   - For minor or easily reversible details, **propose a concrete default** instead of asking an open-ended question, and record assumed defaults explicitly in the draft Work Order so the user can accept or override them in one pass.
   - After each user response, **re-analyze the answers in context**: inspect any newly implicated code, wiki pages, or ADRs, and check for contradictions with existing code, ADRs, `AGENTS.md`, or earlier answers.
   - Only ask a follow-up if re-analysis uncovers a genuine contradiction, new risk, or unresolved contract ambiguity — never to polish trivial details.

3. **Know When to Break Out of Q&A:**
   - **Material problems / unresolved tension:** If significant contradictions or core design questions remain after ~2 rounds (or are too big to settle on the fly), stop asking questions. Clearly list the unresolved problems/trade-offs and ask whether the user wants to reconcile them now or pause to think further (leaving the Work Order in `Draft` — the user can exit and decline approval in `plan-wo.sh`).
   - **Oversized scope:** If the change is growing too broad for a single autonomous `run-wo.sh` pass (e.g., multiple independent features, a prerequisite refactor plus new behavior, or too many moving parts for clean black-box QA), say so plainly, propose how to slice it into sequential Work Orders, and ask whether to narrow this Work Order to Slice 1.

4. **Draft & Confirm:**
   - Once converged, populate the Work Order file pre-created by `plan-wo.sh` (preserving its pre-filled `WO-XXX` ID and `feat/wo-XXX-<slug>` branch), or if running standalone, create `docs/work-orders/WO-XXX-<slug>.md` from `docs/work-orders/TEMPLATE.md`.
   - If the change introduces a new library, boundary, or structural pattern, also draft a new ADR in `docs/adrs/`.
   - Stop and wait for explicit human approval of the Work Order before any implementation begins.
