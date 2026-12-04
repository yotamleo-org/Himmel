# shellcheck shell=bash
# preflight-adopter.sh — shared adopter preflight checks.
#
# Sourced (not executed) by both scripts/adopt.sh (auto-invoked from
# require_tools) and scripts/preflight-adopter.sh (the standalone check-only
# runner an adopter can run BEFORE committing to adopt.sh — operator answer Q4:
# "BOTH standalone check-only AND auto-invoked"). Mirrors the existing
# scripts/lib/qmd-bin.sh / wire-*.sh pattern: small, single-purpose, sourced by
# multiple entry points so the check logic lives in exactly one place.
#
# FUNCTIONS ONLY — sourcing this file has NO side effects (no globals, nothing
# runs at source time). Callers invoke the preflight_check_* functions, each of
# which returns 0 when the environment is clean and 1 when its gap is detected
# (after printing a WARN line to stderr). WARN-not-fail in the sense that a check
# never exits the process — the caller decides severity. adopt.sh escalates the
# npm-less-node return into a hard fail when there is no JS package manager at
# all; the standalone runner just counts. The detection is not duplicated between
# the two entry points; only the severity policy differs.
#
# Checks (each closes a gap from the preflight design spec):
#   preflight_check_uv_pipx       — uv OR pipx present (gap 1: pre-commit install)
#   preflight_check_npm_invocable — npm invocable when node is (gap 2: npm-less
#                                   distro node)
#   preflight_check_jira_dist     — scripts/jira/dist/index.js + node_modules
#                                   both built (gap 3)
#
# $HIMMEL_ROOT must be set by the caller before calling the jira-dist check —
# an unset/empty $HIMMEL_ROOT WARNs and returns 1 (caller bug) rather than
# silently passing.

# Internal: print a WARN line to stderr.
preflight_warn() {
  printf 'WARN: %s\n' "$*" >&2
}

preflight_check_uv_pipx() {
  if ! command -v uv >/dev/null 2>&1 && ! command -v pipx >/dev/null 2>&1; then
    preflight_warn "neither 'uv' nor 'pipx' found — the luna-vault setup's pre-commit install will fail. Install uv: curl -LsSf https://astral.sh/uv/install.sh | sh"
    return 1
  fi
  return 0
}

preflight_check_npm_invocable() {
  if command -v node >/dev/null 2>&1 && ! command -v npm >/dev/null 2>&1; then
    preflight_warn "'node' found but 'npm' is missing (Ubuntu's nodejs ships without npm). Install Node + npm via NodeSource: https://github.com/nodesource/distributions OR use bun: https://bun.sh (covers all himmel JS builds; required for qmd/handover)"
    return 1
  fi
  return 0
}

preflight_cfg_value() {
  local key="$1" f line v
  v="${!key:-}"
  if [ -z "$v" ]; then
    for f in "$HOME/.himmel/himmel.conf.local" "$HOME/.himmel/himmel.conf" "${HIMMEL_ROOT:-}/.env"; do
      [ -f "$f" ] || continue
      while IFS= read -r line || [ -n "$line" ]; do
        line="${line#"${line%%[![:space:]]*}"}"
        case "$line" in "$key="*) v="${line#"$key="}"; v="${v//\"/}"; v="${v//\'/}" ;; esac
      done < "$f"
      [ -n "$v" ] && break
    done
  fi
  printf '%s' "$v"
}

preflight_jira_enabled() {
  local t
  t=$(preflight_cfg_value TRACKER)
  [ -n "$t" ] || t=$(git config --get himmel.tracker 2>/dev/null) || t=""
  if [ -n "$t" ]; then [ "$t" = jira ]; return; fi
  [ -n "$(preflight_cfg_value JIRA_PROJECT_KEY)" ]
}

preflight_check_jira_dist() {
  if [ -z "${HIMMEL_ROOT:-}" ]; then
    preflight_warn "HIMMEL_ROOT not set — jira-dist check skipped (caller bug)"
    return 1
  fi
  preflight_jira_enabled || return 0
  local jira_dir="$HIMMEL_ROOT/scripts/jira"
  local gap=""
  if [ ! -d "$jira_dir/node_modules" ] && [ ! -f "$jira_dir/dist/index.js" ]; then
    gap="scripts/jira/node_modules and scripts/jira/dist/index.js not built"
  elif [ ! -d "$jira_dir/node_modules" ]; then
    gap="scripts/jira/node_modules not installed"
  elif [ ! -f "$jira_dir/dist/index.js" ]; then
    gap="scripts/jira/dist/index.js not built"
  fi
  if [ -n "$gap" ]; then
    preflight_warn "$gap (gitignored build artifact) — the Jira CLI won't run until it is. Build it: (cd scripts/jira && npm install && npm run build)   [adopt.sh builds this automatically via build_jira_cli]"
    return 1
  fi
  return 0
}
