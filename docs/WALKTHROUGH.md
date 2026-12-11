# Worked Walkthrough: Building Your First Project End-to-End

This walkthrough follows a complete, real run of `factory-engine` from an empty directory to a verified, shipped, and host-pulled zero-dependency Node.js 22 CLI (`my-json-cli`). For a shorter reference checklist, see [GETTING-STARTED.md](GETTING-STARTED.md).

---

## Step 1: Bootstrap the Sibling Repository (Host)

From the parent directory holding `factory-engine` (using **Git Bash** on Windows, or standard `bash` on macOS/Linux):

```bash
./factory-engine/bin/init-project.sh --stack node my-json-cli
```

*(If you are starting without choosing a stack preset yet, use `--no-java --no-python` and let `/factory-onboard` configure `AGENTS.md` and `scripts/verify.sh` interactively in Step 3.)*

`init-project.sh` initializes `my-json-cli` on `main`, seeds repo-local `user.name` and `user.email` from your host Git config, disables unneeded Java/Python image layers for `--stack node`, stages `scripts/verify.sh` and `tests/acceptance/smoke.sh` with Git executable mode `100755`, and creates the initial commit:

```text
Initialized Git repository in .../my-json-cli (branch: main)
Stack profile: node
  created: .devcontainer/devcontainer.json
  created: AGENTS.md
  created: docs/work-orders/TEMPLATE.md
  created: .gitignore
  created: .gitattributes
  created: docs/wiki/index.md
  created: docs/wiki/log.md
  created: scripts/verify.sh
  created: tests/acceptance/smoke.sh
Created initial commit on branch 'main'.
```

---

## Step 2: Open in VS Code Dev Container

Open `my-json-cli` in VS Code and run:

> **Dev Containers: Rebuild and Reopen in Container**

When the container starts:
- `/repo` (`my-json-cli`) and `/opt/factory` (`factory-engine`) are mounted `:ro`.
- `postStartCommand` runs `/opt/factory/bin/setup-workspace.sh /repo /workspace`, cloning `/repo` into `/workspace`, locking `core.hooksPath=/opt/factory/githooks`, and propagating your Git identity.
- Shared `factory-agy-cli` and `factory-agy-config` Docker volumes mount your `agy` OAuth state at `/home/vscode/.gemini/antigravity-cli` and `/home/vscode/.config/antigravity` (`0700 vscode:vscode`), persisting login across rebuilds and sibling projects.

---

## Step 3: Container Setup & Smart Onboarding (`setup-container.sh`)

Inside the VS Code container terminal, run:

```bash
setup-container.sh
```

- If you have not signed in to `agy` yet inside Linux, `setup-container.sh` launches `agy` once so you can complete login (or you can export `GEMINI_API_KEY`).
- If `AGENTS.md` or `scripts/verify.sh` still uses starter placeholders (or whenever you pass `setup-container.sh --onboard`), it launches interactive `agy` (`$PLAN_MODEL`) and prompts you to run:

```text
/factory-onboard
```

When `/factory-onboard` asks what you are building, give it concrete boundaries:

> - **Purpose & stack:** A small zero-dependency Node.js 22 CLI toolkit (in `src/cli.js`) used to validate the `factory-engine` pipeline end-to-end.
> - **Run command (for `/factory-qa`):** `node src/cli.js`
> - **Verification sensor (`./scripts/verify.sh`):** Run `node --check` on any `*.js` files under `src/` and run `node --test` on any `tests/unit/*.test.js` files if present (exiting `0` cleanly when `src/` or `tests/unit/` is still empty).
> - **Acceptance suite command:** `for t in tests/acceptance/*.sh; do bash "$t"; done`

Once `/factory-onboard` finishes and exits `agy`, `setup-container.sh` displays `git diff --stat` and asks to commit (`chore(factory): configure AGENTS.md and verify.sh`). Confirm with **`y`**.

You can re-verify readiness non-interactively anytime with `setup-container.sh --check`:

```text
=== [1/5] Workspace Check ===
  [OK]   Git workspace: /workspace

=== [2/5] Ring-0 & Isolation Status ===
  [OK]   /opt/factory is mounted read-only
  [OK]   /repo is mounted read-only
  [OK]   Outbox writable: /outbox
  [OK]   Per-stage UID isolation is active

=== [3/5] Git Identity ===
  [OK]   Git identity configured (Your Name <you@example.com>)

=== [4/5] agy Authentication & Models ===
  [OK]   'agy' authenticated (20 model(s) listed)
  [OK]   PLAN_MODEL=gemini-4-neon-high
  [OK]   BUILD_MODEL=gemini-pro-orchestrator-neon
  [OK]   QA_MODEL=gemini-4-hydrogen-high
  [OK]   REVIEW_MODEL=claude-sonnet-5-5-medium
  [OK]   WIKI_MODEL=gemini-4-hydrogen-high

=== [5/5] Project Factory Contract ===
  [OK]   docs/work-orders/TEMPLATE.md exists
  [OK]   scripts/verify.sh is present and executable
  [OK]   tests/acceptance/ directory exists
  [OK]   .gitignore ignores .worktrees/
  [OK]   AGENTS.md exists

=== Container is ready for factory-engine ===
```

---

## Step 4: Plan `WO-001` (`plan-wo.sh`)

Create and plan your first Work Order inside `/workspace`:

```bash
plan-wo.sh json-formatter
```

Inside `agy`, invoke `/factory-plan`:

```text
/factory-plan docs/work-orders/WO-001-json-formatter.md
```

Paste the goal specification:

