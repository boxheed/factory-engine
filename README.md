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
│   │   ├── run-stage            # Root-owned one-way sudo stage runner (ephemeral HOME + setpriv)
│   │   └── skills.json          # Root-owned skill registry (/opt/factory/skills + pinned obsidian-wiki)
│   ├── .github/
│   │   ├── dependabot.yml       # Weekly grouped PRs for Docker base digest & GitHub Actions
│   │   └── workflows/
│   │       ├── ci.yml           # Lint, unit/stub tests & Docker isolation smoke tests
│   │       └── maintenance.yml  # Weekly --no-cache rebuild, osv-scanner CVE scan & update alerts
│   ├── bin/                     # On PATH inside container (/opt/factory/bin)
│   │   ├── setup-workspace.sh   # Bootstraps /workspace by cloning read-only /repo
│   │   ├── sync-from-host.sh    # Fast-forwards current (or named) branch from read-only host
│   │   ├── plan-wo.sh           # Interactive Work Order creation & approval
│   │   ├── run-wo.sh            # Role-isolated Build -> Verify -> QA -> Review pipeline
│   │   ├── ship-wo.sh           # Human-gated merge, wiki compile, log archive & /outbox bundle
│   │   ├── lint-wiki.sh         # Read-only or --fix obsidian-wiki health pass
│   │   └── check-updates.sh     # Checks agy CLI, obsidian-wiki SHA & base image freshness
│   ├── docs/
│   │   └── SECURITY.md          # Threat model, UID/Git isolation, HMAC lifecycle & non-goals
│   ├── lib/
│   │   └── common.sh            # Shared config, UID/Git guards, HMAC signing & harness boundary
│   ├── githooks/                # System-wide core.hooksPath (/opt/factory/githooks)
│   │   └── pre-commit
│   ├── skills/                  # First-party Ring-0 skills (factory-plan, build, qa, review)
│   ├── templates/
│   │   └── devcontainer.json    # Canonical consumer template for sibling projects
│   ├── tests/                   # Pure-Bash lint, unit, stub-pipeline & Docker smoke tests
│   └── AGENTS.md                # Guide, verification commands & invariants for repo agents
└── <your-project>/              # Open THIS folder in VS Code
    └── .devcontainer/
        └── devcontainer.json    # Copied from ../factory-engine/templates/devcontainer.json
```

## Isolation Model

1. **Read-Only Host Repository (`/repo:ro`):** Consumer containers mount your host checkout `readonly` at `/repo` and clone it into a fast Linux Docker volume at `/workspace` via `setup-workspace.sh`.
2. **Read-Only Ring-0 Engine (`/opt/factory:ro`):** `factory-engine` is mounted `readonly`, while `/etc/factory/skills.json`, `/opt/external-skills/`, `/usr/local/bin/agy`, and `/usr/local/libexec/factory/run-stage` are `root`-owned read-only.
3. **Per-Stage UID Isolation & Hardened Clones:** `run-wo.sh` creates an isolated local clone per Work Order and runs `build`, `qa`, `review`, and `wiki` under separate unprivileged `factory-*` UIDs (via one-way `sudo` with zero `root` escalation), each with `NoNewPrivs: 1` and a fresh ephemeral `HOME`. Kernel permissions, `githooks/pre-commit`, and post-stage guards enforce role path bounds.
4. **HMAC-Signed Provenance & Human-Gated Shipping (`/outbox`):** `run-wo.sh` signs `trailers.txt` with an auto-generated, orchestrator-private HMAC-SHA256 key (`~/.factory/hmac.key`). `ship-wo.sh` verifies `trailers.txt.hmac`, merges onto local `main`, compiles `docs/wiki`, archives logs, and exports `/outbox/<wo-slug>.bundle` for deliberate host pull.

For the full threat model, UID/Git permission matrix, container capability hardening, HMAC rebuild behavior, supply-chain automation, and deliberate non-goals, see **[docs/SECURITY.md](docs/SECURITY.md)**.

## Daily Workflow

1. **First-time `agy` sign-in (or after container rebuilds):**
   Open a terminal inside the project devcontainer and run `agy` once to complete interactive OAuth login (or set `GEMINI_API_KEY`). Stage runs copy allowlisted auth files automatically into each stage's ephemeral `HOME`.
2. **Plan a Work Order:**
   ```bash
   plan-wo.sh csv-export
   ```
   Inside `agy`, run `/factory-plan docs/work-orders/WO-001-csv-export.md`, then exit and confirm approval to commit the Work Order.
3. **Run the automated factory pipeline (`build` -> `verify.sh` -> `qa` -> `review`):**
   ```bash
   run-wo.sh docs/work-orders/WO-001-csv-export.md
   ```
   By default, `run-wo.sh` automatically retries retryable engineering defects (`verify.sh` failure, QA `FAIL`, or Review `REQUEST CHANGES`) up to `FACTORY_MAX_ATTEMPTS` (`3`), rotating prior logs (`verify.prev.log`, `qa.prev.log`, `review.prev.log`) into the next attempt while halting immediately on boundary violations, `VERDICT: BLOCK`, or timeouts. Override per run with `--max-attempts N` (e.g. `run-wo.sh --max-attempts 1 ...`).
4. **Ship locally and pull onto your host:**
   ```bash
   ship-wo.sh docs/work-orders/WO-001-csv-export.md
   ```
   From your host checkout (or bind-mounted outbox), pull the verified bundle:
   ```bash
   git pull <path-to-bundle>/wo-001-csv-export.bundle main
   ```
5. **Sync new host commits into `/workspace` & run upkeep:**
   ```bash
   sync-from-host.sh            # fast-forwards current branch (e.g. main or develop) from host
   lint-wiki.sh                 # or lint-wiki.sh --fix
   check-updates.sh             # check agy, obsidian-wiki & base image freshness
   ```

## Onboarding a Sibling Project

1. Ensure the project conforms to the factory contract:
   - `AGENTS.md` (project rules & run instructions)
   - `docs/work-orders/TEMPLATE.md`
   - `scripts/verify.sh` (deterministic verification sensor; overridable via `VERIFY_CMD`)
   - `tests/acceptance/` (black-box QA tests)
   - `docs/wiki/` (optional project knowledge base; overridable via `WIKI_DIR`)
2. Copy [templates/devcontainer.json](templates/devcontainer.json) into `<your-project>/.devcontainer/devcontainer.json`.
3. Optionally adjust build `args` in `<your-project>/.devcontainer/devcontainer.json`:
   - `INSTALL_JAVA` (`"true"` / `"false"`)
   - `INSTALL_PYTHON` (`"true"` / `"false"`)
   - `OBSIDIAN_WIKI_REF` (pinned commit SHA of `https://github.com/Ar9av/obsidian-wiki.git`; base Node 22 image digest is pinned in `.devcontainer/Dockerfile`)
