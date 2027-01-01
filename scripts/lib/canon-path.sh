#!/usr/bin/env bash
# Platform guard: POSIX bash 3.2+ (macOS, Linux).
# Sourced by shell-test fixtures: canonicalise a fixture path so a
# path the test BUILT compares equal to the same path a tool REPORTED.

canon_path() {
    [ -n "${1-}" ] || return 1
    ( cd "$1" 2>/dev/null && pwd -P ) || return 1
}

canon_path_native() {
    canon_path "${1-}"
}

canon_path_partial() {
    local p="${1-}" rest="" head
    [ -n "$p" ] || return 1
    while [ ! -d "$p" ]; do
        case "$p" in */*) ;; *) return 1 ;; esac
        rest="/${p##*/}$rest"
        p="${p%/*}"
        [ -n "$p" ] || p=/
    done
    head=$(canon_path_native "$p") || return 1
    printf '%s%s\n' "${head%/}" "$rest"
}
: probe
