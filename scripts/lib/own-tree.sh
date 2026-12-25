#!/usr/bin/env bash

own_tree_ok() {
    command -v btrfs >/dev/null 2>&1 || return 1
    [ "$(stat -f -c %T "$1" 2>/dev/null)" = btrfs ]
}

own_tree_create() {
    local parent
    case "$1" in /*) ;; *) return 1 ;; esac
    parent="${1%/*}"
    [ ! -e "$1" ] && [ ! -L "$1" ] || return 1
    own_tree_ok "${parent:-/}" || return 1
    btrfs subvolume create "$1" >/dev/null 2>&1 || return 1
    own_tree_count_warn "${parent:-/}"
}

own_tree_count_warn() {
    local n
    n=$(find "$1" -mindepth 1 -maxdepth 1 -type d -inum 256 2>/dev/null | wc -l) || return 0
    [ "$((n))" -le 200 ] || echo "own-tree: warning: $((n)) file trees in $1; something does not remove its own" >&2
    return 0
}

own_tree_swap() {
    own_tree_ok "$1" || return 0
    rmdir "$1" 2>/dev/null || return 0
    (umask 077 && own_tree_create "$1") && return 0
    mkdir -m 700 "$1" 2>/dev/null
}
