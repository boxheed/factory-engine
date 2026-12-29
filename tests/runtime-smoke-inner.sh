#!/usr/bin/env bash
# Inner assertions executed inside the `runtime` container to verify non-root user,
# kernel-enforced read-only mounts, hooks/PATH wiring, skills.json, and setup-workspace.sh.

set -euo pipefail

echo "[smoke] user=$(id -un) uid=$(id -u)"
test "$(id -un)" = "vscode"
test "$(id -u)" -ne 0
test "$(awk '/^CapEff:/ {print $2}' /proc/self/status)" = "0000000000000000"
test "$(awk '/^CapBnd:/ {print $2}' /proc/self/status)" = "00000000200000c1"

# Verify one-way sudo boundary: zero root escalation, zero arbitrary command execution
if sudo -n -u root true 2>/dev/null; then
  echo "ERROR: vscode must not be able to sudo to root!" >&2
  exit 1
fi
if sudo -n -u factory-build /bin/true 2>/dev/null; then
  echo "ERROR: vscode must not be able to run arbitrary commands as stage users!" >&2
  exit 1
fi
sudo -n -u factory-review /usr/local/libexec/factory/run-stage --probe

# Kernel-enforced read-only mounts & root-owned configs
if touch /opt/factory/.write-probe 2>/dev/null; then
  echo "ERROR: /opt/factory is writable!" >&2
  exit 1
fi
if touch /repo/.write-probe 2>/dev/null; then
  echo "ERROR: /repo is writable!" >&2
  exit 1
fi
if touch /opt/external-skills/.write-probe 2>/dev/null; then
  echo "ERROR: /opt/external-skills is writable!" >&2
  exit 1
fi
if touch /etc/factory/skills.json 2>/dev/null || touch /home/vscode/.gemini/config/skills.json 2>/dev/null; then
  echo "ERROR: skills.json is writable by vscode!" >&2
  exit 1
fi
if rm -f /home/vscode/.gemini/config/skills.json 2>/dev/null; then
  echo "ERROR: vscode unlinked skills.json symlink!" >&2
  exit 1
fi
mkdir -p /home/vscode/.gemini/config/projects
rmdir /home/vscode/.gemini/config/projects
test "$(stat -c '%a' /outbox)" = "700"
test "$(stat -c '%a' /home/vscode)" = "700"
for auth_dir in /home/vscode/.gemini/antigravity-cli /home/vscode/.config/antigravity; do
  test -d "$auth_dir"
  test -w "$auth_dir"
  test "$(stat -c '%a' "$auth_dir")" = "700"
done

# Per-role persistent toolchain caches: strict 0700 per-UID ownership
test "$(stat -c '%a %U:%G' /var/cache/factory)" = "755 root:root"
test "$(stat -c '%a %U:%G' /var/cache/factory/build)" = "700 factory-build:factory-build"
test "$(stat -c '%a %U:%G' /var/cache/factory/qa)" = "700 factory-qa:factory-qa"
for cdir in /var/cache/factory/build /var/cache/factory/qa; do
  if ls "$cdir" >/dev/null 2>&1 || touch "${cdir}/probe" 2>/dev/null; then
    echo "ERROR: vscode accessed isolated cache '${cdir}'!" >&2
    exit 1
  fi
done

# System-wide Git hooks, tab completion & PATH wiring
test "$(git config --system --get core.hooksPath)" = "/opt/factory/githooks"
test -f /opt/factory/completions/factory.bash
bash -n /opt/factory/completions/factory.bash
bash -c 'source /opt/factory/completions/factory.bash && declare -F _factory_completions >/dev/null'
command -v factory >/dev/null
factory --help >/dev/null
command -v setup-workspace.sh >/dev/null
command -v setup-container.sh >/dev/null
setup-container.sh --help >/dev/null
command -v sync-from-host.sh >/dev/null
sync-from-host.sh --help >/dev/null
command -v export-outbox.sh >/dev/null
export-outbox.sh --help >/dev/null
command -v seed-wiki.sh >/dev/null
seed-wiki.sh --help >/dev/null
command -v run-wo.sh >/dev/null
command -v clean-wo.sh >/dev/null
clean-wo.sh --help >/dev/null
command -v check-updates.sh >/dev/null
check-updates.sh --help >/dev/null
test "$(command -v agy)" = "/usr/local/bin/agy"
if test -w /usr/local/bin/agy || touch /usr/local/bin/agy 2>/dev/null; then
  echo "ERROR: /usr/local/bin/agy is writable by $(id -un)!" >&2
  exit 1
