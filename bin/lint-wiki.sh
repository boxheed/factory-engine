#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

FIX_MODE=false
if [[ "${1:-}" == "--fix" ]]; then
  FIX_MODE=true
elif [[ $# -gt 0 ]]; then
  echo "Usage: lint-wiki.sh [--fix]" >&2
  echo "  Default: read-only health report (contradictions, stale claims, orphans, duplicates)" >&2
  echo "  --fix:   apply safe cleanups (dedup, cross-links, index refresh) without committing" >&2
  exit 1
fi

REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel)"
cd "$REPO_ROOT"

if [[ ! -d "$WIKI_DIR" ]]; then
  echo "Error: Wiki directory not found at ${WIKI_DIR}." >&2
  exit 1
fi

factory_enforce_hooks_path
factory_validate_models "$WIKI_MODEL"

if [[ "$FIX_MODE" == true ]]; then
  if [[ -n "$(factory_guard_git status --porcelain 2>/dev/null || true)" ]]; then
    echo "Error: Working tree has uncommitted changes. Commit or stash them before running --fix." >&2
    exit 1
  fi

  PRE_LINT_SHA="$(factory_guard_git rev-parse HEAD)"
  GIT_CFG_BEFORE="$(factory_snapshot_git_config .)"

  echo "=== Running obsidian-wiki lint + fix on ${WIKI_DIR} (Model: ${WIKI_MODEL}) ==="
  factory_run_role wiki "$WIKI_MODEL" \
    "Using obsidian-wiki skills against vault ${WIKI_DIR}, run lint, dedup, and cross-linker checks. Treat ${WIKI_DIR} as the resolved OBSIDIAN_VAULT_PATH directly (do not require .env or the obsidian-wiki CLI binary). Apply safe fixes (broken links, missing index.md entries, duplicate stubs), log the maintenance pass in log.md, and list any contradictions or stale architectural claims that need human review. Do not ask follow-up questions."

  factory_assert_stage_integrity . "$PRE_LINT_SHA" "$GIT_CFG_BEFORE" "wiki lint --fix"
  if [[ "$WIKI_DIR" != /* ]]; then
    factory_assert_scope "$PRE_LINT_SHA" "wiki lint --fix" allow "$WIKI_DIR"
  else
    factory_assert_scope "$PRE_LINT_SHA" "wiki lint --fix" readonly
  fi

  echo ""
  echo "=== Diff Summary ==="
  factory_guard_git diff --stat "$WIKI_DIR" 2>/dev/null || true
  echo ""
  echo "Inspect with 'git diff ${WIKI_DIR}', then commit manually if happy:"
  echo "  git add ${WIKI_DIR} && git commit -m 'chore(wiki): lint and cross-link'"
  echo "  export-outbox.sh --name wiki-lint"
else
  PRE_LINT_SHA="$(factory_guard_git rev-parse HEAD)"
  PRE_LINT_STATUS="$(factory_guard_git status --porcelain)"
  GIT_CFG_BEFORE="$(factory_snapshot_git_config .)"

  echo "=== Running read-only obsidian-wiki health check on ${WIKI_DIR} (Model: ${WIKI_MODEL}) ==="
  factory_run_role review "$WIKI_MODEL" \
    "Using obsidian-wiki skills against vault ${WIKI_DIR}, run a READ-ONLY lint, dedup, and cross-linker audit. Treat ${WIKI_DIR} as the resolved OBSIDIAN_VAULT_PATH directly (do not require .env or the obsidian-wiki CLI binary). Do NOT modify any files. Report: (1) contradictions or claims superseded by recent code, (2) duplicate or overlapping pages, (3) orphan pages missing from index.md or lacking cross-links. Do not ask follow-up questions."

  factory_assert_stage_integrity . "$PRE_LINT_SHA" "$GIT_CFG_BEFORE" "wiki health check"
  if [[ "$(factory_guard_git rev-parse HEAD)" != "$PRE_LINT_SHA" || "$(factory_guard_git status --porcelain)" != "$PRE_LINT_STATUS" ]]; then
    echo "BOUNDARY VIOLATION: read-only wiki health check modified files." >&2
    exit 1
  fi
fi
