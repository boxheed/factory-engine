#!/usr/bin/env bash
# Interactive container onboarding and pre-flight check for factory-engine.
# Walks through workspace setup, Git identity, agy login/models, and project contract.
#
# Usage: setup-container.sh [--check] [--onboard] [-h|--help]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

CHECK_ONLY=false
ONBOARD_FORCE=false

usage() {
  cat <<'EOF'
Usage: setup-container.sh [--check] [--onboard] [-h|--help]

Walks interactively through one-time container setup and pre-flight checks:
  1. Workspace clone (/workspace from /repo)
  2. Ring-0 mount & UID isolation status
  3. Git identity (user.name and user.email)
  4. agy CLI authentication and role model validation
  5. Project factory contract checks (AGENTS.md, verify.sh, TEMPLATE.md, etc.)

Options:
  --check     Non-interactive pre-flight check only (no prompts or edits)
  --onboard   Launch interactive agy (/factory-onboard) to configure AGENTS.md and verify.sh
  -h, --help  Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)
      CHECK_ONLY=true
      shift
      ;;
    --onboard)
      ONBOARD_FORCE=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "$CHECK_ONLY" == true && "$ONBOARD_FORCE" == true ]]; then
  echo "Error: --check and --onboard cannot be combined." >&2
  exit 1
fi

FAILURES=0
SAVED_BASHRC=false

ok() {
  printf '  [OK]   %s\n' "$1"
}

warn() {
  printf '  [WARN] %s\n' "$1"
}

fail_check() {
  printf '  [FAIL] %s\n' "$1" >&2
  FAILURES=$((FAILURES + 1))
}

echo "=== [1/5] Workspace Check ==="
REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel 2>/dev/null || true)"
if [[ -z "$REPO_ROOT" && -d /repo && -d /workspace ]]; then
  if [[ "$CHECK_ONLY" == true ]]; then
    fail_check "Not inside a Git workspace. Run: setup-workspace.sh /repo /workspace"
  else
    reply=""
    printf 'Workspace is not cloned yet. Run setup-workspace.sh /repo /workspace now? [Y/n] '
    IFS= read -r reply || true
    if [[ ! "$reply" =~ ^[Nn]$ ]]; then
      "${SCRIPT_DIR}/setup-workspace.sh" /repo /workspace
      cd /workspace
      REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel 2>/dev/null || true)"
    fi
  fi
fi

if [[ -z "$REPO_ROOT" ]]; then
  fail_check "Not inside a Git repository (open /workspace or run setup-workspace.sh /repo /workspace)."
  echo ""
  echo "=== Container setup check failed (${FAILURES} issue(s) found) ===" >&2
  exit 1
fi
CURRENT_WS_BRANCH="$(factory_guard_git -C "$REPO_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")"
ok "Git workspace: ${REPO_ROOT} (branch: ${CURRENT_WS_BRANCH})"
if [[ -d /repo ]]; then
  host_repo_branch="$(GIT_OPTIONAL_LOCKS=0 "$_FACTORY_GIT_BIN" -C /repo -c safe.directory='*' symbolic-ref --short HEAD 2>/dev/null || true)"
  if [[ -n "$host_repo_branch" && "$CURRENT_WS_BRANCH" != "HEAD" && "$host_repo_branch" != "$CURRENT_WS_BRANCH" ]]; then
    warn "Host /repo is on branch '${host_repo_branch}', while /workspace is on '${CURRENT_WS_BRANCH}' (run 'git checkout ${host_repo_branch}' or 'sync-from-host.sh ${host_repo_branch}')."
  fi
fi

echo ""
echo "=== [2/5] Ring-0 & Isolation Status ==="
if [[ -d "$FACTORY_HOME" ]]; then
  if [[ -w "$FACTORY_HOME" ]]; then
    warn "${FACTORY_HOME} is writable (expected read-only mount inside consumer containers)"
  else
    ok "${FACTORY_HOME} is mounted read-only"
  fi
else
  fail_check "FACTORY_HOME '${FACTORY_HOME}' not found (check .devcontainer mounts)"
fi
if [[ -f "${REPO_ROOT}/.devcontainer/devcontainer.json" ]] \
  && ! grep -qF '/opt/factory' "${REPO_ROOT}/.devcontainer/devcontainer.json" \
  && [[ ! -f "${REPO_ROOT}/.devcontainer/factory/devcontainer.json" ]]; then
  warn ".devcontainer/devcontainer.json is not wired for factory-engine (and no .devcontainer/factory/devcontainer.json found)"
