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
mkdir -p "$WS1"
make_clean_host_repo "$HOST1"
git -C "$HOST1" remote add origin "https://example.invalid/org/demo.git"
chmod -R a-w "$HOST1"

if FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST1" "$WS1" >/dev/null 2>&1; then
  pass "setup-workspace succeeds against strictly read-only host repo"
else
  fail "setup-workspace failed against read-only host repo"
fi

assert_eq "$(git -C "$WS1" symbolic-ref --short HEAD)" "main" "workspace cloned on main branch"
assert_eq "$(git -C "$WS1" remote get-url host)" "$HOST1" "workspace 'host' remote points to /repo"
assert_eq "$(git -C "$WS1" remote get-url origin)" "https://example.invalid/org/demo.git" "workspace preserves upstream origin URL"
assert_eq "$(git -C "$WS1" config --get core.hooksPath)" "${ENGINE_ROOT}/githooks" "workspace core.hooksPath configured"
assert_eq "$(git -C "$HOST1" symbolic-ref --short HEAD)" "main" "host repo HEAD remains attached and untouched"

# 2. Idempotent re-run fetches new host commits read-only
chmod -R u+w "$HOST1"
printf 'second commit\n' >> "${HOST1}/README.md"
git -C "$HOST1" add README.md
git -C "$HOST1" commit -q -m "host update"
HOST1_NEW_SHA="$(git -C "$HOST1" rev-parse HEAD)"
chmod -R a-w "$HOST1"

if FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST1" "$WS1" >/dev/null 2>&1; then
  pass "setup-workspace idempotent re-run succeeds on existing workspace"
else
  fail "setup-workspace idempotent re-run failed"
fi

assert_eq "$(git -C "$WS1" rev-parse host/main)" "$HOST1_NEW_SHA" "idempotent re-run fetches new commits from host remote"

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

finish_tests "test-workspace"
