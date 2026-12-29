#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

usage() {
  cat <<'EOF'
Usage:
  clean-wo.sh --list
  clean-wo.sh [--yes|-y] --clear-caches
  clean-wo.sh [--yes|-y] [--delete-branch] <wo-file-or-slug>
  clean-wo.sh --help | -h

Options:
  --list           List existing worktree slugs under .worktrees/ (excluding .logs)
                   and show whether logs or a feat/<slug> branch exist.
  --clear-caches   Clear persistent per-role toolchain caches (/var/cache/factory/{build,qa}).
  -y, --yes        Skip confirmation prompt.
  --delete-branch  Also delete the local feat/<slug> branch (refused if checked out).
  -h, --help       Show this help message and exit.
EOF
}

LIST_MODE=false
CLEAR_CACHES=false
ASSUME_YES=false
DELETE_BRANCH=false
TARGET=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --list)
      LIST_MODE=true
      shift
      ;;
    --clear-caches)
      CLEAR_CACHES=true
      shift
      ;;
    -y|--yes)
      ASSUME_YES=true
      shift
      ;;
    --delete-branch)
      DELETE_BRANCH=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "Error: Unknown option: $1" >&2
      exit 1
      ;;
    *)
      if [[ -n "$TARGET" ]]; then
        echo "Error: Unexpected argument: $1" >&2
        exit 1
      fi
      TARGET="$1"
      shift
      ;;
  esac
done

