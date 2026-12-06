#!/usr/bin/env bash
# scripts/lib/supported-models.sh — thin bash 3.2 wrapper around
# scripts/lib/supported-models.cjs.
#
# Subcommands: check | list | nearest | path | resolve
#
# Caller-first off switch: launch callers check SUPPORTED_MODEL_OK=1 before
# invoking this wrapper so recovery works even if the reader or list is absent.
# This wrapper and the CJS reader never read SUPPORTED_MODEL_OK.
set -uo pipefail

case "${BASH_SOURCE[0]}" in */*) _sm_dir="${BASH_SOURCE[0]%/*}" ;; *) _sm_dir=. ;; esac
_sm_here="$(CDPATH='' cd -P -- "$_sm_dir" && pwd -P)" || exit 2
_sm_reader="$_sm_here/supported-models.cjs"
_sm_resolve="$_sm_here/resolve-node.sh"

_sm_given() {
    local _prev="" _a
    for _a in "$@"; do
        if [ "$_prev" = "--model" ]; then
            printf '%s' "${_a:-model}"
            return 0
        fi
        _prev="$_a"
    done
    printf '%s' "${1:-model}"
}

_sm_fail_closed() {
    local _given="$1" _target="$2"
    printf 'supported-models: refused: cannot verify %s: %s cannot be read. Fix the list, or start the launching shell with SUPPORTED_MODEL_OK=1 to run it anyway.\n' \
        "$_given" "$_target" >&2
    exit 2
}

if [ ! -r "$_sm_reader" ]; then
    _sm_fail_closed "$(_sm_given "$@")" "$_sm_reader"
fi

if [ ! -r "$_sm_resolve" ]; then
    _sm_fail_closed "$(_sm_given "$@")" "$_sm_resolve"
fi

# shellcheck source=scripts/lib/resolve-node.sh
. "$_sm_resolve" || _sm_fail_closed "$(_sm_given "$@")" "$_sm_resolve"

_sm_node="$(resolve_node)" || _sm_fail_closed "$(_sm_given "$@")" "node runtime"

exec "$_sm_node" "$_sm_reader" "$@"
