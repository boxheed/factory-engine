#!/usr/bin/env bash
# Audit and safely upgrade an existing consumer project against factory-engine
# templates and contract requirements. Safe dry-run by default; pass --apply
# to write non-destructive updates (preserving user customizations).
#
# Usage: upgrade-project.sh [--apply] [--diff] [-h|--help] [target-dir]

set -euo pipefail

ENGINE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
TEMPLATE_DC="${ENGINE_ROOT}/templates/devcontainer.json"
TEMPLATE_WO="${ENGINE_ROOT}/templates/work-order-TEMPLATE.md"

APPLY=false
SHOW_DIFF=false
TARGET_DIR="."
TARGET_SET=false

usage() {
  cat <<'EOF'
Usage: upgrade-project.sh [--apply] [--diff] [-h|--help] [target-dir]

Audits an existing consumer project against factory-engine templates/contracts.
Runs as a safe dry-run by default (exits 2 when upgrades are available, 0 when current).

Options:
  --apply     Apply non-destructive upgrades (backs up replaced TEMPLATE.md)
  --diff      Print unified diff for devcontainer.json changes
  -h, --help  Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply)
      APPLY=true
      shift
      ;;
    --diff)
      SHOW_DIFF=true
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
      if [[ "$TARGET_SET" == true ]]; then
        echo "Error: Unexpected argument: $1" >&2
        usage >&2
        exit 1
      fi
      TARGET_DIR="$1"
      TARGET_SET=true
      shift
      ;;
  esac
done

resolve_target_abs() {
  local raw="${1//\\//}"
  while [[ "$raw" != "/" && "$raw" == */ ]]; do
    raw="${raw%/}"
  done
  if [[ ! -d "$raw" ]]; then
    echo "Error: Target directory not found: ${1}" >&2
    return 1
  fi
  (cd "$raw" && pwd -P)
}

TARGET_ABS="$(resolve_target_abs "$TARGET_DIR")"

if [[ "$TARGET_ABS" == "$ENGINE_ROOT" || "$TARGET_ABS" == "${ENGINE_ROOT}/"* ]]; then
  echo "Error: Target directory '${TARGET_ABS}' cannot be inside factory-engine (${ENGINE_ROOT})." >&2
  exit 1
fi

if [[ ! -f "$TEMPLATE_DC" ]]; then
  echo "Error: Canonical template not found at ${TEMPLATE_DC}." >&2
  exit 1
fi

CANONICAL_PIDS_LIMIT="$(sed -nE 's/.*"--pids-limit=([0-9]+)".*/\1/p' "$TEMPLATE_DC" | head -n 1)"
CANONICAL_PIDS_LIMIT="${CANONICAL_PIDS_LIMIT:-2048}"

OK_COUNT=0
UPGRADE_COUNT=0
APPLIED_COUNT=0
WARN_COUNT=0
NEEDS_REBUILD=false

ok() {
  OK_COUNT=$((OK_COUNT + 1))
  printf '  [OK]       %s\n' "$1"
}

outdated() {
  UPGRADE_COUNT=$((UPGRADE_COUNT + 1))
  printf '  [OUTDATED] %s\n' "$1"
}

missing() {
  UPGRADE_COUNT=$((UPGRADE_COUNT + 1))
  printf '  [MISSING]  %s\n' "$1"
}

applied() {
  APPLIED_COUNT=$((APPLIED_COUNT + 1))
  printf '  [APPLIED]  %s\n' "$1"
}

warn() {
  WARN_COUNT=$((WARN_COUNT + 1))
  printf '  [WARN]     %s\n' "$1"
}

info() {
  printf '  [INFO]     %s\n' "$1"
}

validate_json_file() {
  local file="$1"
  if command -v node >/dev/null 2>&1; then
    node -e 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));' "$file" >/dev/null 2>&1
    return $?
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import json, sys; json.load(open(sys.argv[1], encoding="utf-8"))' "$file" >/dev/null 2>&1
    return $?
  fi
  return 0
}

