# Getting Started with `factory-engine`

This guide walks you from zero to your first shipped Work Order in a sibling project container, including automatic Git identity propagation, persistent `agy` authentication across rebuilds, smart onboarding, and pulling verified bundles onto your host.

> **Tip:** Prefer a concrete, copy-paste worked example with sample prompts and outputs? Follow **[WALKTHROUGH.md](WALKTHROUGH.md)** (`my-json-cli`).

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

From the parent directory holding `factory-engine` (in Git Bash on Windows, or your host shell):

- **Brand-new project with a stack preset** (`node`, `python`, `java`, `go`, `rust`, or `bash`):
  ```bash
  ./factory-engine/bin/init-project.sh --stack node my-app
  ```
- **Existing repository (`--stack auto`, the default):**
  ```bash
  ./factory-engine/bin/init-project.sh existing-app
  ```
  `--stack auto` detects manifests (`package.json`, `pyproject.toml`/`requirements.txt`/`setup.py`, `build.gradle*`/`gradlew`/`pom.xml`, `go.mod`, `Cargo.toml`), tunes `INSTALL_JAVA` / `INSTALL_PYTHON` / `INSTALL_GO` / `INSTALL_RUST` in `.devcontainer/devcontainer.json`, pre-fills `AGENTS.md` run/acceptance commands, and generates a starter `scripts/verify.sh` that exits `0` cleanly even before `src/` has files.
- **Minimal blank project to configure interactively later:**
  ```bash
  ./factory-engine/bin/init-project.sh --no-java --no-python my-app
  ```

Useful flags: `--go` / `--no-go` and `--rust` / `--no-rust` toggle Go and Rust explicitly (useful for polyglot repos), `--no-wiki` skips `docs/wiki/`, `--no-commit` leaves changes unstaged for inspection, and `--branch <name>` sets the initial branch (default `main`).

What `init-project.sh` sets up non-destructively:
- `.devcontainer/devcontainer.json` (mounts `/repo:ro`, `/opt/factory:ro`, `<project>-outbox`, and shared `factory-agy-cli` / `factory-agy-config` auth volumes)
- `AGENTS.md`, `docs/work-orders/TEMPLATE.md`, `docs/adrs/`, `docs/wiki/{index.md,log.md}`, `src/`
- `scripts/verify.sh` and `tests/acceptance/smoke.sh` (staged with Git executable mode `100755`)
- `.gitignore` (ensuring `.worktrees/` is ignored) and `.gitattributes` (enforcing LF endings)
- Local `user.name` / `user.email` seeded from your host Git config, committed on `main` for new repos

---

## Step 2: Open in VS Code Dev Container

Open **your project folder** (`my-app`, not `factory-engine`) in VS Code and run:

> **Dev Containers: Rebuild and Reopen in Container**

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
5. **Project contract & optional `/factory-onboard`:**
   - Verifies `docs/work-orders/TEMPLATE.md`, executable `scripts/verify.sh`, `tests/acceptance/`, `.gitignore`, and `AGENTS.md`.
   - If `AGENTS.md` still has `# Replace with your` placeholders or `scripts/verify.sh` is still the generic stub, prompts to launch interactive `agy` (`$PLAN_MODEL`) and run `/factory-onboard` (you can also invoke this directly anytime with `setup-container.sh --onboard`).
   - Inside `agy`, run `/factory-onboard`, answer its 2–3 questions, exit `agy`, and confirm **`y`** when `setup-container.sh` shows the diff and offers to commit.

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

- **Upkeep commands inside the container:**
  - `sync-from-host.sh` — fast-forwards your current `/workspace` branch from new host commits.
  - `clean-wo.sh --list` / `clean-wo.sh [--delete-branch] <wo-file-or-slug>` — inspects or safely removes stalled/abandoned Work Order clones, logs (normalizing stage-owned permissions), and optional unmerged `feat/<slug>` branches.
  - `run-wo.sh --fresh <wo>` — clears any stale worktree and logs for a Work Order and restarts from Attempt 1.
  - `lint-wiki.sh` / `lint-wiki.sh --fix` — read-only wiki drift check or safe link/index cleanup.
  - `check-updates.sh` — checks upstream freshness for `agy`, `obsidian-wiki`, and the base image digest.
- **Empty `/workspace` after an interrupted container start:** Run `setup-workspace.sh /repo /workspace` inside the container terminal.
- **Unshipped Work Order after rebuilding the container:** Rebuilding discards container-local `~/.factory/hmac.key`. Re-run `run-wo.sh <wo>` (recommended) or bypass once with `FACTORY_REQUIRE_HMAC=0 ship-wo.sh <wo>`.
- **Model ID mismatch:** Run `setup-container.sh` to pick supported IDs from `agy models` and persist overrides to `~/.bashrc`, then run `source ~/.bashrc`.
