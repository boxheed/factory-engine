#!/usr/bin/env bash
# Integration tests for read-only /repo isolation via bin/setup-workspace.sh
# and bundle export / tamper checks in run-wo.sh & ship-wo.sh.

set -euo pipefail

# shellcheck source=tests/test-helpers.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-helpers.sh"

echo "=== Testing read-only /repo isolation (setup-workspace.sh) ==="

SETUP_SCRIPT="${ENGINE_ROOT}/bin/setup-workspace.sh"

make_clean_host_repo() {
  local dir="$1"
  init_git_repo "$dir"
  printf 'hello\n' > "${dir}/README.md"
  git -C "$dir" add README.md
  git -C "$dir" commit -q -m "init"
}

# 1. Works cleanly when host repo is strictly READ-ONLY (chmod a-w)
TMP1="$(make_temp_dir)"
HOST1="${TMP1}/repo"
WS1="${TMP1}/workspace"
HOME1="${TMP1}/home-empty"
mkdir -p "$WS1" "$HOME1"
make_clean_host_repo "$HOST1"
git -C "$HOST1" remote add origin "https://example.invalid/org/demo.git"
chmod -R a-w "$HOST1"

if HOME="$HOME1" FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST1" "$WS1" >/dev/null 2>&1; then
  pass "setup-workspace succeeds against strictly read-only host repo"
else
  fail "setup-workspace failed against read-only host repo"
fi

assert_eq "$(git -C "$WS1" symbolic-ref --short HEAD)" "main" "workspace cloned on main branch"
assert_eq "$(git -C "$WS1" remote get-url host)" "$HOST1" "workspace 'host' remote points to /repo"
assert_eq "$(git -C "$WS1" remote get-url origin)" "https://example.invalid/org/demo.git" "workspace preserves upstream origin URL"
assert_eq "$(git -C "$WS1" config --get core.hooksPath)" "${ENGINE_ROOT}/githooks" "workspace core.hooksPath configured"
assert_eq "$(git -C "$HOST1" symbolic-ref --short HEAD)" "main" "host repo HEAD remains attached and untouched"
assert_eq "$(HOME="$HOME1" git -C "$WS1" config --local user.name 2>/dev/null || true)" "Test User" "setup-workspace propagates local user.name on fresh clone"
assert_eq "$(HOME="$HOME1" git -C "$WS1" config --local user.email 2>/dev/null || true)" "test@local" "setup-workspace propagates local user.email on fresh clone"

# 2. Idempotent re-run fetches new host commits read-only and backfills missing Git identity
chmod -R u+w "$HOST1"
printf 'second commit\n' >> "${HOST1}/README.md"
git -C "$HOST1" add README.md
git -C "$HOST1" commit -q -m "host update"
HOST1_NEW_SHA="$(git -C "$HOST1" rev-parse HEAD)"
chmod -R a-w "$HOST1"
git -C "$WS1" config --local --unset-all user.name 2>/dev/null || true
git -C "$WS1" config --local --unset-all user.email 2>/dev/null || true

if HOME="$HOME1" FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST1" "$WS1" >/dev/null 2>&1; then
  pass "setup-workspace idempotent re-run succeeds on existing workspace"
else
  fail "setup-workspace idempotent re-run failed"
fi

assert_eq "$(git -C "$WS1" rev-parse host/main)" "$HOST1_NEW_SHA" "idempotent re-run fetches new commits from host remote"
assert_eq "$(HOME="$HOME1" git -C "$WS1" config --local user.name 2>/dev/null || true)" "Test User" "setup-workspace backfills local user.name on idempotent re-run"
assert_eq "$(HOME="$HOME1" git -C "$WS1" config --local user.email 2>/dev/null || true)" "test@local" "setup-workspace backfills local user.email on idempotent re-run"

# 3. Rejects non-empty non-git target directory
TMP2="$(make_temp_dir)"
HOST2="${TMP2}/repo"
WS2="${TMP2}/workspace"
mkdir -p "$WS2"
make_clean_host_repo "$HOST2"
printf 'junk\n' > "${WS2}/stray.txt"

if FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST2" "$WS2" >/dev/null 2>&1; then
  fail "setup-workspace overwrote non-empty workspace"
else
  pass "setup-workspace rejects non-empty non-git workspace"
fi

# 4. Rejects volume mismatch (different repo root commit)
TMP3="$(make_temp_dir)"
HOST3A="${TMP3}/repo-a"
HOST3B="${TMP3}/repo-b"
WS3="${TMP3}/workspace"
mkdir -p "$WS3"
make_clean_host_repo "$HOST3A"
init_git_repo "$HOST3B"
printf 'other\n' > "${HOST3B}/other.txt"
git -C "$HOST3B" add other.txt
git -C "$HOST3B" commit -q -m "unrelated root"

FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST3A" "$WS3" >/dev/null 2>&1
if FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST3B" "$WS3" >/dev/null 2>&1; then
  fail "setup-workspace allowed mismatched volume"
else
  pass "setup-workspace rejects mismatched repository volume"
fi

# 5. Bundle export round-trip: host repo can pull shipped bundle cleanly
TMP4="$(make_temp_dir)"
HOST4="${TMP4}/repo"
WS4="${TMP4}/workspace"
OUTBOX4="${TMP4}/outbox"
mkdir -p "$WS4" "$OUTBOX4"
make_clean_host_repo "$HOST4"
FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST4" "$WS4" >/dev/null 2>&1

printf 'verified change\n' > "${WS4}/feature.txt"
git -C "$WS4" add feature.txt
git -C "$WS4" commit -q -m "feat: verified work"
git -C "$WS4" bundle create "${OUTBOX4}/wo-001.bundle" main >/dev/null

git -C "$HOST4" pull -q --ff-only "${OUTBOX4}/wo-001.bundle" main
assert_file_exists "${HOST4}/feature.txt" "host repo pulls exported bundle cleanly with --ff-only"

# 6. sync-from-host.sh: main, develop (active & explicit), ahead, diverged, and dirty guards
SYNC_SCRIPT="${ENGINE_ROOT}/bin/sync-from-host.sh"
TMP5="$(make_temp_dir)"
HOST5="${TMP5}/repo"
WS5="${TMP5}/workspace"
mkdir -p "$WS5"
make_clean_host_repo "$HOST5"
git -C "$HOST5" checkout -q -b develop
printf 'dev init\n' > "${HOST5}/dev.txt"
git -C "$HOST5" add dev.txt
git -C "$HOST5" commit -q -m "feat: init develop"
git -C "$HOST5" checkout -q main
FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST5" "$WS5" >/dev/null 2>&1

# 6a. Fast-forward current branch (main) when host moves ahead
printf 'host main 2\n' >> "${HOST5}/README.md"
git -C "$HOST5" add README.md
git -C "$HOST5" commit -q -m "docs: host main 2"
HOST5_MAIN2="$(git -C "$HOST5" rev-parse HEAD)"
(cd "$WS5" && "$SYNC_SCRIPT" >/dev/null)
assert_eq "$(git -C "$WS5" rev-parse main)" "$HOST5_MAIN2" "sync-from-host fast-forwards current branch (main)"
if (cd "$WS5" && "$SYNC_SCRIPT" >/dev/null 2>&1); then
  pass "sync-from-host succeeds idempotently when already up to date"
else
  fail "sync-from-host failed on up-to-date branch"
fi

# 6b. Explicit branch argument creates and fast-forwards develop while staying on main
HOST5_DEV1="$(git -C "$HOST5" rev-parse develop)"
(cd "$WS5" && "$SYNC_SCRIPT" develop >/dev/null)
assert_eq "$(git -C "$WS5" rev-parse develop)" "$HOST5_DEV1" "sync-from-host <branch> creates local develop from host/develop"
assert_eq "$(git -C "$WS5" symbolic-ref --short HEAD)" "main" "sync-from-host <branch> keeps HEAD on main"

