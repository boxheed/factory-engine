#!/usr/bin/env bash
# Tests for bin/clean-wo.sh, lib/common.sh worktree cleanup helpers, and run-wo.sh --fresh.

set -euo pipefail

# shellcheck source=tests/test-helpers.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-helpers.sh"

echo "=== Testing clean-wo.sh and run-wo.sh --fresh ==="

STUB_DIR="$(make_temp_dir)"
cat <<'EOF' > "${STUB_DIR}/agy"
#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "models" ]]; then
  cat <<'MODELS'
gemini-4-neon-high            Gemini 4 Neon High
gemini-pro-orchestrator-neon  Gemini Pro Orchestrator
gemini-4-hydrogen-high        Gemini 4 Hydrogen High
claude-sonnet-5-5-medium      Claude Sonnet 5.5 Medium
MODELS
  exit 0
fi

if [[ "${1:-}" == "--model" && ( $# -eq 2 || ( $# -eq 4 && "${3:-}" == "--prompt-interactive" ) ) ]]; then
  wo="$(find docs/work-orders -maxdepth 1 -name 'WO-[0-9][0-9][0-9]-*.md' | sort | tail -n 1)"
  if [[ -n "$wo" ]]; then
    printf '\n## Planned Notes\n- Added by stub planner\n' >> "$wo"
  fi
  exit 0
fi

case "${FACTORY_ROLE:-}" in
  build)
    mkdir -p src
    printf 'export const cleanTest = true;\n' > src/feature.js
    git add src/feature.js
    git commit -q -m "feat(feature): implement work order"
    ;;
  qa)
    mkdir -p tests/acceptance
    printf '#!/usr/bin/env bash\nexit 0\n' > tests/acceptance/wo001.sh
    git add tests/acceptance/wo001.sh
    git commit -q -m "test(qa): add acceptance test"
    echo "VERDICT: PASS"
    ;;
  review)
    echo "VERDICT: APPROVE"
    ;;
  *)
    echo "Stub agy: unexpected FACTORY_ROLE='${FACTORY_ROLE:-}'" >&2
    exit 1
    ;;
esac
EOF
chmod +x "${STUB_DIR}/agy"

export PATH="${ENGINE_ROOT}/bin:${STUB_DIR}:${PATH}"
export FACTORY_HOME="${ENGINE_ROOT}"
export FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks"
export FACTORY_ISOLATE_UID="0"
FACTORY_HMAC_KEY_FILE="$(make_temp_dir)/hmac.key"
export FACTORY_HMAC_KEY_FILE

make_clean_project() {
  local dir="$1"
  init_git_repo "$dir"
  mkdir -p "${dir}/docs/work-orders" "${dir}/scripts" "${dir}/tests/acceptance" "${dir}/docs/wiki" "${dir}/src"

  cat <<'EOF' > "${dir}/.gitignore"
.worktrees/
EOF

  cat <<'EOF' > "${dir}/AGENTS.md"
# Sample Project Rules
Run `./scripts/verify.sh` to verify changes.
EOF

  cat <<'EOF' > "${dir}/docs/work-orders/TEMPLATE.md"
# WO-000: Title

- **Status:** Draft
- **Branch:** `feat/wo-000-short-name`

## Verification
- **`./scripts/verify.sh`:** Pending
- **`/factory-qa` Verdict:** Pending
- **`/factory-review` Verdict:** Pending

## Acceptance Criteria
- [ ] Feature works
EOF

  cat <<'EOF' > "${dir}/scripts/verify.sh"
#!/usr/bin/env bash
set -euo pipefail
echo "verify passed"
EOF
  chmod +x "${dir}/scripts/verify.sh"

  cat <<'EOF' > "${dir}/docs/wiki/index.md"
# Wiki Index
EOF
  cat <<'EOF' > "${dir}/docs/wiki/log.md"
## Log
EOF

  git -C "$dir" add -A
  git -C "$dir" commit -q -m "chore: bootstrap clean test project"
}

