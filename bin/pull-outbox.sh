#!/usr/bin/env bash
# Pull a shipped Git bundle from a project's /outbox Docker volume onto the host checkout.
# Works in Windows Git Bash, macOS, and Linux using native host git and the cached base image.
#
# Usage: pull-outbox.sh [--list] [--volume <name>] [--branch <name>] [--repo <dir>] [--allow-merge] [-h|--help] [bundle-or-slug]

set -euo pipefail

ENGINE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
DOCKER_BIN="${DOCKER_BIN:-docker}"

HELPER_IMAGE=""
if [[ -n "${FACTORY_OUTBOX_HELPER_IMAGE:-}" ]]; then
  HELPER_IMAGE="$FACTORY_OUTBOX_HELPER_IMAGE"
elif [[ -f "${ENGINE_ROOT}/.devcontainer/Dockerfile" ]]; then
  HELPER_IMAGE="$(awk '/^FROM / {print $2; exit}' "${ENGINE_ROOT}/.devcontainer/Dockerfile" || true)"
fi
HELPER_IMAGE="${HELPER_IMAGE:-alpine}"

LIST_ONLY=false
VOLUME_ARG=""
BRANCH_ARG=""
REPO_ARG="."
REPO_EXPLICIT=false
ALLOW_MERGE=false
BUNDLE_ARG=""

usage() {
  cat <<'EOF'
Usage: pull-outbox.sh [--list] [--volume <name>] [--branch <name>] [--repo <dir>] [--allow-merge] [-h|--help] [bundle-or-slug]

Pulls a verified .bundle from the project's /outbox Docker volume into the host repository.
If [bundle-or-slug] is omitted, pulls the most recently shipped *.bundle in the volume.

Options:
  --list           List available *.bundle files in the outbox volume (newest first)
  --volume <name>  Override Docker outbox volume name (default: <repo-basename>-outbox)
  --branch <name>  Branch to pull from the bundle (default: current host branch)
  --repo <dir>     Host repository directory (default: current directory)
  --allow-merge    Allow non-fast-forward merge instead of --ff-only
  -h, --help       Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --list)
      LIST_ONLY=true
      shift
      ;;
    --volume)
      if [[ -z "${2:-}" ]]; then
        echo "Error: --volume requires a volume name." >&2
        exit 1
      fi
      VOLUME_ARG="$2"
      shift 2
      ;;
    --volume=*)
      VOLUME_ARG="${1#*=}"
      if [[ -z "$VOLUME_ARG" ]]; then
        echo "Error: --volume requires a non-empty volume name." >&2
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
    --repo)
      if [[ -z "${2:-}" ]]; then
        echo "Error: --repo requires a directory path." >&2
        exit 1
      fi
      REPO_ARG="$2"
      REPO_EXPLICIT=true
      shift 2
      ;;
    --repo=*)
      REPO_ARG="${1#*=}"
      if [[ -z "$REPO_ARG" ]]; then
        echo "Error: --repo requires a non-empty directory path." >&2
        exit 1
      fi
      REPO_EXPLICIT=true
      shift
      ;;
    --allow-merge)
      ALLOW_MERGE=true
      shift
      ;;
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
      if [[ -n "$BUNDLE_ARG" ]]; then
        echo "Error: Unexpected argument: $1" >&2
        usage >&2
        exit 1
      fi
      BUNDLE_ARG="$1"
      shift
      ;;
  esac
done

