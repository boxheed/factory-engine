# Brownfield Onboarding Guide

Use this guide when adding `factory-engine` to an **existing repository** — especially one that already has its own `.devcontainer/`, `AGENTS.md`, git-flow branches (such as `develop`), or a substantial codebase that needs knowledge-base seeding.

> **Looking for a different guide?**
> - **Overview & CLI reference:** [GETTING-STARTED.md](GETTING-STARTED.md)
> - **Greenfield worked example (`my-json-cli`):** [WALKTHROUGH.md](WALKTHROUGH.md)
> - **Threat model & UID isolation:** [SECURITY.md](SECURITY.md)

---

## Step 1: Prepare the Host Repository

On your host machine (Git Bash on Windows, macOS, or Linux):

1. Confirm `factory-engine` sits in a sibling directory right next to your repository:
   ```text
   dev/
   ├── factory-engine/
   └── existing-app/
   ```
2. Confirm host Git identity is configured (`git config --global user.name` and `git config --global user.email`).
3. Check out your active integration branch (for example `develop` in git-flow, or `main`) and start from a clean working tree:
   ```bash
   cd existing-app
   git status
   git branch --show-current
   ```

---

## Step 2: Scaffold Factory Files Non-Destructively (Host)

Run `init-project.sh` from the parent directory holding both `factory-engine` and your repository:

```bash
cd ..
./factory-engine/bin/init-project.sh existing-app
```

To also pin `DEFAULT_BRANCH` in the factory container's `containerEnv` (recommended for git-flow repos so `ship-wo.sh` refuses accidental ships to `main`):

```bash
./factory-engine/bin/init-project.sh --branch develop existing-app
```

### How existing `.devcontainer/devcontainer.json` is handled

If your repo does not have a `.devcontainer/devcontainer.json`, `init-project.sh` creates one directly. If a non-factory `.devcontainer/devcontainer.json` already exists, control how it is handled with `--devcontainer`:

| Mode | Command | Behavior |
| :--- | :--- | :--- |
| **`side-by-side`** *(default)* | *(omit flag)* or `--devcontainer side-by-side` | Preserves your existing `.devcontainer/devcontainer.json` and writes `.devcontainer/factory/devcontainer.json` with adjusted `../../../factory-engine/.devcontainer` paths. |
| **`replace`** | `--devcontainer replace` | Backs up your existing file to `.devcontainer/devcontainer.json.pre-factory.bak` and installs the factory config at `.devcontainer/devcontainer.json`. |
| **`keep`** | `--devcontainer keep` | Leaves your existing file untouched and prints a `[WARNING]` explaining why `factory-engine` won't activate until wired in. |

### How existing `AGENTS.md` is handled

`init-project.sh` **never overwrites** an existing `AGENTS.md`. Instead, it checks for required `factory-engine` contract references (`scripts/verify.sh`, `tests/acceptance/`, `docs/work-orders/`, and `docs/wiki/`) and prints an `[ACTION NEEDED]` summary of anything missing so `setup-container.sh` can reconcile it interactively inside the container via `/factory-onboard`.

### Commit the scaffolding on the host before opening the container

Unlike greenfield repos, `init-project.sh` intentionally **skips auto-commit** on existing Git repositories. Because the container mounts `/repo` read-only and clones it into `/workspace`, **uncommitted host files will not appear inside `/workspace`**.

Review the diff, stage the executable scripts with mode `100755`, and commit on your active branch:

```bash
git -C existing-app status
git -C existing-app add -A
git -C existing-app add --chmod=+x scripts/verify.sh tests/acceptance/smoke.sh
git -C existing-app commit -m "chore: onboard project to factory-engine"
```

---

## Step 3: Open the Factory Dev Container in VS Code

Open **`existing-app`** (not `factory-engine`) in VS Code and run:

> **Dev Containers: Rebuild and Reopen in Container**

- **If you used `--devcontainer side-by-side` (default):** VS Code prompts you to choose a container configuration. Select **`AI Software Factory (existing-app)`** (`.devcontainer/factory/devcontainer.json`), not the repository's pre-existing devcontainer.
- On container start, `setup-workspace.sh` clones `/repo:ro` into the `/workspace` Docker volume on your host's currently checked-out branch (e.g. `develop`), locks `core.hooksPath=/opt/factory/githooks`, and propagates repo-local Git identity.

---

## Step 4: Reconcile `AGENTS.md`, Wire `verify.sh`, and Seed `docs/wiki/`

Open a terminal inside the VS Code Dev Container and run:

```bash
setup-container.sh
```

`setup-container.sh` handles brownfield setup in sequence:

