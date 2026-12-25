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

own_tree_is() {
    local ino
    own_tree_ok "$1" && [ ! -L "$1" ] || return 1
    ino=$(ls -di "$1" 2>/dev/null) || return 1
    ino=${ino%%/*}
    [ "${ino//[!0-9]/}" = 256 ]
}

own_tree_busy() {
    local held
    pgrep -f -- "$1" >/dev/null 2>&1 && return 0
    held=$(find /proc/[0-9]*/cwd /proc/[0-9]*/fd -maxdepth 1 -type l ! -path "/proc/$$/fd/*" -printf '%l/\n' 2>/dev/null) || :
    case "$held" in *"$1/"*) return 0 ;; esac
    return 1
}

own_tree_copy_out() (
    umask 077
    for sub in evidence tree-logs; do
        [ -d "$1/$sub" ] || continue
        mkdir -p "$2" && cp -R -p "$1/$sub" "$2/" || exit 1
    done
    (cd "$1" && find . \( -path ./evidence -o -path ./tree-logs \) -prune -o -type f \( -name '*.log' -o -path '*/run.??????/evidence/*' -o -path '*/run.??????/tree-logs/*' \) -print) | while IFS= read -r f; do
        mkdir -p "$2/${f%/*}" && cp -p "$1/$f" "$2/$f" || exit 1
    done
)

own_tree_done() {
    local dir=$1 rc=$2 parent=$3 why="" n=0
    if ! own_tree_is "$dir"; then
        rm -rf -- "$dir"
        return 0
    fi
    if [ "$rc" != 0 ]; then
        why="the run was red"
    elif [ "${dir%/*}" != "$parent" ] || [ ! -O "$dir" ]; then
        why="it is not the folder this run made"
    else
        while own_tree_busy "$dir"; do
            n=$((n + 1))
            if [ "$n" -ge 6 ]; then why="a process still works in it"; break; fi
            sleep 5
        done
    fi
    if [ -z "$why" ]; then
        own_tree_copy_out "$dir" "${4:-$parent}/tree-logs/${dir##*/}" || why="its logs could not be copied"
        ! own_tree_busy "$dir" || why="a process still works in it"
    fi
    if [ -n "$why" ]; then
        echo "own-tree: $dir stays: $why" >&2
        return 0
    fi
    rm -rf -- "$dir"
}
