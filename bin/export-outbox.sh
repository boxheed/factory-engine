#!/usr/bin/env bash
# Export commits on a local workspace branch to a Git bundle in /outbox so
# non-Work-Order changes (onboarding, wiki seeding, wiki lint) can be pulled
# onto the host with pull-outbox.sh.
#
# Usage: export-outbox.sh [--name <slug>] [--branch <name>] [-h|--help]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

NAME_ARG=""
BRANCH_ARG=""

usage() {
  cat <<'EOF'
Usage: export-outbox.sh [--name <slug>] [--branch <name>] [-h|--help]

Exports a self-contained Git bundle for a workspace branch to FACTORY_OUTBOX_DIR (/outbox)
so non-Work-Order commits (onboarding, wiki seeding, wiki lint) can be pulled onto the host.

Options:
  --name <slug>    Bundle name without path (default: export-<branch>-<YYYYMMDD-HHMMSS>)
  --branch <name>  Branch to export (default: currently checked-out branch)
  -h, --help       Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --name)
      if [[ -z "${2:-}" ]]; then
        echo "Error: --name requires a bundle slug." >&2
        exit 1
      fi
      NAME_ARG="$2"
      shift 2
      ;;
    --name=*)
      NAME_ARG="${1#*=}"
      if [[ -z "$NAME_ARG" ]]; then
        echo "Error: --name requires a non-empty bundle slug." >&2
        exit 1
      fi
      shift
      ;;
    --branch)
      if [[ -z "${2:-}" ]]; then
        echo "Error: --branch requires a branch name." >&2
        exit 1
      fi
      BRANCH_ARG="$2"
      shift 2
      ;;
    --branch=*)
      BRANCH_ARG="${1#*=}"
      if [[ -z "$BRANCH_ARG" ]]; then
        echo "Error: --branch requires a non-empty branch name." >&2
        exit 1
      fi
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: Unknown option or unexpected argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel)"
cd "$REPO_ROOT"

CURRENT_BRANCH="$(factory_guard_git rev-parse --abbrev-ref HEAD)"
if [[ -n "$BRANCH_ARG" ]]; then
  TARGET_BRANCH="$BRANCH_ARG"
elif [[ "$CURRENT_BRANCH" != "HEAD" ]]; then
  TARGET_BRANCH="$CURRENT_BRANCH"
else
  echo "Error: HEAD is detached. Switch to a branch or pass --branch <name> explicitly." >&2
  exit 1
fi

if ! factory_guard_git show-ref --verify --quiet "refs/heads/${TARGET_BRANCH}"; then
  echo "Error: Local branch '${TARGET_BRANCH}' does not exist." >&2
  exit 1
fi

if [[ "$TARGET_BRANCH" == "$CURRENT_BRANCH" ]] && [[ -n "$(factory_guard_git status --porcelain)" ]]; then
  echo "Error: Working tree on '${TARGET_BRANCH}' has uncommitted changes. Commit or stash them before exporting." >&2
  exit 1
fi

if [[ -n "$NAME_ARG" ]]; then
  SLUG="${NAME_ARG%.bundle}"
  if [[ -z "$SLUG" || "$SLUG" == "." || "$SLUG" == ".." \
    || "$SLUG" == *".."* || "$SLUG" == *"/"* || "$SLUG" == *"\\"* \
    || ! "$SLUG" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
    echo "Error: Invalid bundle name '${NAME_ARG}' (use alphanumeric characters, '.', '_', or '-')." >&2
    exit 1
  fi
else
  SANITIZED_BRANCH="$(printf '%s' "$TARGET_BRANCH" | sed -E 's/[^a-zA-Z0-9._-]+/-/g; s/^-+|-+$//g')"
  SLUG="export-${SANITIZED_BRANCH:-branch}-$(date -u +%Y%m%d-%H%M%S)"
fi

if [[ ! -d "$FACTORY_OUTBOX_DIR" || ! -w "$FACTORY_OUTBOX_DIR" ]]; then
  echo "Error: Outbox directory '${FACTORY_OUTBOX_DIR}' does not exist or is not writable." >&2
  exit 1
fi

if factory_guard_git show-ref --verify --quiet "refs/remotes/host/${TARGET_BRANCH}"; then
  AHEAD_COUNT="$(factory_guard_git rev-list --count "host/${TARGET_BRANCH}..${TARGET_BRANCH}")"
  if (( AHEAD_COUNT == 0 )); then
    echo "Note: Branch '${TARGET_BRANCH}' has no new commits ahead of 'host/${TARGET_BRANCH}' (exporting anyway)."
  fi
fi

BUNDLE_PATH="${FACTORY_OUTBOX_DIR}/${SLUG}.bundle"
"$_FACTORY_GIT_BIN" bundle create "$BUNDLE_PATH" "$TARGET_BRANCH" >/dev/null

if [[ -O "$FACTORY_OUTBOX_DIR" ]]; then
  chmod 0700 "$FACTORY_OUTBOX_DIR" 2>/dev/null || true
fi

echo "=== Exported bundle: ${BUNDLE_PATH} (branch: ${TARGET_BRANCH}) ==="
echo "To pull into your host repository (from the project root in Git Bash / shell):"
echo "  ../factory-engine/bin/pull-outbox.sh ${SLUG}"
echo "If your host checkout is on a different branch, pass --branch ${TARGET_BRANCH}:"
echo "  ../factory-engine/bin/pull-outbox.sh --branch ${TARGET_BRANCH} ${SLUG}"