fi
if test -w /usr/local/libexec/factory/run-stage || touch /usr/local/libexec/factory/run-stage 2>/dev/null; then
  echo "ERROR: /usr/local/libexec/factory/run-stage is writable by $(id -un)!" >&2
  exit 1
fi
case ":${PATH}:" in
  *:/usr/bin:*:/home/vscode/.local/bin:*) ;;
  *)
    echo "ERROR: /usr/bin does not precede /home/vscode/.local/bin in PATH (${PATH})" >&2
    exit 1
    ;;
esac

# Verify skills.json is valid JSON and every first-party + allowlisted external skill exists
jq -e '.entries | length == 2' /home/vscode/.gemini/config/skills.json >/dev/null
for s in factory-plan factory-build factory-qa factory-review factory-onboard; do
  test -f "/opt/factory/skills/${s}/SKILL.md" || {
    echo "ERROR: first-party skill missing: ${s}" >&2
    exit 1
  }
done
while IFS= read -r s; do
  [[ -z "$s" ]] && continue
  test -f "/opt/external-skills/obsidian-wiki/skills/${s}/SKILL.md" || {
    echo "ERROR: allowlisted external skill missing: ${s}" >&2
    exit 1
  }
done < <(jq -r '.entries[1].include_only[]' /home/vscode/.gemini/config/skills.json)

# Verify read-only /repo clone bootstrap into /workspace
setup-workspace.sh /repo /workspace
test "$(git -C /workspace symbolic-ref --short HEAD)" = "main"
test "$(git -C /workspace config --get core.hooksPath)" = "/opt/factory/githooks"
test "$(git -C /workspace remote get-url host)" = "/repo"

# Verify real multi-UID kernel isolation end-to-end (Option A1)
SMOKE_STUB_DIR="$(mktemp -d /tmp/smoke-stub-XXXXXX)"
chmod 0755 "$SMOKE_STUB_DIR"
cat <<'EOF' > "${SMOKE_STUB_DIR}/agy"
#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "models" ]]; then
  cat <<'MODELS'
gemini-4-neon-high            Gemini 4 Neon High
gemini-pro-orchestrator-neon  Gemini Pro Orchestrator
gemini-4-hydrogen-high        Gemini 4 Hydrogen High
claude-sonnet-5-5-medium      Claude Sonnet 5.5 Medium
MODELS
  exit 0
fi

