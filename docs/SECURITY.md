# Security & Isolation Architecture Reference

This document details the Ring-0 containment model, per-stage UID isolation, container hardening, HMAC verification provenance, supply-chain pinning, and deliberate non-goals of `factory-engine`.

---

## 1. Ring-0 Trust Boundaries

`factory-engine` separates **host state**, **orchestration engine**, **human/orchestrator state**, and **AI agent execution** into distinct kernel-enforced layers:

| Asset / Path | Ownership / Mount | Permissions | Purpose |
| :--- | :--- | :--- | :--- |
| `/repo` (host checkout) | Host bind mount, `readonly` | Kernel `:ro` | Prevents any container process from mutating host files or `.git/hooks`. |
| `/opt/factory` (`factory-engine`) | Host bind mount, `readonly` | Kernel `:ro` | Prevents agents from editing orchestration scripts, Git hooks, or first-party `SKILL.md` files. |
| `/opt/external-skills` | `root:root` | `a+rX,go-w` | Pinned `obsidian-wiki` skills baked into the image. |
| `/etc/factory/skills.json` | `root:root` | `0644` | Canonical skill registry (symlinked into `/home/vscode/.gemini/config/skills.json` and each stage's ephemeral `HOME`). |
| `/usr/local/bin/agy` | `root:root` | `0755` | `agy` CLI binary, immutable to both `vscode` and stage UIDs. |
| `/usr/local/libexec/factory/run-stage` | `root:root` | `0755` | Root-owned stage launcher invoked via one-way `sudo`. |
| `/home/vscode` | `vscode:vscode` | `0700` | Human/orchestrator config and `~/.factory/hmac.key`. |
| `factory-agy-cli` / `factory-agy-config` | Docker named volumes (`vscode:vscode`) | `0700` | Persistent interactive `agy` auth (`/home/vscode/.gemini/antigravity-cli`, `/home/vscode/.config/antigravity`) shared across rebuilds and projects; copied via allowlist into ephemeral `STAGE_HOME`, inaccessible to `factory-*` UIDs. |
| `/var/cache/factory/build` | Docker named volume (`factory-build:factory-build`) | `0700` | Per-project persistent toolchain/dependency cache for `factory-build` only (`EACCES` to `vscode`, `factory-qa`, `factory-review`, `factory-wiki`). |
| `/var/cache/factory/qa` | Docker named volume (`factory-qa:factory-qa`) | `0700` | Per-project persistent toolchain/dependency cache for `factory-qa` only (`EACCES` to `vscode`, `factory-build`, `factory-review`, `factory-wiki`). |
| `/outbox` | `vscode:vscode` | `0700` | Verified Git bundles and archived run logs awaiting human pull. |
| `/workspace/.worktrees/.logs/` | `vscode:vscode` | `0700` | Stage logs, attempt counters, locks, `trailers.txt`, and `trailers.txt.hmac`. |

---

## 2. Per-Stage UID Isolation (Option A1)

### Users, Groups, and One-Way Privilege Drop

- **Orchestrator (`vscode`, UID/GID `1001`):** Owns `/workspace`, `/outbox`, `/home/vscode`, and `.worktrees/.logs/`. Runs `plan-wo.sh`, `run-wo.sh`, `ship-wo.sh`, and `lint-wiki.sh`.
- **Stage Users (`1002`–`1005`):** `factory-build`, `factory-qa`, `factory-review`, and `factory-wiki` (shell `/usr/sbin/nologin`). Each belongs **only** to its own primary group and the shared `factory-agents` group (`1010`), never `vscode`.
- **Supplementary Groups on `vscode`:** `vscode` belongs to `factory-build`, `factory-qa`, `factory-review`, `factory-wiki`, and `factory-agents` so the orchestrator can `chgrp` files to stage groups and clean up stage-created artifacts (`umask 0002`) with **zero `root` execution at runtime**.
- **One-Way `sudo` Rule (`/etc/sudoers.d/factory-stages`, `0440`, checked with `visudo -cf`):**
  - Only `vscode` may invoke only `/usr/local/libexec/factory/run-stage` as `factory-{build,qa,review,wiki}` with `NOPASSWD`, `env_reset`, `secure_path="/opt/factory/bin:/usr/local/bin:/usr/bin:/bin"`, and narrow `env_keep` (`GEMINI_API_KEY`, `GOOGLE_API_KEY`, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`).
  - Nobody can `sudo` to `root`. Stage users have **zero** `sudo` privileges and cannot switch to `vscode` or each other.

### Ephemeral `HOME` & Interactive `agy` Auth Handoff

Before launching an agent stage, `factory_stage_prepare_handoff` ([lib/common.sh](../lib/common.sh)) creates a temporary handoff directory (`/tmp/factory-handoff-XXXXXX`, `0750 vscode:factory-<role>`):

1. Writes the stage prompt (`0640`).
2. Copies only allowlisted interactive `agy` authentication paths from `/home/vscode` (`FACTORY_AUTH_COPY_PATHS`, default `.gemini/antigravity-cli:.gemini/oauth_creds.json:.gemini/google_accounts.json:.config/antigravity`), skipping symlinks and explicitly rejecting any path matching `*skills*`, `*rules*`, `*hooks*`, `*plugins*`, `*GEMINI.md*`, `*AGENTS.md*`, `*hmac*`, or `*.factory*`.
3. Inside `run-stage`, the stage UID creates a fresh `STAGE_HOME` (`/tmp/factory-home-XXXXXX`, `0700`, wiped on exit), symlinks `/etc/factory/skills.json` into `$STAGE_HOME/.gemini/config/skills.json`, copies the handoff auth files (`0600`), writes a minimal `$STAGE_HOME/.gitconfig` trusting only the stage workdir, and runs `agy` with `HOME="$STAGE_HOME"`.

Because non-interactive stages (`build`, `qa`, `review`, `wiki`) run headless (`agy -p`) inside an ephemeral `STAGE_HOME` with no TTY or interactive `settings.json`, `AGY_FLAGS` defaults to `--dangerously-skip-permissions`. Tool containment is enforced at the kernel/Git boundary (per-UID filesystem ACLs, `NoNewPrivs`, read-only `/repo` and `/opt/factory`, `githooks/pre-commit`, and post-stage integrity guards) rather than client-side prompts; interactive stages (`plan-wo.sh`, `--onboard`) do not pass `AGY_FLAGS`.

Result: stages cannot read `/home/vscode` directly and **cannot persist rules, hooks, or prompt injections** across stages. Instead of exposing `.worktrees/.logs/`, `run-wo.sh` copies only the specific read-only logs needed by each stage into temporary `0750` directories readable by the active stage UID (`build.prev.log`, `verify.prev.log`, `qa.prev.log`, and `review.prev.log` on retries for `build`; `review.prev.log` on retries for `qa`; and `verify.log` and `qa.log` for `review`).

### Per-Role Persistent Toolchain Caches

To avoid re-downloading toolchains and dependencies (Gradle distributions/JDKs, Maven jars, npm, pip, Go modules, Cargo crates) on every ephemeral stage run while preserving strict cross-role isolation, [templates/devcontainer.json](../templates/devcontainer.json) mounts separate per-project Docker volumes at `/var/cache/factory/build` (`0700 factory-build:factory-build`) and `/var/cache/factory/qa` (`0700 factory-qa:factory-qa`).

- **Zero cross-role sharing:** `factory-build` gets `EACCES` on `/var/cache/factory/qa` and vice versa; `factory-review` and `factory-wiki` receive neither cache env vars nor access.
- **Pre-stage sanitization:** Before launching `agy`, `run-stage` deletes executable/hook/config paths inside the active role's cache (`gradle/init.d`, `gradle/init.gradle*`, `cargo/bin`, `cargo/config*`, `npm/_npx`) and never adds cache directories to `PATH`. Because `$STAGE_HOME` remains ephemeral, `mavenLocal()` (`$HOME/.m2`) is still wiped after every stage.
- **Clean-room override & reset:** Pass `FACTORY_STAGE_CACHE=0` for a one-off uncached run, or run `clean-wo.sh --clear-caches` (which invokes `run-stage --clear-cache` as each stage UID with zero `root` escalation) to wipe both caches cleanly.

### Isolated Per-Work-Order Clones & Kernel Permissions

`run-wo.sh` clones `$REPO_ROOT` into `.worktrees/<wo-slug>` (`git clone --local --no-hardlinks`, `core.sharedRepository=group`, `core.logAllRefUpdates=false`, `.git/logs` removed) so `/workspace/.git` stays untouchable by agents.

Before each stage, `factory_prepare_stage_perms` configures kernel permissions (always using `find ... ! -type l` so symlinks cannot be abused):

| Stage (`FACTORY_ROLE`) | Allowed Writes | Protected / Read-Only | `.git` Handling |
| :--- | :--- | :--- | :--- |
| `build` | Application source paths (`2775` / `0664` `vscode:factory-build`) | `FACTORY_PROTECTED_PATHS` locked to `vscode:vscode` `g-w,o-w`; ancestor dirs (`.`, `docs`, `tests`, ...) set sticky `1775` so protected entries cannot be unlinked/renamed. | `.git/` sticky `1775 vscode:factory-agents`; `config`/`HEAD`/`hooks` locked `vscode:vscode`; `objects/` `2775 factory-agents`; `refs/heads/feat/` `2775 factory-build`; staging uses `GIT_INDEX_FILE=.git/stage-index/index` (`2775`/`0664`), synced back to `.git/index` by `vscode` post-stage. |
| `qa` | `tests/acceptance/` (`2775` / `0664` `vscode:factory-qa`) | Entire rest of clone (`g-w,o-w`) | Same sticky `.git/` isolation with `refs/heads/feat/` and `stage-index/` scoped to `factory-qa`. |
| `review` | None (kernel `EACCES` everywhere) | Entire clone and `.git/` locked (`g-w,o-w`) | Read-only (`g-w,o-w`). |
| `wiki` | `$WIKI_DIR` (`2775` / `0664` `vscode:factory-wiki`) | `/workspace/.git` and all non-wiki files (`g-w,o-w`) | Read-only (`g-w,o-w`); orchestrator commits verified wiki edits as `vscode`. |

After every stage exits, `run-stage --cleanup` normalizes modes (`u+rwX,g+rwX,o-w`) on non-symlink files created by that stage UID (defeating adversarial `chmod 000` or `chmod 777`). Once `review` approves, `run-wo.sh` fetches `refs/heads/feat/<slug>` back into `/workspace`.

---

## 3. Container Capability Hardening

- **Container `runArgs`** ([templates/devcontainer.json](../templates/devcontainer.json)):
  - `--cap-drop=ALL`: drops 10 of Docker's 14 default capabilities (`NET_RAW`, `FOWNER`, `KILL`, `SYS_CHROOT`, `SETFCAP`, `MKNOD`, `NET_BIND_SERVICE`, etc.).
  - `--cap-add=CHOWN`, `--cap-add=SETUID`, `--cap-add=SETGID`, `--cap-add=AUDIT_WRITE`: minimal 4 capabilities required for host-initiated IDE Dev Containers attach (`docker exec -u root ... chown vscode:` on its bootstrap script) and `vscode`'s one-way `sudo` transition into `factory-*`. Runtime processes under `vscode` and `factory-*` remain at `CapEff: 0000000000000000` with zero root escalation.
  - `--pids-limit=2048`: bounds runaway build/test forks while safely accommodating VS Code Server alongside multi-JVM and Gradle TestKit workloads.
- **Per-Stage `NoNewPrivs`:** `run-stage` invokes `agy` via `setpriv --no-new-privs`, irreversibly setting `NoNewPrivs: 1` across the entire agent process tree.

---

## 4. HMAC Verification Record Signing (`trailers.txt.hmac`)

`ship-wo.sh` relies on `trailers.txt` to verify which commit passed `BUILD`, `VERIFY`, `QA`, and `REVIEW`. Even though `.worktrees/.logs/` is `0700 vscode:vscode`, `factory-engine` adds cryptographic provenance as defense-in-depth:

1. **Key Auto-Provisioning (`factory_ensure_hmac_key`):** On the first successful `run-wo.sh`, if `FACTORY_HMAC_KEY_FILE` (default `~/.factory/hmac.key`) does not exist, the orchestrator creates `~/.factory/` (`0700`) and writes 32 random bytes (64 hex chars) atomically with mode `0600`. No manual key setup is required.
2. **Signing (`run-wo.sh`):** Clears `trailers.txt` and `trailers.txt.hmac` at run start and in its failure `EXIT` trap. Only after all four stages pass does `run-wo.sh` write `trailers.txt` and compute `HMAC-SHA256(key, trailers.txt)` into `trailers.txt.hmac` (`0600`). Storing the MAC in a companion file keeps Git merge commit trailers clean.
3. **Verification (`ship-wo.sh`):** When `FACTORY_REQUIRE_HMAC != 0`, `ship-wo.sh` reads the key inside `node` (never exposing it in process `argv` or env), performs constant-time comparison via `crypto.timingSafeEqual` (falling back to `openssl dgst` if `node` is absent), and confirms `Work-Order:`, `QA-Verdict: PASS`, `Review-Verdict: APPROVE`, and both clone/branch `HEAD` SHAs match `Verified-Commit:`.
4. **Container Rebuild Lifecycle:** Because `/home/vscode` lives in the container layer rather than `/workspace`, **rebuilding the container discards `~/.factory/hmac.key`**. Any unshipped Work Order verified before the rebuild will fail closed in `ship-wo.sh`. Recover by re-running `run-wo.sh <wo>` (recommended) or bypassing once with `FACTORY_REQUIRE_HMAC=0 ship-wo.sh <wo>`.
5. **Scope vs. GPG/SSH Signing:** This HMAC provides local container provenance between `run-wo.sh` and `ship-wo.sh`; it does not replace asymmetric GPG/SSH Git commit signing on your host after pulling an `/outbox` bundle.

---

## 5. Same-UID Defense-in-Depth (`FACTORY_ISOLATE_UID=0` Fallback)

When running outside the container (e.g. unit tests or CI runners without `sudo`), `FACTORY_ISOLATE_UID=auto` falls back to same-UID guards in [lib/common.sh](../lib/common.sh):

- Demotes `$HOME/.local/bin` to the end of `PATH` and resolves `git`/`timeout` from system directories (`/usr/local/bin`, `/usr/bin`, `/bin`).
- Runs inspection and reset guards via `factory_guard_git` (`GIT_CONFIG_GLOBAL=/dev/null`, `-c core.fsmonitor=`, `-c core.untrackedCache=false`, `-c diff.external=`, `-c status.showUntrackedFiles=normal`, `-c core.hooksPath="$HOOKS_DIR"`).
- Snapshots `git config --list --show-origin` before and after every stage (`factory_assert_stage_integrity`).
- Enforces role path boundaries via both [githooks/pre-commit](../githooks/pre-commit) and post-stage `factory_assert_scope`, enforces strict last-line `VERDICT:` parsing, and bounds stage execution with `FACTORY_STAGE_TIMEOUT` (default `60m`).

---

## 6. Supply-Chain Pinning & Automated Maintenance

- **Pinned Inputs:** [.devcontainer/Dockerfile](../.devcontainer/Dockerfile) pins `node:22-trixie-slim` by multi-arch `@sha256` manifest digest and `obsidian-wiki` by full commit SHA (`OBSIDIAN_WIKI_REF`). GitHub Actions workflows pin actions by commit SHA. `agy` is installed via its SHA-512-verified bootstrapper and logs its installed version and SHA-256 at image build time.
- **Dependabot ([.github/dependabot.yml](../.github/dependabot.yml)):** Opens grouped weekly Monday PRs for Docker base image digests and GitHub Actions commits.
- **Weekly Maintenance ([.github/workflows/maintenance.yml](../.github/workflows/maintenance.yml)):** Rebuilds images with `--no-cache`, runs `run-all.sh` and `test-container.sh`, scans `factory-engine:test-runtime` with SHA-256-verified `osv-scanner` (writing `$GITHUB_STEP_SUMMARY` and optional SARIF upload), checks upstream versions via `check-updates.sh`, and maintains a single rolling GitHub Issue (`Maintenance: Upstream Updates & Image Scan`) whenever CVEs or upstream updates are detected.

---

## 7. Current Limits & Deliberate Non-Goals

- **Remaining Shared Surface:** Stage UIDs share the container's network and PID namespace, and `agy` receives a copy of the active user's interactive OAuth token inside its ephemeral `HOME` while running.
- **Deliberate Non-Goals (Pragmatic Solo-Dev Scope):**
  1. **Container-wide `--security-opt=no-new-privileges:true`:** Disables `setuid` globally, which would block `vscode`'s one-way `sudo` into `factory-*`. `setpriv --no-new-privs` inside `run-stage` enforces `NoNewPrivs: 1` for every agent process tree instead.
  2. **Network egress proxies / domain allowlists:** High maintenance overhead for a solo workstation as package registries (npm, PyPI, Maven/Gradle), CDNs, and model APIs evolve; `/repo:ro` and keeping host secrets/SSH keys out of the container bound the blast radius.
  3. **Removing `openssh-client` from `runtime`:** Saves ~2 MB while breaking manual SSH Git operations inside the container.
  4. **Per-stage ephemeral containers (Docker-outside-of-Docker):** Mounting `/var/run/docker.sock` inside a devcontainer exposes host-root equivalence, while host-driven orchestration breaks the single-devcontainer VS Code workflow on Windows.
