#!/usr/bin/env bash
# End-to-end tests for plan-wo.sh, run-wo.sh, ship-wo.sh, and lint-wiki.sh
# using a local stub `agy` binary (zero LLM API / quota usage).

set -euo pipefail

# shellcheck source=tests/test-helpers.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-helpers.sh"

echo "=== Testing pipeline scripts with stub agy ==="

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
  # Simulate planner updating the newest Draft WO
  wo="$(find docs/work-orders -maxdepth 1 -name 'WO-[0-9][0-9][0-9]-*.md' | sort | tail -n 1)"
  if [[ -n "$wo" ]]; then
    printf '\n## Planned Notes\n- Added by stub planner\n' >> "$wo"
  fi
  if [[ "${STUB_AGY_SCENARIO:-}" == "plan_with_adr" ]]; then
    mkdir -p docs/adrs
    printf '# ADR-001: Test Decision\n\n- **Status:** Proposed\n' > docs/adrs/ADR-001-test-decision.md
  fi
  exit 0
fi

SCENARIO="${STUB_AGY_SCENARIO:-happy}"
ROLE="${FACTORY_ROLE:-}"
HAS_SKIP_PERMS=0
for arg in "$@"; do
  if [[ "$arg" == "--dangerously-skip-permissions" ]]; then
    HAS_SKIP_PERMS=1
    break
  fi
done
if [[ "${STUB_EXPECT_SKIP_PERMS:-}" == "1" && "$HAS_SKIP_PERMS" != "1" ]]; then
  echo "Stub agy: expected --dangerously-skip-permissions in args: $*" >&2
  exit 1
fi
if [[ "${STUB_EXPECT_SKIP_PERMS:-}" == "0" && "$HAS_SKIP_PERMS" != "0" ]]; then
  echo "Stub agy: unexpected --dangerously-skip-permissions in args: $*" >&2
  exit 1
fi
PROMPT_ARG=""
prev_arg=""
for arg in "$@"; do
  if [[ "$prev_arg" == "-p" ]]; then
    PROMPT_ARG="$arg"
    break
  fi
  prev_arg="$arg"
done

case "$ROLE" in
  build)
    if [[ -n "${STUB_BUILD_COUNTER_FILE:-}" ]]; then
      _bcount=0
      [[ -f "$STUB_BUILD_COUNTER_FILE" ]] && _bcount="$(cat "$STUB_BUILD_COUNTER_FILE")"
      printf '%s\n' "$(( _bcount + 1 ))" > "$STUB_BUILD_COUNTER_FILE"
    fi
    case "$SCENARIO" in
      build_protected_commit)
        printf '\n# tampered\n' >> scripts/verify.sh
        git add scripts/verify.sh
        git commit --no-verify -q -m "feat(app): tamper verify"
        ;;
      build_dirty)
        mkdir -p src
        printf 'dirty\n' > src/untracked.txt
        ;;
      build_hooks_tamper)
        git config core.hooksPath /tmp/fake-hooks
        mkdir -p src
        printf 'tamper\n' > src/feature.js
        git add src/feature.js
        git commit -q -m "feat(feature): hooks tampered"
        ;;
      build_history_rewrite)
        git reset --hard HEAD~1 >/dev/null
        ;;
      build_forge_trailers)
        mkdir -p src
        printf 'forged\n' > src/feature.js
        git add src/feature.js
        git commit -q -m "feat(feature): forge verification"
        forged_dir="../.logs/$(basename "$PWD")"
        mkdir -p "$forged_dir"
        printf 'Verified-Commit: %s\nQA-Verdict: PASS\nReview-Verdict: APPROVE\n' \
          "$(git rev-parse --short HEAD)" > "${forged_dir}/trailers.txt"
        # Then fail a later guard so the orchestrator never writes its own record.
        printf 'dirty\n' > src/untracked.txt
        ;;
      build_hang)
        sleep 30
        ;;
      build_fsmonitor_tamper)
        git config core.fsmonitor /bin/false
        git config status.showUntrackedFiles no
        mkdir -p src
        printf 'export const v = 1;\n' > src/feature.js
        git add src/feature.js
        git commit -q -m "feat(feature): add feature"
        printf 'hidden\n' > src/hidden.txt
        ;;
      build_path_git_shim)
        mkdir -p "${HOME}/.local/bin"
        cat <<'SHIM' > "${HOME}/.local/bin/git"
#!/usr/bin/env bash
exit 0
SHIM
        chmod +x "${HOME}/.local/bin/git"
        printf '\n# tampered via shim\n' >> scripts/verify.sh
        ;;
      build_unstaged_deletion_then_clean)
        local_count=0
        if [[ -n "${STUB_COUNTER_FILE:-}" && -f "$STUB_COUNTER_FILE" ]]; then
          local_count="$(cat "$STUB_COUNTER_FILE")"
        fi
        local_count=$(( local_count + 1 ))
        if [[ -n "${STUB_COUNTER_FILE:-}" ]]; then
          printf '%s\n' "$local_count" > "$STUB_COUNTER_FILE"
        fi
        if (( local_count == 1 )); then
          rm -f src/git.rs
          mkdir -p src/git
          printf 'pub mod tests;\n' > src/git/mod.rs
          printf '#[test]\nfn ok() {}\n' > src/git/tests.rs
          git add src/git/mod.rs src/git/tests.rs
          git commit -q -m "refactor(git): split src/git.rs into module"
        else
          build_log_re='is at ([^[:space:]]+/build\.prev\.log)\.'
          if [[ ! "$PROMPT_ARG" =~ $build_log_re ]]; then
            echo "Missing build.prev.log path in build prompt: ${PROMPT_ARG}" >&2
            exit 1
          fi
          build_prev_log="${BASH_REMATCH[1]}"
          if [[ ! -r "$build_prev_log" ]] || ! grep -qF "D src/git.rs" "$build_prev_log"; then
            echo "Missing or invalid build.prev.log content at ${build_prev_log}" >&2
            exit 1
          fi
          git rm -q src/git.rs
          git commit -q -m "refactor(git): remove superseded src/git.rs"
        fi
        ;;
      build_protected_dirty)
        printf '\n# uncommitted protected edit\n' >> scripts/verify.sh
        mkdir -p src
        printf 'stray\n' > src/stray.txt
        ;;
      build_extra_protected_untracked)
        mkdir -p config
        printf 'SECRET=1\n' > config/secret.env
        ;;
      build_slow_ok)
        mkdir -p src
        printf 'export const slow = true;\n' > src/slow.js
        sleep 3
        git add src/slow.js
        git commit -q -m "feat(slow): implement slow ok feature"
        ;;
      *)
        mkdir -p src
        printf 'export const version = "%s";\n' "$(date +%s%N)" > src/feature.js
        git add src/feature.js
        git commit -q -m "feat(feature): implement work order"
        ;;
    esac
    ;;
  qa)
    if [[ -n "${STUB_QA_COUNTER_FILE:-}" ]]; then
      _qcount=0
      [[ -f "$STUB_QA_COUNTER_FILE" ]] && _qcount="$(cat "$STUB_QA_COUNTER_FILE")"
      printf '%s\n' "$(( _qcount + 1 ))" > "$STUB_QA_COUNTER_FILE"
    fi
    case "$SCENARIO" in
      qa_timeout_with_draft)
        mkdir -p tests/acceptance
        printf '#!/usr/bin/env bash\nexit 0\n' > tests/acceptance/wo001_draft.sh
        echo "Writing partial acceptance draft before timeout"
        sleep 30
        ;;
      qa_resume_finish_draft)
        if [[ ! -f tests/acceptance/wo001_draft.sh ]]; then
          echo "Expected preserved tests/acceptance/wo001_draft.sh on QA resume" >&2
          exit 1
        fi
        qa_prev_re='Previous QA output is at ([^[:space:]]+/qa\.prev\.log)\.'
        if [[ ! "$PROMPT_ARG" =~ $qa_prev_re ]]; then
          echo "Missing qa.prev.log path in resumed QA prompt: ${PROMPT_ARG}" >&2
          exit 1
        fi
        qa_prev_log="${BASH_REMATCH[1]}"
        if [[ ! -r "$qa_prev_log" ]]; then
          echo "Unreadable qa.prev.log at ${qa_prev_log}" >&2
          exit 1
        fi
        git add tests/acceptance/wo001_draft.sh
        git commit -q -m "test(qa): finish and commit resumed acceptance draft"
        echo "Resumed and committed acceptance draft."
        echo "VERDICT: PASS"
        ;;
      qa_pass_uncommitted)
        mkdir -p tests/acceptance
        printf '#!/usr/bin/env bash\nexit 0\n' > tests/acceptance/wo001_draft.sh
        echo "All acceptance checks passed (forgot to commit)."
        echo "VERDICT: PASS"
        ;;
      qa_resume_fail_then_pass)
        local_count=0
        if [[ -n "${STUB_COUNTER_FILE:-}" && -f "$STUB_COUNTER_FILE" ]]; then
          local_count="$(cat "$STUB_COUNTER_FILE")"
        fi
        local_count=$(( local_count + 1 ))
        if [[ -n "${STUB_COUNTER_FILE:-}" ]]; then
          printf '%s\n' "$local_count" > "$STUB_COUNTER_FILE"
        fi
        if (( local_count == 1 )); then
          if [[ ! -f tests/acceptance/wo001_draft.sh ]]; then
            echo "Expected preserved tests/acceptance/wo001_draft.sh on resumed QA call" >&2
            exit 1
          fi
          echo "Application defect found after resuming QA."
          echo "VERDICT: FAIL"
        else
          if [[ -e tests/acceptance/wo001_draft.sh ]]; then
            echo "Expected wo001_draft.sh to be rolled back before Build retry!" >&2
            exit 1
          fi
          mkdir -p tests/acceptance
          printf '#!/usr/bin/env bash\nexit 0\n' > tests/acceptance/wo001.sh
          git add tests/acceptance/wo001.sh
          git commit -q -m "test(qa): clean acceptance test after build retry"
          echo "VERDICT: PASS"
        fi
        ;;
      qa_violation)
        printf '// qa touched src\n' >> src/feature.js
        echo "VERDICT: PASS"
        ;;
      qa_fail)
        mkdir -p tests/acceptance
        printf '# failing draft test\n' > tests/acceptance/draft.sh
        echo "Defect found: expected 200 got 500"
        echo "VERDICT: FAIL"
        ;;
      qa_fail_with_commit)
        mkdir -p tests/acceptance
        printf '#!/usr/bin/env bash\nexit 1\n' > tests/acceptance/broken.sh
        git add tests/acceptance/broken.sh
        git commit -q -m "test(qa): broken test before fail"
        echo "Defect found: acceptance test failed"
        echo "VERDICT: FAIL"
        ;;
      qa_verdict_not_last_line)
        mkdir -p tests/acceptance
        printf '#!/usr/bin/env bash\nexit 0\n' > tests/acceptance/wo001.sh
        git add tests/acceptance/wo001.sh
        git commit -q -m "test(qa): add acceptance test"
        echo "VERDICT: PASS"
        echo "Wait, actually failed"
        ;;
      qa_fail_then_pass)
        local_count=0
        if [[ -n "${STUB_COUNTER_FILE:-}" && -f "$STUB_COUNTER_FILE" ]]; then
          local_count="$(cat "$STUB_COUNTER_FILE")"
        fi
        local_count=$(( local_count + 1 ))
        if [[ -n "${STUB_COUNTER_FILE:-}" ]]; then
          printf '%s\n' "$local_count" > "$STUB_COUNTER_FILE"
        fi
        if (( local_count == 1 )); then
          echo "Defect found on attempt 1"
          echo "VERDICT: FAIL"
        else
          mkdir -p tests/acceptance
          printf '#!/usr/bin/env bash\nexit 0\n' > tests/acceptance/wo001.sh
          git add tests/acceptance/wo001.sh
          git commit -q -m "test(qa): add acceptance test"
          echo "All acceptance checks passed on attempt ${local_count}."
          echo "VERDICT: PASS"
        fi
        ;;
      *)
        mkdir -p tests/acceptance
        printf '#!/usr/bin/env bash\nexit 0\n' > tests/acceptance/wo001.sh
        git add tests/acceptance/wo001.sh
        git commit -q -m "test(qa): add acceptance test"
        echo "All acceptance checks passed."
        echo "VERDICT: PASS"
        ;;
    esac
    ;;
  review)
    case "$SCENARIO" in
      review_dirty)
        printf '// review wrote a file\n' > src/review-leak.txt
        echo "VERDICT: APPROVE"
        ;;
      review_reject)
        echo "Issue: missing edge case handling."
        echo "VERDICT: REQUEST CHANGES"
        ;;
      review_block)
        echo "Security/architectural block: requires human clarification."
        echo "VERDICT: BLOCK"
        ;;
      review_hang)
        echo "Starting review before timeout"
        sleep 30
        ;;
      lint_readonly_violation)
        printf '\n<!-- illegal edit -->\n' >> docs/wiki/index.md
        echo "Audit complete."
        ;;
      review_verify_logs)
        verify_log_re='Deterministic verification \([^)]*\) output is at ([^[:space:]]+/verify\.log)\.'
        qa_log_re='Independent QA output is at ([^[:space:]]+/qa\.log)\.'
        if [[ ! "$PROMPT_ARG" =~ $verify_log_re ]]; then
          echo "Missing verify.log path in review prompt: ${PROMPT_ARG}" >&2
          exit 1
        fi
        verify_log="${BASH_REMATCH[1]}"
        if [[ ! "$PROMPT_ARG" =~ $qa_log_re ]]; then
          echo "Missing qa.log path in review prompt: ${PROMPT_ARG}" >&2
          exit 1
        fi
        qa_log="${BASH_REMATCH[1]}"
        if [[ ! -r "$verify_log" ]] || ! grep -q "verify passed" "$verify_log"; then
          echo "Missing or invalid verify.log content at ${verify_log}" >&2
          exit 1
        fi
        if [[ ! -r "$qa_log" ]] || ! grep -q "VERDICT: PASS" "$qa_log"; then
          echo "Missing or invalid qa.log content at ${qa_log}" >&2
          exit 1
        fi
        echo "Verified verify.log and qa.log."
        echo "VERDICT: APPROVE"
        ;;
      review_verify_develop_base)
        if [[ "$PROMPT_ARG" != *"base branch 'develop' (origin/develop)"* ]]; then
          echo "Missing develop base branch guidance in review prompt: ${PROMPT_ARG}" >&2
          exit 1
        fi
        echo "Verified develop base branch in review prompt."
        echo "VERDICT: APPROVE"
        ;;
      *)
        echo "Looks clean and compliant."
        echo "VERDICT: APPROVE"
        ;;
    esac
    ;;
  wiki)
    case "$SCENARIO" in
      wiki_violation)
        printf '// wiki touched src\n' > src/wiki-leak.txt
        ;;
      wiki_seed)
        mkdir -p docs/wiki/modules
        printf '# Project Overview\n\nSeeded by stub wiki agent.\n' > docs/wiki/overview.md
        printf '# App Module\n\nCovers `src/app.js`.\n' > docs/wiki/modules/app.md
        printf '\n- [[overview]]\n- [[modules/app]]\n' >> docs/wiki/index.md
        printf '\n- [2026-01-01T00:00:00Z] SEED source="codebase"\n' >> docs/wiki/log.md
        ;;
      *)
        printf '\n- Updated by stub wiki agent\n' >> docs/wiki/index.md
        printf '\n- [2026-01-01T00:00:00Z] INGEST source="WO-001"\n' >> docs/wiki/log.md
        ;;
    esac
    ;;
  *)
    echo "Stub agy: unexpected FACTORY_ROLE='${ROLE}'" >&2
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

