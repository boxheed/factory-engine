#!/bin/bash
# Bootstrap a Git worktree on a fast Docker named volume (/workspace) backed by
# the host repository bind-mounted at /repo.
#
# Usage: setup-worktree.sh [HOST_REPO_DIR] [WORKTREE_DIR]

set -euo pipefail

HOST_REPO_DIR="${1:-/repo}"
WORKTREE_DIR="${2:-/workspace}"
HOOKS_DIR="${FACTORY_HOOKS_DIR:-/opt/factory/githooks}"

log() {
    echo "[setup-worktree] $*"
}

fail() {
    echo "[setup-worktree] ERROR: $*" >&2
    exit 1
}

# Ensure git is available in the container image.
command -v git >/dev/null 2>&1 || fail "git is not installed in the container."

# Verify the host repository bind mount is present and is a valid Git repo.
if [ ! -d "$HOST_REPO_DIR" ]; then
    fail "Host repository directory '$HOST_REPO_DIR' does not exist. Check devcontainer.json mounts."
fi

# /workspace is pre-created and owned by the container user in the Dockerfile
# so Docker initialises the named volume with user ownership (no sudo required).
if [ ! -d "$WORKTREE_DIR" ]; then
    mkdir -p "$WORKTREE_DIR" 2>/dev/null || fail "Target worktree directory '$WORKTREE_DIR' does not exist and could not be created."
fi
if [ ! -w "$WORKTREE_DIR" ]; then
    fail "Target worktree directory '$WORKTREE_DIR' is not writable by $(id -un) ($(id -u):$(id -g)). Recreate the Docker volume after rebuilding the image."
fi

# Register both directories as safe.directory to avoid 'dubious ownership'
# errors when the host bind mount UID/GID differs from the container user.
ensure_safe_directory() {
    local dir="$1"
    if ! git config --global --get-all safe.directory 2>/dev/null | grep -Fxq "$dir"; then
        git config --global --add safe.directory "$dir"
    fi
}

ensure_safe_directory "$HOST_REPO_DIR"
ensure_safe_directory "$WORKTREE_DIR"

if ! git -C "$HOST_REPO_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    fail "'$HOST_REPO_DIR' is not a valid Git repository."
fi

# If the worktree already exists (for example after a container rebuild where the
# Docker volume persisted), verify it belongs to the same repository and is healthy.
if [ -e "$WORKTREE_DIR/.git" ]; then
    if git -C "$WORKTREE_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        host_root_commits="$(git -C "$HOST_REPO_DIR" rev-list --max-parents=0 HEAD 2>/dev/null | sort || true)"
        wt_root_commits="$(git -C "$WORKTREE_DIR" rev-list --max-parents=0 HEAD 2>/dev/null | sort || true)"
        if [ -n "$host_root_commits" ] && [ -n "$wt_root_commits" ] && [ "$host_root_commits" != "$wt_root_commits" ]; then
            fail "Volume mismatch: '$WORKTREE_DIR' belongs to a different Git repository than '$HOST_REPO_DIR'."
        fi
        git -C "$WORKTREE_DIR" config core.hooksPath "$HOOKS_DIR"
        log "Worktree at '$WORKTREE_DIR' is already configured."
        exit 0
    fi
    fail "'$WORKTREE_DIR/.git' exists but is not a valid Git worktree."
fi

# Refuse to overwrite an unlinked, non-empty workspace volume.
if [ -n "$(ls -A "$WORKTREE_DIR" 2>/dev/null)" ]; then
    fail "'$WORKTREE_DIR' is not empty and is not a Git worktree. Clean the volume before retrying."
fi

# Ensure the host repository has no in-progress Git operations (merge, rebase,
# cherry-pick, revert, or bisect) before detaching HEAD.
for git_state_file in MERGE_HEAD REBASE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG; do
    state_path="$(git -C "$HOST_REPO_DIR" rev-parse --path-format=absolute --git-path "$git_state_file")"
    if [ -e "$state_path" ]; then
        fail "Host repository '$HOST_REPO_DIR' has an in-progress operation ($git_state_file). Finish or abort it on the host first."
    fi
done

# Validate that the host repository working tree and index are completely clean.
dirty_status="$(git -C "$HOST_REPO_DIR" status --porcelain)"
if [ -n "$dirty_status" ]; then
    echo "$dirty_status" >&2
    fail "Host repository '$HOST_REPO_DIR' has uncommitted or untracked changes. Commit or stash them on the host before creating the worktree."
fi

# Determine whether the host repository is currently on a branch or already detached.
target_branch="$(git -C "$HOST_REPO_DIR" symbolic-ref --short HEAD 2>/dev/null || true)"

# If the Docker volume was recreated, /repo/.git/worktrees may still hold a
# stale registration for $WORKTREE_DIR. Use -f only for that specific case so we
# never prune unrelated worktrees.
worktree_args=()
if git -C "$HOST_REPO_DIR" worktree list --porcelain | grep -Fxq "worktree $WORKTREE_DIR"; then
    log "Found stale worktree registration for '$WORKTREE_DIR'; forcing re-registration."
    worktree_args+=("-f")
fi

if [ -n "$target_branch" ]; then
    # Git forbids checking out the same branch in two worktrees simultaneously.
    # Detach HEAD on the host repository so the container worktree can check out
    # the active branch cleanly.
    log "Detaching HEAD in host repository '$HOST_REPO_DIR' (was on '$target_branch')."
    git -C "$HOST_REPO_DIR" checkout --detach HEAD

    log "Creating worktree at '$WORKTREE_DIR' on branch '$target_branch'."
    git -C "$HOST_REPO_DIR" worktree add "${worktree_args[@]}" "$WORKTREE_DIR" "$target_branch"
elif git -C "$HOST_REPO_DIR" show-ref --verify --quiet refs/heads/main; then
    # Host repository is already detached from a previous run; sync it to main
    # and check out main in the container worktree.
    log "Host repository '$HOST_REPO_DIR' is detached; syncing detached HEAD to 'main' and creating worktree on 'main'."
    git -C "$HOST_REPO_DIR" checkout --detach main
    git -C "$HOST_REPO_DIR" worktree add "${worktree_args[@]}" "$WORKTREE_DIR" main
else
    # Host repository is already detached and no 'main' branch exists; create a
    # detached worktree at HEAD so the user can check out any branch inside the container.
    log "Host repository '$HOST_REPO_DIR' is already detached; creating detached worktree at '$WORKTREE_DIR'."
    git -C "$HOST_REPO_DIR" worktree add "${worktree_args[@]}" --detach "$WORKTREE_DIR" HEAD
fi

git -C "$WORKTREE_DIR" config core.hooksPath "$HOOKS_DIR"
log "Worktree setup complete."
