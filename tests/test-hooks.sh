#!/usr/bin/env bash
# Unit tests for githooks/pre-commit role-based path enforcement.

set -euo pipefail

# shellcheck source=tests/test-helpers.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-helpers.sh"

echo "=== Testing githooks/pre-commit ==="

TMP="$(make_temp_dir)"
REPO="${TMP}/repo"
init_git_repo "$REPO"
git -C "$REPO" config core.hooksPath "${ENGINE_ROOT}/githooks"

# Helper to stage a file and test commit outcome
try_commit() {
  local role="$1"
  local rel_path="$2"
  local extra_wiki_dir="${3:-}"

  mkdir -p "${REPO}/$(dirname "$rel_path")"
  printf 'change %s\n' "$(date +%s%N)" >> "${REPO}/${rel_path}"
  git -C "$REPO" add "$rel_path"

  local status=0
  if [[ -n "$extra_wiki_dir" ]]; then
    FACTORY_ROLE="$role" WIKI_DIR="$extra_wiki_dir" \
      git -C "$REPO" commit -q -m "test: ${role:-human} touch ${rel_path}" >/dev/null 2>&1 || status=$?
  else
    FACTORY_ROLE="$role" \
      git -C "$REPO" commit -q -m "test: ${role:-human} touch ${rel_path}" >/dev/null 2>&1 || status=$?
  fi

  if (( status != 0 )); then
    git -C "$REPO" reset -q HEAD -- "$rel_path" >/dev/null 2>&1 || true
    git -C "$REPO" checkout -- "$rel_path" >/dev/null 2>&1 || rm -f "${REPO}/${rel_path}"
  fi
  return "$status"
}

# 1. Human (empty FACTORY_ROLE) can commit anywhere including protected paths
if try_commit "" "AGENTS.md"; then
  pass "human can commit AGENTS.md"
else
  fail "human was blocked from committing AGENTS.md"
fi

if try_commit "" "scripts/verify.sh"; then
  pass "human can commit scripts/verify.sh"
else
  fail "human was blocked from committing scripts/verify.sh"
fi

# 2. FACTORY_ROLE=review is strictly read-only
if try_commit "review" "src/app.js"; then
  fail "review role was allowed to commit"
else
  pass "review role blocked from committing"
fi

# 3. FACTORY_ROLE=build allowed in src/, blocked in every protected path
if try_commit "build" "src/app.js"; then
  pass "build role allowed to commit src/app.js"
else
  fail "build role blocked from committing src/app.js"
fi

PROTECTED_SAMPLES=(
  "AGENTS.md"
  "docs/work-orders/WO-001-test.md"
  "docs/adrs/ADR-001.md"
  "scripts/verify.sh"
  "tests/acceptance/smoke.sh"
  ".github/workflows/ci.yml"
  "docs/wiki/index.md"
  ".githooks/pre-commit"
  ".agents/rules.md"
  ".devcontainer/devcontainer.json"
  "metrics/run-log.md"
  ".gitattributes"
  ".gitmodules"
)

for p in "${PROTECTED_SAMPLES[@]}"; do
  if try_commit "build" "$p"; then
    fail "build role was allowed to commit protected path: ${p}"
  else
    pass "build role blocked from protected path: ${p}"
  fi
done

# 4. Custom WIKI_DIR respected by build and wiki roles
if try_commit "build" "custom/kb/page.md" "custom/kb"; then
  fail "build role allowed to commit custom WIKI_DIR"
else
  pass "build role blocked from custom WIKI_DIR"
fi

# 4b. FACTORY_EXTRA_PROTECTED_PATHS blocks build role on project-specified paths
if FACTORY_EXTRA_PROTECTED_PATHS="config/lock.json:package.json" try_commit "build" "config/lock.json"; then
  fail "build role allowed to commit FACTORY_EXTRA_PROTECTED_PATHS entry (config/lock.json)"
else
  pass "build role blocked from FACTORY_EXTRA_PROTECTED_PATHS entry (config/lock.json)"
fi

if FACTORY_EXTRA_PROTECTED_PATHS="config/lock.json:package.json" try_commit "build" "package.json"; then
  fail "build role allowed to commit FACTORY_EXTRA_PROTECTED_PATHS entry (package.json)"
else
  pass "build role blocked from FACTORY_EXTRA_PROTECTED_PATHS entry (package.json)"
fi

if try_commit "wiki" "custom/kb/page.md" "custom/kb"; then
  pass "wiki role allowed to commit inside custom WIKI_DIR"
else
  fail "wiki role blocked from custom WIKI_DIR"
fi

# 5. FACTORY_ROLE=qa allowed only in tests/acceptance/
if try_commit "qa" "tests/acceptance/wo001.sh"; then
  pass "qa role allowed in tests/acceptance/"
else
  fail "qa role blocked from tests/acceptance/"
fi

if try_commit "qa" "src/app.js"; then
  fail "qa role allowed outside tests/acceptance/"
else
  pass "qa role blocked outside tests/acceptance/"
fi

# 6. FACTORY_ROLE=wiki allowed only in docs/wiki/
if try_commit "wiki" "docs/wiki/concepts/arch.md"; then
  pass "wiki role allowed in docs/wiki/"
else
  fail "wiki role blocked from docs/wiki/"
fi

if try_commit "wiki" "src/app.js"; then
  fail "wiki role allowed outside docs/wiki/"
else
  pass "wiki role blocked outside docs/wiki/"
fi

# 7. Unrecognised FACTORY_ROLE fails closed
if try_commit "superadmin" "src/app.js"; then
  fail "unknown FACTORY_ROLE was allowed to commit"
else
  pass "unknown FACTORY_ROLE blocked"
fi

finish_tests "test-hooks"