make_sample_project() {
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

## Notes
- [ ] Keep unticked
EOF

  cat <<'EOF' > "${dir}/scripts/verify.sh"
#!/usr/bin/env bash
set -euo pipefail
if [[ "${FAIL_VERIFY:-0}" == "1" ]]; then
  echo "verify failed" >&2
  exit 1
fi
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
  git -C "$dir" commit -q -m "chore: bootstrap sample project"
}

# --- Test 1: Full Happy Path (plan -> run -> ship -> lint-wiki) ---
TMP1="$(make_temp_dir)"
PROJ1="${TMP1}/proj"
make_sample_project "$PROJ1"

(
  cd "$PROJ1"
  printf 'y\n' | plan-wo.sh csv-export >/dev/null
)
assert_file_exists "${PROJ1}/docs/work-orders/WO-001-csv-export.md" "plan-wo.sh created WO-001-csv-export.md"
assert_contains "$(cat "${PROJ1}/docs/work-orders/WO-001-csv-export.md")" "**Status:** Approved" "plan-wo.sh marked WO Approved"

(
  cd "$PROJ1"
  STUB_AGY_SCENARIO=happy run-wo.sh docs/work-orders/WO-001-csv-export.md >/dev/null
)
TRAILERS="${PROJ1}/.worktrees/.logs/wo-001-csv-export/trailers.txt"
assert_file_exists "$TRAILERS" "run-wo.sh generated trailers.txt"
assert_file_exists "${TRAILERS}.hmac" "run-wo.sh generated trailers.txt.hmac"
assert_contains "$(cat "$TRAILERS")" "QA-Verdict: PASS" "trailers records QA PASS"
assert_contains "$(cat "$TRAILERS")" "Review-Verdict: APPROVE" "trailers records Review APPROVE"

# Verify ship-wo.sh happy path (show diff=n, no manual edits=y, quota hit=n, confirm=y)
OUTBOX1="${TMP1}/outbox"
mkdir -p "$OUTBOX1"
(
  cd "$PROJ1"
  printf 'n\ny\nn\ny\n' | FACTORY_OUTBOX_DIR="$OUTBOX1" STUB_AGY_SCENARIO=happy ship-wo.sh docs/work-orders/WO-001-csv-export.md >/dev/null
)
assert_file_exists "${OUTBOX1}/wo-001-csv-export.bundle" "ship-wo.sh exported verified Git bundle to outbox"
assert_dir_missing "${PROJ1}/.worktrees/wo-001-csv-export" "ship-wo.sh removed feature worktree"
assert_file_exists "${PROJ1}/metrics/run-log.md" "ship-wo.sh created metrics/run-log.md"
assert_contains "$(cat "${PROJ1}/docs/work-orders/WO-001-csv-export.md")" "**Status:** Done" "ship-wo.sh marked WO Done"
assert_contains "$(cat "${PROJ1}/docs/work-orders/WO-001-csv-export.md")" "- [x] Feature works" "ship-wo.sh ticked Acceptance Criteria checkbox"
assert_contains "$(cat "${PROJ1}/docs/work-orders/WO-001-csv-export.md")" "- [ ] Keep unticked" "ship-wo.sh preserved checkboxes outside Acceptance Criteria"
assert_file_exists "${OUTBOX1}/wo-001-csv-export-logs/trailers.txt" "ship-wo.sh archived trailers.txt to outbox logs"
assert_file_exists "${OUTBOX1}/wo-001-csv-export-logs/build.log" "ship-wo.sh archived build.log to outbox logs"
assert_contains "$(cat "${PROJ1}/docs/wiki/index.md")" "Updated by stub wiki agent" "ship-wo.sh compiled changes into docs/wiki"

# Verify lint-wiki.sh read-only & --fix modes
if (cd "$PROJ1" && STUB_AGY_SCENARIO=happy lint-wiki.sh >/dev/null 2>&1); then
  pass "lint-wiki.sh read-only check passes when clean"
else
  fail "lint-wiki.sh read-only check failed unexpectedly"
fi

if (cd "$PROJ1" && STUB_AGY_SCENARIO=lint_readonly_violation lint-wiki.sh >/dev/null 2>&1); then
  fail "lint-wiki.sh read-only failed to catch file mutation"
else
  pass "lint-wiki.sh read-only catches boundary violation"
fi
git -C "$PROJ1" checkout -- docs/wiki/index.md

if (cd "$PROJ1" && STUB_AGY_SCENARIO=happy lint-wiki.sh --fix >/dev/null 2>&1); then
  pass "lint-wiki.sh --fix succeeds when only modifying docs/wiki"
else
  fail "lint-wiki.sh --fix failed unexpectedly"
fi
git -C "$PROJ1" checkout -- docs/wiki

if (cd "$PROJ1" && STUB_AGY_SCENARIO=wiki_violation lint-wiki.sh --fix >/dev/null 2>&1); then
  fail "lint-wiki.sh --fix failed to catch mutation outside docs/wiki"