4. Open `<your-project>` in VS Code and run **Dev Containers: Rebuild and Reopen in Container**.

## Developing and Testing `factory-engine`

`factory-engine` includes its own self-hosting Linux devcontainer (`.devcontainer/devcontainer.json`, targeting the `engine-dev` stage with `shellcheck`).

1. Open `factory-engine` in VS Code and run **Dev Containers: Reopen in Container**.
2. Run the fast zero-token local lint & test suite (`shellcheck`, LF checks, `SKILL.md` frontmatter, `githooks`, `setup-workspace.sh`, and stub-`agy` end-to-end pipeline scenarios):
   ```bash
   ./tests/run-all.sh
   ```
3. Run the full Docker image & multi-UID isolation smoke test from a Linux/WSL terminal with Docker access:
   ```bash
   ./tests/test-container.sh
   ```

## Environment Variable Overrides

| Variable | Default | Purpose |
| :--- | :--- | :--- |
| `PLAN_MODEL` / `BUILD_MODEL` / `QA_MODEL` / `REVIEW_MODEL` / `WIKI_MODEL` | See `lib/common.sh` | Override model IDs validated against `agy models`. |
| `AGY_BIN` / `AGY_FLAGS` | `agy` / `""` | Swap coding harness binary or pass extra CLI flags. |
| `FACTORY_ISOLATE_UID` | `auto` | Per-stage UID isolation (`auto`, `1`, or `0`). `auto` activates whenever `run-stage` is runnable via one-way `sudo`. |
| `FACTORY_AUTH_COPY_PATHS` | `.gemini/antigravity-cli:...` | Colon-separated `$HOME`-relative auth files/dirs copied into each stage's ephemeral `HOME` (customization dirs and keys skipped). |
| `FACTORY_STAGE_TIMEOUT` | `60m` | Wall-clock limit per non-interactive agent stage (build, QA, review, wiki). Uses GNU `timeout` syntax; `0` disables. |
| `FACTORY_STAGE_KILL_GRACE` | `30s` | Grace period after `SIGTERM` before a timed-out agent is `SIGKILL`ed. |
| `FACTORY_MAX_ATTEMPTS` | `3` | Default attempt limit per `run-wo.sh` invocation (overridable via `--max-attempts N`). |
| `DEFAULT_BRANCH` | `main` | Default target branch for `setup-workspace.sh` and `ship-wo.sh`. |
| `VERIFY_CMD` | `./scripts/verify.sh` | Deterministic sensor command executed by `run-wo.sh`. |
| `WIKI_DIR` | `docs/wiki` | Path to the project knowledge base vault. |
| `FACTORY_EXTRA_PROTECTED_PATHS` | `""` | Colon-separated extra paths protected from `FACTORY_ROLE=build` (e.g. `package.json:config/lock.json`). |
| `FACTORY_HMAC_KEY_FILE` | `~/.factory/hmac.key` | Orchestrator-private HMAC-SHA256 key used to sign and verify `trailers.txt`. |
| `FACTORY_REQUIRE_HMAC` | `1` | Require valid `trailers.txt.hmac` and approved verdicts in `ship-wo.sh` (`0` disables). |
| `FACTORY_OUTBOX_DIR` | `/outbox` | Directory where `ship-wo.sh` writes verified Git bundles. |
