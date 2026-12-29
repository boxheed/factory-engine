# Solo AI Software Factory Engine (Ring 0)

`factory-engine` is a reusable, Linux Devcontainer-based **Ring-0 containment and orchestration engine**. It lives in a **sibling directory** next to each target project on the host so that AI agents running inside `/workspace` cannot tamper with the container image, Git hooks, orchestration scripts, skill definitions, or your host repository.

New here? Follow **[docs/GETTING-STARTED.md](docs/GETTING-STARTED.md)** for the overview, **[docs/WALKTHROUGH.md](docs/WALKTHROUGH.md)** for a greenfield worked example, **[docs/BROWNFIELD.md](docs/BROWNFIELD.md)** for onboarding an existing repository, or **[docs/SECURITY.md](docs/SECURITY.md)** for the security architecture.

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
│   │   ├── factory              # Unified front-door CLI (status, next, logs, diff, wrappers)
│   │   ├── init-project.sh      # Host bootstrapper to scaffold/onboard a sibling project
│   │   ├── upgrade-project.sh   # Host helper to audit/upgrade existing projects safely
│   │   ├── pull-outbox.sh       # Host helper to pull shipped/exported /outbox bundles safely
│   │   ├── export-outbox.sh     # Export non-WO commits (onboarding, wiki) to /outbox bundle
│   │   ├── setup-container.sh   # Guided container onboarding (Git identity, agy login, contract check)
│   │   ├── setup-workspace.sh   # Bootstraps /workspace by cloning read-only /repo
│   │   ├── sync-from-host.sh    # Fast-forwards current (or named) branch from read-only host
│   │   ├── plan-wo.sh           # Interactive Work Order creation & approval
│   │   ├── run-wo.sh            # Role-isolated Build -> Verify -> QA -> Review pipeline
│   │   ├── clean-wo.sh          # Safely clean stalled/abandoned worktrees, logs & branches
│   │   ├── ship-wo.sh           # Human-gated merge, wiki compile, log archive & /outbox bundle
│   │   ├── seed-wiki.sh         # Seed $WIKI_DIR from an existing brownfield codebase
│   │   ├── lint-wiki.sh         # Read-only or --fix obsidian-wiki health pass
│   │   └── check-updates.sh     # Checks agy CLI, obsidian-wiki SHA & base image freshness
│   ├── completions/
│   │   └── factory.bash         # State-aware Bash tab completion for factory & bin/*.sh
│   ├── docs/
│   │   ├── GETTING-STARTED.md   # Setup checklist & end-to-end reference guide
│   │   ├── WALKTHROUGH.md       # Complete greenfield worked example from init to host pull
│   │   ├── BROWNFIELD.md        # Step-by-step guide for onboarding an existing repository
│   │   └── SECURITY.md          # Threat model, UID/Git isolation, HMAC lifecycle & non-goals
│   ├── lib/
│   │   └── common.sh            # Shared config, UID/Git guards, HMAC signing & harness boundary
│   ├── githooks/                # System-wide core.hooksPath (/opt/factory/githooks)
│   │   └── pre-commit
│   ├── skills/                  # First-party Ring-0 skills (factory-plan, build, qa, review, onboard)
│   ├── templates/
│   │   ├── devcontainer.json    # Canonical consumer template for sibling projects
│   │   ├── AGENTS.md            # Copy-ready consumer project AGENTS.md template
│   │   └── work-order-TEMPLATE.md # Canonical docs/work-orders/TEMPLATE.md template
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
4. **HMAC-Signed Provenance & Human-Gated Shipping (`/outbox`):** `run-wo.sh` signs `trailers.txt` with an auto-generated, orchestrator-private HMAC-SHA256 key (`~/.factory/hmac.key`). `ship-wo.sh` verifies `trailers.txt.hmac`, merges onto the active local integration branch (e.g. `main` or `develop`), compiles `docs/wiki`, archives logs, and exports `/outbox/<wo-slug>.bundle` for deliberate host pull.

For the full threat model, UID/Git permission matrix, container capability hardening, HMAC rebuild behavior, supply-chain automation, and deliberate non-goals, see **[docs/SECURITY.md](docs/SECURITY.md)**.

## Daily Workflow

Use the unified `factory` CLI (or call the underlying `bin/*.sh` scripts directly). Work Order commands (`run`, `ship`, `clean`, `logs`, `diff`, `approve`, `plan --resume`) accept full paths, short IDs (`1`, `001`, `wo-1`), unique slug substrings (`csv`), branch names (`feat/wo-001-...`), `-`/`@last`, or no argument (auto-selecting when unambiguous).