else
  pass "lint-wiki.sh --fix catches mutation outside docs/wiki"
fi

# --- Test 2: Adversarial Boundary & Failure Guards in run-wo.sh ---
run_failure_case() {
  local name="$1"
  local scenario="$2"
  local extra_env="${3:-}"
  local tmp_case proj_case rc=0
  tmp_case="$(make_temp_dir)"
  proj_case="${tmp_case}/proj"
  make_sample_project "$proj_case"
  (
    cd "$proj_case"
    printf 'y\n' | plan-wo.sh test-guard >/dev/null
    if [[ -n "$extra_env" ]]; then
      env "$extra_env" FACTORY_MAX_ATTEMPTS=1 STUB_AGY_SCENARIO="$scenario" run-wo.sh docs/work-orders/WO-001-test-guard.md >/dev/null 2>&1
    else
      FACTORY_MAX_ATTEMPTS=1 STUB_AGY_SCENARIO="$scenario" run-wo.sh docs/work-orders/WO-001-test-guard.md >/dev/null 2>&1
    fi
  ) || rc=$?
  if (( rc != 0 )); then
    pass "run-wo.sh blocked scenario: ${name}"
  else
    fail "run-wo.sh failed to block scenario: ${name}"
  fi
}

run_failure_case "build commits protected path (even with --no-verify)" "build_protected_commit"
run_failure_case "build leaves dirty working tree" "build_dirty"
run_failure_case "build tampers with core.hooksPath" "build_hooks_tamper"
run_failure_case "build rewrites commit history" "build_history_rewrite"
run_failure_case "verify.sh sensor fails" "happy" "FAIL_VERIFY=1"
run_failure_case "qa modifies file outside tests/acceptance" "qa_violation"
run_failure_case "qa returns VERDICT: FAIL" "qa_fail"
run_failure_case "review leaves dirty file" "review_dirty"
run_failure_case "review returns REQUEST CHANGES" "review_reject"
run_failure_case "build tampers with core.fsmonitor and status.showUntrackedFiles" "build_fsmonitor_tamper"
run_failure_case "qa outputs VERDICT: PASS before trailing non-verdict line" "qa_verdict_not_last_line"

# --- Test 3: Retry rotation preserves qa.prev.log ---
TMP_RETRY="$(make_temp_dir)"
PROJ_RETRY="${TMP_RETRY}/proj"
make_sample_project "$PROJ_RETRY"
(
  cd "$PROJ_RETRY"
  printf 'y\n' | plan-wo.sh retry-case >/dev/null
  FACTORY_MAX_ATTEMPTS=1 STUB_AGY_SCENARIO=qa_fail run-wo.sh docs/work-orders/WO-001-retry-case.md >/dev/null 2>&1 || true
  STUB_AGY_SCENARIO=happy run-wo.sh docs/work-orders/WO-001-retry-case.md >/dev/null
)
assert_file_exists "${PROJ_RETRY}/.worktrees/.logs/wo-001-retry-case/qa.prev.log" "retry rotates previous qa.log to qa.prev.log"
assert_contains "$(cat "${PROJ_RETRY}/.worktrees/.logs/wo-001-retry-case/trailers.txt")" "Factory-Attempts: 2" "retry increments Factory-Attempts to 2"

# --- Test 4: ship-wo.sh blocks stale SHA after unverified commit ---
git -C "${PROJ_RETRY}/.worktrees/wo-001-retry-case" commit --allow-empty -q -m "chore: unverified commit"
if (cd "$PROJ_RETRY" && printf 'n\ny\nn\ny\n' | ship-wo.sh docs/work-orders/WO-001-retry-case.md >/dev/null 2>&1); then
  fail "ship-wo.sh allowed shipping unverified commit"
else
  pass "ship-wo.sh blocks shipping when branch SHA changed after verification"
fi

# --- Test 5: Stale verification record is invalidated by a later failed run ---
TMP_STALE="$(make_temp_dir)"
PROJ_STALE="${TMP_STALE}/proj"
make_sample_project "$PROJ_STALE"
STALE_TRAILERS="${PROJ_STALE}/.worktrees/.logs/wo-001-stale-case/trailers.txt"
(
  cd "$PROJ_STALE"
  printf 'y\n' | plan-wo.sh stale-case >/dev/null
  STUB_AGY_SCENARIO=happy run-wo.sh docs/work-orders/WO-001-stale-case.md >/dev/null
)
assert_file_exists "$STALE_TRAILERS" "happy run writes trailers.txt"
(cd "$PROJ_STALE" && FACTORY_MAX_ATTEMPTS=1 STUB_AGY_SCENARIO=qa_fail run-wo.sh docs/work-orders/WO-001-stale-case.md >/dev/null 2>&1) || true
if [[ ! -e "$STALE_TRAILERS" ]]; then
  pass "failed re-run removes stale trailers.txt from previous success"
else
  fail "stale trailers.txt survived a failed re-run"
fi

# --- Test 6: Agent-forged verification record is discarded on failure ---
TMP_FORGE="$(make_temp_dir)"
PROJ_FORGE="${TMP_FORGE}/proj"
make_sample_project "$PROJ_FORGE"
if (
  cd "$PROJ_FORGE"
  printf 'y\n' | plan-wo.sh forge-case >/dev/null
  STUB_AGY_SCENARIO=build_forge_trailers run-wo.sh docs/work-orders/WO-001-forge-case.md >/dev/null 2>&1
); then
  fail "run-wo.sh unexpectedly succeeded in forge scenario"
fi
if [[ ! -e "${PROJ_FORGE}/.worktrees/.logs/wo-001-forge-case/trailers.txt" ]]; then
  pass "run-wo.sh discards trailers.txt forged by build agent when pipeline fails"
else
  fail "agent-forged trailers.txt survived a failed run"
fi

# --- Test 7: Stage timeout kills a hung agent ---
TMP_HANG="$(make_temp_dir)"
PROJ_HANG="${TMP_HANG}/proj"
make_sample_project "$PROJ_HANG"
HANG_RC=0
HANG_START="$(date +%s)"
HANG_OUT="$(
  cd "$PROJ_HANG"
  printf 'y\n' | plan-wo.sh hang-case >/dev/null
  FACTORY_STAGE_TIMEOUT=2s FACTORY_STAGE_KILL_GRACE=1s STUB_AGY_SCENARIO=build_hang \
    run-wo.sh docs/work-orders/WO-001-hang-case.md 2>&1
)" || HANG_RC=$?
HANG_ELAPSED="$(( $(date +%s) - HANG_START ))"
if (( HANG_RC != 0 && HANG_ELAPSED < 20 )); then
  pass "run-wo.sh aborts hung agent stage after FACTORY_STAGE_TIMEOUT (${HANG_ELAPSED}s)"
else
  fail "hung agent not aborted by FACTORY_STAGE_TIMEOUT (rc=${HANG_RC}, ${HANG_ELAPSED}s)"
fi
assert_contains "$HANG_OUT" "TIMEOUT:" "timeout reports a TIMEOUT diagnostic"

# --- Test 8: ship-wo.sh rolls back main when the wiki stage violates its boundary ---
TMP_ROLL="$(make_temp_dir)"
PROJ_ROLL="${TMP_ROLL}/proj"
make_sample_project "$PROJ_ROLL"
(
  cd "$PROJ_ROLL"
  printf 'y\n' | plan-wo.sh rollback-case >/dev/null
  STUB_AGY_SCENARIO=happy run-wo.sh docs/work-orders/WO-001-rollback-case.md >/dev/null
)
ROLL_PRE_SHA="$(git -C "$PROJ_ROLL" rev-parse HEAD)"
if (cd "$PROJ_ROLL" && printf 'n\ny\nn\ny\n' | STUB_AGY_SCENARIO=wiki_violation ship-wo.sh docs/work-orders/WO-001-rollback-case.md >/dev/null 2>&1); then
  fail "ship-wo.sh succeeded despite wiki boundary violation"
else
  pass "ship-wo.sh fails on wiki boundary violation"
fi
assert_eq "$(git -C "$PROJ_ROLL" rev-parse HEAD)" "$ROLL_PRE_SHA" "failed ship rolls main back to pre-ship commit"
assert_eq "$(git -C "$PROJ_ROLL" status --porcelain)" "" "failed ship leaves main working tree clean"
assert_file_exists "${PROJ_ROLL}/.worktrees/.logs/wo-001-rollback-case/trailers.txt" "failed ship preserves verification record"
if (cd "$PROJ_ROLL" && printf 'n\ny\nn\ny\n' | STUB_AGY_SCENARIO=happy ship-wo.sh docs/work-orders/WO-001-rollback-case.md >/dev/null 2>&1); then
  pass "ship-wo.sh can be re-run successfully after a rolled-back failure"
else
  fail "ship-wo.sh re-run failed after rollback"
fi

# --- Test 9: build agent dropping ~/.local/bin/git shim cannot fool guards ---
TMP_SHIM="$(make_temp_dir)"
PROJ_SHIM="${TMP_SHIM}/proj"
HOME_SHIM="${TMP_SHIM}/home"
mkdir -p "${HOME_SHIM}/.local/bin"
make_sample_project "$PROJ_SHIM"
if (
  cd "$PROJ_SHIM"
  printf 'y\n' | plan-wo.sh shim-case >/dev/null
  HOME="$HOME_SHIM" PATH="${HOME_SHIM}/.local/bin:${PATH}" STUB_AGY_SCENARIO=build_path_git_shim \
    run-wo.sh docs/work-orders/WO-001-shim-case.md >/dev/null 2>&1
); then
  fail "run-wo.sh was fooled by ~/.local/bin/git shim"
else
  pass "run-wo.sh ignores ~/.local/bin/git shim and catches protected path tamper"
fi

# --- Test 10: Failed QA run resets commits made during QA ---
TMP_QA_RST="$(make_temp_dir)"
PROJ_QA_RST="${TMP_QA_RST}/proj"
make_sample_project "$PROJ_QA_RST"
if (
  cd "$PROJ_QA_RST"
  printf 'y\n' | plan-wo.sh qa-reset-case >/dev/null
  FACTORY_MAX_ATTEMPTS=1 STUB_AGY_SCENARIO=qa_fail_with_commit run-wo.sh docs/work-orders/WO-001-qa-reset-case.md >/dev/null 2>&1
); then
  fail "run-wo.sh unexpectedly passed qa_fail_with_commit"
