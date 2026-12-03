#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

if [[ $# -lt 1 ]]; then
  echo "Usage: ship-wo.sh <path-to-work-order>"
  echo "Example: ship-wo.sh docs/work-orders/WO-001-csv-export.md"
  exit 1
fi

WO_FILE="$1"
WIKI_MODEL="${WIKI_MODEL:-gemini-4-hydrogen-high}"

REPO_ROOT="$(git rev-parse --show-toplevel)"
WO_SLUG="$(basename "$WO_FILE" .md | tr '[:upper:]' '[:lower:]')"
WO_ID="$(basename "$WO_FILE" .md | cut -d'-' -f1-2)"
BRANCH_NAME="feat/${WO_SLUG}"
WORKTREE_DIR="${REPO_ROOT}/.worktrees/${WO_SLUG}"
LOG_DIR="${REPO_ROOT}/.worktrees/.logs/${WO_SLUG}"
TRAILERS_FILE="${LOG_DIR}/trailers.txt"
RUN_LOG="metrics/run-log.md"

factory_enforce_hooks_path

# Pre-flight checks
CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$CURRENT_BRANCH" != "$DEFAULT_BRANCH" ]]; then
  echo "Error: Run ship-wo.sh from '${DEFAULT_BRANCH}' (currently on '${CURRENT_BRANCH}')." >&2
  exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
  echo "Error: Working tree on '${DEFAULT_BRANCH}' has uncommitted changes. Commit or stash them first." >&2
  exit 1
fi

if [[ ! -d "$WORKTREE_DIR" ]]; then
  echo "Error: Worktree not found at ${WORKTREE_DIR}." >&2
  exit 1
fi

if [[ -n "$(git -C "$WORKTREE_DIR" status --porcelain)" ]]; then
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

BRANCH_SHA="$(git rev-parse --short "$BRANCH_NAME")"
VERIFIED_SHA="$(awk -F': *' '/^Verified-Commit:/ {print $2}' "$TRAILERS_FILE" || true)"
if [[ "$BRANCH_SHA" != "$VERIFIED_SHA" ]]; then
  echo "Error: ${BRANCH_NAME} (${BRANCH_SHA}) has changed since last verified run (${VERIFIED_SHA:-none})." >&2
  echo "Re-run run-wo.sh ${WO_FILE} before shipping." >&2
  exit 1
fi

if [[ -d "$WIKI_DIR" ]]; then
  factory_validate_models "$WIKI_MODEL"
fi

echo "=== Diff Summary (${DEFAULT_BRANCH}...${BRANCH_NAME}) ==="
git diff --stat "${DEFAULT_BRANCH}...${BRANCH_NAME}"

echo ""
echo "=== Factory Provenance ==="
cat "$TRAILERS_FILE"

echo ""
read -r -p "View full diff before deciding? [y/N] " SHOW_DIFF
if [[ "$SHOW_DIFF" =~ ^[Yy]$ ]]; then
  git diff "${DEFAULT_BRANCH}...${BRANCH_NAME}"
fi

echo ""
read -r -p "Merged without manual edits? [Y/n] " NO_MANUAL
if [[ "$NO_MANUAL" =~ ^[Nn]$ ]]; then
  MANUAL_EDITS="yes"
else
  MANUAL_EDITS="no"
fi

echo ""
read -r -p "Hit quota limit during this Work Order? [y/N] " HIT_QUOTA
if [[ "$HIT_QUOTA" =~ ^[Yy]$ ]]; then
  QUOTA_HIT="yes"
else
  QUOTA_HIT="no"
fi

echo ""
read -r -p "Merge ${BRANCH_NAME} into local ${DEFAULT_BRANCH}, compile to wiki, and clean up? [y/N] " CONFIRM
if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
  echo "Aborted. Worktree left intact at ${WORKTREE_DIR}."
  exit 0
fi

PRE_SHIP_SHA="$(git rev-parse --short HEAD)"
PRE_SHIP_SHA_FULL="$(git rev-parse HEAD)"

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
# commit, restore DEFAULT_BRANCH to its pre-ship state. The feature branch,
# worktree, and verification record are untouched until SHIP_COMMITTED=true,
# so ship-wo.sh can simply be re-run after fixing the cause.
SHIP_COMMITTED=false
rollback_ship() {
  local rc=$?
  if [[ "$SHIP_COMMITTED" != true ]] && (( rc != 0 )); then
    echo "" >&2
    echo "=== SHIP FAILED (exit ${rc}): rolling back ${DEFAULT_BRANCH} to ${PRE_SHIP_SHA} ===" >&2
    git merge --abort >/dev/null 2>&1 || true
    git reset --hard --quiet "$PRE_SHIP_SHA_FULL" || true
    # The pre-flight check guaranteed a clean tree, so any untracked files now
    # present were created during this ship attempt.
    git clean -fd --quiet || true
    echo "${BRANCH_NAME}, its worktree, and ${TRAILERS_FILE} were left intact. Fix the cause and re-run ship-wo.sh." >&2
  fi
  return "$rc"
}
trap rollback_ship EXIT
trap 'exit 130' INT TERM

MERGE_MSG="$(printf "feat: merge %s (%s)\n\n%s\nManual-Edits: %s\nQuota-Hit: %s" \
  "$WO_ID" "$WO_SLUG" "$TRAILERS_CONTENT" "$MANUAL_EDITS" "$QUOTA_HIT")"

git merge --no-ff "$BRANCH_NAME" -m "$MERGE_MSG"
MERGE_SHA="$(git rev-parse --short HEAD)"

# Compile merged changes into obsidian-wiki
if [[ -d "$WIKI_DIR" ]]; then
  echo "=== Compiling ${WO_ID} into ${WIKI_DIR} (Model: ${WIKI_MODEL}) ==="
  T0="$(date +%s)"
  FACTORY_ROLE=wiki \
  GIT_AUTHOR_NAME="Factory Wiki (${WIKI_MODEL})" \
  GIT_AUTHOR_EMAIL="factory-wiki@local" \
  GIT_COMMITTER_NAME="Factory Wiki (${WIKI_MODEL})" \
  GIT_COMMITTER_EMAIL="factory-wiki@local" \
    factory_run_agent "$WIKI_MODEL" \
      "Using obsidian-wiki skills against vault ${WIKI_DIR}, ingest ${WO_FILE} and the merged diff from 'git show --stat HEAD' / 'git diff HEAD~1..HEAD'. Treat ${WIKI_DIR} as the resolved OBSIDIAN_VAULT_PATH directly (do not require .env or the obsidian-wiki CLI binary; edit Markdown files directly). Update affected module/concept pages, refresh index.md, and append a semantic entry to log.md. Do not ask follow-up questions."
  WIKI_ELAPSED="$(( $(date +%s) - T0 ))s"

  factory_assert_hooks_intact
  factory_assert_ancestor "$MERGE_SHA" HEAD "wiki compile"

  if [[ "$WIKI_DIR" != /* ]]; then
    WIKI_VIOLATIONS_COMMITTED="$(git diff --name-only "${MERGE_SHA}..HEAD" -- ":!${WIKI_DIR}")"
    WIKI_VIOLATIONS_DIRTY="$(git status --porcelain -- ":!${WIKI_DIR}")"
  else
    WIKI_VIOLATIONS_COMMITTED="$(git diff --name-only "${MERGE_SHA}..HEAD")"
    WIKI_VIOLATIONS_DIRTY="$(git status --porcelain)"
  fi
  if [[ -n "$WIKI_VIOLATIONS_COMMITTED" || -n "$WIKI_VIOLATIONS_DIRTY" ]]; then
    echo "BOUNDARY VIOLATION: wiki compilation modified files outside ${WIKI_DIR}:" >&2
    [[ -n "$WIKI_VIOLATIONS_COMMITTED" ]] && echo "$WIKI_VIOLATIONS_COMMITTED" >&2
    [[ -n "$WIKI_VIOLATIONS_DIRTY" ]] && echo "$WIKI_VIOLATIONS_DIRTY" >&2
    exit 1
  fi

  if [[ "$WIKI_DIR" != /* ]] && ! git check-ignore -q "$WIKI_DIR" 2>/dev/null; then
    if [[ -n "$(git status --porcelain -- "$WIKI_DIR")" ]]; then
      git add "$WIKI_DIR"
      WIKI_MSG="$(printf "docs(wiki): compile %s into knowledge base\n\nRefs: %s\nSource-Commit: %s\nWiki-Duration: %s" \
        "$WO_ID" "$WO_ID" "$MERGE_SHA" "$WIKI_ELAPSED")"
      FACTORY_ROLE=wiki \
      GIT_AUTHOR_NAME="Factory Wiki (${WIKI_MODEL})" \
      GIT_AUTHOR_EMAIL="factory-wiki@local" \
      GIT_COMMITTER_NAME="Factory Wiki (${WIKI_MODEL})" \
      GIT_COMMITTER_EMAIL="factory-wiki@local" \
        git commit -m "$WIKI_MSG"
    fi
  fi
fi

# Record verification evidence (values snapshotted before the wiki stage)
if [[ -f "$WO_FILE" ]]; then
  sed -i -E "s|^(- \*\*Status:\*\*).*|\1 Done|" "$WO_FILE"
  sed -i -E "s|^- \[ \]|- [x]|" "$WO_FILE"
  sed -i -E "s|^(- \*\*\`\./scripts/verify\.sh\`:\*\*).*|\1 ${VERIFY_SENSOR} (commit \`${VERIFIED_SHA}\`)|" "$WO_FILE"
  sed -i -E "s|^(- \*\*\`/factory-qa\` Verdict:\*\*).*|\1 ${QA_VERDICT} (model: \`${QA_MODEL}\`)|" "$WO_FILE"
  sed -i -E "s|^(- \*\*\`/factory-review\` Verdict:\*\*).*|\1 ${REVIEW_VERDICT} (model: \`${REVIEW_MODEL}\`)|" "$WO_FILE"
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

git add "$WO_FILE" "$RUN_LOG"
LOG_MSG="$(printf "chore(factory): mark %s done and log run\n\nRefs: %s\nMerge-Commit: %s" \
  "$WO_ID" "$WO_ID" "$MERGE_SHA")"
git commit -m "$LOG_MSG"

# Point of no return: DEFAULT_BRANCH now holds the complete shipped state.
# Failures during cleanup/export below must not roll it back.
SHIP_COMMITTED=true

echo "=== Cleaning up worktree, branch, and run logs ==="
git worktree remove "$WORKTREE_DIR"
git branch -d "$BRANCH_NAME"
rm -rf "$LOG_DIR"

# Export a self-contained Git bundle for human pull when running with read-only /repo
BUNDLE_PATH=""
if [[ -d "$FACTORY_OUTBOX_DIR" && -w "$FACTORY_OUTBOX_DIR" ]]; then
  BUNDLE_PATH="${FACTORY_OUTBOX_DIR}/${WO_SLUG}.bundle"
  git bundle create "$BUNDLE_PATH" "$DEFAULT_BRANCH" >/dev/null
  echo "=== Exported verified bundle: ${BUNDLE_PATH} ==="
fi

# Legacy read-write /repo sync (safe no-op in read-only /repo mode)
if [[ -d /repo/.git && -w /repo/.git ]] && [[ -z "$(git -C /repo status --porcelain 2>/dev/null)" ]]; then
  git -C /repo checkout --detach "$DEFAULT_BRANCH" >/dev/null 2>&1 || true
fi

echo "=== Shipped ${WO_ID} locally to ${DEFAULT_BRANCH} ==="
if [[ -n "$BUNDLE_PATH" ]]; then
  echo "To pull into your host repository from the bundle:"
  echo "  git pull ${BUNDLE_PATH} ${DEFAULT_BRANCH}"
else
  echo "When ready to publish: git push origin ${DEFAULT_BRANCH}"
fi
echo "To unpick locally before pushing: git branch ${BRANCH_NAME} ${VERIFIED_SHA} && git reset --hard ${PRE_SHIP_SHA}"