```bash
factory                  # status dashboard: branch sync, active WOs, outbox, suggested next step (--json, --all)
factory next             # show and confirm the next recommended workflow command (--dry-run, -y)
factory logs 1           # inspect failing/latest stage log (or: factory logs 1 qa --prev / -f)
factory diff 1 --stat    # inspect WO branch diff without starting ship-wo.sh
factory shell 1          # open a subshell inside .worktrees/<slug> (--path, -- <cmd...>)
factory unship           # safely undo the last local ship before pulling onto host (--dry-run, -y)
factory stats            # summarize metrics/run-log.md (--last N, --json)
```

State-aware Bash tab completion is auto-sourced in new container builds (`.devcontainer/Dockerfile`). In an already-running container, enable it immediately with:

```bash
source /opt/factory/completions/factory.bash
```

1. **First-time container onboarding (or after container rebuilds):**
   `init-project.sh` seeds your host Git `user.name`/`user.email` into the repo so `setup-workspace.sh` propagates them automatically into `/workspace`, and [templates/devcontainer.json](templates/devcontainer.json) mounts shared `factory-agy-cli` and `factory-agy-config` Docker volumes so your `agy` OAuth sign-in persists across rebuilds and sibling projects. Open a terminal inside the project devcontainer and run:
   ```bash
   setup-container.sh
   ```
   It verifies `/workspace`, Git identity, `agy` login (or `GEMINI_API_KEY`), role model IDs, and the project contract checks (`setup-container.sh --check` / `factory doctor` runs non-interactively, and `setup-container.sh --onboard` launches `/factory-onboard` to configure `AGENTS.md` and `scripts/verify.sh`). Stage runs copy allowlisted auth files automatically into each stage's ephemeral `HOME`.
2. **Plan a Work Order:**
   ```bash
   factory plan csv-export "Add --csv flag"  # or: plan-wo.sh csv-export (--resume / --approve / --run / --no-auto-prompt / -y)
   ```
   By default, `plan-wo.sh` passes `/factory-plan docs/work-orders/WO-NNN-<slug>.md` (plus any inline goal text) directly to `agy --prompt-interactive`; pass `--no-auto-prompt` (or `FACTORY_INTERACTIVE_PROMPT=0`) to launch plain `agy` with an OSC-52 clipboard copy instead. Exit `agy` and confirm approval to commit the Work Order (and optionally start the pipeline right away).
3. **Run the automated factory pipeline (`build` -> `verify.sh` -> `qa` -> `review`):**
   ```bash
   factory run --compact 1    # or: run-wo.sh [--dry-run] [--ship] [--compact|-q|--verbose] 1
   ```
   By default, `run-wo.sh` automatically retries retryable engineering defects (`verify.sh` failure, QA `FAIL`, or Review `REQUEST CHANGES`) up to `FACTORY_MAX_ATTEMPTS` (`3`), rotating prior logs (`verify.prev.log`, `qa.prev.log`, `review.prev.log`) into the next attempt while halting immediately on boundary violations, `VERDICT: BLOCK`, or timeouts. It also checkpoints passed stages in `.worktrees/.logs/<slug>/stage.state`: after a QA or Review timeout/crash (or uncommitted-QA exit), re-running `run-wo.sh` automatically resumes at `[3/4] QA` or `[4/4] REVIEW` without re-running already-passed stages (preserving in-scope `tests/acceptance/` drafts for QA). Use `--from verify|qa|review` to re-run from a later stage after a manual worktree fix or post-rebuild HMAC key rotation; `--compact` (`-q` / `FACTORY_COMPACT=1`) to write full transcripts to logs while showing only headers, heartbeats, verdicts, and failure tails; `--dry-run` for a zero-token pre-flight check; `--ship` to hand off into `ship-wo.sh` on pass; `--max-attempts N` to override retry limits; or `--fresh` to wipe the worktree, checkpoint, and logs and restart cleanly from Attempt 1.
