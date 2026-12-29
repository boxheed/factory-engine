#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

ALLOW_BRANCH_MISMATCH=false
ASSUME_YES=false
MANUAL_EDITS_OVERRIDE=""
QUOTA_HIT="no"
WO_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --allow-branch-mismatch)
      ALLOW_BRANCH_MISMATCH=true
      shift
      ;;
    -y|--yes)
      ASSUME_YES=true
      shift
      ;;
    --manual-edits)
      if [[ "$MANUAL_EDITS_OVERRIDE" == "no" ]]; then
        echo "Error: --manual-edits and --no-manual-edits cannot be combined." >&2
        exit 1
      fi
      MANUAL_EDITS_OVERRIDE="yes"
      shift
      ;;
    --no-manual-edits)
      if [[ "$MANUAL_EDITS_OVERRIDE" == "yes" ]]; then
        echo "Error: --manual-edits and --no-manual-edits cannot be combined." >&2
        exit 1
      fi
      MANUAL_EDITS_OVERRIDE="no"
      shift
      ;;
    --quota-hit)
      QUOTA_HIT="yes"
      shift
      ;;
    -h|--help)
      echo "Usage: ship-wo.sh [--allow-branch-mismatch] [-y|--yes] [--manual-edits|--no-manual-edits] [--quota-hit] [work-order]"
      echo "  [work-order]             Path, ID (1, WO-001), slug, feat/<slug>, or -/@last (omitted: auto-select/pick)"
      echo "  --allow-branch-mismatch  Allow shipping into a branch different from the verified Base-Branch"
      echo "  -y, --yes                Skip interactive review prompt and ship after verification checks pass"
      echo "  --manual-edits           Record Manual-Edits: yes (overrides auto-detection)"
      echo "  --no-manual-edits        Record Manual-Edits: no (overrides auto-detection)"
      echo "  --quota-hit              Record Quota-Hit: yes (default: no)"
      echo "Example: ship-wo.sh 1"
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

REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel)"
WO_FILE="$(factory_resolve_wo "$REPO_ROOT" "$WO_ARG" ship)"
cd "$REPO_ROOT"

WO_SLUG="$(factory_wo_slug "$WO_FILE")"
WO_ID="$(factory_wo_id "$WO_FILE")"
BRANCH_NAME="feat/${WO_SLUG}"
WORKTREE_DIR="${REPO_ROOT}/.worktrees/${WO_SLUG}"
LOG_DIR="${REPO_ROOT}/.worktrees/.logs/${WO_SLUG}"
TRAILERS_FILE="${LOG_DIR}/trailers.txt"
TRAILERS_SIG_FILE="${TRAILERS_FILE}.hmac"
RUN_LOG="metrics/run-log.md"

SHIP_LOCK_OPEN=false
if [[ -d "$LOG_DIR" ]] && command -v flock >/dev/null 2>&1; then
  exec 9>"${LOG_DIR}/.lock"
  flock -n 9 || {
    echo "Error: Another factory operation is already running for ${WO_SLUG}." >&2
    exit 1
  }
  SHIP_LOCK_OPEN=true
fi

factory_enforce_hooks_path

# Pre-flight checks
CURRENT_BRANCH="$(factory_guard_git rev-parse --abbrev-ref HEAD)"
if [[ "$CURRENT_BRANCH" == "HEAD" ]]; then
  echo "Error: HEAD is detached. Switch to your target branch before running ship-wo.sh." >&2
  exit 1
fi
if [[ "$CURRENT_BRANCH" == "$BRANCH_NAME" ]]; then
  echo "Error: Cannot ship '${BRANCH_NAME}' into itself. Switch to your target branch before running ship-wo.sh." >&2
  exit 1
fi
if [[ -n "${_FACTORY_DEFAULT_BRANCH_EXPLICIT:-}" && "$CURRENT_BRANCH" != "$DEFAULT_BRANCH" ]]; then
  echo "Error: Run ship-wo.sh from '${DEFAULT_BRANCH}' (currently on '${CURRENT_BRANCH}')." >&2
  exit 1
