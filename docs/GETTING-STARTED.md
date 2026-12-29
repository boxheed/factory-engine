# Getting Started with `factory-engine`

This guide walks you from zero to your first shipped Work Order in a sibling project container, including automatic Git identity propagation, persistent `agy` authentication across rebuilds, smart onboarding, and pulling verified bundles onto your host.

> **Choose the right starting guide:**
> - **Brand-new project (worked example):** [WALKTHROUGH.md](WALKTHROUGH.md) (`my-json-cli`)
> - **Existing (brownfield) repository:** [BROWNFIELD.md](BROWNFIELD.md) (side-by-side devcontainer, `AGENTS.md` reconciliation, wiki seeding, and `export-outbox.sh`)

---

## Prerequisites

- **Docker Desktop** (or Linux Docker Engine) running.
- **VS Code** with the **Dev Containers** extension (`ms-vscode-remote.remote-containers`).
  *(On Windows, VS Code is recommended over older bundled `@devcontainers/cli 0.72.0` builds that can stall on `docker events` during initial container creation.)*
- **Bash on the host:** Git Bash on Windows, or standard `bash` on macOS/Linux.
- **`factory-engine` cloned next to your projects**, for example:
  ```text
  dev/
  ├── factory-engine/
  └── my-app/
  ```
- **Host Git identity configured** (`git config --global user.name` and `git config --global user.email`) so `init-project.sh` can seed your new repo automatically.

---

## Step 1: Bootstrap or Onboard a Sibling Project (Host)

| Scenario | Recommended Command | Guide |
| :--- | :--- | :--- |
| **Greenfield** (new repo with stack preset) | `./factory-engine/bin/init-project.sh --stack node my-app` | [WALKTHROUGH.md](WALKTHROUGH.md) |
| **Greenfield** (blank project, configure interactively) | `./factory-engine/bin/init-project.sh --no-java --no-python my-app` | Below |
| **Brownfield** (existing repo, auto-detect stack) | `./factory-engine/bin/init-project.sh existing-app` | [BROWNFIELD.md](BROWNFIELD.md) |

Run from the parent directory holding `factory-engine` (in Git Bash on Windows, or your host shell). `--stack auto` (the default) detects manifests (`package.json`, `pyproject.toml`/`requirements.txt`/`setup.py`, `build.gradle*`/`gradlew`/`pom.xml`, `go.mod`, `Cargo.toml`), tunes toolchain build args, pre-fills `AGENTS.md` commands for new repos, and generates a starter `scripts/verify.sh` that exits `0` cleanly even before `src/` has files.

### Useful `init-project.sh` flags
- `--devcontainer <side-by-side|replace|keep>` — handling for an existing non-factory `.devcontainer/devcontainer.json` (`side-by-side` is default, writing `.devcontainer/factory/devcontainer.json`; `replace` backs up to `.pre-factory.bak`; `keep` warns only).
- `--branch <name>` — sets the initial branch for new repos (default `main`) and pins `DEFAULT_BRANCH` in `containerEnv`.
- `--go` / `--no-go`, `--rust` / `--no-rust`, `--no-java`, `--no-python` — toggle container toolchains explicitly (useful for polyglot repos).
- `--no-wiki` — skips scaffolding `docs/wiki/`.
- `--no-commit` — leaves generated files unstaged for inspection.

What `init-project.sh` sets up non-destructively:
- `.devcontainer/devcontainer.json` (or `.devcontainer/factory/devcontainer.json` in `side-by-side` mode), mounting `/repo:ro`, `/opt/factory:ro`, `<project>-outbox`, and shared `factory-agy-cli` / `factory-agy-config` auth volumes
- `AGENTS.md` (existing files are preserved untouched with an `[ACTION NEEDED]` summary of missing contract references for `/factory-onboard`)
- `docs/work-orders/TEMPLATE.md`, `docs/adrs/`, `docs/wiki/{index.md,log.md}`, `src/`
- `scripts/verify.sh` and `tests/acceptance/smoke.sh` (staged with Git executable mode `100755`)
- `.gitignore` (ensuring `.worktrees/` is ignored) and `.gitattributes` (enforcing LF endings)
- Local `user.name` / `user.email` seeded from your host Git config; auto-committed on your chosen branch for **new** repos, or left unstaged for review/commit on **existing** repos

---

## Step 2: Open in VS Code Dev Container

Open **your project folder** (`my-app`, not `factory-engine`) in VS Code and run:

> **Dev Containers: Rebuild and Reopen in Container**

If you onboarded a brownfield repo with `--devcontainer side-by-side`, VS Code will prompt for which config to use — select **`AI Software Factory (<project>)`**.

