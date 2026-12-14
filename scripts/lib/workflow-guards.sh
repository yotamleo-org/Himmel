#!/usr/bin/env bash
# workflow-guards.sh - config switch for optional workflow guards (never the security fences).
# Usage: workflow-guards.sh enabled <key> | status (rc 0 = on, 1 = off).
# Bash 3.2-compatible.

if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "workflow-guards.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

if [ -r "${BASH_SOURCE[0]%/*}/policy.sh" ]; then
    # shellcheck source=scripts/lib/policy.sh
    . "${BASH_SOURCE[0]%/*}/policy.sh"
fi

_wg_config_lookup() {
    local want="$1" cfg raw
    cfg="${HIMMEL_CONFIG_DIR:-${HOME:-}/.himmel}/config.json"
    [ ! -L "${cfg%/*}" ] && [ ! -L "$cfg" ] || return 1
    [ -f "$cfg" ] && [ -r "$cfg" ] || return 1
    grep -qE '"workflowGuards"|\\u' "$cfg" 2>/dev/null || return 1
    command -v jq >/dev/null 2>&1 || return 1
    # shellcheck disable=SC2016
    raw="$(jq -r --arg k "$want" '
        (.policy.workflowGuards // null) as $g
        | if ($g | type) == "object" and ($g | has($k)) and (($g[$k] | type) == "boolean")
          then ($g[$k] | tostring)
          else "" end
    ' "$cfg" 2>/dev/null)" || return 1
    case "$raw" in
        true)  printf '1'; return 0 ;;
        false) printf '0'; return 0 ;;
        *)     return 1 ;;
    esac
}

workflow_guard_enabled() {
    local key="${1:-}" val=""
    [ -n "$key" ] || return 0
    command -v policy_workflow_guard_enabled >/dev/null 2>&1 || return 0
    val="$(_wg_config_lookup "$key")" || val=""
    policy_workflow_guard_enabled "$key" "$val"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        enabled)
            [ -n "${2:-}" ] || { echo "usage: workflow-guards.sh enabled <key>" >&2; exit 2; }
            workflow_guard_enabled "$2"
            ;;
        status)
            for _k in antigravity_orchestration chief_dispatch implementor_lane_steering subagent_park worker_wakeup rogue_claude_schedule rogue_codex_exec worktree_ceiling; do
                if workflow_guard_enabled "$_k"; then
                    printf '%s\ton\n' "$_k"
                else
                    printf '%s\toff\n' "$_k"
                fi
            done
            ;;
        *)
            echo "usage: workflow-guards.sh enabled <key> | status" >&2
            exit 2
            ;;
    esac
fi