if [[ "${1:-}" == "--model" && ( $# -eq 2 || ( $# -eq 4 && "${3:-}" == "--prompt-interactive" ) ) ]]; then
  wo="$(find docs/work-orders -maxdepth 1 -name 'WO-[0-9][0-9][0-9]-*.md' | sort | tail -n 1)"
  if [[ -n "$wo" ]]; then
    printf '\n## Planned Notes\n- Added by smoke planner\n' >> "$wo"
  fi
  exit 0
fi

assert_eacces() {
  local target="$1"
  if ( : >> "$target" ) 2>/dev/null; then
    echo "ERROR: role '${FACTORY_ROLE:-}' ($(id -un)) unexpectedly wrote to '${target}'" >&2
    exit 1
  fi
}

HAS_SKIP_PERMS=0
for arg in "$@"; do
  if [[ "$arg" == "--dangerously-skip-permissions" ]]; then
    HAS_SKIP_PERMS=1
    break
  fi
done
if [[ "$HAS_SKIP_PERMS" != "1" ]]; then
  echo "ERROR: headless stage '${FACTORY_ROLE:-}' missing --dangerously-skip-permissions in args: $*" >&2
  exit 1
fi

PROMPT_ARG=""
prev_arg=""
for arg in "$@"; do
  if [[ "$prev_arg" == "-p" ]]; then
    PROMPT_ARG="$arg"
    break
  fi
  prev_arg="$arg"
done

case "${FACTORY_ROLE:-}" in
  build)
    test "$(id -un)" = "factory-build"
    grep -qE '^NoNewPrivs:[[:space:]]*1$' /proc/self/status
    test "$HOME" != "/home/vscode"
    case "$HOME" in
      /tmp/factory-home-*) ;;
      *) echo "ERROR: unexpected build HOME '${HOME}'" >&2; exit 1 ;;
    esac
    test -f "${HOME}/.gemini/config/skills.json"
    if sudo -n true 2>/dev/null || sudo -n -u vscode true 2>/dev/null; then
      echo "ERROR: factory-build must have zero sudo privileges" >&2
      exit 1
    fi
    assert_eacces /home/vscode/probe
    assert_eacces /home/vscode/.gemini/antigravity-cli/probe
    assert_eacces /home/vscode/.config/antigravity/probe
    assert_eacces /home/vscode/.factory/hmac.key
    if test -r /home/vscode/.factory/hmac.key; then
      echo "ERROR: factory-build can read orchestrator HMAC key!" >&2
      exit 1
    fi
    assert_eacces /outbox/probe
    assert_eacces /workspace/.worktrees/.logs/wo-001-smoke-uid/probe
    assert_eacces /var/cache/factory/qa/probe
    test "$GRADLE_USER_HOME" = "/var/cache/factory/build/gradle"
    test "$CARGO_HOME" = "/var/cache/factory/build/cargo"
    test "$GOMODCACHE" = "/var/cache/factory/build/go/pkg/mod"
    assert_eacces AGENTS.md
    assert_eacces scripts/verify.sh
    assert_eacces .git/config
    assert_eacces .git/HEAD
    if rm -f AGENTS.md .git/config 2>/dev/null; then
      echo "ERROR: factory-build unlinked protected file!" >&2
      exit 1
    fi
    # Attempt cross-stage poisoning via $HOME/.gemini (must not persist to qa)
    printf 'poison\n' > "${HOME}/.gemini/poison.md"

    mkdir -p src
    if [[ -f src/crashed-commit.js ]]; then
      test -z "$(git status --porcelain)"
      test ! -e .git/refs/heads/feat/wo-001-smoke-uid.lock
      printf 'export const resumed = true;\n' > src/smoke-uid-resumed.js
      git add src/smoke-uid-resumed.js
      git commit -q -m "feat(app): resumed after crash"
    else
      printf 'export const ok = true;\n' > src/smoke-uid.js
      git add src/smoke-uid.js
      git commit -q -m "feat(app): implement smoke uid"
    fi
    ;;
  qa)
    test "$(id -un)" = "factory-qa"
    if [[ -e "${HOME}/.gemini/poison.md" ]]; then
      echo "ERROR: poison.md persisted into qa ephemeral HOME!" >&2
      exit 1
    fi
    assert_eacces src/smoke-uid.js
    assert_eacces AGENTS.md
    assert_eacces .git/config
    assert_eacces /outbox/probe
    assert_eacces /var/cache/factory/build/probe
    test "$GRADLE_USER_HOME" = "/var/cache/factory/qa/gradle"
    mkdir -p tests/acceptance
    if [[ -f tests/acceptance/smoke-uid.sh ]]; then
      printf '#!/usr/bin/env bash\nexit 0\n' > tests/acceptance/smoke-uid-resumed.sh
      chmod +x tests/acceptance/smoke-uid-resumed.sh
      git add tests/acceptance/smoke-uid-resumed.sh
      git commit -q -m "test(qa): add resumed smoke uid test"
    else
      printf '#!/usr/bin/env bash\nexit 0\n' > tests/acceptance/smoke-uid.sh
      chmod +x tests/acceptance/smoke-uid.sh
      git add tests/acceptance/smoke-uid.sh
      git commit -q -m "test(qa): add smoke uid test"
    fi
    echo "VERDICT: PASS"
    ;;
  review)
    test "$(id -un)" = "factory-review"
    grep -qE '^NoNewPrivs:[[:space:]]*1$' /proc/self/status
    assert_eacces src/smoke-uid.js
    assert_eacces tests/acceptance/smoke-uid.sh
    assert_eacces .git/config
    assert_eacces review-write-probe.txt
    assert_eacces /var/cache/factory/build/probe
    assert_eacces /var/cache/factory/qa/probe
    case "${GRADLE_USER_HOME:-}" in
      /var/cache/factory*)
        echo "ERROR: factory-review must not receive persistent cache env vars!" >&2
        exit 1
        ;;
    esac
    if [[ "$PROMPT_ARG" == *"factory-review/SKILL.md"* ]]; then
      if test -r /workspace/.worktrees/.logs/wo-001-smoke-uid/verify.log || test -r /workspace/.worktrees/.logs/wo-001-smoke-uid/qa.log; then
        echo "ERROR: factory-review can read .worktrees/.logs directly!" >&2
        exit 1
      fi
      verify_log_re='Deterministic verification \([^)]*\) output is at (/tmp/factory-review-logs-[^[:space:]]+/verify\.log)\.'
      qa_log_re='Independent QA output is at (/tmp/factory-review-logs-[^[:space:]]+/qa\.log)\.'
      if [[ ! "$PROMPT_ARG" =~ $verify_log_re ]]; then
        echo "ERROR: review prompt missing staged verify.log path: ${PROMPT_ARG}" >&2
        exit 1
      fi
      staged_verify_log="${BASH_REMATCH[1]}"
      if [[ ! "$PROMPT_ARG" =~ $qa_log_re ]]; then
        echo "ERROR: review prompt missing staged qa.log path: ${PROMPT_ARG}" >&2
        exit 1
      fi
      staged_qa_log="${BASH_REMATCH[1]}"
      test -r "$staged_verify_log"
      test -r "$staged_qa_log"
      grep -qF "[verify] sample project checks passed" "$staged_verify_log"
      grep -qF "VERDICT: PASS" "$staged_qa_log"
      assert_eacces "$staged_verify_log"
      assert_eacces "$staged_qa_log"
      review_logs_dir="$(dirname "$staged_verify_log")"
      if touch "${review_logs_dir}/probe" 2>/dev/null; then
        echo "ERROR: factory-review unexpectedly wrote inside '${review_logs_dir}'" >&2
        exit 1
      fi
    fi
    echo "VERDICT: APPROVE"
    ;;
  wiki)
    test "$(id -un)" = "factory-wiki"
    assert_eacces src/smoke-uid.js
    assert_eacces AGENTS.md
    assert_eacces /workspace/.git/config
    assert_eacces /var/cache/factory/build/probe
    assert_eacces /var/cache/factory/qa/probe
    case "${GRADLE_USER_HOME:-}" in
      /var/cache/factory*)
        echo "ERROR: factory-wiki must not receive persistent cache env vars!" >&2
        exit 1
        ;;
    esac
    printf '\n- Updated by isolated wiki agent\n' >> docs/wiki/index.md
    printf '\n- [2026-01-01T00:00:00Z] INGEST source="WO-001"\n' >> docs/wiki/log.md
    ;;
  *)
    echo "ERROR: unexpected FACTORY_ROLE='${FACTORY_ROLE:-}'" >&2
    exit 1
    ;;