On container start, `postStartCommand` runs `/opt/factory/bin/setup-workspace.sh /repo /workspace`, which clones `/repo:ro` into the Linux `/workspace` Docker volume, configures `core.hooksPath=/opt/factory/githooks`, and propagates your repo-local Git identity into `/workspace`.

---

## Step 3: First-Time Container Setup & Smart Onboarding

Open a terminal inside the VS Code Dev Container and run:

```bash
setup-container.sh
```

`setup-container.sh` walks through:
1. **Workspace check** (cloning `/repo` into `/workspace` if needed).
2. **Ring-0 & isolation status** (`/opt/factory` and `/repo` `:ro`, writable `/outbox`, active per-stage UID isolation).
3. **Git identity** (already populated when bootstrapped via `init-project.sh`; prompts if missing).
4. **`agy` authentication & model check:**
   - If not yet signed in, prompts to launch `agy` interactively (or set `GEMINI_API_KEY`).
   - Your OAuth session is stored in the shared `factory-agy-cli` and `factory-agy-config` Docker volumes, so **rebuilding the container or opening another sibling project reuses the same login automatically**.
   - Validates `PLAN_MODEL`, `BUILD_MODEL`, `QA_MODEL`, `REVIEW_MODEL`, and `WIKI_MODEL` against `agy models`, offering replacements and saving overrides to `~/.bashrc` if needed.
5. **Project contract, brownfield `/factory-onboard`, wiki seeding & outbox export:**
   - Verifies `docs/work-orders/TEMPLATE.md`, executable `scripts/verify.sh`, `tests/acceptance/`, `.gitignore`, and `AGENTS.md` (including required contract references such as `scripts/verify.sh`, `tests/acceptance/`, `docs/work-orders/`, and `docs/wiki/`).
   - If `AGENTS.md` still has `# Replace with your` placeholders, is missing factory-engine contract sections (common on brownfield repos), or `scripts/verify.sh` is still the generic stub, prompts to launch interactive `agy` (`$PLAN_MODEL`) and run `/factory-onboard` (you can also invoke this directly anytime with `setup-container.sh --onboard`).
   - Inside `agy`, run `/factory-onboard`, answer its 2–3 questions, exit `agy`, and confirm **`y`** when `setup-container.sh` shows the diff and offers to commit.
   - For brownfield repos whose `docs/wiki/index.md` is still the minimal stub, `setup-container.sh` optionally offers to run `seed-wiki.sh` (under `FACTORY_ROLE=wiki`, read-only outside `docs/wiki/`).
   - After committing onboarding or wiki seeding inside `/workspace`, `setup-container.sh` offers to export `/outbox/onboard.bundle` via `export-outbox.sh --name onboard` so you can pull those commits back to the host with `../factory-engine/bin/pull-outbox.sh onboard`.

To run a non-interactive pre-flight check later (e.g., after container rebuilds), use:

```bash
setup-container.sh --check
```

---

## Step 4: Run Your First Work Order End-to-End

### 1. Plan (`plan-wo.sh`)
```bash
plan-wo.sh json-formatter
```
Inside `agy`, run `/factory-plan docs/work-orders/WO-001-json-formatter.md`, describe a bounded feature (for example, a zero-dependency CLI in `src/cli.js` that formats JSON from a file or stdin and exits non-zero on invalid input), answer any clarifying questions, exit `agy`, and enter **`y`** to mark the Work Order `Approved` and commit it to your current branch (e.g. `main` or `develop` in git-flow).

### 2. Build, Verify, QA & Review (`run-wo.sh`)
```bash
run-wo.sh docs/work-orders/WO-001-json-formatter.md
```
`run-wo.sh` creates an isolated clone at `.worktrees/wo-001-json-formatter` (`feat/wo-001-json-formatter`) and executes four stages:
1. **`[1/4] BUILD`** (`factory-build` UID) — implements the Work Order without touching protected paths (`AGENTS.md`, `scripts/`, `tests/acceptance/`, `.devcontainer/`, etc.).
2. **`[2/4] SENSOR`** (`vscode`) — runs `./scripts/verify.sh` (logged to `verify.log`).
3. **`[3/4] INDEPENDENT QA`** (`factory-qa` UID) — fresh-context black-box tests in `tests/acceptance/`, ending in `VERDICT: PASS` or `VERDICT: FAIL`.
4. **`[4/4] INDEPENDENT REVIEW`** (`factory-review` UID, strictly read-only) — audits diff + `verify.log` + `qa.log`, ending in `VERDICT: APPROVE`, `VERDICT: REQUEST CHANGES`, or `VERDICT: BLOCK`.