> Build a zero-dependency Node.js 22 CLI at `src/cli.js` that reads JSON from a file path argument or `stdin`, pretty-prints it with `--indent <n>` (default `2`) or outputs single-line JSON with `--compact`, supports `--help`, and exits non-zero with a clear `stderr` error message on invalid JSON, missing/unreadable files, or invalid CLI flags. Include unit tests in `tests/unit/cli.test.js` using `node:test`.

Review the drafted `docs/work-orders/WO-001-json-formatter.md` (bounded `Affected Boundaries`, explicit `Non-Goals`, and black-box `Acceptance Criteria`), exit `agy`, and enter **`y`** when `plan-wo.sh` prompts to mark it `Approved` and commit `docs(wo): approve WO-001 (json-formatter)`.

---

## Step 5: Run the Autonomous Pipeline (`run-wo.sh`)

Execute the 4-stage pipeline against the approved Work Order:

```bash
run-wo.sh docs/work-orders/WO-001-json-formatter.md
```

`run-wo.sh` creates an isolated clone at `.worktrees/wo-001-json-formatter` on branch `feat/wo-001-json-formatter` and runs each stage under its own unprivileged UID (`NoNewPrivs: 1` and ephemeral `HOME`):

1. **`[1/4] BUILD`** (`factory-build`) — Implements `src/cli.js` and `tests/unit/cli.test.js` (cannot edit `AGENTS.md`, `docs/`, `scripts/`, or `tests/acceptance/`), committing `feat(cli): implement JSON formatter CLI and unit tests`.
2. **`[2/4] SENSOR`** (`vscode`) — Runs `./scripts/verify.sh`, capturing `verify.log`.
3. **`[3/4] INDEPENDENT QA`** (`factory-qa`) — Fresh-context black-box tests written only under `tests/acceptance/wo-001-json-formatter.sh` (including adversarial cases like malformed `--indent`, trailing garbage, spaced/Unicode paths, and large `stdin` payloads), committing `test(qa): add acceptance tests for WO-001` and ending with `VERDICT: PASS`.
4. **`[4/4] INDEPENDENT REVIEW`** (`factory-review`, read-only) — Audits the full diff alongside `verify.log` and `qa.log`, ending with `VERDICT: APPROVE`.

On a clean single-attempt pass (~5 minutes total in our reference run), `run-wo.sh` writes and HMAC-signs `.worktrees/.logs/wo-001-json-formatter/trailers.txt` (`trailers.txt.hmac`) and fetches `feat/wo-001-json-formatter` back into `/workspace`:

```text
Work-Order: docs/work-orders/WO-001-json-formatter.md
Verified-Commit: 0bf31e8
Factory-Attempts: 1
Build-Model: gemini-pro-orchestrator-neon
QA-Model: gemini-4-hydrogen-high
Review-Model: claude-sonnet-5-5-medium
Verify-Sensor: PASS (2s)
QA-Verdict: PASS
Review-Verdict: APPROVE
Stage-Durations: build=194s verify=2s qa=94s review=23s total=313s
Factory-Timestamp: 2026-12-11T22:06:43Z
```

---

## Step 6: Human-Gated Ship (`ship-wo.sh`)

Review and merge the verified branch locally:

```bash
ship-wo.sh docs/work-orders/WO-001-json-formatter.md
```

`ship-wo.sh` checks `trailers.txt.hmac` using constant-time verification and prints the diff summary alongside the provenance block:

```text
=== Factory Provenance ===
...
Review-Verdict: APPROVE
...
HMAC-Signature: VERIFIED (sha256:...)
```

After you answer the review/merge prompts (`y` to merge):
1. Merges `feat/wo-001-json-formatter` (`--no-ff`) into local `main` with provenance trailers.
2. Runs `factory-wiki` to compile the Work Order and diff into `docs/wiki/` (`concepts/*`, `references/*`, `index.md`, `log.md`).
3. Checks off all Acceptance Criteria in `docs/work-orders/WO-001-json-formatter.md`, flips `Status` to `Done`, and logs the run in `metrics/run-log.md`.
4. Archives logs + `trailers.txt.hmac` to `/outbox/wo-001-json-formatter-logs/`, removes the isolated worktree/branch, and exports `/outbox/wo-001-json-formatter.bundle`.

---

## Step 7: Pull onto the Host & Verify (`pull-outbox.sh`)

Back on your **host terminal** inside `my-json-cli` (Git Bash on Windows, or macOS/Linux):

```bash
../factory-engine/bin/pull-outbox.sh --list
../factory-engine/bin/pull-outbox.sh
```

Verify the 6 commits now on your host `main` branch (`docs(wo)` → `feat(cli)` → `test(qa)` → `feat: merge WO-001` → `docs(wiki)` → `chore(factory)`):

```bash
git log --oneline -n 6
```

Test the shipped CLI directly on the host:

- **macOS / Linux:**
  ```bash
  echo '{"hello":"factory","ok":true}' | node src/cli.js
  ```
- **Windows (Git Bash):** Git Bash wraps `node` with `winpty` for interactive REPLs, which rejects piped `stdin` (`stdin is not a tty`). Invoke `node.exe` directly when piping:
  ```bash
  echo '{"hello":"factory","ok":true}' | node.exe src/cli.js
  ```

Expected output:

```json
{
  "hello": "factory",
  "ok": true
}
```

---

## Optional Step 8: Day-2 Wiki Audit & Host Sync

Inside the container terminal:

- Audit `docs/wiki/` read-only for drift or orphan pages:
  ```bash
  lint-wiki.sh
  ```
- Fast-forward `/workspace` whenever you commit directly on the host:
  ```bash
  sync-from-host.sh
  ```
