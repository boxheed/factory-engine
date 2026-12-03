#!/usr/bin/env bash
# Inner assertions executed inside the `runtime` container to verify non-root user,
# kernel-enforced read-only mounts, hooks/PATH wiring, skills.json, and setup-workspace.sh.

set -euo pipefail

echo "[smoke] user=$(id -un) uid=$(id -u)"
test "$(id -un)" = "vscode"
test "$(id -u)" -ne 0
if command -v sudo >/dev/null 2>&1; then
  echo "ERROR: sudo should not be installed in runtime image" >&2
  exit 1
fi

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
if touch /home/vscode/.gemini/config/skills.json 2>/dev/null; then
  echo "ERROR: ~/.gemini/config/skills.json is writable by vscode!" >&2
  exit 1
fi

# System-wide Git hooks & PATH wiring
test "$(git config --system --get core.hooksPath)" = "/opt/factory/githooks"
command -v setup-workspace.sh >/dev/null
command -v run-wo.sh >/dev/null
test "$(command -v agy)" = "/usr/local/bin/agy"
if test -w /usr/local/bin/agy || touch /usr/local/bin/agy 2>/dev/null; then
  echo "ERROR: /usr/local/bin/agy is writable by $(id -un)!" >&2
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
for s in factory-plan factory-build factory-qa factory-review; do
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

echo "[smoke] All runtime container assertions PASSED"
