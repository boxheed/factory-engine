#!/usr/bin/env bash
# Fast-forward a local workspace branch from the read-only `host` remote (/repo).
# Defaults to the currently checked-out branch (e.g. main or develop), or accepts
# an explicit branch name: sync-from-host.sh [branch]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

usage() {
  echo "Usage: sync-from-host.sh [branch]"
  echo "  Defaults to the currently checked-out workspace branch (e.g. main or develop)."
}

TARGET_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "Error: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
    *)
      if [[ -n "$TARGET_ARG" ]]; then
        echo "Error: Unexpected argument: $1" >&2
        usage >&2
        exit 1
      fi
      TARGET_ARG="$1"
      shift
      ;;
  esac
done

REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel)"
cd "$REPO_ROOT"

HOST_URL="$("$_FACTORY_GIT_BIN" remote get-url host 2>/dev/null || true)"
if [[ -z "$HOST_URL" ]]; then
  echo "Error: Remote 'host' is not configured in ${REPO_ROOT}." >&2
  exit 1
fi

"$_FACTORY_GIT_BIN" fetch --quiet host --prune

host_branch=""
if [[ -d "$HOST_URL" ]]; then
  host_dirty="$(GIT_OPTIONAL_LOCKS=0 "$_FACTORY_GIT_BIN" -C "$HOST_URL" -c safe.directory='*' status --porcelain 2>/dev/null || true)"
  if [[ -n "$host_dirty" ]]; then
    echo "Note: host checkout at '${HOST_URL}' has uncommitted changes (only committed host changes sync)."
  fi
  host_branch="$(GIT_OPTIONAL_LOCKS=0 "$_FACTORY_GIT_BIN" -C "$HOST_URL" -c safe.directory='*' symbolic-ref --short HEAD 2>/dev/null || true)"
fi

CURRENT_BRANCH="$(factory_guard_git rev-parse --abbrev-ref HEAD)"
if [[ -n "$TARGET_ARG" ]]; then
  TARGET_BRANCH="$TARGET_ARG"
elif [[ "$CURRENT_BRANCH" != "HEAD" ]]; then
  TARGET_BRANCH="$CURRENT_BRANCH"
else
  echo "Error: HEAD is detached. Pass a branch name explicitly: sync-from-host.sh <branch>" >&2
  exit 1
fi

if [[ -n "$host_branch" && "$host_branch" != "$TARGET_BRANCH" ]]; then
  echo "Note: host checkout at '${HOST_URL}' is currently on branch '${host_branch}' (syncing '${TARGET_BRANCH}')."
fi

if ! factory_guard_git show-ref --verify --quiet "refs/remotes/host/${TARGET_BRANCH}"; then
  echo "Error: Remote branch 'host/${TARGET_BRANCH}' not found on 'host'." >&2
  echo "Available host branches:" >&2
  factory_guard_git branch -r --list 'host/*' >&2 || true
  exit 1
fi

if [[ "$TARGET_BRANCH" == "$CURRENT_BRANCH" ]] && [[ -n "$(factory_guard_git status --porcelain)" ]]; then
  echo "Error: Working tree has uncommitted changes. Commit or stash them before syncing '${TARGET_BRANCH}'." >&2
  exit 1
fi

if ! factory_guard_git show-ref --verify --quiet "refs/heads/${TARGET_BRANCH}"; then
  "$_FACTORY_GIT_BIN" branch --track "$TARGET_BRANCH" "host/${TARGET_BRANCH}" >/dev/null
  echo "Created local branch '${TARGET_BRANCH}' tracking 'host/${TARGET_BRANCH}'."
  exit 0
fi

counts="$(factory_guard_git rev-list --left-right --count "${TARGET_BRANCH}...host/${TARGET_BRANCH}")"
ahead=""
behind=""
read -r ahead behind <<< "$counts"

if (( ahead == 0 && behind == 0 )); then
  echo "Branch '${TARGET_BRANCH}' is already up to date with 'host/${TARGET_BRANCH}'."
  exit 0
fi

if (( ahead == 0 && behind > 0 )); then
  echo "=== Incoming commits on host/${TARGET_BRANCH} ==="
  factory_guard_git log --oneline "${TARGET_BRANCH}..host/${TARGET_BRANCH}"
  if [[ "$TARGET_BRANCH" == "$CURRENT_BRANCH" ]]; then
    "$_FACTORY_GIT_BIN" merge --quiet --ff-only "host/${TARGET_BRANCH}"
  else
    "$_FACTORY_GIT_BIN" branch -f "$TARGET_BRANCH" "host/${TARGET_BRANCH}"
  fi
  echo "Fast-forwarded '${TARGET_BRANCH}' by ${behind} commit(s) from 'host/${TARGET_BRANCH}'."
  exit 0
fi

if (( ahead > 0 && behind == 0 )); then
  echo "Branch '${TARGET_BRANCH}' is ${ahead} commit(s) ahead of 'host/${TARGET_BRANCH}' (nothing to pull from host)."
  echo "If you shipped Work Orders locally, pull your /outbox bundle into the host repository."
  exit 0
fi

echo "ERROR: '${TARGET_BRANCH}' (${ahead} ahead) and 'host/${TARGET_BRANCH}' (${behind} behind) have diverged." >&2
echo "Workspace-only commits:" >&2
factory_guard_git log --oneline "host/${TARGET_BRANCH}..${TARGET_BRANCH}" >&2
echo "Host-only commits:" >&2
factory_guard_git log --oneline "${TARGET_BRANCH}..host/${TARGET_BRANCH}" >&2
echo "Resolve manually (for example: 'git rebase host/${TARGET_BRANCH}' or 'git merge host/${TARGET_BRANCH}')." >&2
exit 1
