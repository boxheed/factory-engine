#!/usr/bin/env bash
# Check upstream freshness of pinned factory-engine dependencies:
#   - agy CLI (current container binary vs release manifest)
#   - obsidian-wiki skills commit SHA (Dockerfile OBSIDIAN_WIKI_REF vs upstream HEAD)
#   - Base image digest (Dockerfile FROM ...@sha256:... vs registry manifest, if docker CLI is available)
#
# Usage: check-updates.sh [--markdown] [--exit-code]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

MARKDOWN=false
EXIT_ON_UPDATE=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --markdown)
      MARKDOWN=true
      shift
      ;;
    --exit-code)
      EXIT_ON_UPDATE=true
      shift
      ;;
    -h|--help)
      echo "Usage: check-updates.sh [--markdown] [--exit-code]"
      echo "  --markdown   Output status as a Markdown table"
      echo "  --exit-code  Exit 2 when any upstream update is available"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

DOCKERFILE="${FACTORY_DOCKERFILE:-${FACTORY_HOME}/.devcontainer/Dockerfile}"
if [[ ! -f "$DOCKERFILE" ]]; then
  echo "Error: Dockerfile not found at ${DOCKERFILE}." >&2
  exit 1
fi

updates_available=0

# 1. agy CLI version check
arch="amd64"
case "$(uname -m)" in
  arm64|aarch64) arch="arm64" ;;
esac
manifest_url="${FACTORY_AGY_MANIFEST_URL:-https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_${arch}.json}"

if [[ -n "${FACTORY_AGY_CURRENT:-}" ]]; then
  agy_current="$FACTORY_AGY_CURRENT"
elif command -v "$AGY_BIN" >/dev/null 2>&1; then
  agy_current="$("$AGY_BIN" --version 2>/dev/null | head -n 1 | tr -d '\r' || true)"
  [[ -n "$agy_current" ]] || agy_current="unknown"
else
  agy_current="not installed"
fi

manifest_json=""
if command -v curl >/dev/null 2>&1; then
  manifest_json="$(curl -fsSL "$manifest_url" 2>/dev/null || true)"
elif command -v wget >/dev/null 2>&1; then
  manifest_json="$(wget -q -O - "$manifest_url" 2>/dev/null || true)"
fi

agy_latest=""
if [[ -n "$manifest_json" ]]; then
  if command -v jq >/dev/null 2>&1; then
    agy_latest="$(jq -r '.version // empty' <<< "$manifest_json" 2>/dev/null || true)"
  else
    agy_latest="$(printf '%s\n' "$manifest_json" | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
  fi
fi

if [[ -z "$agy_latest" ]]; then
  agy_status="CHECK FAILED"
  agy_latest="unreachable"
elif [[ "$agy_current" == "not installed" || "$agy_current" == "unknown" ]]; then
  agy_status="LATEST ${agy_latest}"
elif [[ "$agy_current" == "$agy_latest" ]]; then
  agy_status="UP TO DATE"
else
  agy_status="UPDATE AVAILABLE"
  updates_available=1
fi

# 2. obsidian-wiki commit SHA check
wiki_repo="$(awk -F= '/^ARG OBSIDIAN_WIKI_REPO=/ {v=$2; gsub(/"/, "", v); print v; exit}' "$DOCKERFILE")"
wiki_ref="$(awk -F= '/^ARG OBSIDIAN_WIKI_REF=/ {v=$2; gsub(/"/, "", v); print v; exit}' "$DOCKERFILE")"

wiki_upstream=""
if [[ -n "${FACTORY_OBSIDIAN_WIKI_UPSTREAM_SHA:-}" ]]; then
  wiki_upstream="$FACTORY_OBSIDIAN_WIKI_UPSTREAM_SHA"
elif [[ -n "$wiki_repo" ]]; then
  wiki_upstream="$("$_FACTORY_GIT_BIN" ls-remote "$wiki_repo" HEAD 2>/dev/null | awk '{print $1}' | head -n 1 || true)"
fi

if [[ -z "$wiki_upstream" ]]; then
  wiki_status="CHECK FAILED"
  wiki_upstream="unreachable"
elif [[ "$wiki_ref" == "$wiki_upstream" ]]; then
  wiki_status="UP TO DATE"
else
  wiki_status="UPDATE AVAILABLE"
  updates_available=1
fi

# 3. Base image digest check
from_ref="$(awk '/^FROM / {print $2; exit}' "$DOCKERFILE")"
base_image="${from_ref%%@*}"
base_digest=""
if [[ "$from_ref" == *@* ]]; then
  base_digest="${from_ref#*@}"
fi

base_upstream=""
if [[ -n "${FACTORY_BASE_IMAGE_UPSTREAM_DIGEST:-}" ]]; then
  base_upstream="$FACTORY_BASE_IMAGE_UPSTREAM_DIGEST"
elif command -v docker >/dev/null 2>&1 && [[ -n "$base_image" ]]; then
  base_upstream="$(docker buildx imagetools inspect "$base_image" 2>/dev/null | awk '/^Digest:/ {print $2; exit}' || true)"
fi

if [[ -n "$base_upstream" ]]; then
  if [[ "$base_digest" == "$base_upstream" ]]; then
    base_status="UP TO DATE"
  else
    base_status="UPDATE AVAILABLE"
    updates_available=1
  fi
elif command -v docker >/dev/null 2>&1; then
  base_status="CHECK FAILED"
  base_upstream="unreachable"
else
  base_status="PINNED (Dependabot / host docker)"
  base_upstream="n/a (no docker CLI)"
fi

short_sha() {
  local s="$1"
  if [[ "$s" == sha256:* ]]; then
    printf '%s\n' "${s:0:19}..."
  elif (( ${#s} > 12 )) && [[ "$s" != "unreachable" && "$s" != *" "* ]]; then
    printf '%s\n' "${s:0:12}"
  else
    printf '%s\n' "$s"
  fi
}

if [[ "$MARKDOWN" == true ]]; then
  cat <<EOF
| Dependency | Current | Upstream | Status |
| :--- | :--- | :--- | :--- |
| \`agy\` CLI | \`${agy_current}\` | \`${agy_latest}\` | ${agy_status} |
| \`obsidian-wiki\` | \`$(short_sha "$wiki_ref")\` | \`$(short_sha "$wiki_upstream")\` | ${wiki_status} |
| Base image (\`${base_image}\`) | \`$(short_sha "${base_digest:-unpinned}")\` | \`$(short_sha "$base_upstream")\` | ${base_status} |
EOF
else
  printf '%-26s %-24s %-24s %s\n' "DEPENDENCY" "CURRENT" "UPSTREAM" "STATUS"
  printf '%-26s %-24s %-24s %s\n' "agy CLI" "$agy_current" "$agy_latest" "$agy_status"
  printf '%-26s %-24s %-24s %s\n' "obsidian-wiki" "$(short_sha "$wiki_ref")" "$(short_sha "$wiki_upstream")" "$wiki_status"
  printf '%-26s %-24s %-24s %s\n' "$base_image" "$(short_sha "${base_digest:-unpinned}")" "$(short_sha "$base_upstream")" "$base_status"
fi

if [[ "$EXIT_ON_UPDATE" == true ]] && (( updates_available == 1 )); then
  exit 2
fi
exit 0
