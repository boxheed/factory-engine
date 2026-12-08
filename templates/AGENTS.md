# Project Agent Guide

Brief one-line description of this repository, language/runtime, and primary entrypoint.

## Architecture & Context

- **Architecture Decision Records:** `docs/adrs/`
- **Project Knowledge Base (read-only during `/factory-build`):** `docs/wiki/index.md`
- **Work Orders:** `docs/work-orders/`

## Commands

- **Start / run the application** (required by `/factory-qa`):
  ```bash
  # Replace with your single reproducible start/run command (e.g., npm start, ./gradlew run, python -m app)
  ```
- **Deterministic verification sensor** (must be executable, non-interactive, and exit `0` on pass):
  ```bash
  ./scripts/verify.sh
  ```
- **Black-box acceptance tests** (executed by `/factory-qa`):
  ```bash
  # Replace with your acceptance suite command (e.g., for t in tests/acceptance/*.sh; do "$t"; done)
  ```

## Boundaries & Conventions

- Keep modified source files focused and under **500 lines**.
- Use Conventional Commits (`<type>(<scope>): <imperative summary>`) with a concise bullet body explaining *why* and `Refs: WO-XXX` when working on a Work Order.
- During `/factory-build`, never edit protected paths (`AGENTS.md`, `docs/work-orders/`, `docs/adrs/`, `scripts/`, `tests/acceptance/`, `.github/`, `docs/wiki/`, `.githooks/`, `.agents/`, `.devcontainer/`, `metrics/`, `.gitattributes`, `.gitmodules`).
