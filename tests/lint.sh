#!/usr/bin/env bash
# Static validation: LF endings, bash syntax, shellcheck, and SKILL.md frontmatter.

set -euo pipefail

# shellcheck source=tests/test-helpers.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-helpers.sh"

echo "=== Running static lint checks ==="

SHELL_FILES=()
for pattern in \
  "${ENGINE_ROOT}/bin/"*.sh \
  "${ENGINE_ROOT}/lib/"*.sh \
  "${ENGINE_ROOT}/githooks/"* \
  "${ENGINE_ROOT}/tests/"*.sh \
  "${ENGINE_ROOT}/.devcontainer/install_packages" \
  "${ENGINE_ROOT}/.devcontainer/run-stage"; do
  if [[ -f "$pattern" ]]; then
    SHELL_FILES+=("$pattern")
  fi
done

# 1. Check LF line endings on all shell scripts and hooks
crlf_found=0
for f in "${SHELL_FILES[@]}"; do
  if LC_ALL=C grep -q $'\r' "$f"; then
    fail "CRLF line endings found in ${f#"${ENGINE_ROOT}/"}"
    crlf_found=1
  fi
done
if (( crlf_found == 0 )); then
  pass "All ${#SHELL_FILES[@]} shell scripts/hooks use LF line endings"
fi

# 2. Syntax check
syntax_failed=0
for f in "${SHELL_FILES[@]}"; do
  if head -n 1 "$f" | grep -q '/bin/sh'; then
    if ! sh -n "$f"; then
      fail "sh -n syntax error in ${f#"${ENGINE_ROOT}/"}"
      syntax_failed=1
    fi
  else
    if ! bash -n "$f"; then
      fail "bash -n syntax error in ${f#"${ENGINE_ROOT}/"}"
      syntax_failed=1
    fi
  fi
done
if (( syntax_failed == 0 )); then
  pass "All ${#SHELL_FILES[@]} shell scripts/hooks pass syntax checks"
fi

# 3. ShellCheck (strict if available or REQUIRE_SHELLCHECK=1)
if command -v shellcheck >/dev/null 2>&1; then
  if shellcheck -S warning -x -P "${ENGINE_ROOT}" "${SHELL_FILES[@]}"; then
    pass "shellcheck passed on all ${#SHELL_FILES[@]} scripts/hooks"
  else
    fail "shellcheck reported warnings/errors"
  fi
elif [[ "${REQUIRE_SHELLCHECK:-0}" == "1" ]]; then
  fail "shellcheck is required (REQUIRE_SHELLCHECK=1) but not installed"
else
  printf '  SKIP: shellcheck not installed locally (enforced in engine-dev container)\n'
fi

# 4. Validate SKILL.md frontmatter across skills/
skill_count=0
skill_failed=0
for skill_dir in "${ENGINE_ROOT}/skills/"*; do
  [[ -d "$skill_dir" ]] || continue
  skill_name="$(basename "$skill_dir")"
  skill_file="${skill_dir}/SKILL.md"
  skill_count=$((skill_count + 1))

  if [[ ! -f "$skill_file" ]]; then
    fail "Missing SKILL.md in skills/${skill_name}"
    skill_failed=1
    continue
  fi

  first_line="$(head -n 1 "$skill_file" | tr -d '\r')"
  if [[ "$first_line" != "---" ]]; then
    fail "skills/${skill_name}/SKILL.md does not start with YAML frontmatter '---'"
    skill_failed=1
    continue
  fi

  frontmatter="$(awk 'NR==1 {next} /^---[[:space:]]*$/ {exit} {print}' "$skill_file")"
  fm_name="$(printf '%s\n' "$frontmatter" | awk -F':[[:space:]]*' '/^name:/ {print $2; exit}' | tr -d '"\r')"
  fm_desc="$(printf '%s\n' "$frontmatter" | grep -E '^description:' || true)"

  if [[ -z "$fm_name" ]]; then
    fail "skills/${skill_name}/SKILL.md missing frontmatter 'name'"
    skill_failed=1
  elif [[ "$fm_name" != "$skill_name" ]]; then
    fail "skills/${skill_name}/SKILL.md name '${fm_name}' does not match directory '${skill_name}'"
    skill_failed=1
  fi

  if [[ -z "$fm_desc" ]]; then
    fail "skills/${skill_name}/SKILL.md missing frontmatter 'description'"
    skill_failed=1
  fi
done

if (( skill_count == 0 )); then
  fail "No skills found under ${ENGINE_ROOT}/skills/"
elif (( skill_failed == 0 )); then
  pass "All ${skill_count} SKILL.md files have valid frontmatter"
fi

finish_tests "lint"
