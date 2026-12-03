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

# Default models per role (run `agy models` to verify exact IDs for your plan).
PLAN_MODEL="${PLAN_MODEL:-gemini-4-neon-high}"
BUILD_MODEL="${BUILD_MODEL:-gemini-pro-orchestrator-neon}"
QA_MODEL="${QA_MODEL:-gemini-4-hydrogen-high}"
REVIEW_MODEL="${REVIEW_MODEL:-claude-sonnet-5-5-medium}"
WIKI_MODEL="${WIKI_MODEL:-gemini-4-hydrogen-high}"

# Resolve trusted system binaries before any untrusted PATH entries (e.g. ~/.local/bin).
_factory_find_system_bin() {
  local name="$1"
  local candidate
  for candidate in "/usr/local/bin/${name}" "/usr/bin/${name}" "/bin/${name}"; do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  command -v "$name" 2>/dev/null || true
}

_FACTORY_GIT_BIN="$(_factory_find_system_bin git)"
_FACTORY_TIMEOUT_BIN="$(_factory_find_system_bin timeout)"

# Demote $HOME/.local/bin to the end of PATH so an agent-written shim there
# cannot shadow system tools (git, timeout, bash) or root-owned /usr/local/bin/agy.
_factory_sanitize_path() {
  [[ -n "${HOME:-}" ]] || return 0
  local local_bin="${HOME%/}/.local/bin"
  local -a parts=()
  local -a kept=()
  local found=0
  local entry
  IFS=':' read -r -a parts <<< "${PATH:-}"
  for entry in "${parts[@]}"; do
    if [[ "$entry" == "$local_bin" || "$entry" == "${local_bin}/" ]]; then
      found=1
    elif [[ -n "$entry" ]]; then
      kept+=("$entry")
    fi
  done
  if (( found == 1 )); then
    kept+=("$local_bin")
    local joined
    joined="$(IFS=':'; printf '%s' "${kept[*]}")"
    export PATH="$joined"
  fi
}
_factory_sanitize_path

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
  ".gitattributes"
  ".gitmodules"
)

if [[ -n "${FACTORY_EXTRA_PROTECTED_PATHS:-}" ]]; then
  _extra_entry=""
  IFS=':' read -r -a _extra_parts <<< "$FACTORY_EXTRA_PROTECTED_PATHS"
  for _extra_entry in "${_extra_parts[@]}"; do
    _extra_entry="${_extra_entry%/}"
    if [[ -n "$_extra_entry" ]]; then
      FACTORY_PROTECTED_PATHS+=("$_extra_entry")
    fi
  done
  unset _extra_entry _extra_parts
fi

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

# Hardened Git invocation for orchestrator inspection & rollback guards:
# bypasses ~/.gitconfig and neutralizes config hooks that can hide dirty files
# or execute arbitrary commands (core.fsmonitor, diff.external, untrackedCache).
factory_guard_git() {
  GIT_CONFIG_GLOBAL=/dev/null \
  GIT_CONFIG_NOSYSTEM=0 \
    "$_FACTORY_GIT_BIN" \
      -c safe.directory='*' \
      -c core.fsmonitor= \
      -c core.untrackedCache=false \
      -c diff.external= \
      -c core.pager=cat \
      -c status.showUntrackedFiles=normal \
      -c core.hooksPath="$HOOKS_DIR" \
      "$@"
}

factory_enforce_hooks_path() {
  local repo_dir="${1:-.}"
  "$_FACTORY_GIT_BIN" -C "$repo_dir" config core.hooksPath "$HOOKS_DIR"
}

factory_assert_hooks_intact() {
  local repo_dir="${1:-.}"
  local current
  current="$("$_FACTORY_GIT_BIN" -C "$repo_dir" config --get core.hooksPath 2>/dev/null || true)"
  if [[ "$current" != "$HOOKS_DIR" ]]; then
    echo "BOUNDARY VIOLATION: core.hooksPath was tampered with (expected '${HOOKS_DIR}', got '${current:-unset}')." >&2
    return 1
  fi
  return 0
}

factory_snapshot_git_config() {
  local repo_dir="${1:-.}"
  "$_FACTORY_GIT_BIN" -C "$repo_dir" -c safe.directory='*' config --list --show-origin 2>/dev/null || true
}

factory_assert_git_config_intact() {
  local before_snapshot="$1"
  local repo_dir="${2:-.}"
  local stage_name="${3:-agent}"
  local after_snapshot
  after_snapshot="$(factory_snapshot_git_config "$repo_dir")"
  if [[ "$before_snapshot" != "$after_snapshot" ]]; then
    echo "BOUNDARY VIOLATION: ${stage_name} modified Git configuration:" >&2
    if command -v diff >/dev/null 2>&1; then
      diff -u <(printf '%s\n' "$before_snapshot") <(printf '%s\n' "$after_snapshot") >&2 || true
    else
      printf '--- before\n%s\n+++ after\n%s\n' "$before_snapshot" "$after_snapshot" >&2
    fi
    return 1
  fi
  return 0
}