IS_GIT_REPO=false
if [[ -e "${TARGET_ABS}/.git" ]] && git -C "$TARGET_ABS" rev-parse --git-dir >/dev/null 2>&1; then
  IS_GIT_REPO=true
fi

echo "=== Auditing ${TARGET_ABS} against factory-engine ==="
if [[ "$APPLY" == false ]]; then
  echo "(Dry-run mode — pass --apply to write safe upgrades)"
fi
echo ""

# 1. Factory devcontainer config
echo "--- Devcontainer Configuration ---"
DC_FILE=""
DC_REL=""
DC_IS_SIDE_BY_SIDE=false
if [[ -f "${TARGET_ABS}/.devcontainer/factory/devcontainer.json" ]]; then
  DC_FILE="${TARGET_ABS}/.devcontainer/factory/devcontainer.json"
  DC_REL=".devcontainer/factory/devcontainer.json"
  DC_IS_SIDE_BY_SIDE=true
elif [[ -f "${TARGET_ABS}/.devcontainer/devcontainer.json" ]] \
  && { grep -qF '/opt/factory' "${TARGET_ABS}/.devcontainer/devcontainer.json" \
    || grep -qF 'setup-workspace.sh' "${TARGET_ABS}/.devcontainer/devcontainer.json"; }; then
  DC_FILE="${TARGET_ABS}/.devcontainer/devcontainer.json"
  DC_REL=".devcontainer/devcontainer.json"
fi

if [[ -z "$DC_FILE" ]]; then
  warn "No factory-wired devcontainer.json found. Run init-project.sh (--devcontainer side-by-side or replace)."
