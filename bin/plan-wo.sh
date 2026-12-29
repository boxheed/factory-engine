#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

usage() {
  cat <<'EOF'
Usage:
  plan-wo.sh [--run] [-y|--yes] [--no-auto-prompt] <short-slug> [goal...]
  plan-wo.sh --resume [--run] [-y|--yes] [--no-auto-prompt] [work-order] [goal...]
  plan-wo.sh --approve [--run] [-y|--yes] [work-order]
  plan-wo.sh -h | --help

Options:
  --resume [wo]     Resume interactive planning on an existing Draft Work Order
  --approve [wo]    Approve and commit an existing Draft Work Order without launching agy
  --run             Run run-wo.sh immediately after approving and committing
  --no-auto-prompt  Do not pass --prompt-interactive to agy (copy prompt via OSC-52 instead)
  -y, --yes         Auto-confirm approving and committing the Work Order
  -h, --help        Show this help message and exit

Examples:
  plan-wo.sh csv-export
  plan-wo.sh csv-export "Add --csv flag to export command"
  plan-wo.sh --resume 1
  plan-wo.sh --approve csv
  plan-wo.sh --run csv-export
EOF
}

RESUME_MODE=false
APPROVE_MODE=false
RUN_AFTER=false
ASSUME_YES=false
TARGET_ARG=""
GOAL_PARTS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --resume)
      RESUME_MODE=true
      shift
      ;;
    --approve)
      APPROVE_MODE=true
      shift
      ;;
    --run)
      RUN_AFTER=true
      shift
      ;;
    --no-auto-prompt)
      FACTORY_INTERACTIVE_PROMPT=0
      shift
      ;;
    -y|--yes)
      ASSUME_YES=true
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
      if [[ -z "$TARGET_ARG" ]]; then
        TARGET_ARG="$1"
      else
        GOAL_PARTS+=("$1")
      fi
      shift
      ;;
  esac
done

if [[ "$RESUME_MODE" == true && "$APPROVE_MODE" == true ]]; then
  echo "Error: --resume and --approve cannot be combined." >&2
  exit 1
fi

