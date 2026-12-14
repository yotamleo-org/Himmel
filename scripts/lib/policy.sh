#!/usr/bin/env bash
# Bash 3.2 facade. Guard and limit print the resolved value, policy_feature() is a predicate.
case "${BASH_SOURCE[0]}" in */*) _policy_base="${BASH_SOURCE[0]%/*}" ;; *) _policy_base=. ;; esac
_policy_lib=$(cd -P "$_policy_base" && pwd) || _policy_lib=

_policy_eval() (
[ -n "$_policy_lib" ] || exit 96
_csg_dir=$_policy_lib
_csg_lib="$_csg_dir/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "policy.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/lib/policy.sh || exit 96

case "${1:-}" in
    test-home) [ "${HIMMEL_POLICY_FOLLOWS_HOME:-}" = 1 ] && printf '%s' "$HOME" ;;
    *) node "$_policy_lib/policy.mjs" "$@" ;;
esac
)

policy_guard_mode() {
    local mode
    mode=$(_policy_eval guard "$1") || mode=enforce
    printf '%s\n' "$mode"
}
policy_limit() { _policy_eval limit "$1"; }
policy_feature() { [ "$(_policy_eval feature "$1")" = true ]; }
policy_workflow_guard_enabled() {
    local mode
    mode=$(_policy_eval legacy "$1" "$2") || return 0
    if [ "$mode" = warn ]; then
        printf 'workflow guard in warn mode: %s (non-blocking)\n' "$1" >&2
        return 1
    fi
    [ "$mode" != off ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    _policy_eval "$@"
fi
