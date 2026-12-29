#!/usr/bin/env bash
# Zero-token usability tests for factory_resolve_wo, bin/factory, and upgraded
# CLI flags/prompts across plan-wo.sh, run-wo.sh, ship-wo.sh, clean-wo.sh, and lint-wiki.sh.

set -euo pipefail

# shellcheck source=tests/test-helpers.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-helpers.sh"

echo "=== Testing usability features (resolver, factory CLI, workflow polish) ==="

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

# Interactive planner invocation (no -p)
if [[ "${1:-}" == "--model" && $# -eq 2 ]]; then
  wo="$(find docs/work-orders -maxdepth 1 -name 'WO-[0-9][0-9][0-9]-*.md' | sort | tail -n 1)"
  if [[ -n "$wo" ]]; then
    printf '\n## Planned Notes\n- Planned by usability stub\n' >> "$wo"
  fi
  exit 0
fi

ROLE="${FACTORY_ROLE:-}"
case "$ROLE" in
  build)
    mkdir -p src
    printf 'export const ok = true;\n// build %s\n' "$(git rev-list --count HEAD)" >> src/app.js
    git add src/app.js
    git commit -q -m "feat(app): implement feature"
    ;;
  qa)
    mkdir -p tests/acceptance
    printf '#!/usr/bin/env bash\n# qa %s\nexit 0\n' "$(git rev-list --count HEAD)" > tests/acceptance/wo.sh
    chmod +x tests/acceptance/wo.sh
    git add tests/acceptance/wo.sh
    git commit -q -m "test(qa): add acceptance test"
    echo "QA checks passed."
    echo "VERDICT: PASS"
    ;;
  review)
    echo "Review looks clean."
    echo "VERDICT: APPROVE"
    ;;
  wiki)
    printf '\n- Wiki updated by stub\n' >> docs/wiki/index.md
    ;;
  *)
    echo "Unexpected FACTORY_ROLE='${ROLE}'" >&2
    exit 1
    ;;
esac
EOF
chmod 0755 "${STUB_DIR}/agy"

export PATH="${ENGINE_ROOT}/bin:${PATH}"
export AGY_BIN="${STUB_DIR}/agy"
export FACTORY_ISOLATE_UID=0
export FACTORY_HEARTBEAT_INTERVAL=0
export FACTORY_HOME="$ENGINE_ROOT"
export FACTORY_HOOKS_DIR="${ENGINE_ROOT}/githooks"

TMP_ROOT="$(make_temp_dir)"
PROJ="${TMP_ROOT}/proj"
OUTBOX="${TMP_ROOT}/outbox"
mkdir -p "$OUTBOX"
export FACTORY_OUTBOX_DIR="$OUTBOX"

make_sample_project() {
  local dir="$1"
  mkdir -p "$dir"
  cp -R "${ENGINE_ROOT}/tests/fixtures/sample-project/." "$dir/"
  chmod +x "${dir}/scripts/verify.sh" "${dir}/tests/acceptance/smoke.sh"
  init_git_repo "$dir"
  git -C "$dir" add -A
  git -C "$dir" commit -q -m "chore: initial sample project"
}

make_sample_project "$PROJ"

# --- Test 1: Help flags across CLI scripts (including plan-wo.sh & lint-wiki.sh fixes) ---
if (cd "$PROJ" && plan-wo.sh --help >/dev/null 2>&1); then
  pass "plan-wo.sh --help exits 0"
else
  fail "plan-wo.sh --help failed"
fi
WO_COUNT_AFTER_HELP="$(find "${PROJ}/docs/work-orders" -maxdepth 1 -name 'WO-*.md' | wc -l | tr -d ' ')"
assert_eq "$WO_COUNT_AFTER_HELP" "0" "plan-wo.sh --help does not create a Work Order file"

if (cd "$PROJ" && lint-wiki.sh --help >/dev/null 2>&1); then
  pass "lint-wiki.sh --help exits 0"
else
  fail "lint-wiki.sh --help failed"
fi

FACTORY_HELP="$(factory --help)"
assert_contains "$FACTORY_HELP" "status" "factory --help documents status"
assert_contains "$FACTORY_HELP" "next" "factory --help documents next"
assert_contains "$FACTORY_HELP" "logs" "factory --help documents logs"
assert_contains "$FACTORY_HELP" "diff" "factory --help documents diff"

