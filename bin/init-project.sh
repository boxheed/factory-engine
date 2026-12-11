#!/usr/bin/env bash
# Scaffold or onboard a sibling consumer repository for factory-engine.
# Designed to run on the host (Git Bash on Windows, macOS, or Linux) without jq.
#
# Usage: init-project.sh [--no-java] [--no-python] [--no-wiki] [--no-commit] [--branch <name>] <target-dir>

set -euo pipefail

ENGINE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

NO_JAVA=false
NO_PYTHON=false
NO_WIKI=false
NO_COMMIT=false
INIT_BRANCH="main"
TARGET_DIR=""

usage() {
  cat <<'EOF'
Usage: init-project.sh [--no-java] [--no-python] [--no-wiki] [--no-commit] [--branch <name>] <target-dir>

Options:
  --no-java       Set INSTALL_JAVA="false" in .devcontainer/devcontainer.json
  --no-python     Set INSTALL_PYTHON="false" in .devcontainer/devcontainer.json
  --no-wiki       Skip scaffolding docs/wiki/
  --no-commit     Leave files untracked/unstaged without creating an initial commit
  --branch <name> Initial Git branch name when initializing a new repo (default: main)
  -h, --help      Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-java)
      NO_JAVA=true
      shift
      ;;
    --no-python)
      NO_PYTHON=true
      shift
      ;;
    --no-wiki)
      NO_WIKI=true
      shift
      ;;
    --no-commit)
      NO_COMMIT=true
      shift
      ;;
    --branch)
      if [[ -z "${2:-}" ]]; then
        echo "Error: --branch requires a branch name." >&2
        exit 1
      fi
      INIT_BRANCH="$2"
      shift 2
      ;;
    --branch=*)
      INIT_BRANCH="${1#*=}"
      if [[ -z "$INIT_BRANCH" ]]; then
        echo "Error: --branch requires a non-empty branch name." >&2
        exit 1
      fi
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
      if [[ -n "$TARGET_DIR" ]]; then
        echo "Error: Unexpected argument: $1" >&2
        usage >&2
        exit 1
      fi
      TARGET_DIR="$1"
      shift
      ;;
  esac
done

if [[ -z "$TARGET_DIR" ]]; then
  usage >&2
  exit 1
fi

resolve_target_abs() {
  local raw="${1//\\//}"
  while [[ "$raw" != "/" && "$raw" == */ ]]; do
    raw="${raw%/}"
  done
  local probe="$raw"
  local suffix=""
  local parent base
  while [[ ! -d "$probe" ]]; do
    parent="$(dirname "$probe")"
    base="$(basename "$probe")"
    if [[ "$parent" == "$probe" ]]; then
      break
    fi
    if [[ -z "$suffix" ]]; then
      suffix="$base"
    else
      suffix="${base}/${suffix}"
    fi
    probe="$parent"
  done

  if [[ ! -d "$probe" ]]; then
    echo "Error: Could not resolve existing parent directory for '${1}'." >&2
    return 1
  fi

  local base_abs
  base_abs="$(cd "$probe" && pwd -P)"
  if [[ -n "$suffix" ]]; then
    printf '%s/%s\n' "${base_abs%/}" "$suffix"
  else
    printf '%s\n' "$base_abs"
  fi
}

TARGET_ABS="$(resolve_target_abs "$TARGET_DIR")"

if [[ "$TARGET_ABS" == "$ENGINE_ROOT" || "$TARGET_ABS" == "${ENGINE_ROOT}/"* ]]; then
  echo "Error: Target directory '${TARGET_ABS}' cannot be inside factory-engine (${ENGINE_ROOT})." >&2
  exit 1
fi

ENGINE_PARENT="$(dirname "$ENGINE_ROOT")"
TARGET_PARENT="$(dirname "$TARGET_ABS")"
if [[ "$TARGET_PARENT" != "$ENGINE_PARENT" ]]; then
  echo "Warning: '${TARGET_ABS}' is not a sibling of '${ENGINE_ROOT}'." >&2
  echo "         .devcontainer/devcontainer.json mounts ../factory-engine; adjust its mount if needed." >&2
fi

mkdir -p "$TARGET_ABS"
TARGET_ABS="$(cd "$TARGET_ABS" && pwd -P)"
PROJECT_NAME="$(basename "$TARGET_ABS")"