git -C "$HOST5" checkout -q develop
printf 'dev 2\n' >> "${HOST5}/dev.txt"
git -C "$HOST5" add dev.txt
git -C "$HOST5" commit -q -m "feat: dev 2"
HOST5_DEV2="$(git -C "$HOST5" rev-parse develop)"
(cd "$WS5" && "$SYNC_SCRIPT" develop >/dev/null)
assert_eq "$(git -C "$WS5" rev-parse develop)" "$HOST5_DEV2" "sync-from-host <branch> fast-forwards non-checked-out develop"

# 6c. Default branch detection works when checked out on develop
git -C "$WS5" checkout -q develop
printf 'dev 3\n' >> "${HOST5}/dev.txt"
git -C "$HOST5" add dev.txt
git -C "$HOST5" commit -q -m "feat: dev 3"
HOST5_DEV3="$(git -C "$HOST5" rev-parse develop)"
(cd "$WS5" && "$SYNC_SCRIPT" >/dev/null)
assert_eq "$(git -C "$WS5" rev-parse HEAD)" "$HOST5_DEV3" "sync-from-host defaults to active develop branch"

# 6d. Refuses dirty working tree on checked-out branch
printf 'dirty\n' >> "${WS5}/dev.txt"
if (cd "$WS5" && "$SYNC_SCRIPT" >/dev/null 2>&1); then
  fail "sync-from-host allowed dirty working tree"
else
  pass "sync-from-host rejects dirty working tree"
fi
git -C "$WS5" checkout -- dev.txt

# 6e. Reports workspace ahead without failing
printf 'ws ahead\n' >> "${WS5}/dev.txt"
git -C "$WS5" add dev.txt
git -C "$WS5" commit -q -m "feat: workspace ahead"
WS5_AHEAD_SHA="$(git -C "$WS5" rev-parse HEAD)"
AHEAD_OUT="$(cd "$WS5" && "$SYNC_SCRIPT")"
assert_contains "$AHEAD_OUT" "ahead of 'host/develop'" "sync-from-host reports workspace ahead"
assert_eq "$(git -C "$WS5" rev-parse HEAD)" "$WS5_AHEAD_SHA" "sync-from-host leaves ahead commits intact"

# 6f. Refuses diverged branches cleanly without modifying HEAD
printf 'host diverge\n' > "${HOST5}/host-only.txt"
git -C "$HOST5" add host-only.txt
git -C "$HOST5" commit -q -m "feat: host diverge"
if (cd "$WS5" && "$SYNC_SCRIPT" >/dev/null 2>&1); then
  fail "sync-from-host allowed diverged branch"
else
  pass "sync-from-host refuses diverged branches cleanly"
fi
assert_eq "$(git -C "$WS5" rev-parse HEAD)" "$WS5_AHEAD_SHA" "diverged refusal preserves workspace HEAD"

# 7. init-project.sh: host bootstrapper for sibling consumer repos
INIT_SCRIPT="${ENGINE_ROOT}/bin/init-project.sh"

if "$INIT_SCRIPT" --help >/dev/null 2>&1; then
  pass "init-project.sh --help exits 0"
else
  fail "init-project.sh --help failed"
fi

if "$INIT_SCRIPT" "$ENGINE_ROOT" >/dev/null 2>&1; then
  fail "init-project.sh allowed targeting ENGINE_ROOT"
else
  pass "init-project.sh refuses ENGINE_ROOT"
fi

if "$INIT_SCRIPT" "${ENGINE_ROOT}/nonexistent-subdir" >/dev/null 2>&1; then
  fail "init-project.sh allowed targeting inside ENGINE_ROOT"
else
  pass "init-project.sh refuses subdirectory inside ENGINE_ROOT"
fi

TMP7="$(make_temp_dir)"
HOME7="${TMP7}/home"
mkdir -p "$HOME7"
cat <<'EOF' > "${HOME7}/.gitconfig"
[user]
  name = Bootstrap Tester
  email = bootstrap@local
[commit]
  gpgsign = false
EOF

NEW_PROJ="${TMP7}/canary-new"
HOME="$HOME7" "$INIT_SCRIPT" --no-java --no-python "$NEW_PROJ" >/dev/null 2>&1

assert_file_exists "${NEW_PROJ}/.devcontainer/devcontainer.json" "init-project creates devcontainer.json"
assert_file_exists "${NEW_PROJ}/AGENTS.md" "init-project creates AGENTS.md"
assert_file_exists "${NEW_PROJ}/docs/work-orders/TEMPLATE.md" "init-project creates WO template"
assert_file_exists "${NEW_PROJ}/.gitignore" "init-project creates .gitignore"
assert_file_exists "${NEW_PROJ}/.gitattributes" "init-project creates .gitattributes"
assert_file_exists "${NEW_PROJ}/docs/wiki/index.md" "init-project creates docs/wiki/index.md"
assert_file_exists "${NEW_PROJ}/docs/wiki/log.md" "init-project creates docs/wiki/log.md"
assert_file_exists "${NEW_PROJ}/scripts/verify.sh" "init-project creates scripts/verify.sh"
assert_file_exists "${NEW_PROJ}/tests/acceptance/smoke.sh" "init-project creates tests/acceptance/smoke.sh"

DEVCONTAINER_JSON="$(cat "${NEW_PROJ}/.devcontainer/devcontainer.json")"
assert_contains "$DEVCONTAINER_JSON" '"INSTALL_JAVA": "false"' "init-project --no-java disables Java"
assert_contains "$DEVCONTAINER_JSON" '"INSTALL_PYTHON": "false"' "init-project --no-python disables Python"

assert_eq "$(git -C "$NEW_PROJ" ls-files -s scripts/verify.sh | awk '{print $1}')" "100755" "init-project stages scripts/verify.sh with 100755"
assert_eq "$(git -C "$NEW_PROJ" ls-files -s tests/acceptance/smoke.sh | awk '{print $1}')" "100755" "init-project stages tests/acceptance/smoke.sh with 100755"
assert_eq "$(git -C "$NEW_PROJ" config --local user.name 2>/dev/null || true)" "Bootstrap Tester" "init-project seeds local git user.name from host"
assert_eq "$(git -C "$NEW_PROJ" config --local user.email 2>/dev/null || true)" "bootstrap@local" "init-project seeds local git user.email from host"
assert_eq "$(git -C "$NEW_PROJ" symbolic-ref --short HEAD)" "main" "init-project initializes main branch"
if git -C "$NEW_PROJ" rev-parse --verify HEAD >/dev/null 2>&1; then
  pass "init-project creates initial commit"
else
  fail "init-project failed to create initial commit"
fi

# 7b. Existing repo: preserves AGENTS.md, updates .gitignore, adds missing files, does not auto-commit
EXIST_PROJ="${TMP7}/canary-existing"
init_git_repo "$EXIST_PROJ"
printf '# Custom Guide\n' > "${EXIST_PROJ}/AGENTS.md"
printf 'node_modules/\n' > "${EXIST_PROJ}/.gitignore"
git -C "$EXIST_PROJ" add AGENTS.md .gitignore
git -C "$EXIST_PROJ" commit -q -m "chore: initial app"
EXIST_HEAD="$(git -C "$EXIST_PROJ" rev-parse HEAD)"

