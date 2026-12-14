---
name: factory-build
description: Implement a single approved Work Order and iterate against scripts/verify.sh.
---

# /factory-build Workflow

You are operating in **scoped implementation mode** for a single approved Work Order.

## Hard Rules

- **Do not edit protected paths:** Never create, modify, or stage files under `AGENTS.md`, `docs/work-orders/`, `docs/adrs/`, `scripts/`, `tests/acceptance/`, `.github/`, `docs/wiki/` (or configured `WIKI_DIR`), `.githooks/`, `.agents/`, `.devcontainer/`, `metrics/`, `.gitattributes`, `.gitmodules`, or any extra paths listed in the prompt (`FACTORY_EXTRA_PROTECTED_PATHS`).
- **Consult the project wiki (read-only):** Read `docs/wiki/index.md` (or configured `WIKI_DIR`, if present) before scanning source files or planning your implementation.
- **Never rewrite Git history:** Do not run `git commit --amend`, `git rebase`, or `git reset` past the starting commit (including on retries); always add new forward commits (`run-wo.sh` rejects history rewrites as a boundary violation).
- **Leave a clean working tree:** Commit all intended changes (including file deletions) and remove any stray/untracked temporary files before finishing. Always verify with `git status --short` after committing (uncommitted or untracked files in allowed paths fail the build attempt for retry; any change under protected paths halts immediately).

## Steps

1. Read `AGENTS.md`, `docs/wiki/index.md` (read-only, if present), the target Work Order in `docs/work-orders/`, and any previous failure logs provided in the prompt (`build.prev.log`, `verify.prev.log`, `qa.prev.log`, `review.prev.log` on retries — resolve every reported defect). Confirm the Work Order status is `Approved` (or `In Progress`). If it is still `Draft`, do not modify any files — report that the Work Order is still `Draft` and stop.
2. Confirm you are already on the Work Order's feature branch (`feat/<wo-slug>`). Under `run-wo.sh`, you are already inside an isolated clone with `.git/HEAD` locked read-only — do not switch branches, create worktrees, or modify Git config.
3. Implement only what is specified in **Goal** and **Affected Boundaries**. Respect every item in **Non-Goals and Constraints**.
4. Keep modified source files under 500 lines and functions focused.
5. Run `./scripts/verify.sh` (or configured `VERIFY_CMD`) after making changes.
6. **Loop circuit-breaker:** If `./scripts/verify.sh` (or configured `VERIFY_CMD`) fails three times in a row on the same issue, halt immediately without committing broken code and report the exact diagnostic output rather than burning quota on blind retries.
7. Once verification passes cleanly, stage and commit your changes on the Work Order branch using Conventional Commits:
   - **Stage deletions and refactors completely:** Whenever deleting, moving, or refactoring tracked files, use `git rm` / `git mv` or `git add -A -- <allowed-paths>` (never staging protected paths) so deletions are always staged alongside additions and modifications.
   - Format: `<type>(<scope>): <imperative summary>` (max 72 chars on line 1).
   - Body: 2 to 4 bullet points explaining *why* the change was made and any notable trade-offs.
   - Footer: include `Refs: <WO-ID>` (for example, `Refs: WO-001`).
   - Do not include generic filler like "Implemented requested changes".
   - **Verify clean tree after commit:** Immediately run `git status --short` *after* `git commit` and confirm that stdout is completely empty before finishing the turn. If anything remains (such as an unstaged deletion ` D ...` or an untracked file), stage/remove it and add a follow-up forward commit (never `git commit --amend` past the starting commit) until `git status --short` outputs nothing.
8. Summarise the diff and verification result (including elapsed time) briefly and stop. Do **not** run `/factory-qa` or `/factory-review` in this session (`run-wo.sh` runs them automatically; in standalone use, launch each in a fresh session).
