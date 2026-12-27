#!/usr/bin/env bash
set -e

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
GUARDRAIL_BLOCK="$SCRIPT_DIR/hooks/guardrail-block.mjs"

GUARDRAIL_MODE=""
ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    --guardrail-mode) GUARDRAIL_MODE="__next__" ;;
    --guardrail-mode=*) GUARDRAIL_MODE="${arg#--guardrail-mode=}" ;;
    --yes|-y) ASSUME_YES=1 ;;
    *)
      if [ "$GUARDRAIL_MODE" = "__next__" ]; then GUARDRAIL_MODE="$arg";
      else echo "setup-hooks: unknown arg: $arg" >&2; exit 2; fi ;;
  esac
done
if [ "$GUARDRAIL_MODE" = "__next__" ]; then
  echo "setup-hooks: --guardrail-mode requires a value (global|project)" >&2; exit 2
fi

resolve_node() {
  local n
  n=$(command -v node 2>/dev/null) || return 1
  printf '%s\n' "$n"
}

resolve_bash() {
  command -v bash 2>/dev/null || printf 'bash\n'
}

confirm() {
  local ans
  [ "$ASSUME_YES" -eq 1 ] && return 0
  read -r -p "$1 [y/N] " ans || return 1
  case "$ans" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

run_guardrail_mode() {
  local mode="$1" current node_abs bash_abs
  case "$mode" in global|project) ;; *) echo "setup-hooks: --guardrail-mode must be global|project" >&2; exit 2 ;; esac
  command -v node >/dev/null 2>&1 || { echo "setup-hooks: node not found on PATH (required for guardrail mode)" >&2; exit 1; }

  current=$(node "$GUARDRAIL_BLOCK" detect)

  if [ "$mode" = "project" ]; then
    if [ "$current" != "global" ]; then
      echo "guardrail mode already project (no user-level block to remove)."
      return 0
    fi
    if [ "$ASSUME_YES" -ne 1 ] && [ ! -t 0 ]; then
      echo "setup-hooks: refusing global->project (removes user-level guardrails) without --yes on a non-interactive shell" >&2
      exit 3
    fi
    confirm "Remove the user-level guardrail block (global -> project)?" || { echo "aborted."; exit 0; }
    node "$GUARDRAIL_BLOCK" project
    return 0
  fi

  if [ "$current" != "global" ]; then
    confirm "Install the himmel user-level guardrail block (-> global)?" || { echo "aborted."; exit 0; }
  fi
  node_abs=$(resolve_node) || { echo "setup-hooks: could not resolve an absolute node path" >&2; exit 1; }
  bash_abs=$(resolve_bash)
  node "$GUARDRAIL_BLOCK" global --node "$node_abs" --bash "$bash_abs"
}

if [ -n "$GUARDRAIL_MODE" ]; then
  run_guardrail_mode "$GUARDRAIL_MODE"
  exit 0
fi

if command -v python3 >/dev/null 2>&1; then
  PYTHON=python3
elif command -v python >/dev/null 2>&1; then
  PYTHON=python
else
  echo "ERROR: python/python3 not found. Install Python 3.10+ first." >&2
  exit 1
fi

echo "==> Installing pre-commit..."
$PYTHON -m pip install pre-commit --quiet

echo "==> Installing git hooks..."
$PYTHON -m pre_commit install
$PYTHON -m pre_commit install --hook-type pre-push
if ! bash "$SCRIPT_DIR/hooks/install-cr-pre-push-legacy.sh"; then
  echo "  WARNING: CR pre-push legacy hook not installed (see above). Setup continues; the push-time self-heal retries this install on first push." >&2
fi
$PYTHON -m pre_commit install --hook-type commit-msg
if ! bash "$SCRIPT_DIR/hooks/install-main-ref-transaction.sh"; then
  echo "  WARNING: main-branch reference-transaction guard not installed (see above). Setup continues." >&2
fi
if ! bash "$SCRIPT_DIR/hooks/install-worktree-owner-hook.sh"; then
  echo "  WARNING: worktree owner hook not installed (see above). Setup continues; new worktrees get no owner record." >&2
fi

echo "==> Done. Run '$PYTHON -m pre_commit run --all-files' to validate all hooks now."

if command -v node >/dev/null 2>&1 && [ -f "$GUARDRAIL_BLOCK" ]; then
  echo "==> guardrail mode: $(node "$GUARDRAIL_BLOCK" status 2>/dev/null || echo 'unknown')"
  echo "    Toggle with: bash scripts/setup-hooks.sh --guardrail-mode global|project [--yes]"
fi