factory_assert_ancestor() {
  local base_sha="$1"
  local head_ref="${2:-HEAD}"
  local stage_name="${3:-agent}"
  if ! factory_guard_git merge-base --is-ancestor "$base_sha" "$head_ref"; then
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
  if [[ -z "$_FACTORY_TIMEOUT_BIN" || ! -x "$_FACTORY_TIMEOUT_BIN" ]]; then
    echo "WARNING: 'timeout' not found; running agent without FACTORY_STAGE_TIMEOUT=${FACTORY_STAGE_TIMEOUT}." >&2
    "${cmd[@]}"
    return
  fi

  # Kill the whole agent process group on timeout, escalating to SIGKILL after a grace period.
  local rc=0
  "$_FACTORY_TIMEOUT_BIN" --kill-after="$FACTORY_STAGE_KILL_GRACE" "$FACTORY_STAGE_TIMEOUT" "${cmd[@]}" || rc=$?
  if (( rc == 124 || rc == 137 )); then
    echo "TIMEOUT: agent '${model}' (FACTORY_ROLE=${FACTORY_ROLE:-none}) exceeded FACTORY_STAGE_TIMEOUT=${FACTORY_STAGE_TIMEOUT}." >&2
  fi
  return "$rc"
}

factory_run_role() {
  local role="$1"
  local model="$2"
  local prompt="$3"
  local log_file="${4:-}"
  local author_label

  case "$role" in
    build)  author_label="Factory Build" ;;
    qa)     author_label="Factory QA" ;;
    review) author_label="Factory Review" ;;
    wiki)   author_label="Factory Wiki" ;;
    *)
      echo "Error: Unknown factory role '${role}'." >&2
      return 1
      ;;
  esac

  if [[ -n "$log_file" ]]; then
    FACTORY_ROLE="$role" \
    GIT_AUTHOR_NAME="${author_label} (${model})" \
    GIT_AUTHOR_EMAIL="factory-${role}@local" \
    GIT_COMMITTER_NAME="${author_label} (${model})" \
    GIT_COMMITTER_EMAIL="factory-${role}@local" \
      factory_run_agent "$model" "$prompt" \
      | tee "$log_file"
  else
    FACTORY_ROLE="$role" \
    GIT_AUTHOR_NAME="${author_label} (${model})" \
    GIT_AUTHOR_EMAIL="factory-${role}@local" \
    GIT_COMMITTER_NAME="${author_label} (${model})" \
    GIT_COMMITTER_EMAIL="factory-${role}@local" \
      factory_run_agent "$model" "$prompt"
  fi
}

factory_assert_stage_integrity() {
  local repo_dir="$1"
  local base_sha="$2"
  local git_config_before="$3"
  local stage_name="$4"
  factory_assert_hooks_intact "$repo_dir"
  factory_assert_git_config_intact "$git_config_before" "$repo_dir" "$stage_name"
  (
    cd "$repo_dir" || return 1
    factory_assert_ancestor "$base_sha" HEAD "$stage_name"
  )
}

factory_assert_scope() {
  local base_sha="$1"
  local stage_name="$2"
  local mode="$3"
  shift 3

  local -a pathspecs=()
  local p
  case "$mode" in
    deny)
      pathspecs=("$@")
      ;;
    allow)
      for p in "$@"; do
        pathspecs+=(":!${p}")
      done
      ;;
    readonly)
      ;;
    *)
      echo "Error: Unknown scope mode '${mode}'." >&2
      return 1
      ;;
  esac

  local committed dirty
  if (( ${#pathspecs[@]} > 0 )); then
    committed="$(factory_guard_git diff --name-only "${base_sha}..HEAD" -- "${pathspecs[@]}")"
    dirty="$(factory_guard_git status --porcelain -- "${pathspecs[@]}")"
  else
    committed="$(factory_guard_git diff --name-only "${base_sha}..HEAD")"
    dirty="$(factory_guard_git status --porcelain)"
  fi

  if [[ -n "$committed" || -n "$dirty" ]]; then
    echo "BOUNDARY VIOLATION: ${stage_name} modified files outside allowed scope:" >&2
    [[ -n "$committed" ]] && echo "$committed" >&2
    [[ -n "$dirty" ]] && echo "$dirty" >&2
    return 1
  fi
  return 0
}

factory_repo_relpath() {
  local repo_root="$1"
  local input_path="$2"
  local rel
  if ! rel="$(realpath -m --relative-to="$repo_root" "$input_path" 2>/dev/null)"; then
    echo "Error: Could not resolve path '${input_path}' relative to '${repo_root}'." >&2
    return 1
  fi
  if [[ -z "$rel" || "$rel" == "." || "$rel" == ".." || "$rel" == ../* ]]; then
    echo "Error: Path '${input_path}' is outside repository '${repo_root}'." >&2
    return 1
  fi
  printf '%s\n' "$rel"
}

factory_extract_verdict() {
  local log_file="$1"
  sed 's/[*`\r]//g; s/^[[:space:]]*//; s/[[:space:]]*$//' "$log_file" \
    | awk '
        NF > 0 { last = $0 }
        END {
          if (last ~ /^VERDICT:[[:space:]]*/) {
            sub(/^VERDICT:[[:space:]]*/, "", last)
            print last
          }
        }
      '
}
