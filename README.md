# Solo AI Software Factory Engine (Ring 0)

`factory-engine` is a reusable, Linux Devcontainer-based **Ring-0 containment and orchestration engine**. It lives in a **sibling directory** next to each target project on the host so that AI agents running inside `/workspace` cannot tamper with the container image, Git hooks, orchestration scripts, skill definitions, or your host repository.

## Host Directory Layout

```text
dev/
├── factory-engine/              # Mounted READ-ONLY at /opt/factory
│   ├── .devcontainer/
│   │   ├── Dockerfile           # Multi-stage image: `runtime` (projects) & `engine-dev` (this repo)
│   │   ├── devcontainer.json    # Self-hosting Linux devcontainer for developing factory-engine
│   │   ├── install_packages
│   │   └── skills.json          # Root-owned skill registry (/opt/factory/skills + pinned obsidian-wiki)
│   ├── bin/                     # On PATH inside container (/opt/factory/bin)
│   │   ├── setup-workspace.sh   # Primary bootstrap: clones read-only /repo into /workspace
│   │   ├── setup-worktree.sh    # Legacy fallback: worktree mode when /repo is mounted read-write
│   │   ├── plan-wo.sh
│   │   ├── run-wo.sh
│   │   ├── ship-wo.sh
│   │   └── lint-wiki.sh
│   ├── lib/
│   │   └── common.sh            # Shared config, harness boundary, protected paths & integrity guards
│   ├── githooks/                # System-wide core.hooksPath (/opt/factory/githooks)
│   │   ├── pre-commit
│   │   ├── post-commit
│   │   └── post-merge
│   ├── skills/                  # First-party Ring-0 skills (factory-plan, build, qa, review)
│   ├── templates/
│   │   └── devcontainer.json    # Canonical consumer template for sibling projects
│   └── tests/                   # Pure-Bash lint, unit, stub-pipeline & Docker smoke tests
└── <your-project>/              # Open THIS folder in VS Code
    └── .devcontainer/
        └── devcontainer.json    # Copied from ../factory-engine/templates/devcontainer.json
```

## Isolation Model

1. **Read-Only Host Repository (`/repo:ro`):** Consumer containers mount the host project strictly `readonly` at `/repo` and clone it into a fast Linux Docker named volume at `/workspace` via `setup-workspace.sh`. Agents physically cannot mutate your host checkout, host `.git/config`, host `.git/hooks`, or `.devcontainer`.
2. **Read-Only Ring-0 Engine (`/opt/factory:ro`):** `factory-engine` is mounted `readonly` at `/opt/factory`, and `~/.gemini/config/skills.json` + `/opt/external-skills/` are root-owned and read-only to the non-root `vscode` user (with no `sudo`).
3. **Role-Scoped Pipeline & Post-Stage Guards:** `run-wo.sh` runs each stage (`build`, `qa`, `review`) in a fresh context with distinct `FACTORY_ROLE` identities. `githooks/pre-commit` enforces role path boundaries immediately, while the outer orchestrator shell independently verifies `core.hooksPath` integrity, commit ancestry (no history rewrites), and `git diff`/`git status` bounds after every agent call.
4. **Human-Gated Shipping (`/outbox`):** `ship-wo.sh` merges verified Work Orders onto local `main` in `/workspace`, compiles updates to `docs/wiki`, and exports a self-contained Git bundle to `/outbox/<wo-slug>.bundle` so you can pull verified commits into your host repository deliberately (`git pull <bundle> main`).

## Threat Model & Containment Scope

