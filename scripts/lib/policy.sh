#!/usr/bin/env bash
# Bash 3.2 facade. Guard and limit print the resolved value, policy_feature() is a predicate.
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "policy.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/lib/policy.sh || exit 96

_policy_lib=$(cd "$_csg_dir" && pwd -P)
policy_guard_mode() {
    local mode
    mode=$(node "$_policy_lib/policy.mjs" guard "$1") || mode=enforce
    printf '%s\n' "$mode"
}
policy_limit() { node "$_policy_lib/policy.mjs" limit "$1"; }
policy_feature() { [ "$(node "$_policy_lib/policy.mjs" feature "$1")" = true ]; }
policy_workflow_guard_enabled() {
    local mode
    mode=$(node "$_policy_lib/policy.mjs" legacy "$1" "$2") || return 0
    if [ "$mode" = warn ]; then
        printf 'workflow guard in warn mode: %s (non-blocking)\n' "$1" >&2
        return 1
    fi
    [ "$mode" != off ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        test-home) [ "${HIMMEL_POLICY_FOLLOWS_HOME:-}" = 1 ] && printf '%s' "$HOME" ;;
        guard) policy_guard_mode "${2:-}" ;;
        *) node "$_policy_lib/policy.mjs" "$@" ;;
    esac
fi
