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
│   │   ├── lint-wiki.sh
│   │   └── check-updates.sh     # Checks agy CLI, obsidian-wiki SHA, and base image freshness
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
2. **Read-Only Ring-0 Engine (`/opt/factory:ro`):** `factory-engine` is mounted `readonly` at `/opt/factory`, and `/etc/factory/skills.json` + `/opt/external-skills/` + `/usr/local/bin/agy` + `/usr/local/libexec/factory/run-stage` are root-owned and read-only.
3. **Per-Stage UID Isolation & Post-Stage Guards:** `run-wo.sh` creates an isolated local Git clone per Work Order and transitions each stage via one-way `sudo` (no `root` escalation) to an unprivileged stage UID (`factory-build`, `factory-qa`, `factory-review`, `factory-wiki`) with a fresh ephemeral `HOME`. The kernel enforces stage write boundaries (protected paths and `.git/config`/`.git/HEAD`/`.git/hooks` locked for `build`; only `tests/acceptance/` writable for `qa`; read-only for `review`; only `docs/wiki/` writable for `wiki`), while `githooks/pre-commit` and post-stage orchestrator checks independently verify `core.hooksPath`, `git config`, commit ancestry, and scope bounds.
4. **Human-Gated Shipping (`/outbox`):** `/outbox` is locked `0700` to the orchestrator user (`vscode`). `ship-wo.sh` merges verified Work Orders onto local `main` in `/workspace`, compiles updates to `docs/wiki`, archives logs, and exports a self-contained Git bundle to `/outbox/<wo-slug>.bundle` so you can pull verified commits into your host repository deliberately (`git pull <bundle> main`).

## Threat Model & Containment Scope

- **Kernel-Enforced Boundaries:** `/repo` (host repository), `/opt/factory` (orchestrator, hooks, skills), `/opt/external-skills`, `/etc/factory/skills.json`, `/usr/local/bin/agy`, and `/usr/local/libexec/factory/run-stage` are either mounted `readonly` or owned by `root` with zero root `sudo` escalation. Each stage runs under its own unprivileged `factory-*` UID with an ephemeral `HOME` (resetting `~/.gemini` between stages while copying only allowlisted interactive `agy` auth files), and `/home/vscode`, `/outbox`, and `.worktrees/.logs/` are `0700` private to `vscode`. On completion, `run-wo.sh` signs `trailers.txt` with an HMAC-SHA256 key (`~/.factory/hmac.key`, `0600`) that `ship-wo.sh` verifies in constant time before merging.
- **Container Capability Hardening:** [templates/devcontainer.json](templates/devcontainer.json) drops all default Linux capabilities (`--cap-drop=ALL`), adds back only `SETUID`, `SETGID`, and `AUDIT_WRITE` for one-way `sudo`, and caps container processes (`--pids-limit=512`). After transitioning to the stage UID, `run-stage` wraps every agent command with `setpriv --no-new-privs`, irreversibly enforcing `NoNewPrivs: 1` on the entire agent process tree.
- **Same-UID Defense-in-Depth Fallback (`FACTORY_ISOLATE_UID=0`):** When running outside the container (e.g. unit/CI environments without `sudo`), `lib/common.sh` falls back to `PATH` sanitization (`~/.local/bin` demoted), trusted system binary resolution, `factory_guard_git` (`GIT_CONFIG_GLOBAL=/dev/null`, `core.fsmonitor=`, `diff.external=`), and `git config --list --show-origin` snapshots.
- **Current Limits:** All stage UIDs share the container's network and PID namespace, and `agy` receives a copy of the active user's auth token inside its ephemeral `HOME`.

### Deliberate Non-Goals (Pragmatic Solo-Dev Scope)

To keep `factory-engine` low-friction for a solo developer on a home workstation, the following stricter measures were intentionally omitted:

1. **Container-wide `--security-opt=no-new-privileges:true`:** Setting `no-new-privileges` at the container boundary disables `setuid` globally, which would break `vscode`'s one-way `sudo` into `factory-*`. Enforcing `setpriv --no-new-privs` inside `run-stage` achieves `NoNewPrivs: 1` for every agent process tree while preserving per-stage UID transitions.
2. **Network egress proxies / domain allowlists:** Maintaining an egress firewall or proxy allowlist creates heavy day-to-day friction as package registries (npm, PyPI, Maven/Gradle), CDNs, and model API endpoints evolve. Host read-only mounts (`/repo:ro`) and keeping host credentials/SSH keys out of the container already bound the blast radius.
3. **Removing `openssh-client` from the runtime image:** Saves negligible disk space (~2 MB) while breaking ad-hoc SSH Git operations inside the container.
4. **Per-stage ephemeral containers (Docker-outside-of-Docker):** Mounting `/var/run/docker.sock` inside a devcontainer exposes host-root equivalence to any process inside it, and driving containers from the host breaks the single-devcontainer VS Code workflow on Windows.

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

## Supply-Chain Pinning & Automated Maintenance

- **Pinned Inputs:** [.devcontainer/Dockerfile](.devcontainer/Dockerfile) pins the `node:22-trixie-slim` base image by `@sha256` manifest digest and `obsidian-wiki` by commit SHA (`OBSIDIAN_WIKI_REF`), while GitHub Actions workflows pin actions by commit SHA. `agy` uses its SHA-512-verified bootstrapper (`install.sh`) and logs its installed version and SHA-256 during image build.
- **Automated PRs (`.github/dependabot.yml`):** Opens grouped weekly PRs on Mondays for Docker base image digests and GitHub Actions updates.
- **Weekly Maintenance & Alerts (`.github/workflows/maintenance.yml`):** Rebuilds images without cache, runs the full test + smoke suite, scans the `runtime` image with pinned `osv-scanner` (writing a Markdown summary and optional SARIF upload), and runs `check-updates.sh` — opening or updating a single rolling GitHub Issue if vulnerabilities or upstream updates (`agy`, `obsidian-wiki`) are found.
- **On-Demand Local Check:** Run `check-updates.sh` inside the container (or with `docker` on the host) to check whether `agy`, `OBSIDIAN_WIKI_REF`, or the base image digest has a newer upstream version.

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
| `FACTORY_ISOLATE_UID` | `auto` | Per-stage UID isolation (`auto`, `1`, or `0`). `auto` activates whenever `run-stage` is runnable via one-way `sudo`. |
| `FACTORY_AUTH_COPY_PATHS` | `.gemini/antigravity-cli:...` | Colon-separated `$HOME`-relative auth files/dirs copied into each stage's ephemeral `HOME` (customization dirs skipped). |
| `FACTORY_STAGE_TIMEOUT` | `60m` | Wall-clock limit per non-interactive agent stage (build, QA, review, wiki). Uses GNU `timeout` syntax; `0` disables. |
| `FACTORY_STAGE_KILL_GRACE` | `30s` | Grace period after `SIGTERM` before a timed-out agent is `SIGKILL`ed. |
| `DEFAULT_BRANCH` | `main` | Default target branch for `setup-workspace.sh` and `ship-wo.sh`. |
| `VERIFY_CMD` | `./scripts/verify.sh` | Deterministic sensor command executed by `run-wo.sh`. |
| `WIKI_DIR` | `docs/wiki` | Path to the project knowledge base vault. |
| `FACTORY_EXTRA_PROTECTED_PATHS` | `""` | Colon-separated extra paths protected from `FACTORY_ROLE=build` (e.g. `package.json:config/lock.json`). |
| `FACTORY_HMAC_KEY_FILE` | `~/.factory/hmac.key` | Orchestrator-private HMAC-SHA256 key used to sign and verify `trailers.txt`. |
| `FACTORY_REQUIRE_HMAC` | `1` | Require valid `trailers.txt.hmac` and approved verdicts in `ship-wo.sh` (`0` disables). |
| `FACTORY_OUTBOX_DIR` | `/outbox` | Directory where `ship-wo.sh` writes verified Git bundles. |
