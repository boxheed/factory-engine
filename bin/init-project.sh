#!/usr/bin/env bash
# Scaffold or onboard a sibling consumer repository for factory-engine.
# Designed to run on the host (Git Bash on Windows, macOS, or Linux) without jq.
#
# Usage: init-project.sh [--stack <auto|node|python|java|go|rust|bash>] [--devcontainer <side-by-side|replace|keep>] [--no-java] [--no-python] [--go|--no-go] [--rust|--no-rust] [--no-wiki] [--no-commit] [--branch <name>] <target-dir>

set -euo pipefail

ENGINE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

STACK="auto"
DEVCONTAINER_MODE="side-by-side"
EXPLICIT_JAVA=""
EXPLICIT_PYTHON=""
EXPLICIT_GO=""
EXPLICIT_RUST=""
NO_WIKI=false
NO_COMMIT=false
INIT_BRANCH="main"
EXPLICIT_BRANCH=false
TARGET_DIR=""

usage() {
  cat <<'EOF'
Usage: init-project.sh [--stack <auto|node|python|java|go|rust|bash>] [--devcontainer <side-by-side|replace|keep>] [--no-java] [--no-python] [--go|--no-go] [--rust|--no-rust] [--no-wiki] [--no-commit] [--branch <name>] <target-dir>

Options:
  --stack <type>          Stack profile: auto (detect manifests), node, python, java, go, rust, or bash (default: auto)
  --devcontainer <mode>   Existing non-factory .devcontainer/devcontainer.json handling:
                          side-by-side (default: .devcontainer/factory/devcontainer.json),
                          replace (backup original to .pre-factory.bak), or keep (warn only)
  --no-java               Set INSTALL_JAVA="false" in factory devcontainer.json
  --no-python             Set INSTALL_PYTHON="false" in factory devcontainer.json
  --go                    Set INSTALL_GO="true" in factory devcontainer.json
  --no-go                 Set INSTALL_GO="false" in factory devcontainer.json
  --rust                  Set INSTALL_RUST="true" in factory devcontainer.json
  --no-rust               Set INSTALL_RUST="false" in factory devcontainer.json
  --no-wiki               Skip scaffolding docs/wiki/
  --no-commit             Leave files untracked/unstaged without creating an initial commit
  --branch <name>         Initial Git branch (new repos) and pin DEFAULT_BRANCH in containerEnv
  -h, --help              Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --stack)
      if [[ -z "${2:-}" ]]; then
        echo "Error: --stack requires a value (auto, node, python, java, go, rust, or bash)." >&2
        exit 1
      fi
      STACK="$2"
      shift 2
      ;;
    --stack=*)
      STACK="${1#*=}"
      if [[ -z "$STACK" ]]; then
        echo "Error: --stack requires a non-empty value." >&2
        exit 1
      fi
      shift
      ;;
    --devcontainer)
      if [[ -z "${2:-}" ]]; then
        echo "Error: --devcontainer requires a mode (side-by-side, replace, or keep)." >&2
        exit 1
      fi
      DEVCONTAINER_MODE="$2"
      shift 2
      ;;
    --devcontainer=*)
      DEVCONTAINER_MODE="${1#*=}"
      if [[ -z "$DEVCONTAINER_MODE" ]]; then
        echo "Error: --devcontainer requires a non-empty mode." >&2
        exit 1
      fi
      shift
      ;;
    --no-java)
      EXPLICIT_JAVA="false"
      shift
      ;;
    --no-python)
      EXPLICIT_PYTHON="false"
      shift
      ;;
    --go)
      EXPLICIT_GO="true"
      shift
      ;;
    --no-go)
      EXPLICIT_GO="false"
      shift
      ;;
    --rust)
      EXPLICIT_RUST="true"
      shift
      ;;
    --no-rust)
      EXPLICIT_RUST="false"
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
      EXPLICIT_BRANCH=true
      shift 2
      ;;
    --branch=*)
      INIT_BRANCH="${1#*=}"
      if [[ -z "$INIT_BRANCH" ]]; then
        echo "Error: --branch requires a non-empty branch name." >&2
        exit 1
      fi
      EXPLICIT_BRANCH=true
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

case "$STACK" in
  auto|node|python|java|go|rust|bash)
    ;;
  *)
    echo "Error: Invalid --stack '${STACK}' (expected auto, node, python, java, go, rust, or bash)." >&2
    exit 1
    ;;
esac

case "$DEVCONTAINER_MODE" in
  side-by-side|replace|keep)
    ;;
  *)
    echo "Error: Invalid --devcontainer '${DEVCONTAINER_MODE}' (expected side-by-side, replace, or keep)." >&2
    exit 1
    ;;
