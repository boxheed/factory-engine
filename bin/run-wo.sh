#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

MAX_ATTEMPTS="${FACTORY_MAX_ATTEMPTS:-3}"
FRESH=false
FROM_STAGE=""
DRY_RUN=false
AUTO_SHIP=false
COMPACT_MODE=false
if [[ "${FACTORY_COMPACT:-0}" == "1" ]]; then
  COMPACT_MODE=true
fi
WO_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --fresh)
      FRESH=true
      shift
      ;;
    --from)
      if [[ -z "${2:-}" ]]; then
        echo "Error: --from requires a stage (verify, qa, or review)." >&2
        exit 1
      fi
      FROM_STAGE="$2"
      shift 2
      ;;
    --from=*)
      FROM_STAGE="${1#*=}"
      shift
      ;;
    -q|--quiet|--compact)
      COMPACT_MODE=true
      shift
      ;;
    --verbose)
      COMPACT_MODE=false
      shift
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --ship)
      AUTO_SHIP=true
      shift
      ;;
    --max-attempts)
      if [[ -z "${2:-}" ]]; then
        echo "Error: --max-attempts requires a positive integer." >&2
        exit 1
      fi
      MAX_ATTEMPTS="$2"
      shift 2
      ;;
    --max-attempts=*)
      MAX_ATTEMPTS="${1#*=}"
      shift
      ;;
    -h|--help)
      echo "Usage: run-wo.sh [--fresh | --from <verify|qa|review>] [--compact|-q|--verbose] [--dry-run] [--ship] [--max-attempts N] [work-order]"
      echo "  [work-order]      Path, ID (1, WO-001), slug, feat/<slug>, or -/@last (omitted: auto-select/pick)"
      echo "  --fresh           Clear existing worktree and logs for this Work Order before running"
      echo "  --from <stage>    Start from verify, qa, or review inside an existing worktree"
      echo "  -q, --compact     Write full stage output to logs; print headers, heartbeat, verdicts & failure tails"
      echo "  --verbose         Stream full agent stdout to terminal (default unless FACTORY_COMPACT=1)"
      echo "  --dry-run         Zero-token pre-flight check (status, models, resume stage) with no side effects"
      echo "  --ship            Hand off directly to ship-wo.sh (human review gate) after all stages pass"
      echo "  --max-attempts N  Maximum retryable attempts (default: ${FACTORY_MAX_ATTEMPTS:-3})"
      echo "Example: run-wo.sh --compact 1"
      exit 0
      ;;
    -*)
      echo "Error: Unknown option: $1" >&2
      exit 1
      ;;
    *)
      if [[ -n "$WO_ARG" ]]; then
        echo "Error: Unexpected argument: $1" >&2
        exit 1
      fi
      WO_ARG="$1"
      shift
      ;;
  esac
done

if [[ ! "$MAX_ATTEMPTS" =~ ^[1-9][0-9]*$ ]]; then
  echo "Error: --max-attempts must be a positive integer (got '${MAX_ATTEMPTS}')." >&2
  exit 1
fi

if [[ -n "$FROM_STAGE" ]]; then
  case "$FROM_STAGE" in
    verify|qa|review) ;;
    *)
      echo "Error: Invalid --from stage '${FROM_STAGE}' (expected verify, qa, or review)." >&2
      exit 1
      ;;
  esac
  if [[ "$FRESH" == true ]]; then
    echo "Error: --fresh and --from cannot be combined." >&2
    exit 1
  fi
fi

REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel)"
WO_FILE="$(factory_resolve_wo "$REPO_ROOT" "$WO_ARG" run)"
cd "$REPO_ROOT"
factory_warn_host_drift "$REPO_ROOT"

check_wo_status() {
  local wo_path="$1"
  local status
  status="$(factory_wo_status "$wo_path")"
  case "$status" in
    Approved|"In Progress")
      return 0
      ;;
    *)
      echo "Error: Work Order '${wo_path}' has status '${status:-missing}' (expected 'Approved' or 'In Progress')." >&2
      return 1
      ;;
  esac
}

check_wo_status "$WO_FILE"

if ! factory_guard_git cat-file -e "HEAD:${WO_FILE}" 2>/dev/null \
  || [[ -n "$(factory_guard_git status --porcelain -- "$WO_FILE")" ]]; then
  echo "Error: ${WO_FILE} is not committed cleanly in HEAD." >&2
  echo "Commit it (or run 'plan-wo.sh --approve ${WO_FILE}') before running run-wo.sh." >&2
  exit 1
fi

WO_SLUG="$(factory_wo_slug "$WO_FILE")"
WO_ID="$(factory_wo_id "$WO_FILE")"
WO_SHORT_NUM="$(printf '%s' "$WO_ID" | sed -E 's/^WO-0*([0-9]+)$/\1/')"
BRANCH_NAME="feat/${WO_SLUG}"
WORKTREE_DIR="${REPO_ROOT}/.worktrees/${WO_SLUG}"
LOG_DIR="${REPO_ROOT}/.worktrees/.logs/${WO_SLUG}"
TRAILERS_FILE="${LOG_DIR}/trailers.txt"
TRAILERS_SIG_FILE="${TRAILERS_FILE}.hmac"
RETRY_SENTINEL="${LOG_DIR}/.retryable"
STAGE_STATE_FILE="${LOG_DIR}/stage.state"

write_stage_state() {
  local resume_stage="${1:-}"
  local resume_reason="${2:-}"
  local tmp_state
  tmp_state="$(umask 077 && mktemp "${LOG_DIR}/stage.state.tmp.XXXXXX")"
  cat <<EOF > "$tmp_state"
STATE_VERSION=1
BUILD_SHA=${BUILD_SHA:-}
BUILD_ELAPSED=${BUILD_ELAPSED:-}
VERIFY_PASSED_SHA=${VERIFY_PASSED_SHA:-}
VERIFY_STATUS=${VERIFY_STATUS:-}
VERIFY_ELAPSED=${VERIFY_ELAPSED:-}
QA_PASSED_SHA=${QA_PASSED_SHA:-}
QA_ELAPSED=${QA_ELAPSED:-}
RESUME_STAGE=${resume_stage}
RESUME_REASON=${resume_reason}
EOF
  chmod 0600 "$tmp_state"
  mv -f "$tmp_state" "$STAGE_STATE_FILE"
}