# --- Test 2: plan-wo.sh Draft lifecycle (--resume, --approve, --run) ---
(
  cd "$PROJ"
  printf 'n\n' | plan-wo.sh csv-export >/dev/null
)
WO1="docs/work-orders/WO-001-csv-export.md"
assert_file_exists "${PROJ}/${WO1}" "plan-wo.sh created WO-001-csv-export.md"
assert_contains "$(cat "${PROJ}/${WO1}")" "**Status:** Draft" "declined plan-wo.sh leaves WO-001 as Draft"

# Up-front uncommitted WO rejection in run-wo.sh (before cloning)
(
  cd "$PROJ"
  sed -i -E 's/^(- \*\*Status:\*\*).*/\1 Approved/' "$WO1"
  if run-wo.sh 1 >/dev/null 2>&1; then
    fail "run-wo.sh ran on uncommitted Approved Work Order"
  else
    pass "run-wo.sh rejects uncommitted Approved Work Order up front"
  fi
  assert_dir_missing "${PROJ}/.worktrees/wo-001-csv-export" "run-wo.sh did not create worktree for uncommitted WO"
  sed -i -E 's/^(- \*\*Status:\*\*).*/\1 Draft/' "$WO1"
)

# Resume Draft WO by numeric ID
(
  cd "$PROJ"
  printf 'n\n' | plan-wo.sh --resume 1 >/dev/null
)
assert_contains "$(cat "${PROJ}/${WO1}")" "**Status:** Draft" "plan-wo.sh --resume left Draft when declined"

# Approve Draft WO via factory approve wrapper with -y
(
  cd "$PROJ"
  factory approve -y 1 >/dev/null
)
assert_contains "$(cat "${PROJ}/${WO1}")" "**Status:** Approved" "factory approve -y 1 marked WO-001 Approved"

# Create second Draft WO with shared substring 'export' to test ambiguity handling
(
  cd "$PROJ"
  printf 'n\n' | plan-wo.sh pdf-export >/dev/null
)
WO2="docs/work-orders/WO-002-pdf-export.md"

# --- Test 3: factory_resolve_wo comprehensive resolution checks ---
(
  cd "$PROJ"
  # shellcheck source=lib/common.sh
  source "${ENGINE_ROOT}/lib/common.sh"

  assert_eq "$(factory_resolve_wo "$PROJ" "1" any)" "$WO1" "resolve bare number '1'"
  assert_eq "$(factory_resolve_wo "$PROJ" "001" any)" "$WO1" "resolve padded number '001'"
  assert_eq "$(factory_resolve_wo "$PROJ" "wo-1" any)" "$WO1" "resolve 'wo-1'"
  assert_eq "$(factory_resolve_wo "$PROJ" "WO-001" any)" "$WO1" "resolve 'WO-001'"
  assert_eq "$(factory_resolve_wo "$PROJ" "csv" any)" "$WO1" "resolve unique substring 'csv'"
  assert_eq "$(factory_resolve_wo "$PROJ" "feat/wo-001-csv-export" any)" "$WO1" "resolve branch ref 'feat/wo-001-csv-export'"
  assert_eq "$(factory_resolve_wo "$PROJ" "$WO1" any)" "$WO1" "resolve explicit relative path"
  assert_eq "$(factory_resolve_wo "$PROJ" "@last" any)" "$WO2" "resolve @last points to WO-002"
  assert_eq "$(factory_resolve_wo "$PROJ" "-" any)" "$WO2" "resolve '-' points to WO-002"

  # Ambiguous in 'any' mode, disambiguated by 'run' / 'draft' mode
  if factory_resolve_wo "$PROJ" "export" any >/dev/null 2>&1; then
    fail "ambiguous 'export' unexpectedly resolved in any mode"
  else
    pass "ambiguous 'export' rejected in any mode"
  fi
  assert_eq "$(factory_resolve_wo "$PROJ" "export" run)" "$WO1" "ambiguous 'export' disambiguated by mode=run"
  assert_eq "$(factory_resolve_wo "$PROJ" "export" draft)" "$WO2" "ambiguous 'export' disambiguated by mode=draft"

  # Unknown & path traversal rejected
  if factory_resolve_wo "$PROJ" "nope-xyz" any >/dev/null 2>&1; then
    fail "unknown query unexpectedly resolved"
  else
    pass "unknown query rejected"
  fi
  if factory_resolve_wo "$PROJ" "../outside.md" any >/dev/null 2>&1; then
    fail "path traversal unexpectedly resolved"
  else
    pass "path traversal rejected"
  fi

  # Zero-arg DWIM for run and draft
  assert_eq "$(factory_resolve_wo "$PROJ" "" run 2>/dev/null)" "$WO1" "zero-arg DWIM run picks single Approved WO-001"
  assert_eq "$(factory_resolve_wo "$PROJ" "" draft 2>/dev/null)" "$WO2" "zero-arg DWIM draft picks single Draft WO-002"
)

