#!/usr/bin/env bash
# End-to-end Docker container smoke tests for both `engine-dev` and `runtime` stages.
# Verifies:
#   1. Full local test suite + strict shellcheck pass inside `engine-dev`
#   2. `runtime` container runs as non-root `vscode` with one-way stage sudo only (no root escalation)
#   3. `/opt/factory` and `/repo` bind mounts are enforced read-only by the kernel
#   4. System-wide core.hooksPath, setup-workspace.sh, agy CLI, and skills.json are wired

set -euo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE_ROOT="$(cd "${TESTS_DIR}/.." && pwd)"

IMAGE_RUNTIME="${IMAGE_RUNTIME:-factory-engine:test-runtime}"
IMAGE_DEV="${IMAGE_DEV:-factory-engine:test-dev}"

if ! command -v docker >/dev/null 2>&1; then
  echo "ERROR: docker CLI not found on PATH." >&2
  exit 1
fi

TMP_HOST="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_HOST"
}
trap cleanup EXIT

# Prepare a real git repo from the synthetic sample-project fixture
SAMPLE_REPO="${TMP_HOST}/sample-project"
cp -R "${TESTS_DIR}/fixtures/sample-project" "$SAMPLE_REPO"
chmod +x "${SAMPLE_REPO}/scripts/verify.sh" "${SAMPLE_REPO}/tests/acceptance/smoke.sh"
git -C "$SAMPLE_REPO" init -q -b main
git -C "$SAMPLE_REPO" config user.name "Fixture Author"
git -C "$SAMPLE_REPO" config user.email "fixture@local"
git -C "$SAMPLE_REPO" config commit.gpgsign false
git -C "$SAMPLE_REPO" add -A
git -C "$SAMPLE_REPO" commit -q -m "chore: initial sample fixture"

echo "=== [1/3] Building runtime & engine-dev Docker images ==="
docker build \
  --target runtime \
  -t "$IMAGE_RUNTIME" \
  -f "${ENGINE_ROOT}/.devcontainer/Dockerfile" \
  "${ENGINE_ROOT}/.devcontainer"

docker build \
  --target engine-dev \
  -t "$IMAGE_DEV" \
  -f "${ENGINE_ROOT}/.devcontainer/Dockerfile" \
  "${ENGINE_ROOT}/.devcontainer"

echo "=== [2/3] Running full test suite + strict shellcheck inside engine-dev ==="
docker run --rm \
  -v "${ENGINE_ROOT}:/workspaces/factory-engine:ro" \
  -e REQUIRE_SHELLCHECK=1 \
  "$IMAGE_DEV" \
  bash /workspaces/factory-engine/tests/run-all.sh

echo "=== [3/3] Verifying isolation, read-only mounts, and bootstrap inside runtime ==="
docker run --rm --user root \
  --cap-drop=ALL \
  --cap-add=CHOWN \
  --cap-add=SETUID \
  --cap-add=SETGID \
  --cap-add=AUDIT_WRITE \
  --pids-limit=2048 \
  "$IMAGE_RUNTIME" \
  sh -c 'touch /tmp/ide-probe.sh && chown vscode: /tmp/ide-probe.sh'

docker run --rm \
  --cap-drop=ALL \
  --cap-add=CHOWN \
  --cap-add=SETUID \
  --cap-add=SETGID \
  --cap-add=AUDIT_WRITE \
  --pids-limit=2048 \
  -v "${ENGINE_ROOT}:/opt/factory:ro" \
  -v "${SAMPLE_REPO}:/repo:ro" \
  "$IMAGE_RUNTIME" \
  bash /opt/factory/tests/runtime-smoke-inner.sh

echo "=== CONTAINER SMOKE TESTS PASSED ==="