esac

if [[ "$EXPLICIT_BRANCH" == true ]]; then
  if [[ "$INIT_BRANCH" == *'"'* || "$INIT_BRANCH" == *'\'* ]] \
    || ! git check-ref-format --branch "$INIT_BRANCH" >/dev/null 2>&1; then
    echo "Error: Invalid --branch name '${INIT_BRANCH}'." >&2
    exit 1
  fi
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

replace_json_arg() {
  local file="$1"
  local key="$2"
  local value="$3"
  local tmp
  tmp="$(mktemp "${file}.tmp.XXXXXX")"
  sed -E "s/(\"${key}\":[[:space:]]*\")(true|false)(\")/\1${value}\3/" "$file" > "$tmp"
  mv "$tmp" "$file"
}

inject_devcontainer_default_branch() {
  local file="$1"
  local branch="$2"
  local tmp
  tmp="$(mktemp "${file}.tmp.XXXXXX")"
  awk -v branch="$branch" '
    /"FACTORY_OUTBOX_DIR":[[:space:]]*"\/outbox"[[:space:]]*$/ {
      sub(/[[:space:]]*$/, "")
      print $0 ","
      print "    \"DEFAULT_BRANCH\": \"" branch "\""
      next
    }
    { print }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
}

is_factory_devcontainer() {
  local file="$1"
  [[ -f "$file" ]] && grep -qF '/opt/factory' "$file" && grep -qF 'setup-workspace.sh' "$file"
}

configure_devcontainer_file() {
  local dst="$1"
  local side_by_side="${2:-false}"
  cp "${ENGINE_ROOT}/templates/devcontainer.json" "$dst"
  replace_json_arg "$dst" "INSTALL_JAVA" "$install_java"
  replace_json_arg "$dst" "INSTALL_PYTHON" "$install_python"
  replace_json_arg "$dst" "INSTALL_GO" "$install_go"
  replace_json_arg "$dst" "INSTALL_RUST" "$install_rust"
  if [[ "$side_by_side" == true ]]; then
    local tmp
    tmp="$(mktemp "${dst}.tmp.XXXXXX")"
    sed 's|"\.\./\.\./factory-engine/\.devcontainer|"../../../factory-engine/.devcontainer|g' "$dst" > "$tmp"
    mv "$tmp" "$dst"
  fi
  if [[ "$EXPLICIT_BRANCH" == true ]]; then
    inject_devcontainer_default_branch "$dst" "$INIT_BRANCH"
  fi
}

configure_agents_stack() {
  local file="$1"
  local run_cmd="$2"
  local acc_cmd="$3"
  local tmp
  tmp="$(mktemp "${file}.tmp.XXXXXX")"
  awk -v run_cmd="$run_cmd" -v acc_cmd="$acc_cmd" '
    index($0, "# Replace with your single reproducible start/run command") {
      print "  " run_cmd
      next
    }
    index($0, "# Replace with your acceptance suite command") {
      print "  " acc_cmd
      next
    }
    { print }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
}

has_node_marker=false
has_python_marker=false
has_java_marker=false
has_go_marker=false
has_rust_marker=false
[[ -f "${TARGET_ABS}/package.json" ]] && has_node_marker=true
if [[ -f "${TARGET_ABS}/pyproject.toml" || -f "${TARGET_ABS}/requirements.txt" || -f "${TARGET_ABS}/setup.py" ]]; then
  has_python_marker=true
fi
if [[ -f "${TARGET_ABS}/build.gradle" || -f "${TARGET_ABS}/build.gradle.kts" || -f "${TARGET_ABS}/gradlew" || -f "${TARGET_ABS}/pom.xml" ]]; then
  has_java_marker=true
fi
[[ -f "${TARGET_ABS}/go.mod" ]] && has_go_marker=true
[[ -f "${TARGET_ABS}/Cargo.toml" ]] && has_rust_marker=true

if [[ "$STACK" == "auto" ]]; then
  if [[ "$has_node_marker" == true ]]; then
    RESOLVED_STACK="node"
  elif [[ "$has_python_marker" == true ]]; then
    RESOLVED_STACK="python"
  elif [[ "$has_java_marker" == true ]]; then
    RESOLVED_STACK="java"
  elif [[ "$has_go_marker" == true ]]; then
    RESOLVED_STACK="go"
  elif [[ "$has_rust_marker" == true ]]; then
    RESOLVED_STACK="rust"
  else
    RESOLVED_STACK="generic"
  fi
else
  RESOLVED_STACK="$STACK"
fi

echo "Stack profile: ${RESOLVED_STACK}"

install_java="$has_java_marker"
install_python="$has_python_marker"
install_go="$has_go_marker"
install_rust="$has_rust_marker"
case "$RESOLVED_STACK" in
  python)
    install_python=true
    ;;
  java)
    install_java=true
    ;;
  go)
    install_go=true
    ;;
  rust)
    install_rust=true
    ;;
  generic)
    install_java=true
    install_python=true
    ;;