seed_worktree_with_locked_perms() {
  local repo="$1"
  local slug="$2"
  local wt="${repo}/.worktrees/${slug}"
  local log_dir="${repo}/.worktrees/.logs/${slug}"

  git -C "$repo" clone --quiet --local --no-hardlinks "$repo" "$wt"
  git -C "$wt" config user.name "Test User"
  git -C "$wt" config user.email "test@local"
  git -C "$wt" config commit.gpgsign false
  git -C "$wt" checkout --quiet -b "feat/${slug}"
  printf 'wip\n' > "${wt}/wip.txt"
  git -C "$wt" add wip.txt
  git -C "$wt" commit -q -m "feat(wip): unmerged work"
  git -C "$repo" fetch --quiet --force "$wt" "refs/heads/feat/${slug}:refs/heads/feat/${slug}"

  mkdir -p "${wt}/sticky-dir" "${wt}/ro-dir/nested"
  printf 'stale untracked\n' > "${wt}/stale-untracked.txt"
  printf 'locked\n' > "${wt}/ro-dir/nested/file.txt"
  chmod 0444 "${wt}/ro-dir/nested/file.txt"
  chmod 0555 "${wt}/ro-dir/nested" "${wt}/ro-dir"
  chmod 1775 "${wt}/sticky-dir"

  mkdir -p "$log_dir"
  printf 'build output\n' > "${log_dir}/build.log"
  printf '2\n' > "${log_dir}/attempts"
}

# --- Test 1: --help flags ---
if clean-wo.sh --help >/dev/null 2>&1; then
  pass "clean-wo.sh --help exits 0"
else
  fail "clean-wo.sh --help exited non-zero"
fi

RUN_HELP_OUT="$(run-wo.sh --help)"
assert_contains "$RUN_HELP_OUT" "--fresh" "run-wo.sh --help documents --fresh"

# --- Test 2: --list on empty repo and populated repo (ignores .logs) ---
TMP_LIST="$(make_temp_dir)"
PROJ_LIST="${TMP_LIST}/proj"
make_clean_project "$PROJ_LIST"

LIST_EMPTY_OUT="$(cd "$PROJ_LIST" && clean-wo.sh --list)"
assert_contains "$LIST_EMPTY_OUT" "No Work Order worktrees found" "clean-wo.sh --list reports empty state"

seed_worktree_with_locked_perms "$PROJ_LIST" "wo-001-alpha"
mkdir -p "${PROJ_LIST}/.worktrees/wo-002-beta"
mkdir -p "${PROJ_LIST}/.worktrees/.logs/wo-003-orphan-log"

LIST_OUT="$(cd "$PROJ_LIST" && clean-wo.sh --list)"
assert_contains "$LIST_OUT" "wo-001-alpha" "clean-wo.sh --list includes wo-001-alpha"
assert_contains "$LIST_OUT" "feat/wo-001-alpha" "clean-wo.sh --list notes feat/wo-001-alpha branch"
assert_contains "$LIST_OUT" "wo-002-beta" "clean-wo.sh --list includes wo-002-beta"
assert_contains "$LIST_OUT" "wo-003-orphan-log" "clean-wo.sh --list includes log-only slug"
if grep -qE '(^|[[:space:]])\.logs([[:space:]]|$)' <<< "$LIST_OUT"; then
  fail "clean-wo.sh --list exposed .logs as a worktree entry"
else
  pass "clean-wo.sh --list excludes .logs"
fi

# --- Test 3: clean-wo.sh --yes <wo-file> and <slug> preserve main, WO file, and feat/<slug> ---
TMP_CLEAN="$(make_temp_dir)"
PROJ_CLEAN="${TMP_CLEAN}/proj"
make_clean_project "$PROJ_CLEAN"
(
  cd "$PROJ_CLEAN"
  printf 'y\n' | plan-wo.sh alpha-case >/dev/null
  printf 'y\n' | plan-wo.sh beta-case >/dev/null
)
MAIN_SHA_BEFORE="$(git -C "$PROJ_CLEAN" rev-parse HEAD)"