HOME="$HOME7" "$INIT_SCRIPT" "$EXIST_PROJ" >/dev/null 2>&1
assert_eq "$(cat "${EXIST_PROJ}/AGENTS.md")" "# Custom Guide" "init-project preserves existing AGENTS.md"
assert_contains "$(cat "${EXIST_PROJ}/.gitignore")" ".worktrees/" "init-project appends .worktrees/ to existing .gitignore"
assert_file_exists "${EXIST_PROJ}/scripts/verify.sh" "init-project adds missing scripts/verify.sh to existing repo"
assert_file_exists "${EXIST_PROJ}/docs/work-orders/TEMPLATE.md" "init-project adds missing WO template to existing repo"
assert_eq "$(git -C "$EXIST_PROJ" rev-parse HEAD)" "$EXIST_HEAD" "init-project does not auto-commit over existing history"

# 7c. --no-wiki --no-commit skips wiki and leaves repo without HEAD commit
NOWIKI_PROJ="${TMP7}/canary-nowiki"
HOME="$HOME7" "$INIT_SCRIPT" --no-wiki --no-commit "$NOWIKI_PROJ" >/dev/null 2>&1
assert_dir_missing "${NOWIKI_PROJ}/docs/wiki" "init-project --no-wiki skips docs/wiki"
if git -C "$NOWIKI_PROJ" rev-parse --verify HEAD >/dev/null 2>&1; then
  fail "init-project --no-commit unexpectedly created HEAD commit"
else
  pass "init-project --no-commit leaves repo without HEAD commit"
fi

# 7d. Smart stack detection and --stack profiles
if HOME="$HOME7" "$INIT_SCRIPT" --stack bogus "${TMP7}/bad-stack" >/dev/null 2>&1; then
  fail "init-project allowed invalid --stack bogus"
else
  pass "init-project rejects invalid --stack value"
fi

NODE_PROJ="${TMP7}/canary-node"
HOME="$HOME7" "$INIT_SCRIPT" --stack node "$NODE_PROJ" >/dev/null 2>&1
NODE_DEVCONTAINER="$(cat "${NODE_PROJ}/.devcontainer/devcontainer.json")"
NODE_AGENTS="$(cat "${NODE_PROJ}/AGENTS.md")"
assert_contains "$NODE_DEVCONTAINER" '"INSTALL_JAVA": "false"' "init-project --stack node disables Java"
assert_contains "$NODE_DEVCONTAINER" '"INSTALL_PYTHON": "false"' "init-project --stack node disables Python"
assert_contains "$NODE_AGENTS" "npm start" "init-project --stack node sets Node run command in AGENTS.md"
if grep -qF '# Replace with your' "${NODE_PROJ}/AGENTS.md"; then
  fail "init-project --stack node left placeholder in AGENTS.md"
else
  pass "init-project --stack node removes placeholders from AGENTS.md"
fi
if (cd "$NODE_PROJ" && ./scripts/verify.sh >/dev/null 2>&1); then
  pass "init-project --stack node generates working scripts/verify.sh"
else
  fail "init-project --stack node generated failing scripts/verify.sh"
fi

PY_PROJ="${TMP7}/existing-python"
mkdir -p "$PY_PROJ"
printf '[project]\nname = "demo"\n' > "${PY_PROJ}/pyproject.toml"
HOME="$HOME7" "$INIT_SCRIPT" "$PY_PROJ" >/dev/null 2>&1
PY_DEVCONTAINER="$(cat "${PY_PROJ}/.devcontainer/devcontainer.json")"
PY_AGENTS="$(cat "${PY_PROJ}/AGENTS.md")"
assert_contains "$PY_DEVCONTAINER" '"INSTALL_JAVA": "false"' "init-project auto-detected Python disables Java"
assert_contains "$PY_DEVCONTAINER" '"INSTALL_PYTHON": "true"' "init-project auto-detected Python keeps Python"
assert_contains "$PY_AGENTS" "python3 src/main.py" "init-project auto-detected Python sets Python run command in AGENTS.md"
assert_contains "$(cat "${PY_PROJ}/scripts/verify.sh")" "py_compile" "init-project auto-detected Python writes Python verify.sh"

GO_PROJ="${TMP7}/canary-go"
HOME="$HOME7" "$INIT_SCRIPT" --stack go "$GO_PROJ" >/dev/null 2>&1
GO_DEVCONTAINER="$(cat "${GO_PROJ}/.devcontainer/devcontainer.json")"
GO_AGENTS="$(cat "${GO_PROJ}/AGENTS.md")"
assert_contains "$GO_DEVCONTAINER" '"INSTALL_JAVA": "false"' "init-project --stack go disables Java"
assert_contains "$GO_DEVCONTAINER" '"INSTALL_PYTHON": "false"' "init-project --stack go disables Python"
assert_contains "$GO_DEVCONTAINER" '"INSTALL_GO": "true"' "init-project --stack go enables Go"
assert_contains "$GO_DEVCONTAINER" '"INSTALL_RUST": "false"' "init-project --stack go disables Rust"
assert_contains "$GO_AGENTS" "go run ./..." "init-project --stack go sets Go run command in AGENTS.md"
if grep -qF '# Replace with your' "${GO_PROJ}/AGENTS.md"; then
  fail "init-project --stack go left placeholder in AGENTS.md"
else
  pass "init-project --stack go removes placeholders from AGENTS.md"
fi
if (cd "$GO_PROJ" && ./scripts/verify.sh >/dev/null 2>&1); then
  pass "init-project --stack go generates working scripts/verify.sh"
else
  fail "init-project --stack go generated failing scripts/verify.sh"
fi

RUST_PROJ="${TMP7}/canary-rust"
HOME="$HOME7" "$INIT_SCRIPT" --stack rust "$RUST_PROJ" >/dev/null 2>&1
RUST_DEVCONTAINER="$(cat "${RUST_PROJ}/.devcontainer/devcontainer.json")"
RUST_AGENTS="$(cat "${RUST_PROJ}/AGENTS.md")"
assert_contains "$RUST_DEVCONTAINER" '"INSTALL_JAVA": "false"' "init-project --stack rust disables Java"
assert_contains "$RUST_DEVCONTAINER" '"INSTALL_PYTHON": "false"' "init-project --stack rust disables Python"
assert_contains "$RUST_DEVCONTAINER" '"INSTALL_GO": "false"' "init-project --stack rust disables Go"
assert_contains "$RUST_DEVCONTAINER" '"INSTALL_RUST": "true"' "init-project --stack rust enables Rust"
assert_contains "$RUST_AGENTS" "cargo run --target-dir /tmp/cargo-target --quiet --" "init-project --stack rust sets Rust run command in AGENTS.md"
if grep -qF '# Replace with your' "${RUST_PROJ}/AGENTS.md"; then
  fail "init-project --stack rust left placeholder in AGENTS.md"
else
  pass "init-project --stack rust removes placeholders from AGENTS.md"
fi
if (cd "$RUST_PROJ" && ./scripts/verify.sh >/dev/null 2>&1); then
  pass "init-project --stack rust generates working scripts/verify.sh"
else
  fail "init-project --stack rust generated failing scripts/verify.sh"
fi

AUTO_GO_PROJ="${TMP7}/existing-go"
mkdir -p "$AUTO_GO_PROJ"
printf 'module example.com/demo\n\ngo 1.24\n' > "${AUTO_GO_PROJ}/go.mod"
HOME="$HOME7" "$INIT_SCRIPT" "$AUTO_GO_PROJ" >/dev/null 2>&1
AUTO_GO_DEVCONTAINER="$(cat "${AUTO_GO_PROJ}/.devcontainer/devcontainer.json")"
assert_contains "$AUTO_GO_DEVCONTAINER" '"INSTALL_GO": "true"' "init-project auto-detected Go enables Go"
assert_contains "$AUTO_GO_DEVCONTAINER" '"INSTALL_JAVA": "false"' "init-project auto-detected Go disables Java"
assert_contains "$(cat "${AUTO_GO_PROJ}/scripts/verify.sh")" "go vet ./..." "init-project auto-detected Go writes Go verify.sh"