HAS_COMMITS=false
if [[ ! -e "${TARGET_ABS}/.git" ]]; then
  git -C "$TARGET_ABS" init -q -b "$INIT_BRANCH"
  echo "Initialized Git repository in ${TARGET_ABS} (branch: ${INIT_BRANCH})"
elif git -C "$TARGET_ABS" rev-parse --verify HEAD >/dev/null 2>&1; then
  HAS_COMMITS=true
fi

# Seed repo-local Git identity from host config so setup-workspace.sh can
# propagate it into /workspace without mounting host ~/.gitconfig.
host_git_name="${GIT_AUTHOR_NAME:-$(git config user.name 2>/dev/null || true)}"
host_git_email="${GIT_AUTHOR_EMAIL:-$(git config user.email 2>/dev/null || true)}"
if [[ -z "$(git -C "$TARGET_ABS" config --local user.name 2>/dev/null || true)" && -n "$host_git_name" ]]; then
  git -C "$TARGET_ABS" config --local user.name "$host_git_name"
fi
if [[ -z "$(git -C "$TARGET_ABS" config --local user.email 2>/dev/null || true)" && -n "$host_git_email" ]]; then
  git -C "$TARGET_ABS" config --local user.email "$host_git_email"
fi

mkdir -p \
  "${TARGET_ABS}/.devcontainer" \
  "${TARGET_ABS}/docs/work-orders" \
  "${TARGET_ABS}/docs/adrs" \
  "${TARGET_ABS}/scripts" \
  "${TARGET_ABS}/tests/acceptance" \
  "${TARGET_ABS}/src"

if [[ "$NO_WIKI" == false ]]; then
  mkdir -p "${TARGET_ABS}/docs/wiki"
fi

copy_if_missing() {
  local src="$1"
  local rel="$2"
  local dst="${TARGET_ABS}/${rel}"
  if [[ -e "$dst" ]]; then
    echo "  kept:    ${rel}"
    return 1
  fi
  cp "$src" "$dst"
  echo "  created: ${rel}"
  return 0
}

replace_json_arg_false() {
  local file="$1"
  local key="$2"
  local tmp
  tmp="$(mktemp "${file}.tmp.XXXXXX")"
  sed -E "s/(\"${key}\":[[:space:]]*\")true(\")/\1false\2/" "$file" > "$tmp"
  mv "$tmp" "$file"
}

if copy_if_missing "${ENGINE_ROOT}/templates/devcontainer.json" ".devcontainer/devcontainer.json"; then
  if [[ "$NO_JAVA" == true ]]; then
    replace_json_arg_false "${TARGET_ABS}/.devcontainer/devcontainer.json" "INSTALL_JAVA"
  fi
  if [[ "$NO_PYTHON" == true ]]; then
    replace_json_arg_false "${TARGET_ABS}/.devcontainer/devcontainer.json" "INSTALL_PYTHON"
  fi
fi

copy_if_missing "${ENGINE_ROOT}/templates/AGENTS.md" "AGENTS.md" || true
copy_if_missing "${ENGINE_ROOT}/templates/work-order-TEMPLATE.md" "docs/work-orders/TEMPLATE.md" || true

GITIGNORE_DST="${TARGET_ABS}/.gitignore"
if [[ ! -e "$GITIGNORE_DST" ]]; then
  cp "${ENGINE_ROOT}/tests/fixtures/sample-project/.gitignore" "$GITIGNORE_DST"
  echo "  created: .gitignore"
elif grep -Eq '^[[:space:]]*\.worktrees/?([[:space:]]|$)' "$GITIGNORE_DST"; then
  echo "  kept:    .gitignore"
else
  printf '\n# Factory worktrees & logs\n.worktrees/\n' >> "$GITIGNORE_DST"
  echo "  updated: .gitignore (added .worktrees/)"
fi

GITATTR_DST="${TARGET_ABS}/.gitattributes"
if [[ ! -e "$GITATTR_DST" ]]; then
  printf '* text=auto eol=lf\n*.sh text eol=lf\n' > "$GITATTR_DST"
  echo "  created: .gitattributes"
else
  echo "  kept:    .gitattributes"