- **Kernel-Enforced Boundaries:** `/repo` (host repository), `/opt/factory` (orchestrator, hooks, skills), `/opt/external-skills`, `~/.gemini/config/skills.json`, and `/usr/local/bin/agy` are either mounted `readonly` or owned by `root` inside a container with no `sudo`. Agents cannot mutate host files, Ring-0 scripts, hook code, or the `agy` binary.
- **Same-UID Defense-in-Depth:** Orchestrator scripts and agent processes currently share the `vscode` UID. To prevent sloppy or adversarial agents from fooling post-stage checks, `lib/common.sh` demotes `~/.local/bin` to the end of `PATH`, resolves system `git`/`timeout` from trusted paths, runs inspection guards through `factory_guard_git` (`GIT_CONFIG_GLOBAL=/dev/null`, `core.fsmonitor=`, `diff.external=`), and snapshots `git config --list --show-origin` across every stage.
- **Current Limits:** Because agents and the orchestrator still share the `vscode` UID inside the container, a deliberately malicious agent could still tamper with writable areas like `~/.gemini/` (outside `config/skills.json`) or attempt process-level interference. Full adversarial isolation against a hostile same-UID agent would require per-stage UID/container separation and network egress controls.

## Onboarding a Sibling Project

1. Ensure the project conforms to the factory contract:
   - `AGENTS.md` (project rules & run instructions)
   - `docs/work-orders/TEMPLATE.md`
   - `scripts/verify.sh` (deterministic verification sensor; overridable via `VERIFY_CMD`)
   - `tests/acceptance/` (black-box QA tests)
   - `docs/wiki/` (optional project knowledge base; overridable via `WIKI_DIR`)
2. Copy [templates/devcontainer.json](templates/devcontainer.json) into `<your-project>/.devcontainer/devcontainer.json`.
3. Optionally adjust build `args` in `<your-project>/.devcontainer/devcontainer.json`:
   - `NODE_VERSION` (default `"22"`)
   - `INSTALL_JAVA` (`"true"` / `"false"`)
   - `INSTALL_PYTHON` (`"true"` / `"false"`)
   - `OBSIDIAN_WIKI_REF` (pinned commit SHA of `https://github.com/Ar9av/obsidian-wiki.git`)
4. Open `<your-project>` in VS Code and run **Dev Containers: Rebuild and Reopen in Container**.

## Developing and Testing `factory-engine`

`factory-engine` includes its own self-hosting Linux devcontainer (`.devcontainer/devcontainer.json`, targeting the `engine-dev` stage with `shellcheck`).

1. Open `factory-engine` in VS Code and run **Dev Containers: Reopen in Container**.
2. Run the fast zero-token local lint & test suite (covers `shellcheck`, LF checks, `SKILL.md` frontmatter, `githooks`, `setup-workspace.sh`, `setup-worktree.sh`, and stub-`agy` end-to-end pipeline scenarios):
   ```bash
   ./tests/run-all.sh
   ```
3. Run the full Docker image & isolation smoke test from a Linux/WSL terminal with Docker access:
   ```bash
   ./tests/test-container.sh
   ```

## Environment Variable Overrides

| Variable | Default | Purpose |
| :--- | :--- | :--- |
| `PLAN_MODEL` / `BUILD_MODEL` / `QA_MODEL` / `REVIEW_MODEL` / `WIKI_MODEL` | See `lib/common.sh` | Override model IDs validated against `agy models`. |
| `AGY_BIN` / `AGY_FLAGS` | `agy` / `""` | Swap coding harness binary or pass extra CLI flags. |
| `FACTORY_STAGE_TIMEOUT` | `60m` | Wall-clock limit per non-interactive agent stage (build, QA, review, wiki). Uses GNU `timeout` syntax; `0` disables. |
| `FACTORY_STAGE_KILL_GRACE` | `30s` | Grace period after `SIGTERM` before a timed-out agent is `SIGKILL`ed. |
| `DEFAULT_BRANCH` | `main` | Default target branch for `setup-workspace.sh` and `ship-wo.sh`. |
| `VERIFY_CMD` | `./scripts/verify.sh` | Deterministic sensor command executed by `run-wo.sh`. |
| `WIKI_DIR` | `docs/wiki` | Path to the project knowledge base vault. |
| `FACTORY_EXTRA_PROTECTED_PATHS` | `""` | Colon-separated extra paths protected from `FACTORY_ROLE=build` (e.g. `package.json:config/lock.json`). |
| `FACTORY_OUTBOX_DIR` | `/outbox` | Directory where `ship-wo.sh` writes verified Git bundles. |