seed_worktree_with_locked_perms "$PROJ_CLEAN" "wo-001-alpha-case"
seed_worktree_with_locked_perms "$PROJ_CLEAN" "wo-002-beta-case"

(
  cd "$PROJ_CLEAN"
  clean-wo.sh --yes docs/work-orders/WO-001-alpha-case.md >/dev/null
)
assert_dir_missing "${PROJ_CLEAN}/.worktrees/wo-001-alpha-case" "clean-wo.sh --yes <wo-file> removed worktree with sticky/ro subdirs"
assert_dir_missing "${PROJ_CLEAN}/.worktrees/.logs/wo-001-alpha-case" "clean-wo.sh --yes <wo-file> removed logs"
assert_file_exists "${PROJ_CLEAN}/docs/work-orders/WO-001-alpha-case.md" "clean-wo.sh --yes <wo-file> preserved WO file"
assert_eq "$(git -C "$PROJ_CLEAN" rev-parse HEAD)" "$MAIN_SHA_BEFORE" "clean-wo.sh --yes <wo-file> kept main HEAD intact"
if git -C "$PROJ_CLEAN" show-ref --verify --quiet refs/heads/feat/wo-001-alpha-case; then
  pass "clean-wo.sh --yes <wo-file> preserved feat/wo-001-alpha-case without --delete-branch"
else
  fail "clean-wo.sh --yes <wo-file> deleted feat/wo-001-alpha-case unexpectedly"
fi

(
  cd "$PROJ_CLEAN"
  clean-wo.sh --yes wo-002-beta-case >/dev/null
)
assert_dir_missing "${PROJ_CLEAN}/.worktrees/wo-002-beta-case" "clean-wo.sh --yes <slug> removed worktree with sticky/ro subdirs"
assert_dir_missing "${PROJ_CLEAN}/.worktrees/.logs/wo-002-beta-case" "clean-wo.sh --yes <slug> removed logs"
assert_file_exists "${PROJ_CLEAN}/docs/work-orders/WO-002-beta-case.md" "clean-wo.sh --yes <slug> preserved WO file"
assert_eq "$(git -C "$PROJ_CLEAN" rev-parse HEAD)" "$MAIN_SHA_BEFORE" "clean-wo.sh --yes <slug> kept main HEAD intact"
if git -C "$PROJ_CLEAN" show-ref --verify --quiet refs/heads/feat/wo-002-beta-case; then
  pass "clean-wo.sh --yes <slug> preserved feat/wo-002-beta-case without --delete-branch"
else
  fail "clean-wo.sh --yes <slug> deleted feat/wo-002-beta-case unexpectedly"
fi

# --- Test 4: Interactive confirmation & nothing-exists behavior ---
seed_worktree_with_locked_perms "$PROJ_CLEAN" "wo-003-prompt-case"
(
  cd "$PROJ_CLEAN"
  printf 'n\n' | clean-wo.sh wo-003-prompt-case >/dev/null
)
if [[ -d "${PROJ_CLEAN}/.worktrees/wo-003-prompt-case" && -d "${PROJ_CLEAN}/.worktrees/.logs/wo-003-prompt-case" ]]; then
  pass "clean-wo.sh interactive 'n' aborts without removing worktree or logs"
else
  fail "clean-wo.sh interactive 'n' removed files despite abort"
fi

(
  cd "$PROJ_CLEAN"
  printf 'y\n' | clean-wo.sh wo-003-prompt-case >/dev/null
)
assert_dir_missing "${PROJ_CLEAN}/.worktrees/wo-003-prompt-case" "clean-wo.sh interactive 'y' removed worktree"
assert_dir_missing "${PROJ_CLEAN}/.worktrees/.logs/wo-003-prompt-case" "clean-wo.sh interactive 'y' removed logs"

