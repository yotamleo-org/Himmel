# shellcheck shell=bash
# preflight-adopter.sh — shared adopter preflight checks.
#
# Sourced by scripts/adopt.sh, scripts/himmelctl/bootstrap.sh and scripts/preflight-adopter.sh; each check returns 0 when clean, or warns on stderr and returns 1, and the caller sets severity.

preflight_warn() {
  printf 'WARN: %s\n' "$*" >&2
}

# https://keith.github.io/xcode-man-pages/xcode-select.1.html: without the developer tools, /usr/bin/git and /usr/bin/python3 only open an install window; -p opens none.
preflight_have() {
  local file tools
  file=$(type -P "$1") || return 1
  case "$file" in /usr/bin/git | /usr/bin/python3) ;; *) return 0 ;; esac
  [ "$(uname -s)" = Darwin ] || return 0
  tools=$(xcode-select -p 2>&1) && [ -x "$tools$file" ]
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
  if preflight_have git; then
    [ -n "$t" ] || t=$(git config --get himmel.tracker 2>/dev/null) || t=""
  fi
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
    preflight_warn "$gap (gitignored build artifact) — the Jira CLI won't run until it is. Build it: (cd scripts/jira && npm ci && npm run build)   [adopt.sh builds this automatically via build_jira_cli]"
    return 1
  fi
  return 0
}
