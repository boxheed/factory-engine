# shellcheck shell=bash
# State-aware Bash completion for `factory` and standalone factory-engine CLIs.
# Source in Bash: source /opt/factory/completions/factory.bash

_factory_comp_repo_root() {
  git rev-parse --show-toplevel 2>/dev/null || true
}

_factory_comp_wo_status() {
  local wo_path="$1"
  [[ -f "$wo_path" ]] || return 0
  tr -d '\r' < "$wo_path" | awk '/^- \*\*Status:\*\*/ { sub(/^- \*\*Status:\*\*[[:space:]]*/, ""); sub(/[[:space:]]+$/, ""); print; exit }'
}

_factory_comp_wos() {
  local mode="${1:-any}"
  local repo_root
  repo_root="$(_factory_comp_repo_root)"
  [[ -n "$repo_root" ]] || return 0

  local -a results=()
  local entry slug num status trailers qa rv wt

  if [[ "$mode" == "worktree" ]]; then
    if [[ -d "${repo_root}/.worktrees" ]]; then
      for entry in "${repo_root}/.worktrees/"*; do
        [[ -e "$entry" ]] || continue
        slug="$(basename "$entry")"
        [[ "$slug" == ".logs" || "$slug" == .* ]] && continue
        results+=("$slug")
      done
    fi
    if [[ -d "${repo_root}/.worktrees/.logs" ]]; then
      for entry in "${repo_root}/.worktrees/.logs/"*; do
        [[ -e "$entry" ]] || continue
        slug="$(basename "$entry")"
        [[ "$slug" == .* ]] && continue
        results+=("$slug")
      done
    fi
    if (( ${#results[@]} > 0 )); then
      printf '%s\n' "${results[@]}" | sort -u
      return 0
    fi
    mode="any"
  fi

  local wo_dir="${repo_root}/docs/work-orders"
  [[ -d "$wo_dir" ]] || return 0

  for entry in "${wo_dir}/"WO-[0-9][0-9][0-9]-*.md; do
    [[ -f "$entry" ]] || continue
    slug="$(basename "$entry" .md | tr '[:upper:]' '[:lower:]')"
    num="$(printf '%s' "$slug" | sed -E 's/^wo-0*([0-9]+)-.*/\1/')"
    case "$mode" in
      run)
        if [[ -f "${repo_root}/.worktrees/.logs/${slug}/stage.state" ]]; then
          results+=("$num" "$slug")
        else
          status="$(_factory_comp_wo_status "$entry")"
          if [[ "$status" == "Approved" || "$status" == "In Progress" ]]; then
            results+=("$num" "$slug")
          fi
        fi
        ;;
      ship)
        wt="${repo_root}/.worktrees/${slug}"
        trailers="${repo_root}/.worktrees/.logs/${slug}/trailers.txt"
        if [[ -d "$wt" && -f "$trailers" ]]; then
          qa="$(awk -F': *' '/^QA-Verdict:/ {print $2; exit}' "$trailers" 2>/dev/null || true)"
          rv="$(awk -F': *' '/^Review-Verdict:/ {print $2; exit}' "$trailers" 2>/dev/null || true)"
          if [[ "$qa" == "PASS" && "$rv" == "APPROVE" ]]; then
            results+=("$num" "$slug")
          fi
        fi
        ;;
      draft)
        status="$(_factory_comp_wo_status "$entry")"
        if [[ "$status" == "Draft" ]]; then
          results+=("$num" "$slug")
        fi
        ;;
      *)
        results+=("$num" "$slug")
        ;;
    esac
  done

  if (( ${#results[@]} > 0 )); then
    printf '%s\n' "${results[@]}" | sort -u
  fi
}

_factory_comp_host_branches() {
  git for-each-ref --format='%(refname:lstrip=3)' refs/remotes/host 2>/dev/null || true
}

_factory_comp_has_word() {
  local needle="$1"
  local w
  for w in "${COMP_WORDS[@]}"; do
    if [[ "$w" == "$needle" ]]; then
      return 0
    fi
  done
  return 1
}

_factory_complete_subcmd() {
  local subcmd="$1"
  local cur="$2"
  local subword="${3:-}"
  local prev="${COMP_WORDS[COMP_CWORD-1]:-}"
  local -a candidates=()
  local item

  case "$subcmd" in
    status)
      candidates=(--all --json --help)
      ;;
    next)
      candidates=(--dry-run --yes -y --help)
      ;;
    run)
      if [[ "$prev" == "--from" ]]; then
        candidates=(verify qa review)
      elif [[ "$cur" == -* ]]; then
        candidates=(--fresh --from --max-attempts --compact -q --verbose --dry-run --ship --help)
      else
        while IFS= read -r item; do
          [[ -n "$item" ]] && candidates+=("$item")
        done < <(_factory_comp_wos run)
      fi
      ;;
    shell)
      if [[ "$cur" == -* ]]; then
        candidates=(--path -p --help)
      else
        while IFS= read -r item; do
          [[ -n "$item" ]] && candidates+=("$item")
        done < <(_factory_comp_wos worktree)
      fi
      ;;
    unship)
      candidates=(--dry-run --yes -y --help)
      ;;
    stats)
      candidates=(--last --json --help)
      ;;
    ship)
      if [[ "$cur" == -* ]]; then
        candidates=(--allow-branch-mismatch --yes -y --manual-edits --no-manual-edits --quota-hit --help)
      else
        while IFS= read -r item; do
          [[ -n "$item" ]] && candidates+=("$item")
        done < <(_factory_comp_wos ship)
      fi
      ;;
    approve)
      if [[ "$cur" == -* ]]; then
        candidates=(--run --yes -y --help)
      else
        while IFS= read -r item; do
          [[ -n "$item" ]] && candidates+=("$item")
        done < <(_factory_comp_wos draft)
      fi
      ;;
    plan)
      if [[ "$cur" == -* ]]; then
        candidates=(--resume --approve --run --yes -y --no-auto-prompt --help)
      elif _factory_comp_has_word "--resume" || _factory_comp_has_word "--approve"; then
        while IFS= read -r item; do
          [[ -n "$item" ]] && candidates+=("$item")
        done < <(_factory_comp_wos draft)
      fi
      ;;
    logs)
      if [[ "$cur" == -* ]]; then
        candidates=(--prev --follow -f --help)
      else
        candidates=(build verify qa review trailers)
        while IFS= read -r item; do
          [[ -n "$item" ]] && candidates+=("$item")
        done < <(_factory_comp_wos worktree)
      fi
      ;;
    diff)
      if [[ "$cur" == -* ]]; then
        candidates=(--stat --help)
      else
        while IFS= read -r item; do
          [[ -n "$item" ]] && candidates+=("$item")
        done < <(_factory_comp_wos worktree)
      fi
      ;;
    clean)
      if [[ "$cur" == -* ]]; then
        candidates=(--list --clear-caches --yes -y --delete-branch --help)
      else
        while IFS= read -r item; do
          [[ -n "$item" ]] && candidates+=("$item")
        done < <(_factory_comp_wos worktree)
      fi
      ;;
    sync)
      if [[ "$cur" == -* ]]; then
        candidates=(--help)
      else
        while IFS= read -r item; do
          [[ -n "$item" ]] && candidates+=("$item")
        done < <(_factory_comp_host_branches)
      fi
      ;;
    wiki)
      if [[ -z "$subword" ]]; then
        candidates=(lint seed --help)
      elif [[ "$subword" == "lint" ]]; then
        candidates=(--fix --help)
      elif [[ "$subword" == "seed" ]]; then
        candidates=(--model --help)
      fi
      ;;
  esac

  if (( ${#candidates[@]} > 0 )); then
    mapfile -t COMPREPLY < <(compgen -W "${candidates[*]}" -- "$cur")
  fi
}

_factory_completions() {
  local cur="${COMP_WORDS[COMP_CWORD]}"
  COMPREPLY=()

  if (( COMP_CWORD == 1 )); then
    local cmds="status next plan approve run ship shell unship stats logs diff clean sync export wiki doctor check setup updates init upgrade pull help"
    mapfile -t COMPREPLY < <(compgen -W "$cmds" -- "$cur")
    return 0
  fi

  local subcmd="${COMP_WORDS[1]}"
  local subword=""
  if (( COMP_CWORD >= 3 )); then
    subword="${COMP_WORDS[2]}"
  fi
  _factory_complete_subcmd "$subcmd" "$cur" "$subword"
}

_factory_standalone_complete() {
  local cur="${COMP_WORDS[COMP_CWORD]}"
  local prog
  prog="$(basename "${COMP_WORDS[0]}")"
  COMPREPLY=()

  case "$prog" in
    run-wo.sh)        _factory_complete_subcmd run "$cur" ;;
    ship-wo.sh)       _factory_complete_subcmd ship "$cur" ;;
    clean-wo.sh)      _factory_complete_subcmd clean "$cur" ;;
    plan-wo.sh)       _factory_complete_subcmd plan "$cur" ;;
    sync-from-host.sh) _factory_complete_subcmd sync "$cur" ;;
    lint-wiki.sh)     _factory_complete_subcmd wiki "$cur" lint ;;
  esac
}

complete -F _factory_completions factory
complete -F _factory_standalone_complete run-wo.sh ship-wo.sh clean-wo.sh plan-wo.sh sync-from-host.sh lint-wiki.sh