if [[ "$LIST_MODE" == true ]]; then
  if [[ -n "$TARGET" || "$ASSUME_YES" == true || "$DELETE_BRANCH" == true || "$CLEAR_CACHES" == true ]]; then
    echo "Error: --list cannot be combined with a target or cleanup flags." >&2
    exit 1
  fi

  REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel)"
  cd "$REPO_ROOT"

  declare -A SEEN_SLUGS=()
  shopt -s nullglob
  for entry in "${REPO_ROOT}/.worktrees/"*; do
    name="$(basename "$entry")"
    [[ "$name" == ".logs" ]] && continue
    if factory_validate_wo_slug "$name" >/dev/null 2>&1; then
      SEEN_SLUGS["$name"]=1
    fi
  done
  if [[ -d "${REPO_ROOT}/.worktrees/.logs" ]]; then
    for entry in "${REPO_ROOT}/.worktrees/.logs/"*; do
      name="$(basename "$entry")"
      if factory_validate_wo_slug "$name" >/dev/null 2>&1; then
        SEEN_SLUGS["$name"]=1
      fi
    done
  fi
  shopt -u nullglob

  if (( ${#SEEN_SLUGS[@]} == 0 )); then
    echo "No Work Order worktrees found under .worktrees/."
    exit 0
  fi

  mapfile -t SLUGS < <(printf '%s\n' "${!SEEN_SLUGS[@]}" | sort)
  for slug in "${SLUGS[@]}"; do
    has_wt="no"
    has_logs="no"
    branch_label="none"
    if [[ -e "${REPO_ROOT}/.worktrees/${slug}" || -L "${REPO_ROOT}/.worktrees/${slug}" ]]; then
      has_wt="yes"
    fi
    if [[ -e "${REPO_ROOT}/.worktrees/.logs/${slug}" || -L "${REPO_ROOT}/.worktrees/.logs/${slug}" ]]; then
      has_logs="yes"
    fi
    if factory_guard_git show-ref --verify --quiet "refs/heads/feat/${slug}"; then
      branch_label="feat/${slug}"
    fi
    printf '%s  (worktree: %s, logs: %s, branch: %s)\n' "$slug" "$has_wt" "$has_logs" "$branch_label"
  done
  exit 0
fi

if [[ "$CLEAR_CACHES" == true ]]; then
  if [[ -n "$TARGET" || "$DELETE_BRANCH" == true ]]; then
    echo "Error: --clear-caches cannot be combined with a target or --delete-branch." >&2
    exit 1
  fi
  if [[ "$ASSUME_YES" != true ]]; then
    read -r -p "Clear persistent per-role toolchain caches (/var/cache/factory/{build,qa})? [y/N] " CONFIRM
    if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
      echo "Aborted. Caches were not cleared."
      exit 0
    fi
  fi
  factory_clear_stage_caches
  echo "=== Cleared per-role toolchain caches ==="
  exit 0
fi

REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel)"
ORIG_PWD="$PWD"
cd "$REPO_ROOT"

if [[ -z "$TARGET" ]]; then
  if [[ -t 0 ]]; then
    declare -A PICK_SEEN=()
    shopt -s nullglob
    for entry in "${REPO_ROOT}/.worktrees/"*; do
      name="$(basename "$entry")"
      [[ "$name" == ".logs" ]] && continue
      if factory_validate_wo_slug "$name" >/dev/null 2>&1; then
        PICK_SEEN["$name"]=1
      fi
    done
    if [[ -d "${REPO_ROOT}/.worktrees/.logs" ]]; then
      for entry in "${REPO_ROOT}/.worktrees/.logs/"*; do
        name="$(basename "$entry")"
        if factory_validate_wo_slug "$name" >/dev/null 2>&1; then
          PICK_SEEN["$name"]=1
        fi
      done
    fi
    shopt -u nullglob
    if (( ${#PICK_SEEN[@]} == 0 )); then
      echo "No Work Order worktrees found under .worktrees/."
      exit 0
    fi
    mapfile -t PICK_SLUGS < <(printf '%s\n' "${!PICK_SEEN[@]}" | sort)
    echo "Select a worktree/log entry to clean:" >&2
    pick_i=1
    for pslug in "${PICK_SLUGS[@]}"; do
      printf '  %d) %s\n' "$pick_i" "$pslug" >&2
      pick_i=$((pick_i + 1))
    done
    pick_choice=""
    printf 'Select entry [1-%d] (or q to cancel): ' "${#PICK_SLUGS[@]}" >&2
    if ! IFS= read -r pick_choice || [[ "$pick_choice" == "q" || "$pick_choice" == "Q" || -z "$pick_choice" ]]; then
      echo "Aborted." >&2
      exit 0
    fi
    if [[ "$pick_choice" =~ ^[0-9]+$ ]] && (( pick_choice >= 1 && pick_choice <= ${#PICK_SLUGS[@]} )); then
      TARGET="${PICK_SLUGS[$((pick_choice - 1))]}"
    else
      echo "Error: Invalid selection '${pick_choice}'." >&2
      exit 1
    fi
  else
    usage >&2
    exit 1
  fi
fi

if [[ "$TARGET" == feat/* ]]; then
  WO_SLUG="$(printf '%s' "${TARGET#feat/}" | tr '[:upper:]' '[:lower:]')"
elif [[ "$TARGET" == */* || "$TARGET" == *.md ]]; then
  REL_PATH="$(cd "$ORIG_PWD" && factory_repo_relpath "$REPO_ROOT" "$TARGET")"
  if [[ "$REL_PATH" != *.md || ! -f "${REPO_ROOT}/${REL_PATH}" ]]; then
    echo "Error: Work Order file not found: ${TARGET}" >&2
    exit 1
  fi
  WO_SLUG="$(factory_wo_slug "$REL_PATH")"
else
  if resolved_wo="$(factory_resolve_wo "$REPO_ROOT" "$TARGET" any 2>/dev/null)"; then
    WO_SLUG="$(factory_wo_slug "$resolved_wo")"
  else
    WO_SLUG="$(printf '%s' "$TARGET" | tr '[:upper:]' '[:lower:]')"
  fi
fi

factory_validate_wo_slug "$WO_SLUG"

BRANCH_NAME="feat/${WO_SLUG}"
WORKTREE_DIR="${REPO_ROOT}/.worktrees/${WO_SLUG}"
LOG_DIR="${REPO_ROOT}/.worktrees/.logs/${WO_SLUG}"

HAS_WORKTREE=false
HAS_LOGS=false
HAS_BRANCH=false
if [[ -e "$WORKTREE_DIR" || -L "$WORKTREE_DIR" ]]; then
  HAS_WORKTREE=true
fi
if [[ -e "$LOG_DIR" || -L "$LOG_DIR" ]]; then
  HAS_LOGS=true
fi
if factory_guard_git show-ref --verify --quiet "refs/heads/${BRANCH_NAME}"; then
  HAS_BRANCH=true
fi

if [[ "$DELETE_BRANCH" == true && "$HAS_BRANCH" == true ]]; then
  CURRENT_BRANCH="$(factory_guard_git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  if [[ "$CURRENT_BRANCH" == "$BRANCH_NAME" ]]; then
    echo "Error: Branch '${BRANCH_NAME}' is currently checked out in '${REPO_ROOT}'. Switch to another branch before deleting it." >&2
    exit 1
  fi
fi

if [[ "$HAS_WORKTREE" == false && "$HAS_LOGS" == false && ( "$DELETE_BRANCH" == false || "$HAS_BRANCH" == false ) ]]; then
  echo "Nothing to clean for '${WO_SLUG}' (no worktree or logs found)."
  if [[ "$HAS_BRANCH" == true ]]; then
    echo "Note: Branch '${BRANCH_NAME}' exists; pass --delete-branch to remove it too."
  fi
  exit 0
fi

if [[ "$HAS_LOGS" == true ]] && factory_worktree_lock_held "$REPO_ROOT" "$WO_SLUG"; then
  echo "Error: Another factory operation is currently running for '${WO_SLUG}' (lock held at ${LOG_DIR}/.lock)." >&2
  exit 1
fi

echo "=== Cleanup plan for '${WO_SLUG}' ==="
if [[ "$HAS_WORKTREE" == true ]]; then
  echo "  - Worktree: .worktrees/${WO_SLUG}"
fi
if [[ "$HAS_LOGS" == true ]]; then
  echo "  - Logs:     .worktrees/.logs/${WO_SLUG}"
fi
if [[ "$DELETE_BRANCH" == true && "$HAS_BRANCH" == true ]]; then
  echo "  - Branch:   ${BRANCH_NAME}"
elif [[ "$HAS_BRANCH" == true ]]; then
  echo "  (Preserving branch '${BRANCH_NAME}'; pass --delete-branch to remove it)"
fi

if [[ "$ASSUME_YES" != true ]]; then
  echo ""
  read -r -p "Remove the items listed above? [y/N] " CONFIRM
  if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
    echo "Aborted. Nothing was removed."
    exit 0
  fi
fi

if [[ "$HAS_WORKTREE" == true || "$HAS_LOGS" == true ]]; then
  factory_clean_worktree "$REPO_ROOT" "$WO_SLUG"
fi

if [[ "$DELETE_BRANCH" == true && "$HAS_BRANCH" == true ]]; then
  CURRENT_BRANCH="$(factory_guard_git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  if [[ "$CURRENT_BRANCH" == "$BRANCH_NAME" ]]; then
    echo "Error: Branch '${BRANCH_NAME}' is currently checked out in '${REPO_ROOT}'. Switch to another branch before deleting it." >&2
    exit 1
  fi
  "$_FACTORY_GIT_BIN" -C "$REPO_ROOT" branch -D "$BRANCH_NAME"
fi

echo "=== Cleaned up '${WO_SLUG}' ==="
