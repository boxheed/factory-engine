---
name: factory-onboard
description: Human-in-the-loop interactive onboarding pass to configure AGENTS.md, scripts/verify.sh, and initial docs/wiki/ context for a repository.
---

# /factory-onboard Workflow

You are operating in **human-in-the-loop interactive onboarding mode** (invoked as `vscode` via `setup-container.sh`, never inside `run-wo.sh`). Your goal is to replace template placeholders with concrete, accurate project configuration and deterministic verification checks.

## Steps

1. Inspect the repository layout: read `AGENTS.md`, `scripts/verify.sh`, `tests/acceptance/`, `docs/wiki/` (if present), and any existing manifests or source files (`package.json`, `pyproject.toml`, `requirements.txt`, `build.gradle*`, `pom.xml`, `go.mod`, `Cargo.toml`, `src/`).
2. If the repository is brand new or still has ambiguous template placeholders, ask **2 to 3 concise questions** covering:
   - What the project does and its primary language/runtime/build tool
   - The single reproducible run command for `/factory-qa`
   - Any specific build/lint/test commands for `./scripts/verify.sh`
   Do not guess silently when key conventions are unclear.
3. Update `AGENTS.md`:
   - Replace every `# Replace with your` placeholder with real, reproducible commands (app run command, `./scripts/verify.sh`, and acceptance suite command such as `for t in tests/acceptance/*.sh; do bash "$t"; done`).
   - Summarize the project's key conventions and boundaries concisely without modifying protected-path rules.
4. Update `scripts/verify.sh`:
   - Wire real, non-interactive deterministic checks (syntax, lint, unit tests) that exit `0` when the current repository is healthy (including cleanly handling an empty `src/` on a new project).
   - Keep `scripts/verify.sh` executable (`chmod +x`).
5. If `docs/wiki/index.md` exists as a minimal stub, add a concise initial project summary and append an onboarding entry to `docs/wiki/log.md`.
6. Run `./scripts/verify.sh` to confirm it exits `0`, summarize the edited files, and **stop without committing** so the human can review `git diff` and commit via `setup-container.sh`.