esac

[[ -n "$EXPLICIT_JAVA" ]] && install_java="$EXPLICIT_JAVA"
[[ -n "$EXPLICIT_PYTHON" ]] && install_python="$EXPLICIT_PYTHON"
[[ -n "$EXPLICIT_GO" ]] && install_go="$EXPLICIT_GO"
[[ -n "$EXPLICIT_RUST" ]] && install_rust="$EXPLICIT_RUST"

DC_PRIMARY="${TARGET_ABS}/.devcontainer/devcontainer.json"
DC_FACTORY="${TARGET_ABS}/.devcontainer/factory/devcontainer.json"
if [[ ! -e "$DC_PRIMARY" ]]; then
  configure_devcontainer_file "$DC_PRIMARY" false
  echo "  created: .devcontainer/devcontainer.json"
elif is_factory_devcontainer "$DC_PRIMARY"; then
  echo "  kept:    .devcontainer/devcontainer.json (factory-engine configured)"
else
  case "$DEVCONTAINER_MODE" in
    side-by-side)
      mkdir -p "${TARGET_ABS}/.devcontainer/factory"
      if [[ -e "$DC_FACTORY" ]]; then
        echo "  kept:    .devcontainer/factory/devcontainer.json"
      else
        configure_devcontainer_file "$DC_FACTORY" true
        echo "  created: .devcontainer/factory/devcontainer.json (side-by-side; existing .devcontainer/devcontainer.json preserved)"
      fi
      ;;
    replace)
      DC_BAK="${TARGET_ABS}/.devcontainer/devcontainer.json.pre-factory.bak"
      if [[ ! -e "$DC_BAK" ]]; then
        cp "$DC_PRIMARY" "$DC_BAK"
      fi
      configure_devcontainer_file "$DC_PRIMARY" false
      echo "  replaced: .devcontainer/devcontainer.json (backup at .devcontainer/devcontainer.json.pre-factory.bak)"
      ;;
    keep)
      echo "  kept:    .devcontainer/devcontainer.json"
      echo "  [WARNING] Existing .devcontainer/devcontainer.json is NOT configured for factory-engine." >&2
      echo "            Re-run with --devcontainer side-by-side or --devcontainer replace so VS Code boots the factory container." >&2
      ;;
  esac
fi

if copy_if_missing "${ENGINE_ROOT}/templates/AGENTS.md" "AGENTS.md"; then
  case "$RESOLVED_STACK" in
    node)
      configure_agents_stack "${TARGET_ABS}/AGENTS.md" \
        'npm start # or: node src/cli.js' \
        'for t in tests/acceptance/*.sh; do bash "$t"; done'
      ;;
    python)
      configure_agents_stack "${TARGET_ABS}/AGENTS.md" \
        'python3 src/main.py # or: python3 -m src' \
        'for t in tests/acceptance/*.sh; do bash "$t"; done'
      ;;
    java)
      configure_agents_stack "${TARGET_ABS}/AGENTS.md" \
        './gradlew run # or: mvn exec:java' \
        'for t in tests/acceptance/*.sh; do bash "$t"; done'
      ;;
    go)
      configure_agents_stack "${TARGET_ABS}/AGENTS.md" \
        'go run ./...' \
        'for t in tests/acceptance/*.sh; do bash "$t"; done'
      ;;
    rust)
      configure_agents_stack "${TARGET_ABS}/AGENTS.md" \
        'cargo run --target-dir /tmp/cargo-target --quiet --' \
        'for t in tests/acceptance/*.sh; do bash "$t"; done'
      ;;
    bash)
      configure_agents_stack "${TARGET_ABS}/AGENTS.md" \
        './src/main.sh' \
        'for t in tests/acceptance/*.sh; do bash "$t"; done'
      ;;
    generic)
      ;;
  esac