1. **Workspace & branch check:** Prints the active `/workspace` branch and warns if host `/repo` is checked out on a different branch.
2. **Ring-0 & devcontainer check:** Confirms `/opt/factory` and `/repo` are read-only, `/outbox` is writable, per-stage UID isolation is active, and a factory-wired devcontainer exists.
3. **Git identity, `agy` auth & model check:** Reuses shared `factory-agy-cli` / `factory-agy-config` auth volumes across rebuilds and validates all role model IDs.
4. **Brownfield `AGENTS.md` reconciliation (`/factory-onboard`):** Detects missing factory contract references (even when `# Replace with your` placeholders are absent) and offers to launch interactive `agy` (`$PLAN_MODEL`). Inside `agy`, run `/factory-onboard` to merge the missing sections while preserving your existing rules, wire real deterministic checks into `scripts/verify.sh`, exit `agy`, and confirm **`y`** to commit.
5. **Optional brownfield wiki seeding (`seed-wiki.sh`):** If `docs/wiki/index.md` is still the minimal stub and the repository contains existing code/manifests, `setup-container.sh` offers to run `seed-wiki.sh` (default `N`). You can also run it directly anytime:
   ```bash
   # Seed from the whole repository
   seed-wiki.sh

   # Or seed incrementally for large repositories
   seed-wiki.sh src/api src/core
   ```
   `seed-wiki.sh` runs under `FACTORY_ROLE=wiki` (`factory-wiki` UID) so it can read source files but **cannot modify anything outside `docs/wiki/`**. It uses allowlisted `obsidian-wiki` skills to generate `overview.md`, `modules/<name>.md`, `conventions.md`, categorized `index.md`, and a `SEED` entry in `log.md`, leaving all edits unstaged for review.
6. **Outbox export (`export-outbox.sh`):** After committing onboarding or wiki-seed updates inside `/workspace`, `setup-container.sh` offers to export `/outbox/onboard.bundle` so you can pull those non-Work-Order commits back to the host. You can also export manually anytime:
   ```bash
   export-outbox.sh --name wiki-seed
   ```

---

## Step 5: Pull Onboarding Commits Back to the Host

From `existing-app` on your host (checked out on the same branch, e.g. `develop`, with a clean tree):

```bash
../factory-engine/bin/pull-outbox.sh onboard
```

If you exported under another name (e.g. `wiki-seed` or `wiki-lint`), pass that name:

```bash
../factory-engine/bin/pull-outbox.sh wiki-seed
```

Later, whenever you commit directly on the host, bring those commits into the container with:

```bash
sync-from-host.sh
```

---

## Step 6: Run Work Orders on Your Integration Branch

With onboarding commits pulled back to the host, run normal Work Orders on your active branch (for example `develop` while leaving `main` clean for releases):

```bash
plan-wo.sh my-feature
run-wo.sh docs/work-orders/WO-001-my-feature.md
ship-wo.sh docs/work-orders/WO-001-my-feature.md
```

- `run-wo.sh` records `Base-Branch` (e.g. `develop`) in `trailers.txt` and passes it to `/factory-review`.
- `ship-wo.sh` merges into and bundles the active branch matching `Base-Branch` (and refuses accidental cross-branch ships unless `--allow-branch-mismatch` is passed).
- Pull shipped bundles onto your host branch with `../factory-engine/bin/pull-outbox.sh`.

---

## Brownfield Troubleshooting

- **Scaffolded files are missing inside `/workspace`:** They were likely left uncommitted on the host before container start. Commit them on the host (`git add -A && git add --chmod=+x scripts/verify.sh tests/acceptance/smoke.sh && git commit ...`), then run `sync-from-host.sh` inside the container.
- **VS Code opened your old devcontainer instead of `factory-engine`:** Run **Dev Containers: Rebuild and Reopen in Container** and pick `AI Software Factory (<project>)`, or re-run `init-project.sh --devcontainer replace <existing-app>` to back up and replace `.devcontainer/devcontainer.json`.
- **Host `/repo` and `/workspace` are on different branches:** `setup-container.sh` flags the mismatch. Run `sync-from-host.sh <branch>` and `git checkout <branch>` inside `/workspace` so both match before planning or shipping.
- **Wiki seeding is slow or broad on a large monorepo:** Pass specific directories to `seed-wiki.sh` (e.g. `seed-wiki.sh services/billing`) and commit each pass incrementally, then export with `export-outbox.sh --name wiki-seed`.
- **Uncommitted wiki-seed or lint edits:** Both `seed-wiki.sh` and `lint-wiki.sh --fix` leave changes unstaged for review. Review `git status` / `git diff docs/wiki`, commit, and run `export-outbox.sh --name wiki-seed` (or `wiki-lint`).
- **Keeping onboarded projects up to date:** Run `../factory-engine/bin/upgrade-project.sh [--diff] [--apply]` from your project root on the host to audit and apply safe updates (e.g. `--pids-limit`, shared `agy` auth volumes, `TEMPLATE.md` parser markers, executable script modes) without overwriting customizations.