# --- Test 4: factory status & next --dry-run, zero-arg run-wo.sh & summary output ---
STATUS_OUT="$(cd "$PROJ" && factory status)"
assert_contains "$STATUS_OUT" "WO-001" "factory status lists WO-001"
assert_contains "$STATUS_OUT" "WO-002" "factory status lists WO-002"
assert_contains "$STATUS_OUT" "factory run 1" "factory status suggests factory run 1"

NEXT_DRY="$(cd "$PROJ" && factory next --dry-run)"
assert_contains "$NEXT_DRY" "run-wo.sh docs/work-orders/WO-001-csv-export.md" "factory next --dry-run points to run-wo.sh WO-001"

RUN_OUT="$(cd "$PROJ" && run-wo.sh 2>&1)"
assert_contains "$RUN_OUT" "Commit:" "run-wo.sh prints compact summary commit line"
assert_contains "$RUN_OUT" "Durations:" "run-wo.sh prints compact summary durations line"
assert_contains "$RUN_OUT" "factory ship 001" "run-wo.sh suggests factory ship 001"

# Zero-arg DWIM ship resolver
(
  cd "$PROJ"
  # shellcheck source=lib/common.sh
  source "${ENGINE_ROOT}/lib/common.sh"
  assert_eq "$(factory_resolve_wo "$PROJ" "" ship 2>/dev/null)" "$WO1" "zero-arg DWIM ship picks single verified WO-001"
)

# --- Test 5: factory logs & factory diff ---
LOGS_OUT="$(cd "$PROJ" && factory logs 1)"
assert_contains "$LOGS_OUT" "Review looks clean." "factory logs 1 opens latest/review log"

LOGS_QA="$(cd "$PROJ" && factory logs 1 qa)"
assert_contains "$LOGS_QA" "VERDICT: PASS" "factory logs 1 qa opens qa.log"

mkdir -p "${PROJ}/.worktrees/.logs/wo-001-csv-export"
printf 'previous qa output\n' > "${PROJ}/.worktrees/.logs/wo-001-csv-export/qa.prev.log"
LOGS_PREV="$(cd "$PROJ" && factory logs 1 qa --prev)"
assert_contains "$LOGS_PREV" "previous qa output" "factory logs 1 qa --prev opens qa.prev.log"

DIFF_STAT="$(cd "$PROJ" && factory diff 1 --stat)"
assert_contains "$DIFF_STAT" "src/app.js" "factory diff 1 --stat shows changed file"

DIFF_FULL="$(cd "$PROJ" && factory diff 1)"
assert_contains "$DIFF_FULL" "export const ok = true;" "factory diff 1 shows branch diff"

# --- Test 6: ship-wo.sh single action loop, abort, inspect actions, auto Manual-Edits & outbox hint ---
# Temporarily stash untracked Draft WO-002 so ship-wo.sh sees a clean target branch
git -C "$PROJ" stash push -u -q -m "temp-draft-wo2" -- "$WO2"
NEXT_SHIP_DRY="$(cd "$PROJ" && factory next --dry-run)"
assert_contains "$NEXT_SHIP_DRY" "ship-wo.sh docs/work-orders/WO-001-csv-export.md" "factory next --dry-run advances to ship-wo.sh"

# Inspect actions (d/r/q/v/m) followed by abort (n) leave worktree intact
ABORT_OUT="$(cd "$PROJ" && printf 'd\nr\nq\nv\nm\ny\ny\nn\n' | ship-wo.sh 1)"
assert_contains "$ABORT_OUT" "export const ok = true;" "ship-wo.sh 'd' displays diff"
assert_contains "$ABORT_OUT" "Review looks clean." "ship-wo.sh 'r' displays review log"
assert_contains "$ABORT_OUT" "QA checks passed." "ship-wo.sh 'q' displays qa log"
assert_contains "$ABORT_OUT" "Manual-Edits=yes (user)" "ship-wo.sh 'm' updates metadata"
assert_contains "$ABORT_OUT" "Aborted. Worktree left intact" "ship-wo.sh 'n' aborts cleanly"
if [[ -d "${PROJ}/.worktrees/wo-001-csv-export" ]]; then
  pass "ship-wo.sh abort preserves worktree"
