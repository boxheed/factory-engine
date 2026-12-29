#!/usr/bin/env bash
# Shared configuration, protected-path definitions, and agent harness boundary
# for all factory-engine scripts and Git hooks.

_COMMON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FACTORY_HOME="${FACTORY_HOME:-$(cd "${_COMMON_DIR}/.." && pwd)}"
HOOKS_DIR="${FACTORY_HOOKS_DIR:-${FACTORY_HOME}/githooks}"
WIKI_DIR="${WIKI_DIR:-docs/wiki}"
WIKI_DIR="${WIKI_DIR%/}"
_FACTORY_DEFAULT_BRANCH_EXPLICIT="${DEFAULT_BRANCH:+1}"
DEFAULT_BRANCH="${DEFAULT_BRANCH:-main}"
VERIFY_CMD="${VERIFY_CMD:-./scripts/verify.sh}"
FACTORY_OUTBOX_DIR="${FACTORY_OUTBOX_DIR:-/outbox}"

# Portability boundary: override AGY_BIN to swap or stub the coding harness.
# Headless stages (-p) run inside Ring-0 container/UID isolation without an
# interactive TTY, so auto-approve tool permissions by default (set AGY_FLAGS=""
# to disable or override for a custom AGY_BIN).
AGY_BIN="${AGY_BIN:-agy}"
AGY_FLAGS="${AGY_FLAGS---dangerously-skip-permissions}"

# Per-stage UID isolation (Option A1): auto | 1 | 0
FACTORY_ISOLATE_UID="${FACTORY_ISOLATE_UID:-auto}"
FACTORY_RUN_STAGE_BIN="${FACTORY_RUN_STAGE_BIN:-/usr/local/libexec/factory/run-stage}"
FACTORY_AUTH_COPY_PATHS="${FACTORY_AUTH_COPY_PATHS:-.gemini/antigravity-cli:.gemini/oauth_creds.json:.gemini/google_accounts.json:.config/antigravity}"
# Per-role persistent toolchain caches (/var/cache/factory/{build,qa}): 1 | 0
FACTORY_STAGE_CACHE="${FACTORY_STAGE_CACHE:-1}"

# Orchestrator-private HMAC key used to sign/verify trailers.txt
FACTORY_HMAC_KEY_FILE="${FACTORY_HMAC_KEY_FILE:-${HOME:-/tmp}/.factory/hmac.key}"
FACTORY_REQUIRE_HMAC="${FACTORY_REQUIRE_HMAC:-1}"

# Default max attempts per run-wo.sh invocation (overridable via --max-attempts N)
FACTORY_MAX_ATTEMPTS="${FACTORY_MAX_ATTEMPTS:-3}"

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
# Periodic stderr progress heartbeat interval (seconds) during non-interactive
# agent stages. Set to 0 or empty to disable.
FACTORY_HEARTBEAT_INTERVAL="${FACTORY_HEARTBEAT_INTERVAL:-30}"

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

factory_uid_isolation_enabled() {
  case "$FACTORY_ISOLATE_UID" in
    0|false|no)
      return 1
      ;;
    1|true|yes)
      if [[ -x "$FACTORY_RUN_STAGE_BIN" ]] && command -v sudo >/dev/null 2>&1 \
        && sudo -n -u factory-review "$FACTORY_RUN_STAGE_BIN" --probe >/dev/null 2>&1; then
        return 0
      fi
      echo "ERROR: FACTORY_ISOLATE_UID=${FACTORY_ISOLATE_UID} requested, but '${FACTORY_RUN_STAGE_BIN}' is not runnable via sudo." >&2
      exit 1
      ;;
    auto)
      if [[ -x "$FACTORY_RUN_STAGE_BIN" ]] && command -v sudo >/dev/null 2>&1 \
        && sudo -n -u factory-review "$FACTORY_RUN_STAGE_BIN" --probe >/dev/null 2>&1; then
        return 0
      fi
      return 1
      ;;
    *)
      echo "ERROR: Invalid FACTORY_ISOLATE_UID='${FACTORY_ISOLATE_UID}' (expected auto, 1, or 0)." >&2
      exit 1
      ;;
  esac
}

factory_stage_user_for_role() {
  case "$1" in
    build|qa|review|wiki)
      printf 'factory-%s\n' "$1"
      ;;
    *)
      echo "Error: Unknown factory role '${1}'." >&2
      return 1
      ;;
  esac
}

