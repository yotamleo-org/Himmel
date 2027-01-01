#!/usr/bin/env bash
# Portable, sourced bash 3.2+ primitives. No shell options are changed.
# Only prim_-prefixed state and the five public functions are installed.
# Paths must be in caller-controlled directories on one local host.
# Measurement only: this line makes the pull request pick more tests. It goes before the merge.

prim_lib_dir="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || return 1

atomic_write() (
    [ "$#" -eq 1 ] && [ -n "$1" ] || exit 2
    local prim_file="$1" prim_dir prim_temp
    case "$prim_file" in /*) ;; *) prim_file="./$prim_file" ;; esac
    [ ! -d "$prim_file" ] || exit 1
    prim_dir=${prim_file%/*}
    [ -n "$prim_dir" ] || prim_dir=/
    prim_temp=$(mktemp "${prim_dir%/}/.prim-write.XXXXXX") || exit 1
    trap 'rm -f -- "$prim_temp"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    cat >| "$prim_temp" || exit "$?"
    mv -f -- "$prim_temp" "$prim_file" || exit "$?"
)

claim_file() (
    [ "$#" -eq 1 ] && [ -n "$1" ] || exit 2
    local prim_claim="$1" prim_error prim_tries=3
    case "$prim_claim" in /*|[A-Za-z]:[/\\]*) ;; *) prim_claim="./$prim_claim" ;; esac
    while [ "$prim_tries" -gt 0 ]; do
        if [ -e "$prim_claim" ] || [ -L "$prim_claim" ]; then exit 1; fi
        if prim_error=$( { set -C; : > "$prim_claim"; } 2>&1 ); then exit 0; fi
        prim_tries=$((prim_tries - 1))
    done
    if [ -e "$prim_claim" ] || [ -L "$prim_claim" ]; then exit 1; fi
    printf '%s\n' "$prim_error" >&2
    exit 2
)

with_lock() (
    [ "$#" -ge 2 ] && [ -n "$1" ] || exit 2
    local prim_pid prim_owner prim_probe prim_current
    prim_lock="$1"
    shift
    case "$prim_lock" in /*) ;; *) prim_lock="$(pwd -P)/$prim_lock" || exit 1 ;; esac
    if command -v flock >/dev/null 2>&1; then
        exec 9>> "$prim_lock" || exit 1
        flock -x 9 || exit "$?"
        "$@" 9>&-
        exit "$?"
    fi

    prim_pid=$(exec sh -c 'printf "%s\n" "$PPID"') || exit 1
    while ! ( set -C; printf '%s\n' "$prim_pid" > "$prim_lock" ) 2>/dev/null; do
        if [ ! -f "$prim_lock" ]; then
            [ ! -d "$prim_lock" ] && [ ! -L "$prim_lock" ] || exit 1
            prim_probe=$(mktemp "${prim_lock%/*}/.prim-lock.XXXXXX") || exit 1
            rm -f -- "$prim_probe" || exit 1
            continue
        fi
        if [ ! -r "$prim_lock" ]; then
            [ -e "$prim_lock" ] || continue
            printf 'with_lock: unreadable lock record %s; explicit recovery required\n' "$prim_lock" >&2
            exit 1
        fi
        prim_owner=''
        IFS= read -r prim_owner 2>/dev/null < "$prim_lock" || prim_owner=''
        case "$prim_owner" in
            '') sleep 0.1 || exit 1; continue ;;
            *[!0-9]*|0) printf 'with_lock: invalid owner in %s\n' "$prim_lock" >&2; exit 1 ;;
        esac
        if ! kill -0 "$prim_owner" 2>/dev/null; then
            prim_current=''
            # read-sink-ok: explicit lock-file API reads the caller-selected PID record in a caller-controlled directory.
            IFS= read -r prim_current 2>/dev/null < "$prim_lock" || continue
            [ "$prim_current" = "$prim_owner" ] || continue
            printf 'with_lock: dead or inaccessible owner in %s; explicit recovery required\n' "$prim_lock" >&2
            exit 1
        fi
        sleep 0.1 || exit 1
    done
    trap 'rm -f -- "$prim_lock"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    "$@"
    exit "$?"
)

canon_path() (
    [ -r "$prim_lib_dir/canon-path.sh" ] || exit 1
    # shellcheck source=canon-path.sh
    . "$prim_lib_dir/canon-path.sh" || exit 1
    canon_path "$@"
)

tmpdir() {
    local prim_root="${TMPDIR:-/tmp}"
    while [ "${prim_root%/}" != "$prim_root" ]; do prim_root=${prim_root%/}; done
    mktemp -d "$prim_root/prim.XXXXXX"
}