AUTO_RUST_PROJ="${TMP7}/existing-rust"
mkdir -p "$AUTO_RUST_PROJ"
printf '[package]\nname = "demo"\nversion = "0.1.0"\n' > "${AUTO_RUST_PROJ}/Cargo.toml"
HOME="$HOME7" "$INIT_SCRIPT" "$AUTO_RUST_PROJ" >/dev/null 2>&1
AUTO_RUST_DEVCONTAINER="$(cat "${AUTO_RUST_PROJ}/.devcontainer/devcontainer.json")"
assert_contains "$AUTO_RUST_DEVCONTAINER" '"INSTALL_RUST": "true"' "init-project auto-detected Rust enables Rust"
assert_contains "$AUTO_RUST_DEVCONTAINER" '"INSTALL_JAVA": "false"' "init-project auto-detected Rust disables Java"
assert_contains "$(cat "${AUTO_RUST_PROJ}/scripts/verify.sh")" "cargo check --all-targets" "init-project auto-detected Rust writes Rust verify.sh"

POLY_PROJ="${TMP7}/canary-poly"
HOME="$HOME7" "$INIT_SCRIPT" --stack node --go --rust "$POLY_PROJ" >/dev/null 2>&1
POLY_DEVCONTAINER="$(cat "${POLY_PROJ}/.devcontainer/devcontainer.json")"
assert_contains "$POLY_DEVCONTAINER" '"INSTALL_GO": "true"' "init-project --go overrides stack default to enable Go"
assert_contains "$POLY_DEVCONTAINER" '"INSTALL_RUST": "true"' "init-project --rust overrides stack default to enable Rust"
assert_contains "$POLY_DEVCONTAINER" '"INSTALL_JAVA": "false"' "init-project --stack node --go --rust keeps Java disabled"

NOGO_PROJ="${TMP7}/canary-nogo"
HOME="$HOME7" "$INIT_SCRIPT" --stack go --no-go "$NOGO_PROJ" >/dev/null 2>&1
assert_contains "$(cat "${NOGO_PROJ}/.devcontainer/devcontainer.json")" '"INSTALL_GO": "false"' "init-project --no-go overrides --stack go to disable Go"

# 8. setup-container.sh: guided container onboarding and pre-flight checks (stubbed agy)
SETUP_CONTAINER_SCRIPT="${ENGINE_ROOT}/bin/setup-container.sh"

if "$SETUP_CONTAINER_SCRIPT" --help >/dev/null 2>&1; then
  pass "setup-container.sh --help exits 0"
else
  fail "setup-container.sh --help failed"
fi

TMP8="$(make_temp_dir)"
STUB8="${TMP8}/agy"
cat <<'EOF' > "$STUB8"
#!/usr/bin/env bash
if [[ "${1:-}" == "models" ]]; then
  cat <<'MODELS'
gemini-4-neon-high            Gemini 4 Neon High
gemini-pro-orchestrator-neon  Gemini Pro Orchestrator
gemini-4-hydrogen-high        Gemini 4 Hydrogen High
claude-sonnet-5-5-medium      Claude Sonnet 5.5 Medium
MODELS
  exit 0
fi
exit 0
EOF
chmod +x "$STUB8"

HOME8_VALID="${TMP8}/home-valid"
mkdir -p "$HOME8_VALID"
cat <<'EOF' > "${HOME8_VALID}/.gitconfig"
[user]
  name = Container Tester
  email = container@local
[commit]
  gpgsign = false
EOF

PROJ8="${TMP8}/proj"
HOME="$HOME8_VALID" "$INIT_SCRIPT" --no-java --no-python "$PROJ8" >/dev/null 2>&1

HOME8_EMPTY="${TMP8}/home-empty"
mkdir -p "$HOME8_EMPTY"

PROJ8_NOID="${TMP8}/proj-noid"
HOME="$HOME8_EMPTY" "$INIT_SCRIPT" --no-java --no-python --no-commit "$PROJ8_NOID" >/dev/null 2>&1
git -C "$PROJ8_NOID" config --local --unset-all user.name 2>/dev/null || true
git -C "$PROJ8_NOID" config --local --unset-all user.email 2>/dev/null || true

if (cd "$PROJ8_NOID" && HOME="$HOME8_EMPTY" FACTORY_ISOLATE_UID=0 AGY_BIN="$STUB8" "$SETUP_CONTAINER_SCRIPT" --check >/dev/null 2>&1); then
  fail "setup-container.sh --check passed when git user.name/user.email unset"
else
  pass "setup-container.sh --check fails when git identity is unset"
fi

if (cd "$PROJ8" && HOME="$HOME8_VALID" FACTORY_ISOLATE_UID=0 AGY_BIN="$STUB8" REVIEW_MODEL="missing-model" "$SETUP_CONTAINER_SCRIPT" --check >/dev/null 2>&1); then
  fail "setup-container.sh --check passed with unknown REVIEW_MODEL"
else
  pass "setup-container.sh --check fails when REVIEW_MODEL is missing from agy models"
fi

if (cd "$PROJ8" && HOME="$HOME8_VALID" FACTORY_ISOLATE_UID=0 AGY_BIN="$STUB8" "$SETUP_CONTAINER_SCRIPT" --check >/dev/null 2>&1); then
  pass "setup-container.sh --check passes on valid project with git identity and stub models"
else
  fail "setup-container.sh --check failed on valid project"
fi

if (cd "$PROJ8_NOID" && printf 'Jane Dev\njane@example.com\n' | HOME="$HOME8_EMPTY" FACTORY_ISOLATE_UID=0 AGY_BIN="$STUB8" "$SETUP_CONTAINER_SCRIPT" >/dev/null 2>&1); then
  pass "setup-container.sh interactive configures git identity"
else
  fail "setup-container.sh interactive failed to configure git identity"
fi
assert_eq "$(HOME="$HOME8_EMPTY" git config --global user.name 2>/dev/null || true)" "Jane Dev" "setup-container.sh saved global git user.name"
assert_eq "$(HOME="$HOME8_EMPTY" git config --global user.email 2>/dev/null || true)" "jane@example.com" "setup-container.sh saved global git user.email"

if (cd "$PROJ8" && printf 'gemini-4-neon-high\ny\n' | HOME="$HOME8_VALID" FACTORY_ISOLATE_UID=0 AGY_BIN="$STUB8" REVIEW_MODEL="missing-model" "$SETUP_CONTAINER_SCRIPT" >/dev/null 2>&1); then
  pass "setup-container.sh interactive resolves missing model override"
else
  fail "setup-container.sh interactive failed on missing model override"
fi
assert_contains "$(cat "${HOME8_VALID}/.bashrc")" 'export REVIEW_MODEL="gemini-4-neon-high"' "setup-container.sh persisted REVIEW_MODEL override to ~/.bashrc"

if (cd "$PROJ8" && HOME="$HOME8_VALID" FACTORY_ISOLATE_UID=0 AGY_BIN="$STUB8" "$SETUP_CONTAINER_SCRIPT" --check --onboard >/dev/null 2>&1); then
  fail "setup-container.sh allowed combining --check and --onboard"
else
  pass "setup-container.sh rejects --check --onboard"
fi

STUB8_ONBOARD="${TMP8}/agy-onboard"
cat <<'EOF' > "$STUB8_ONBOARD"
#!/usr/bin/env bash
if [[ "${1:-}" == "models" ]]; then
  cat <<'MODELS'
gemini-4-neon-high            Gemini 4 Neon High
gemini-pro-orchestrator-neon  Gemini Pro Orchestrator
gemini-4-hydrogen-high        Gemini 4 Hydrogen High
claude-sonnet-5-5-medium      Claude Sonnet 5.5 Medium
MODELS
  exit 0