fi
TARGET_BRANCH="$CURRENT_BRANCH"

if [[ -n "$(factory_guard_git status --porcelain)" ]]; then
  echo "Error: Working tree on '${TARGET_BRANCH}' has uncommitted changes. Commit or stash them first." >&2
  exit 1
fi

if [[ ! -d "$WORKTREE_DIR" ]]; then
  echo "Error: Worktree not found at ${WORKTREE_DIR}." >&2
  exit 1
fi

if [[ -n "$(factory_guard_git -C "$WORKTREE_DIR" status --porcelain)" ]]; then
  echo "Error: Worktree ${WORKTREE_DIR} has uncommitted changes." >&2
  echo "Inspect and commit them inside the worktree, then re-run run-wo.sh:" >&2
  echo "  git -C ${WORKTREE_DIR} status" >&2
  exit 1
fi

if [[ ! -f "$TRAILERS_FILE" ]]; then
  echo "Error: No verification record found at ${TRAILERS_FILE}." >&2
  echo "Run run-wo.sh ${WO_FILE} first." >&2
  exit 1
fi

if [[ "$FACTORY_REQUIRE_HMAC" != "0" ]]; then
  factory_verify_file_hmac "$TRAILERS_FILE" "$TRAILERS_SIG_FILE"
  HMAC_SHORT="$(tr -d '[:space:]' < "$TRAILERS_SIG_FILE" | cut -c1-12)"
  HMAC_STATUS="VERIFIED (sha256:${HMAC_SHORT}...)"
else
  HMAC_STATUS="BYPASSED (FACTORY_REQUIRE_HMAC=0)"
fi

TRAILER_WO="$(awk -F': *' '/^Work-Order:/ {print $2; exit}' "$TRAILERS_FILE" || true)"
TRAILER_QA="$(awk -F': *' '/^QA-Verdict:/ {print $2; exit}' "$TRAILERS_FILE" || true)"
TRAILER_RV="$(awk -F': *' '/^Review-Verdict:/ {print $2; exit}' "$TRAILERS_FILE" || true)"
if [[ "$TRAILER_WO" != "$WO_FILE" || "$TRAILER_QA" != "PASS" || "$TRAILER_RV" != "APPROVE" ]]; then
  echo "BOUNDARY VIOLATION: ${TRAILERS_FILE} does not represent an approved run for ${WO_FILE}." >&2
  exit 1
fi