load_stage_state() {
  STATE_VERSION=""
  STATE_BUILD_SHA=""
  STATE_BUILD_ELAPSED=""
  STATE_VERIFY_PASSED_SHA=""
  STATE_VERIFY_STATUS=""
  STATE_VERIFY_ELAPSED=""
  STATE_QA_PASSED_SHA=""
  STATE_QA_ELAPSED=""
  STATE_RESUME_STAGE=""
  STATE_RESUME_REASON=""
  [[ -f "$STAGE_STATE_FILE" && ! -L "$STAGE_STATE_FILE" ]] || return 0
  local key val
  while IFS='=' read -r key val; do
    case "$key" in
      STATE_VERSION) STATE_VERSION="$val" ;;
      BUILD_SHA) STATE_BUILD_SHA="$val" ;;
      BUILD_ELAPSED) STATE_BUILD_ELAPSED="$val" ;;
      VERIFY_PASSED_SHA) STATE_VERIFY_PASSED_SHA="$val" ;;
      VERIFY_STATUS) STATE_VERIFY_STATUS="$val" ;;
      VERIFY_ELAPSED) STATE_VERIFY_ELAPSED="$val" ;;
      QA_PASSED_SHA) STATE_QA_PASSED_SHA="$val" ;;
      QA_ELAPSED) STATE_QA_ELAPSED="$val" ;;
      RESUME_STAGE) STATE_RESUME_STAGE="$val" ;;
      RESUME_REASON) STATE_RESUME_REASON="$val" ;;
    esac
  done < "$STAGE_STATE_FILE"
}

validate_from_stage() {
  local stage="$1"
  if [[ ! -d "$WORKTREE_DIR" || -L "$WORKTREE_DIR" ]]; then
    echo "Error: --from ${stage} requires an existing worktree at ${WORKTREE_DIR}." >&2
    exit 1
  fi
  case "$stage" in
    verify)
      if [[ -n "$(factory_guard_git -C "$WORKTREE_DIR" status --porcelain -uall)" ]]; then
        echo "Error: --from verify requires a clean worktree (commit or discard changes in ${WORKTREE_DIR} first)." >&2
        exit 1
      fi
      ;;
    qa)
      if [[ -n "$(factory_guard_git -C "$WORKTREE_DIR" status --porcelain -uall -- ':!tests/acceptance')" ]]; then
        echo "Error: --from qa requires no uncommitted changes outside tests/acceptance/ in ${WORKTREE_DIR}." >&2
        exit 1
      fi
      if [[ ! -f "${LOG_DIR}/verify.log" ]]; then
        echo "Error: --from qa requires an existing verify.log at ${LOG_DIR}/verify.log (run with --from verify first)." >&2
        exit 1
      fi
      ;;
    review)
      if [[ -n "$(factory_guard_git -C "$WORKTREE_DIR" status --porcelain -uall)" ]]; then
        echo "Error: --from review requires a clean worktree in ${WORKTREE_DIR}." >&2
        exit 1
      fi
      if [[ ! -f "${LOG_DIR}/verify.log" || ! -f "${LOG_DIR}/qa.log" ]]; then
        echo "Error: --from review requires existing verify.log and qa.log under ${LOG_DIR}/ (run with --from verify first)." >&2
        exit 1
      fi
      if [[ "$(factory_extract_verdict "${LOG_DIR}/qa.log")" != "PASS" ]]; then
        echo "Error: --from review requires a passing qa.log (VERDICT: PASS)." >&2
        exit 1
      fi
      ;;
  esac
}

if [[ -n "$FROM_STAGE" ]]; then
  validate_from_stage "$FROM_STAGE"
fi

factory_validate_models "$BUILD_MODEL" "$QA_MODEL" "$REVIEW_MODEL"

if [[ "$DRY_RUN" == true ]]; then
  _dry_status="$(factory_wo_status "$WO_FILE")"
  _dry_base="$(factory_guard_git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "$DEFAULT_BRANCH")"
  if [[ "$_dry_base" == "HEAD" || "$_dry_base" == "$BRANCH_NAME" ]]; then
    _dry_base="$DEFAULT_BRANCH"
  fi
  _dry_stage="[1/4] BUILD"
  if [[ "$FRESH" == true ]]; then
    _dry_stage="[1/4] BUILD (fresh — would clear existing worktree and logs)"
  elif [[ -n "$FROM_STAGE" ]]; then
    case "$FROM_STAGE" in
      verify) _dry_stage="[2/4] SENSOR (--from verify)" ;;
      qa)     _dry_stage="[3/4] QA (--from qa)" ;;
      review) _dry_stage="[4/4] REVIEW (--from review)" ;;
    esac
  elif [[ -f "$STAGE_STATE_FILE" && ! -L "$STAGE_STATE_FILE" && -d "$WORKTREE_DIR" ]]; then
    load_stage_state
    _dry_head="$(factory_guard_git -C "$WORKTREE_DIR" rev-parse HEAD 2>/dev/null || true)"
    if [[ "$STATE_VERSION" == "1" && "$STATE_RESUME_STAGE" == "review" \
      && -n "$STATE_QA_PASSED_SHA" && "$_dry_head" == "$STATE_QA_PASSED_SHA" \
      && -z "$(factory_guard_git -C "$WORKTREE_DIR" status --porcelain -uall 2>/dev/null)" \
      && -f "${LOG_DIR}/verify.log" && -f "${LOG_DIR}/qa.log" \
      && "$(factory_extract_verdict "${LOG_DIR}/qa.log")" == "PASS" ]]; then
      _dry_stage="[4/4] REVIEW (resumed from checkpoint)"
    elif [[ "$STATE_VERSION" == "1" && "$STATE_RESUME_STAGE" == "qa" \
      && -n "$STATE_BUILD_SHA" && "$STATE_VERIFY_PASSED_SHA" == "$STATE_BUILD_SHA" \
      && -f "${LOG_DIR}/verify.log" ]] \
      && factory_guard_git -C "$WORKTREE_DIR" merge-base --is-ancestor "$STATE_BUILD_SHA" HEAD 2>/dev/null \
      && [[ -z "$(factory_guard_git -C "$WORKTREE_DIR" diff --name-only "${STATE_BUILD_SHA}..HEAD" -- ':!tests/acceptance' 2>/dev/null)" ]] \
      && [[ -z "$(factory_guard_git -C "$WORKTREE_DIR" status --porcelain -uall -- ':!tests/acceptance' 2>/dev/null)" ]]; then
      _dry_stage="[3/4] QA (resumed from checkpoint)"
    fi
  fi
  _dry_iso="disabled (same-UID fallback)"
  if factory_uid_isolation_enabled; then
    _dry_iso="active (per-stage UIDs)"
  fi
  echo "$(factory_style bold_cyan "=== Dry Run: ${WO_ID} ($(factory_link "$WO_FILE")) ===")"
  echo "  Status:       ${_dry_status}"
  echo "  Branch:       ${BRANCH_NAME} (base: ${_dry_base})"
  echo "  Start stage:  ${_dry_stage}"
  echo "  Models:       build=${BUILD_MODEL}, qa=${QA_MODEL}, review=${REVIEW_MODEL}"
  echo "  Max attempts: ${MAX_ATTEMPTS}"
  echo "  Isolation:    ${_dry_iso}"
  echo "  Compact:      ${COMPACT_MODE}"
  echo "  Auto-ship:    ${AUTO_SHIP}"
  echo "  (No worktree, checkpoint, or agent stage was modified or invoked.)"
  exit 0