MISSING_OUT="$(cd "$PROJ_CLEAN" && clean-wo.sh --yes wo-999-missing)"
assert_contains "$MISSING_OUT" "Nothing to clean" "clean-wo.sh exits 0 cleanly when target has nothing to clean"

# --- Test 5: --delete-branch removes unmerged feat/<slug> and refuses checked-out branch ---
seed_worktree_with_locked_perms "$PROJ_CLEAN" "wo-004-branch-case"
(
  cd "$PROJ_CLEAN"
  clean-wo.sh --yes --delete-branch wo-004-branch-case >/dev/null
)
assert_dir_missing "${PROJ_CLEAN}/.worktrees/wo-004-branch-case" "--delete-branch removed worktree"
assert_dir_missing "${PROJ_CLEAN}/.worktrees/.logs/wo-004-branch-case" "--delete-branch removed logs"
if git -C "$PROJ_CLEAN" show-ref --verify --quiet refs/heads/feat/wo-004-branch-case; then
  fail "clean-wo.sh --yes --delete-branch left feat/wo-004-branch-case behind"
else
  pass "clean-wo.sh --yes --delete-branch deleted unmerged feat/wo-004-branch-case"
fi

seed_worktree_with_locked_perms "$PROJ_CLEAN" "wo-005-checkedout"
git -C "$PROJ_CLEAN" checkout -q feat/wo-005-checkedout
if (cd "$PROJ_CLEAN" && clean-wo.sh --yes --delete-branch wo-005-checkedout >/dev/null 2>&1); then
  fail "clean-wo.sh deleted currently checked-out branch"
else
  pass "clean-wo.sh refuses to delete checked-out feat/wo-005-checkedout"
fi
if git -C "$PROJ_CLEAN" show-ref --verify --quiet refs/heads/feat/wo-005-checkedout && [[ -d "${PROJ_CLEAN}/.worktrees/wo-005-checkedout" ]]; then
  pass "checked-out branch refusal left branch and worktree intact"
else
  fail "checked-out branch refusal unexpectedly altered branch or worktree"
fi
git -C "$PROJ_CLEAN" checkout -q main

# --- Test 6: Active lock refusal for clean-wo.sh and run-wo.sh --fresh ---
TMP_LOCK="$(make_temp_dir)"
PROJ_LOCK="${TMP_LOCK}/proj"
make_clean_project "$PROJ_LOCK"
(
  cd "$PROJ_LOCK"
  printf 'y\n' | plan-wo.sh lock-case >/dev/null
)
seed_worktree_with_locked_perms "$PROJ_LOCK" "wo-001-lock-case"

READY_FIFO="${TMP_LOCK}/ready.fifo"
RELEASE_FIFO="${TMP_LOCK}/release.fifo"
mkfifo "$READY_FIFO" "$RELEASE_FIFO"
(
  exec 9>"${PROJ_LOCK}/.worktrees/.logs/wo-001-lock-case/.lock"
  flock 9
  printf 'locked\n' > "$READY_FIFO"
  read -r _ < "$RELEASE_FIFO" || true
) &
LOCK_PID=$!
read -r _ < "$READY_FIFO"

if (cd "$PROJ_LOCK" && clean-wo.sh --yes wo-001-lock-case >/dev/null 2>&1); then
  fail "clean-wo.sh cleaned worktree while lock was held"
else
  pass "clean-wo.sh refuses to clean while lock is held"
fi
if (cd "$PROJ_LOCK" && run-wo.sh --fresh docs/work-orders/WO-001-lock-case.md >/dev/null 2>&1); then
  fail "run-wo.sh --fresh proceeded while lock was held"
else
  pass "run-wo.sh --fresh refuses while lock is held"
fi
if [[ -d "${PROJ_LOCK}/.worktrees/wo-001-lock-case" && -d "${PROJ_LOCK}/.worktrees/.logs/wo-001-lock-case" ]]; then
  pass "lock refusal preserved worktree and logs"
