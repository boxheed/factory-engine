# `factory-engine` Agent Guide

`factory-engine` is the Ring-0 Linux devcontainer and orchestration engine mounted read-only at `/opt/factory` inside consumer project containers. See [README.md](README.md) for usage/env vars and [docs/SECURITY.md](docs/SECURITY.md) for the threat model.

## Repository Map

- `lib/common.sh` — Single source of truth for config defaults, `FACTORY_PROTECTED_PATHS`, `factory_guard_git`, per-stage UID permissions, and HMAC helpers.
- `bin/` — Unified front-door CLI (`factory` — `status`, `next`, `logs`, `diff`, `shell`, `unship`, `stats`, and wrappers) and orchestration CLIs (`init-project.sh`, `upgrade-project.sh`, `pull-outbox.sh`, `export-outbox.sh`, `setup-container.sh`, `setup-workspace.sh`, `sync-from-host.sh`, `plan-wo.sh`, `run-wo.sh`, `clean-wo.sh`, `ship-wo.sh`, `seed-wiki.sh`, `lint-wiki.sh`, `check-updates.sh`).
- `completions/` — State-aware Pure Bash tab completion (`completions/factory.bash`).
- `githooks/pre-commit` — System-wide `core.hooksPath` hook enforcing `FACTORY_ROLE` path bounds.
- `skills/*/SKILL.md` — First-party Ring-0 skills (`factory-plan`, `factory-build`, `factory-qa`, `factory-review`, `factory-onboard`).
- `.devcontainer/` — Multi-stage `Dockerfile` (`runtime` & `engine-dev`), root-owned `run-stage` launcher, and `skills.json` registry.
- `templates/` — Canonical consumer templates (`devcontainer.json`, `AGENTS.md`, `work-order-TEMPLATE.md`).
- `docs/` — Setup guide (`docs/GETTING-STARTED.md`), greenfield tutorial (`docs/WALKTHROUGH.md`), brownfield onboarding guide (`docs/BROWNFIELD.md`), and security reference (`docs/SECURITY.md`).
- `tests/` — Pure-Bash lint, unit, stub-pipeline, and Docker isolation smoke suites plus `fixtures/sample-project/`.

## Verification Commands

- **Fast local suite** (`lint`, `test-hooks`, `test-pipeline`, `test-workspace`):
  ```bash
  REQUIRE_SHELLCHECK=1 ./tests/run-all.sh
  ```
  From hosts without Linux `bash`/`shellcheck`, run inside `factory-engine:test-dev`:
  ```bash
  docker run --rm -v "${PWD}:/workspaces/factory-engine:ro" -e REQUIRE_SHELLCHECK=1 factory-engine:test-dev bash /workspaces/factory-engine/tests/run-all.sh
  ```
- **Docker & multi-UID smoke test** (required after changes to `.devcontainer/*`, `lib/common.sh` UID/permission logic, `bin/run-wo.sh`, `bin/ship-wo.sh`, `bin/lint-wiki.sh`, or `skills/`):
  ```bash
  ./tests/test-container.sh
  ```

## Coding & Testing Rules

- **Pure Bash & formatting:** Use `#!/usr/bin/env bash` with `set -euo pipefail`, **2-space indentation**, **strict LF line endings** (CRLF fails `tests/lint.sh`), and a trailing newline on all text files.
- **Zero-token tests:** Never invoke real `agy` in automated tests; use the `AGY_BIN` stub pattern in `tests/test-pipeline.sh` and `tests/runtime-smoke-inner.sh`.
- **`shellcheck` hygiene:** Run `shellcheck -S warning -x -P "${ENGINE_ROOT}"`; annotate sourced scripts relative to repo root (e.g., `# shellcheck source=lib/common.sh`).
- **Security hygiene:** Use `factory_guard_git` / `$_FACTORY_GIT_BIN` for orchestrator inspection and rollback, and `find ... ! -type l` for all permission/ownership traversal.

## Cross-File Couplings & Invariants

- **`FACTORY_PROTECTED_PATHS` (`lib/common.sh`):** Consumed by `githooks/pre-commit` and `bin/run-wo.sh`. Updates must stay synced with `tests/test-hooks.sh`, `skills/factory-build/SKILL.md`, and `skills/factory-review/SKILL.md`.
- **Default model IDs (`lib/common.sh`):** Changes to `PLAN_MODEL`, `BUILD_MODEL`, `QA_MODEL`, `REVIEW_MODEL`, or `WIKI_MODEL` must also update the stub `agy models` output in `tests/test-pipeline.sh` and `tests/runtime-smoke-inner.sh`.
- **Skills (`skills/<name>/SKILL.md`):** Frontmatter `name` must match the directory name and include `description` (`tests/lint.sh`). Adding or renaming a first-party skill requires updating the hardcoded list in `tests/runtime-smoke-inner.sh`.
- **Container capabilities & `skills.json` (`.devcontainer/`, `templates/devcontainer.json`):** Changing `runArgs` capabilities or `.devcontainer/skills.json` structure requires updating `CapBnd` (`00000000200000c1`) and `jq '.entries | length == 2'` assertions in `tests/runtime-smoke-inner.sh`, plus `runArgs` in `tests/test-container.sh`.
- **Work Order parser contract (`bin/plan-wo.sh`, `bin/run-wo.sh`, `bin/ship-wo.sh`):** Scripts match exact markers (`WO-000`, `feat/wo-000-short-name`, `- **Status:**`, `## Acceptance Criteria`, `- [ ]`, and `## Verification` bullet prefixes). Keep `skills/factory-plan/SKILL.md`, `templates/work-order-TEMPLATE.md`, and `tests/fixtures/sample-project/docs/work-orders/TEMPLATE.md` aligned.
- **Shared `FACTORY_ROLE=review`:** Read-only `bin/lint-wiki.sh` also runs under `FACTORY_ROLE=review` (with `$WIKI_MODEL`). Test stubs for `review` must distinguish `factory-review` runs from `lint-wiki.sh` (e.g., by checking `$PROMPT_ARG`).
- **Static lint scope (`tests/lint.sh`):** Scans `bin/*.sh`, `bin/factory`, `completions/*.bash`, `lib/*.sh`, `githooks/*`, `tests/*.sh`, `.devcontainer/install_packages`, `.devcontainer/run-stage` (for LF/syntax/`shellcheck`), `skills/*/SKILL.md` (frontmatter), doc/skill/template files (`AGENTS.md`, `README.md`, `docs/*.md`, `skills/*/SKILL.md`, `templates/*`, fixture docs for LF and trailing newlines), and Work Order templates (required parser markers). Add any new extensionless script to `SHELL_FILES`.

## Commits

- Use Conventional Commits (`feat(...)`, `fix(...)`, `docs(...)`, `chore(...)`) with an imperative subject line and concise bullet body.