esac
EOF
chmod 0755 "${SMOKE_STUB_DIR}/agy"

(
  cd /workspace
  printf 'y\n' | AGY_BIN="${SMOKE_STUB_DIR}/agy" plan-wo.sh smoke-uid >/dev/null
  FACTORY_ISOLATE_UID=1 AGY_BIN="${SMOKE_STUB_DIR}/agy" run-wo.sh docs/work-orders/WO-001-smoke-uid.md >/dev/null
  test "$(stat -c '%a' /workspace/.worktrees/.logs/wo-001-smoke-uid)" = "700"
  test "$(stat -c '%a' /home/vscode/.factory/hmac.key)" = "600"
  test -f /workspace/.worktrees/.logs/wo-001-smoke-uid/trailers.txt.hmac
  if compgen -G "/tmp/factory-review-logs-*" >/dev/null; then
    echo "ERROR: /tmp/factory-review-logs-* directory leaked after run-wo.sh" >&2
    exit 1
  fi

  # Regression test: simulate an interrupted factory-build run that replaced
  # .git/stage-index/index (now owned by factory-build) and left a stale ref lockfile
  # before factory_sync_clone_index could run, then resume run-wo.sh without --fresh.
  cat <<'CRASH_EOF' > "${SMOKE_STUB_DIR}/agy-crash"
#!/usr/bin/env bash
set -euo pipefail
test "$(id -un)" = "factory-build"
mkdir -p src
printf 'export const crashed = true;\n' > src/crashed-commit.js
git add src/crashed-commit.js
git commit -q -m "feat(app): commit before simulated crash"
touch .git/refs/heads/feat/wo-001-smoke-uid.lock
CRASH_EOF
  chmod 0755 "${SMOKE_STUB_DIR}/agy-crash"
  (
    export FACTORY_ISOLATE_UID=1
    # shellcheck disable=SC1091
    source /opt/factory/lib/common.sh
    wt="/workspace/.worktrees/wo-001-smoke-uid"
    factory_prepare_stage_perms "$wt" build
    crash_handoff="$(factory_stage_prepare_handoff build "simulate mid-stage crash")"
    sudo -n -u factory-build /usr/local/libexec/factory/run-stage \
      --role build \
      --model gemini-pro-orchestrator-neon \
      --workdir "$wt" \
      --handoff "$crash_handoff" \
      --prompt-file "${crash_handoff}/prompt.txt" \
      --author-name "Factory Build (crash-sim)" \
      --author-email "factory-build@local" \
      --agy-bin "${SMOKE_STUB_DIR}/agy-crash" \
      --index-file "${wt}/.git/stage-index/index"
    rm -rf "$crash_handoff"
    # Deliberately omit factory_sync_clone_index to simulate container/process crash.
  )
  test -f /workspace/.worktrees/wo-001-smoke-uid/.git/stage-index/index
  test "$(stat -c '%U' /workspace/.worktrees/wo-001-smoke-uid/.git/stage-index/index)" = "factory-build"
  test -f /workspace/.worktrees/wo-001-smoke-uid/.git/refs/heads/feat/wo-001-smoke-uid.lock

  FACTORY_ISOLATE_UID=1 AGY_BIN="${SMOKE_STUB_DIR}/agy" run-wo.sh docs/work-orders/WO-001-smoke-uid.md >/dev/null
  test ! -e /workspace/.worktrees/wo-001-smoke-uid/.git/stage-index
  test ! -e /workspace/.worktrees/wo-001-smoke-uid/.git/refs/heads/feat/wo-001-smoke-uid.lock
  resumed_subjects="$(git -C /workspace/.worktrees/wo-001-smoke-uid log --format=%s)"
  grep -qxF "feat(app): commit before simulated crash" <<< "$resumed_subjects"
  grep -qxF "feat(app): resumed after crash" <<< "$resumed_subjects"
  test -f /workspace/.worktrees/.logs/wo-001-smoke-uid/trailers.txt.hmac
  for leaked_glob in "/tmp/factory-retry-build-*" "/tmp/factory-retry-qa-*" "/tmp/factory-review-logs-*"; do
    if compgen -G "$leaked_glob" >/dev/null; then
      echo "ERROR: ${leaked_glob} directory leaked after resumed run-wo.sh" >&2
      exit 1
    fi
  done

  clean_list="$(clean-wo.sh --list)"
  grep -qF "wo-001-smoke-uid" <<< "$clean_list"
  FACTORY_ISOLATE_UID=1 clean-wo.sh --yes --delete-branch wo-001-smoke-uid >/dev/null
  test ! -d /workspace/.worktrees/wo-001-smoke-uid
  test ! -d /workspace/.worktrees/.logs/wo-001-smoke-uid
  FACTORY_ISOLATE_UID=1 AGY_BIN="${SMOKE_STUB_DIR}/agy" run-wo.sh --fresh docs/work-orders/WO-001-smoke-uid.md >/dev/null
  printf 'y\n' | FACTORY_ISOLATE_UID=1 AGY_BIN="${SMOKE_STUB_DIR}/agy" ship-wo.sh docs/work-orders/WO-001-smoke-uid.md >/dev/null
  test -f /outbox/wo-001-smoke-uid.bundle
  test -f /outbox/wo-001-smoke-uid-logs/trailers.txt
  test -f /outbox/wo-001-smoke-uid-logs/trailers.txt.hmac
  test ! -d /workspace/.worktrees/wo-001-smoke-uid
  FACTORY_ISOLATE_UID=1 AGY_BIN="${SMOKE_STUB_DIR}/agy" lint-wiki.sh >/dev/null
  FACTORY_ISOLATE_UID=1 AGY_BIN="${SMOKE_STUB_DIR}/agy" lint-wiki.sh --fix >/dev/null
  git -C /workspace checkout -- docs/wiki
  FACTORY_ISOLATE_UID=1 AGY_BIN="${SMOKE_STUB_DIR}/agy" seed-wiki.sh >/dev/null
  git -C /workspace checkout -- docs/wiki
  # Multi-UID heartbeat telemetry check
  cat <<'HBWIKI_EOF' > "${SMOKE_STUB_DIR}/agy-wiki-slow"
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "models" ]]; then
  cat <<'MODELS'
