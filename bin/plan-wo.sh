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

factory_launch_interactive "$PLAN_MODEL"

echo ""
read -r -p "Mark ${WO_FILE} as Approved and commit to current branch? [y/N] " REPLY
if [[ "$REPLY" =~ ^[Yy]$ ]]; then
  sed -i -E 's/^(- \*\*Status:\*\*).*/\1 Approved/' "$WO_FILE"
  git add "$WO_FILE"
  git commit -m "docs(wo): approve ${WO_ID} (${SLUG})"
  echo "Committed. Next step:"
  echo "  run-wo.sh ${WO_FILE}"
else
  echo "Left ${WO_FILE} uncommitted as Draft. Review and commit before running run-wo.sh."
fi