else
  info "Found factory config: ${DC_REL}"
  DC_STAGE="$(mktemp "${DC_FILE}.tmp.XXXXXX")"
  trap 'rm -f "${DC_STAGE:-}"' EXIT
  cp "$DC_FILE" "$DC_STAGE"
  DC_CHANGED=false

  # 1a. Relative build paths for side-by-side layout
  if [[ "$DC_IS_SIDE_BY_SIDE" == true ]] && grep -qF '"../../factory-engine/.devcontainer' "$DC_STAGE"; then
    outdated "${DC_REL}: relative factory-engine path uses ../../ instead of ../../../"
    tmp_dc="$(mktemp "${DC_STAGE}.s.XXXXXX")"
    sed 's|"\.\./\.\./factory-engine/\.devcontainer|"../../../factory-engine/.devcontainer|g' "$DC_STAGE" > "$tmp_dc"
    mv "$tmp_dc" "$DC_STAGE"
    DC_CHANGED=true
  fi

  # 1b. --pids-limit check
  CUR_PIDS="$(sed -nE 's/.*"--pids-limit=([0-9]+)".*/\1/p' "$DC_STAGE" | head -n 1 || true)"
  if [[ -z "$CUR_PIDS" ]]; then
    outdated "${DC_REL}: missing --pids-limit=${CANONICAL_PIDS_LIMIT} in runArgs"
    if grep -q '"runArgs"[[:space:]]*:' "$DC_STAGE"; then
      tmp_dc="$(mktemp "${DC_STAGE}.p.XXXXXX")"
      awk -v limit="$CANONICAL_PIDS_LIMIT" '
        /"runArgs"[[:space:]]*:[[:space:]]*\[/ {
          in_args = 1
          buf = ""
          has_buf = 0
          print
          next
        }
        in_args && /^[[:space:]]*\]/ {
          if (has_buf) {
            line = buf
            sub(/[[:space:]]*$/, "", line)
            if (line !~ /,$/) {
              line = line ","
            }
            print line
          }
          print "    \"--pids-limit=" limit "\""
          print
          in_args = 0
          has_buf = 0
          buf = ""
          next
        }
        in_args {
          if (has_buf) {
            print buf
          }
          buf = $0
          has_buf = 1
          next
        }
        { print }
      ' "$DC_STAGE" > "$tmp_dc"
      mv "$tmp_dc" "$DC_STAGE"
      DC_CHANGED=true
    else
      warn "${DC_REL}: no runArgs array found; add --pids-limit=${CANONICAL_PIDS_LIMIT} manually"
    fi
  elif (( CUR_PIDS < CANONICAL_PIDS_LIMIT )); then
    outdated "${DC_REL}: --pids-limit=${CUR_PIDS} is below recommended ${CANONICAL_PIDS_LIMIT}"
    tmp_dc="$(mktemp "${DC_STAGE}.p.XXXXXX")"
    sed -E "s/\"--pids-limit=${CUR_PIDS}\"/\"--pids-limit=${CANONICAL_PIDS_LIMIT}\"/" "$DC_STAGE" > "$tmp_dc"
    mv "$tmp_dc" "$DC_STAGE"
    DC_CHANGED=true
  else
    ok "${DC_REL}: --pids-limit=${CUR_PIDS}"
  fi

  # 1c. Shared persistent agy auth volumes
  MISSING_AUTH_MOUNTS=()
  if ! grep -qF 'factory-agy-cli' "$DC_STAGE"; then
    MISSING_AUTH_MOUNTS+=("source=factory-agy-cli,target=/home/vscode/.gemini/antigravity-cli,type=volume")
  fi
  if ! grep -qF 'factory-agy-config' "$DC_STAGE"; then
    MISSING_AUTH_MOUNTS+=("source=factory-agy-config,target=/home/vscode/.config/antigravity,type=volume")
  fi
  if (( ${#MISSING_AUTH_MOUNTS[@]} > 0 )); then
    outdated "${DC_REL}: missing shared agy auth volume mount(s) (${#MISSING_AUTH_MOUNTS[@]})"
    if grep -qF 'target=/outbox' "$DC_STAGE"; then
      tmp_dc="$(mktemp "${DC_STAGE}.m.XXXXXX")"
      INSERT_LINES="$(printf '%s\n' "${MISSING_AUTH_MOUNTS[@]}")"
      awk -v insert_blob="$INSERT_LINES" '
        /target=\/outbox/ && !inserted {
          inserted = 1
          orig = $0
          sub(/[[:space:]]*$/, "", orig)
          had_comma = (orig ~ /,$/) ? 1 : 0
          if (!had_comma) {
            orig = orig ","
          }
          print orig
          n = split(insert_blob, arr, "\n")
          count = 0
          for (i = 1; i <= n; i++) {
            if (arr[i] != "") count++
          }
          idx = 0
          for (i = 1; i <= n; i++) {
            if (arr[i] == "") continue
            idx++
            suffix = (had_comma || idx < count) ? "," : ""
            print "    \"" arr[i] "\"" suffix
          }
          next
        }
        { print }
      ' "$DC_STAGE" > "$tmp_dc"
      mv "$tmp_dc" "$DC_STAGE"
      DC_CHANGED=true
    else
      warn "${DC_REL}: no /outbox mount anchor found; add factory-agy-cli/factory-agy-config mounts manually"
    fi
  else
    ok "${DC_REL}: shared agy auth volumes configured"
  fi

  # 1c2. Per-role persistent toolchain cache volumes
  MISSING_CACHE_MOUNTS=()
  if ! grep -qF 'target=/var/cache/factory/build' "$DC_STAGE"; then
    MISSING_CACHE_MOUNTS+=('source=${localWorkspaceFolderBasename}-cache-build,target=/var/cache/factory/build,type=volume')
  fi
  if ! grep -qF 'target=/var/cache/factory/qa' "$DC_STAGE"; then
    MISSING_CACHE_MOUNTS+=('source=${localWorkspaceFolderBasename}-cache-qa,target=/var/cache/factory/qa,type=volume')
  fi
  if (( ${#MISSING_CACHE_MOUNTS[@]} > 0 )); then
    outdated "${DC_REL}: missing per-role toolchain cache volume mount(s) (${#MISSING_CACHE_MOUNTS[@]})"
    CACHE_ANCHOR=""
    if grep -qF 'factory-agy-config' "$DC_STAGE"; then
      CACHE_ANCHOR="factory-agy-config"
    elif grep -qF 'factory-agy-cli' "$DC_STAGE"; then
      CACHE_ANCHOR="factory-agy-cli"
    elif grep -qF 'target=/outbox' "$DC_STAGE"; then
      CACHE_ANCHOR="target=/outbox"
    fi
    if [[ -n "$CACHE_ANCHOR" ]]; then
      tmp_dc="$(mktemp "${DC_STAGE}.c.XXXXXX")"
      INSERT_LINES="$(printf '%s\n' "${MISSING_CACHE_MOUNTS[@]}")"
      awk -v anchor="$CACHE_ANCHOR" -v insert_blob="$INSERT_LINES" '
        index($0, anchor) > 0 && !inserted {
          inserted = 1
          orig = $0
          sub(/[[:space:]]*$/, "", orig)
          had_comma = (orig ~ /,$/) ? 1 : 0
          if (!had_comma) {
            orig = orig ","
          }
          print orig
          n = split(insert_blob, arr, "\n")
          count = 0
          for (i = 1; i <= n; i++) {
            if (arr[i] != "") count++
          }
          idx = 0
          for (i = 1; i <= n; i++) {
            if (arr[i] == "") continue
            idx++
            suffix = (had_comma || idx < count) ? "," : ""
            print "    \"" arr[i] "\"" suffix
          }
          next
        }
        { print }
      ' "$DC_STAGE" > "$tmp_dc"
      mv "$tmp_dc" "$DC_STAGE"
      DC_CHANGED=true
    else
      warn "${DC_REL}: no mount anchor found; add /var/cache/factory/{build,qa} mounts manually"
    fi
  else
    ok "${DC_REL}: per-role toolchain cache volumes configured"
  fi

  # 1d. Required capabilities & core wiring warnings
  for cap in '--cap-drop=ALL' '--cap-add=CHOWN' '--cap-add=SETUID' '--cap-add=SETGID' '--cap-add=AUDIT_WRITE'; do
    if ! grep -qF "\"${cap}\"" "$DC_STAGE"; then
      warn "${DC_REL}: missing required capability ${cap}"
    fi
  done
  grep -qF 'target=/repo' "$DC_STAGE" || warn "${DC_REL}: missing /repo mount"
  grep -qF 'target=/opt/factory' "$DC_STAGE" || warn "${DC_REL}: missing /opt/factory mount"
  grep -qF 'setup-workspace.sh' "$DC_STAGE" || warn "${DC_REL}: missing setup-workspace.sh postStartCommand"
  grep -qF 'FACTORY_OUTBOX_DIR' "$DC_STAGE" || warn "${DC_REL}: missing FACTORY_OUTBOX_DIR in containerEnv"

  if [[ "$DC_CHANGED" == true ]]; then
    if [[ "$SHOW_DIFF" == true ]] && command -v diff >/dev/null 2>&1; then
      diff -u "$DC_FILE" "$DC_STAGE" || true
    fi
    if [[ "$APPLY" == true ]]; then
      if ! validate_json_file "$DC_STAGE"; then
        echo "Error: Refusing to write invalid JSON to ${DC_REL}." >&2
        exit 1
      fi
      mv "$DC_STAGE" "$DC_FILE"
      DC_STAGE=""
      NEEDS_REBUILD=true
      applied "${DC_REL} updated (customizations preserved)"
    fi
  fi
  if [[ -n "$DC_STAGE" ]]; then
    rm -f "$DC_STAGE"
    DC_STAGE=""
  fi
fi

# 2. Work Order template
echo ""
echo "--- Work Order Template ---"
WO_TMPL_DST="${TARGET_ABS}/docs/work-orders/TEMPLATE.md"
WO_REQUIRED_MARKERS=(
  'WO-000'
  'feat/wo-000-short-name'
  '^- \*\*Status:\*\* Draft$'
  '^## Acceptance Criteria([[:space:]]|$)'
  '^- \[ \]'
  '^- \*\*`\./scripts/verify\.sh`:\*\*'
  '^- \*\*`/factory-qa` Verdict:\*\*'
  '^- \*\*`/factory-review` Verdict:\*\*'
)

if [[ ! -f "$WO_TMPL_DST" ]]; then
  missing "docs/work-orders/TEMPLATE.md"
  if [[ "$APPLY" == true ]]; then
    mkdir -p "${TARGET_ABS}/docs/work-orders"
    cp "$TEMPLATE_WO" "$WO_TMPL_DST"
    applied "created docs/work-orders/TEMPLATE.md"
  fi
else
  wo_missing_markers=()
  for marker in "${WO_REQUIRED_MARKERS[@]}"; do
    if ! grep -Eq "$marker" "$WO_TMPL_DST"; then
      wo_missing_markers+=("$marker")
    fi
  done
  if (( ${#wo_missing_markers[@]} > 0 )); then
    outdated "docs/work-orders/TEMPLATE.md missing ${#wo_missing_markers[@]} required parser marker(s)"
    if [[ "$APPLY" == true ]]; then
      WO_BAK="${WO_TMPL_DST}.pre-upgrade.bak"
      if [[ ! -e "$WO_BAK" ]]; then
        cp "$WO_TMPL_DST" "$WO_BAK"
      fi
      cp "$TEMPLATE_WO" "$WO_TMPL_DST"
      applied "updated docs/work-orders/TEMPLATE.md (backup at docs/work-orders/TEMPLATE.md.pre-upgrade.bak)"
    fi
  else
    ok "docs/work-orders/TEMPLATE.md satisfies all parser markers"
  fi
fi

# 3. .gitignore & .gitattributes
echo ""
echo "--- Git Hygiene ---"
GITIGNORE_DST="${TARGET_ABS}/.gitignore"
if [[ ! -f "$GITIGNORE_DST" ]]; then
  missing ".gitignore (missing .worktrees/ ignore rule)"
  if [[ "$APPLY" == true ]]; then
    printf '# Factory worktrees & logs\n.worktrees/\n' > "$GITIGNORE_DST"
    applied "created .gitignore with .worktrees/"
  fi
elif ! grep -Eq '^[[:space:]]*\.worktrees/?([[:space:]]|$)' "$GITIGNORE_DST"; then
  outdated ".gitignore does not ignore .worktrees/"
  if [[ "$APPLY" == true ]]; then
    printf '\n# Factory worktrees & logs\n.worktrees/\n' >> "$GITIGNORE_DST"
    applied "appended .worktrees/ to .gitignore"
  fi
else
  ok ".gitignore ignores .worktrees/"
fi

GITATTR_DST="${TARGET_ABS}/.gitattributes"
if [[ ! -f "$GITATTR_DST" ]]; then
  missing ".gitattributes (recommended LF enforcement)"
  if [[ "$APPLY" == true ]]; then
    printf '* text=auto eol=lf\n*.sh text eol=lf\n' > "$GITATTR_DST"
    applied "created .gitattributes with LF rules"
  fi
else
  ok ".gitattributes present"
fi

# 4. Executable scripts & verify sensor hygiene
echo ""
echo "--- Scripts & Verification Sensor ---"
check_script_mode() {
  local rel="$1"
  local abs="${TARGET_ABS}/${rel}"
  [[ -f "$abs" ]] || return 0

  if LC_ALL=C grep -q $'\r' "$abs"; then
    warn "${rel} contains CRLF line endings (convert to LF)"
  fi

  if [[ "$IS_GIT_REPO" == true ]]; then
    local mode
    mode="$(git -C "$TARGET_ABS" ls-files -s -- "$rel" 2>/dev/null | awk '{print $1}' || true)"
    if [[ -n "$mode" && "$mode" != "100755" ]]; then
      outdated "${rel} is tracked with mode ${mode} (expected 100755)"
      if [[ "$APPLY" == true ]]; then
        chmod +x "$abs"
        git -C "$TARGET_ABS" update-index --chmod=+x "$rel"
        applied "set executable mode 100755 on ${rel}"
      fi
    else
      ok "${rel} executable mode OK"
    fi
  elif [[ ! -x "$abs" ]]; then
    outdated "${rel} is not executable"
    if [[ "$APPLY" == true ]]; then
      chmod +x "$abs"
      applied "chmod +x ${rel}"
    fi
  else
    ok "${rel} is executable"
  fi
}

if [[ -f "${TARGET_ABS}/scripts/verify.sh" ]]; then
  check_script_mode "scripts/verify.sh"
  if grep -qF 'gradlew' "${TARGET_ABS}/scripts/verify.sh" \
    && ! grep -qF -- '--no-daemon' "${TARGET_ABS}/scripts/verify.sh" \
    && ! grep -qF 'org.gradle.daemon=false' "${TARGET_ABS}/scripts/verify.sh"; then
    warn "scripts/verify.sh runs gradlew without --no-daemon (idle daemons can consume threads across stages)"
  fi
else
  warn "scripts/verify.sh not found"
fi
check_script_mode "tests/acceptance/smoke.sh"

# 5. AGENTS.md read-only contract audit
echo ""
echo "--- AGENTS.md Contract (Read-Only Check) ---"
AGENTS_DST="${TARGET_ABS}/AGENTS.md"
if [[ ! -f "$AGENTS_DST" ]]; then
  warn "AGENTS.md not found"
else
  missing_agents=()
  if grep -qF '# Replace with your' "$AGENTS_DST"; then
    missing_agents+=("unresolved '# Replace with your' placeholders")
  fi
  grep -qF 'scripts/verify.sh' "$AGENTS_DST" || missing_agents+=("scripts/verify.sh")
  grep -qF 'tests/acceptance' "$AGENTS_DST" || missing_agents+=("tests/acceptance/")
  grep -qF 'docs/work-orders' "$AGENTS_DST" || missing_agents+=("docs/work-orders/")
  if [[ -d "${TARGET_ABS}/docs/wiki" ]]; then
    grep -qF 'docs/wiki' "$AGENTS_DST" || missing_agents+=("docs/wiki/")
  fi
  if (( ${#missing_agents[@]} > 0 )); then
    m_list="$(printf '%s, ' "${missing_agents[@]}")"
    m_list="${m_list%, }"
    warn "AGENTS.md needs reconciliation (${m_list}) — run 'setup-container.sh --onboard' inside the container"
  else
    ok "AGENTS.md contains factory-engine contract references"
  fi
fi

# 6. Wiki stub hint (informational)
if [[ -f "${TARGET_ABS}/docs/wiki/index.md" ]] && grep -qF 'Initial project scaffold' "${TARGET_ABS}/docs/wiki/index.md"; then
  if [[ "$IS_GIT_REPO" == true ]]; then
    commit_count="$(git -C "$TARGET_ABS" rev-list --count HEAD 2>/dev/null || echo 0)"
    if (( commit_count > 1 )); then
      info "docs/wiki/index.md is still a minimal stub; run 'seed-wiki.sh' inside the container to seed it from your codebase."
    fi
  fi
fi

# Summary
echo ""
echo "=== Summary: ${OK_COUNT} ok, ${UPGRADE_COUNT} upgradeable, ${APPLIED_COUNT} applied, ${WARN_COUNT} warning(s) ==="
if [[ "$APPLY" == true ]]; then
  if (( APPLIED_COUNT > 0 )); then
    echo "Review 'git diff', commit the updates on your host branch, and run 'sync-from-host.sh' inside the container."
  fi
  if [[ "$NEEDS_REBUILD" == true ]]; then
    echo "IMPORTANT: devcontainer config changed — run 'Dev Containers: Rebuild Container' in VS Code to apply."
  fi
  exit 0
fi

if (( UPGRADE_COUNT > 0 )); then
  echo "Run with --apply to write safe upgrades (pass --diff to preview devcontainer.json changes)."
  exit 2
fi
exit 0