fi
if [[ "${1:-}" == "--model" ]]; then
  sed 's|# Replace with your single reproducible start/run command.*|node src/index.js|; s|# Replace with your acceptance suite command.*|for t in tests/acceptance/*.sh; do bash "$t"; done|' AGENTS.md > AGENTS.md.tmp
  mv AGENTS.md.tmp AGENTS.md
  exit 0
fi
exit 0
EOF
chmod +x "$STUB8_ONBOARD"

PRE_ONBOARD_SHA="$(git -C "$PROJ8" rev-parse HEAD)"
if (cd "$PROJ8" && printf 'y\n' | HOME="$HOME8_VALID" FACTORY_ISOLATE_UID=0 AGY_BIN="$STUB8_ONBOARD" "$SETUP_CONTAINER_SCRIPT" --onboard >/dev/null 2>&1); then
  pass "setup-container.sh --onboard launches interactive onboarding and commits"
else
  fail "setup-container.sh --onboard failed"
fi
if grep -qF '# Replace with your' "${PROJ8}/AGENTS.md"; then
  fail "setup-container.sh --onboard did not update AGENTS.md"
else
  pass "setup-container.sh --onboard replaced AGENTS.md placeholders"
fi
if [[ "$(git -C "$PROJ8" rev-parse HEAD)" != "$PRE_ONBOARD_SHA" ]]; then
  pass "setup-container.sh --onboard committed onboarding changes"
else
  fail "setup-container.sh --onboard did not create onboarding commit"
fi

# 9. pull-outbox.sh: host bundle puller (stubbed docker CLI)
PULL_OUTBOX_SCRIPT="${ENGINE_ROOT}/bin/pull-outbox.sh"

if "$PULL_OUTBOX_SCRIPT" --help >/dev/null 2>&1; then
  pass "pull-outbox.sh --help exits 0"
else
  fail "pull-outbox.sh --help failed"
fi

if "$PULL_OUTBOX_SCRIPT" ../escape.bundle >/dev/null 2>&1; then
  fail "pull-outbox.sh allowed path-traversal bundle argument"
else
  pass "pull-outbox.sh rejects path-traversal bundle argument"
fi

TMP9="$(make_temp_dir)"
HOST9="${TMP9}/canary-demo"
WS9="${TMP9}/ws"
OUTBOX9="${TMP9}/outbox"
mkdir -p "$OUTBOX9"
make_clean_host_repo "$HOST9"
git clone -q "$HOST9" "$WS9"
git -C "$WS9" config user.name "WS Author"
git -C "$WS9" config user.email "ws@local"
git -C "$WS9" config commit.gpgsign false

printf 'one\n' >> "${WS9}/README.md"
git -C "$WS9" add README.md
git -C "$WS9" commit -q -m "feat: wo-001"
SHA9_1="$(git -C "$WS9" rev-parse HEAD)"
git -C "$WS9" bundle create "${OUTBOX9}/wo-001-demo.bundle" main >/dev/null

printf 'two\n' >> "${WS9}/README.md"
git -C "$WS9" add README.md
git -C "$WS9" commit -q -m "feat: wo-002"
SHA9_2="$(git -C "$WS9" rev-parse HEAD)"
git -C "$WS9" bundle create "${OUTBOX9}/wo-002-latest.bundle" main >/dev/null

touch -t 202601010101 "${OUTBOX9}/wo-001-demo.bundle"
touch -t 202601010102 "${OUTBOX9}/wo-002-latest.bundle"

DOCKER_STUB9="${TMP9}/docker"
cat <<'EOF' > "$DOCKER_STUB9"
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "volume" && "${2:-}" == "inspect" ]]; then
  [[ "${3:-}" == "${STUB_EXPECTED_VOL}" && -d "${STUB_OUTBOX}" ]]
  exit $?
