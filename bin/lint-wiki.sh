#!/usr/bin/env bash
set -euo pipefail

FIX_MODE=false
if [[ "${1:-}" == "--fix" ]]; then
  FIX_MODE=true
elif [[ $# -gt 0 ]]; then
  echo "Usage: lint-wiki.sh [--fix]" >&2
  echo "  Default: read-only health report (contradictions, stale claims, orphans, duplicates)" >&2
  echo "  --fix:   apply safe cleanups (dedup, cross-links, index refresh) without committing" >&2
  exit 1
fi

WIKI_DIR="${WIKI_DIR:-docs/wiki}"
WIKI_MODEL="${WIKI_MODEL:-gemini-4-hydrogen-high}"
FACTORY_HOME="${FACTORY_HOME:-/opt/factory}"
HOOKS_DIR="${FACTORY_HOOKS_DIR:-${FACTORY_HOME}/githooks}"
AGY_FLAGS="${AGY_FLAGS:-}"

if [[ ! -d "$WIKI_DIR" ]]; then
  echo "Error: Wiki directory not found at ${WIKI_DIR}." >&2
  exit 1
fi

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

REPO_ROOT="$(git rev-parse --show-toplevel)"
git config core.hooksPath "$HOOKS_DIR"

validate_model

if [[ "$FIX_MODE" == true ]]; then
  if [[ -n "$(git status --porcelain 2>/dev/null || true)" ]]; then
    echo "Error: Working tree has uncommitted changes. Commit or stash them before running --fix." >&2
    exit 1
  fi

  PRE_LINT_SHA="$(git rev-parse HEAD)"

  echo "=== Running obsidian-wiki lint + fix on ${WIKI_DIR} (Model: ${WIKI_MODEL}) ==="
  FACTORY_ROLE=wiki \
  GIT_AUTHOR_NAME="Factory Wiki (${WIKI_MODEL})" \
  GIT_AUTHOR_EMAIL="factory-wiki@local" \
  GIT_COMMITTER_NAME="Factory Wiki (${WIKI_MODEL})" \
  GIT_COMMITTER_EMAIL="factory-wiki@local" \
    run_wiki_agent \
      "Using obsidian-wiki skills against vault ${WIKI_DIR}, run lint, dedup, and cross-linker checks. Treat ${WIKI_DIR} as the resolved OBSIDIAN_VAULT_PATH directly (do not require .env or the obsidian-wiki CLI binary). Apply safe fixes (broken links, missing index.md entries, duplicate stubs), log the maintenance pass in log.md, and list any contradictions or stale architectural claims that need human review. Do not ask follow-up questions."

  if [[ "$WIKI_DIR" != /* ]]; then
    LINT_VIOLATIONS_COMMITTED="$(git diff --name-only "${PRE_LINT_SHA}..HEAD" -- ":!${WIKI_DIR}")"
    LINT_VIOLATIONS_DIRTY="$(git status --porcelain -- ":!${WIKI_DIR}")"
  else
    LINT_VIOLATIONS_COMMITTED="$(git diff --name-only "${PRE_LINT_SHA}..HEAD")"
    LINT_VIOLATIONS_DIRTY="$(git status --porcelain)"
  fi
  if [[ -n "$LINT_VIOLATIONS_COMMITTED" || -n "$LINT_VIOLATIONS_DIRTY" ]]; then
    echo "BOUNDARY VIOLATION: wiki lint --fix modified files outside ${WIKI_DIR}:" >&2
    [[ -n "$LINT_VIOLATIONS_COMMITTED" ]] && echo "$LINT_VIOLATIONS_COMMITTED" >&2
    [[ -n "$LINT_VIOLATIONS_DIRTY" ]] && echo "$LINT_VIOLATIONS_DIRTY" >&2
    exit 1
  fi

  echo ""
  echo "=== Diff Summary ==="
  git diff --stat "$WIKI_DIR" 2>/dev/null || true
  echo ""
  echo "Inspect with 'git diff ${WIKI_DIR}', then commit manually if happy:"
  echo "  git add ${WIKI_DIR} && git commit -m 'chore(wiki): lint and cross-link'"
else
  PRE_LINT_SHA="$(git rev-parse HEAD)"
  PRE_LINT_STATUS="$(git status --porcelain)"

  echo "=== Running read-only obsidian-wiki health check on ${WIKI_DIR} (Model: ${WIKI_MODEL}) ==="
  FACTORY_ROLE=review \
    run_wiki_agent \
      "Using obsidian-wiki skills against vault ${WIKI_DIR}, run a READ-ONLY lint, dedup, and cross-linker audit. Treat ${WIKI_DIR} as the resolved OBSIDIAN_VAULT_PATH directly (do not require .env or the obsidian-wiki CLI binary). Do NOT modify any files. Report: (1) contradictions or claims superseded by recent code, (2) duplicate or overlapping pages, (3) orphan pages missing from index.md or lacking cross-links. Do not ask follow-up questions."

  if [[ "$(git rev-parse HEAD)" != "$PRE_LINT_SHA" || "$(git status --porcelain)" != "$PRE_LINT_STATUS" ]]; then
    echo "BOUNDARY VIOLATION: read-only wiki health check modified files." >&2
    exit 1
  fi
fi