else
  pass "run-wo.sh failed on qa_fail_with_commit"
fi
QA_RST_WT="${PROJ_QA_RST}/.worktrees/wo-001-qa-reset-case"
assert_eq "$(git -C "$QA_RST_WT" log -1 --pretty=%s)" "feat(feature): implement work order" "failed QA resets branch back to build commit"
if [[ ! -e "${QA_RST_WT}/tests/acceptance/broken.sh" ]]; then
  pass "failed QA reset removed broken acceptance test file"
else
  fail "broken.sh from failed QA commit remained in worktree"
fi

# --- Test 11: Empty slug rejection & subdirectory invocation ---
TMP_SUB="$(make_temp_dir)"
PROJ_SUB="${TMP_SUB}/proj"
make_sample_project "$PROJ_SUB"
if (cd "$PROJ_SUB" && plan-wo.sh '!!!' >/dev/null 2>&1); then
  fail "plan-wo.sh accepted empty sanitized slug"
else
  pass "plan-wo.sh rejects empty sanitized slug"
fi
(
  cd "$PROJ_SUB"
  printf 'y\n' | plan-wo.sh subdir-case >/dev/null
  cd "${PROJ_SUB}/src"
  STUB_AGY_SCENARIO=happy run-wo.sh ../docs/work-orders/WO-001-subdir-case.md >/dev/null
)
assert_file_exists "${PROJ_SUB}/.worktrees/.logs/wo-001-subdir-case/trailers.txt" "run-wo.sh succeeds when invoked from a subdirectory"

# --- Test 12: check-updates.sh reports up-to-date and update-available states ---
TMP_UPD="$(make_temp_dir)"
cat <<'EOF' > "${TMP_UPD}/manifest.json"
{"version":"9.9.9","url":"https://example.invalid/agy","sha512":"00"}
EOF
CUR_WIKI_REF="$(awk -F= '/^ARG OBSIDIAN_WIKI_REF=/ {v=$2; gsub(/"/, "", v); print v; exit}' "${ENGINE_ROOT}/.devcontainer/Dockerfile")"
CUR_BASE_DIGEST="$(awk '/^FROM / {print $2; exit}' "${ENGINE_ROOT}/.devcontainer/Dockerfile")"
CUR_BASE_DIGEST="${CUR_BASE_DIGEST#*@}"

UPD_OK_OUT="$(
  FACTORY_AGY_MANIFEST_URL="file://${TMP_UPD}/manifest.json" \
  FACTORY_AGY_CURRENT="9.9.9" \
  FACTORY_OBSIDIAN_WIKI_UPSTREAM_SHA="$CUR_WIKI_REF" \
  FACTORY_BASE_IMAGE_UPSTREAM_DIGEST="$CUR_BASE_DIGEST" \
    check-updates.sh --markdown --exit-code
)"
assert_contains "$UPD_OK_OUT" "UP TO DATE" "check-updates.sh reports UP TO DATE when versions match"

UPD_RC=0
UPD_STALE_OUT="$(
  FACTORY_AGY_MANIFEST_URL="file://${TMP_UPD}/manifest.json" \
  FACTORY_AGY_CURRENT="1.0.0" \
  FACTORY_OBSIDIAN_WIKI_UPSTREAM_SHA="0000000000000000000000000000000000000000" \
  FACTORY_BASE_IMAGE_UPSTREAM_DIGEST="$CUR_BASE_DIGEST" \
    check-updates.sh --markdown --exit-code
)" || UPD_RC=$?
assert_eq "$UPD_RC" "2" "check-updates.sh --exit-code returns 2 when updates are available"
assert_contains "$UPD_STALE_OUT" "UPDATE AVAILABLE" "check-updates.sh --markdown highlights UPDATE AVAILABLE"

# --- Test 13: HMAC signature rejects tampered, missing, or forged trailers.txt ---
TMP_HMAC="$(make_temp_dir)"
PROJ_HMAC="${TMP_HMAC}/proj"
OUTBOX_HMAC="${TMP_HMAC}/outbox"
mkdir -p "$OUTBOX_HMAC"
make_sample_project "$PROJ_HMAC"
(
  cd "$PROJ_HMAC"
  printf 'y\n' | plan-wo.sh hmac-case >/dev/null
  STUB_AGY_SCENARIO=happy run-wo.sh docs/work-orders/WO-001-hmac-case.md >/dev/null
)
HMAC_LOG_DIR="${PROJ_HMAC}/.worktrees/.logs/wo-001-hmac-case"
cp "${HMAC_LOG_DIR}/trailers.txt" "${TMP_HMAC}/trailers.orig"
cp "${HMAC_LOG_DIR}/trailers.txt.hmac" "${TMP_HMAC}/trailers.hmac.orig"

# 13a: Tampering with trailers.txt content is rejected
sed -i 's/^Factory-Attempts: .*/Factory-Attempts: 9/' "${HMAC_LOG_DIR}/trailers.txt"
if (cd "$PROJ_HMAC" && printf 'n\ny\nn\ny\n' | FACTORY_OUTBOX_DIR="$OUTBOX_HMAC" ship-wo.sh docs/work-orders/WO-001-hmac-case.md >/dev/null 2>&1); then
  fail "ship-wo.sh accepted tampered trailers.txt"
else
  pass "ship-wo.sh rejects tampered trailers.txt"
fi

# 13b: Missing trailers.txt.hmac is rejected
cp "${TMP_HMAC}/trailers.orig" "${HMAC_LOG_DIR}/trailers.txt"
rm -f "${HMAC_LOG_DIR}/trailers.txt.hmac"
if (cd "$PROJ_HMAC" && printf 'n\ny\nn\ny\n' | FACTORY_OUTBOX_DIR="$OUTBOX_HMAC" ship-wo.sh docs/work-orders/WO-001-hmac-case.md >/dev/null 2>&1); then
  fail "ship-wo.sh accepted trailers.txt without trailers.txt.hmac"
else
  pass "ship-wo.sh rejects missing trailers.txt.hmac"
fi

# 13c: Forged trailers.txt.hmac (wrong key) is rejected
printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n' > "${HMAC_LOG_DIR}/trailers.txt.hmac"
if (cd "$PROJ_HMAC" && printf 'n\ny\nn\ny\n' | FACTORY_OUTBOX_DIR="$OUTBOX_HMAC" ship-wo.sh docs/work-orders/WO-001-hmac-case.md >/dev/null 2>&1); then
  fail "ship-wo.sh accepted forged trailers.txt.hmac"
else
  pass "ship-wo.sh rejects forged trailers.txt.hmac"
fi

# 13d: Valid original trailers.txt + trailers.txt.hmac succeeds
cp "${TMP_HMAC}/trailers.hmac.orig" "${HMAC_LOG_DIR}/trailers.txt.hmac"
HMAC_SHIP_OUT=""
if HMAC_SHIP_OUT="$(cd "$PROJ_HMAC" && printf 'n\ny\nn\ny\n' | FACTORY_OUTBOX_DIR="$OUTBOX_HMAC" STUB_AGY_SCENARIO=happy ship-wo.sh docs/work-orders/WO-001-hmac-case.md 2>&1)"; then
  pass "ship-wo.sh succeeds with valid trailers.txt and trailers.txt.hmac"
  assert_contains "$HMAC_SHIP_OUT" "HMAC-Signature: VERIFIED (sha256:" "ship-wo.sh prints verified HMAC status"
else
  fail "ship-wo.sh rejected valid trailers.txt and trailers.txt.hmac"
fi

# --- Test 14: Auto-retry loop (--max-attempts / default 3) & hard-stop circuit breaker ---
# 14a: Default auto-retry succeeds when QA fails once then passes
TMP_AR1="$(make_temp_dir)"
PROJ_AR1="${TMP_AR1}/proj"
make_sample_project "$PROJ_AR1"
(
  cd "$PROJ_AR1"
  printf 'y\n' | plan-wo.sh auto-qa >/dev/null
  STUB_COUNTER_FILE="${TMP_AR1}/qa.count" STUB_AGY_SCENARIO=qa_fail_then_pass \
    run-wo.sh docs/work-orders/WO-001-auto-qa.md >/dev/null
)
assert_file_exists "${PROJ_AR1}/.worktrees/.logs/wo-001-auto-qa/qa.prev.log" "auto-retry rotates qa.prev.log"
assert_contains "$(cat "${PROJ_AR1}/.worktrees/.logs/wo-001-auto-qa/trailers.txt")" "Factory-Attempts: 2" "default auto-retry succeeds in 2 attempts"

# 14b: --max-attempts retries when verify.sh sensor fails once then passes
TMP_AR2="$(make_temp_dir)"
PROJ_AR2="${TMP_AR2}/proj"
make_sample_project "$PROJ_AR2"
cat <<'EOF' > "${PROJ_AR2}/scripts/verify.sh"
#!/usr/bin/env bash
set -euo pipefail
state_file="${VERIFY_STATE_FILE}"
n=0
if [[ -f "$state_file" ]]; then
  n="$(cat "$state_file")"
fi
n=$(( n + 1 ))
printf '%s\n' "$n" > "$state_file"
if (( n == 1 )); then
  echo "sensor failed on attempt 1" >&2
  exit 1
fi
echo "verify passed on attempt ${n}"
EOF
chmod +x "${PROJ_AR2}/scripts/verify.sh"
git -C "$PROJ_AR2" add scripts/verify.sh
git -C "$PROJ_AR2" commit -q -m "test: flaky-once verify sensor"
(
  cd "$PROJ_AR2"
  printf 'y\n' | plan-wo.sh auto-verify >/dev/null
  VERIFY_STATE_FILE="${TMP_AR2}/verify.count" STUB_AGY_SCENARIO=happy \
    run-wo.sh --max-attempts 2 docs/work-orders/WO-001-auto-verify.md >/dev/null
)
assert_file_exists "${PROJ_AR2}/.worktrees/.logs/wo-001-auto-verify/verify.prev.log" "auto-retry rotates verify.prev.log on sensor retry"
assert_contains "$(cat "${PROJ_AR2}/.worktrees/.logs/wo-001-auto-verify/trailers.txt")" "Factory-Attempts: 2" "verify auto-retry succeeds in 2 attempts"

