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
    local ino fs
    command -v btrfs >/dev/null 2>&1 && [ -d "$1" ] && [ ! -L "$1" ] || return 1
    fs=$(stat -f -c %T "$1" 2>/dev/null) || return 2
    [ "$fs" = btrfs ] || return 1
    ino=$(ls -di "$1" 2>/dev/null) || return 2
    ino=${ino%%/*}
    [ "${ino//[!0-9]/}" = 256 ]
}

own_tree_started() {
    local stat fields
    read -r stat 2>/dev/null < "/proc/$1/stat" || return 1
    read -r -a fields <<<"${stat##*) }"
    [ -n "${fields[19]:-}" ] && echo "${fields[19]}"
}

own_tree_busy() {
    local held line pid real p born seen rc=0
    real=$(cd "$1" 2>/dev/null && pwd -P) || return 0
    for p in "$1" "$real"; do
        rc=0
        pgrep -f -- "$p" >/dev/null 2>&1 || rc=$?
        [ "$rc" = 1 ] || return 0
    done
    rc=0
    held=$(LC_ALL=C find /proc/[0-9]*/cwd /proc/[0-9]*/fd -maxdepth 1 -type l ! -path "/proc/$$/fd/*" -printf '%l/\n' 2>&1) || rc=$?
    case "$held" in *"$1/"*|*"$real/"*) return 0 ;; esac
    [ "$rc" = 0 ] && return 1
    case $'\n'"$held" in *$'\nfind: '*) ;; *) return 0 ;; esac
    while IFS= read -r line; do
        case "$line" in
            'find: '*': No such file or directory') continue ;;
            'find: '*/proc/[0-9]*) ;;
            'find: '*) return 0 ;;
            *) continue ;;
        esac
        pid=${line#*/proc/}
        pid=${pid%%[!0-9]*}
        [ -O "/proc/$pid" ] || continue
        grep -q '^State:[[:space:]]*Z' "/proc/$pid/status" 2>/dev/null && continue
        born=$(own_tree_started "$$") && seen=$(own_tree_started "$pid") && [ "$seen" -lt "$born" ] || return 0
    done <<<"$held"
    return 1
}

own_tree_logs() (
    cd "$1" && find . \( -path ./evidence -o -path ./tree-logs \) -prune -o -type f \( -name '*.log' -o -path '*/run.??????/evidence/*' -o -path '*/run.??????/tree-logs/*' \) -print0
)

own_tree_copy_out() (
    set -o pipefail
    umask 077
    for sub in evidence tree-logs; do
        [ -d "$1/$sub" ] || continue
        mkdir -p "$2" && cp -R -p "$1/$sub" "$2/" || exit 1
    done
    own_tree_logs "$1" | while IFS= read -r -d '' f; do
        mkdir -p "$2/${f%/*}" && cp -p "$1/$f" "$2/$f" || exit 1
    done
)

own_tree_copied() (
    set -o pipefail
    for sub in evidence tree-logs; do
        [ -d "$1/$sub" ] || continue
        diff -r -q --no-dereference "$1/$sub" "$2/$sub" >/dev/null 2>&1 || exit 1
    done
    own_tree_logs "$1" | while IFS= read -r -d '' f; do
        cmp -s "$1/$f" "$2/$f" || exit 1
    done
)

own_tree_done() {
    local dir=$1 rc=$2 parent=$3 why="" n=0 is=0 dest
    own_tree_is "$dir" || is=$?
    if [ "$is" = 1 ]; then
        rm -rf -- "$dir"
        return 0
    fi
    if [ "$is" != 0 ]; then
        why="what it is could not be read"
    elif [ "$rc" != 0 ]; then
        why="the run was red"
    elif [ "${dir%/*}" != "$parent" ] || [ ! -O "$dir" ]; then
        why="it is not the folder this run made"
    else
        while own_tree_busy "$dir"; do
            n=$((n + 1))
            if [ "$n" -ge 6 ]; then why="a process works in it, or that could not be read"; break; fi
            sleep 5
        done
    fi
    if [ -z "$why" ]; then
        dest="${4:-$parent}/tree-logs/${dir##*/}"
        own_tree_copy_out "$dir" "$dest" || why="its logs could not be copied"
        ! own_tree_busy "$dir" || why="a process works in it, or that could not be read"
        [ -n "$why" ] || own_tree_copied "$dir" "$dest" || why="its logs changed while they were copied"
    fi
    if [ -n "$why" ]; then
        echo "own-tree: $dir stays: $why" >&2
        return 0
    fi
    rm -rf -- "$dir"
}