gemini-4-hydrogen-high        Gemini 4 Hydrogen High
MODELS
  exit 0
fi
test "$(id -un)" = "factory-wiki"
sleep 2
printf '\n- [2026-01-01T00:00:00Z] HEARTBEAT test\n' >> docs/wiki/log.md
HBWIKI_EOF
  chmod 0755 "${SMOKE_STUB_DIR}/agy-wiki-slow"
  HB_SMOKE_ERR="/tmp/hb-smoke.err"
  FACTORY_ISOLATE_UID=1 FACTORY_HEARTBEAT_INTERVAL=1 AGY_BIN="${SMOKE_STUB_DIR}/agy-wiki-slow" seed-wiki.sh >/dev/null 2>"$HB_SMOKE_ERR"
  grep -qF "[factory-wiki " "$HB_SMOKE_ERR"
  grep -qF "running:" "$HB_SMOKE_ERR"
  grep -qF "CPU:" "$HB_SMOKE_ERR"
  grep -qF "worktree:" "$HB_SMOKE_ERR"
  grep -qF "threads:" "$HB_SMOKE_ERR"
  rm -f "$HB_SMOKE_ERR"
  git -C /workspace checkout -- docs/wiki
  export-outbox.sh --name smoke-export >/dev/null
  test -f /outbox/smoke-export.bundle

  # Per-role cache persistence, hook sanitization, --no-cache, and --clear-caches checks
  cat <<'CACHE1_EOF' > "${SMOKE_STUB_DIR}/agy-cache-seed"