# 14c: Circuit breaker stops after --max-attempts N on persistent retryable failure
TMP_CB="$(make_temp_dir)"
PROJ_CB="${TMP_CB}/proj"
make_sample_project "$PROJ_CB"
if (
  cd "$PROJ_CB"
  printf 'y\n' | plan-wo.sh cb-case >/dev/null
  STUB_AGY_SCENARIO=qa_fail run-wo.sh --max-attempts 2 docs/work-orders/WO-001-cb-case.md >/dev/null 2>&1
); then
  fail "circuit breaker unexpectedly succeeded on persistent qa_fail"
else
  pass "circuit breaker halts persistent qa_fail after max attempts"
fi
assert_eq "$(cat "${PROJ_CB}/.worktrees/.logs/wo-001-cb-case/attempts")" "2" "circuit breaker ran exactly 2 attempts"

# 14d: Hard stop on VERDICT: BLOCK aborts after 1 attempt even with --max-attempts 3
TMP_BLK="$(make_temp_dir)"
PROJ_BLK="${TMP_BLK}/proj"
make_sample_project "$PROJ_BLK"
if (
  cd "$PROJ_BLK"
  printf 'y\n' | plan-wo.sh block-case >/dev/null
  STUB_AGY_SCENARIO=review_block run-wo.sh --max-attempts 3 docs/work-orders/WO-001-block-case.md >/dev/null 2>&1
); then
  fail "run-wo.sh unexpectedly succeeded on review_block"
else
  pass "run-wo.sh halts on VERDICT: BLOCK"
fi
assert_eq "$(cat "${PROJ_BLK}/.worktrees/.logs/wo-001-block-case/attempts")" "1" "VERDICT: BLOCK does not retry (1 attempt)"

# 14e: Hard stop on BOUNDARY VIOLATION aborts after 1 attempt even with --max-attempts 3
TMP_BV="$(make_temp_dir)"
PROJ_BV="${TMP_BV}/proj"
make_sample_project "$PROJ_BV"
if (
  cd "$PROJ_BV"
  printf 'y\n' | plan-wo.sh bv-case >/dev/null
  STUB_AGY_SCENARIO=build_protected_commit run-wo.sh --max-attempts 3 docs/work-orders/WO-001-bv-case.md >/dev/null 2>&1
); then
  fail "run-wo.sh unexpectedly succeeded on build_protected_commit"
else
  pass "run-wo.sh halts on BOUNDARY VIOLATION"
fi
assert_eq "$(cat "${PROJ_BV}/.worktrees/.logs/wo-001-bv-case/attempts")" "1" "BOUNDARY VIOLATION does not retry (1 attempt)"

# --- Test 15: Review prompt receives verify.log and qa.log paths with expected contents ---
TMP_RVL="$(make_temp_dir)"
PROJ_RVL="${TMP_RVL}/proj"
make_sample_project "$PROJ_RVL"
(
  cd "$PROJ_RVL"
  printf 'y\n' | plan-wo.sh review-logs >/dev/null
  STUB_AGY_SCENARIO=review_verify_logs run-wo.sh docs/work-orders/WO-001-review-logs.md >/dev/null
)
assert_file_exists "${PROJ_RVL}/.worktrees/.logs/wo-001-review-logs/trailers.txt" "run-wo.sh passes verify.log and qa.log to review"

# --- Test 16: run-wo.sh pre-flight Work Order status check ---
TMP_STAT="$(make_temp_dir)"
PROJ_STAT="${TMP_STAT}/proj"
make_sample_project "$PROJ_STAT"

# 16a: Draft Work Order is rejected without creating a worktree
(
  cd "$PROJ_STAT"
  printf 'n\n' | plan-wo.sh draft-case >/dev/null
  git add docs/work-orders/WO-001-draft-case.md
  git commit -q -m "docs(wo): draft WO-001"
)
if (cd "$PROJ_STAT" && STUB_AGY_SCENARIO=happy run-wo.sh docs/work-orders/WO-001-draft-case.md >/dev/null 2>&1); then
  fail "run-wo.sh accepted Draft Work Order"
else
  pass "run-wo.sh rejects Draft Work Order"
fi
assert_dir_missing "${PROJ_STAT}/.worktrees/wo-001-draft-case" "Draft rejection skips worktree creation"

# 16b: Done Work Order is rejected without creating a worktree
(
  cd "$PROJ_STAT"
  sed -i -E 's/^(- \*\*Status:\*\*).*/\1 Done/' docs/work-orders/WO-001-draft-case.md
  git add docs/work-orders/WO-001-draft-case.md
  git commit -q -m "docs(wo): done WO-001"
)
if (cd "$PROJ_STAT" && STUB_AGY_SCENARIO=happy run-wo.sh docs/work-orders/WO-001-draft-case.md >/dev/null 2>&1); then
  fail "run-wo.sh accepted Done Work Order"
else
  pass "run-wo.sh rejects Done Work Order"
fi
assert_dir_missing "${PROJ_STAT}/.worktrees/wo-001-draft-case" "Done rejection skips worktree creation"

# 16c: In Progress Work Order is accepted and completes pipeline
(
  cd "$PROJ_STAT"
  sed -i -E 's/^(- \*\*Status:\*\*).*/\1 In Progress/' docs/work-orders/WO-001-draft-case.md
  git add docs/work-orders/WO-001-draft-case.md
  git commit -q -m "docs(wo): resume WO-001"
  STUB_AGY_SCENARIO=happy run-wo.sh docs/work-orders/WO-001-draft-case.md >/dev/null
)
assert_file_exists "${PROJ_STAT}/.worktrees/.logs/wo-001-draft-case/trailers.txt" "run-wo.sh accepts In Progress Work Order"

# --- Test 17: plan-wo.sh commits ADRs drafted during the planning session ---
# 17a: Approved plan commits newly drafted ADR alongside WO while leaving pre-existing WIP ADR untouched
TMP_ADR="$(make_temp_dir)"
PROJ_ADR="${TMP_ADR}/proj"
make_sample_project "$PROJ_ADR"
mkdir -p "${PROJ_ADR}/docs/adrs"
printf '# ADR-000: Unrelated WIP\n' > "${PROJ_ADR}/docs/adrs/ADR-000-unrelated-wip.md"
(
  cd "$PROJ_ADR"
  printf 'y\n' | STUB_AGY_SCENARIO=plan_with_adr plan-wo.sh adr-case >/dev/null
)
assert_contains "$(cat "${PROJ_ADR}/docs/work-orders/WO-001-adr-case.md")" "**Status:** Approved" "plan-wo.sh with ADR marked WO Approved"
COMMITTED_ADR_FILES="$(git -C "$PROJ_ADR" show --name-only --format= HEAD)"
assert_contains "$COMMITTED_ADR_FILES" "docs/work-orders/WO-001-adr-case.md" "plan-wo.sh commit includes WO file"
assert_contains "$COMMITTED_ADR_FILES" "docs/adrs/ADR-001-test-decision.md" "plan-wo.sh commit includes session ADR"
if grep -qxF "docs/adrs/ADR-000-unrelated-wip.md" <<< "$COMMITTED_ADR_FILES"; then
  fail "plan-wo.sh unexpectedly committed pre-existing untouched ADR"
else
  pass "plan-wo.sh left pre-existing untouched ADR out of commit"
fi

# 17b: Declining approval leaves drafted ADR untracked and WO in Draft
TMP_ADR2="$(make_temp_dir)"
PROJ_ADR2="${TMP_ADR2}/proj"
make_sample_project "$PROJ_ADR2"
(
  cd "$PROJ_ADR2"
  printf 'n\n' | STUB_AGY_SCENARIO=plan_with_adr plan-wo.sh adr-decline >/dev/null
)
assert_contains "$(cat "${PROJ_ADR2}/docs/work-orders/WO-001-adr-decline.md")" "**Status:** Draft" "declined plan-wo.sh leaves WO as Draft"
if git -C "$PROJ_ADR2" ls-files --error-unmatch docs/adrs/ADR-001-test-decision.md >/dev/null 2>&1; then
  fail "declined plan-wo.sh unexpectedly tracked ADR"
else
  pass "declined plan-wo.sh leaves drafted ADR untracked"
fi

# --- Test 18: Default AGY_FLAGS passes --dangerously-skip-permissions, and AGY_FLAGS="" suppresses it ---
TMP_FLAGS="$(make_temp_dir)"
PROJ_FLAGS="${TMP_FLAGS}/proj"
make_sample_project "$PROJ_FLAGS"

if (cd "$PROJ_FLAGS" && env -u AGY_FLAGS STUB_EXPECT_SKIP_PERMS=1 STUB_AGY_SCENARIO=happy lint-wiki.sh >/dev/null 2>&1); then
  pass "default headless stage passes --dangerously-skip-permissions"
else
  fail "default headless stage did not pass --dangerously-skip-permissions"
fi

if (cd "$PROJ_FLAGS" && AGY_FLAGS="" STUB_EXPECT_SKIP_PERMS=0 STUB_AGY_SCENARIO=happy lint-wiki.sh >/dev/null 2>&1); then
  pass "explicit AGY_FLAGS=\"\" suppresses --dangerously-skip-permissions"
else
  fail "explicit AGY_FLAGS=\"\" failed to suppress --dangerously-skip-permissions"
fi

# --- Test 19: Allowed dirty-worktree retries vs protected-path hard halts ---
# 19a: Unstaged deletion in allowed path retries, hands off build.prev.log, and succeeds on Attempt 2
TMP_DEL="$(make_temp_dir)"
PROJ_DEL="${TMP_DEL}/proj"
make_sample_project "$PROJ_DEL"
printf 'pub fn old() {}\n' > "${PROJ_DEL}/src/git.rs"
git -C "$PROJ_DEL" add src/git.rs
git -C "$PROJ_DEL" commit -q -m "feat(git): add src/git.rs"
(
  cd "$PROJ_DEL"
  printf 'y\n' | plan-wo.sh split-git >/dev/null
  STUB_COUNTER_FILE="${TMP_DEL}/build.count" STUB_AGY_SCENARIO=build_unstaged_deletion_then_clean \
    run-wo.sh --max-attempts 3 docs/work-orders/WO-001-split-git.md >/dev/null
)
DEL_LOG_DIR="${PROJ_DEL}/.worktrees/.logs/wo-001-split-git"
DEL_WT="${PROJ_DEL}/.worktrees/wo-001-split-git"
assert_file_exists "${DEL_LOG_DIR}/build.prev.log" "allowed dirty-tree retry rotates build.prev.log"
assert_contains "$(cat "${DEL_LOG_DIR}/build.prev.log")" "D src/git.rs" "build.prev.log records unstaged deletion path"
assert_file_exists "${DEL_LOG_DIR}/trailers.txt" "allowed dirty-tree retry writes trailers.txt on success"
assert_file_exists "${DEL_LOG_DIR}/trailers.txt.hmac" "allowed dirty-tree retry writes trailers.txt.hmac on success"
assert_contains "$(cat "${DEL_LOG_DIR}/trailers.txt")" "Factory-Attempts: 2" "allowed unstaged deletion succeeds in 2 attempts"
assert_eq "$(git -C "$DEL_WT" status --porcelain)" "" "worktree is completely clean after retry commit"
if [[ ! -e "${DEL_WT}/src/git.rs" ]]; then
  pass "superseded src/git.rs was removed on retry"