factory_cleanup_stage_dir() {
  local dir="$1"
  shift
  factory_uid_isolation_enabled || return 0
  [[ -d "$dir" ]] || return 0
  local abs_dir
  abs_dir="$(cd "$dir" && pwd)"
  local -a roles=("$@")
  if (( ${#roles[@]} == 0 )); then
    roles=(build qa wiki)
  fi
  local r stage_user
  for r in "${roles[@]}"; do
    stage_user="$(factory_stage_user_for_role "$r")"
    sudo -n -u "$stage_user" "$FACTORY_RUN_STAGE_BIN" --cleanup --workdir "$abs_dir" >/dev/null 2>&1 || true
  done
}

factory_clear_stage_caches() {
  if ! factory_uid_isolation_enabled; then
    echo "Note: Per-role stage caches require UID-isolated container mode (FACTORY_ISOLATE_UID active); nothing to clear."
    return 0
  fi
  local r stage_user
  for r in build qa; do
    stage_user="$(factory_stage_user_for_role "$r")"
    sudo -n -u "$stage_user" "$FACTORY_RUN_STAGE_BIN" --clear-cache --role "$r"
  done
}

factory_validate_wo_slug() {
  local slug="${1:-}"
  if [[ -z "$slug" || "$slug" == "." || "$slug" == ".." || "$slug" == ".logs" \
    || "$slug" == *".."* || "$slug" == *"/"* || "$slug" == *"\\"* \
    || ! "$slug" =~ ^[a-z0-9][a-z0-9._-]*$ ]]; then
    echo "Error: Invalid Work Order slug '${slug}'." >&2
    return 1
  fi
  return 0
}

factory_worktree_lock_held() {
  local repo_root="$1"
  local wo_slug="$2"
  factory_validate_wo_slug "$wo_slug" || return 1

  local log_dir="${repo_root}/.worktrees/.logs/${wo_slug}"
  local lock_file="${log_dir}/.lock"
  if [[ -d "$log_dir" && ! -L "$log_dir" && -f "$lock_file" && ! -L "$lock_file" ]] \
    && command -v flock >/dev/null 2>&1; then
    local lock_fd=""
    if [[ -r "$lock_file" ]]; then
      exec {lock_fd}<"$lock_file"
    else
      exec {lock_fd}<>"$lock_file"
    fi
    if ! flock -n "$lock_fd"; then
      exec {lock_fd}>&-
      return 0
    fi
    exec {lock_fd}>&-
  fi
  return 1
}

_factory_restore_owner_perms() {
  local target_dir="$1"
  local owner="$2"
  find "$target_dir" ! -type l -user "$owner" -type d ! -perm -u=rwx -exec chmod a-t,u+rwx {} \; 2>/dev/null || true
  find "$target_dir" ! -type l -user "$owner" -type d -exec chmod a-t,u+rwx {} + 2>/dev/null || true
  find "$target_dir" ! -type l -user "$owner" -type f -exec chmod u+rw {} + 2>/dev/null || true
}

factory_clean_worktree() {
  local repo_root="${1:-}"
  local wo_slug="${2:-}"
  if [[ -z "$repo_root" || ! -d "$repo_root" ]]; then
    echo "Error: Invalid repository root '${repo_root}'." >&2
    return 1
  fi
  factory_validate_wo_slug "$wo_slug" || return 1

  local worktree_dir="${repo_root}/.worktrees/${wo_slug}"
  local log_dir="${repo_root}/.worktrees/.logs/${wo_slug}"
  local lock_file="${log_dir}/.lock"
  local lock_fd=""

  if [[ -d "$log_dir" && ! -L "$log_dir" ]] && command -v flock >/dev/null 2>&1; then
    if [[ -O "$log_dir" ]]; then
      chmod u+rwx "$log_dir" 2>/dev/null || true
    fi
    if [[ -f "$lock_file" && ! -L "$lock_file" && -O "$lock_file" ]]; then
      chmod u+rw "$lock_file" 2>/dev/null || true
    fi
    exec {lock_fd}<>"$lock_file"
    if ! flock -n "$lock_fd"; then
      exec {lock_fd}>&-
      echo "Error: Another factory operation is currently running for '${wo_slug}' (lock held at ${lock_file})." >&2
      return 1
    fi
  fi

  local rc=0
  local owner
  owner="$(id -un)"

  if [[ -L "$worktree_dir" ]]; then
    rm -f "$worktree_dir" || rc=$?
  elif [[ -d "$worktree_dir" ]]; then
    if [[ -O "$worktree_dir" ]]; then
      chmod a-t,u+rwx "$worktree_dir" 2>/dev/null || true
    fi
    factory_cleanup_stage_dir "$worktree_dir" build qa
    _factory_restore_owner_perms "$worktree_dir" "$owner"
    rm -rf "$worktree_dir" || rc=$?
  fi

  if [[ -n "$lock_fd" ]]; then
    exec {lock_fd}>&-
    lock_fd=""
  fi

  if (( rc == 0 )); then
    if [[ -L "$log_dir" ]]; then
      rm -f "$log_dir" || rc=$?
    elif [[ -d "$log_dir" ]]; then
      _factory_restore_owner_perms "$log_dir" "$owner"
      rm -rf "$log_dir" || rc=$?
    fi
  fi

  return "$rc"
}

factory_prepare_clone_git_perms() {
  local clone_dir="$1"
  local role="$2"
  local stage_user owner
  stage_user="$(factory_stage_user_for_role "$role")" || return 1
  owner="$(id -un)"
  local git_dir="${clone_dir}/.git"
  [[ -d "$git_dir" ]] || return 0

  # Recover from any prior interrupted/crashed stage: sync leftover stage-index/index
  # back into .git/index and remove stage-index so recreation produces orchestrator-owned files.
  factory_sync_clone_index "$clone_dir"

  # Keep immutable git control files owned by orchestrator and non-writable to stages
  local f
  for f in "${git_dir}/config" "${git_dir}/HEAD" "${git_dir}/packed-refs"; do
    if [[ -f "$f" && ! -L "$f" ]]; then
      chgrp "$owner" "$f" 2>/dev/null || true
      chmod 0644 "$f" 2>/dev/null || true
    fi
  done
  if [[ -d "${git_dir}/hooks" && ! -L "${git_dir}/hooks" ]]; then
    find "${git_dir}/hooks" ! -type l -user "$owner" -exec chgrp "$owner" {} + 2>/dev/null || true
    find "${git_dir}/hooks" ! -type l -user "$owner" -type d -exec chmod 0555 {} + 2>/dev/null || true
    find "${git_dir}/hooks" ! -type l -user "$owner" -type f -exec chmod 0444 {} + 2>/dev/null || true
  fi

  if [[ "$role" == "review" || "$role" == "wiki" ]]; then
    find "$git_dir" ! -type l -user "$owner" -exec chgrp "$owner" {} + 2>/dev/null || true
    find "$git_dir" ! -type l -user "$owner" -exec chmod g-w,o-w {} + 2>/dev/null || true
    return 0
  fi

  # Sticky .git/ lets build/qa create COMMIT_EDITMSG and objects without being able
  # to unlink or replace config, HEAD, hooks, or the main index file.
  chgrp factory-agents "$git_dir"
  chmod 1775 "$git_dir"

  if [[ -d "${git_dir}/objects" ]]; then
    find "${git_dir}/objects" ! -type l -user "$owner" -exec chgrp factory-agents {} +
    find "${git_dir}/objects" ! -type l -user "$owner" -type d -exec chmod 2775 {} +
    find "${git_dir}/objects" ! -type l -user "$owner" -type f -exec chmod u+rw,g+rw,o-w {} +
  fi

  mkdir -p "${git_dir}/refs/heads/feat"
  chgrp "$owner" "${git_dir}/refs" "${git_dir}/refs/heads"
  chmod 0755 "${git_dir}/refs" "${git_dir}/refs/heads"
  chgrp "$stage_user" "${git_dir}/refs/heads/feat"
  chmod 2775 "${git_dir}/refs/heads/feat"

  rm -f "${git_dir}/refs/heads/feat/"*.lock

  local ref_file tmp_ref
  for ref_file in "${git_dir}/refs/heads/feat/"*; do
    [[ -f "$ref_file" && ! -L "$ref_file" ]] || continue
    tmp_ref="$(mktemp "${ref_file}.tmp.XXXXXX")"
    cat "$ref_file" > "$tmp_ref"
    rm -f "$ref_file"
    mv "$tmp_ref" "$ref_file"
    chgrp "$stage_user" "$ref_file"
    chmod 0664 "$ref_file"
  done

  rm -rf "${git_dir}/logs" "${git_dir}/COMMIT_EDITMSG" "${git_dir}/stage-index"
  mkdir -p "${git_dir}/stage-index"
  cp -f "${git_dir}/index" "${git_dir}/stage-index/index"
  chgrp -R "$stage_user" "${git_dir}/stage-index"
  chmod 2775 "${git_dir}/stage-index"
  chmod 0664 "${git_dir}/stage-index/index"
}

factory_sync_clone_index() {
  local clone_dir="$1"
  local git_dir="${clone_dir}/.git"
  local stage_index_dir="${git_dir}/stage-index"
  local stage_index_file="${stage_index_dir}/index"
  if [[ -d "$stage_index_dir" && ! -L "$stage_index_dir" && -f "$stage_index_file" && ! -L "$stage_index_file" ]]; then
    local tmp_index
    tmp_index="$(mktemp "${git_dir}/index.tmp.XXXXXX")"
    cp -f "$stage_index_file" "$tmp_index"
    chmod 0644 "$tmp_index"
    mv -f "$tmp_index" "${git_dir}/index"
  fi
  rm -rf "$stage_index_dir" "${git_dir}/COMMIT_EDITMSG"
}

factory_prepare_stage_perms() {
  local target_dir="$1"
  local role="$2"
  local stage_user owner
  stage_user="$(factory_stage_user_for_role "$role")" || return 1
  owner="$(id -un)"

  factory_cleanup_stage_dir "$target_dir" build qa wiki

  case "$role" in
    build)
      # Grant factory-build write access to orchestrator-owned worktree files outside .git
      chgrp "$stage_user" "$target_dir"
      chmod 2775 "$target_dir"
      find "$target_dir" -mindepth 1 \( -path "${target_dir}/.git" -prune \) -o \( ! -type l -user "$owner" -exec chgrp "$stage_user" {} + \)
      find "$target_dir" -mindepth 1 \( -path "${target_dir}/.git" -prune \) -o \( ! -type l -user "$owner" -type d -exec chmod 2775 {} + \)
      find "$target_dir" -mindepth 1 \( -path "${target_dir}/.git" -prune \) -o \( ! -type l -user "$owner" -type f -exec chmod u+rw,g+rw,o-w {} + \)

      # Lock every existing protected path to orchestrator-only writes and stick their parent dirs
      local p protected_target anc anc_dir
      for p in "${FACTORY_PROTECTED_PATHS[@]}"; do
        p="${p%/}"
        [[ -n "$p" && "$p" != /* ]] || continue
        protected_target="${target_dir}/${p}"
        if [[ -e "$protected_target" && ! -L "$protected_target" ]]; then
          find "$protected_target" ! -type l -user "$owner" -exec chgrp "$owner" {} +
          find "$protected_target" ! -type l -user "$owner" -exec chmod g-w,o-w {} +
          anc="$(dirname "$p")"
          while true; do
            if [[ "$anc" == "." ]]; then
              anc_dir="$target_dir"
            else
              anc_dir="${target_dir}/${anc}"
            fi
            if [[ -d "$anc_dir" && ! -L "$anc_dir" && -O "$anc_dir" ]]; then
              chgrp "$stage_user" "$anc_dir"
              chmod 1775 "$anc_dir"
            fi
            [[ "$anc" == "." ]] && break
            anc="$(dirname "$anc")"
          done
        fi
      done
      factory_prepare_clone_git_perms "$target_dir" "$role"
      ;;
    qa)
      chgrp "$owner" "$target_dir"
      chmod 0755 "$target_dir"
      find "$target_dir" -mindepth 1 \( -path "${target_dir}/.git" -prune \) -o \( ! -type l -user "$owner" -exec chgrp "$owner" {} + \)
      find "$target_dir" -mindepth 1 \( -path "${target_dir}/.git" -prune \) -o \( ! -type l -user "$owner" -exec chmod g-w,o-w {} + \)

      mkdir -p "${target_dir}/tests/acceptance"
      find "${target_dir}/tests/acceptance" ! -type l -user "$owner" -exec chgrp "$stage_user" {} +
      find "${target_dir}/tests/acceptance" ! -type l -user "$owner" -type d -exec chmod 2775 {} +
      find "${target_dir}/tests/acceptance" ! -type l -user "$owner" -type f -exec chmod u+rw,g+rw,o-w {} +
      factory_prepare_clone_git_perms "$target_dir" "$role"
      ;;
    review)
      chgrp "$owner" "$target_dir"
      chmod 0755 "$target_dir"
      find "$target_dir" -mindepth 1 \( -path "${target_dir}/.git" -prune \) -o \( ! -type l -user "$owner" -exec chgrp "$owner" {} + \)
      find "$target_dir" -mindepth 1 \( -path "${target_dir}/.git" -prune \) -o \( ! -type l -user "$owner" -exec chmod g-w,o-w {} + \)
      factory_prepare_clone_git_perms "$target_dir" "$role"
      ;;
    wiki)
      chgrp "$owner" "$target_dir"
      chmod 0755 "$target_dir"
      find "$target_dir" -mindepth 1 \( -path "${target_dir}/.git" -prune \) -o \( ! -type l -user "$owner" -exec chgrp "$owner" {} + \)
      find "$target_dir" -mindepth 1 \( -path "${target_dir}/.git" -prune \) -o \( ! -type l -user "$owner" -exec chmod g-w,o-w {} + \)
      if [[ "$WIKI_DIR" != /* && -d "${target_dir}/${WIKI_DIR}" && ! -L "${target_dir}/${WIKI_DIR}" ]]; then
        find "${target_dir}/${WIKI_DIR}" ! -type l -user "$owner" -exec chgrp "$stage_user" {} +
        find "${target_dir}/${WIKI_DIR}" ! -type l -user "$owner" -type d -exec chmod 2775 {} +
        find "${target_dir}/${WIKI_DIR}" ! -type l -user "$owner" -type f -exec chmod u+rw,g+rw,o-w {} +
      fi
      factory_prepare_clone_git_perms "$target_dir" "$role"
      ;;
  esac
}

factory_stage_prepare_handoff() {
  local role="$1"
  local prompt="$2"
  local stage_user
  stage_user="$(factory_stage_user_for_role "$role")" || return 1

  local handoff_dir
  handoff_dir="$(mktemp -d /tmp/factory-handoff-XXXXXX)"
  chgrp "$stage_user" "$handoff_dir"
  chmod 0750 "$handoff_dir"

  printf '%s' "$prompt" > "${handoff_dir}/prompt.txt"
  chgrp "$stage_user" "${handoff_dir}/prompt.txt"
  chmod 0640 "${handoff_dir}/prompt.txt"

  if [[ -n "${HOME:-}" && -d "$HOME" && -n "${FACTORY_AUTH_COPY_PATHS:-}" ]]; then
    local -a auth_paths=()
    local rel src dst item item_rel
    IFS=':' read -r -a auth_paths <<< "$FACTORY_AUTH_COPY_PATHS"
    for rel in "${auth_paths[@]}"; do
      rel="${rel#/}"
      rel="${rel%/}"
      [[ -n "$rel" ]] || continue
      case "$rel" in
        *..*|*skills*|*rules*|*hooks*|*plugins*|*GEMINI.md*|*AGENTS.md*|*hmac*|*.factory*)
          continue
          ;;
      esac
      src="${HOME}/${rel}"
      [[ -e "$src" && ! -L "$src" ]] || continue
      dst="${handoff_dir}/auth/${rel}"
      if [[ -d "$src" ]]; then
        while IFS= read -r -d '' item; do
          item_rel="${item#"${src}/"}"
          case "$item_rel" in
            *skills*|*rules*|*hooks*|*plugins*|*GEMINI.md*|*AGENTS.md*|*hmac*|*.factory*)
              continue
              ;;
          esac
          if [[ -d "$item" ]]; then
            mkdir -p "${dst}/${item_rel}"
          elif [[ -f "$item" ]]; then
            mkdir -p "$(dirname "${dst}/${item_rel}")"
            cp "$item" "${dst}/${item_rel}"
          fi
        done < <(find "$src" -mindepth 1 ! -type l -print0 2>/dev/null)
        mkdir -p "$dst"
      elif [[ -f "$src" ]]; then
        mkdir -p "$(dirname "$dst")"
        cp "$src" "$dst"
      fi
    done
    if [[ -d "${handoff_dir}/auth" ]]; then
      find "${handoff_dir}/auth" -exec chgrp "$stage_user" {} +
      find "${handoff_dir}/auth" -type d -exec chmod 0750 {} +
      find "${handoff_dir}/auth" -type f -exec chmod 0640 {} +
    fi
  fi

  printf '%s\n' "$handoff_dir"
}

factory_stage_prepare_ro_dir() {
  local role="$1"
  local prefix="$2"
  shift 2
  local stage_user
  stage_user="$(factory_stage_user_for_role "$role")" || return 1

  local -a existing_files=()
  local f
  for f in "$@"; do
    if [[ -f "$f" ]]; then
      existing_files+=("$f")
    fi
  done
  if (( ${#existing_files[@]} == 0 )); then
    return 0
  fi

  local ro_dir
  ro_dir="$(mktemp -d "/tmp/${prefix}-XXXXXX")"
  chgrp "$stage_user" "$ro_dir"
  chmod 0750 "$ro_dir"

  local dst
  for f in "${existing_files[@]}"; do
    dst="${ro_dir}/$(basename "$f")"
    cp "$f" "$dst"
    chgrp "$stage_user" "$dst"
    chmod 0640 "$dst"
  done

  printf '%s\n' "$ro_dir"
}

_factory_format_duration() {
  local secs="${1:-0}"
  if (( secs < 60 )); then
    printf '%ss\n' "$secs"
  elif (( secs < 3600 )); then
    printf '%sm%02ds\n' "$(( secs / 60 ))" "$(( secs % 60 ))"
  else
    printf '%sh%02dm\n' "$(( secs / 3600 ))" "$(( (secs % 3600) / 60 ))"
  fi
}

_factory_heartbeat_loop() {
  local role="$1"
  local stage_user="$2"
  local workdir="$3"
  local base_sha="$4"
  local is_isolated="$5"
  local interval="$6"
  local sleep_pid=""

  _hb_stop() {
    if [[ -n "$sleep_pid" ]]; then
      kill "$sleep_pid" 2>/dev/null || true
    fi
    exit 0
  }
  trap _hb_stop TERM INT

  local start_ts prev_cpu="" idle_secs=0
  start_ts="$(date +%s)"
  local timeout_label="${FACTORY_STAGE_TIMEOUT:-none}"
  if [[ -z "$timeout_label" || "$timeout_label" == "0" ]]; then
    timeout_label="none"
  fi

  while true; do
    sleep "$interval" &
    sleep_pid=$!
    wait "$sleep_pid" 2>/dev/null || break
    sleep_pid=""

    local now elapsed elapsed_fmt
    now="$(date +%s)"
    elapsed="$(( now - start_ts ))"
    elapsed_fmt="$(_factory_format_duration "$elapsed")"

    local -a parts=()

    if [[ "$is_isolated" == "1" ]] && command -v ps >/dev/null 2>&1; then
      local ps_out parsed total_cpu active_cmd
      ps_out="$(ps -u "$stage_user" -o pid=,cputimes=,args= 2>/dev/null || true)"
      if [[ -n "$ps_out" ]]; then
        parsed="$(printf '%s\n' "$ps_out" | awk '
          {
            cpu += $2
            $1 = ""; $2 = ""
            sub(/^[[:space:]]+/, "")
            cmd = $0
            if (cmd ~ /run-stage/ || cmd ~ /\/timeout / || cmd ~ /setpriv /) next
            if (cmd ~ /\/agy / || cmd ~ /^agy /) {
              if (agy_cmd == "") agy_cmd = cmd
            } else {
              child_cmd = cmd
            }
          }
          END {
            pick = (child_cmd != "") ? child_cmd : agy_cmd
            if (length(pick) > 60) pick = substr(pick, 1, 57) "..."
            printf "%d\t%s\n", cpu, pick
          }
        ')"
        IFS=$'\t' read -r total_cpu active_cmd <<< "$parsed"
        total_cpu="${total_cpu:-0}"
        if [[ -n "$active_cmd" ]]; then
          parts+=("running: ${active_cmd}")
        fi
        if [[ -n "$prev_cpu" && "$total_cpu" == "$prev_cpu" ]]; then
          idle_secs="$(( idle_secs + interval ))"
        else
          idle_secs=0
        fi
        prev_cpu="$total_cpu"
        if (( idle_secs == 0 )); then
          parts+=("CPU: active")
        elif (( idle_secs >= 120 )); then
          parts+=("CPU: IDLE ($(_factory_format_duration "$idle_secs")) (!)")
        else
          parts+=("CPU: idle ($(_factory_format_duration "$idle_secs"))")
        fi
      fi
    fi

    if [[ "$role" != "review" && -d "${workdir}/.git" ]]; then
      local commits=0 dirty=0
      if [[ -n "$base_sha" ]]; then
        commits="$(GIT_OPTIONAL_LOCKS=0 factory_guard_git -C "$workdir" rev-list --count "${base_sha}..HEAD" 2>/dev/null || echo 0)"
      fi
      dirty="$(GIT_OPTIONAL_LOCKS=0 factory_guard_git -C "$workdir" status --porcelain -uall 2>/dev/null | wc -l | tr -d ' ')"
      parts+=("worktree: +${commits} commits, ${dirty} dirty")
    fi

    if [[ -r /sys/fs/cgroup/pids.current && -r /sys/fs/cgroup/pids.max ]]; then
      local pids_cur pids_max pct
      pids_cur="$(tr -d '[:space:]' < /sys/fs/cgroup/pids.current 2>/dev/null || true)"
      pids_max="$(tr -d '[:space:]' < /sys/fs/cgroup/pids.max 2>/dev/null || true)"
      if [[ "$pids_cur" =~ ^[0-9]+$ && "$pids_max" =~ ^[1-9][0-9]*$ ]]; then
        pct="$(( pids_cur * 100 / pids_max ))"
        if (( pct >= 80 )); then
          parts+=("threads: ${pids_cur}/${pids_max} (!)")
        else
          parts+=("threads: ${pids_cur}/${pids_max}")
        fi
      fi
    fi

    local summary="" p
    for p in "${parts[@]}"; do
      if [[ -z "$summary" ]]; then
        summary="$p"
      else
        summary="${summary} | ${p}"
      fi
    done
    if [[ -n "$summary" ]]; then
      printf '[factory-%s %s/%s] %s\n' "$role" "$elapsed_fmt" "$timeout_label" "$summary" >&2
    else
      printf '[factory-%s %s/%s] running...\n' "$role" "$elapsed_fmt" "$timeout_label" >&2
    fi
  done
}

factory_run_role() {
  local role="$1"
  local model="$2"
  local prompt="$3"
  local log_file="${4:-}"
  local workdir="${5:-$PWD}"
  local stage_user author_label abs_workdir hb_base_sha hb_pid="" rc=0

  stage_user="$(factory_stage_user_for_role "$role")" || return 1
  case "$role" in
    build)  author_label="Factory Build" ;;
    qa)     author_label="Factory QA" ;;
    review) author_label="Factory Review" ;;
    wiki)   author_label="Factory Wiki" ;;
  esac

  abs_workdir="$(cd "$workdir" && pwd)"
  hb_base_sha="$(GIT_OPTIONAL_LOCKS=0 factory_guard_git -C "$abs_workdir" rev-parse HEAD 2>/dev/null || true)"

  if ! factory_uid_isolation_enabled; then
    if [[ "${FACTORY_HEARTBEAT_INTERVAL:-}" =~ ^[1-9][0-9]*$ ]]; then
      _factory_heartbeat_loop "$role" "$stage_user" "$abs_workdir" "$hb_base_sha" "0" "$FACTORY_HEARTBEAT_INTERVAL" &
      hb_pid=$!
    fi
    if [[ -n "$log_file" ]]; then
      FACTORY_ROLE="$role" \
      GIT_AUTHOR_NAME="${author_label} (${model})" \
      GIT_AUTHOR_EMAIL="factory-${role}@local" \
      GIT_COMMITTER_NAME="${author_label} (${model})" \
      GIT_COMMITTER_EMAIL="factory-${role}@local" \
        factory_run_agent "$model" "$prompt" \
        | tee "$log_file" || rc=$?
    else
      FACTORY_ROLE="$role" \
      GIT_AUTHOR_NAME="${author_label} (${model})" \
      GIT_AUTHOR_EMAIL="factory-${role}@local" \
      GIT_COMMITTER_NAME="${author_label} (${model})" \
      GIT_COMMITTER_EMAIL="factory-${role}@local" \
        factory_run_agent "$model" "$prompt" || rc=$?
    fi
    if [[ -n "$hb_pid" ]]; then
      kill "$hb_pid" 2>/dev/null || true
      wait "$hb_pid" 2>/dev/null || true
    fi
    return "$rc"
  fi

  factory_prepare_stage_perms "$abs_workdir" "$role"

  local handoff_dir
  handoff_dir="$(factory_stage_prepare_handoff "$role" "$prompt")"

  local agy_resolved
  agy_resolved="$(command -v "$AGY_BIN" 2>/dev/null || true)"
  if [[ -z "$agy_resolved" ]]; then
    rm -rf "$handoff_dir"
    echo "Error: '${AGY_BIN}' not found on PATH." >&2
    return 1
  fi

  local -a stage_cmd=(
    sudo -n -u "$stage_user" "$FACTORY_RUN_STAGE_BIN"
    --role "$role"
    --model "$model"
    --workdir "$abs_workdir"
    --handoff "$handoff_dir"
    --prompt-file "${handoff_dir}/prompt.txt"
    --author-name "${author_label} (${model})"
    --author-email "factory-${role}@local"
    --agy-bin "$agy_resolved"
    --agy-flags "$AGY_FLAGS"
    --timeout "$FACTORY_STAGE_TIMEOUT"
    --kill-grace "$FACTORY_STAGE_KILL_GRACE"
    --wiki-dir "$WIKI_DIR"
    --extra-protected "${FACTORY_EXTRA_PROTECTED_PATHS:-}"
  )
  if [[ "$role" == "build" || "$role" == "qa" ]] && [[ -f "${abs_workdir}/.git/stage-index/index" ]]; then
    stage_cmd+=(--index-file "${abs_workdir}/.git/stage-index/index")
  fi
  case "$FACTORY_STAGE_CACHE" in
    0|false|no)
      stage_cmd+=(--no-cache)
      ;;
  esac

  if [[ "${FACTORY_HEARTBEAT_INTERVAL:-}" =~ ^[1-9][0-9]*$ ]]; then
    _factory_heartbeat_loop "$role" "$stage_user" "$abs_workdir" "$hb_base_sha" "1" "$FACTORY_HEARTBEAT_INTERVAL" &
    hb_pid=$!
  fi

  if [[ -n "$log_file" ]]; then
    "${stage_cmd[@]}" | tee "$log_file" || rc=$?
  else
    "${stage_cmd[@]}" || rc=$?
  fi

  if [[ -n "$hb_pid" ]]; then
    kill "$hb_pid" 2>/dev/null || true
    wait "$hb_pid" 2>/dev/null || true
  fi

  rm -rf "$handoff_dir"
  factory_cleanup_stage_dir "$abs_workdir" "$role"
  if [[ "$role" == "build" || "$role" == "qa" ]]; then
    factory_sync_clone_index "$abs_workdir"
  fi
  return "$rc"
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
    dirty="$(factory_guard_git status --porcelain -uall -- "${pathspecs[@]}")"
  else
    committed="$(factory_guard_git diff --name-only "${base_sha}..HEAD")"
    dirty="$(factory_guard_git status --porcelain -uall)"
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

factory_ensure_hmac_key() {
  local key_file="${1:-$FACTORY_HMAC_KEY_FILE}"
  if [[ -f "$key_file" && -s "$key_file" ]]; then
    if [[ -O "$key_file" ]]; then
      chmod 0600 "$key_file" 2>/dev/null || true
    fi
    return 0
  fi

  local key_dir tmp_key
  key_dir="$(dirname "$key_file")"
  mkdir -p "$key_dir"
  chmod 0700 "$key_dir" 2>/dev/null || true

  tmp_key="$(umask 077 && mktemp "${key_dir}/hmac.key.tmp.XXXXXX")"
  if command -v node >/dev/null 2>&1; then
    node -e 'process.stdout.write(require("crypto").randomBytes(32).toString("hex") + "\n")' > "$tmp_key"
  elif command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 32 > "$tmp_key"
  else
    rm -f "$tmp_key"
    echo "Error: Neither 'node' nor 'openssl' is available to generate HMAC key." >&2
    return 1
  fi
  chmod 0600 "$tmp_key"
  mv "$tmp_key" "$key_file"
}

_factory_compute_file_hmac() {
  local target_file="$1"
  local key_file="$2"
  if command -v node >/dev/null 2>&1; then
    node -e '
      const fs = require("fs");
      const crypto = require("crypto");
      const key = fs.readFileSync(process.argv[1], "utf8").trim();
      const data = fs.readFileSync(process.argv[2]);
      process.stdout.write(crypto.createHmac("sha256", key).update(data).digest("hex") + "\n");
    ' "$key_file" "$target_file"
  elif command -v openssl >/dev/null 2>&1; then
    local key_hex
    key_hex="$(tr -d '\r\n' < "$key_file")"
    openssl dgst -sha256 -hmac "$key_hex" -r "$target_file" | awk '{print tolower($1)}'
  else
    echo "Error: Neither 'node' nor 'openssl' is available for HMAC calculation." >&2
    return 1
  fi
}

factory_sign_file_hmac() {
  local target_file="$1"
  local sig_file="$2"
  factory_ensure_hmac_key "$FACTORY_HMAC_KEY_FILE"
  local digest tmp_sig
  digest="$(_factory_compute_file_hmac "$target_file" "$FACTORY_HMAC_KEY_FILE")"
  tmp_sig="$(umask 077 && mktemp "${sig_file}.tmp.XXXXXX")"
  printf '%s\n' "$digest" > "$tmp_sig"
  chmod 0600 "$tmp_sig"
  mv "$tmp_sig" "$sig_file"
}

factory_verify_file_hmac() {
  local target_file="$1"
  local sig_file="$2"
  if [[ -z "$FACTORY_HMAC_KEY_FILE" || ! -s "$FACTORY_HMAC_KEY_FILE" ]]; then
    echo "BOUNDARY VIOLATION: HMAC key not found at ${FACTORY_HMAC_KEY_FILE}; cannot verify ${target_file}." >&2
    return 1
  fi
  if [[ ! -f "$target_file" ]]; then
    echo "BOUNDARY VIOLATION: Verification target not found: ${target_file}." >&2
    return 1
  fi
  if [[ ! -s "$sig_file" ]]; then
    echo "BOUNDARY VIOLATION: Missing or empty HMAC signature at ${sig_file}." >&2
    return 1
  fi

  if command -v node >/dev/null 2>&1; then
    if ! node -e '
      const fs = require("fs");
      const crypto = require("crypto");
      const key = fs.readFileSync(process.argv[1], "utf8").trim();
      const data = fs.readFileSync(process.argv[2]);
      const actualHex = fs.readFileSync(process.argv[3], "utf8").trim().toLowerCase();
      const expectedHex = crypto.createHmac("sha256", key).update(data).digest("hex");
      const a = Buffer.from(actualHex, "hex");
      const b = Buffer.from(expectedHex, "hex");
      if (actualHex.length !== 64 || a.length !== b.length || !crypto.timingSafeEqual(a, b)) {
        process.exit(1);
      }
    ' "$FACTORY_HMAC_KEY_FILE" "$target_file" "$sig_file"; then
      echo "BOUNDARY VIOLATION: ${target_file} HMAC verification failed (forged or tampered verification record)." >&2
      return 1
    fi
  else
    local actual_hex expected_hex
    actual_hex="$(tr -d '[:space:]' < "$sig_file" | tr '[:upper:]' '[:lower:]')"
    expected_hex="$(_factory_compute_file_hmac "$target_file" "$FACTORY_HMAC_KEY_FILE" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
    if [[ ${#actual_hex} -ne 64 || "$actual_hex" != "$expected_hex" ]]; then
      echo "BOUNDARY VIOLATION: ${target_file} HMAC verification failed (forged or tampered verification record)." >&2
      return 1
    fi
  fi
  return 0
}