fi
if [[ -d /repo ]]; then
  if [[ -w /repo ]]; then
    warn "/repo is writable (expected :ro bind mount)"
  else
    ok "/repo is mounted read-only"
  fi
fi
if [[ -d "$FACTORY_OUTBOX_DIR" ]]; then
  if [[ -w "$FACTORY_OUTBOX_DIR" ]]; then
    ok "Outbox writable: ${FACTORY_OUTBOX_DIR}"
  else
    warn "Outbox not writable: ${FACTORY_OUTBOX_DIR}"
  fi
fi
if factory_uid_isolation_enabled; then
  ok "Per-stage UID isolation is active"
else
  warn "Per-stage UID isolation inactive (using same-UID fallback)"
fi

echo ""
echo "=== [3/5] Git Identity ==="
git_name="$("$_FACTORY_GIT_BIN" -C "$REPO_ROOT" config user.name 2>/dev/null || true)"
git_email="$("$_FACTORY_GIT_BIN" -C "$REPO_ROOT" config user.email 2>/dev/null || true)"

if [[ "$CHECK_ONLY" == true ]]; then
  if [[ -z "$git_name" ]]; then
    fail_check "Git user.name is unset (run: git config --global user.name \"Your Name\")"
  fi
  if [[ -z "$git_email" ]]; then
    fail_check "Git user.email is unset (run: git config --global user.email \"you@example.com\")"
  fi
  if [[ -n "$git_name" && -n "$git_email" ]]; then
    ok "Git identity configured (${git_name} <${git_email}>)"
  fi
else
  if [[ -z "$git_name" ]]; then
    while [[ -z "$git_name" ]]; do
      printf 'Enter Git user.name (for plan/ship commits): '
      if ! IFS= read -r git_name; then
        break
      fi
    done
    if [[ -n "$git_name" ]]; then
      "$_FACTORY_GIT_BIN" config --global user.name "$git_name"
    else
      fail_check "Git user.name is unset."
    fi
  fi
  if [[ -z "$git_email" ]]; then
    while [[ -z "$git_email" ]]; do
      printf 'Enter Git user.email (for plan/ship commits): '
      if ! IFS= read -r git_email; then
        break
      fi
    done
    if [[ -n "$git_email" ]]; then
      "$_FACTORY_GIT_BIN" config --global user.email "$git_email"
    else
      fail_check "Git user.email is unset."
    fi
  fi
  if [[ -n "$git_name" && -n "$git_email" ]]; then
    ok "Git identity configured (${git_name} <${git_email}>)"
  fi
fi

echo ""
echo "=== [4/5] agy Authentication & Models ==="
available=""
if ! command -v "$AGY_BIN" >/dev/null 2>&1; then
  fail_check "CLI '${AGY_BIN}' not found on PATH."