else
  fail "lock refusal modified worktree or logs"
fi

printf 'release\n' > "$RELEASE_FIFO"
wait "$LOCK_PID" || true

(
  cd "$PROJ_LOCK"
  clean-wo.sh --yes wo-001-lock-case >/dev/null
)
assert_dir_missing "${PROJ_LOCK}/.worktrees/wo-001-lock-case" "clean-wo.sh succeeds once lock is released"

# --- Test 7: Path-traversal and invalid slug rejection ---
mkdir -p "${PROJ_CLEAN}/.worktrees/.logs"
for bad_target in "../foo" "../../etc" "foo/bar" ".logs" ".." "." "docs/work-orders/WO-999-nope.md"; do
  if (cd "$PROJ_CLEAN" && clean-wo.sh --yes "$bad_target" >/dev/null 2>&1); then
    fail "clean-wo.sh accepted invalid target '${bad_target}'"
  else
    pass "clean-wo.sh rejected invalid target '${bad_target}'"
  fi
done
if [[ -d "${PROJ_CLEAN}/.worktrees/.logs" ]]; then
  pass "invalid slug rejection left .worktrees/.logs intact"
else
  fail "invalid slug rejection removed .worktrees/.logs"
fi

# --- Test 8: run-wo.sh --fresh clears stale state and starts cleanly from Attempt 1 ---
TMP_FRESH="$(make_temp_dir)"
PROJ_FRESH="${TMP_FRESH}/proj"
make_clean_project "$PROJ_FRESH"
(
  cd "$PROJ_FRESH"
  printf 'y\n' | plan-wo.sh fresh-case >/dev/null
)
seed_worktree_with_locked_perms "$PROJ_FRESH" "wo-001-fresh-case"
printf 'stale qa output\n' > "${PROJ_FRESH}/.worktrees/.logs/wo-001-fresh-case/qa.log"

(
  cd "$PROJ_FRESH"
  run-wo.sh --fresh --max-attempts 2 docs/work-orders/WO-001-fresh-case.md >/dev/null
)

FRESH_WT="${PROJ_FRESH}/.worktrees/wo-001-fresh-case"
FRESH_LOG="${PROJ_FRESH}/.worktrees/.logs/wo-001-fresh-case"
assert_file_exists "${FRESH_LOG}/trailers.txt" "run-wo.sh --fresh produced trailers.txt"
assert_contains "$(cat "${FRESH_LOG}/trailers.txt")" "Factory-Attempts: 1" "run-wo.sh --fresh reset attempt count to 1"
if [[ ! -e "${FRESH_WT}/stale-untracked.txt" && ! -d "${FRESH_WT}/sticky-dir" && ! -d "${FRESH_WT}/ro-dir" ]]; then
  pass "run-wo.sh --fresh wiped stale untracked files and sticky/read-only dirs"
else
  fail "run-wo.sh --fresh left stale worktree contents behind"
fi
if [[ ! -e "${FRESH_LOG}/build.prev.log" && ! -e "${FRESH_LOG}/qa.prev.log" ]]; then
  pass "run-wo.sh --fresh cleared prior logs without rotating *.prev.log"
else
  fail "run-wo.sh --fresh unexpectedly retained rotated *.prev.log"
fi

# --- Test 9: factory_sync_clone_index recovers valid stage index and rejects symlinks ---
TMP_SYNC="$(make_temp_dir)"
PROJ_SYNC="${TMP_SYNC}/proj"
OUTSIDE_INDEX="${TMP_SYNC}/outside.index"
make_clean_project "$PROJ_SYNC"
printf 'not-a-real-index\n' > "$OUTSIDE_INDEX"

