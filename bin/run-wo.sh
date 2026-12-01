#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: run-wo.sh <path-to-work-order>"
  echo "Example: run-wo.sh docs/work-orders/WO-001-csv-export.md"
  exit 1
fi

WO_FILE="$1"
if [[ ! -f "$WO_FILE" ]]; then
  echo "Error: Work Order not found: ${WO_FILE}" >&2
  exit 1
fi

# Default models per role (run `agy models` to verify exact IDs for your plan).
# Override per run via environment variables, e.g.:
#   REVIEW_MODEL="claude-opus-5-5-medium" ./scripts/run-wo.sh docs/work-orders/WO-001-csv-export.md
BUILD_MODEL="${BUILD_MODEL:-gemini-pro-orchestrator-neon}"
QA_MODEL="${QA_MODEL:-gemini-4-hydrogen-high}"
REVIEW_MODEL="${REVIEW_MODEL:-claude-sonnet-5-5-medium}"
WIKI_DIR="${WIKI_DIR:-docs/wiki}"
FACTORY_HOME="${FACTORY_HOME:-/opt/factory}"
HOOKS_DIR="${FACTORY_HOOKS_DIR:-${FACTORY_HOME}/githooks}"

# Optional extra flags for headless runs inside a locked-down Devcontainer, e.g.:
#   AGY_FLAGS="--dangerously-skip-permissions" ./scripts/run-wo.sh ...
AGY_FLAGS="${AGY_FLAGS:-}"

REPO_ROOT="$(git rev-parse --show-toplevel)"
WO_SLUG="$(basename "$WO_FILE" .md | tr '[:upper:]' '[:lower:]')"
BRANCH_NAME="feat/${WO_SLUG}"
WORKTREE_DIR="${REPO_ROOT}/.worktrees/${WO_SLUG}"
LOG_DIR="${REPO_ROOT}/.worktrees/.logs/${WO_SLUG}"

# Portability boundary: swap these two functions to change coding harness
validate_models() {
  local available
  available="$(agy models | awk '{print $1}')"
  for model in "$BUILD_MODEL" "$QA_MODEL" "$REVIEW_MODEL"; do
    if ! grep -qxF "$model" <<< "$available"; then
      echo "Error: Model '${model}' was not found in 'agy models'." >&2
      echo "Run 'agy models' to see available IDs." >&2
      exit 1
    fi
  done
}

run_agent() {
  local model="$1"
  local prompt="$2"
  # shellcheck disable=SC2086
  agy --model "$model" $AGY_FLAGS -p "$prompt"
}

validate_models

echo "=== [Setup] Ensuring hooks and isolated worktree: ${WORKTREE_DIR} (${BRANCH_NAME}) ==="
git config core.hooksPath "$HOOKS_DIR"
mkdir -p "${REPO_ROOT}/.worktrees" "$LOG_DIR"
if [[ ! -d "$WORKTREE_DIR" ]]; then
  if git show-ref --verify --quiet "refs/heads/${BRANCH_NAME}"; then
    git worktree add "$WORKTREE_DIR" "$BRANCH_NAME"
  else
    git worktree add "$WORKTREE_DIR" -b "$BRANCH_NAME"
  fi
fi

