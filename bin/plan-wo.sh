#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: plan-wo.sh <short-slug>"
  echo "Example: plan-wo.sh csv-export"
  exit 1
fi

RAW_SLUG="$1"
SLUG="$(echo "$RAW_SLUG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-|-$//g')"
PLAN_MODEL="${PLAN_MODEL:-gemini-4-neon-high}"
WIKI_DIR="${WIKI_DIR:-docs/wiki}"
FACTORY_HOME="${FACTORY_HOME:-/opt/factory}"
HOOKS_DIR="${FACTORY_HOOKS_DIR:-${FACTORY_HOME}/githooks}"
TEMPLATE="docs/work-orders/TEMPLATE.md"

if [[ ! -f "$TEMPLATE" ]]; then
  echo "Error: Template not found at ${TEMPLATE}" >&2
  exit 1
fi

# Portability boundary: swap these two functions to change coding harness
validate_model() {
  local available
  available="$(agy models | awk '{print $1}')"
  if ! grep -qxF "$PLAN_MODEL" <<< "$available"; then
    echo "Error: Model '${PLAN_MODEL}' was not found in 'agy models'." >&2
    echo "Run 'agy models' to see available IDs." >&2
    exit 1
  fi
}

launch_planner() {
  agy --model "$PLAN_MODEL"
}

validate_model

REPO_ROOT="$(git rev-parse --show-toplevel)"
git config core.hooksPath "$HOOKS_DIR"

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

launch_planner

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