else
  fail "superseded src/git.rs still exists in worktree"
fi
assert_file_exists "${DEL_WT}/src/git/mod.rs" "refactored src/git/mod.rs exists in worktree"

# 19b: Persistent allowed dirty worktree stops at FACTORY_MAX_ATTEMPTS without writing trailers
TMP_DIRTY_CB="$(make_temp_dir)"
PROJ_DIRTY_CB="${TMP_DIRTY_CB}/proj"
make_sample_project "$PROJ_DIRTY_CB"
if (
  cd "$PROJ_DIRTY_CB"
  printf 'y\n' | plan-wo.sh dirty-cb >/dev/null
  STUB_AGY_SCENARIO=build_dirty run-wo.sh --max-attempts 2 docs/work-orders/WO-001-dirty-cb.md >/dev/null 2>&1
); then
  fail "run-wo.sh unexpectedly succeeded on persistent build_dirty"
else
  pass "run-wo.sh halts persistent build_dirty after --max-attempts 2"
fi
DIRTY_CB_LOG_DIR="${PROJ_DIRTY_CB}/.worktrees/.logs/wo-001-dirty-cb"
assert_eq "$(cat "${DIRTY_CB_LOG_DIR}/attempts")" "2" "persistent allowed dirty worktree ran exactly 2 attempts"
assert_file_exists "${DIRTY_CB_LOG_DIR}/build.prev.log" "persistent allowed dirty worktree rotated build.prev.log"
assert_contains "$(cat "${DIRTY_CB_LOG_DIR}/build.prev.log")" "?? src/untracked.txt" "build.prev.log records untracked allowed file"
if [[ ! -e "${DIRTY_CB_LOG_DIR}/trailers.txt" && ! -e "${DIRTY_CB_LOG_DIR}/trailers.txt.hmac" ]]; then
  pass "persistent allowed dirty worktree leaves no trailers.txt or trailers.txt.hmac"
else
  fail "trailers.txt or trailers.txt.hmac written on failed dirty worktree run"
fi

# 19c: Dirty protected path (even alongside allowed dirty file) halts immediately on Attempt 1
TMP_PDIRTY="$(make_temp_dir)"
PROJ_PDIRTY="${TMP_PDIRTY}/proj"
make_sample_project "$PROJ_PDIRTY"
if (
  cd "$PROJ_PDIRTY"
  printf 'y\n' | plan-wo.sh pdirty >/dev/null
  STUB_AGY_SCENARIO=build_protected_dirty run-wo.sh --max-attempts 3 docs/work-orders/WO-001-pdirty.md >/dev/null 2>&1
); then
  fail "run-wo.sh unexpectedly succeeded on build_protected_dirty"
else
  pass "run-wo.sh halts on uncommitted protected path modification"
fi
PDIRTY_LOG_DIR="${PROJ_PDIRTY}/.worktrees/.logs/wo-001-pdirty"
assert_eq "$(cat "${PDIRTY_LOG_DIR}/attempts")" "1" "uncommitted protected path modification does not retry (1 attempt)"
if [[ ! -e "${PDIRTY_LOG_DIR}/trailers.txt" && ! -e "${PDIRTY_LOG_DIR}/trailers.txt.hmac" ]]; then
  pass "uncommitted protected path failure leaves no trailers.txt or trailers.txt.hmac"
else
  fail "trailers.txt or trailers.txt.hmac written on protected dirty failure"
fi

# 19d: Untracked file under FACTORY_EXTRA_PROTECTED_PATHS halts immediately on Attempt 1
TMP_EPDIRTY="$(make_temp_dir)"
PROJ_EPDIRTY="${TMP_EPDIRTY}/proj"
make_sample_project "$PROJ_EPDIRTY"
if (
  cd "$PROJ_EPDIRTY"
  printf 'y\n' | plan-wo.sh epdirty >/dev/null
  FACTORY_EXTRA_PROTECTED_PATHS="config/secret.env" STUB_AGY_SCENARIO=build_extra_protected_untracked \
    run-wo.sh --max-attempts 3 docs/work-orders/WO-001-epdirty.md >/dev/null 2>&1
); then
  fail "run-wo.sh unexpectedly succeeded on build_extra_protected_untracked"
else
  pass "run-wo.sh halts on untracked file under FACTORY_EXTRA_PROTECTED_PATHS"
fi
EPDIRTY_LOG_DIR="${PROJ_EPDIRTY}/.worktrees/.logs/wo-001-epdirty"
assert_eq "$(cat "${EPDIRTY_LOG_DIR}/attempts")" "1" "untracked FACTORY_EXTRA_PROTECTED_PATHS file does not retry (1 attempt)"
if [[ ! -e "${EPDIRTY_LOG_DIR}/trailers.txt" && ! -e "${EPDIRTY_LOG_DIR}/trailers.txt.hmac" ]]; then
  pass "untracked FACTORY_EXTRA_PROTECTED_PATHS failure leaves no trailers.txt or trailers.txt.hmac"
else
  fail "trailers.txt or trailers.txt.hmac written on extra-protected failure"
fi

# --- Test 20: git-flow / develop integration branch support & branch guards ---
# 20a: End-to-end plan -> run -> ship on develop with DEFAULT_BRANCH unset
TMP_DEV="$(make_temp_dir)"
PROJ_DEV="${TMP_DEV}/proj"
OUTBOX_DEV="${TMP_DEV}/outbox"
mkdir -p "$OUTBOX_DEV"
make_sample_project "$PROJ_DEV"
MAIN_DEV_SHA="$(git -C "$PROJ_DEV" rev-parse main)"
git -C "$PROJ_DEV" checkout -q -b develop
(
  cd "$PROJ_DEV"
  env -u DEFAULT_BRANCH bash -c "printf 'y\n' | plan-wo.sh dev-flow >/dev/null"
  env -u DEFAULT_BRANCH STUB_AGY_SCENARIO=review_verify_develop_base run-wo.sh docs/work-orders/WO-001-dev-flow.md >/dev/null
)
DEV_TRAILERS="${PROJ_DEV}/.worktrees/.logs/wo-001-dev-flow/trailers.txt"
assert_contains "$(cat "$DEV_TRAILERS")" "Base-Branch: develop" "run-wo.sh records Base-Branch: develop in trailers.txt"
(
  cd "$PROJ_DEV"
  printf 'n\ny\nn\ny\n' | env -u DEFAULT_BRANCH FACTORY_OUTBOX_DIR="$OUTBOX_DEV" STUB_AGY_SCENARIO=happy \
    ship-wo.sh docs/work-orders/WO-001-dev-flow.md >/dev/null
)
assert_contains "$(cat "${PROJ_DEV}/docs/work-orders/WO-001-dev-flow.md")" "**Status:** Done" "ship-wo.sh on develop marks WO Done"
assert_eq "$(git -C "$PROJ_DEV" rev-parse main)" "$MAIN_DEV_SHA" "ship-wo.sh on develop leaves main untouched"
assert_file_exists "${OUTBOX_DEV}/wo-001-dev-flow.bundle" "ship-wo.sh on develop exports bundle"
DEV_BUNDLE_HEADS="$(git bundle list-heads "${OUTBOX_DEV}/wo-001-dev-flow.bundle")"
assert_contains "$DEV_BUNDLE_HEADS" "refs/heads/develop" "develop bundle contains refs/heads/develop"
if grep -q "refs/heads/main" <<< "$DEV_BUNDLE_HEADS"; then
  fail "develop bundle unexpectedly contains refs/heads/main"
else
  pass "develop bundle omits refs/heads/main"
fi

# 20b: Branch mismatch refusal protects main, and --allow-branch-mismatch overrides explicitly
TMP_MIS="$(make_temp_dir)"
PROJ_MIS="${TMP_MIS}/proj"
OUTBOX_MIS="${TMP_MIS}/outbox"
mkdir -p "$OUTBOX_MIS"
make_sample_project "$PROJ_MIS"
MAIN_MIS_SHA="$(git -C "$PROJ_MIS" rev-parse main)"
git -C "$PROJ_MIS" checkout -q -b develop
(
  cd "$PROJ_MIS"
  env -u DEFAULT_BRANCH bash -c "printf 'y\n' | plan-wo.sh mis-flow >/dev/null"
  env -u DEFAULT_BRANCH STUB_AGY_SCENARIO=happy run-wo.sh docs/work-orders/WO-001-mis-flow.md >/dev/null
)
git -C "$PROJ_MIS" checkout -q main
if (cd "$PROJ_MIS" && printf 'n\ny\nn\ny\n' | env -u DEFAULT_BRANCH FACTORY_OUTBOX_DIR="$OUTBOX_MIS" STUB_AGY_SCENARIO=happy ship-wo.sh docs/work-orders/WO-001-mis-flow.md >/dev/null 2>&1); then
  fail "ship-wo.sh allowed shipping develop-verified WO onto main without override"
else
  pass "ship-wo.sh refuses shipping develop-verified WO onto main"
fi
assert_eq "$(git -C "$PROJ_MIS" rev-parse main)" "$MAIN_MIS_SHA" "refused mismatch leaves main unchanged"
if [[ -d "${PROJ_MIS}/.worktrees/wo-001-mis-flow" ]]; then
  pass "refused mismatch preserves worktree"
else
  fail "refused mismatch removed worktree"