VERIFIED_BASE_BRANCH="$(awk -F': *' '/^Base-Branch:/ {print $2; exit}' "$TRAILERS_FILE" || true)"
if [[ -z "$VERIFIED_BASE_BRANCH" ]]; then
  WORKTREE_ORIGIN_HEAD="$(factory_guard_git -C "$WORKTREE_DIR" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)"
  if [[ "$WORKTREE_ORIGIN_HEAD" == origin/* ]]; then
    _candidate_base="${WORKTREE_ORIGIN_HEAD#origin/}"
    if [[ -n "$_candidate_base" && "$_candidate_base" != "$BRANCH_NAME" ]]; then
      VERIFIED_BASE_BRANCH="$_candidate_base"
    fi
  fi
  unset _candidate_base
fi
if [[ -n "$VERIFIED_BASE_BRANCH" && "$TARGET_BRANCH" != "$VERIFIED_BASE_BRANCH" && "$ALLOW_BRANCH_MISMATCH" != true ]]; then
  echo "Error: ${WO_FILE} was verified against branch '${VERIFIED_BASE_BRANCH}' (currently on '${TARGET_BRANCH}')." >&2
  echo "Switch to '${VERIFIED_BASE_BRANCH}' before shipping, or pass --allow-branch-mismatch if merging into '${TARGET_BRANCH}' is intentional." >&2
  exit 1
fi

WORKTREE_SHA="$(factory_guard_git -C "$WORKTREE_DIR" rev-parse --short HEAD)"
BRANCH_SHA="$(factory_guard_git rev-parse --short "$BRANCH_NAME")"
VERIFIED_SHA="$(awk -F': *' '/^Verified-Commit:/ {print $2}' "$TRAILERS_FILE" || true)"
if [[ "$WORKTREE_SHA" != "$VERIFIED_SHA" || "$BRANCH_SHA" != "$VERIFIED_SHA" ]]; then
  echo "Error: ${BRANCH_NAME} (${WORKTREE_SHA}/${BRANCH_SHA}) has changed since last verified run (${VERIFIED_SHA:-none})." >&2
  echo "Re-run run-wo.sh ${WO_FILE} before shipping." >&2
  exit 1
fi

if [[ -d "$WIKI_DIR" ]]; then
  factory_validate_models "$WIKI_MODEL"
fi

if [[ -n "$MANUAL_EDITS_OVERRIDE" ]]; then
  MANUAL_EDITS="$MANUAL_EDITS_OVERRIDE"
  MANUAL_EDITS_SOURCE="flag"
else
  AUTHOR_EMAILS="$(factory_guard_git log --format=%ae "${TARGET_BRANCH}..${BRANCH_NAME}" 2>/dev/null || true)"
  NON_FACTORY_AUTHORS="$(printf '%s\n' "$AUTHOR_EMAILS" | awk 'NF > 0 && $0 !~ /^factory-(build|qa|review|wiki)@local$/')"
  if [[ -n "$AUTHOR_EMAILS" && -z "$NON_FACTORY_AUTHORS" ]]; then
    MANUAL_EDITS="no"
    MANUAL_EDITS_SOURCE="auto"
  else
    MANUAL_EDITS="yes"
    MANUAL_EDITS_SOURCE="auto: non-factory commit detected"
  fi
fi

echo "$(factory_style bold "=== Diff Summary (${TARGET_BRANCH}...${BRANCH_NAME}) ===")"
git diff --stat "${TARGET_BRANCH}...${BRANCH_NAME}"

echo ""
echo "$(factory_style bold "=== Factory Provenance ===")"
cat "$TRAILERS_FILE"
if [[ "$HMAC_STATUS" == VERIFIED* ]]; then
  echo "HMAC-Signature: $(factory_style green "$HMAC_STATUS")"
else
  echo "HMAC-Signature: $(factory_style yellow "$HMAC_STATUS")"
fi
echo "Metadata: Manual-Edits=${MANUAL_EDITS} (${MANUAL_EDITS_SOURCE}), Quota-Hit=${QUOTA_HIT}"

if [[ "$ASSUME_YES" != true ]]; then
  echo ""
  while true; do
    if ! read -r -p "Ship ${BRANCH_NAME} -> ${TARGET_BRANCH}? [y]es / [n]o / [d]iff / [r]eview / [q]a / [v]erify / [m]etadata: " ACTION; then
      echo "Aborted. Worktree left intact at ${WORKTREE_DIR}."
      exit 0
    fi
    ACTION="$(printf '%s' "$ACTION" | tr '[:upper:]' '[:lower:]')"
    case "$ACTION" in
      y|yes)
        break
        ;;
      n|no|"")
        echo "Aborted. Worktree left intact at ${WORKTREE_DIR}."
        exit 0
        ;;
      d|diff)
        git diff "${TARGET_BRANCH}...${BRANCH_NAME}"
        ;;
      r|review)
        if [[ -f "${LOG_DIR}/review.log" ]]; then
          cat "${LOG_DIR}/review.log"
        else
          echo "Note: No review.log found at ${LOG_DIR}/review.log."
        fi
        ;;
      q|qa)
        if [[ -f "${LOG_DIR}/qa.log" ]]; then
          cat "${LOG_DIR}/qa.log"
        else
          echo "Note: No qa.log found at ${LOG_DIR}/qa.log."
        fi
        ;;
      v|verify)
        if [[ -f "${LOG_DIR}/verify.log" ]]; then
          cat "${LOG_DIR}/verify.log"
        else
          echo "Note: No verify.log found at ${LOG_DIR}/verify.log."
        fi
        ;;
      m|metadata)
        read -r -p "Manual edits made? [y/N] " META_MANUAL || META_MANUAL=""
        if [[ "$META_MANUAL" =~ ^[Yy]$ ]]; then
          MANUAL_EDITS="yes"
        else
          MANUAL_EDITS="no"
        fi
        MANUAL_EDITS_SOURCE="user"
        read -r -p "Hit quota limit during this Work Order? [y/N] " META_QUOTA || META_QUOTA=""
        if [[ "$META_QUOTA" =~ ^[Yy]$ ]]; then
          QUOTA_HIT="yes"
        else
          QUOTA_HIT="no"
        fi
        echo "Metadata: Manual-Edits=${MANUAL_EDITS} (${MANUAL_EDITS_SOURCE}), Quota-Hit=${QUOTA_HIT}"
        ;;
      *)
        echo "Choices: y (ship), n (abort), d (diff), r (review log), q (qa log), v (verify log), m (metadata)"
        ;;
    esac
  done
fi

PRE_SHIP_SHA="$(factory_guard_git rev-parse --short HEAD)"
PRE_SHIP_SHA_FULL="$(factory_guard_git rev-parse HEAD)"

# Snapshot verification evidence BEFORE any agent runs, so the wiki stage cannot
# alter what gets recorded in the merge commit, Work Order, or run log.
TRAILERS_CONTENT="$(cat "$TRAILERS_FILE")"
trailer_value() {
  awk -F': *' -v key="$1" '$1 == key {print $2}' <<< "$TRAILERS_CONTENT"
}
ATTEMPTS="$(trailer_value Factory-Attempts)"
DURATIONS="$(trailer_value Stage-Durations)"
VERIFY_SENSOR="$(trailer_value Verify-Sensor)"
QA_VERDICT="$(trailer_value QA-Verdict)"
QA_MODEL="$(trailer_value QA-Model)"
REVIEW_VERDICT="$(trailer_value Review-Verdict)"
REVIEW_MODEL="$(trailer_value Review-Model)"

# Transactional ship: if anything fails between the merge and the final factory
# commit, restore TARGET_BRANCH to its pre-ship state. The feature branch,
# worktree, and verification record are untouched until SHIP_COMMITTED=true,
# so ship-wo.sh can simply be re-run after fixing the cause.
SHIP_COMMITTED=false
rollback_ship() {
  local rc=$?
  if [[ "$SHIP_COMMITTED" != true ]] && (( rc != 0 )); then
    echo "" >&2
    echo "=== SHIP FAILED (exit ${rc}): rolling back ${TARGET_BRANCH} to ${PRE_SHIP_SHA} ===" >&2
    factory_guard_git merge --abort >/dev/null 2>&1 || true
    factory_guard_git reset --hard --quiet "$PRE_SHIP_SHA_FULL" || true
    # The pre-flight check guaranteed a clean tree, so any untracked files now
    # present were created during this ship attempt.
    factory_guard_git clean -fd --quiet || true
    echo "${BRANCH_NAME}, its worktree, and ${TRAILERS_FILE} were left intact. Fix the cause and re-run ship-wo.sh." >&2
  fi
  return "$rc"
}
trap rollback_ship EXIT
trap 'exit 130' INT TERM

MERGE_MSG="$(printf "feat: merge %s (%s)\n\n%s\nManual-Edits: %s\nQuota-Hit: %s" \
  "$WO_ID" "$WO_SLUG" "$TRAILERS_CONTENT" "$MANUAL_EDITS" "$QUOTA_HIT")"

"$_FACTORY_GIT_BIN" merge --no-ff "$BRANCH_NAME" -m "$MERGE_MSG"
MERGE_SHA="$(factory_guard_git rev-parse --short HEAD)"

# Compile merged changes into obsidian-wiki
if [[ -d "$WIKI_DIR" ]]; then
  echo "=== Compiling ${WO_ID} into ${WIKI_DIR} (Model: ${WIKI_MODEL}) ==="
  T0="$(date +%s)"
  GIT_CFG_BEFORE="$(factory_snapshot_git_config .)"
  factory_run_role wiki "$WIKI_MODEL" \
    "Using obsidian-wiki skills against vault ${WIKI_DIR}, ingest ${WO_FILE} and the merged diff from 'git show --stat HEAD' / 'git diff HEAD~1..HEAD'. Treat ${WIKI_DIR} as the resolved OBSIDIAN_VAULT_PATH directly (do not require .env or the obsidian-wiki CLI binary; edit Markdown files directly). Update affected module/concept pages, refresh index.md, and append a semantic entry to log.md. Do not ask follow-up questions."
  WIKI_ELAPSED="$(( $(date +%s) - T0 ))s"

  factory_assert_stage_integrity . "$MERGE_SHA" "$GIT_CFG_BEFORE" "wiki compile"
  if [[ "$WIKI_DIR" != /* ]]; then
    factory_assert_scope "$MERGE_SHA" "wiki compile" allow "$WIKI_DIR"
  else
    factory_assert_scope "$MERGE_SHA" "wiki compile" readonly
  fi

  if [[ "$WIKI_DIR" != /* ]] && ! factory_guard_git check-ignore -q "$WIKI_DIR" 2>/dev/null; then
    if [[ -n "$(factory_guard_git status --porcelain -- "$WIKI_DIR")" ]]; then
      "$_FACTORY_GIT_BIN" add "$WIKI_DIR"
      WIKI_MSG="$(printf "docs(wiki): compile %s into knowledge base\n\nRefs: %s\nSource-Commit: %s\nWiki-Duration: %s" \
        "$WO_ID" "$WO_ID" "$MERGE_SHA" "$WIKI_ELAPSED")"
      FACTORY_ROLE=wiki \
      GIT_AUTHOR_NAME="Factory Wiki (${WIKI_MODEL})" \
      GIT_AUTHOR_EMAIL="factory-wiki@local" \
      GIT_COMMITTER_NAME="Factory Wiki (${WIKI_MODEL})" \
      GIT_COMMITTER_EMAIL="factory-wiki@local" \
        "$_FACTORY_GIT_BIN" commit -m "$WIKI_MSG"
    fi
  fi
fi

# Record verification evidence (values snapshotted before the wiki stage)
if [[ -f "$WO_FILE" ]]; then
  WO_TMP="$(mktemp "${WO_FILE}.tmp.XXXXXX")"
  awk -v verify_sensor="$VERIFY_SENSOR" \
      -v verified_sha="$VERIFIED_SHA" \
      -v qa_verdict="$QA_VERDICT" \
      -v qa_model="$QA_MODEL" \
      -v review_verdict="$REVIEW_VERDICT" \
      -v review_model="$REVIEW_MODEL" '
    BEGIN { in_ac = 0 }
    /^## / {
      in_ac = ($0 ~ /^## Acceptance Criteria([[:space:]]|$)/) ? 1 : 0
    }
    {
      if (in_ac && $0 ~ /^- \[ \]/) {
        sub(/^- \[ \]/, "- [x]")
      } else if ($0 ~ /^- \*\*`\.\/scripts\/verify\.sh`:\*\*/) {
        $0 = "- **`./scripts/verify.sh`:** " verify_sensor " (commit `" verified_sha "`)"
      } else if ($0 ~ /^- \*\*`\/factory-qa` Verdict:\*\*/) {
        $0 = "- **`/factory-qa` Verdict:** " qa_verdict " (model: `" qa_model "`)"
      } else if ($0 ~ /^- \*\*`\/factory-review` Verdict:\*\*/) {
        $0 = "- **`/factory-review` Verdict:** " review_verdict " (model: `" review_model "`)"
      } else if ($0 ~ /^- \*\*Status:\*\*/) {
        $0 = "- **Status:** Done"
      }
      print
    }
  ' "$WO_FILE" > "$WO_TMP"
  mv "$WO_TMP" "$WO_FILE"
