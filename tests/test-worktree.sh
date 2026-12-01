#!/usr/bin/env bash
# Integration tests for bin/setup-worktree.sh.

set -euo pipefail

# shellcheck source=tests/test-helpers.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-helpers.sh"

echo "=== Testing bin/setup-worktree.sh ==="

SETUP_SCRIPT="${ENGINE_ROOT}/bin/setup-worktree.sh"

make_clean_host_repo() {
  local dir="$1"
  init_git_repo "$dir"
  printf 'hello\n' > "${dir}/README.md"
  git -C "$dir" add README.md
  git -C "$dir" commit -q -m "init"
}

# 1. Happy path: branch host repo -> detached host + worktree on main + hooks configured
TMP1="$(make_temp_dir)"
HOST1="${TMP1}/repo"
WT1="${TMP1}/workspace"
mkdir -p "$WT1"
make_clean_host_repo "$HOST1"

if FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST1" "$WT1" >/dev/null 2>&1; then
  pass "setup-worktree succeeds on clean host repo"
else
  fail "setup-worktree failed on clean host repo"
fi

host_sym="$(git -C "$HOST1" symbolic-ref --short HEAD 2>/dev/null || echo "DETACHED")"
wt_sym="$(git -C "$WT1" symbolic-ref --short HEAD 2>/dev/null || echo "DETACHED")"
hooks_path="$(git -C "$WT1" config --get core.hooksPath || true)"

assert_eq "$host_sym" "DETACHED" "host repo HEAD is detached"
assert_eq "$wt_sym" "main" "worktree is checked out on main"
assert_eq "$hooks_path" "${ENGINE_ROOT}/githooks" "worktree core.hooksPath configured"

# 2. Idempotent re-run on existing valid worktree
if FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST1" "$WT1" >/dev/null 2>&1; then
  pass "setup-worktree is idempotent on existing worktree"
else
  fail "setup-worktree failed on idempotent re-run"
fi

# 3. Rejects dirty host repo
TMP2="$(make_temp_dir)"
HOST2="${TMP2}/repo"
WT2="${TMP2}/workspace"
mkdir -p "$WT2"
make_clean_host_repo "$HOST2"
printf 'dirty\n' > "${HOST2}/untracked.txt"

if FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST2" "$WT2" >/dev/null 2>&1; then
  fail "setup-worktree allowed dirty host repo"
else
  pass "setup-worktree rejects dirty host repo"
fi

# 4. Rejects non-empty non-git target directory
TMP3="$(make_temp_dir)"
HOST3="${TMP3}/repo"
WT3="${TMP3}/workspace"
mkdir -p "$WT3"
make_clean_host_repo "$HOST3"
printf 'junk\n' > "${WT3}/stray.txt"

if FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST3" "$WT3" >/dev/null 2>&1; then
  fail "setup-worktree overwrote non-empty workspace"
else
  pass "setup-worktree rejects non-empty non-git workspace"
fi

# 5. Rejects in-progress merge state on host repo
TMP4="$(make_temp_dir)"
HOST4="${TMP4}/repo"
WT4="${TMP4}/workspace"
mkdir -p "$WT4"
make_clean_host_repo "$HOST4"
touch "$(git -C "$HOST4" rev-parse --path-format=absolute --git-path MERGE_HEAD)"

if FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST4" "$WT4" >/dev/null 2>&1; then
  fail "setup-worktree allowed in-progress MERGE_HEAD"
else
  pass "setup-worktree rejects in-progress MERGE_HEAD"
fi

# 6. Rejects mismatched existing worktree (different repo root commit)
TMP5="$(make_temp_dir)"
HOST5A="${TMP5}/repo-a"
HOST5B="${TMP5}/repo-b"
WT5="${TMP5}/workspace"
mkdir -p "$WT5"
make_clean_host_repo "$HOST5A"
init_git_repo "$HOST5B"
printf 'different\n' > "${HOST5B}/other.txt"
git -C "$HOST5B" add other.txt
git -C "$HOST5B" commit -q -m "unrelated root"

FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST5A" "$WT5" >/dev/null 2>&1
if FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks" "$SETUP_SCRIPT" "$HOST5B" "$WT5" >/dev/null 2>&1; then
  fail "setup-worktree allowed volume mismatch"
else
  pass "setup-worktree rejects mismatched repository volume"
fi

finish_tests "test-worktree"
