#!/usr/bin/env bash
# Shared test assertions and ephemeral Git repository helpers.

set -euo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export ENGINE_ROOT
ENGINE_ROOT="$(cd "${TESTS_DIR}/.." && pwd)"

PASS_COUNT=0
FAIL_COUNT=0
TEST_TMP_DIRS=()

cleanup_test_dirs() {
  local d
  for d in "${TEST_TMP_DIRS[@]:-}"; do
    if [[ -n "$d" && -d "$d" ]]; then
      chmod -R u+w "$d" 2>/dev/null || true
      rm -rf "$d"
    fi
  done
}
trap cleanup_test_dirs EXIT

make_temp_dir() {
  local dir
  dir="$(mktemp -d)"
  TEST_TMP_DIRS+=("$dir")
  printf '%s\n' "$dir"
}

init_git_repo() {
  local dir="$1"
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  git -C "$dir" config user.name "Test User"
  git -C "$dir" config user.email "test@local"
  git -C "$dir" config commit.gpgsign false
}

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf '  PASS: %s\n' "$1"
}

fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  printf '  FAIL: %s\n' "$1" >&2
}

assert_eq() {
  local actual="$1"
  local expected="$2"
  local msg="$3"
  if [[ "$actual" == "$expected" ]]; then
    pass "$msg"
  else
    fail "$msg (expected='${expected}', actual='${actual}')"
  fi
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local msg="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    pass "$msg"
  else
    fail "$msg (missing substring: '${needle}')"
  fi
}

assert_file_exists() {
  local path="$1"
  local msg="$2"
  if [[ -f "$path" ]]; then
    pass "$msg"
  else
    fail "$msg (file not found: '${path}')"
  fi
}

assert_dir_missing() {
  local path="$1"
  local msg="$2"
  if [[ ! -d "$path" ]]; then
    pass "$msg"
  else
    fail "$msg (directory still exists: '${path}')"
  fi
}

finish_tests() {
  local suite="$1"
  printf '[%s] %d passed, %d failed\n' "$suite" "$PASS_COUNT" "$FAIL_COUNT"
  if (( FAIL_COUNT > 0 )); then
    exit 1
  fi
}