fi

mkdir -p "$(dirname "$RUN_LOG")"
if [[ ! -f "$RUN_LOG" ]]; then
  cat <<'EOF' > "$RUN_LOG"
# Factory Run Log

| Date | Work Order / Task | Mode | Attempts | Durations / Time to Signal | Quota Hit | Manual Edits | Outcome / Notes |
| :--- | :--- | :---: | :---: | :--- | :---: | :---: | :--- |
EOF
fi

TODAY="$(date +%Y-%m-%d)"
echo "| ${TODAY} | ${WO_ID} | Factory | ${ATTEMPTS} | \`${DURATIONS}\` | ${QUOTA_HIT} | ${MANUAL_EDITS} | Shipped |" >> "$RUN_LOG"

"$_FACTORY_GIT_BIN" add "$WO_FILE" "$RUN_LOG"
LOG_MSG="$(printf "chore(factory): mark %s done and log run\n\nRefs: %s\nMerge-Commit: %s" \
  "$WO_ID" "$WO_ID" "$MERGE_SHA")"
"$_FACTORY_GIT_BIN" commit -m "$LOG_MSG"

# Point of no return: TARGET_BRANCH now holds the complete shipped state.
# Failures during cleanup/export below must not roll it back.
SHIP_COMMITTED=true
FINAL_SHIP_SHA="$(factory_guard_git rev-parse HEAD)"
VERIFIED_SHA_FULL="$(factory_guard_git rev-parse "$BRANCH_NAME")"