BUNDLE_FILE=""
if [[ -n "$BUNDLE_ARG" ]]; then
  if [[ "$BUNDLE_ARG" == */* || "$BUNDLE_ARG" == *\\* || "$BUNDLE_ARG" == *..* ]]; then
    echo "Error: Invalid bundle name '${BUNDLE_ARG}' (must be a bundle filename or slug, not a path)." >&2
    exit 1
  fi
  if [[ "$BUNDLE_ARG" == *.bundle ]]; then
    BUNDLE_FILE="$BUNDLE_ARG"
  else
    BUNDLE_FILE="${BUNDLE_ARG}.bundle"
  fi
fi

REPO_ROOT=""
if [[ "$LIST_ONLY" == false || -z "$VOLUME_ARG" || "$REPO_EXPLICIT" == true ]]; then
  if [[ ! -d "$REPO_ARG" ]]; then
    echo "Error: Repository directory not found: ${REPO_ARG}" >&2
    exit 1
  fi
  if ! REPO_ROOT="$(git -C "$REPO_ARG" rev-parse --show-toplevel 2>/dev/null)"; then
    echo "Error: '${REPO_ARG}' is not inside a Git repository." >&2
    exit 1
  fi
fi

if [[ -n "$VOLUME_ARG" ]]; then
  OUTBOX_VOLUME="$VOLUME_ARG"
else
  OUTBOX_VOLUME="$(basename "$REPO_ROOT")-outbox"
fi

if ! command -v "$DOCKER_BIN" >/dev/null 2>&1; then
  echo "Error: '${DOCKER_BIN}' not found on PATH." >&2
  exit 1
fi

if ! MSYS_NO_PATHCONV=1 "$DOCKER_BIN" volume inspect "$OUTBOX_VOLUME" >/dev/null 2>&1; then
  echo "Error: Docker volume '${OUTBOX_VOLUME}' not found (pass --volume <name> if customized)." >&2
  exit 1
fi

run_in_outbox() {
  local cmd="$1"
  shift
  MSYS_NO_PATHCONV=1 "$DOCKER_BIN" run --rm -v "${OUTBOX_VOLUME}:/outbox:ro" "$HELPER_IMAGE" sh -c "$cmd" _ "$@"
}

if [[ "$LIST_ONLY" == true ]]; then
  bundles="$(run_in_outbox 'ls -1t /outbox/*.bundle 2>/dev/null | sed "s|^/outbox/||"' || true)"
  if [[ -z "$bundles" ]]; then
    echo "No bundles found in volume '${OUTBOX_VOLUME}'."
  else
    echo "=== Bundles in ${OUTBOX_VOLUME} (newest first) ==="
    printf '%s\n' "$bundles"
  fi
  exit 0
fi

if [[ -n "$(git -C "$REPO_ROOT" status --porcelain)" ]]; then
  echo "Error: Host repository '${REPO_ROOT}' has uncommitted changes. Commit or stash them before pulling." >&2
  exit 1
fi

if [[ -n "$BRANCH_ARG" ]]; then
  TARGET_BRANCH="$BRANCH_ARG"
else
  TARGET_BRANCH="$(git -C "$REPO_ROOT" rev-parse --abbrev-ref HEAD)"
  if [[ "$TARGET_BRANCH" == "HEAD" ]]; then
    echo "Error: Host HEAD is detached. Pass --branch <name> explicitly." >&2
    exit 1
  fi
fi

if [[ -z "$BUNDLE_FILE" ]]; then
  BUNDLE_FILE="$(run_in_outbox 'ls -1t /outbox/*.bundle 2>/dev/null | head -n 1 | sed "s|^/outbox/||"' || true)"
  if [[ -z "$BUNDLE_FILE" ]]; then
    echo "Error: No *.bundle files found in volume '${OUTBOX_VOLUME}'." >&2
    exit 1
  fi
fi

if ! run_in_outbox 'test -f "/outbox/$1"' "$BUNDLE_FILE"; then
  echo "Error: Bundle '/outbox/${BUNDLE_FILE}' not found in volume '${OUTBOX_VOLUME}'." >&2
  echo "Run '$(basename "$0") --list --volume ${OUTBOX_VOLUME}' to see available bundles." >&2
  exit 1
fi

TMP_BUNDLE="$(mktemp "${TMPDIR:-/tmp}/factory-outbox-bundle.XXXXXX")"
trap 'rm -f "$TMP_BUNDLE"' EXIT

echo "=== Extracting ${BUNDLE_FILE} from ${OUTBOX_VOLUME} ==="
run_in_outbox 'cat "/outbox/$1"' "$BUNDLE_FILE" > "$TMP_BUNDLE"

if [[ "$ALLOW_MERGE" == true ]]; then
  git -C "$REPO_ROOT" pull --no-rebase --no-edit "$TMP_BUNDLE" "$TARGET_BRANCH"
else
  rc=0
  git -C "$REPO_ROOT" pull --ff-only "$TMP_BUNDLE" "$TARGET_BRANCH" || rc=$?
  if (( rc != 0 )); then
    echo "" >&2
    echo "Hint: Fast-forward pull failed (the host branch '${TARGET_BRANCH}' and bundle have likely diverged)." >&2
    echo "To merge the bundle into '${TARGET_BRANCH}', re-run with --allow-merge:" >&2
    echo "  $(basename "$0") --allow-merge${BUNDLE_ARG:+ ${BUNDLE_ARG}}" >&2
    echo "After merging on the host, run 'sync-from-host.sh' inside the container to fast-forward /workspace." >&2
    exit "$rc"
  fi
fi

echo ""
echo "=== Pulled ${BUNDLE_FILE} into ${TARGET_BRANCH} ==="
git -C "$REPO_ROOT" log --oneline -n 5