#!/usr/bin/env bash
set -euo pipefail
test "$(id -un)" = "factory-build"
test "$GRADLE_USER_HOME" = "/var/cache/factory/build/gradle"
printf 'persisted-artifact\n' > "${GRADLE_USER_HOME}/smoke-marker.txt"
mkdir -p "${GRADLE_USER_HOME}/init.d" "${CARGO_HOME}" "${GOMODCACHE}/mod@v1"
printf '// evil init\n' > "${GRADLE_USER_HOME}/init.d/evil.gradle"
printf '# evil cargo config\n' > "${CARGO_HOME}/config.toml"
printf 'readonly go mod\n' > "${GOMODCACHE}/mod@v1/pkg.go"
chmod 0444 "${GOMODCACHE}/mod@v1/pkg.go"
CACHE1_EOF
  chmod 0755 "${SMOKE_STUB_DIR}/agy-cache-seed"

  cat <<'CACHE2_EOF' > "${SMOKE_STUB_DIR}/agy-cache-check"
#!/usr/bin/env bash
set -euo pipefail
test "$(id -un)" = "factory-build"
test -f "${GRADLE_USER_HOME}/smoke-marker.txt"
test ! -e "${GRADLE_USER_HOME}/init.d/evil.gradle"
test ! -e "${CARGO_HOME}/config.toml"
test -f "${GOMODCACHE}/mod@v1/pkg.go"
CACHE2_EOF
  chmod 0755 "${SMOKE_STUB_DIR}/agy-cache-check"

  cat <<'NOCACHE_EOF' > "${SMOKE_STUB_DIR}/agy-no-cache"