fi
if [[ "${1:-}" == "run" ]]; then
  while [[ $# -gt 0 && "$1" != "sh" ]]; do
    shift
  done
  shift 2 # skip "sh" and "-c"
  cmd="${1//\/outbox/${STUB_OUTBOX}}"
  shift
  if [[ "${1:-}" == "_" ]]; then
    shift
  fi
  exec sh -c "$cmd" _ "$@"
fi
exit 1
EOF
chmod +x "$DOCKER_STUB9"

LIST9="$(cd "$HOST9" && DOCKER_BIN="$DOCKER_STUB9" STUB_OUTBOX="$OUTBOX9" STUB_EXPECTED_VOL="canary-demo-outbox" "$PULL_OUTBOX_SCRIPT" --list)"
assert_contains "$LIST9" "wo-002-latest.bundle" "pull-outbox.sh --list shows newest bundle"
assert_contains "$LIST9" "wo-001-demo.bundle" "pull-outbox.sh --list shows earlier bundle"

if (cd "$HOST9" && DOCKER_BIN="$DOCKER_STUB9" STUB_OUTBOX="$OUTBOX9" STUB_EXPECTED_VOL="canary-demo-outbox" "$PULL_OUTBOX_SCRIPT" wo-001-demo >/dev/null 2>&1); then
  pass "pull-outbox.sh pulls explicit bundle slug"
else
  fail "pull-outbox.sh failed on explicit bundle slug"
fi
assert_eq "$(git -C "$HOST9" rev-parse HEAD)" "$SHA9_1" "explicit slug pull advanced host to wo-001 commit"

if (cd "$HOST9" && DOCKER_BIN="$DOCKER_STUB9" STUB_OUTBOX="$OUTBOX9" STUB_EXPECTED_VOL="canary-demo-outbox" "$PULL_OUTBOX_SCRIPT" >/dev/null 2>&1); then
  pass "pull-outbox.sh zero-arg pulls newest bundle"
else
  fail "pull-outbox.sh zero-arg failed"
fi
assert_eq "$(git -C "$HOST9" rev-parse HEAD)" "$SHA9_2" "zero-arg pull fast-forwarded host to latest wo-002 commit"

printf 'dirty\n' >> "${HOST9}/README.md"
if (cd "$HOST9" && DOCKER_BIN="$DOCKER_STUB9" STUB_OUTBOX="$OUTBOX9" STUB_EXPECTED_VOL="canary-demo-outbox" "$PULL_OUTBOX_SCRIPT" >/dev/null 2>&1); then
  fail "pull-outbox.sh allowed pulling into dirty host tree"
else
  pass "pull-outbox.sh rejects dirty host working tree"
fi

# 9b. Diverging branches: ff-only failure suggests --allow-merge, and --allow-merge succeeds
git -C "$HOST9" checkout -- README.md
printf 'host-only\n' > "${HOST9}/host-diverge.txt"
git -C "$HOST9" add host-diverge.txt
git -C "$HOST9" commit -q -m "chore: host-only commit"
printf 'ws-only\n' > "${WS9}/ws-diverge.txt"
git -C "$WS9" add ws-diverge.txt
git -C "$WS9" commit -q -m "feat: wo-003 diverge"
git -C "$WS9" bundle create "${OUTBOX9}/wo-003-diverge.bundle" main >/dev/null

DIV_RC=0
DIV_OUT="$(cd "$HOST9" && DOCKER_BIN="$DOCKER_STUB9" STUB_OUTBOX="$OUTBOX9" STUB_EXPECTED_VOL="canary-demo-outbox" "$PULL_OUTBOX_SCRIPT" wo-003-diverge 2>&1)" || DIV_RC=$?
if (( DIV_RC != 0 )); then
  pass "pull-outbox.sh fails ff-only pull on diverged branch"
else
  fail "pull-outbox.sh unexpectedly ff-pulled diverged branch"
fi
assert_contains "$DIV_OUT" "--allow-merge wo-003-diverge" "pull-outbox.sh suggests --allow-merge with bundle arg on divergence"
assert_contains "$DIV_OUT" "sync-from-host.sh" "pull-outbox.sh mentions sync-from-host.sh after host merge"

if (cd "$HOST9" && GIT_MERGE_AUTOEDIT=no DOCKER_BIN="$DOCKER_STUB9" STUB_OUTBOX="$OUTBOX9" STUB_EXPECTED_VOL="canary-demo-outbox" "$PULL_OUTBOX_SCRIPT" --allow-merge wo-003-diverge >/dev/null 2>&1); then
  pass "pull-outbox.sh --allow-merge merges diverged bundle into host"
else
  fail "pull-outbox.sh --allow-merge failed on diverged bundle"
fi
assert_file_exists "${HOST9}/ws-diverge.txt" "merged bundle file is present on host"
assert_file_exists "${HOST9}/host-diverge.txt" "host-only file preserved after merge"

# 10. Brownfield onboarding: --devcontainer modes, AGENTS.md checks, --branch pin, export-outbox.sh
EXPORT_OUTBOX_SCRIPT="${ENGINE_ROOT}/bin/export-outbox.sh"

if "$EXPORT_OUTBOX_SCRIPT" --help >/dev/null 2>&1; then
  pass "export-outbox.sh --help exits 0"
else
  fail "export-outbox.sh --help failed"
fi

TMP10="$(make_temp_dir)"
HOME10="${TMP10}/home"
mkdir -p "$HOME10"
cat <<'EOF' > "${HOME10}/.gitconfig"
[user]
  name = Brownfield Tester
  email = brownfield@local
[commit]
  gpgsign = false
EOF

# 10a. Default --devcontainer side-by-side preserves original & creates .devcontainer/factory/devcontainer.json
BF_SBS="${TMP10}/bf-side-by-side"
init_git_repo "$BF_SBS"
mkdir -p "${BF_SBS}/.devcontainer"
printf '{"name": "Existing App Container"}\n' > "${BF_SBS}/.devcontainer/devcontainer.json"
printf '# Existing Team AGENTS Guide\n' > "${BF_SBS}/AGENTS.md"
git -C "$BF_SBS" add -A
git -C "$BF_SBS" commit -q -m "chore: existing repo"
BF_SBS_OUT="$(HOME="$HOME10" "$INIT_SCRIPT" --branch develop "$BF_SBS" 2>&1)"
assert_contains "$(cat "${BF_SBS}/.devcontainer/devcontainer.json")" "Existing App Container" "side-by-side preserves original devcontainer.json"
assert_file_exists "${BF_SBS}/.devcontainer/factory/devcontainer.json" "side-by-side creates .devcontainer/factory/devcontainer.json"
assert_contains "$(cat "${BF_SBS}/.devcontainer/factory/devcontainer.json")" "../../../factory-engine/.devcontainer" "side-by-side adjusts relative Dockerfile/context paths"
assert_contains "$(cat "${BF_SBS}/.devcontainer/factory/devcontainer.json")" '"/opt/factory"' "side-by-side includes /opt/factory mount"
assert_contains "$(cat "${BF_SBS}/.devcontainer/factory/devcontainer.json")" '"DEFAULT_BRANCH": "develop"' "explicit --branch develop pins DEFAULT_BRANCH in containerEnv"
assert_eq "$(cat "${BF_SBS}/AGENTS.md")" "# Existing Team AGENTS Guide" "brownfield init preserves existing AGENTS.md"
assert_contains "$BF_SBS_OUT" "[ACTION NEEDED]" "brownfield init warns on missing AGENTS.md factory contract refs"
assert_contains "$BF_SBS_OUT" "scripts/verify.sh" "brownfield init lists missing scripts/verify.sh in AGENTS.md"

# 10b. --devcontainer replace backs up original and installs factory config in place
BF_REP="${TMP10}/bf-replace"
init_git_repo "$BF_REP"
mkdir -p "${BF_REP}/.devcontainer"
printf '{"name": "Old Container"}\n' > "${BF_REP}/.devcontainer/devcontainer.json"
git -C "$BF_REP" add -A
git -C "$BF_REP" commit -q -m "chore: existing repo"
HOME="$HOME10" "$INIT_SCRIPT" --devcontainer replace "$BF_REP" >/dev/null 2>&1
assert_file_exists "${BF_REP}/.devcontainer/devcontainer.json.pre-factory.bak" "replace backs up original devcontainer.json"
assert_contains "$(cat "${BF_REP}/.devcontainer/devcontainer.json.pre-factory.bak")" "Old Container" "backup preserves original devcontainer.json content"
assert_contains "$(cat "${BF_REP}/.devcontainer/devcontainer.json")" "setup-workspace.sh" "replace installs factory devcontainer.json in place"

# 10c. --devcontainer keep leaves original untouched and warns
BF_KEEP="${TMP10}/bf-keep"
init_git_repo "$BF_KEEP"
mkdir -p "${BF_KEEP}/.devcontainer"
printf '{"name": "Legacy Container"}\n' > "${BF_KEEP}/.devcontainer/devcontainer.json"
git -C "$BF_KEEP" add -A
git -C "$BF_KEEP" commit -q -m "chore: existing repo"
BF_KEEP_OUT="$(HOME="$HOME10" "$INIT_SCRIPT" --devcontainer keep "$BF_KEEP" 2>&1)"
assert_contains "$(cat "${BF_KEEP}/.devcontainer/devcontainer.json")" "Legacy Container" "keep preserves original devcontainer.json"
assert_dir_missing "${BF_KEEP}/.devcontainer/factory" "keep does not create .devcontainer/factory"
assert_contains "$BF_KEEP_OUT" "[WARNING]" "keep prints warning for non-factory devcontainer.json"

# 10d. setup-container.sh detects missing contract sections in brownfield AGENTS.md & exports onboard.bundle
BF_SETUP="${TMP10}/bf-setup"
OUTBOX10="${TMP10}/outbox"
mkdir -p "$OUTBOX10"
init_git_repo "$BF_SETUP"
printf '# Existing Guide (no factory refs)\n' > "${BF_SETUP}/AGENTS.md"
git -C "$BF_SETUP" add AGENTS.md
git -C "$BF_SETUP" commit -q -m "chore: initial brownfield"
HOME="$HOME10" "$INIT_SCRIPT" --no-java --no-python "$BF_SETUP" >/dev/null 2>&1
git -C "$BF_SETUP" add -A
git -C "$BF_SETUP" add --chmod=+x scripts/verify.sh tests/acceptance/smoke.sh
git -C "$BF_SETUP" commit -q -m "chore: stage factory scaffolding"

CHECK10_OUT="$(cd "$BF_SETUP" && HOME="$HOME10" FACTORY_ISOLATE_UID=0 AGY_BIN="$STUB8" "$SETUP_CONTAINER_SCRIPT" --check 2>&1 || true)"
assert_contains "$CHECK10_OUT" "missing factory-engine contract references" "setup-container.sh --check warns on brownfield AGENTS.md missing contract refs"

STUB10_ONBOARD="${TMP10}/agy-onboard"
cat <<'EOF' > "$STUB10_ONBOARD"
#!/usr/bin/env bash
if [[ "${1:-}" == "models" ]]; then
  cat <<'MODELS'
gemini-4-neon-high            Gemini 4 Neon High
gemini-pro-orchestrator-neon  Gemini Pro Orchestrator
gemini-4-hydrogen-high        Gemini 4 Hydrogen High
claude-sonnet-5-5-medium      Claude Sonnet 5.5 Medium
MODELS
  exit 0
fi
if [[ "${1:-}" == "--model" ]]; then
  cat <<'MD' >> AGENTS.md

## Factory Contract
- Run: `node src/index.js`
- Verify: `./scripts/verify.sh`
- Acceptance: `tests/acceptance/`
- Work Orders: `docs/work-orders/`
- Wiki: `docs/wiki/index.md`
MD
  exit 0
fi
exit 0
EOF
chmod +x "$STUB10_ONBOARD"

# Answers: y (launch /factory-onboard), y (commit onboarding), n (skip seed-wiki), y (export onboard.bundle)
if (cd "$BF_SETUP" && printf 'y\ny\nn\ny\n' | HOME="$HOME10" FACTORY_ISOLATE_UID=0 FACTORY_OUTBOX_DIR="$OUTBOX10" AGY_BIN="$STUB10_ONBOARD" "$SETUP_CONTAINER_SCRIPT" >/dev/null 2>&1); then
  pass "setup-container.sh reconciles brownfield AGENTS.md and exports onboard.bundle"
else
  fail "setup-container.sh brownfield onboard + export failed"
fi
assert_file_exists "${OUTBOX10}/onboard.bundle" "setup-container.sh exported onboard.bundle to outbox"

# 10e. export-outbox.sh guards & pull-outbox.sh round-trip on develop branch
HOST10="${TMP10}/brownfield-host"
WS10="${TMP10}/brownfield-ws"
OUTBOX10E="${TMP10}/outbox-e"
mkdir -p "$OUTBOX10E"
init_git_repo "$HOST10"
printf 'init\n' > "${HOST10}/README.md"
git -C "$HOST10" add README.md
git -C "$HOST10" commit -q -m "chore: init"
git -C "$HOST10" checkout -q -b develop
git clone -q --origin host "$HOST10" "$WS10"
git -C "$WS10" checkout -q develop
git -C "$WS10" config user.name "WS Author"
git -C "$WS10" config user.email "ws@local"
git -C "$WS10" config commit.gpgsign false

if (cd "$WS10" && FACTORY_OUTBOX_DIR="$OUTBOX10E" "$EXPORT_OUTBOX_SCRIPT" --name ../escape >/dev/null 2>&1); then
  fail "export-outbox.sh allowed path-traversal --name"
else
  pass "export-outbox.sh rejects path-traversal --name"
fi

printf 'dirty\n' >> "${WS10}/README.md"
if (cd "$WS10" && FACTORY_OUTBOX_DIR="$OUTBOX10E" "$EXPORT_OUTBOX_SCRIPT" --name dirty-case >/dev/null 2>&1); then
  fail "export-outbox.sh allowed exporting dirty working tree"
else
  pass "export-outbox.sh rejects dirty working tree"
fi
git -C "$WS10" checkout -- README.md

git -C "$WS10" checkout -q --detach HEAD
if (cd "$WS10" && FACTORY_OUTBOX_DIR="$OUTBOX10E" "$EXPORT_OUTBOX_SCRIPT" --name detached-case >/dev/null 2>&1); then
  fail "export-outbox.sh allowed exporting detached HEAD"
else
  pass "export-outbox.sh rejects detached HEAD"
fi
git -C "$WS10" checkout -q develop

printf 'onboarded\n' >> "${WS10}/README.md"
git -C "$WS10" add README.md
git -C "$WS10" commit -q -m "chore: onboard develop"
WS10_SHA="$(git -C "$WS10" rev-parse HEAD)"

if (cd "$WS10" && FACTORY_OUTBOX_DIR="$OUTBOX10E" "$EXPORT_OUTBOX_SCRIPT" --name onboard >/dev/null 2>&1); then
  pass "export-outbox.sh exported onboard.bundle on develop"
else
  fail "export-outbox.sh failed on develop"
fi
assert_file_exists "${OUTBOX10E}/onboard.bundle" "export-outbox.sh created onboard.bundle"
assert_contains "$(git bundle list-heads "${OUTBOX10E}/onboard.bundle")" "refs/heads/develop" "exported bundle contains refs/heads/develop"

if (cd "$HOST10" && DOCKER_BIN="$DOCKER_STUB9" STUB_OUTBOX="$OUTBOX10E" STUB_EXPECTED_VOL="brownfield-host-outbox" "$PULL_OUTBOX_SCRIPT" onboard >/dev/null 2>&1); then
  pass "pull-outbox.sh pulled exported onboard.bundle into host develop"
else
  fail "pull-outbox.sh failed to pull onboard.bundle into host develop"
fi
assert_eq "$(git -C "$HOST10" rev-parse HEAD)" "$WS10_SHA" "host develop advanced to exported onboarding commit"

# 11. upgrade-project.sh: safe dry-run audit & customization-preserving --apply
UPGRADE_SCRIPT="${ENGINE_ROOT}/bin/upgrade-project.sh"

if "$UPGRADE_SCRIPT" --help >/dev/null 2>&1; then
  pass "upgrade-project.sh --help exits 0"
else
  fail "upgrade-project.sh --help failed"
fi

if "$UPGRADE_SCRIPT" "$ENGINE_ROOT" >/dev/null 2>&1; then
  fail "upgrade-project.sh allowed targeting factory-engine itself"
else
  pass "upgrade-project.sh rejects target inside factory-engine"
fi

TMP11="$(make_temp_dir)"
HOME11="${TMP11}/home"
mkdir -p "$HOME11"
cat <<'EOF' > "${HOME11}/.gitconfig"
[user]
  name = Upgrade Tester
  email = upgrade@local
[commit]
  gpgsign = false
EOF

# 11a. Fresh init-project.sh repo passes dry-run with exit 0
UPG_FRESH="${TMP11}/fresh-proj"
HOME="$HOME11" "$INIT_SCRIPT" --stack node "$UPG_FRESH" >/dev/null 2>&1
UPG_FRESH_RC=0
"$UPGRADE_SCRIPT" "$UPG_FRESH" >/dev/null 2>&1 || UPG_FRESH_RC=$?
assert_eq "$UPG_FRESH_RC" "0" "upgrade-project.sh dry-run exits 0 on fresh project"

# 11b. Drifted project: dry-run reports issues without mutating, --apply upgrades cleanly, re-run exits 0
UPG_DRIFT="${TMP11}/drifted-proj"
init_git_repo "$UPG_DRIFT"
mkdir -p "${UPG_DRIFT}/.devcontainer" "${UPG_DRIFT}/docs/work-orders" "${UPG_DRIFT}/scripts" "${UPG_DRIFT}/tests/acceptance" "${UPG_DRIFT}/docs/wiki"
cat <<'EOF' > "${UPG_DRIFT}/.devcontainer/devcontainer.json"
{
  "name": "Custom Factory",
  "customizations": {
    "vscode": {
      "extensions": ["esbenp.prettier-vscode"]
    }
  },
  "mounts": [
    "source=${localWorkspaceFolder},target=/repo,type=bind,readonly",
    "source=${localWorkspaceFolder}/../factory-engine,target=/opt/factory,type=bind,readonly",
    "source=${localWorkspaceFolderBasename}-outbox,target=/outbox,type=volume"
  ],
  "runArgs": [
    "--cap-drop=ALL",
    "--cap-add=CHOWN",
    "--cap-add=SETUID",
    "--cap-add=SETGID",
    "--cap-add=AUDIT_WRITE",
    "--pids-limit=512"
  ],
  "postStartCommand": "/opt/factory/bin/setup-workspace.sh /repo /workspace",
  "containerEnv": {
    "FACTORY_HOME": "/opt/factory",
    "FACTORY_OUTBOX_DIR": "/outbox",
    "DEFAULT_BRANCH": "develop"
  }
}
EOF
cat <<'EOF' > "${UPG_DRIFT}/docs/work-orders/TEMPLATE.md"
# WO-000: Old Template

- **Status:** Draft
EOF
printf 'node_modules/\n' > "${UPG_DRIFT}/.gitignore"
cat <<'EOF' > "${UPG_DRIFT}/scripts/verify.sh"
#!/usr/bin/env bash
set -euo pipefail
./gradlew check
EOF
cat <<'EOF' > "${UPG_DRIFT}/AGENTS.md"
# App
Run `./scripts/verify.sh` and `tests/acceptance/`. See `docs/work-orders/` and `docs/wiki/index.md`.
EOF
git -C "$UPG_DRIFT" add -A
git -C "$UPG_DRIFT" commit -q -m "chore: drifted setup"

UPG_DRY_RC=0
UPG_DRY_OUT="$("$UPGRADE_SCRIPT" "$UPG_DRIFT" 2>&1)" || UPG_DRY_RC=$?
assert_eq "$UPG_DRY_RC" "2" "upgrade-project.sh dry-run exits 2 when upgrades are available"
assert_contains "$UPG_DRY_OUT" "--pids-limit=512" "upgrade-project.sh reports outdated --pids-limit"
assert_contains "$UPG_DRY_OUT" "shared agy auth volume" "upgrade-project.sh reports missing auth volumes"
assert_contains "$UPG_DRY_OUT" "per-role toolchain cache volume" "upgrade-project.sh reports missing cache volumes"
assert_contains "$UPG_DRY_OUT" "without --no-daemon" "upgrade-project.sh warns on gradlew without --no-daemon"
assert_contains "$(cat "${UPG_DRIFT}/.devcontainer/devcontainer.json")" '"--pids-limit=512"' "dry-run leaves devcontainer.json unmodified"

UPG_APPLY_RC=0
"$UPGRADE_SCRIPT" --apply --diff "$UPG_DRIFT" >/dev/null 2>&1 || UPG_APPLY_RC=$?
assert_eq "$UPG_APPLY_RC" "0" "upgrade-project.sh --apply exits 0"

DRIFT_DC="$(cat "${UPG_DRIFT}/.devcontainer/devcontainer.json")"
assert_contains "$DRIFT_DC" '"--pids-limit=2048"' "upgrade-project.sh --apply bumps --pids-limit to 2048"
assert_contains "$DRIFT_DC" "factory-agy-cli" "upgrade-project.sh --apply adds factory-agy-cli mount"
assert_contains "$DRIFT_DC" "factory-agy-config" "upgrade-project.sh --apply adds factory-agy-config mount"
assert_contains "$DRIFT_DC" "-cache-build" "upgrade-project.sh --apply adds -cache-build mount"
assert_contains "$DRIFT_DC" "-cache-qa" "upgrade-project.sh --apply adds -cache-qa mount"
assert_contains "$DRIFT_DC" "esbenp.prettier-vscode" "upgrade-project.sh --apply preserves user customizations"
assert_contains "$DRIFT_DC" '"DEFAULT_BRANCH": "develop"' "upgrade-project.sh --apply preserves DEFAULT_BRANCH"
if jq -e . "${UPG_DRIFT}/.devcontainer/devcontainer.json" >/dev/null 2>&1; then
  pass "upgrade-project.sh --apply produced valid JSON"
else
  fail "upgrade-project.sh --apply produced invalid JSON"
fi
assert_contains "$(cat "${UPG_DRIFT}/.gitignore")" ".worktrees/" "upgrade-project.sh --apply appends .worktrees/ to .gitignore"
assert_file_exists "${UPG_DRIFT}/.gitattributes" "upgrade-project.sh --apply creates .gitattributes"
assert_file_exists "${UPG_DRIFT}/docs/work-orders/TEMPLATE.md.pre-upgrade.bak" "upgrade-project.sh --apply backs up outdated TEMPLATE.md"
assert_contains "$(cat "${UPG_DRIFT}/docs/work-orders/TEMPLATE.md")" '/factory-review' "upgrade-project.sh --apply restores required TEMPLATE.md markers"
assert_eq "$(git -C "$UPG_DRIFT" ls-files -s scripts/verify.sh | awk '{print $1}')" "100755" "upgrade-project.sh --apply sets scripts/verify.sh mode to 100755"

UPG_RECHECK_RC=0
"$UPGRADE_SCRIPT" "$UPG_DRIFT" >/dev/null 2>&1 || UPG_RECHECK_RC=$?
assert_eq "$UPG_RECHECK_RC" "0" "upgrade-project.sh is idempotent after --apply (dry-run exits 0)"

# 11c. Side-by-side brownfield layout upgrades .devcontainer/factory/devcontainer.json without touching original
UPG_SBS="${TMP11}/sbs-proj"
init_git_repo "$UPG_SBS"
mkdir -p "${UPG_SBS}/.devcontainer/factory"
printf '{"name": "Original Team Devcontainer"}\n' > "${UPG_SBS}/.devcontainer/devcontainer.json"
cat <<'EOF' > "${UPG_SBS}/.devcontainer/factory/devcontainer.json"
{
  "name": "Side-by-Side Factory",
  "build": {
    "dockerfile": "../../factory-engine/.devcontainer/Dockerfile",
    "context": "../../factory-engine/.devcontainer"
  },
  "mounts": [
    "source=${localWorkspaceFolder},target=/repo,type=bind,readonly",
    "source=${localWorkspaceFolder}/../factory-engine,target=/opt/factory,type=bind,readonly",
    "source=${localWorkspaceFolderBasename}-outbox,target=/outbox,type=volume",
    "source=factory-agy-cli,target=/home/vscode/.gemini/antigravity-cli,type=volume",
    "source=factory-agy-config,target=/home/vscode/.config/antigravity,type=volume"
  ],
  "runArgs": [
    "--cap-drop=ALL",
    "--cap-add=CHOWN",
    "--cap-add=SETUID",
    "--cap-add=SETGID",
    "--cap-add=AUDIT_WRITE",
    "--pids-limit=512"
  ],
  "postStartCommand": "/opt/factory/bin/setup-workspace.sh /repo /workspace",
  "containerEnv": {
    "FACTORY_HOME": "/opt/factory",
    "FACTORY_OUTBOX_DIR": "/outbox"
  }
}
EOF
git -C "$UPG_SBS" add -A
git -C "$UPG_SBS" commit -q -m "chore: side-by-side brownfield"
"$UPGRADE_SCRIPT" --apply "$UPG_SBS" >/dev/null 2>&1
assert_eq "$(cat "${UPG_SBS}/.devcontainer/devcontainer.json")" '{"name": "Original Team Devcontainer"}' "side-by-side upgrade leaves original devcontainer.json untouched"
assert_contains "$(cat "${UPG_SBS}/.devcontainer/factory/devcontainer.json")" "../../../factory-engine/.devcontainer" "side-by-side upgrade fixes relative Dockerfile/context paths"
assert_contains "$(cat "${UPG_SBS}/.devcontainer/factory/devcontainer.json")" '"--pids-limit=2048"' "side-by-side upgrade bumps --pids-limit to 2048"
assert_contains "$(cat "${UPG_SBS}/.devcontainer/factory/devcontainer.json")" "-cache-build" "side-by-side upgrade adds -cache-build mount"
assert_contains "$(cat "${UPG_SBS}/.devcontainer/factory/devcontainer.json")" "-cache-qa" "side-by-side upgrade adds -cache-qa mount"
if jq -e . "${UPG_SBS}/.devcontainer/factory/devcontainer.json" >/dev/null 2>&1; then
  pass "side-by-side upgraded devcontainer.json is valid JSON"
else
  fail "side-by-side upgraded devcontainer.json is invalid JSON"
fi

finish_tests "test-workspace"
