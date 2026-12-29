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

# Interactive planner invocation (no -p; accepts optional --prompt-interactive)
if [[ "${1:-}" == "--model" && ( $# -eq 2 || ( $# -eq 4 && "${3:-}" == "--prompt-interactive" ) ) ]]; then
  if [[ -n "${STUB_INTERACTIVE_LOG:-}" ]]; then
    if [[ $# -eq 4 ]]; then
      printf 'PROMPT:%s\n' "$4" > "$STUB_INTERACTIVE_LOG"
    else
      printf 'NO_PROMPT\n' > "$STUB_INTERACTIVE_LOG"
    fi
  fi
  wo="$(find docs/work-orders -maxdepth 1 -name 'WO-[0-9][0-9][0-9]-*.md' | sort | tail -n 1)"
  if [[ -n "$wo" ]]; then
    printf '\n## Planned Notes\n- Planned by usability stub\n' >> "$wo"
  fi
  exit 0
fi

ROLE="${FACTORY_ROLE:-}"
case "$ROLE" in
  build)
    echo "VERBOSE_BUILD_MARKER_12345"
    mkdir -p src
    printf 'export const ok = true;\n// build %s\n' "$(git rev-list --count HEAD)" >> src/app.js
    git add src/app.js
    git commit -q -m "feat(app): implement feature"
    ;;
  qa)
    if [[ "${STUB_USABILITY_QA_FAIL:-0}" == "1" ]]; then
      echo "QA_COMPACT_TAIL_DEFECT_98765"
      echo "VERDICT: FAIL"
      exit 0
    fi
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

# --- Test 10: Batch 2A — plan-wo.sh --prompt-interactive, inline goal, and --no-auto-prompt ---
INT_LOG="${TMP_ROOT}/interactive.log"
PLAN_GOAL_OUT="$(cd "$PROJ" && STUB_INTERACTIVE_LOG="$INT_LOG" bash -c "printf 'y\n' | plan-wo.sh goal-demo 'Add JSON output'")"
assert_contains "$(cat "$INT_LOG")" "PROMPT:/factory-plan docs/work-orders/WO-003-goal-demo.md" "plan-wo.sh passed /factory-plan via --prompt-interactive"
assert_contains "$(cat "$INT_LOG")" "Goal: Add JSON output" "plan-wo.sh appended inline goal to --prompt-interactive"
assert_contains "$PLAN_GOAL_OUT" "with initial prompt:" "plan-wo.sh printed initial prompt notice"

PLAN_NOAUTO_OUT="$(cd "$PROJ" && STUB_INTERACTIVE_LOG="$INT_LOG" bash -c "printf 'n\n' | plan-wo.sh --no-auto-prompt noauto-demo")"
assert_eq "$(cat "$INT_LOG")" "NO_PROMPT" "plan-wo.sh --no-auto-prompt omits --prompt-interactive"
assert_contains "$PLAN_NOAUTO_OUT" "/factory-plan docs/work-orders/WO-004-noauto-demo.md" "plan-wo.sh --no-auto-prompt prints manual command"
# Commit Draft WO-004 so main stays clean for Test 13 (run-wo.sh --ship) and Test 15 (completion)
git -C "$PROJ" add docs/work-orders/WO-004-noauto-demo.md
git -C "$PROJ" commit -q -m "docs(wo): add draft WO-004"

# --- Test 11: Batch 2A — run-wo.sh --dry-run (no side effects & checkpoint detection) ---
DRY_OUT="$(cd "$PROJ" && run-wo.sh --dry-run 3)"
assert_contains "$DRY_OUT" "Dry Run: WO-003" "run-wo.sh --dry-run prints header"
assert_contains "$DRY_OUT" "[1/4] BUILD" "run-wo.sh --dry-run reports initial BUILD stage"
assert_dir_missing "${PROJ}/.worktrees/wo-003-goal-demo" "run-wo.sh --dry-run does not create worktree"

# Simulate a valid QA checkpoint and verify --dry-run detects it read-only
mkdir -p "${PROJ}/.worktrees/wo-003-goal-demo" "${PROJ}/.worktrees/.logs/wo-003-goal-demo"
git clone --quiet --local --no-hardlinks "$PROJ" "${PROJ}/.worktrees/wo-003-goal-demo"
CP_SHA="$(git -C "${PROJ}/.worktrees/wo-003-goal-demo" rev-parse HEAD)"
printf 'ok\n' > "${PROJ}/.worktrees/.logs/wo-003-goal-demo/verify.log"
cat <<EOF > "${PROJ}/.worktrees/.logs/wo-003-goal-demo/stage.state"
STATE_VERSION=1
BUILD_SHA=${CP_SHA}
VERIFY_PASSED_SHA=${CP_SHA}
RESUME_STAGE=qa
RESUME_REASON=qa_interrupted
EOF
DRY_RESUME_OUT="$(cd "$PROJ" && run-wo.sh --dry-run 3)"
assert_contains "$DRY_RESUME_OUT" "[3/4] QA (resumed from checkpoint)" "run-wo.sh --dry-run detects resumable QA checkpoint"
rm -rf "${PROJ}/.worktrees/wo-003-goal-demo" "${PROJ}/.worktrees/.logs/wo-003-goal-demo"

# --- Test 12: Batch 2A — run-wo.sh --compact (pass summary & failure tail) ---
COMPACT_OUT="$(cd "$PROJ" && run-wo.sh --compact 3)"
if [[ "$COMPACT_OUT" == *"VERBOSE_BUILD_MARKER_12345"* ]]; then
  fail "run-wo.sh --compact leaked verbose build output to stdout"
else
  pass "run-wo.sh --compact suppressed verbose build output from stdout"
fi
assert_contains "$(cat "${PROJ}/.worktrees/.logs/wo-003-goal-demo/build.log")" "VERBOSE_BUILD_MARKER_12345" "run-wo.sh --compact still wrote full output to build.log"
assert_contains "$COMPACT_OUT" "-> Build committed" "run-wo.sh --compact prints build pass summary"
assert_contains "$COMPACT_OUT" "-> Sensor PASS" "run-wo.sh --compact prints sensor pass summary"
assert_contains "$COMPACT_OUT" "-> QA VERDICT: PASS" "run-wo.sh --compact prints QA pass summary"
assert_contains "$COMPACT_OUT" "-> Review VERDICT: APPROVE" "run-wo.sh --compact prints review pass summary"

COMPACT_FAIL_ERR="${TMP_ROOT}/compact-fail.err"
if (cd "$PROJ" && STUB_USABILITY_QA_FAIL=1 run-wo.sh --compact --fresh --max-attempts 1 3 >/dev/null 2>"$COMPACT_FAIL_ERR"); then
  fail "run-wo.sh --compact unexpectedly passed on qa_fail"
else
  pass "run-wo.sh --compact fails on qa_fail"
fi
assert_contains "$(cat "$COMPACT_FAIL_ERR")" "QA_COMPACT_TAIL_DEFECT_98765" "run-wo.sh --compact prints failure tail from qa.log"
assert_contains "$(cat "$COMPACT_FAIL_ERR")" "factory logs 3 qa" "run-wo.sh --compact prints factory logs hint"

# --- Test 13: Batch 2A — run-wo.sh --ship chains into human-gated ship-wo.sh ---
SHIP_CHAIN_OUT="$(cd "$PROJ" && printf 'y\n' | run-wo.sh --compact --fresh --ship 3)"
assert_contains "$SHIP_CHAIN_OUT" "Handing off to ship-wo.sh" "run-wo.sh --ship hands off to ship-wo.sh"
assert_file_exists "${OUTBOX}/wo-003-goal-demo.bundle" "run-wo.sh --ship exported bundle to outbox"

# --- Test 14: Batch 2A — factory_style & factory_link honor NO_COLOR and CLICOLOR_FORCE ---
(
  # shellcheck source=lib/common.sh
  source "${ENGINE_ROOT}/lib/common.sh"
  plain_s="$(NO_COLOR=1 CLICOLOR_FORCE=1 factory_style green "OK")"
  assert_eq "$plain_s" "OK" "factory_style respects NO_COLOR=1 even when CLICOLOR_FORCE=1"

  color_s="$(unset NO_COLOR; TERM=xterm-256color CLICOLOR_FORCE=1 factory_style green "OK")"
  assert_contains "$color_s" $'\033[32mOK\033[0m' "factory_style emits ANSI SGR when CLICOLOR_FORCE=1"

  plain_l="$(NO_COLOR=1 CLICOLOR_FORCE=1 factory_link "docs/work-orders/WO-001.md")"
  assert_eq "$plain_l" "docs/work-orders/WO-001.md" "factory_link emits plain path when NO_COLOR=1"

  osc_l="$(cd "$PROJ" && unset NO_COLOR; TERM=xterm-256color CLICOLOR_FORCE=1 factory_link "docs/work-orders/WO-001.md")"
  assert_contains "$osc_l" $'\033]8;;file://' "factory_link emits OSC-8 hyperlink when CLICOLOR_FORCE=1"
)

# Real PTY regression test: command substitution $(factory_style ...) must still emit ANSI/OSC-8 on a real TTY
if command -v python3 >/dev/null 2>&1; then
  PTY_OUT="$(cd "$PROJ" && unset NO_COLOR CLICOLOR_FORCE; TERM=xterm-256color python3 -c '
import os, pty, select, subprocess
master, slave = pty.openpty()
cmd = ["bash", "-c", "source \"$1\" && echo \"$(factory_style green OK)\" && echo \"$(factory_link docs/work-orders/WO-001.md)\"", "_", os.environ["ENGINE_ROOT"] + "/lib/common.sh"]
proc = subprocess.Popen(cmd, stdout=slave, stderr=slave, close_fds=True)
os.close(slave)
chunks = []
while True:
    r, _, _ = select.select([master], [], [], 5.0)
    if not r:
        break
    try:
        data = os.read(master, 4096)
    except OSError:
        break
    if not data:
        break
    chunks.append(data)
os.close(master)
proc.wait()
print(b"".join(chunks).decode("utf-8", errors="replace"), end="")
')"
  assert_contains "$PTY_OUT" $'\033[32mOK\033[0m' "command-substituted factory_style emits ANSI on a real PTY"
  assert_contains "$PTY_OUT" $'\033]8;;file://' "command-substituted factory_link emits OSC-8 on a real PTY"
else
  printf '  SKIP: python3 unavailable for PTY color test\n'
fi

PIPED_STATUS="$(cd "$PROJ" && unset NO_COLOR CLICOLOR_FORCE; TERM=xterm-256color factory status | cat)"
if [[ "$PIPED_STATUS" == *$'\033['* ]]; then
  fail "piped factory status unexpectedly emitted ANSI escape codes"
else
  pass "piped factory status emits no ANSI escape codes"
fi

# --- Test 15: Batch 2A — state-aware Bash tab completion ---
(
  cd "$PROJ"
  printf 'y\n' | plan-wo.sh comp-run >/dev/null
)
COMP_OUT="$(cd "$PROJ" && bash -c '
  source "$1"
  COMP_WORDS=(factory "")
  COMP_CWORD=1
  _factory_completions
  printf "TOP:%s\n" "${COMPREPLY[*]}"
  COMP_WORDS=(factory run "")
  COMP_CWORD=2
  _factory_completions
  printf "RUN:%s\n" "${COMPREPLY[*]}"
  COMP_WORDS=(factory wiki "")
  COMP_CWORD=2
  _factory_completions
  printf "WIKI:%s\n" "${COMPREPLY[*]}"
  COMP_WORDS=(factory approve "")
  COMP_CWORD=2
  _factory_completions
  printf "DRAFT:%s\n" "${COMPREPLY[*]}"
' _ "${ENGINE_ROOT}/completions/factory.bash")"
COMP_RUN_LINE="$(printf '%s\n' "$COMP_OUT" | grep '^RUN:' || true)"
assert_contains "$COMP_OUT" "status" "completion lists top-level subcommands"
assert_contains "$COMP_RUN_LINE" "RUN:5 wo-005-comp-run" "completion for run includes Approved WO-005"
if [[ "$COMP_RUN_LINE" == *"wo-004-noauto-demo"* ]]; then
  fail "completion for run unexpectedly included Draft WO-004"
else
  pass "completion for run excludes Draft WO-004"
fi
assert_contains "$COMP_OUT" "DRAFT:4 wo-004-noauto-demo" "completion for approve includes Draft WO-004"
assert_contains "$COMP_OUT" "WIKI:lint seed" "completion for wiki lists lint and seed"
assert_contains "$COMP_OUT" "shell" "completion lists shell subcommand"
assert_contains "$COMP_OUT" "unship" "completion lists unship subcommand"
assert_contains "$COMP_OUT" "stats" "completion lists stats subcommand"

FROM_COMP_OUT="$(cd "$PROJ" && bash -c '
  source "$1"
  COMP_WORDS=(factory run --from "")
  COMP_CWORD=3
  _factory_completions
  printf "%s\n" "${COMPREPLY[*]}"
' _ "${ENGINE_ROOT}/completions/factory.bash")"
assert_eq "$FROM_COMP_OUT" "verify qa review" "completion for run --from suggests verify qa review"

# --- Test 16: Batch 2B — factory shell & run-wo.sh --from verify|qa|review ---
# First verify error guards for --from
if (cd "$PROJ" && run-wo.sh --from bogus 5 >/dev/null 2>&1); then
  fail "run-wo.sh accepted invalid --from stage"
else
  pass "run-wo.sh rejects invalid --from stage"
fi
if (cd "$PROJ" && run-wo.sh --fresh --from verify 5 >/dev/null 2>&1); then
  fail "run-wo.sh allowed combining --fresh and --from"
else
  pass "run-wo.sh rejects combining --fresh and --from"
fi

# Initial full run on WO-005 so worktree exists
(
  cd "$PROJ"
  run-wo.sh --compact 5 >/dev/null
)

SHELL_PATH_OUT="$(cd "$PROJ" && factory shell 5 --path)"
assert_eq "$SHELL_PATH_OUT" "${PROJ}/.worktrees/wo-005-comp-run" "factory shell 5 --path prints worktree path"
SHELL_PWD_OUT="$(cd "$PROJ" && factory shell 5 -- pwd)"
assert_eq "$SHELL_PWD_OUT" "${PROJ}/.worktrees/wo-005-comp-run" "factory shell 5 -- pwd runs inside worktree"

# Reject --from review when worktree is dirty
printf 'dirty\n' > "${PROJ}/.worktrees/wo-005-comp-run/dirty.txt"
if (cd "$PROJ" && run-wo.sh --from review 5 >/dev/null 2>&1); then
  fail "run-wo.sh --from review allowed dirty worktree"
else
  pass "run-wo.sh --from review rejects dirty worktree"
fi
rm -f "${PROJ}/.worktrees/wo-005-comp-run/dirty.txt"

# Reject --from review when qa.log is missing (preserving trailers.txt!)
mv "${PROJ}/.worktrees/.logs/wo-005-comp-run/qa.log" "${TMP_ROOT}/qa.log.bak"
if (cd "$PROJ" && run-wo.sh --from review 5 >/dev/null 2>&1); then
  fail "run-wo.sh --from review allowed missing qa.log"
else
  pass "run-wo.sh --from review rejects missing qa.log"
fi
assert_file_exists "${PROJ}/.worktrees/.logs/wo-005-comp-run/trailers.txt" "rejected --from review preserved trailers.txt"
mv "${TMP_ROOT}/qa.log.bak" "${PROJ}/.worktrees/.logs/wo-005-comp-run/qa.log"

# --dry-run --from verify
DRY_FROM_OUT="$(cd "$PROJ" && run-wo.sh --dry-run --from verify 5)"
assert_contains "$DRY_FROM_OUT" "[2/4] SENSOR (--from verify)" "run-wo.sh --dry-run --from verify reports sensor start"

# Manual commit in worktree + run-wo.sh --from verify 5 (skips BUILD, re-verifies & signs)
(
  cd "${PROJ}/.worktrees/wo-005-comp-run"
  printf '\n// manual fix for --from verify\n' >> src/app.js
  git add src/app.js
  git config user.name "Human Dev"
  git config user.email "human@example.com"
  git commit -q -m "fix(app): manual tweak"
)
FROM_VERIFY_OUT="$(cd "$PROJ" && run-wo.sh --compact --from verify 5)"
assert_contains "$FROM_VERIFY_OUT" "Skipped — --from verify" "run-wo.sh --from verify skipped BUILD"
assert_contains "$FROM_VERIFY_OUT" "-> Sensor PASS" "run-wo.sh --from verify ran SENSOR"
assert_contains "$FROM_VERIFY_OUT" "-> QA VERDICT: PASS" "run-wo.sh --from verify ran QA"
assert_contains "$FROM_VERIFY_OUT" "-> Review VERDICT: APPROVE" "run-wo.sh --from verify ran REVIEW"
assert_file_exists "${PROJ}/.worktrees/.logs/wo-005-comp-run/trailers.txt.hmac" "run-wo.sh --from verify signed trailers.txt.hmac"

# --- Test 17: Batch 2B — stale HMAC detection, factory status --json & --from review recovery ---
NEW_HMAC_KEY="${TMP_ROOT}/rotated-hmac.key"
printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n' > "$NEW_HMAC_KEY"
chmod 0600 "$NEW_HMAC_KEY"

STALE_STATUS_OUT="$(cd "$PROJ" && FACTORY_HMAC_KEY_FILE="$NEW_HMAC_KEY" factory status)"
assert_contains "$STALE_STATUS_OUT" "Verified (HMAC key rotated)" "factory status detects rotated HMAC key"
assert_contains "$STALE_STATUS_OUT" "--from review" "factory status suggests --from review recovery"

STALE_NEXT_OUT="$(cd "$PROJ" && FACTORY_HMAC_KEY_FILE="$NEW_HMAC_KEY" factory next --dry-run)"
assert_contains "$STALE_NEXT_OUT" "run-wo.sh --from review" "factory next --dry-run suggests run-wo.sh --from review"

if command -v jq >/dev/null 2>&1; then
  STATUS_JSON="$(cd "$PROJ" && FACTORY_HMAC_KEY_FILE="$NEW_HMAC_KEY" factory status --json)"
  if jq -e '.branch == "main" and (.work_orders | map(select(.id == "WO-005" and .stale_hmac == true)) | length == 1) and (.outbox_bundles | length >= 1) and (.next.display | contains("--from review"))' <<< "$STATUS_JSON" >/dev/null; then
    pass "factory status --json emits valid schema with stale_hmac=true"
  else
    fail "factory status --json schema mismatch: ${STATUS_JSON}"
  fi
else
  printf '  SKIP: jq unavailable for JSON status assertion\n'
fi

# Recover via --from review using the new HMAC key
FROM_REVIEW_OUT="$(cd "$PROJ" && FACTORY_HMAC_KEY_FILE="$NEW_HMAC_KEY" run-wo.sh --compact --from review 5)"
assert_contains "$FROM_REVIEW_OUT" "[3/4] INDEPENDENT QA (Skipped" "run-wo.sh --from review skipped QA"
assert_contains "$FROM_REVIEW_OUT" "-> Review VERDICT: APPROVE" "run-wo.sh --from review ran REVIEW"
RECOVERED_STATUS="$(cd "$PROJ" && FACTORY_HMAC_KEY_FILE="$NEW_HMAC_KEY" factory status)"
assert_contains "$RECOVERED_STATUS" "Verified (ready to ship)" "factory status shows Verified (ready to ship) after --from review"

# --- Test 18: Batch 2B — factory stats & stats --json ---
STATS_OUT="$(cd "$PROJ" && factory stats --last 2)"
assert_contains "$STATS_OUT" "Total shipped:" "factory stats prints total shipped"
assert_contains "$STATS_OUT" "First-pass:" "factory stats prints first-pass rate"
assert_contains "$STATS_OUT" "Avg durations:" "factory stats prints average durations"
assert_contains "$STATS_OUT" "WO-003" "factory stats lists recent WO-003"

if command -v jq >/dev/null 2>&1; then
  STATS_JSON="$(cd "$PROJ" && factory stats --last 2 --json)"
  if jq -e '.total == 3 and (.first_pass_pct >= 0) and (.recent | length == 2) and (.avg_durations_sec | has("build"))' <<< "$STATS_JSON" >/dev/null; then
    pass "factory stats --json emits valid summary schema"
  else
    fail "factory stats --json schema mismatch: ${STATS_JSON}"
  fi
else
  printf '  SKIP: jq unavailable for JSON stats assertion\n'
fi

# --- Test 19: Batch 2B — factory unship (--dry-run, -y, and fail-closed safety) ---
PRE_UNSHIP_SHA="$(git -C "$PROJ" rev-parse main)"
(
  cd "$PROJ"
  FACTORY_HMAC_KEY_FILE="$NEW_HMAC_KEY" ship-wo.sh --yes 5 >/dev/null
)
assert_file_exists "${PROJ}/.worktrees/.logs/.last-ship" "ship-wo.sh recorded .last-ship metadata"
assert_file_exists "${OUTBOX}/wo-005-comp-run.bundle" "ship-wo.sh exported WO-005 bundle"
POST_SHIP_SHA="$(git -C "$PROJ" rev-parse main)"

UNSHIP_DRY="$(cd "$PROJ" && factory unship --dry-run)"
assert_contains "$UNSHIP_DRY" "Unship Plan: WO-005" "factory unship --dry-run shows undo plan"
assert_eq "$(git -C "$PROJ" rev-parse main)" "$POST_SHIP_SHA" "factory unship --dry-run left main unchanged"

(
  cd "$PROJ"
  factory unship -y >/dev/null
)
assert_eq "$(git -C "$PROJ" rev-parse main)" "$PRE_UNSHIP_SHA" "factory unship -y reset main to pre-ship SHA"
if git -C "$PROJ" show-ref --verify --quiet refs/heads/feat/wo-005-comp-run; then
  pass "factory unship -y restored feat/wo-005-comp-run branch"
else
  fail "factory unship -y did not restore feat/wo-005-comp-run branch"
fi
if [[ ! -f "${OUTBOX}/wo-005-comp-run.bundle" ]]; then
  pass "factory unship -y removed exported WO-005 bundle"
else
  fail "factory unship -y left exported bundle behind"
fi
if [[ ! -f "${PROJ}/.worktrees/.logs/.last-ship" ]]; then
  pass "factory unship -y removed .last-ship"
else
  fail "factory unship -y left .last-ship behind"
fi

# Fail-closed check: refuse unship when a new commit exists after shipping
(
  cd "$PROJ"
  FACTORY_HMAC_KEY_FILE="$NEW_HMAC_KEY" run-wo.sh --compact 5 >/dev/null
  FACTORY_HMAC_KEY_FILE="$NEW_HMAC_KEY" ship-wo.sh --yes 5 >/dev/null
  printf 'post-ship commit\n' > post-ship.txt
  git add post-ship.txt
  git commit -q -m "chore: post-ship edit"
  if factory unship -y >/dev/null 2>&1; then
    exit 1
  fi
) && pass "factory unship refuses reset after subsequent commit" || fail "factory unship allowed reset after subsequent commit"

# --- Test 20: Batch 2B — passive host drift nudge ---
HOST_REPO="${TMP_ROOT}/host-remote"
git clone --quiet "$PROJ" "$HOST_REPO"
printf 'host change\n' > "${HOST_REPO}/host-only.txt"
git -C "$HOST_REPO" config user.name "Host Dev"
git -C "$HOST_REPO" config user.email "host@local"
git -C "$HOST_REPO" add host-only.txt
git -C "$HOST_REPO" commit -q -m "chore: host commit"
git -C "$PROJ" remote add host "$HOST_REPO"
git -C "$PROJ" fetch --quiet host
DRIFT_ERR="${TMP_ROOT}/drift.err"
(
  cd "$PROJ"
  run-wo.sh --dry-run 4 >/dev/null 2>"$DRIFT_ERR" || true
)
# Also test on WO-004 after approving it? Wait: run-wo.sh checks status before drift; use plan-wo.sh --approve --help? No, use factory_warn_host_drift directly + plan-wo.sh!
(
  cd "$PROJ"
  # shellcheck source=lib/common.sh
  source "${ENGINE_ROOT}/lib/common.sh"
  factory_warn_host_drift "$PROJ" 2>"$DRIFT_ERR"
)
assert_contains "$(cat "$DRIFT_ERR")" "Note: host/main is 1 commit(s) ahead" "factory_warn_host_drift warns when host/main is ahead"

finish_tests "test-usability"