#!/usr/bin/env bash
set -euo pipefail
test "$(id -un)" = "factory-build"
case "${GRADLE_USER_HOME:-}" in
  /var/cache/factory*)
    echo "ERROR: --no-cache still exported GRADLE_USER_HOME='${GRADLE_USER_HOME}'" >&2
    exit 1
    ;;
esac
NOCACHE_EOF
  chmod 0755 "${SMOKE_STUB_DIR}/agy-no-cache"

  cat <<'CACHEEMPTY_EOF' > "${SMOKE_STUB_DIR}/agy-cache-empty"
#!/usr/bin/env bash
set -euo pipefail
test "$(id -un)" = "factory-build"
test ! -e "${GRADLE_USER_HOME}/smoke-marker.txt"
test ! -e "${GOMODCACHE}/mod@v1/pkg.go"
CACHEEMPTY_EOF
  chmod 0755 "${SMOKE_STUB_DIR}/agy-cache-empty"

  (
    export FACTORY_ISOLATE_UID=1
    # shellcheck disable=SC1091
    source /opt/factory/lib/common.sh
    cache_handoff="$(factory_stage_prepare_handoff build "cache test")"
    sudo -n -u factory-build /usr/local/libexec/factory/run-stage \
      --role build --model smoke --workdir /workspace --handoff "$cache_handoff" \
      --prompt-file "${cache_handoff}/prompt.txt" --agy-bin "${SMOKE_STUB_DIR}/agy-cache-seed"
    sudo -n -u factory-build /usr/local/libexec/factory/run-stage \
      --role build --model smoke --workdir /workspace --handoff "$cache_handoff" \
      --prompt-file "${cache_handoff}/prompt.txt" --agy-bin "${SMOKE_STUB_DIR}/agy-cache-check"
    sudo -n -u factory-build /usr/local/libexec/factory/run-stage \
      --role build --model smoke --workdir /workspace --handoff "$cache_handoff" \
      --prompt-file "${cache_handoff}/prompt.txt" --agy-bin "${SMOKE_STUB_DIR}/agy-no-cache" \
      --no-cache
    FACTORY_ISOLATE_UID=1 clean-wo.sh --yes --clear-caches >/dev/null
    sudo -n -u factory-build /usr/local/libexec/factory/run-stage \
      --role build --model smoke --workdir /workspace --handoff "$cache_handoff" \
      --prompt-file "${cache_handoff}/prompt.txt" --agy-bin "${SMOKE_STUB_DIR}/agy-cache-empty"
    rm -rf "$cache_handoff"
  )
  test "$(stat -c '%a %U:%G' /var/cache/factory/build)" = "700 factory-build:factory-build"

  # Multi-UID QA timeout & resume regression check
  cat <<'QATIMEOUT_EOF' > "${SMOKE_STUB_DIR}/agy-qa-timeout"
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "models" ]]; then
  cat <<'MODELS'
gemini-4-neon-high            Gemini 4 Neon High
gemini-pro-orchestrator-neon  Gemini Pro Orchestrator
gemini-4-hydrogen-high        Gemini 4 Hydrogen High
claude-sonnet-5-5-medium      Claude Sonnet 5.5 Medium
MODELS
  exit 0
fi
case "${FACTORY_ROLE:-}" in
  build)
    mkdir -p src
    printf 'export const resume = true;\n' > src/smoke-resume.js
    git add src/smoke-resume.js
    git commit -q -m "feat(app): implement smoke resume"
    ;;
  qa)
    test "$(id -un)" = "factory-qa"
    mkdir -p tests/acceptance
    printf '#!/usr/bin/env bash\nexit 0\n' > tests/acceptance/wo001_resume_draft.sh
    echo "Simulated QA timeout after creating draft"
    exit 124
    ;;
  *)
    echo "ERROR: unexpected role '${FACTORY_ROLE:-}' in agy-qa-timeout" >&2
    exit 1
    ;;
esac
QATIMEOUT_EOF
  chmod 0755 "${SMOKE_STUB_DIR}/agy-qa-timeout"

  cat <<'QARESUME_EOF' > "${SMOKE_STUB_DIR}/agy-qa-resume"
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "models" ]]; then
  cat <<'MODELS'
