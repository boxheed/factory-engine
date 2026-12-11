#!/usr/bin/env bash
# Bootstrap an isolated Git clone on a fast Docker named volume (/workspace)
# from a READ-ONLY host repository bind mount (/repo).
#
# This script NEVER writes to /repo or detaches host HEAD.
#
# Usage: setup-workspace.sh [HOST_REPO_DIR] [WORKSPACE_DIR]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

HOST_REPO_DIR="${1:-/repo}"
WORKSPACE_DIR="${2:-/workspace}"

log() {
  echo "[setup-workspace] $*"
}

fail() {
  echo "[setup-workspace] ERROR: $*" >&2
  exit 1
}

command -v git >/dev/null 2>&1 || fail "git is not installed in the container."

if [[ ! -d "$HOST_REPO_DIR" ]]; then
  fail "Host repository directory '${HOST_REPO_DIR}' does not exist. Check devcontainer.json mounts."
fi

if [[ -w "$HOST_REPO_DIR" ]]; then
  log "WARNING: '${HOST_REPO_DIR}' appears writable. Mount it with 'readonly' in devcontainer.json for full host isolation."
fi

if [[ ! -d "$WORKSPACE_DIR" ]]; then
  mkdir -p "$WORKSPACE_DIR" 2>/dev/null || fail "Target workspace '${WORKSPACE_DIR}' does not exist and could not be created."
fi
if [[ ! -w "$WORKSPACE_DIR" ]]; then
  fail "Target workspace '${WORKSPACE_DIR}' is not writable by $(id -un) ($(id -u):$(id -g))."
fi

ensure_safe_directory() {
  local dir="$1"
  if ! git config --global --get-all safe.directory 2>/dev/null | grep -Fxq "$dir"; then
    git config --global --add safe.directory "$dir"
  fi
}

ensure_safe_directory "$HOST_REPO_DIR"
ensure_safe_directory "${HOST_REPO_DIR}/.git"
ensure_safe_directory "$WORKSPACE_DIR"

if ! git -C "$HOST_REPO_DIR" rev-parse --git-dir >/dev/null 2>&1; then
  fail "'${HOST_REPO_DIR}' is not a valid Git repository."
fi

sync_git_identity() {
  local host_user_name host_user_email
  if ! git -C "$WORKSPACE_DIR" config user.name >/dev/null 2>&1; then
    host_user_name="$(git -C "$HOST_REPO_DIR" config --local user.name 2>/dev/null || true)"
    if [[ -n "$host_user_name" ]]; then
      git -C "$WORKSPACE_DIR" config user.name "$host_user_name"
    fi
  fi
  if ! git -C "$WORKSPACE_DIR" config user.email >/dev/null 2>&1; then
    host_user_email="$(git -C "$HOST_REPO_DIR" config --local user.email 2>/dev/null || true)"
    if [[ -n "$host_user_email" ]]; then
      git -C "$WORKSPACE_DIR" config user.email "$host_user_email"
    fi
  fi
}

# If /workspace already exists (persisted Docker volume across rebuilds), validate
# that it belongs to the same repository, fetch latest commits read-only, and re-lock hooks.
if [[ -e "${WORKSPACE_DIR}/.git" ]]; then
  if ! git -C "$WORKSPACE_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    fail "'${WORKSPACE_DIR}/.git' exists but is not a valid Git repository."
  fi

  host_roots="$(git -C "$HOST_REPO_DIR" rev-list --max-parents=0 HEAD 2>/dev/null | sort || true)"
  ws_roots="$(git -C "$WORKSPACE_DIR" rev-list --max-parents=0 HEAD 2>/dev/null | sort || true)"
  if [[ -n "$host_roots" && -n "$ws_roots" ]]; then
    shared_root="$(comm -12 <(printf '%s\n' "$host_roots") <(printf '%s\n' "$ws_roots") || true)"
    if [[ -z "$shared_root" ]]; then
      fail "Volume mismatch: '${WORKSPACE_DIR}' belongs to a different Git repository than '${HOST_REPO_DIR}'."
    fi
  fi

  if git -C "$WORKSPACE_DIR" remote get-url host >/dev/null 2>&1; then
    git -C "$WORKSPACE_DIR" remote set-url host "$HOST_REPO_DIR"
  else
    git -C "$WORKSPACE_DIR" remote add host "$HOST_REPO_DIR"
  fi

  git -C "$WORKSPACE_DIR" fetch --quiet host --prune || log "Note: could not fetch from '${HOST_REPO_DIR}'."
  sync_git_identity
  factory_enforce_hooks_path "$WORKSPACE_DIR"
  log "Workspace at '${WORKSPACE_DIR}' is already configured and fetched refs from read-only remote 'host' (run 'sync-from-host.sh' to fast-forward your current branch)."
  exit 0
fi

# Refuse to overwrite an unlinked, non-empty workspace volume.
if [[ -n "$(ls -A "$WORKSPACE_DIR" 2>/dev/null)" ]]; then
  fail "'${WORKSPACE_DIR}' is not empty and is not a Git repository. Clean the volume before retrying."
fi

target_branch="$(git -C "$HOST_REPO_DIR" symbolic-ref --short HEAD 2>/dev/null || true)"
log "Cloning read-only host repository '${HOST_REPO_DIR}' into '${WORKSPACE_DIR}'."
git clone --quiet --origin host "$HOST_REPO_DIR" "$WORKSPACE_DIR"

if [[ -n "$target_branch" ]]; then
  if git -C "$WORKSPACE_DIR" show-ref --verify --quiet "refs/heads/${target_branch}"; then
    git -C "$WORKSPACE_DIR" checkout --quiet "$target_branch"
  elif git -C "$WORKSPACE_DIR" show-ref --verify --quiet "refs/remotes/host/${target_branch}"; then
    git -C "$WORKSPACE_DIR" checkout --quiet -b "$target_branch" "host/${target_branch}"
  fi
elif git -C "$WORKSPACE_DIR" show-ref --verify --quiet "refs/heads/${DEFAULT_BRANCH}"; then
  git -C "$WORKSPACE_DIR" checkout --quiet "$DEFAULT_BRANCH"
fi

# Preserve upstream origin URL metadata if present on the host (no credentials are copied).
host_origin_url="$(git -C "$HOST_REPO_DIR" remote get-url origin 2>/dev/null || true)"
if [[ -n "$host_origin_url" ]]; then
  git -C "$WORKSPACE_DIR" remote add origin "$host_origin_url"
fi

# Ensure Git identity exists locally in /workspace so human/factory commits work out of the box.
sync_git_identity

factory_enforce_hooks_path "$WORKSPACE_DIR"
log "Workspace setup complete (read-only host remote: 'host' -> '${HOST_REPO_DIR}')."
