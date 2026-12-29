#!/usr/bin/env bash
# Seed or refresh a project's knowledge base ($WIKI_DIR) by inspecting an
# existing codebase under the isolated FACTORY_ROLE=wiki UID (cannot modify
# any application source files). Leaves edits unstaged for human review.
#
# Usage: seed-wiki.sh [--model <id>] [-h|--help] [focus-path ...]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

SEED_MODEL="$WIKI_MODEL"
FOCUS_ARGS=()

usage() {
  cat <<'EOF'
Usage: seed-wiki.sh [--model <id>] [-h|--help] [focus-path ...]

Seeds or enriches the project knowledge base ($WIKI_DIR, default docs/wiki)
under FACTORY_ROLE=wiki (strictly scoped to $WIKI_DIR). Leaves edits unstaged
for human review.

Options:
  --model <id>     Override wiki model ID (default: $WIKI_MODEL)
  -h, --help       Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --model)
      if [[ -z "${2:-}" ]]; then
        echo "Error: --model requires a model ID." >&2
        exit 1
      fi
      SEED_MODEL="$2"
      shift 2
      ;;
    --model=*)
      SEED_MODEL="${1#*=}"
      if [[ -z "$SEED_MODEL" ]]; then
        echo "Error: --model requires a non-empty model ID." >&2
        exit 1
      fi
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
      FOCUS_ARGS+=("$1")
      shift
      ;;
  esac
done

REPO_ROOT="$(factory_guard_git rev-parse --show-toplevel)"
cd "$REPO_ROOT"

FOCUS_PATHS=()
for arg in "${FOCUS_ARGS[@]}"; do
  rel="$(factory_repo_relpath "$REPO_ROOT" "$arg")"
  if [[ ! -e "$rel" ]]; then
    echo "Error: Focus path not found: ${rel}" >&2
    exit 1
  fi
  FOCUS_PATHS+=("$rel")
done

if [[ -n "$(factory_guard_git status --porcelain 2>/dev/null || true)" ]]; then
  echo "Error: Working tree has uncommitted changes. Commit or stash them before running seed-wiki.sh." >&2
  exit 1
fi

factory_enforce_hooks_path
factory_validate_models "$SEED_MODEL"

if [[ ! -d "$WIKI_DIR" ]]; then
  mkdir -p "$WIKI_DIR"
fi

PRE_SEED_SHA="$(factory_guard_git rev-parse HEAD)"
GIT_CFG_BEFORE="$(factory_snapshot_git_config .)"

FOCUS_CLAUSE="the repository codebase (starting from manifests, README, AGENTS.md, entrypoints, and primary source directories)"
if (( ${#FOCUS_PATHS[@]} > 0 )); then
  joined_focus="$(printf '%s, ' "${FOCUS_PATHS[@]}")"
  joined_focus="${joined_focus%, }"
  FOCUS_CLAUSE="these focus paths: ${joined_focus} (plus manifests, README, and AGENTS.md for context)"
fi

SEED_PROMPT="Using obsidian-wiki skills (code-understand, wiki-setup, wiki-ingest, cross-linker) against vault ${WIKI_DIR}, seed the project knowledge base from ${FOCUS_CLAUSE}. Treat ${WIKI_DIR} as the resolved OBSIDIAN_VAULT_PATH directly (do not require .env or the obsidian-wiki CLI binary; read repository files read-only and edit Markdown files inside ${WIKI_DIR} directly). Create or update: (1) overview.md (purpose, tech stack, architecture, entrypoints, key data flow), (2) modules/<name>.md subsystem pages referencing concrete source files, (3) conventions.md (coding, testing, build, and CI conventions), (4) index.md with categorized [[wikilinks]] and concise summaries, and (5) append a SEED entry to log.md. Do not modify any files outside ${WIKI_DIR}. Do not ask follow-up questions."

echo "=== Seeding ${WIKI_DIR} from codebase (Model: ${SEED_MODEL}) ==="
factory_run_role wiki "$SEED_MODEL" "$SEED_PROMPT"

factory_assert_stage_integrity . "$PRE_SEED_SHA" "$GIT_CFG_BEFORE" "wiki seed"
if [[ "$WIKI_DIR" != /* ]]; then
  factory_assert_scope "$PRE_SEED_SHA" "wiki seed" allow "$WIKI_DIR"
else
  factory_assert_scope "$PRE_SEED_SHA" "wiki seed" readonly
fi

echo ""
echo "=== Wiki Seed Summary ==="
factory_guard_git status --short -- "$WIKI_DIR" 2>/dev/null || true
factory_guard_git diff --stat "$WIKI_DIR" 2>/dev/null || true
echo ""
if [[ -t 0 && -n "$(factory_guard_git status --porcelain -- "$WIKI_DIR" 2>/dev/null || true)" ]]; then
  read -r -p "Commit seeded wiki updates in ${WIKI_DIR} to current branch? [y/N] " SEED_COMMIT || SEED_COMMIT="n"
  if [[ "$SEED_COMMIT" =~ ^[Yy]$ ]]; then
    "$_FACTORY_GIT_BIN" add "$WIKI_DIR"
    "$_FACTORY_GIT_BIN" commit -m "docs(wiki): seed project knowledge base"
    if [[ -d "$FACTORY_OUTBOX_DIR" && -w "$FACTORY_OUTBOX_DIR" && -x "${SCRIPT_DIR}/export-outbox.sh" ]]; then
      read -r -p "Export wiki-seed bundle to ${FACTORY_OUTBOX_DIR}/wiki-seed.bundle? [Y/n] " SEED_EXPORT || SEED_EXPORT="n"
      if [[ ! "$SEED_EXPORT" =~ ^[Nn]$ ]]; then
        "${SCRIPT_DIR}/export-outbox.sh" --name wiki-seed
      fi
    fi
  else
    echo "Left edits unstaged in ${WIKI_DIR}. Review before committing."
  fi
else
  echo "Inspect the generated pages, then commit and export to your host when happy:"
  echo "  git add ${WIKI_DIR} && git commit -m 'docs(wiki): seed project knowledge base'"
  echo "  export-outbox.sh --name wiki-seed"
fi