fi

if [[ "$COMPACT_MODE" == true ]]; then
  export FACTORY_COMPACT=1
else
  export FACTORY_COMPACT=0
fi

show_compact_failure_tail() {
  local log_path="$1"
  local stage_label="$2"
  [[ "$COMPACT_MODE" == true ]] || return 0
  if [[ -f "$log_path" && -s "$log_path" ]]; then
    echo "--- Last 20 lines of ${stage_label}.log ---" >&2
    tail -n 20 "$log_path" >&2
    echo "Inspect full log: factory logs ${WO_SHORT_NUM} ${stage_label}" >&2
  fi
}

factory_record_last_wo "$REPO_ROOT" "$WO_FILE"

if [[ "$FRESH" == true ]]; then
  echo "=== [Fresh] Clearing existing worktree and logs for ${WO_SLUG} ==="
  factory_clean_worktree "$REPO_ROOT" "$WO_SLUG"
fi

echo "=== [Setup] Ensuring hooks and isolated clone: ${WORKTREE_DIR} (${BRANCH_NAME}) ==="
factory_enforce_hooks_path
mkdir -p "${REPO_ROOT}/.worktrees" "${REPO_ROOT}/.worktrees/.logs" "$LOG_DIR"
chmod 0755 "${REPO_ROOT}/.worktrees"
chmod 0700 "${REPO_ROOT}/.worktrees/.logs" "$LOG_DIR"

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
rm -f "$TRAILERS_FILE" "$TRAILERS_SIG_FILE" "$RETRY_SENTINEL"
trap 'rc=$?; rm -f "$RETRY_SENTINEL"; if (( rc != 0 )); then rm -f "$TRAILERS_FILE" "$TRAILERS_SIG_FILE"; fi' EXIT
if [[ ! -d "$WORKTREE_DIR" ]]; then
  "$_FACTORY_GIT_BIN" clone --quiet --local --no-hardlinks "$REPO_ROOT" "$WORKTREE_DIR"
  "$_FACTORY_GIT_BIN" -C "$WORKTREE_DIR" config core.sharedRepository group
  "$_FACTORY_GIT_BIN" -C "$WORKTREE_DIR" config core.logAllRefUpdates false
  rm -rf "${WORKTREE_DIR}/.git/logs"
  "$_FACTORY_GIT_BIN" -C "$WORKTREE_DIR" config core.hooksPath "$HOOKS_DIR"
  for cfg_key in user.name user.email commit.gpgsign; do
    cfg_val="$("$_FACTORY_GIT_BIN" -C "$REPO_ROOT" config --get "$cfg_key" 2>/dev/null || true)"
    if [[ -n "$cfg_val" ]]; then
      "$_FACTORY_GIT_BIN" -C "$WORKTREE_DIR" config "$cfg_key" "$cfg_val"
    fi
  done
  if factory_guard_git show-ref --verify --quiet "refs/heads/${BRANCH_NAME}"; then
    "$_FACTORY_GIT_BIN" -C "$WORKTREE_DIR" checkout --quiet -b "$BRANCH_NAME" "origin/${BRANCH_NAME}"
  else
    "$_FACTORY_GIT_BIN" -C "$WORKTREE_DIR" checkout --quiet -b "$BRANCH_NAME"
  fi
fi