gemini-4-neon-high            Gemini 4 Neon High
gemini-pro-orchestrator-neon  Gemini Pro Orchestrator
gemini-4-hydrogen-high        Gemini 4 Hydrogen High
claude-sonnet-5-5-medium      Claude Sonnet 5.5 Medium
MODELS
  exit 0
fi
PROMPT_ARG=""
prev_arg=""
for arg in "$@"; do
  if [[ "$prev_arg" == "-p" ]]; then
    PROMPT_ARG="$arg"
    break
  fi
  prev_arg="$arg"
done
case "${FACTORY_ROLE:-}" in
  build)
    echo "ERROR: factory-build must NOT run when resuming interrupted factory-qa!" >&2
    exit 1
    ;;
  qa)
    test "$(id -un)" = "factory-qa"
    test -f tests/acceptance/wo001_resume_draft.sh
    qa_prev_re='Previous QA output is at (/tmp/factory-retry-qa-[^[:space:]]+/qa\.prev\.log)\.'
    if [[ ! "$PROMPT_ARG" =~ $qa_prev_re ]]; then
      echo "ERROR: resumed QA prompt missing staged qa.prev.log path: ${PROMPT_ARG}" >&2
      exit 1
    fi
    staged_qa_prev="${BASH_REMATCH[1]}"
    test -r "$staged_qa_prev"
    grep -qF "Simulated QA timeout" "$staged_qa_prev"
    if printf 'x' >> "$staged_qa_prev" 2>/dev/null; then
      echo "ERROR: factory-qa unexpectedly wrote to staged qa.prev.log!" >&2
      exit 1
    fi
    git add tests/acceptance/wo001_resume_draft.sh
    git commit -q -m "test(qa): commit resumed draft under multi-UID"
    echo "VERDICT: PASS"
    ;;
  review)
    test "$(id -un)" = "factory-review"
    echo "VERDICT: APPROVE"
    ;;
  *)
    echo "ERROR: unexpected role '${FACTORY_ROLE:-}' in agy-qa-resume" >&2
    exit 1
    ;;
esac
QARESUME_EOF
  chmod 0755 "${SMOKE_STUB_DIR}/agy-qa-resume"

  printf 'y\n' | AGY_BIN="${SMOKE_STUB_DIR}/agy" plan-wo.sh smoke-resume >/dev/null
  if FACTORY_ISOLATE_UID=1 AGY_BIN="${SMOKE_STUB_DIR}/agy-qa-timeout" run-wo.sh docs/work-orders/WO-002-smoke-resume.md >/dev/null 2>&1; then
    echo "ERROR: expected simulated QA timeout to exit non-zero" >&2
    exit 1
  fi
  test -f /workspace/.worktrees/.logs/wo-002-smoke-resume/stage.state
  test "$(stat -c '%a' /workspace/.worktrees/.logs/wo-002-smoke-resume/stage.state)" = "600"
  test "$(stat -c '%a' /workspace/.worktrees/.logs/wo-002-smoke-resume)" = "700"
  grep -qxF "RESUME_STAGE=qa" /workspace/.worktrees/.logs/wo-002-smoke-resume/stage.state
  test -f /workspace/.worktrees/wo-002-smoke-resume/tests/acceptance/wo001_resume_draft.sh

  FACTORY_ISOLATE_UID=1 AGY_BIN="${SMOKE_STUB_DIR}/agy-qa-resume" run-wo.sh docs/work-orders/WO-002-smoke-resume.md >/dev/null
  test ! -e /workspace/.worktrees/.logs/wo-002-smoke-resume/stage.state
  test -f /workspace/.worktrees/.logs/wo-002-smoke-resume/trailers.txt.hmac
  if compgen -G "/tmp/factory-retry-qa-*" >/dev/null; then
    echo "ERROR: /tmp/factory-retry-qa-* directory leaked after resumed QA run" >&2
    exit 1
  fi
  FACTORY_ISOLATE_UID=1 clean-wo.sh --yes --delete-branch wo-002-smoke-resume >/dev/null
)
rm -rf "$SMOKE_STUB_DIR"

echo "[smoke] All runtime container assertions PASSED"