if [[ "$APPROVE_MODE" == true && ${#GOAL_PARTS[@]} -gt 0 ]]; then
  echo "Error: Inline goal text cannot be used with --approve." >&2
  exit 1
fi

GOAL_TEXT=""
if (( ${#GOAL_PARTS[@]} > 0 )); then
  GOAL_TEXT="${GOAL_PARTS[*]}"
fi

REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel)"
ORIG_PWD="$PWD"
cd "$REPO_ROOT"

factory_enforce_hooks_path
factory_warn_host_drift "$REPO_ROOT"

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

launch_planner_with_prompt() {
  local wo_file="$1"
  local init_prompt="/factory-plan ${wo_file} (consult ${WIKI_DIR}/index.md first)"
  if [[ -n "$GOAL_TEXT" ]]; then
    init_prompt="${init_prompt}. Goal: ${GOAL_TEXT}"
  fi
  if [[ "${FACTORY_INTERACTIVE_PROMPT:-1}" != "0" ]]; then
    echo "Launching interactive planner (${PLAN_MODEL}) with initial prompt:"
    echo "  ${init_prompt}"
    echo "Exit agy when the Work Order is ready."
    echo ""
    factory_launch_interactive "$PLAN_MODEL" "$init_prompt"
  else
    factory_copy_clipboard "$init_prompt"
    echo "Launching interactive planner (${PLAN_MODEL})."
    if [[ -t 2 && "${TERM:-dumb}" != "dumb" && "${FACTORY_NO_CLIPBOARD:-0}" != "1" ]]; then
      echo "Inside agy, run (copied to clipboard):"
    else
      echo "Inside agy, run:"
    fi
    echo "  ${init_prompt}"
    echo "Exit agy when the Work Order is ready."
    echo ""
    factory_launch_interactive "$PLAN_MODEL"
  fi
}

declare -A ADR_BEFORE_HASH=()
PLAN_ADRS=()

if [[ "$RESUME_MODE" == true || "$APPROVE_MODE" == true ]]; then
  WO_FILE="$(cd "$ORIG_PWD" && factory_resolve_wo "$REPO_ROOT" "$TARGET_ARG" draft)"
  WO_STATUS="$(factory_wo_status "$WO_FILE")"
  if [[ "$WO_STATUS" != "Draft" ]]; then
    echo "Error: Work Order '${WO_FILE}' has status '${WO_STATUS:-missing}' (expected 'Draft')." >&2
    exit 1
  fi
  WO_ID="$(factory_wo_id "$WO_FILE")"
  WO_SLUG="$(factory_wo_slug "$WO_FILE")"
  NEXT_NUM="$(printf '%s' "$WO_ID" | sed -E 's/^WO-//')"
  SLUG="$(printf '%s' "$WO_SLUG" | sed -E 's/^wo-[0-9]{3}-//')"
  factory_record_last_wo "$REPO_ROOT" "$WO_FILE"

  if [[ "$RESUME_MODE" == true ]]; then
    factory_validate_models "$PLAN_MODEL"
    echo "=== Resuming ${WO_FILE} ==="

    while IFS=$'\t' read -r _adr_hash _adr_path; do
      [[ -n "$_adr_path" ]] && ADR_BEFORE_HASH["$_adr_path"]="$_adr_hash"
    done < <(snapshot_adrs)

    launch_planner_with_prompt "$WO_FILE"

    while IFS=$'\t' read -r _adr_hash _adr_path; do
      if [[ -n "$_adr_path" && "${ADR_BEFORE_HASH["$_adr_path"]:-}" != "$_adr_hash" ]]; then
        PLAN_ADRS+=("$_adr_path")
      fi
    done < <(snapshot_adrs)
  else
    while IFS=$'\t' read -r _adr_hash _adr_path; do
      [[ -n "$_adr_path" ]] && PLAN_ADRS+=("$_adr_path")
    done < <(snapshot_adrs)
  fi
else
  if [[ -z "$TARGET_ARG" ]]; then
    usage >&2
    exit 1
  fi

  RAW_SLUG="$TARGET_ARG"
  SLUG="$(echo "$RAW_SLUG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-|-$//g')"
  if [[ -z "$SLUG" ]]; then
    echo "Error: Slug '${RAW_SLUG}' produced an empty Work Order slug. Use at least one alphanumeric character." >&2
    exit 1
  fi

  TEMPLATE="docs/work-orders/TEMPLATE.md"
  if [[ ! -f "$TEMPLATE" ]]; then
    echo "Error: Template not found at ${TEMPLATE}" >&2
    exit 1
  fi

  factory_validate_models "$PLAN_MODEL"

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
  factory_record_last_wo "$REPO_ROOT" "$WO_FILE"

  echo "=== Created ${WO_FILE} ==="

  while IFS=$'\t' read -r _adr_hash _adr_path; do
    [[ -n "$_adr_path" ]] && ADR_BEFORE_HASH["$_adr_path"]="$_adr_hash"
  done < <(snapshot_adrs)

  launch_planner_with_prompt "$WO_FILE"

  while IFS=$'\t' read -r _adr_hash _adr_path; do
    if [[ -n "$_adr_path" && "${ADR_BEFORE_HASH["$_adr_path"]:-}" != "$_adr_hash" ]]; then
      PLAN_ADRS+=("$_adr_path")
    fi
  done < <(snapshot_adrs)
fi

echo ""
if (( ${#PLAN_ADRS[@]} > 0 )); then
  echo "Planning artifacts to commit:"
  echo "  - ${WO_FILE} (will be marked Approved)"
  for adr in "${PLAN_ADRS[@]}"; do
    echo "  - ${adr}"
  done
  if [[ "$ASSUME_YES" == true ]]; then
    REPLY="y"
  else
    read -r -p "Mark ${WO_FILE} as Approved and commit these files to current branch? [y/N] " REPLY
  fi
else
  if [[ "$ASSUME_YES" == true ]]; then
    REPLY="y"
  else
    read -r -p "Mark ${WO_FILE} as Approved and commit to current branch? [y/N] " REPLY
  fi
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
  if [[ "$RUN_AFTER" == true ]]; then
    exec "${SCRIPT_DIR}/run-wo.sh" "$WO_FILE"
  elif [[ -t 0 && "$ASSUME_YES" != true ]]; then
    read -r -p "Run factory pipeline now? [y/N] " RUN_NOW || RUN_NOW="n"
    if [[ "$RUN_NOW" =~ ^[Yy]$ ]]; then
      exec "${SCRIPT_DIR}/run-wo.sh" "$WO_FILE"
    fi
    echo "Next step:"
    echo "  factory run ${NEXT_NUM}  (or: run-wo.sh ${WO_FILE})"
  else
    echo "Committed. Next step:"
    echo "  run-wo.sh ${WO_FILE}"
  fi
else
  if (( ${#PLAN_ADRS[@]} > 0 )); then
    echo "Left ${WO_FILE} (Draft) and ${#PLAN_ADRS[@]} ADR(s) uncommitted. Review and commit before running run-wo.sh."
  else
    echo "Left ${WO_FILE} uncommitted as Draft. Review and commit before running run-wo.sh."
  fi
fi