# Preserve verification logs in /outbox before cleaning up LOG_DIR
if [[ -d "$FACTORY_OUTBOX_DIR" && -w "$FACTORY_OUTBOX_DIR" && -d "$LOG_DIR" ]]; then
  OUTBOX_LOGS_DIR="${FACTORY_OUTBOX_DIR}/${WO_SLUG}-logs"
  mkdir -p "$OUTBOX_LOGS_DIR"
  for log_item in "${LOG_DIR}"/*; do
    [[ -f "$log_item" ]] || continue
    [[ "$(basename "$log_item")" == ".lock" ]] && continue
    cp -f "$log_item" "$OUTBOX_LOGS_DIR/"
  done
fi

echo "=== Cleaning up isolated clone, branch, and run logs ==="
"$_FACTORY_GIT_BIN" branch -d "$BRANCH_NAME"
if [[ "$SHIP_LOCK_OPEN" == true ]]; then
  exec 9>&-
  SHIP_LOCK_OPEN=false
fi
factory_clean_worktree "$REPO_ROOT" "$WO_SLUG"

# Export a self-contained Git bundle for human pull when running with read-only /repo
BUNDLE_PATH=""
if [[ -d "$FACTORY_OUTBOX_DIR" && -w "$FACTORY_OUTBOX_DIR" ]]; then
  BUNDLE_PATH="${FACTORY_OUTBOX_DIR}/${WO_SLUG}.bundle"
  git bundle create "$BUNDLE_PATH" "$TARGET_BRANCH" >/dev/null
  echo "=== Exported verified bundle: ${BUNDLE_PATH} ==="
fi

# Ensure /outbox stays orchestrator-private when created/populated
if [[ -d "$FACTORY_OUTBOX_DIR" && -O "$FACTORY_OUTBOX_DIR" ]]; then
  chmod 0700 "$FACTORY_OUTBOX_DIR" 2>/dev/null || true
fi

factory_record_last_ship "$REPO_ROOT" "$WO_ID" "$WO_FILE" "$WO_SLUG" "$BRANCH_NAME" "$TARGET_BRANCH" "$PRE_SHIP_SHA_FULL" "$VERIFIED_SHA_FULL" "$FINAL_SHIP_SHA" "$BUNDLE_PATH"

echo "=== Shipped ${WO_ID} locally to ${TARGET_BRANCH} ==="
if [[ -n "$BUNDLE_PATH" ]]; then
  echo "To pull into your host repository (from the project root on the host):"
  echo "  ../factory-engine/bin/pull-outbox.sh ${WO_SLUG}"
  echo "  (Or if /outbox is a host bind mount: git pull ${BUNDLE_PATH} ${TARGET_BRANCH})"
else
  echo "When ready to publish: git push origin ${TARGET_BRANCH}"
fi
echo "To undo locally before pulling onto host: factory unship"
echo "  (or manually: git branch ${BRANCH_NAME} ${VERIFIED_SHA} && git reset --hard ${PRE_SHIP_SHA})"