else
  fail "ship-wo.sh abort unexpectedly removed worktree"
fi

# Actual zero-arg ship with auto-inferred Manual-Edits=no and --quota-hit
SHIP_OUT="$(cd "$PROJ" && ship-wo.sh --yes --quota-hit)"
assert_contains "$SHIP_OUT" "Manual-Edits=no (auto)" "ship-wo.sh auto-infers Manual-Edits=no for factory commits"
assert_contains "$SHIP_OUT" "Quota-Hit=yes" "ship-wo.sh respects --quota-hit"
assert_contains "$SHIP_OUT" "../factory-engine/bin/pull-outbox.sh wo-001-csv-export" "ship-wo.sh prints pull-outbox.sh host hint"
assert_contains "$(git -C "$PROJ" log --grep='^feat: merge WO-001' -1 --format=%B)" "Manual-Edits: no" "merge commit records Manual-Edits: no"
assert_contains "$(git -C "$PROJ" log --grep='^feat: merge WO-001' -1 --format=%B)" "Quota-Hit: yes" "merge commit records Quota-Hit: yes"

# factory status collapses Done unless --all is passed
STATUS_DONE="$(cd "$PROJ" && factory status)"
assert_contains "$STATUS_DONE" "1 Done" "factory status collapses Done WOs by default"
STATUS_ALL="$(cd "$PROJ" && factory status --all)"
assert_contains "$STATUS_ALL" "WO-001" "factory status --all includes Done WO-001"

# --- Test 7: ship-wo.sh auto-infers Manual-Edits=yes when non-factory commit exists + plan-wo.sh --run + clean-wo.sh short ID ---
git -C "$PROJ" stash pop -q
(
  cd "$PROJ"
  plan-wo.sh --approve --run -y 2 >/dev/null
)
assert_file_exists "${PROJ}/.worktrees/wo-002-pdf-export/src/app.js" "plan-wo.sh --approve --run chained into run-wo.sh"

# Test clean-wo.sh short ID resolution before finishing
(
  cd "$PROJ"
  clean-wo.sh --yes 2 >/dev/null
)
assert_dir_missing "${PROJ}/.worktrees/wo-002-pdf-export" "clean-wo.sh --yes 2 resolved short ID and cleaned worktree"

# Re-run WO-002, add a human-authored commit in worktree? Wait: modifying branch invalidates Verified-Commit,
# so instead test Manual-Edits=yes by verifying a run with a human commit made BEFORE re-running run-wo.sh.
(
  cd "$PROJ"
  run-wo.sh 2 >/dev/null
  wt="${PROJ}/.worktrees/wo-002-pdf-export"
  printf '\n// human tweak\n' >> "${wt}/src/app.js"
  git -C "$wt" add src/app.js
  git -C "$wt" config user.name "Human Dev"
  git -C "$wt" config user.email "human@example.com"
  git -C "$wt" commit -q -m "fix(app): human tweak"
  run-wo.sh 2 >/dev/null
)
HUMAN_SHIP_OUT="$(cd "$PROJ" && ship-wo.sh --yes 2)"
assert_contains "$HUMAN_SHIP_OUT" "Manual-Edits=yes (auto: non-factory commit detected)" "ship-wo.sh auto-infers Manual-Edits=yes when non-factory commit exists"

# --- Test 8: factory wiki lint subcommand forwarding ---
if (cd "$PROJ" && factory wiki lint >/dev/null 2>&1); then
  pass "factory wiki lint forwards to lint-wiki.sh"
else
  fail "factory wiki lint failed"
fi

# --- Test 9: factory status shows Done summary & caught-up message when all WOs shipped ---
ALL_DONE_STATUS="$(cd "$PROJ" && factory status)"
assert_contains "$ALL_DONE_STATUS" "2 Done" "factory status summarizes 2 Done WOs"
assert_contains "$ALL_DONE_STATUS" "All caught up" "factory status reports caught-up next step"

finish_tests "test-usability"