# Case A: regular stage-index/index with a staged file is synced back atomically
mkdir -p "${PROJ_SYNC}/.git/stage-index"
cp -f "${PROJ_SYNC}/.git/index" "${PROJ_SYNC}/.git/stage-index/index"
printf 'staged content\n' > "${PROJ_SYNC}/staged.txt"
GIT_INDEX_FILE="${PROJ_SYNC}/.git/stage-index/index" git -C "$PROJ_SYNC" add staged.txt
printf 'commit msg\n' > "${PROJ_SYNC}/.git/COMMIT_EDITMSG"

(
  # shellcheck source=lib/common.sh
  source "${ENGINE_ROOT}/lib/common.sh"
  factory_sync_clone_index "$PROJ_SYNC"
)

if [[ ! -e "${PROJ_SYNC}/.git/stage-index" && ! -e "${PROJ_SYNC}/.git/COMMIT_EDITMSG" ]]; then
  pass "factory_sync_clone_index removed stage-index and COMMIT_EDITMSG"
else
  fail "factory_sync_clone_index left stage-index or COMMIT_EDITMSG behind"
fi
SYNC_STATUS="$(git -C "$PROJ_SYNC" status --porcelain)"
assert_contains "$SYNC_STATUS" "A  staged.txt" "factory_sync_clone_index synced staged file into .git/index"

# Case B: symlink at stage-index/index pointing outside the clone is NOT copied
ORIG_INDEX_SUM="$(cksum < "${PROJ_SYNC}/.git/index")"
mkdir -p "${PROJ_SYNC}/.git/stage-index"
ln -s "$OUTSIDE_INDEX" "${PROJ_SYNC}/.git/stage-index/index"
(
  # shellcheck source=lib/common.sh
  source "${ENGINE_ROOT}/lib/common.sh"
  factory_sync_clone_index "$PROJ_SYNC"
)
NEW_INDEX_SUM="$(cksum < "${PROJ_SYNC}/.git/index")"
if [[ ! -e "${PROJ_SYNC}/.git/stage-index" && "$ORIG_INDEX_SUM" == "$NEW_INDEX_SUM" ]]; then
  pass "factory_sync_clone_index rejected symlinked stage-index/index and cleaned it up"
else
  fail "factory_sync_clone_index mishandled symlinked stage-index/index"
fi

# Case C: symlinked stage-index directory is NOT traversed or copied
ln -s "${TMP_SYNC}" "${PROJ_SYNC}/.git/stage-index"
(
  # shellcheck source=lib/common.sh
  source "${ENGINE_ROOT}/lib/common.sh"
  factory_sync_clone_index "$PROJ_SYNC"
)
SYM_DIR_INDEX_SUM="$(cksum < "${PROJ_SYNC}/.git/index")"
if [[ ! -L "${PROJ_SYNC}/.git/stage-index" && -f "$OUTSIDE_INDEX" && "$ORIG_INDEX_SUM" == "$SYM_DIR_INDEX_SUM" ]]; then
  pass "factory_sync_clone_index rejected symlinked stage-index dir without affecting target"
else
  fail "factory_sync_clone_index mishandled symlinked stage-index dir"
fi

# --- Test 11: --clear-caches flags, validation, and non-isolated fallback ---
assert_contains "$(clean-wo.sh --help)" "--clear-caches" "clean-wo.sh --help documents --clear-caches"
if clean-wo.sh --clear-caches --list >/dev/null 2>&1; then
  fail "clean-wo.sh allowed combining --clear-caches and --list"
else
  pass "clean-wo.sh rejects --clear-caches --list"
fi
if clean-wo.sh --clear-caches wo-001-alpha >/dev/null 2>&1; then
  fail "clean-wo.sh allowed combining --clear-caches with target slug"
else
  pass "clean-wo.sh rejects --clear-caches with target slug"
fi
CACHE_CLR_OUT="$(FACTORY_ISOLATE_UID=0 clean-wo.sh --yes --clear-caches)"
assert_contains "$CACHE_CLR_OUT" "Cleared per-role toolchain caches" "clean-wo.sh --yes --clear-caches exits 0 cleanly in non-isolated mode"

finish_tests "test-clean"