else
  missing_agents_markers=()
  grep -qF 'scripts/verify.sh' "${TARGET_ABS}/AGENTS.md" || missing_agents_markers+=("scripts/verify.sh")
  grep -qF 'tests/acceptance' "${TARGET_ABS}/AGENTS.md" || missing_agents_markers+=("tests/acceptance/")
  grep -qF 'docs/work-orders' "${TARGET_ABS}/AGENTS.md" || missing_agents_markers+=("docs/work-orders/")
  if [[ "$NO_WIKI" == false ]]; then
    grep -qF 'docs/wiki' "${TARGET_ABS}/AGENTS.md" || missing_agents_markers+=("docs/wiki/")
  fi
  if (( ${#missing_agents_markers[@]} > 0 )); then
    echo "  [ACTION NEEDED] Existing AGENTS.md is missing factory-engine contract references:"
    for miss in "${missing_agents_markers[@]}"; do
      echo "    - ${miss}"
    done
    echo "                  Leaving AGENTS.md untouched; run 'setup-container.sh' inside the container to merge them via /factory-onboard."
  fi
fi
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
  case "$RESOLVED_STACK" in
    node)
      cat <<'EOF' > "$VERIFY_DST"
#!/usr/bin/env bash
set -euo pipefail
if [[ -f package.json ]] && node -e 'const p = require("./package.json"); process.exit(p.scripts && p.scripts.test ? 0 : 1);' 2>/dev/null; then
  npm test
else
  while IFS= read -r -d '' f; do
    node --check "$f"
  done < <(find src -type f \( -name '*.js' -o -name '*.mjs' -o -name '*.cjs' \) -print0 2>/dev/null || true)
fi
echo "[verify] Node checks passed"
EOF
      ;;
    python)
      cat <<'EOF' > "$VERIFY_DST"
#!/usr/bin/env bash
set -euo pipefail
if command -v pytest >/dev/null 2>&1 && compgen -G "tests/test_*.py" >/dev/null 2>&1; then
  pytest -q
else
  while IFS= read -r -d '' f; do
    python3 -m py_compile "$f"
  done < <(find src -type f -name '*.py' -print0 2>/dev/null || true)
fi
echo "[verify] Python checks passed"
EOF
      ;;
    java)
      cat <<'EOF' > "$VERIFY_DST"
#!/usr/bin/env bash
set -euo pipefail
if [[ -x ./gradlew ]]; then
  ./gradlew --no-daemon check
elif [[ -f pom.xml ]]; then
  mvn -q test
else
  echo "[verify] Java checks passed (configure build tool once added)"
fi
EOF
      ;;
    go)
      cat <<'EOF' > "$VERIFY_DST"
#!/usr/bin/env bash
set -euo pipefail
if [[ -f go.mod ]]; then
  go vet ./...
  go test ./...
else
  while IFS= read -r -d '' f; do
    gofmt -e "$f" >/dev/null
  done < <(find . -path './.worktrees' -prune -o -type f -name '*.go' -print0 2>/dev/null || true)
fi
echo "[verify] Go checks passed"
EOF
      ;;
    rust)
      cat <<'EOF' > "$VERIFY_DST"
#!/usr/bin/env bash
set -euo pipefail
if [[ -f Cargo.toml ]]; then
  cargo check --all-targets
  cargo test
fi
echo "[verify] Rust checks passed"
EOF
      ;;
    bash)
      cat <<'EOF' > "$VERIFY_DST"
#!/usr/bin/env bash
set -euo pipefail
while IFS= read -r -d '' f; do
  bash -n "$f"
  if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -S warning "$f"
  fi
done < <(find src -type f -name '*.sh' -print0 2>/dev/null || true)
echo "[verify] Bash checks passed"
EOF
      ;;
    generic)
      printf '#!/usr/bin/env bash\nset -euo pipefail\necho "[verify] checks passed"\n' > "$VERIFY_DST"
      ;;
  esac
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
    CURRENT_INIT_BRANCH="$(git -C "$TARGET_ABS" symbolic-ref --short HEAD 2>/dev/null || printf '%s' "$INIT_BRANCH")"
    echo "Created initial commit on branch '${CURRENT_INIT_BRANCH}'."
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
echo "     setup-container.sh                         # guided Git identity, agy login, contract & onboarding check"
if [[ "$HAS_COMMITS" == true && "$NO_WIKI" == false ]]; then
  echo "     seed-wiki.sh                               # optional: seed docs/wiki/ from existing codebase"
fi
echo "     plan-wo.sh my-first-feature"
echo "     run-wo.sh docs/work-orders/WO-001-my-first-feature.md"
echo "     ship-wo.sh docs/work-orders/WO-001-my-first-feature.md"
echo "4. Pull shipped /outbox bundles (or export-outbox.sh bundles) back to the host (from ${TARGET_ABS} in Git Bash):"
echo "     ../factory-engine/bin/pull-outbox.sh"