fi

if [[ "$NO_WIKI" == false ]]; then
  copy_if_missing "${ENGINE_ROOT}/tests/fixtures/sample-project/docs/wiki/index.md" "docs/wiki/index.md" || true
  copy_if_missing "${ENGINE_ROOT}/tests/fixtures/sample-project/docs/wiki/log.md" "docs/wiki/log.md" || true
fi

VERIFY_DST="${TARGET_ABS}/scripts/verify.sh"
if [[ ! -e "$VERIFY_DST" ]]; then
  printf '#!/usr/bin/env bash\nset -euo pipefail\necho "[verify] checks passed"\n' > "$VERIFY_DST"
  chmod +x "$VERIFY_DST"
  echo "  created: scripts/verify.sh"
else
  echo "  kept:    scripts/verify.sh"
fi

SMOKE_DST="${TARGET_ABS}/tests/acceptance/smoke.sh"
if [[ ! -e "$SMOKE_DST" ]]; then
  printf '#!/usr/bin/env bash\nset -euo pipefail\necho "[acceptance] smoke check passed"\n' > "$SMOKE_DST"
  chmod +x "$SMOKE_DST"
  echo "  created: tests/acceptance/smoke.sh"
else
  echo "  kept:    tests/acceptance/smoke.sh"
fi

if [[ "$HAS_COMMITS" == false && "$NO_COMMIT" == false ]]; then
  git -C "$TARGET_ABS" add -A
  exec_files=()
  [[ -e "$VERIFY_DST" ]] && exec_files+=("scripts/verify.sh")
  [[ -e "$SMOKE_DST" ]] && exec_files+=("tests/acceptance/smoke.sh")
  if (( ${#exec_files[@]} > 0 )); then
    git -C "$TARGET_ABS" add --chmod=+x "${exec_files[@]}"
  fi

  git_name="${GIT_AUTHOR_NAME:-$(git -C "$TARGET_ABS" config user.name 2>/dev/null || true)}"
  git_email="${GIT_AUTHOR_EMAIL:-$(git -C "$TARGET_ABS" config user.email 2>/dev/null || true)}"
  if [[ -n "$git_name" && -n "$git_email" ]]; then
    git -C "$TARGET_ABS" commit -q -m "chore: bootstrap factory project"
    echo "Created initial commit on branch '${INIT_BRANCH}'."
  else
    echo "Note: Files are staged, but Git user.name/user.email is not configured."
    echo "Run inside ${TARGET_ABS}:"
    echo "  git config user.name \"Your Name\""
    echo "  git config user.email \"you@example.com\""
    echo "  git commit -m \"chore: bootstrap factory project\""
  fi
else
  echo ""
  echo "Skipped automatic commit (existing repository or --no-commit)."
  echo "Review changes, then stage with executable permissions and commit:"
  echo "  git -C \"${TARGET_ABS}\" add -A"
  echo "  git -C \"${TARGET_ABS}\" add --chmod=+x scripts/verify.sh tests/acceptance/smoke.sh"
  echo "  git -C \"${TARGET_ABS}\" commit -m \"chore: onboard project to factory-engine\""
fi

echo ""
echo "=== Next Steps for ${PROJECT_NAME} ==="
echo "1. Customize AGENTS.md, scripts/verify.sh, and starter code in src/ (and commit if updated)."
echo "2. Open ${TARGET_ABS} in VS Code and run: Dev Containers: Rebuild and Reopen in Container"
echo "3. Inside the container terminal:"
echo "     setup-container.sh                         # guided Git identity, agy login & pre-flight check"
echo "     plan-wo.sh my-first-feature"
echo "     run-wo.sh docs/work-orders/WO-001-my-first-feature.md"
echo "     ship-wo.sh docs/work-orders/WO-001-my-first-feature.md"
echo "4. Pull shipped /outbox bundles back to the host (from ${TARGET_ABS} in Git Bash):"
echo "     MSYS_NO_PATHCONV=1 docker run --rm -v \"${PROJECT_NAME}-outbox:/outbox:ro\" -v \"\$(pwd -W 2>/dev/null || pwd):/host\" alpine/git -C /host pull /outbox/wo-001-my-first-feature.bundle ${INIT_BRANCH}"
