#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

if [[ $# -lt 1 ]]; then
  echo "Usage: run-wo.sh <path-to-work-order>"
  echo "Example: run-wo.sh docs/work-orders/WO-001-csv-export.md"
  exit 1
fi

REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel)"
WO_FILE="$(factory_repo_relpath "$REPO_ROOT" "$1")"
cd "$REPO_ROOT"

if [[ ! -f "$WO_FILE" ]]; then
  echo "Error: Work Order not found: ${WO_FILE}" >&2
  exit 1
fi

WO_SLUG="$(basename "$WO_FILE" .md | tr '[:upper:]' '[:lower:]')"
BRANCH_NAME="feat/${WO_SLUG}"
WORKTREE_DIR="${REPO_ROOT}/.worktrees/${WO_SLUG}"
LOG_DIR="${REPO_ROOT}/.worktrees/.logs/${WO_SLUG}"
TRAILERS_FILE="${LOG_DIR}/trailers.txt"

factory_validate_models "$BUILD_MODEL" "$QA_MODEL" "$REVIEW_MODEL"

echo "=== [Setup] Ensuring hooks and isolated worktree: ${WORKTREE_DIR} (${BRANCH_NAME}) ==="
factory_enforce_hooks_path
mkdir -p "${REPO_ROOT}/.worktrees" "$LOG_DIR"

if command -v flock >/dev/null 2>&1; then
  exec 9>"${LOG_DIR}/.lock"
  flock -n 9 || {
    echo "Error: Another run-wo.sh is already running for ${WO_SLUG}." >&2
    exit 1
  }
fi

# The verification record is only trusted if THIS run writes it on full success.
# Drop any record from a previous run up front, and drop anything an agent may have
# written into LOG_DIR mid-run if the pipeline exits unsuccessfully.
rm -f "$TRAILERS_FILE"
trap 'rc=$?; if (( rc != 0 )); then rm -f "$TRAILERS_FILE"; fi' EXIT
if [[ ! -d "$WORKTREE_DIR" ]]; then
  if factory_guard_git show-ref --verify --quiet "refs/heads/${BRANCH_NAME}"; then
    "$_FACTORY_GIT_BIN" worktree add "$WORKTREE_DIR" "$BRANCH_NAME"
  else
    "$_FACTORY_GIT_BIN" worktree add "$WORKTREE_DIR" -b "$BRANCH_NAME"
  fi
fi

(
  cd "$WORKTREE_DIR"
  factory_enforce_hooks_path

  if [[ ! -f "$WO_FILE" ]]; then
    echo "Error: ${WO_FILE} is not present in ${WORKTREE_DIR}." >&2
    echo "Commit the approved Work Order before running this script so the worktree can see it." >&2
    exit 1
  fi

  ATTEMPT_FILE="${LOG_DIR}/attempts"
  ATTEMPTS=$(( $(cat "$ATTEMPT_FILE" 2>/dev/null || echo 0) + 1 ))
  echo "$ATTEMPTS" > "$ATTEMPT_FILE"

  PIPELINE_START="$(date +%s)"
  PRE_BUILD_SHA="$(factory_guard_git rev-parse HEAD)"

  echo "=== [1/4] BUILD (Attempt: ${ATTEMPTS} | Model: ${BUILD_MODEL}) ==="
  T0="$(date +%s)"
  PROTECTED_LIST="$(printf '%s, ' "${FACTORY_PROTECTED_PATHS[@]}")"
  PROTECTED_LIST="${PROTECTED_LIST%, }"
  BUILD_PROMPT="Consult ${WIKI_DIR}/index.md for relevant project context first, then follow ${FACTORY_HOME}/skills/factory-build/SKILL.md for ${WO_FILE}. Do not modify protected paths (${PROTECTED_LIST}). Do not ask follow-up questions."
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
  GIT_CFG_BEFORE="$(factory_snapshot_git_config .)"
  factory_run_role build "$BUILD_MODEL" "$BUILD_PROMPT" "${LOG_DIR}/build.log"
  BUILD_ELAPSED="$(( $(date +%s) - T0 ))s"

  factory_assert_stage_integrity . "$PRE_BUILD_SHA" "$GIT_CFG_BEFORE" "/factory-build"
  factory_assert_scope "$PRE_BUILD_SHA" "/factory-build" deny "${FACTORY_PROTECTED_PATHS[@]}"

  BUILD_DIRTY="$(factory_guard_git status --porcelain)"
  if [[ -n "$BUILD_DIRTY" ]]; then
    echo "ERROR: /factory-build left uncommitted or untracked files in the worktree:" >&2
    echo "$BUILD_DIRTY" >&2
    exit 1
  fi

  BUILD_SHA="$(factory_guard_git rev-parse HEAD)"

  echo "=== [2/4] SENSOR (Deterministic ${VERIFY_CMD}) ==="
  T0="$(date +%s)"
  if bash -c "$VERIFY_CMD" | tee "${LOG_DIR}/verify.log"; then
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
  GIT_CFG_BEFORE="$(factory_snapshot_git_config .)"
  factory_run_role qa "$QA_MODEL" "$QA_PROMPT" "${LOG_DIR}/qa.log"
  QA_ELAPSED="$(( $(date +%s) - T0 ))s"

  factory_assert_stage_integrity . "$BUILD_SHA" "$GIT_CFG_BEFORE" "/factory-qa"
  factory_assert_scope "$BUILD_SHA" "/factory-qa" allow tests/acceptance

  QA_VERDICT="$(factory_extract_verdict "${LOG_DIR}/qa.log")"
  if [[ "$QA_VERDICT" != "PASS" ]]; then
    factory_guard_git reset --hard --quiet "$BUILD_SHA" 2>/dev/null || true
    factory_guard_git clean -fd --quiet -- tests/acceptance 2>/dev/null || true
    echo "QA did not pass (got: '${QA_VERDICT:-NONE}'). Inspect ${LOG_DIR}/qa.log." >&2
    exit 1
  fi

  QA_UNCOMMITTED="$(factory_guard_git status --porcelain)"
  if [[ -n "$QA_UNCOMMITTED" ]]; then
    echo "ERROR: /factory-qa passed but left uncommitted files in tests/acceptance/:" >&2
    echo "$QA_UNCOMMITTED" >&2
    exit 1
  fi

  echo "=== [4/4] INDEPENDENT REVIEW (Model: ${REVIEW_MODEL}) ==="
  PRE_REVIEW_SHA="$(factory_guard_git rev-parse HEAD)"
  T0="$(date +%s)"
  GIT_CFG_BEFORE="$(factory_snapshot_git_config .)"
  factory_run_role review "$REVIEW_MODEL" \
    "Consult ${WIKI_DIR}/index.md to check for architectural drift, then follow ${FACTORY_HOME}/skills/factory-review/SKILL.md for ${WO_FILE}. Your final line must be exactly 'VERDICT: APPROVE', 'VERDICT: REQUEST CHANGES', or 'VERDICT: BLOCK'." \
    "${LOG_DIR}/review.log"
  REVIEW_ELAPSED="$(( $(date +%s) - T0 ))s"

  factory_assert_stage_integrity . "$PRE_REVIEW_SHA" "$GIT_CFG_BEFORE" "/factory-review"
  factory_assert_scope "$PRE_REVIEW_SHA" "/factory-review" readonly

  REVIEW_VERDICT="$(factory_extract_verdict "${LOG_DIR}/review.log")"
  if [[ "$REVIEW_VERDICT" != "APPROVE" ]]; then
    echo "Review did not approve (got: '${REVIEW_VERDICT:-NONE}'). Inspect ${LOG_DIR}/review.log." >&2
    exit 1
  fi

  TOTAL_ELAPSED="$(( $(date +%s) - PIPELINE_START ))s"
  VERIFIED_SHA="$(factory_guard_git rev-parse --short HEAD)"

  cat <<EOF > "$TRAILERS_FILE"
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