else
  available="$("$AGY_BIN" models 2>/dev/null | awk 'NF > 0 {print $1}' || true)"
  if [[ -z "$available" ]]; then
    if [[ "$CHECK_ONLY" == true ]]; then
      fail_check "'${AGY_BIN} models' returned no models (sign in with '${AGY_BIN}' or set GEMINI_API_KEY)."
    else
      echo "  '${AGY_BIN}' does not appear to be signed in yet (or GEMINI_API_KEY is unset)."
      login_reply=""
      printf "Launch '%s' now to sign in interactively? (exit agy once signed in) [Y/n] " "$AGY_BIN"
      IFS= read -r login_reply || true
      if [[ ! "$login_reply" =~ ^[Nn]$ ]]; then
        "$AGY_BIN" || true
        available="$("$AGY_BIN" models 2>/dev/null | awk 'NF > 0 {print $1}' || true)"
      fi
      if [[ -z "$available" ]]; then
        fail_check "'${AGY_BIN} models' returned no models (sign in with '${AGY_BIN}' or set GEMINI_API_KEY)."
      fi
    fi
  fi

  if [[ -n "$available" ]]; then
    model_count="$(printf '%s\n' "$available" | wc -l | tr -d ' ')"
    ok "'${AGY_BIN}' authenticated (${model_count} model(s) listed)"

    MODEL_EXPORTS=()
    for role_var in PLAN_MODEL BUILD_MODEL QA_MODEL REVIEW_MODEL WIKI_MODEL; do
      current="${!role_var}"
      if grep -qxF "$current" <<< "$available"; then
        ok "${role_var}=${current}"
      elif [[ "$CHECK_ONLY" == true ]]; then
        fail_check "${role_var}='${current}' was not found in '${AGY_BIN} models'."
      else
        warn "${role_var}='${current}' was not found in '${AGY_BIN} models'."
        echo "  Available models:"
        printf '%s\n' "$available" | sed 's/^/    /'
        chosen=""
        while true; do
          printf '  Enter replacement model ID for %s: ' "$role_var"
          if ! IFS= read -r chosen; then
            chosen=""
            break
          fi
          if [[ -n "$chosen" ]] && grep -qxF "$chosen" <<< "$available"; then
            break
          fi
          echo "  Invalid model ID '${chosen}'. Choose one from the list above."
        done
        if [[ -n "$chosen" ]]; then
          printf -v "$role_var" '%s' "$chosen"
          MODEL_EXPORTS+=("export ${role_var}=\"${chosen}\"")
          ok "${role_var}=${chosen}"
        else
          fail_check "${role_var}='${current}' was not found in '${AGY_BIN} models'."
        fi
      fi
    done

    if (( ${#MODEL_EXPORTS[@]} > 0 )) && [[ -n "${HOME:-}" ]]; then
      save_reply=""
      printf 'Save model overrides to %s/.bashrc for future shells? [Y/n] ' "$HOME"
      IFS= read -r save_reply || true
      if [[ ! "$save_reply" =~ ^[Nn]$ ]]; then
        {
          printf '\n# factory-engine model overrides\n'
          printf '%s\n' "${MODEL_EXPORTS[@]}"
        } >> "${HOME}/.bashrc"
        SAVED_BASHRC=true
        ok "Saved model overrides to ${HOME}/.bashrc"
      fi
    fi
  fi
fi

echo ""
echo "=== [5/5] Project Factory Contract ==="
if [[ -f "${REPO_ROOT}/docs/work-orders/TEMPLATE.md" ]]; then
  ok "docs/work-orders/TEMPLATE.md exists"
else
  fail_check "Missing docs/work-orders/TEMPLATE.md"
fi

if [[ "$VERIFY_CMD" == "./scripts/verify.sh" ]]; then
  if [[ -x "${REPO_ROOT}/scripts/verify.sh" ]]; then
    ok "scripts/verify.sh is present and executable"
  elif [[ -f "${REPO_ROOT}/scripts/verify.sh" ]]; then
    fail_check "scripts/verify.sh exists but is not executable (run: git add --chmod=+x scripts/verify.sh)"
  else
    fail_check "Missing scripts/verify.sh"
  fi
else
  ok "Custom VERIFY_CMD configured: ${VERIFY_CMD}"
fi

if [[ -d "${REPO_ROOT}/tests/acceptance" ]]; then
  ok "tests/acceptance/ directory exists"
else
  fail_check "Missing tests/acceptance/ directory"
fi

if [[ -f "${REPO_ROOT}/.gitignore" ]] && grep -Eq '^[[:space:]]*\.worktrees/?([[:space:]]|$)' "${REPO_ROOT}/.gitignore"; then
  ok ".gitignore ignores .worktrees/"
else
  fail_check ".gitignore is missing or does not ignore .worktrees/"
fi

NEEDS_ONBOARD="$ONBOARD_FORCE"
if [[ "$VERIFY_CMD" == "./scripts/verify.sh" && -f "${REPO_ROOT}/scripts/verify.sh" ]]; then
  verify_body="$(awk '!/^[[:space:]]*($|#)/ && !/^set[[:space:]]/' "${REPO_ROOT}/scripts/verify.sh" || true)"
  if [[ "$verify_body" == 'echo "[verify] checks passed"' ]]; then
    NEEDS_ONBOARD=true
  fi
fi

MISSING_AGENTS_ANCHORS=()
if [[ -f "${REPO_ROOT}/AGENTS.md" ]]; then
  ok "AGENTS.md exists"
  if grep -qF '# Replace with your' "${REPO_ROOT}/AGENTS.md"; then
    NEEDS_ONBOARD=true
  fi
  if ! grep -qF "$VERIFY_CMD" "${REPO_ROOT}/AGENTS.md" && ! grep -qF 'scripts/verify.sh' "${REPO_ROOT}/AGENTS.md"; then
    MISSING_AGENTS_ANCHORS+=("${VERIFY_CMD}")
  fi
  if ! grep -qF 'tests/acceptance' "${REPO_ROOT}/AGENTS.md"; then
    MISSING_AGENTS_ANCHORS+=("tests/acceptance/")
  fi
  if ! grep -qF 'docs/work-orders' "${REPO_ROOT}/AGENTS.md"; then
    MISSING_AGENTS_ANCHORS+=("docs/work-orders/")
  fi
  if [[ "$WIKI_DIR" != /* && -d "${REPO_ROOT}/${WIKI_DIR}" ]] && ! grep -qF "$WIKI_DIR" "${REPO_ROOT}/AGENTS.md"; then
    MISSING_AGENTS_ANCHORS+=("${WIKI_DIR}/")
  fi
  if (( ${#MISSING_AGENTS_ANCHORS[@]} > 0 )); then
    missing_list="$(printf '%s, ' "${MISSING_AGENTS_ANCHORS[@]}")"
    missing_list="${missing_list%, }"
    warn "AGENTS.md is missing factory-engine contract references: ${missing_list}"
    NEEDS_ONBOARD=true
  fi
else
  fail_check "Missing AGENTS.md"
fi

NEEDS_WIKI_SEED=false
if [[ "$WIKI_DIR" != /* && -d "${REPO_ROOT}/${WIKI_DIR}" && -f "${REPO_ROOT}/${WIKI_DIR}/index.md" ]]; then
  wiki_nonempty="$(awk 'NF > 0 { n++ } END { print n + 0 }' "${REPO_ROOT}/${WIKI_DIR}/index.md")"
  if grep -qF 'Initial project scaffold' "${REPO_ROOT}/${WIKI_DIR}/index.md" || (( wiki_nonempty <= 6 )); then
    repo_commit_count="$(factory_guard_git -C "$REPO_ROOT" rev-list --count HEAD 2>/dev/null || echo 0)"
    has_brownfield_content=false
    if (( repo_commit_count > 1 )); then
      has_brownfield_content=true
    else
      for manifest in package.json pyproject.toml requirements.txt setup.py go.mod Cargo.toml pom.xml build.gradle build.gradle.kts; do
        if [[ -f "${REPO_ROOT}/${manifest}" ]]; then
          has_brownfield_content=true
          break
        fi
      done
    fi
    if [[ "$has_brownfield_content" == false && -d "${REPO_ROOT}/src" ]]; then
      if [[ -n "$(find "${REPO_ROOT}/src" -mindepth 1 -maxdepth 2 -type f -print -quit 2>/dev/null || true)" ]]; then
        has_brownfield_content=true
      fi
    fi
    if [[ "$has_brownfield_content" == true ]]; then
      NEEDS_WIKI_SEED=true
    fi
  fi
fi

MADE_COMMIT=false
if [[ "$CHECK_ONLY" == false && "$NEEDS_ONBOARD" == true && -n "$available" ]]; then
  run_onboard=false
  if [[ "$ONBOARD_FORCE" == true ]]; then
    run_onboard=true
  else
    onboard_reply=""
    if (( ${#MISSING_AGENTS_ANCHORS[@]} > 0 )); then
      printf 'AGENTS.md is missing factory-engine contract sections. Launch interactive %s (/factory-onboard) to reconcile it now? [y/N] ' "$AGY_BIN"
    else
      printf 'AGENTS.md or scripts/verify.sh still uses starter placeholders. Launch interactive %s (/factory-onboard) to configure them now? [y/N] ' "$AGY_BIN"
    fi
    IFS= read -r onboard_reply || true
    if [[ "$onboard_reply" =~ ^[Yy]$ ]]; then
      run_onboard=true
    fi
  fi

  if [[ "$run_onboard" == true ]]; then
    echo ""
    echo "Launching interactive onboarding (${PLAN_MODEL})."
    echo "Inside ${AGY_BIN}, run:"
    echo "  /factory-onboard"
    echo "Exit ${AGY_BIN} when onboarding updates are ready."
    echo ""
    (
      cd "$REPO_ROOT"
      factory_launch_interactive "$PLAN_MODEL"
    )
    if [[ -n "$(factory_guard_git -C "$REPO_ROOT" status --porcelain 2>/dev/null || true)" ]]; then
      echo ""
      echo "=== Onboarding Diff Summary ==="
      factory_guard_git -C "$REPO_ROOT" diff --stat
      factory_guard_git -C "$REPO_ROOT" status --short
      commit_reply=""
      printf 'Commit onboarding updates to current branch? [y/N] '
      IFS= read -r commit_reply || true
      if [[ "$commit_reply" =~ ^[Yy]$ ]]; then
        "$_FACTORY_GIT_BIN" -C "$REPO_ROOT" add -A
        if [[ -f "${REPO_ROOT}/scripts/verify.sh" ]]; then
          "$_FACTORY_GIT_BIN" -C "$REPO_ROOT" add --chmod=+x scripts/verify.sh
        fi
        "$_FACTORY_GIT_BIN" -C "$REPO_ROOT" commit -m "chore(factory): configure AGENTS.md and verify.sh"
        MADE_COMMIT=true
        ok "Committed onboarding updates"
      else
        warn "Left onboarding changes uncommitted (review and commit before running run-wo.sh)."
      fi
    fi
  fi
fi

if [[ "$CHECK_ONLY" == false && "$NEEDS_WIKI_SEED" == true && -n "$available" && -x "${SCRIPT_DIR}/seed-wiki.sh" ]] \
  && [[ -z "$(factory_guard_git -C "$REPO_ROOT" status --porcelain 2>/dev/null || true)" ]]; then
  wiki_reply=""
  printf 'Repository appears brownfield with a minimal wiki stub in %s. Run seed-wiki.sh now to populate it? [y/N] ' "$WIKI_DIR"
  IFS= read -r wiki_reply || true
  if [[ "$wiki_reply" =~ ^[Yy]$ ]]; then
    (
      cd "$REPO_ROOT"
      "${SCRIPT_DIR}/seed-wiki.sh"
    )
    if [[ -n "$(factory_guard_git -C "$REPO_ROOT" status --porcelain -- "$WIKI_DIR" 2>/dev/null || true)" ]]; then
      wiki_commit_reply=""
      printf 'Commit seeded wiki updates in %s to current branch? [y/N] ' "$WIKI_DIR"
      IFS= read -r wiki_commit_reply || true
      if [[ "$wiki_commit_reply" =~ ^[Yy]$ ]]; then
        "$_FACTORY_GIT_BIN" -C "$REPO_ROOT" add "$WIKI_DIR"
        "$_FACTORY_GIT_BIN" -C "$REPO_ROOT" commit -m "docs(wiki): seed project knowledge base"
        MADE_COMMIT=true
        ok "Committed seeded wiki updates"
      else
        warn "Left seeded wiki changes uncommitted in ${WIKI_DIR}."
      fi
    fi
  fi
fi

if [[ "$CHECK_ONLY" == false && "$MADE_COMMIT" == true && -d "$FACTORY_OUTBOX_DIR" && -w "$FACTORY_OUTBOX_DIR" && -x "${SCRIPT_DIR}/export-outbox.sh" ]]; then
  export_reply=""
  printf 'Export onboarding commit(s) to %s/onboard.bundle for host pull? [Y/n] ' "$FACTORY_OUTBOX_DIR"
  IFS= read -r export_reply || true
  if [[ ! "$export_reply" =~ ^[Nn]$ ]]; then
    (
      cd "$REPO_ROOT"
      "${SCRIPT_DIR}/export-outbox.sh" --name onboard
    )
  fi
fi

if [[ -f "${REPO_ROOT}/AGENTS.md" ]] && grep -qF '# Replace with your' "${REPO_ROOT}/AGENTS.md"; then
  warn "AGENTS.md still has '# Replace with your' placeholders — fill in your app run & acceptance commands (or run setup-container.sh --onboard), then commit."
fi

if [[ "$WIKI_DIR" != /* && ! -d "${REPO_ROOT}/${WIKI_DIR}" ]]; then
  warn "Optional wiki directory '${WIKI_DIR}' not found"
fi

if [[ -n "$(factory_guard_git -C "$REPO_ROOT" status --porcelain 2>/dev/null || true)" ]]; then
  warn "Working tree has uncommitted changes (commit before running run-wo.sh / ship-wo.sh)"
fi

echo ""
if (( FAILURES > 0 )); then
  echo "=== Container setup check failed (${FAILURES} issue(s) found) ===" >&2
  exit 1
fi

echo "=== Container is ready for factory-engine ==="
if [[ "$SAVED_BASHRC" == true ]]; then
  echo "Reload your shell to apply saved model overrides:"
  echo "  source ~/.bashrc"
fi
echo "Next steps:"
echo "  plan-wo.sh <slug>"
echo "  run-wo.sh docs/work-orders/WO-001-<slug>.md"
echo "  ship-wo.sh docs/work-orders/WO-001-<slug>.md"