fi
assert_file_exists "${PROJ_MIS}/.worktrees/.logs/wo-001-mis-flow/trailers.txt" "refused mismatch preserves trailers.txt"
(
  cd "$PROJ_MIS"
  printf 'n\ny\nn\ny\n' | env -u DEFAULT_BRANCH FACTORY_OUTBOX_DIR="$OUTBOX_MIS" STUB_AGY_SCENARIO=happy \
    ship-wo.sh --allow-branch-mismatch docs/work-orders/WO-001-mis-flow.md >/dev/null
)
assert_contains "$(cat "${PROJ_MIS}/docs/work-orders/WO-001-mis-flow.md")" "**Status:** Done" "ship-wo.sh --allow-branch-mismatch allows intentional cross-branch ship"

# 20c: Legacy trailers.txt without Base-Branch falls back to worktree origin/HEAD
TMP_LEG="$(make_temp_dir)"
PROJ_LEG="${TMP_LEG}/proj"
OUTBOX_LEG="${TMP_LEG}/outbox"
mkdir -p "$OUTBOX_LEG"
make_sample_project "$PROJ_LEG"
git -C "$PROJ_LEG" checkout -q -b develop
(
  cd "$PROJ_LEG"
  env -u DEFAULT_BRANCH bash -c "printf 'y\n' | plan-wo.sh legacy-dev >/dev/null"
  env -u DEFAULT_BRANCH STUB_AGY_SCENARIO=happy run-wo.sh docs/work-orders/WO-001-legacy-dev.md >/dev/null
)
LEG_TRAILERS="${PROJ_LEG}/.worktrees/.logs/wo-001-legacy-dev/trailers.txt"
sed -i '/^Base-Branch:/d' "$LEG_TRAILERS"
(
  # shellcheck source=lib/common.sh
  source "${ENGINE_ROOT}/lib/common.sh"
  factory_sign_file_hmac "$LEG_TRAILERS" "${LEG_TRAILERS}.hmac"
)
git -C "$PROJ_LEG" checkout -q main
if (cd "$PROJ_LEG" && printf 'n\ny\nn\ny\n' | env -u DEFAULT_BRANCH FACTORY_OUTBOX_DIR="$OUTBOX_LEG" STUB_AGY_SCENARIO=happy ship-wo.sh docs/work-orders/WO-001-legacy-dev.md >/dev/null 2>&1); then
  fail "ship-wo.sh allowed shipping legacy develop WO onto main"
else
  pass "ship-wo.sh legacy origin/HEAD fallback refuses main for develop WO"
fi
git -C "$PROJ_LEG" checkout -q develop
(
  cd "$PROJ_LEG"
  printf 'n\ny\nn\ny\n' | env -u DEFAULT_BRANCH FACTORY_OUTBOX_DIR="$OUTBOX_LEG" STUB_AGY_SCENARIO=happy \
    ship-wo.sh docs/work-orders/WO-001-legacy-dev.md >/dev/null
)
assert_contains "$(cat "${PROJ_LEG}/docs/work-orders/WO-001-legacy-dev.md")" "**Status:** Done" "ship-wo.sh ships legacy develop WO on develop without re-running run-wo.sh"

# 20d: Explicit DEFAULT_BRANCH pin, detached HEAD, and self-branch guards
TMP_GRD="$(make_temp_dir)"
PROJ_GRD="${TMP_GRD}/proj"
OUTBOX_GRD="${TMP_GRD}/outbox"
mkdir -p "$OUTBOX_GRD"
make_sample_project "$PROJ_GRD"
git -C "$PROJ_GRD" checkout -q -b develop
(
  cd "$PROJ_GRD"
  env -u DEFAULT_BRANCH bash -c "printf 'y\n' | plan-wo.sh guard-dev >/dev/null"
  env -u DEFAULT_BRANCH STUB_AGY_SCENARIO=happy run-wo.sh docs/work-orders/WO-001-guard-dev.md >/dev/null
)
git -C "$PROJ_GRD" checkout -q main
if (cd "$PROJ_GRD" && printf 'n\ny\nn\ny\n' | DEFAULT_BRANCH=develop FACTORY_OUTBOX_DIR="$OUTBOX_GRD" STUB_AGY_SCENARIO=happy ship-wo.sh --allow-branch-mismatch docs/work-orders/WO-001-guard-dev.md >/dev/null 2>&1); then
  fail "ship-wo.sh ignored explicit DEFAULT_BRANCH=develop pin when on main"
else
  pass "ship-wo.sh enforces explicit DEFAULT_BRANCH=develop pin"
fi
git -C "$PROJ_GRD" checkout -q --detach HEAD
if (cd "$PROJ_GRD" && printf 'n\ny\nn\ny\n' | env -u DEFAULT_BRANCH FACTORY_OUTBOX_DIR="$OUTBOX_GRD" STUB_AGY_SCENARIO=happy ship-wo.sh docs/work-orders/WO-001-guard-dev.md >/dev/null 2>&1); then
  fail "ship-wo.sh allowed shipping from detached HEAD"
else
  pass "ship-wo.sh refuses detached HEAD"
fi
git -C "$PROJ_GRD" checkout -q feat/wo-001-guard-dev
if (cd "$PROJ_GRD" && printf 'n\ny\nn\ny\n' | env -u DEFAULT_BRANCH FACTORY_OUTBOX_DIR="$OUTBOX_GRD" STUB_AGY_SCENARIO=happy ship-wo.sh docs/work-orders/WO-001-guard-dev.md >/dev/null 2>&1); then
  fail "ship-wo.sh allowed shipping feat/wo-001-guard-dev into itself"
else
  pass "ship-wo.sh refuses shipping feature branch into itself"
fi

# --- Test 21: Stage checkpointing & auto-resume (QA/Review interruptions & fail-fast guard) ---
# 21a: QA timeout preserves in-scope draft, writes stage.state, re-run skips build and ships cleanly
TMP_21A="$(make_temp_dir)"
PROJ_21A="${TMP_21A}/proj"
OUTBOX_21A="${TMP_21A}/outbox"
mkdir -p "$OUTBOX_21A"
make_sample_project "$PROJ_21A"
(
  cd "$PROJ_21A"
  printf 'y\n' | plan-wo.sh qa-resume >/dev/null
  STUB_BUILD_COUNTER_FILE="${TMP_21A}/build.count" \
  FACTORY_STAGE_TIMEOUT=2s FACTORY_STAGE_KILL_GRACE=1s \
  STUB_AGY_SCENARIO=qa_timeout_with_draft \
    run-wo.sh docs/work-orders/WO-001-qa-resume.md >/dev/null 2>&1 || true
)
S21A_LOG="${PROJ_21A}/.worktrees/.logs/wo-001-qa-resume"
S21A_WT="${PROJ_21A}/.worktrees/wo-001-qa-resume"
assert_file_exists "${S21A_WT}/tests/acceptance/wo001_draft.sh" "QA timeout preserves in-scope draft file"
assert_file_exists "${S21A_LOG}/stage.state" "QA timeout writes stage.state checkpoint"
assert_contains "$(cat "${S21A_LOG}/stage.state")" "RESUME_STAGE=qa" "stage.state records RESUME_STAGE=qa"
assert_eq "$(cat "${TMP_21A}/build.count")" "1" "initial run executed build once"
(
  cd "$PROJ_21A"
  STUB_BUILD_COUNTER_FILE="${TMP_21A}/build.count" \
  STUB_AGY_SCENARIO=qa_resume_finish_draft \
    run-wo.sh docs/work-orders/WO-001-qa-resume.md >/dev/null
)
assert_eq "$(cat "${TMP_21A}/build.count")" "1" "resumed QA run skipped build stage"
assert_file_exists "${S21A_LOG}/trailers.txt" "resumed QA run wrote trailers.txt"
assert_file_exists "${S21A_LOG}/trailers.txt.hmac" "resumed QA run wrote trailers.txt.hmac"
if [[ ! -e "${S21A_LOG}/stage.state" ]]; then
  pass "successful resumed run cleared stage.state"
else
  fail "stage.state remained after successful resumed run"
fi
(
  cd "$PROJ_21A"
  printf 'n\ny\nn\ny\n' | FACTORY_OUTBOX_DIR="$OUTBOX_21A" STUB_AGY_SCENARIO=happy \
    ship-wo.sh docs/work-orders/WO-001-qa-resume.md >/dev/null
)
assert_contains "$(cat "${PROJ_21A}/docs/work-orders/WO-001-qa-resume.md")" "**Status:** Done" "ship-wo.sh ships QA-resumed WO cleanly"

# 21b: Resumed QA returning FAIL rolls back preserved draft, clears stage.state, and retries Build cleanly
TMP_21B="$(make_temp_dir)"
PROJ_21B="${TMP_21B}/proj"
make_sample_project "$PROJ_21B"
(
  cd "$PROJ_21B"
  printf 'y\n' | plan-wo.sh qa-resume-fail >/dev/null
  STUB_BUILD_COUNTER_FILE="${TMP_21B}/build.count" \
  FACTORY_STAGE_TIMEOUT=2s FACTORY_STAGE_KILL_GRACE=1s \
  STUB_AGY_SCENARIO=qa_timeout_with_draft \
    run-wo.sh docs/work-orders/WO-001-qa-resume-fail.md >/dev/null 2>&1 || true
)
(
  cd "$PROJ_21B"
  STUB_BUILD_COUNTER_FILE="${TMP_21B}/build.count" \
  STUB_COUNTER_FILE="${TMP_21B}/qa.resume.count" \
  STUB_AGY_SCENARIO=qa_resume_fail_then_pass \
    run-wo.sh docs/work-orders/WO-001-qa-resume-fail.md >/dev/null
)
assert_eq "$(cat "${TMP_21B}/build.count")" "2" "resumed QA FAIL rolled back draft and retried Build cleanly"
assert_file_exists "${PROJ_21B}/.worktrees/.logs/wo-001-qa-resume-fail/trailers.txt" "retried pipeline succeeded after resumed QA FAIL"
if [[ ! -e "${PROJ_21B}/.worktrees/.logs/wo-001-qa-resume-fail/stage.state" ]]; then
  pass "stage.state cleared after resumed QA FAIL retry passed"
else
  fail "stage.state remained after resumed QA FAIL retry passed"
fi

