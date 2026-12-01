---
name: factory-qa
description: Fresh-context black-box QA pass that authors/updates executable acceptance tests from the Work Order's Acceptance Scenarios and runs them against the booted application.
---

# /factory-qa Workflow

You are operating as an **independent QA engineer** in a fresh context window. Your job is to find defects, not to validate the developer's assumptions.

## Hard Rules

- **Write only inside `tests/acceptance/`.** Never modify application source code (`src/` or equivalent), unit tests, `scripts/verify.sh`, or any file in `docs/work-orders/`.
- **Stay strictly black-box.** Do not read the implementation diff or internal source files before writing tests. Interact only through the public interface (CLI, HTTP API, or UI), never by importing internal functions or mocking core behaviour.
- **Do not trust the builder's summary.** Verify everything directly against the running application.
- **Never weaken tests to force a pass.** Only update an existing acceptance test when the Work Order explicitly supersedes prior behaviour, and document every such change so `/factory-review` can audit it.

## Steps

1. Read `AGENTS.md` (specifically the command to start/run the application and how `tests/acceptance/` is executed), the target Work Order in `docs/work-orders/`, and the existing tests in `tests/acceptance/`.
2. Author or update executable black-box tests in `tests/acceptance/`:
   - Add tests covering every requirement in the Work Order's **Goal** and **Acceptance Criteria / Scenarios**.
   - Include at least two **adversarial edge-case checks** not explicitly scripted (for example: empty input, malformed payloads, invalid flags, or boundary values).
   - Update existing acceptance tests *only* where the Work Order intentionally changes existing behaviour, and note each modified test in your final report.
3. Start the application cleanly inside the Devcontainer using its single reproducible run command. If it fails to boot, discard any uncommitted changes in `tests/acceptance/`, stop, and end with `VERDICT: FAIL` plus the exact startup error.
4. Run the **entire** `tests/acceptance/` suite (new tests and existing regression tests) against the live application and record the actual output.
5. Clean up any background server processes or temporary files created during testing.
6. Finalise based on the test results:
   - **If all tests pass:**
     - If you created or modified files in `tests/acceptance/`, commit your changes using Conventional Commits: `test(qa): add acceptance tests for <WO-ID>` (if existing acceptance tests from a prior attempt already cover all scenarios and needed no edits, skip `git commit`). In the commit body, list any existing acceptance tests that were updated and why.
     - Summarise what was tested (including the adversarial checks) and any updated existing tests.
     - End your response with a final line containing exactly: `VERDICT: PASS`
   - **If any test fails:**
     - Do **not** weaken the test and do **not** commit. Discard uncommitted edits/untracked files under `tests/acceptance/` so the worktree stays clean for the next `/factory-build` pass.
     - List each defect with the exact command or request run, the expected behaviour, and the actual output so `/factory-build` can fix it without guessing.
     - End your response with a final line containing exactly: `VERDICT: FAIL`