4. **Ship locally and pull onto your host:**
   ```bash
   factory ship 1             # or: ship-wo.sh (auto-selects when one verified WO is ready)
   ```
   `ship-wo.sh` auto-infers `Manual-Edits` from commit authors and presents a single review loop (`[y]es / [n]o / [d]iff / [r]eview / [q]a / [v]erify / [m]etadata`), plus `--yes`, `--manual-edits`/`--no-manual-edits`, and `--quota-hit` flags. By default, [templates/devcontainer.json](templates/devcontainer.json) mounts `/outbox` as a Docker named volume (`<project>-outbox`), so pull the verified bundle onto your host using either approach:
   - **Default named volume (recommended host helper):** Run from `<your-project>` on the host (Git Bash, macOS, or Linux):
     ```bash
     ../factory-engine/bin/pull-outbox.sh          # or: --list / <wo-slug>
     ```
   - **Optional host bind mount:** Replace the `/outbox` mount in `<your-project>/.devcontainer/devcontainer.json` with a host bind mount (e.g. `"source=${localWorkspaceFolder}/../outbox,target=/outbox,type=bind"`) and pull directly:
     ```bash
     git pull ../outbox/wo-001-csv-export.bundle <branch>   # e.g. main or develop
     ```
5. **Sync new host commits into `/workspace` & run upkeep:**
   ```bash
   sync-from-host.sh            # fast-forwards current branch (e.g. main or develop) from host
   clean-wo.sh --list           # list active/stalled Work Order clones, logs & branches
   clean-wo.sh --clear-caches   # wipe per-role persistent toolchain caches (build & qa)
   seed-wiki.sh                 # seed docs/wiki/ from an existing brownfield codebase
   export-outbox.sh --name onboarding  # export non-WO commits to /outbox for pull-outbox.sh
   lint-wiki.sh                 # or lint-wiki.sh --fix
   check-updates.sh             # check agy, obsidian-wiki & base image freshness
   ```

## Agent Roles & Skills

| Role | Entrypoint(s) | `FACTORY_ROLE` / Stage UID | Model Env Var | Skill / Prompt Source | Write & Commit Scope |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `onboard` | `setup-container.sh` (`--onboard`) | *(interactive as `vscode`)* | `PLAN_MODEL` | `skills/factory-onboard/SKILL.md` (`/factory-onboard`) | Inspects repo/asks questions, configures `AGENTS.md`, `scripts/verify.sh`, and `docs/wiki/`; commits on human confirmation. |
| `plan` | `plan-wo.sh` | *(interactive as `vscode`)* | `PLAN_MODEL` | `skills/factory-plan/SKILL.md` (`/factory-plan`) | Drafts Work Order & optional ADR; `plan-wo.sh` commits on human confirmation. |
| `build` | `run-wo.sh` | `build` (`factory-build`) | `BUILD_MODEL` | `skills/factory-build/SKILL.md` | Writes non-protected paths only; commits to `feat/<wo-slug>`. |
| `qa` | `run-wo.sh` | `qa` (`factory-qa`) | `QA_MODEL` | `skills/factory-qa/SKILL.md` | Writes/commits only `tests/acceptance/` on `VERDICT: PASS`; resets on `FAIL`. |
| `review` | `run-wo.sh`, `lint-wiki.sh` | `review` (`factory-review`) | `REVIEW_MODEL` (`WIKI_MODEL` in `lint-wiki.sh`) | `skills/factory-review/SKILL.md` (or read-only wiki audit prompt) | Strictly read-only (`EACCES` everywhere; `pre-commit` blocks all commits). |
| `wiki` | `ship-wo.sh`, `seed-wiki.sh`, `lint-wiki.sh --fix` | `wiki` (`factory-wiki`) | `WIKI_MODEL` | Orchestrator prompts + allowlisted `obsidian-wiki` skills | Writes only `$WIKI_DIR` Markdown directly (no `.env` or CLI binary); `ship-wo.sh` commits verified edits as `vscode`, while `seed-wiki.sh` and `lint-wiki.sh --fix` leave edits unstaged for human review. |

