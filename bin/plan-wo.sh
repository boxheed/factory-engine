#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

if [[ $# -lt 1 ]]; then
  echo "Usage: plan-wo.sh <short-slug>"
  echo "Example: plan-wo.sh csv-export"
  exit 1
fi

RAW_SLUG="$1"
SLUG="$(echo "$RAW_SLUG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-|-$//g')"
if [[ -z "$SLUG" ]]; then
  echo "Error: Slug '${RAW_SLUG}' produced an empty Work Order slug. Use at least one alphanumeric character." >&2
  exit 1
fi

REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel)"
cd "$REPO_ROOT"

TEMPLATE="docs/work-orders/TEMPLATE.md"

if [[ ! -f "$TEMPLATE" ]]; then
  echo "Error: Template not found at ${TEMPLATE}" >&2
  exit 1
fi

factory_validate_models "$PLAN_MODEL"
factory_enforce_hooks_path

LAST_NUM="$(find docs/work-orders -maxdepth 1 -name 'WO-[0-9][0-9][0-9]-*.md' \
  | sed -E 's|.*/WO-([0-9]{3})-.*|\1|' \
  | sort -n \
  | tail -n 1 || true)"

NEXT_NUM="$(printf "%03d" $((10#${LAST_NUM:-0} + 1)))"
WO_ID="WO-${NEXT_NUM}"
WO_FILE="docs/work-orders/${WO_ID}-${SLUG}.md"
BRANCH_NAME="feat/wo-${NEXT_NUM}-${SLUG}"

cp "$TEMPLATE" "$WO_FILE"
sed -i "s/WO-000/${WO_ID}/g" "$WO_FILE"
sed -i "s|feat/wo-000-short-name|${BRANCH_NAME}|g" "$WO_FILE"

echo "=== Created ${WO_FILE} ==="
echo "Launching interactive planner (${PLAN_MODEL})."
echo "Inside agy, run:"
echo "  /factory-plan ${WO_FILE} (consult ${WIKI_DIR}/index.md first)"
echo "Exit agy when the Work Order is ready."
echo ""

snapshot_adrs() {
  [[ -d docs/adrs ]] || return 0
  local entry status path hash
  while IFS= read -r -d '' entry; do
    status="${entry:0:2}"
    path="${entry:3}"
    if [[ "${status:0:1}" == "R" || "${status:0:1}" == "C" || "${status:1:1}" == "R" || "${status:1:1}" == "C" ]]; then
      IFS= read -r -d '' _ || true
    fi
    if [[ -f "$path" && ! -L "$path" ]]; then
      hash="$(factory_guard_git hash-object -- "$path")"
      printf '%s\t%s\n' "$hash" "$path"
    fi
  done < <(factory_guard_git status --porcelain -z -uall -- docs/adrs)
}

declare -A ADR_BEFORE_HASH=()
while IFS=$'\t' read -r _adr_hash _adr_path; do
  [[ -n "$_adr_path" ]] && ADR_BEFORE_HASH["$_adr_path"]="$_adr_hash"
done < <(snapshot_adrs)

factory_launch_interactive "$PLAN_MODEL"

PLAN_ADRS=()
while IFS=$'\t' read -r _adr_hash _adr_path; do
  if [[ -n "$_adr_path" && "${ADR_BEFORE_HASH["$_adr_path"]:-}" != "$_adr_hash" ]]; then
    PLAN_ADRS+=("$_adr_path")
  fi
done < <(snapshot_adrs)

echo ""
if (( ${#PLAN_ADRS[@]} > 0 )); then
  echo "Planning artifacts to commit:"
  echo "  - ${WO_FILE} (will be marked Approved)"
  for adr in "${PLAN_ADRS[@]}"; do
    echo "  - ${adr}"
  done
  read -r -p "Mark ${WO_FILE} as Approved and commit these files to current branch? [y/N] " REPLY
else
  read -r -p "Mark ${WO_FILE} as Approved and commit to current branch? [y/N] " REPLY
fi

if [[ "$REPLY" =~ ^[Yy]$ ]]; then
  sed -i -E 's/^(- \*\*Status:\*\*).*/\1 Approved/' "$WO_FILE"
  FILES_TO_COMMIT=("$WO_FILE")
  if (( ${#PLAN_ADRS[@]} > 0 )); then
    FILES_TO_COMMIT+=("${PLAN_ADRS[@]}")
  fi
  git add -- "${FILES_TO_COMMIT[@]}"
  if (( ${#PLAN_ADRS[@]} > 0 )); then
    git commit -m "docs(wo): approve ${WO_ID} (${SLUG}) with ADR" -- "${FILES_TO_COMMIT[@]}"
  else
    git commit -m "docs(wo): approve ${WO_ID} (${SLUG})" -- "${FILES_TO_COMMIT[@]}"
  fi
  echo "Committed. Next step:"
  echo "  run-wo.sh ${WO_FILE}"
else
  if (( ${#PLAN_ADRS[@]} > 0 )); then
    echo "Left ${WO_FILE} (Draft) and ${#PLAN_ADRS[@]} ADR(s) uncommitted. Review and commit before running run-wo.sh."
  else
    echo "Left ${WO_FILE} uncommitted as Draft. Review and commit before running run-wo.sh."
  fi
fi