(
  cd "$WORKTREE_DIR"

  if [[ ! -f "$WO_FILE" ]]; then
    echo "Error: ${WO_FILE} is not present in ${WORKTREE_DIR}." >&2
    echo "Commit the approved Work Order before running this script so the worktree can see it." >&2
    exit 1
  fi

  ATTEMPT_FILE="${LOG_DIR}/attempts"
  ATTEMPTS=$(( $(cat "$ATTEMPT_FILE" 2>/dev/null || echo 0) + 1 ))
  echo "$ATTEMPTS" > "$ATTEMPT_FILE"

  PIPELINE_START="$(date +%s)"
  PRE_BUILD_SHA="$(git rev-parse HEAD)"

  echo "=== [1/4] BUILD (Attempt: ${ATTEMPTS} | Model: ${BUILD_MODEL}) ==="
  T0="$(date +%s)"
  BUILD_PROMPT="Consult ${WIKI_DIR}/index.md for relevant project context first, then follow ${FACTORY_HOME}/skills/factory-build/SKILL.md for ${WO_FILE}. Do not ask follow-up questions."
  if (( ATTEMPTS > 1 )); then
    rm -f "${LOG_DIR}/qa.prev.log" "${LOG_DIR}/review.prev.log"
    if [[ -f "${LOG_DIR}/qa.log" ]]; then
      mv "${LOG_DIR}/qa.log" "${LOG_DIR}/qa.prev.log"
    fi
    if [[ -f "${LOG_DIR}/review.log" ]]; then
      mv "${LOG_DIR}/review.log" "${LOG_DIR}/review.prev.log"
    fi
    EXTRA_CONTEXT=""
    if [[ -f "${LOG_DIR}/qa.prev.log" ]]; then
      EXTRA_CONTEXT+=" Previous QA output is at ${LOG_DIR}/qa.prev.log."
    fi
    if [[ -f "${LOG_DIR}/review.prev.log" ]]; then
      EXTRA_CONTEXT+=" Previous Review output is at ${LOG_DIR}/review.prev.log."
    fi
    if [[ -n "$EXTRA_CONTEXT" ]]; then
      BUILD_PROMPT="${BUILD_PROMPT}${EXTRA_CONTEXT} Read the previous failure logs and resolve all reported defects."
    fi
  fi
  FACTORY_ROLE=build \
  GIT_AUTHOR_NAME="Factory Build (${BUILD_MODEL})" \
  GIT_AUTHOR_EMAIL="factory-build@local" \
  GIT_COMMITTER_NAME="Factory Build (${BUILD_MODEL})" \
  GIT_COMMITTER_EMAIL="factory-build@local" \
    run_agent "$BUILD_MODEL" "$BUILD_PROMPT" \
    | tee "${LOG_DIR}/build.log"
  BUILD_ELAPSED="$(( $(date +%s) - T0 ))s"

  # Guard: /factory-build must not modify protected governance, spec, sensor, or acceptance paths
  PROTECTED_PATHS=(
    "AGENTS.md"
    "docs/work-orders"
    "docs/adrs"
    "scripts"
    "tests/acceptance"
    ".github"
    "${WIKI_DIR}"
    ".githooks"
    ".agents"
    ".devcontainer"
    "metrics"
  )
  BUILD_VIOLATIONS_COMMITTED="$(git diff --name-only "${PRE_BUILD_SHA}..HEAD" -- "${PROTECTED_PATHS[@]}")"
  BUILD_VIOLATIONS_DIRTY="$(git status --porcelain -- "${PROTECTED_PATHS[@]}")"
  if [[ -n "$BUILD_VIOLATIONS_COMMITTED" || -n "$BUILD_VIOLATIONS_DIRTY" ]]; then
    echo "BOUNDARY VIOLATION: /factory-build modified protected paths:" >&2
    [[ -n "$BUILD_VIOLATIONS_COMMITTED" ]] && echo "$BUILD_VIOLATIONS_COMMITTED" >&2
    [[ -n "$BUILD_VIOLATIONS_DIRTY" ]] && echo "$BUILD_VIOLATIONS_DIRTY" >&2
    exit 1
  fi

  BUILD_DIRTY="$(git status --porcelain)"
  if [[ -n "$BUILD_DIRTY" ]]; then
    echo "ERROR: /factory-build left uncommitted or untracked files in the worktree:" >&2
    echo "$BUILD_DIRTY" >&2
    exit 1
  fi

  BUILD_SHA="$(git rev-parse HEAD)"

  echo "=== [2/4] SENSOR (Deterministic verify.sh) ==="
  T0="$(date +%s)"
  if ./scripts/verify.sh | tee "${LOG_DIR}/verify.log"; then
    VERIFY_ELAPSED="$(( $(date +%s) - T0 ))s"
    VERIFY_STATUS="PASS (${VERIFY_ELAPSED})"
  else
    echo "SENSOR FAILED. Inspect ${LOG_DIR}/verify.log." >&2
    exit 1
  fi

  echo "=== [3/4] INDEPENDENT QA (Model: ${QA_MODEL}) ==="
  T0="$(date +%s)"
  QA_PROMPT="Follow ${FACTORY_HOME}/skills/factory-qa/SKILL.md for ${WO_FILE}. Your final line must be exactly 'VERDICT: PASS' or 'VERDICT: FAIL'."
  if (( ATTEMPTS > 1 )) && [[ -f "${LOG_DIR}/review.prev.log" ]]; then
    QA_PROMPT="${QA_PROMPT} Previous Review output is at ${LOG_DIR}/review.prev.log; address any QA or acceptance-test findings noted there."
  fi
  FACTORY_ROLE=qa \
  GIT_AUTHOR_NAME="Factory QA (${QA_MODEL})" \
  GIT_AUTHOR_EMAIL="factory-qa@local" \
  GIT_COMMITTER_NAME="Factory QA (${QA_MODEL})" \
  GIT_COMMITTER_EMAIL="factory-qa@local" \
    run_agent "$QA_MODEL" "$QA_PROMPT" \
    | tee "${LOG_DIR}/qa.log"
  QA_ELAPSED="$(( $(date +%s) - T0 ))s"

  # Guard: /factory-qa may only touch files inside tests/acceptance/
  QA_VIOLATIONS_COMMITTED="$(git diff --name-only "${BUILD_SHA}..HEAD" -- ':!tests/acceptance')"
  QA_VIOLATIONS_DIRTY="$(git status --porcelain -- ':!tests/acceptance')"
  if [[ -n "$QA_VIOLATIONS_COMMITTED" || -n "$QA_VIOLATIONS_DIRTY" ]]; then
    echo "BOUNDARY VIOLATION: /factory-qa modified files outside tests/acceptance/:" >&2
    [[ -n "$QA_VIOLATIONS_COMMITTED" ]] && echo "$QA_VIOLATIONS_COMMITTED" >&2
    [[ -n "$QA_VIOLATIONS_DIRTY" ]] && echo "$QA_VIOLATIONS_DIRTY" >&2
    exit 1
  fi

  QA_VERDICT="$(sed 's/[*`\r]//g; s/^[[:space:]]*//; s/[[:space:]]*$//' "${LOG_DIR}/qa.log" | awk -F': *' '/^VERDICT:/ {v=$2} END {print v}')"
  if [[ "$QA_VERDICT" != "PASS" ]]; then
    git checkout -- tests/acceptance 2>/dev/null || true
    git clean -fd -- tests/acceptance >/dev/null 2>&1 || true
    echo "QA did not pass (got: '${QA_VERDICT:-NONE}'). Inspect ${LOG_DIR}/qa.log." >&2
    exit 1
  fi

  QA_UNCOMMITTED="$(git status --porcelain)"
  if [[ -n "$QA_UNCOMMITTED" ]]; then
    echo "ERROR: /factory-qa passed but left uncommitted files in tests/acceptance/:" >&2
    echo "$QA_UNCOMMITTED" >&2
    exit 1
  fi

  echo "=== [4/4] INDEPENDENT REVIEW (Model: ${REVIEW_MODEL}) ==="
  PRE_REVIEW_SHA="$(git rev-parse HEAD)"
  T0="$(date +%s)"
  FACTORY_ROLE=review \
    run_agent "$REVIEW_MODEL" \
      "Consult ${WIKI_DIR}/index.md to check for architectural drift, then follow ${FACTORY_HOME}/skills/factory-review/SKILL.md for ${WO_FILE}. Your final line must be exactly 'VERDICT: APPROVE', 'VERDICT: REQUEST CHANGES', or 'VERDICT: BLOCK'." \
    | tee "${LOG_DIR}/review.log"
  REVIEW_ELAPSED="$(( $(date +%s) - T0 ))s"

  REVIEW_VIOLATIONS_COMMITTED="$(git diff --name-only "${PRE_REVIEW_SHA}..HEAD")"
  REVIEW_VIOLATIONS_DIRTY="$(git status --porcelain)"
  if [[ -n "$REVIEW_VIOLATIONS_COMMITTED" || -n "$REVIEW_VIOLATIONS_DIRTY" ]]; then
    echo "BOUNDARY VIOLATION: /factory-review is read-only but modified repository files:" >&2
    [[ -n "$REVIEW_VIOLATIONS_COMMITTED" ]] && echo "$REVIEW_VIOLATIONS_COMMITTED" >&2
    [[ -n "$REVIEW_VIOLATIONS_DIRTY" ]] && echo "$REVIEW_VIOLATIONS_DIRTY" >&2
    exit 1
  fi

  REVIEW_VERDICT="$(sed 's/[*`\r]//g; s/^[[:space:]]*//; s/[[:space:]]*$//' "${LOG_DIR}/review.log" | awk -F': *' '/^VERDICT:/ {v=$2} END {print v}')"
  if [[ "$REVIEW_VERDICT" != "APPROVE" ]]; then
    echo "Review did not approve (got: '${REVIEW_VERDICT:-NONE}'). Inspect ${LOG_DIR}/review.log." >&2
    exit 1
  fi

  TOTAL_ELAPSED="$(( $(date +%s) - PIPELINE_START ))s"
  VERIFIED_SHA="$(git rev-parse --short HEAD)"

  cat <<EOF > "${LOG_DIR}/trailers.txt"
Work-Order: ${WO_FILE}
Verified-Commit: ${VERIFIED_SHA}
Factory-Attempts: ${ATTEMPTS}
Build-Model: ${BUILD_MODEL}
QA-Model: ${QA_MODEL}
Review-Model: ${REVIEW_MODEL}
Verify-Sensor: ${VERIFY_STATUS}
QA-Verdict: ${QA_VERDICT}
Review-Verdict: ${REVIEW_VERDICT}
Stage-Durations: build=${BUILD_ELAPSED} verify=${VERIFY_ELAPSED} qa=${QA_ELAPSED} review=${REVIEW_ELAPSED} total=${TOTAL_ELAPSED}
Factory-Timestamp: $(date -u +"%Y-%m-%dT%H:%M:%SZ")
EOF
)

echo "=== DONE: ${BRANCH_NAME} passed Build, Verify, QA, and Review ==="
echo "Next step:"
echo "  ship-wo.sh ${WO_FILE}"