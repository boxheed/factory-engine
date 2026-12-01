#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: ship-wo.sh <path-to-work-order>"
  echo "Example: ship-wo.sh docs/work-orders/WO-001-csv-export.md"
  exit 1
fi

WO_FILE="$1"
WIKI_DIR="${WIKI_DIR:-docs/wiki}"
WIKI_MODEL="${WIKI_MODEL:-gemini-4-hydrogen-high}"
FACTORY_HOME="${FACTORY_HOME:-/opt/factory}"
HOOKS_DIR="${FACTORY_HOOKS_DIR:-${FACTORY_HOME}/githooks}"
AGY_FLAGS="${AGY_FLAGS:-}"

REPO_ROOT="$(git rev-parse --show-toplevel)"
WO_SLUG="$(basename "$WO_FILE" .md | tr '[:upper:]' '[:lower:]')"
WO_ID="$(basename "$WO_FILE" .md | cut -d'-' -f1-2)"
BRANCH_NAME="feat/${WO_SLUG}"
WORKTREE_DIR="${REPO_ROOT}/.worktrees/${WO_SLUG}"
LOG_DIR="${REPO_ROOT}/.worktrees/.logs/${WO_SLUG}"
TRAILERS_FILE="${LOG_DIR}/trailers.txt"
RUN_LOG="metrics/run-log.md"

# Portability boundary: swap these two functions to change coding harness
validate_model() {
  local available
  available="$(agy models | awk '{print $1}')"
  if ! grep -qxF "$WIKI_MODEL" <<< "$available"; then
    echo "Error: Model '${WIKI_MODEL}' was not found in 'agy models'." >&2
    echo "Run 'agy models' to see available IDs." >&2
    exit 1
  fi
}

run_wiki_agent() {
  local prompt="$1"
  # shellcheck disable=SC2086
  agy --model "$WIKI_MODEL" $AGY_FLAGS -p "$prompt"
}

# Ensure role-aware Git hooks are active
git config core.hooksPath "$HOOKS_DIR"

# Pre-flight checks
CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$CURRENT_BRANCH" != "main" ]]; then
  echo "Error: Run ship-wo.sh from 'main' (currently on '${CURRENT_BRANCH}')." >&2
  exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
  echo "Error: Working tree on 'main' has uncommitted changes. Commit or stash them first." >&2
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
  validate_model
fi

echo "=== Diff Summary (main...${BRANCH_NAME}) ==="
git diff --stat "main...${BRANCH_NAME}"

echo ""
echo "=== Factory Provenance ==="
cat "$TRAILERS_FILE"

echo ""
read -r -p "View full diff before deciding? [y/N] " SHOW_DIFF
if [[ "$SHOW_DIFF" =~ ^[Yy]$ ]]; then
  git diff "main...${BRANCH_NAME}"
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
read -r -p "Merge ${BRANCH_NAME} into local main, compile to wiki, and clean up? [y/N] " CONFIRM
if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
  echo "Aborted. Worktree left intact at ${WORKTREE_DIR}."
  exit 0
fi

PRE_SHIP_SHA="$(git rev-parse --short HEAD)"

MERGE_MSG="$(printf "feat: merge %s (%s)\n\n%s\nManual-Edits: %s\nQuota-Hit: %s" \
  "$WO_ID" "$WO_SLUG" "$(cat "$TRAILERS_FILE")" "$MANUAL_EDITS" "$QUOTA_HIT")"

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
    run_wiki_agent \
      "Using obsidian-wiki skills against vault ${WIKI_DIR}, ingest ${WO_FILE} and the merged diff from 'git show --stat HEAD' / 'git diff HEAD~1..HEAD'. Treat ${WIKI_DIR} as the resolved OBSIDIAN_VAULT_PATH directly (do not require .env or the obsidian-wiki CLI binary; edit Markdown files directly). Update affected module/concept pages, refresh index.md, and append a semantic entry to log.md. Do not ask follow-up questions."
  WIKI_ELAPSED="$(( $(date +%s) - T0 ))s"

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

# Log telemetry row and record verification evidence
ATTEMPTS="$(awk -F': *' '/^Factory-Attempts:/ {print $2}' "$TRAILERS_FILE")"
DURATIONS="$(awk -F': *' '/^Stage-Durations:/ {print $2}' "$TRAILERS_FILE")"
VERIFY_SENSOR="$(awk -F': *' '/^Verify-Sensor:/ {print $2}' "$TRAILERS_FILE")"
QA_VERDICT="$(awk -F': *' '/^QA-Verdict:/ {print $2}' "$TRAILERS_FILE")"
QA_MODEL="$(awk -F': *' '/^QA-Model:/ {print $2}' "$TRAILERS_FILE")"
REVIEW_VERDICT="$(awk -F': *' '/^Review-Verdict:/ {print $2}' "$TRAILERS_FILE")"
REVIEW_MODEL="$(awk -F': *' '/^Review-Model:/ {print $2}' "$TRAILERS_FILE")"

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

echo "=== Cleaning up worktree, branch, and run logs ==="
git worktree remove "$WORKTREE_DIR"
git branch -d "$BRANCH_NAME"
rm -rf "$LOG_DIR"

if [[ -d /repo/.git ]] && [[ -z "$(git -C /repo status --porcelain 2>/dev/null)" ]]; then
  git -C /repo checkout --detach main >/dev/null 2>&1 || true
fi

echo "=== Shipped ${WO_ID} locally to main ==="
echo "When ready to publish: git push origin main"
echo "To unpick locally before pushing: git branch ${BRANCH_NAME} ${VERIFIED_SHA} && git reset --hard ${PRE_SHIP_SHA}"