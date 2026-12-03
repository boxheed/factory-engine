#!/usr/bin/env bash
# Shared configuration, protected-path definitions, and agent harness boundary
# for all factory-engine scripts and Git hooks.

_COMMON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FACTORY_HOME="${FACTORY_HOME:-$(cd "${_COMMON_DIR}/.." && pwd)}"
HOOKS_DIR="${FACTORY_HOOKS_DIR:-${FACTORY_HOME}/githooks}"
WIKI_DIR="${WIKI_DIR:-docs/wiki}"
WIKI_DIR="${WIKI_DIR%/}"
DEFAULT_BRANCH="${DEFAULT_BRANCH:-main}"
VERIFY_CMD="${VERIFY_CMD:-./scripts/verify.sh}"
FACTORY_OUTBOX_DIR="${FACTORY_OUTBOX_DIR:-/outbox}"

# Portability boundary: override AGY_BIN to swap or stub the coding harness.
AGY_BIN="${AGY_BIN:-agy}"
AGY_FLAGS="${AGY_FLAGS:-}"

# Wall-clock limit for each non-interactive agent stage (GNU timeout duration,
# e.g. "45m", "2h"). Set to 0 or empty to disable.
FACTORY_STAGE_TIMEOUT="${FACTORY_STAGE_TIMEOUT-60m}"
FACTORY_STAGE_KILL_GRACE="${FACTORY_STAGE_KILL_GRACE:-30s}"

# Single source of truth for paths protected from FACTORY_ROLE=build.
# Both githooks/pre-commit and bin/run-wo.sh consume this list.
FACTORY_PROTECTED_PATHS=(
  "AGENTS.md"
  "docs/work-orders"
  "docs/adrs"
  "scripts"
  "tests/acceptance"
  ".github"
  "${WIKI_DIR}"
  ".githooks"
  ".agents"
  ".devcontainer"
  "metrics"
)

factory_is_protected_build_path() {
  local path="$1"
  local protected
  for protected in "${FACTORY_PROTECTED_PATHS[@]}"; do
    protected="${protected%/}"
    if [[ "$path" == "$protected" || "$path" == "${protected}/"* ]]; then
      return 0
    fi
  done
  return 1
}

factory_enforce_hooks_path() {
  local repo_dir="${1:-.}"
  git -C "$repo_dir" config core.hooksPath "$HOOKS_DIR"
}

factory_assert_hooks_intact() {
  local repo_dir="${1:-.}"
  local current
  current="$(git -C "$repo_dir" config --get core.hooksPath 2>/dev/null || true)"
  if [[ "$current" != "$HOOKS_DIR" ]]; then
    echo "BOUNDARY VIOLATION: core.hooksPath was tampered with (expected '${HOOKS_DIR}', got '${current:-unset}')." >&2
    return 1
  fi
  return 0
}

factory_assert_ancestor() {
  local base_sha="$1"
  local head_ref="${2:-HEAD}"
  local stage_name="${3:-agent}"
  if ! git merge-base --is-ancestor "$base_sha" "$head_ref"; then
    echo "BOUNDARY VIOLATION: ${stage_name} rewrote commit history prior to ${base_sha}." >&2
    return 1
  fi
  return 0
}

factory_validate_models() {
  local available model
  available="$("$AGY_BIN" models | awk '{print $1}')"
  for model in "$@"; do
    if ! grep -qxF "$model" <<< "$available"; then
      echo "Error: Model '${model}' was not found in '${AGY_BIN} models'." >&2
      echo "Run '${AGY_BIN} models' to see available IDs." >&2
      return 1
    fi
  done
  return 0
}

factory_launch_interactive() {
  local model="$1"
  "$AGY_BIN" --model "$model"
}

factory_run_agent() {
  local model="$1"
  local prompt="$2"
  local -a extra_flags=()
  if [[ -n "$AGY_FLAGS" ]]; then
    read -r -a extra_flags <<< "$AGY_FLAGS"
  fi
  local -a cmd=("$AGY_BIN" --model "$model" "${extra_flags[@]}" -p "$prompt")

  if [[ -z "$FACTORY_STAGE_TIMEOUT" || "$FACTORY_STAGE_TIMEOUT" == "0" ]]; then
    "${cmd[@]}"
    return
  fi
  if ! command -v timeout >/dev/null 2>&1; then
    echo "WARNING: 'timeout' not found; running agent without FACTORY_STAGE_TIMEOUT=${FACTORY_STAGE_TIMEOUT}." >&2
    "${cmd[@]}"
    return
  fi

  # Kill the whole agent process group on timeout, escalating to SIGKILL after a grace period.
  local rc=0
  timeout --kill-after="$FACTORY_STAGE_KILL_GRACE" "$FACTORY_STAGE_TIMEOUT" "${cmd[@]}" || rc=$?
  if (( rc == 124 || rc == 137 )); then
    echo "TIMEOUT: agent '${model}' (FACTORY_ROLE=${FACTORY_ROLE:-none}) exceeded FACTORY_STAGE_TIMEOUT=${FACTORY_STAGE_TIMEOUT}." >&2
  fi
  return "$rc"
}

factory_extract_verdict() {
  local log_file="$1"
  sed 's/[*`\r]//g; s/^[[:space:]]*//; s/[[:space:]]*$//' "$log_file" \
    | awk -F': *' '/^VERDICT:/ {v=$2} END {print v}'
}