- **Dual-role `lint-wiki.sh`:** Default `lint-wiki.sh` runs under `FACTORY_ROLE=review` (`factory-review`) with `$WIKI_MODEL` so kernel permissions enforce a zero-write audit; `lint-wiki.sh --fix` runs under `FACTORY_ROLE=wiki` (`factory-wiki`) scoped strictly to `$WIKI_DIR`.
- **Skill Discovery:** [.devcontainer/Dockerfile](.devcontainer/Dockerfile) installs [.devcontainer/skills.json](.devcontainer/skills.json) at `/etc/factory/skills.json` (symlinked into `/home/vscode/.gemini/config/skills.json` and into every stage's ephemeral `$STAGE_HOME/.gemini/config/skills.json` by `run-stage`). It registers `/opt/factory/skills` alongside the `include_only`-allowlisted `/opt/external-skills/obsidian-wiki/skills`, while `run-wo.sh` also passes explicit `${FACTORY_HOME}/skills/factory-*/SKILL.md` paths in stage prompts.

## Onboarding a Sibling Project

See **[docs/GETTING-STARTED.md](docs/GETTING-STARTED.md)** for the general guide, **[docs/WALKTHROUGH.md](docs/WALKTHROUGH.md)** for greenfield repos, or **[docs/BROWNFIELD.md](docs/BROWNFIELD.md)** for existing repositories.

**Fast path (from the parent directory holding `factory-engine`):**

```bash
./factory-engine/bin/init-project.sh [--stack auto|node|python|java|go|rust|bash] <your-project>
```

`--stack auto` (default) inspects existing manifests to tune toolchain build args (`INSTALL_JAVA`, `INSTALL_PYTHON`, `INSTALL_GO`, `INSTALL_RUST`), pre-fill `AGENTS.md` commands on new repos, and generate a stack-appropriate `scripts/verify.sh`. Existing non-factory `.devcontainer/devcontainer.json` files default to `--devcontainer side-by-side` (also supports `replace` and `keep`), existing `AGENTS.md` files are preserved for `/factory-onboard` reconciliation, and `--branch <name>` pins `DEFAULT_BRANCH` in `containerEnv`. See **[docs/BROWNFIELD.md](docs/BROWNFIELD.md)** for the full brownfield workflow (host commit before container start, VS Code picker, `seed-wiki.sh`, and `export-outbox.sh`). To audit or upgrade an already-onboarded project later, run `./factory-engine/bin/upgrade-project.sh [--diff] [--apply] <your-project>`.

Manual checklist:

1. Keep `factory-engine` in a sibling directory named `factory-engine` right next to `<your-project>` (referenced by [templates/devcontainer.json](templates/devcontainer.json)).
2. Ensure `<your-project>` conforms to the factory contract:
   - `.gitignore` ignoring `.worktrees/` (required so `run-wo.sh` and `ship-wo.sh` see a clean working tree)
   - `AGENTS.md` (copy/adapt [templates/AGENTS.md](templates/AGENTS.md); must include the application run command and how to execute `tests/acceptance/` for `/factory-qa`)
   - `docs/work-orders/TEMPLATE.md` (copy [templates/work-order-TEMPLATE.md](templates/work-order-TEMPLATE.md); preserve `WO-000`, `feat/wo-000-short-name`, `- **Status:**`, `## Acceptance Criteria`, and `## Verification` markers)
   - `docs/adrs/` (optional Architecture Decision Records)
   - `scripts/verify.sh` (executable, deterministic, non-interactive sensor exiting `0` on pass; overridable via `VERIFY_CMD`)
   - `tests/acceptance/` (black-box QA tests; also follow the 500-line source-file guideline enforced by `/factory-build` and `/factory-review`)
   - `docs/wiki/` (optional project knowledge base; overridable via `WIKI_DIR`)
3. Copy [templates/devcontainer.json](templates/devcontainer.json) into `<your-project>/.devcontainer/devcontainer.json`.
4. Optionally adjust build `args` in `<your-project>/.devcontainer/devcontainer.json`:
   - `INSTALL_JAVA` (`"true"` / `"false"`, default `"true"`)
   - `INSTALL_PYTHON` (`"true"` / `"false"`, default `"true"`)
   - `INSTALL_GO` (`"true"` / `"false"`, default `"false"`)
   - `INSTALL_RUST` (`"true"` / `"false"`, default `"false"`)
   - `OBSIDIAN_WIKI_REPO` / `OBSIDIAN_WIKI_REF` (source Git URL and pinned commit SHA for external `obsidian-wiki` skills, defaulting to `https://github.com/Ar9av/obsidian-wiki.git`; base Node 22 image digest is pinned in `.devcontainer/Dockerfile`)
5. Open `<your-project>` in VS Code and run **Dev Containers: Rebuild and Reopen in Container**.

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
| `AGY_BIN` / `AGY_FLAGS` | `agy` / `--dangerously-skip-permissions` | Swap coding harness binary or override extra CLI flags passed to headless stages (`-p`); set `AGY_FLAGS=""` to disable, or include `--dangerously-skip-permissions` when adding custom flags. Interactive stages (`plan-wo.sh`, `--onboard`) ignore `AGY_FLAGS`. |
| `FACTORY_INTERACTIVE_PROMPT` | `1` | Pass initial `/factory-plan ...` prompt via `agy --prompt-interactive` in `plan-wo.sh` (`0` launches plain `agy` and copies via OSC-52). |
| `FACTORY_COMPACT` | `0` | Default `run-wo.sh` output mode (`1` redirects full stage output to logs and prints headers, heartbeat, verdicts & failure tails; overridable via `--compact`/`-q` or `--verbose`). |
| `FACTORY_ISOLATE_UID` | `auto` | Per-stage UID isolation (`auto`, `1`/`true`/`yes`, or `0`/`false`/`no`). `auto` activates whenever `run-stage` is runnable via one-way `sudo`. |
| `FACTORY_STAGE_CACHE` | `1` | Per-role persistent toolchain caches at `/var/cache/factory/{build,qa}` (`1` enabled, `0` bypasses to ephemeral `$STAGE_HOME`). |
| `FACTORY_AUTH_COPY_PATHS` | `.gemini/antigravity-cli:.gemini/oauth_creds.json:.gemini/google_accounts.json:.config/antigravity` | Colon-separated `$HOME`-relative auth files/dirs copied into each stage's ephemeral `HOME` (customization dirs and keys skipped). |
| `FACTORY_STAGE_TIMEOUT` | `60m` | Wall-clock limit per non-interactive agent stage (build, QA, review, wiki). Uses GNU `timeout` syntax; `0` or empty disables. |
| `FACTORY_STAGE_KILL_GRACE` | `30s` | Grace period after `SIGTERM` before a timed-out agent is `SIGKILL`ed. |
| `FACTORY_HEARTBEAT_INTERVAL` | `30` | Periodic `stderr` progress heartbeat interval (seconds) during agent stages showing active command, CPU idle state, worktree activity, and cgroup thread count (`0` or empty disables). |
| `FACTORY_MAX_ATTEMPTS` | `3` | Default attempt limit per `run-wo.sh` invocation (overridable via `--max-attempts N`). |
| `DEFAULT_BRANCH` | `main` | When unset, `ship-wo.sh` ships to the active checked-out branch matching the Work Order's verified `Base-Branch` (e.g. `develop` or `main`). Set explicitly to pin the required branch for `ship-wo.sh`; also used as `setup-workspace.sh`'s detached-HEAD fallback. |
| `VERIFY_CMD` | `./scripts/verify.sh` | Deterministic sensor command executed by `run-wo.sh`. |
| `WIKI_DIR` | `docs/wiki` | Path to the project knowledge base vault. |
| `FACTORY_EXTRA_PROTECTED_PATHS` | `""` | Colon-separated extra paths protected from `FACTORY_ROLE=build` (e.g. `package.json:config/lock.json`). |
| `FACTORY_HMAC_KEY_FILE` | `~/.factory/hmac.key` | Orchestrator-private HMAC-SHA256 key used to sign and verify `trailers.txt`. |
| `FACTORY_REQUIRE_HMAC` | `1` | Require valid `trailers.txt.hmac` and approved verdicts in `ship-wo.sh` (`0` disables). |
| `FACTORY_OUTBOX_DIR` | `/outbox` | Directory where `ship-wo.sh` writes verified Git bundles. |
| `FACTORY_HOME` | `/opt/factory` (or parent of `lib/`) | Root directory of `factory-engine` inside containers or test runs. |
| `FACTORY_HOOKS_DIR` | `${FACTORY_HOME}/githooks` | Override `core.hooksPath` directory enforced by orchestrator scripts. |
| `FACTORY_RUN_STAGE_BIN` | `/usr/local/libexec/factory/run-stage` | Override root-owned stage launcher binary path. |
| `REQUIRE_SHELLCHECK` | `0` | Require `shellcheck` in `tests/lint.sh` instead of skipping when absent (`1` enforces). |

Test/CI overrides also exist for `bin/check-updates.sh` (`FACTORY_DOCKERFILE`, `FACTORY_AGY_MANIFEST_URL`, `FACTORY_AGY_CURRENT`, `FACTORY_OBSIDIAN_WIKI_UPSTREAM_SHA`, `FACTORY_BASE_IMAGE_UPSTREAM_DIGEST`) and `tests/test-container.sh` (`IMAGE_RUNTIME`, `IMAGE_DEV`).