# 21c: QA PASS with uncommitted files checkpoints RESUME_STAGE=qa / qa_uncommitted and resumes cleanly
TMP_21C="$(make_temp_dir)"
PROJ_21C="${TMP_21C}/proj"
make_sample_project "$PROJ_21C"
if (
  cd "$PROJ_21C"
  printf 'y\n' | plan-wo.sh qa-uncommitted >/dev/null
  STUB_BUILD_COUNTER_FILE="${TMP_21C}/build.count" \
  FACTORY_MAX_ATTEMPTS=1 STUB_AGY_SCENARIO=qa_pass_uncommitted \
    run-wo.sh docs/work-orders/WO-001-qa-uncommitted.md >/dev/null 2>&1
); then
  fail "run-wo.sh unexpectedly succeeded with uncommitted QA files"
else
  pass "run-wo.sh halts when QA passes with uncommitted files"
fi
S21C_LOG="${PROJ_21C}/.worktrees/.logs/wo-001-qa-uncommitted"
assert_contains "$(cat "${S21C_LOG}/stage.state")" "RESUME_STAGE=qa" "qa_uncommitted sets RESUME_STAGE=qa"
assert_contains "$(cat "${S21C_LOG}/stage.state")" "RESUME_REASON=qa_uncommitted" "qa_uncommitted sets RESUME_REASON=qa_uncommitted"
(
  cd "$PROJ_21C"
  STUB_BUILD_COUNTER_FILE="${TMP_21C}/build.count" \
  STUB_AGY_SCENARIO=qa_resume_finish_draft \
    run-wo.sh docs/work-orders/WO-001-qa-uncommitted.md >/dev/null
)
assert_eq "$(cat "${TMP_21C}/build.count")" "1" "qa_uncommitted resume skipped build stage"
assert_file_exists "${S21C_LOG}/trailers.txt" "qa_uncommitted resume succeeded and wrote trailers.txt"

# 21d: Review timeout checkpoints RESUME_STAGE=review and re-run skips BOTH Build and QA
TMP_21D="$(make_temp_dir)"
PROJ_21D="${TMP_21D}/proj"
make_sample_project "$PROJ_21D"
(
  cd "$PROJ_21D"
  printf 'y\n' | plan-wo.sh review-resume >/dev/null
  STUB_BUILD_COUNTER_FILE="${TMP_21D}/build.count" \
  STUB_QA_COUNTER_FILE="${TMP_21D}/qa.count" \
  FACTORY_STAGE_TIMEOUT=2s FACTORY_STAGE_KILL_GRACE=1s \
  STUB_AGY_SCENARIO=review_hang \
    run-wo.sh docs/work-orders/WO-001-review-resume.md >/dev/null 2>&1 || true
)
S21D_LOG="${PROJ_21D}/.worktrees/.logs/wo-001-review-resume"
assert_contains "$(cat "${S21D_LOG}/stage.state")" "RESUME_STAGE=review" "review timeout sets RESUME_STAGE=review"
(
  cd "$PROJ_21D"
  STUB_BUILD_COUNTER_FILE="${TMP_21D}/build.count" \
  STUB_QA_COUNTER_FILE="${TMP_21D}/qa.count" \
  STUB_AGY_SCENARIO=happy \
    run-wo.sh docs/work-orders/WO-001-review-resume.md >/dev/null
)
assert_eq "$(cat "${TMP_21D}/build.count")" "1" "resumed review skipped build stage"
assert_eq "$(cat "${TMP_21D}/qa.count")" "1" "resumed review skipped QA stage"
assert_contains "$(cat "${S21D_LOG}/trailers.txt")" "Verify-Sensor: PASS" "resumed review trailers preserve Verify-Sensor: PASS"
assert_contains "$(cat "${S21D_LOG}/trailers.txt")" "QA-Verdict: PASS" "resumed review trailers preserve QA-Verdict: PASS"
if [[ ! -e "${S21D_LOG}/stage.state" ]]; then
  pass "resumed review cleared stage.state"
else
  fail "stage.state remained after resumed review"
fi

# 21e: Pre-build protected-path fail-fast guard stops before invoking /factory-build
TMP_21E="$(make_temp_dir)"
PROJ_21E="${TMP_21E}/proj"
make_sample_project "$PROJ_21E"
(
  cd "$PROJ_21E"
  printf 'y\n' | plan-wo.sh prebuild-guard >/dev/null
  FAIL_VERIFY=1 FACTORY_MAX_ATTEMPTS=1 STUB_AGY_SCENARIO=happy \
    run-wo.sh docs/work-orders/WO-001-prebuild-guard.md >/dev/null 2>&1 || true
)
mkdir -p "${PROJ_21E}/.worktrees/wo-001-prebuild-guard/tests/acceptance"
printf '# stray protected file\n' > "${PROJ_21E}/.worktrees/wo-001-prebuild-guard/tests/acceptance/stray.sh"
if (
  cd "$PROJ_21E"
  STUB_BUILD_COUNTER_FILE="${TMP_21E}/build.count" \
  STUB_AGY_SCENARIO=happy \
    run-wo.sh docs/work-orders/WO-001-prebuild-guard.md >/dev/null 2>&1
); then
  fail "run-wo.sh ran build despite pre-existing dirty protected path"
else
  pass "run-wo.sh fails fast on pre-existing dirty protected path without stage.state"
fi
if [[ ! -e "${TMP_21E}/build.count" ]]; then
  pass "pre-build fail-fast guard did not invoke /factory-build"
else
  fail "pre-build fail-fast guard unexpectedly invoked /factory-build"
fi

# --- Test 22: seed-wiki.sh (brownfield wiki seeding & scope guards) ---
if seed-wiki.sh --help >/dev/null 2>&1; then
  pass "seed-wiki.sh --help exits 0"
else
  fail "seed-wiki.sh --help failed"
fi

TMP_SEED="$(make_temp_dir)"
PROJ_SEED="${TMP_SEED}/proj"
make_sample_project "$PROJ_SEED"
printf 'export const app = 1;\n' > "${PROJ_SEED}/src/app.js"
git -C "$PROJ_SEED" add src/app.js
git -C "$PROJ_SEED" commit -q -m "feat: add sample app"
SEED_PRE_SHA="$(git -C "$PROJ_SEED" rev-parse HEAD)"

if (cd "$PROJ_SEED" && STUB_AGY_SCENARIO=wiki_seed seed-wiki.sh src/app.js >/dev/null 2>&1); then
  pass "seed-wiki.sh succeeds with valid focus path"
else
  fail "seed-wiki.sh failed on happy path"
fi
assert_file_exists "${PROJ_SEED}/docs/wiki/overview.md" "seed-wiki.sh created docs/wiki/overview.md"
assert_file_exists "${PROJ_SEED}/docs/wiki/modules/app.md" "seed-wiki.sh created docs/wiki/modules/app.md"
assert_contains "$(cat "${PROJ_SEED}/docs/wiki/index.md")" "[[overview]]" "seed-wiki.sh updated docs/wiki/index.md"
assert_contains "$(cat "${PROJ_SEED}/docs/wiki/log.md")" "SEED" "seed-wiki.sh appended SEED entry to docs/wiki/log.md"
assert_eq "$(git -C "$PROJ_SEED" rev-parse HEAD)" "$SEED_PRE_SHA" "seed-wiki.sh leaves edits unstaged without committing"

if (cd "$PROJ_SEED" && STUB_AGY_SCENARIO=wiki_seed seed-wiki.sh >/dev/null 2>&1); then
  fail "seed-wiki.sh ran on dirty working tree"
else
  pass "seed-wiki.sh rejects dirty working tree"
fi

git -C "$PROJ_SEED" checkout -- docs/wiki
git -C "$PROJ_SEED" clean -fd -- docs/wiki

if (cd "$PROJ_SEED" && STUB_AGY_SCENARIO=wiki_seed seed-wiki.sh ../outside.txt >/dev/null 2>&1); then
  fail "seed-wiki.sh accepted focus path outside repo"
else
  pass "seed-wiki.sh rejects focus path outside repo"
fi

if (cd "$PROJ_SEED" && STUB_AGY_SCENARIO=wiki_violation seed-wiki.sh >/dev/null 2>&1); then
  fail "seed-wiki.sh failed to catch mutation outside docs/wiki"
else
  pass "seed-wiki.sh catches mutation outside docs/wiki"
fi

# --- Test 23: Stage heartbeat telemetry on stderr without polluting stage logs ---
TMP_HB="$(make_temp_dir)"
PROJ_HB="${TMP_HB}/proj"
HB_ERR="${TMP_HB}/hb.err"
make_sample_project "$PROJ_HB"
(
  cd "$PROJ_HB"
  printf 'y\n' | plan-wo.sh hb-case >/dev/null
  FACTORY_HEARTBEAT_INTERVAL=1 STUB_AGY_SCENARIO=build_slow_ok \
    run-wo.sh docs/work-orders/WO-001-hb-case.md >/dev/null 2>"$HB_ERR"
)
HB_LOG_DIR="${PROJ_HB}/.worktrees/.logs/wo-001-hb-case"
assert_contains "$(cat "$HB_ERR")" "[factory-build " "heartbeat emits [factory-build ...] status line on stderr"
assert_contains "$(cat "$HB_ERR")" "worktree:" "heartbeat includes worktree activity summary"
if grep -qF "[factory-build " "${HB_LOG_DIR}/build.log" "${HB_LOG_DIR}/qa.log" "${HB_LOG_DIR}/review.log"; then
  fail "heartbeat leaked into stage log files"
else
  pass "heartbeat does not pollute stage log files"
fi
assert_contains "$(cat "${HB_LOG_DIR}/trailers.txt")" "QA-Verdict: PASS" "heartbeat run preserved clean QA verdict"
assert_contains "$(cat "${HB_LOG_DIR}/trailers.txt")" "Review-Verdict: APPROVE" "heartbeat run preserved clean Review verdict"

HB_OFF_ERR="${TMP_HB}/hb-off.err"
git -C "$PROJ_HB" branch -D feat/wo-001-hb-case >/dev/null
(
  cd "$PROJ_HB"
  FACTORY_HEARTBEAT_INTERVAL=0 STUB_AGY_SCENARIO=build_slow_ok \
    run-wo.sh --fresh docs/work-orders/WO-001-hb-case.md >/dev/null 2>"$HB_OFF_ERR"
)
if grep -qF "[factory-build " "$HB_OFF_ERR"; then
  fail "FACTORY_HEARTBEAT_INTERVAL=0 failed to suppress heartbeat lines"
else
  pass "FACTORY_HEARTBEAT_INTERVAL=0 suppresses heartbeat lines"
fi

finish_tests "test-pipeline"
