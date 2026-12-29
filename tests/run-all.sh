#!/usr/bin/env bash
# Single entrypoint for all fast local static checks and unit/integration tests.

set -euo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SUITES=(
  "${TESTS_DIR}/lint.sh"
  "${TESTS_DIR}/test-hooks.sh"
  "${TESTS_DIR}/test-pipeline.sh"
  "${TESTS_DIR}/test-workspace.sh"
  "${TESTS_DIR}/test-clean.sh"
  "${TESTS_DIR}/test-usability.sh"
)

for suite in "${SUITES[@]}"; do
  echo ""
  bash "$suite"
done

echo ""
echo "=== ALL LOCAL TEST SUITES PASSED ==="