BASE_BRANCH=""
WORKTREE_ORIGIN_HEAD="$(factory_guard_git -C "$WORKTREE_DIR" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)"
if [[ "$WORKTREE_ORIGIN_HEAD" == origin/* ]]; then
  _candidate_base="${WORKTREE_ORIGIN_HEAD#origin/}"
  if [[ -n "$_candidate_base" && "$_candidate_base" != "$BRANCH_NAME" ]]; then
    BASE_BRANCH="$_candidate_base"
  fi
fi
if [[ -z "$BASE_BRANCH" ]]; then
  _current_repo_branch="$(factory_guard_git -C "$REPO_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  if [[ -n "$_current_repo_branch" && "$_current_repo_branch" != "HEAD" && "$_current_repo_branch" != "$BRANCH_NAME" ]]; then
    BASE_BRANCH="$_current_repo_branch"
  fi
fi
unset _candidate_base _current_repo_branch

for (( RUN_ITER = 1; RUN_ITER <= MAX_ATTEMPTS; RUN_ITER++ )); do
  rm -f "$RETRY_SENTINEL"
  ATTEMPT_RC=0
  set +e
  (
    set -euo pipefail
    cd "$WORKTREE_DIR"
    factory_enforce_hooks_path

    STAGE_BUILD_RETRY_DIR=""
    STAGE_QA_RETRY_DIR=""
    STAGE_REVIEW_LOGS_DIR=""
    cleanup_stage_dirs() {
      rm -rf "${STAGE_BUILD_RETRY_DIR:-}" "${STAGE_QA_RETRY_DIR:-}" "${STAGE_REVIEW_LOGS_DIR:-}"
    }
    trap cleanup_stage_dirs EXIT

    if [[ ! -f "$WO_FILE" ]]; then
      echo "Error: ${WO_FILE} is not present in ${WORKTREE_DIR}." >&2
      echo "Commit the approved Work Order before running this script so the clone can see it." >&2
      exit 1
    fi
    check_wo_status "$WO_FILE"

    ATTEMPT_FILE="${LOG_DIR}/attempts"
    ATTEMPTS=$(( $(cat "$ATTEMPT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$ATTEMPTS" > "$ATTEMPT_FILE"

    PIPELINE_START="$(date +%s)"
    BUILD_SHA=""
    BUILD_ELAPSED=""
    VERIFY_PASSED_SHA=""
    VERIFY_STATUS=""
    VERIFY_ELAPSED=""
    QA_PASSED_SHA=""
    QA_ELAPSED=""
    QA_VERDICT=""

    START_STAGE="build"
    CURRENT_HEAD="$(factory_guard_git rev-parse HEAD)"
    if (( RUN_ITER == 1 )) && [[ -n "$FROM_STAGE" ]]; then
      START_STAGE="$FROM_STAGE"
      STATE_BUILD_SHA=""
      STATE_BUILD_ELAPSED=""
      STATE_VERIFY_PASSED_SHA=""
      STATE_VERIFY_STATUS=""
      STATE_VERIFY_ELAPSED=""
      STATE_QA_PASSED_SHA=""
      STATE_QA_ELAPSED=""
      STATE_RESUME_STAGE=""
      STATE_RESUME_REASON=""
    else
      load_stage_state
      if [[ "$STATE_VERSION" == "1" && "$STATE_RESUME_STAGE" == "review" ]]; then
        if [[ -n "$STATE_QA_PASSED_SHA" && "$CURRENT_HEAD" == "$STATE_QA_PASSED_SHA" ]] \
          && [[ -z "$(factory_guard_git status --porcelain -uall)" ]] \
          && [[ -f "${LOG_DIR}/verify.log" && -f "${LOG_DIR}/qa.log" ]] \
          && [[ "$(factory_extract_verdict "${LOG_DIR}/qa.log")" == "PASS" ]]; then
          START_STAGE="review"
        else
          echo "WARNING: Ignoring invalidated review checkpoint in ${STAGE_STATE_FILE}; restarting from build." >&2
          rm -f "$STAGE_STATE_FILE"
        fi
      elif [[ "$STATE_VERSION" == "1" && "$STATE_RESUME_STAGE" == "qa" ]]; then
        _qa_committed_outside=""
        _qa_dirty_outside=""
        if [[ -n "$STATE_BUILD_SHA" && "$STATE_VERIFY_PASSED_SHA" == "$STATE_BUILD_SHA" ]] \
          && factory_guard_git merge-base --is-ancestor "$STATE_BUILD_SHA" HEAD 2>/dev/null; then
          _qa_committed_outside="$(factory_guard_git diff --name-only "${STATE_BUILD_SHA}..HEAD" -- ':!tests/acceptance')"
          _qa_dirty_outside="$(factory_guard_git status --porcelain -uall -- ':!tests/acceptance')"
          if [[ -z "$_qa_committed_outside" && -z "$_qa_dirty_outside" && -f "${LOG_DIR}/verify.log" ]]; then
            START_STAGE="qa"
          fi
        fi
        unset _qa_committed_outside _qa_dirty_outside
        if [[ "$START_STAGE" != "qa" ]]; then
          echo "WARNING: Ignoring invalidated QA checkpoint in ${STAGE_STATE_FILE}; restarting from build." >&2
          rm -f "$STAGE_STATE_FILE"
        fi
      elif [[ -n "$STATE_RESUME_STAGE" ]]; then
        echo "WARNING: Ignoring unknown checkpoint stage '${STATE_RESUME_STAGE}' in ${STAGE_STATE_FILE}; restarting from build." >&2
        rm -f "$STAGE_STATE_FILE"
      fi
    fi

    if [[ "$START_STAGE" == "build" ]]; then
      PRE_BUILD_PROTECTED_DIRTY="$(factory_guard_git status --porcelain -uall -- "${FACTORY_PROTECTED_PATHS[@]}")"
      if [[ -n "$PRE_BUILD_PROTECTED_DIRTY" ]]; then
        echo "ERROR: Worktree ${WORKTREE_DIR} already has uncommitted or untracked files under protected paths before /factory-build:" >&2
        echo "$PRE_BUILD_PROTECTED_DIRTY" >&2
        echo "Clean them inside the worktree (e.g. git -C ${WORKTREE_DIR} checkout -- <path> && git -C ${WORKTREE_DIR} clean -fd -- <path>) or re-run with --fresh." >&2
        exit 1
      fi

      PRE_BUILD_SHA="$CURRENT_HEAD"

      factory_term_title "[1/4 BUILD] ${WO_ID}"
      echo "$(factory_style bold_cyan "=== [1/4] BUILD ($(date -u +%H:%M:%SZ) | Attempt: ${ATTEMPTS} | Run ${RUN_ITER}/${MAX_ATTEMPTS} | Model: ${BUILD_MODEL} | Timeout: ${FACTORY_STAGE_TIMEOUT:-none}) ===")"
      T0="$(date +%s)"
      PROTECTED_LIST="$(printf '%s, ' "${FACTORY_PROTECTED_PATHS[@]}")"
      PROTECTED_LIST="${PROTECTED_LIST%, }"
      BUILD_PROMPT="Consult ${WIKI_DIR}/index.md for relevant project context first, then follow ${FACTORY_HOME}/skills/factory-build/SKILL.md for ${WO_FILE}. Do not modify protected paths (${PROTECTED_LIST}). Do not ask follow-up questions."
      if (( ATTEMPTS > 1 )); then
        rm -f "${LOG_DIR}/build.prev.log" "${LOG_DIR}/verify.prev.log" "${LOG_DIR}/qa.prev.log" "${LOG_DIR}/review.prev.log"
        if [[ -f "${LOG_DIR}/build.log" ]]; then
          mv "${LOG_DIR}/build.log" "${LOG_DIR}/build.prev.log"
        fi
        if [[ -f "${LOG_DIR}/verify.log" ]]; then
          mv "${LOG_DIR}/verify.log" "${LOG_DIR}/verify.prev.log"
        fi
        if [[ -f "${LOG_DIR}/qa.log" ]]; then
          mv "${LOG_DIR}/qa.log" "${LOG_DIR}/qa.prev.log"
        fi
        if [[ -f "${LOG_DIR}/review.log" ]]; then
          mv "${LOG_DIR}/review.log" "${LOG_DIR}/review.prev.log"
        fi

        BUILD_PREV_READ_PATH="${LOG_DIR}/build.prev.log"
        VERIFY_PREV_READ_PATH="${LOG_DIR}/verify.prev.log"
        QA_PREV_READ_PATH="${LOG_DIR}/qa.prev.log"
        REVIEW_PREV_READ_PATH="${LOG_DIR}/review.prev.log"
        if factory_uid_isolation_enabled; then
          STAGE_BUILD_RETRY_DIR="$(factory_stage_prepare_ro_dir build factory-retry-build "${LOG_DIR}/build.prev.log" "${LOG_DIR}/verify.prev.log" "${LOG_DIR}/qa.prev.log" "${LOG_DIR}/review.prev.log")"
          if [[ -n "$STAGE_BUILD_RETRY_DIR" ]]; then
            if [[ -f "${STAGE_BUILD_RETRY_DIR}/build.prev.log" ]]; then
              BUILD_PREV_READ_PATH="${STAGE_BUILD_RETRY_DIR}/build.prev.log"
            fi
            if [[ -f "${STAGE_BUILD_RETRY_DIR}/verify.prev.log" ]]; then
              VERIFY_PREV_READ_PATH="${STAGE_BUILD_RETRY_DIR}/verify.prev.log"
            fi
            if [[ -f "${STAGE_BUILD_RETRY_DIR}/qa.prev.log" ]]; then
              QA_PREV_READ_PATH="${STAGE_BUILD_RETRY_DIR}/qa.prev.log"
            fi
            if [[ -f "${STAGE_BUILD_RETRY_DIR}/review.prev.log" ]]; then
              REVIEW_PREV_READ_PATH="${STAGE_BUILD_RETRY_DIR}/review.prev.log"
            fi
          fi
        fi

        EXTRA_CONTEXT=""
        if [[ -f "${LOG_DIR}/qa.prev.log" ]]; then
          EXTRA_CONTEXT+=" Previous QA output is at ${QA_PREV_READ_PATH}."
        fi
        if [[ -f "${LOG_DIR}/review.prev.log" ]]; then
          EXTRA_CONTEXT+=" Previous Review output is at ${REVIEW_PREV_READ_PATH}."
        fi
        if [[ -z "$EXTRA_CONTEXT" && -f "${LOG_DIR}/verify.prev.log" ]]; then
          EXTRA_CONTEXT=" Previous verify.sh sensor output is at ${VERIFY_PREV_READ_PATH}."
        fi
        if [[ -z "$EXTRA_CONTEXT" && -f "${LOG_DIR}/build.prev.log" ]]; then
          EXTRA_CONTEXT=" Previous /factory-build output (including leftover uncommitted/untracked files) is at ${BUILD_PREV_READ_PATH}."
        fi
        if [[ -n "$EXTRA_CONTEXT" ]]; then
          BUILD_PROMPT="${BUILD_PROMPT}${EXTRA_CONTEXT} Read the previous failure logs and resolve all reported defects."
        fi
      fi
      GIT_CFG_BEFORE="$(factory_snapshot_git_config .)"
      BUILD_RC=0
      factory_run_role build "$BUILD_MODEL" "$BUILD_PROMPT" "${LOG_DIR}/build.log" || BUILD_RC=$?
      BUILD_ELAPSED="$(( $(date +%s) - T0 ))s"
      if (( BUILD_RC != 0 )); then
        show_compact_failure_tail "${LOG_DIR}/build.log" build
        exit "$BUILD_RC"
      fi

      factory_assert_stage_integrity . "$PRE_BUILD_SHA" "$GIT_CFG_BEFORE" "/factory-build"
      factory_assert_scope "$PRE_BUILD_SHA" "/factory-build" deny "${FACTORY_PROTECTED_PATHS[@]}"

      BUILD_DIRTY="$(factory_guard_git status --porcelain -uall)"
      if [[ -n "$BUILD_DIRTY" ]]; then
        BUILD_PROTECTED_DIRTY="$(factory_guard_git status --porcelain -uall -- "${FACTORY_PROTECTED_PATHS[@]}")"
        if [[ -n "$BUILD_PROTECTED_DIRTY" ]]; then
          echo "BOUNDARY VIOLATION: /factory-build left uncommitted or untracked files under protected paths:" >&2
          echo "$BUILD_PROTECTED_DIRTY" >&2
          exit 1
        fi
        BUILD_STATUS_SHORT="$(factory_guard_git status --short -uall)"
        {
          echo ""
          echo "=== BUILD FAILED (RETRYABLE): /factory-build left uncommitted or untracked files in allowed paths ==="
          echo "$BUILD_STATUS_SHORT"
          echo "Fix: stage/commit all intended changes (use 'git rm' / 'git mv' or 'git add -A -- <allowed-paths>' for deletions/refactors) or remove stray files so 'git status --short' is completely empty."
        } | tee -a "${LOG_DIR}/build.log" >&2
        show_compact_failure_tail "${LOG_DIR}/build.log" build
        : > "$RETRY_SENTINEL"
        exit 1
      fi

      if [[ "$COMPACT_MODE" == true ]]; then
        echo "  -> $(factory_style green "Build committed") (${BUILD_ELAPSED})"
      fi

      BUILD_SHA="$(factory_guard_git rev-parse HEAD)"
      VERIFY_PASSED_SHA=""
      QA_PASSED_SHA=""
      write_stage_state "" ""
    fi

    if [[ "$START_STAGE" == "build" || "$START_STAGE" == "verify" ]]; then
      if [[ "$START_STAGE" == "verify" ]]; then
        echo "=== [1/4] BUILD (Skipped — --from verify on commit ${CURRENT_HEAD:0:7}) ==="
        rm -f "${LOG_DIR}/verify.prev.log" "${LOG_DIR}/qa.prev.log" "${LOG_DIR}/review.prev.log"
        if [[ -f "${LOG_DIR}/verify.log" ]]; then
          mv "${LOG_DIR}/verify.log" "${LOG_DIR}/verify.prev.log"
        fi
        if [[ -f "${LOG_DIR}/qa.log" ]]; then
          mv "${LOG_DIR}/qa.log" "${LOG_DIR}/qa.prev.log"
        fi
        if [[ -f "${LOG_DIR}/review.log" ]]; then
          mv "${LOG_DIR}/review.log" "${LOG_DIR}/review.prev.log"
        fi
        BUILD_SHA="$CURRENT_HEAD"
        BUILD_ELAPSED="0s"
        VERIFY_PASSED_SHA=""
        QA_PASSED_SHA=""
        write_stage_state "" ""
      fi

      factory_term_title "[2/4 SENSOR] ${WO_ID}"
      echo "$(factory_style bold_cyan "=== [2/4] SENSOR ($(date -u +%H:%M:%SZ) | Deterministic ${VERIFY_CMD}) ===")"
      T0="$(date +%s)"
      VERIFY_RC=0
      if [[ "$COMPACT_MODE" == true ]]; then
        bash -c "$VERIFY_CMD" > "${LOG_DIR}/verify.log" 2>&1 || VERIFY_RC=$?
      else
        bash -c "$VERIFY_CMD" | tee "${LOG_DIR}/verify.log" || VERIFY_RC=$?
      fi
      if (( VERIFY_RC == 0 )); then
        VERIFY_ELAPSED="$(( $(date +%s) - T0 ))s"
        VERIFY_STATUS="PASS (${VERIFY_ELAPSED})"
        VERIFY_PASSED_SHA="$BUILD_SHA"
        if [[ "$COMPACT_MODE" == true ]]; then
          echo "  -> $(factory_style green "Sensor PASS") (${VERIFY_ELAPSED})"
        fi
        write_stage_state "qa" "qa_interrupted"
      else
        rm -f "$STAGE_STATE_FILE"
        echo "SENSOR FAILED. Inspect ${LOG_DIR}/verify.log." >&2
        show_compact_failure_tail "${LOG_DIR}/verify.log" verify
        : > "$RETRY_SENTINEL"
        exit 1
      fi
    elif [[ "$START_STAGE" == "qa" ]]; then
      BUILD_SHA="${STATE_BUILD_SHA:-$CURRENT_HEAD}"
      echo "=== [1/4] BUILD (Skipped — reusing commit ${BUILD_SHA:0:7}) ==="
      echo "=== [2/4] SENSOR (Skipped — already passed on ${BUILD_SHA:0:7}) ==="
      rm -f "${LOG_DIR}/qa.prev.log" "${LOG_DIR}/review.prev.log"
      if [[ -f "${LOG_DIR}/qa.log" ]]; then
        mv "${LOG_DIR}/qa.log" "${LOG_DIR}/qa.prev.log"
      fi
      if [[ -f "${LOG_DIR}/review.log" ]]; then
        mv "${LOG_DIR}/review.log" "${LOG_DIR}/review.prev.log"
      fi
      BUILD_ELAPSED="${STATE_BUILD_ELAPSED:-0s}"
      VERIFY_PASSED_SHA="${STATE_VERIFY_PASSED_SHA:-$BUILD_SHA}"
      VERIFY_STATUS="${STATE_VERIFY_STATUS:-PASS}"
      VERIFY_ELAPSED="${STATE_VERIFY_ELAPSED:-0s}"
    else
      BUILD_SHA="${STATE_BUILD_SHA:-$CURRENT_HEAD}"
      QA_PASSED_SHA="${STATE_QA_PASSED_SHA:-$CURRENT_HEAD}"
      echo "=== [1/4] BUILD (Skipped — reusing commit ${BUILD_SHA:0:7}) ==="
      echo "=== [2/4] SENSOR (Skipped — already passed on ${BUILD_SHA:0:7}) ==="
      echo "=== [3/4] INDEPENDENT QA (Skipped — already passed on ${QA_PASSED_SHA:0:7}) ==="
      rm -f "${LOG_DIR}/review.prev.log"
      if [[ -f "${LOG_DIR}/review.log" ]]; then
        mv "${LOG_DIR}/review.log" "${LOG_DIR}/review.prev.log"
      fi
      BUILD_ELAPSED="${STATE_BUILD_ELAPSED:-0s}"
      VERIFY_PASSED_SHA="${STATE_VERIFY_PASSED_SHA:-$BUILD_SHA}"
      VERIFY_STATUS="${STATE_VERIFY_STATUS:-PASS}"
      VERIFY_ELAPSED="${STATE_VERIFY_ELAPSED:-0s}"
      QA_ELAPSED="${STATE_QA_ELAPSED:-0s}"
      QA_VERDICT="PASS"
    fi

    if [[ "$START_STAGE" != "review" ]]; then
      factory_term_title "[3/4 QA] ${WO_ID}"
      if [[ "$START_STAGE" == "qa" ]]; then
        echo "$(factory_style bold_cyan "=== [3/4] INDEPENDENT QA ($(date -u +%H:%M:%SZ) | Resumed | Attempt: ${ATTEMPTS} | Run ${RUN_ITER}/${MAX_ATTEMPTS} | Model: ${QA_MODEL} | Timeout: ${FACTORY_STAGE_TIMEOUT:-none}) ===")"
      else
        echo "$(factory_style bold_cyan "=== [3/4] INDEPENDENT QA ($(date -u +%H:%M:%SZ) | Model: ${QA_MODEL} | Timeout: ${FACTORY_STAGE_TIMEOUT:-none}) ===")"
      fi
      T0="$(date +%s)"
      QA_PROMPT="Follow ${FACTORY_HOME}/skills/factory-qa/SKILL.md for ${WO_FILE}. Your final line must be exactly 'VERDICT: PASS' or 'VERDICT: FAIL'."
      QA_RETRY_FILES=()
      if (( ATTEMPTS > 1 )) && [[ -f "${LOG_DIR}/review.prev.log" ]]; then
        QA_RETRY_FILES+=("${LOG_DIR}/review.prev.log")
      fi
      if [[ "$START_STAGE" == "qa" && -f "${LOG_DIR}/qa.prev.log" ]]; then
        QA_RETRY_FILES+=("${LOG_DIR}/qa.prev.log")
      fi
      QA_REVIEW_PREV_PATH="${LOG_DIR}/review.prev.log"
      QA_PREV_READ_PATH="${LOG_DIR}/qa.prev.log"
      if (( ${#QA_RETRY_FILES[@]} > 0 )) && factory_uid_isolation_enabled; then
        STAGE_QA_RETRY_DIR="$(factory_stage_prepare_ro_dir qa factory-retry-qa "${QA_RETRY_FILES[@]}")"
        if [[ -n "$STAGE_QA_RETRY_DIR" ]]; then
          if [[ -f "${STAGE_QA_RETRY_DIR}/review.prev.log" ]]; then
            QA_REVIEW_PREV_PATH="${STAGE_QA_RETRY_DIR}/review.prev.log"
          fi
          if [[ -f "${STAGE_QA_RETRY_DIR}/qa.prev.log" ]]; then
            QA_PREV_READ_PATH="${STAGE_QA_RETRY_DIR}/qa.prev.log"
          fi
        fi
      fi
      if (( ATTEMPTS > 1 )) && [[ -f "${LOG_DIR}/review.prev.log" ]]; then
        QA_PROMPT="${QA_PROMPT} Previous Review output is at ${QA_REVIEW_PREV_PATH}; address any QA or acceptance-test findings noted there."
      fi
      if [[ "$START_STAGE" == "qa" ]]; then
        if [[ "$STATE_RESUME_REASON" == "qa_uncommitted" ]]; then
          QA_PROMPT="${QA_PROMPT} Resuming after a previous QA run reported PASS but left uncommitted changes in tests/acceptance/."
        else
          QA_PROMPT="${QA_PROMPT} Resuming after a previous QA run was interrupted (e.g. timeout) with existing draft changes preserved in tests/acceptance/."
        fi
        if [[ -f "${LOG_DIR}/qa.prev.log" ]]; then
          QA_PROMPT="${QA_PROMPT} Previous QA output is at ${QA_PREV_READ_PATH}."
        fi
        QA_PROMPT="${QA_PROMPT} Inspect existing files in tests/acceptance/, finish and run the acceptance tests, commit all intended changes under tests/acceptance/ if passing, or end with VERDICT: FAIL if application defects remain."
      fi

      write_stage_state "qa" "qa_interrupted"
      GIT_CFG_BEFORE="$(factory_snapshot_git_config .)"
      QA_RC=0
      factory_run_role qa "$QA_MODEL" "$QA_PROMPT" "${LOG_DIR}/qa.log" || QA_RC=$?
      QA_ELAPSED="$(( $(date +%s) - T0 ))s"

      if ! factory_assert_stage_integrity . "$BUILD_SHA" "$GIT_CFG_BEFORE" "/factory-qa" \
        || ! factory_assert_scope "$BUILD_SHA" "/factory-qa" allow tests/acceptance; then
        factory_guard_git reset --hard --quiet "$BUILD_SHA" 2>/dev/null || true
        factory_guard_git clean -fd --quiet 2>/dev/null || true
        rm -f "$STAGE_STATE_FILE"
        exit 1
      fi

      if (( QA_RC != 0 )); then
        write_stage_state "qa" "qa_interrupted"
        echo "QA stage interrupted (exit ${QA_RC}). In-scope drafts in tests/acceptance/ were preserved; re-run 'run-wo.sh ${WO_FILE}' to resume at [3/4] QA (or pass --fresh to restart from [1/4] BUILD)." >&2
        show_compact_failure_tail "${LOG_DIR}/qa.log" qa
        exit "$QA_RC"
      fi

      QA_VERDICT="$(factory_extract_verdict "${LOG_DIR}/qa.log")"
      if [[ "$QA_VERDICT" != "PASS" ]]; then
        factory_guard_git reset --hard --quiet "$BUILD_SHA" 2>/dev/null || true
        factory_guard_git clean -fd --quiet -- tests/acceptance 2>/dev/null || true
        rm -f "$STAGE_STATE_FILE"
        echo "QA did not pass (got: '${QA_VERDICT:-NONE}'). Inspect ${LOG_DIR}/qa.log." >&2
        show_compact_failure_tail "${LOG_DIR}/qa.log" qa
        if [[ "$QA_VERDICT" == "FAIL" ]]; then
          : > "$RETRY_SENTINEL"
        fi
        exit 1
      fi

      if [[ "$COMPACT_MODE" == true ]]; then
        echo "  -> $(factory_style green "QA VERDICT: PASS") (${QA_ELAPSED})"
      fi

      QA_UNCOMMITTED="$(factory_guard_git status --porcelain)"
      if [[ -n "$QA_UNCOMMITTED" ]]; then
        write_stage_state "qa" "qa_uncommitted"
        echo "ERROR: /factory-qa passed but left uncommitted files in tests/acceptance/:" >&2
        echo "$QA_UNCOMMITTED" >&2
        echo "Drafts were preserved; re-run 'run-wo.sh ${WO_FILE}' to resume at [3/4] QA and commit them (or pass --fresh to restart from [1/4] BUILD)." >&2
        exit 1
      fi

      QA_PASSED_SHA="$(factory_guard_git rev-parse HEAD)"
      write_stage_state "review" "review_interrupted"
    fi

    factory_term_title "[4/4 REVIEW] ${WO_ID}"
    if [[ "$START_STAGE" == "review" ]]; then
      echo "$(factory_style bold_cyan "=== [4/4] INDEPENDENT REVIEW ($(date -u +%H:%M:%SZ) | Resumed | Attempt: ${ATTEMPTS} | Run ${RUN_ITER}/${MAX_ATTEMPTS} | Model: ${REVIEW_MODEL} | Timeout: ${FACTORY_STAGE_TIMEOUT:-none}) ===")"
    else
      echo "$(factory_style bold_cyan "=== [4/4] INDEPENDENT REVIEW ($(date -u +%H:%M:%SZ) | Model: ${REVIEW_MODEL} | Timeout: ${FACTORY_STAGE_TIMEOUT:-none}) ===")"
    fi
    PRE_REVIEW_SHA="$(factory_guard_git rev-parse HEAD)"
    T0="$(date +%s)"
    REVIEW_VERIFY_LOG_PATH="${LOG_DIR}/verify.log"
    REVIEW_QA_LOG_PATH="${LOG_DIR}/qa.log"
    if factory_uid_isolation_enabled; then
      STAGE_REVIEW_LOGS_DIR="$(factory_stage_prepare_ro_dir review factory-review-logs "${LOG_DIR}/verify.log" "${LOG_DIR}/qa.log")"
      if [[ -n "$STAGE_REVIEW_LOGS_DIR" ]]; then
        if [[ -f "${STAGE_REVIEW_LOGS_DIR}/verify.log" ]]; then
          REVIEW_VERIFY_LOG_PATH="${STAGE_REVIEW_LOGS_DIR}/verify.log"
        fi
        if [[ -f "${STAGE_REVIEW_LOGS_DIR}/qa.log" ]]; then
          REVIEW_QA_LOG_PATH="${STAGE_REVIEW_LOGS_DIR}/qa.log"
        fi
      fi
    fi

    REVIEW_PROMPT="Consult ${WIKI_DIR}/index.md to check for architectural drift, then follow ${FACTORY_HOME}/skills/factory-review/SKILL.md for ${WO_FILE}."
    if [[ -n "$BASE_BRANCH" ]]; then
      REVIEW_PROMPT="${REVIEW_PROMPT} Compare changes against base branch '${BASE_BRANCH}' (origin/${BASE_BRANCH})."
    fi
    if [[ -f "${LOG_DIR}/verify.log" ]]; then
      REVIEW_PROMPT="${REVIEW_PROMPT} Deterministic verification (${VERIFY_CMD}) output is at ${REVIEW_VERIFY_LOG_PATH}."
    fi
    if [[ -f "${LOG_DIR}/qa.log" ]]; then
      REVIEW_PROMPT="${REVIEW_PROMPT} Independent QA output is at ${REVIEW_QA_LOG_PATH}."
    fi
    REVIEW_PROMPT="${REVIEW_PROMPT} Your final line must be exactly 'VERDICT: APPROVE', 'VERDICT: REQUEST CHANGES', or 'VERDICT: BLOCK'."

    write_stage_state "review" "review_interrupted"
    GIT_CFG_BEFORE="$(factory_snapshot_git_config .)"
    REVIEW_RC=0
    factory_run_role review "$REVIEW_MODEL" \
      "$REVIEW_PROMPT" \
      "${LOG_DIR}/review.log" || REVIEW_RC=$?
    REVIEW_ELAPSED="$(( $(date +%s) - T0 ))s"

    if ! factory_assert_stage_integrity . "$PRE_REVIEW_SHA" "$GIT_CFG_BEFORE" "/factory-review" \
      || ! factory_assert_scope "$PRE_REVIEW_SHA" "/factory-review" readonly; then
      rm -f "$STAGE_STATE_FILE"
      exit 1
    fi

    if (( REVIEW_RC != 0 )); then
      write_stage_state "review" "review_interrupted"
      echo "Review stage interrupted (exit ${REVIEW_RC}). Re-run 'run-wo.sh ${WO_FILE}' to resume at [4/4] REVIEW (or pass --fresh to restart from [1/4] BUILD)." >&2
      show_compact_failure_tail "${LOG_DIR}/review.log" review
      exit "$REVIEW_RC"
    fi

    REVIEW_VERDICT="$(factory_extract_verdict "${LOG_DIR}/review.log")"
    if [[ "$REVIEW_VERDICT" != "APPROVE" ]]; then
      rm -f "$STAGE_STATE_FILE"
      echo "Review did not approve (got: '${REVIEW_VERDICT:-NONE}'). Inspect ${LOG_DIR}/review.log." >&2
      show_compact_failure_tail "${LOG_DIR}/review.log" review
      if [[ "$REVIEW_VERDICT" == "REQUEST CHANGES" ]]; then
        : > "$RETRY_SENTINEL"
      fi
      exit 1
    fi

    if [[ "$COMPACT_MODE" == true ]]; then
      echo "  -> $(factory_style green "Review VERDICT: APPROVE") (${REVIEW_ELAPSED})"
    fi

    TOTAL_ELAPSED="$(( $(date +%s) - PIPELINE_START ))s"
    VERIFIED_SHA="$(factory_guard_git rev-parse --short HEAD)"

    {
      echo "Work-Order: ${WO_FILE}"
      if [[ -n "$BASE_BRANCH" ]]; then
        echo "Base-Branch: ${BASE_BRANCH}"
      fi
      cat <<EOF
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
    } > "$TRAILERS_FILE"
    factory_sign_file_hmac "$TRAILERS_FILE" "$TRAILERS_SIG_FILE"
    rm -f "$STAGE_STATE_FILE"
  )
  ATTEMPT_RC=$?
  set -e

  if (( ATTEMPT_RC == 0 )); then
    break
  elif [[ -f "$RETRY_SENTINEL" ]]; then
    rm -f "$RETRY_SENTINEL"
    if (( RUN_ITER < MAX_ATTEMPTS )); then
      echo "$(factory_style yellow "=== Retrying (${RUN_ITER}/${MAX_ATTEMPTS} failed with retryable defect; starting next attempt) ===")"
      continue
    fi
    factory_term_title "FAILED: ${WO_ID}"
    factory_term_bell
    echo "$(factory_style bold_red "=== CIRCUIT BREAKER: exhausted ${MAX_ATTEMPTS} attempt(s) without passing. Inspect ${LOG_DIR}/ ===")" >&2
    exit 1
  else
    factory_term_title "FAILED: ${WO_ID}"
    factory_term_bell
    echo "$(factory_style bold_red "=== HALT: Non-retryable failure (exit ${ATTEMPT_RC}); aborting without further retries. ===")" >&2
    exit "$ATTEMPT_RC"
  fi
done

# Publish verified branch back to the main repository clone so ship-wo.sh can inspect and merge it
"$_FACTORY_GIT_BIN" -C "$REPO_ROOT" fetch --quiet --force "$WORKTREE_DIR" "refs/heads/${BRANCH_NAME}:refs/heads/${BRANCH_NAME}"

SUMMARY_SHA="$(awk -F': *' '/^Verified-Commit:/ {print $2; exit}' "$TRAILERS_FILE" || true)"
SUMMARY_ATTEMPTS="$(awk -F': *' '/^Factory-Attempts:/ {print $2; exit}' "$TRAILERS_FILE" || true)"
SUMMARY_DURATIONS="$(awk -F': *' '/^Stage-Durations:/ {print $2; exit}' "$TRAILERS_FILE" || true)"
SUMMARY_NUM="$(printf '%s' "$WO_ID" | sed -E 's/^WO-//')"

factory_term_title "DONE: ${WO_ID}"
factory_term_bell
echo "$(factory_style bold_green "=== DONE: ${BRANCH_NAME} passed Build, Verify, QA, and Review ===")"
echo "  Work Order: ${WO_ID} ($(factory_link "$WO_FILE"))"
echo "  Commit:     ${SUMMARY_SHA:-unknown} (attempts: ${SUMMARY_ATTEMPTS:-?})"
if [[ -n "$SUMMARY_DURATIONS" ]]; then
  echo "  Durations:  ${SUMMARY_DURATIONS}"
fi
if [[ "$AUTO_SHIP" == true ]]; then
  echo ""
  echo "=== Handing off to ship-wo.sh (human review gate) ==="
  exec "${SCRIPT_DIR}/ship-wo.sh" "$WO_FILE"
fi
echo "Next step:"
echo "  factory ship ${SUMMARY_NUM}  (or: ship-wo.sh ${WO_FILE})"