Retryable failures (`verify.sh` failure, QA `FAIL`, or Review `REQUEST CHANGES`) automatically retry up to `FACTORY_MAX_ATTEMPTS` (`3`), rotating prior logs into the next attempt. After a QA or Review timeout/crash (or if QA exits `PASS` with uncommitted `tests/acceptance/` files), `run-wo.sh` checkpoints passed stages in `.worktrees/.logs/<slug>/stage.state` so re-running `run-wo.sh` resumes directly at `[3/4] QA` (preserving in-scope drafts) or `[4/4] REVIEW` without re-running Build (pass `--fresh` to restart from Attempt 1). On full pass, `run-wo.sh` records `Base-Branch`, HMAC-signs `trailers.txt.hmac`, and fetches `feat/wo-001-json-formatter` back into `/workspace`.

### 3. Ship (`ship-wo.sh`)
```bash
ship-wo.sh docs/work-orders/WO-001-json-formatter.md
```
Verifies `trailers.txt.hmac`, matching commit SHAs, and that your checked-out branch matches the Work Order's verified `Base-Branch` (refusing accidental branch mismatches unless `--allow-branch-mismatch` is passed; set `DEFAULT_BRANCH` explicitly if you want to pin a required branch). Shows the diff summary and provenance trailers, and on **`y`** merges `--no-ff` into the active local branch (e.g. `main` or `develop`), compiles changes into `docs/wiki/`, marks `WO-001` `Done`, updates `metrics/run-log.md`, archives logs to `/outbox/wo-001-json-formatter-logs/`, cleans up the worktree/branch, and exports `/outbox/wo-001-json-formatter.bundle` containing that branch.

---

## Step 5: Pull the Verified Bundle onto Your Host

Run from your project's root directory on the host (Git Bash on Windows, or macOS/Linux):

```bash
../factory-engine/bin/pull-outbox.sh
```

`pull-outbox.sh` automatically detects `<repo>-outbox`, pulls the newest `.bundle` fast-forward-only into your current host branch using your cached base image, and prints the latest commits. Useful flags:
- `../factory-engine/bin/pull-outbox.sh --list` — list available bundles in the outbox volume
- `../factory-engine/bin/pull-outbox.sh wo-001-json-formatter` — pull a specific bundle by slug or filename

*(If you prefer a host bind mount for `/outbox` instead of the default named volume, see [README.md](../README.md#daily-workflow).)*

---

## Day-2 Upkeep & Troubleshooting

- **Upkeep commands on the host:**
  - `../factory-engine/bin/upgrade-project.sh [--diff] [--apply]` — audits an existing project against current `factory-engine` templates (`--pids-limit`, shared auth volumes, `TEMPLATE.md` markers, `.gitignore`/`.gitattributes`, executable modes, `AGENTS.md` anchors) and applies safe upgrades with `--apply`.
- **Upkeep commands inside the container:**
  - `sync-from-host.sh` — fast-forwards your current `/workspace` branch from new host commits.
  - `seed-wiki.sh [focus-path ...]` — seeds or enriches `$WIKI_DIR` from an existing brownfield codebase under `FACTORY_ROLE=wiki` (leaves edits unstaged for review).
  - `export-outbox.sh [--name <slug>] [--branch <name>]` — bundles non-Work-Order commits (onboarding, wiki seed, wiki lint) to `/outbox` for `pull-outbox.sh`.
  - `clean-wo.sh --list` / `clean-wo.sh [--delete-branch] <wo-file-or-slug>` / `clean-wo.sh --clear-caches` — inspects or safely removes stalled/abandoned Work Order clones, logs, optional unmerged `feat/<slug>` branches, or persistent per-role toolchain caches (pass `FACTORY_STAGE_CACHE=0` for a one-off uncached run).
  - `run-wo.sh --fresh <wo>` — clears any stale worktree and logs for a Work Order and restarts from Attempt 1.
  - `lint-wiki.sh` / `lint-wiki.sh --fix` — read-only wiki drift check or safe link/index cleanup.
  - `check-updates.sh` — checks upstream freshness for `agy`, `obsidian-wiki`, and the base image digest.
- **Empty `/workspace` after an interrupted container start:** Run `setup-workspace.sh /repo /workspace` inside the container terminal.
- **Unshipped Work Order after rebuilding the container:** Rebuilding discards container-local `~/.factory/hmac.key`. Re-run `run-wo.sh <wo>` (recommended) or bypass once with `FACTORY_REQUIRE_HMAC=0 ship-wo.sh <wo>`.
- **Model ID mismatch:** Run `setup-container.sh` to pick supported IDs from `agy models` and persist overrides to `~/.bashrc`, then run `source ~/.bashrc`.
