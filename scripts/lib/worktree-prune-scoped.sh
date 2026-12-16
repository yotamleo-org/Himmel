# shellcheck shell=bash

_wps_canon() {
    local p="$1" tail="" phys
    while [ ! -d "$p" ]; do
        tail="/${p##*/}$tail"
        p="${p%/*}"
        [ -n "$p" ] || p=/
    done
    phys="$(cd "$p" 2>/dev/null && pwd -P)" || return 1
    printf '%s%s\n' "${phys%/}" "$tail"
}

worktree_prune_under() {
    local repo="$1" base="$2" common admin gd
    [ -n "$repo" ] && [ -n "$base" ] || return 0
    case "$base" in /*) ;; *) base="$PWD/$base" ;; esac
    base="$(_wps_canon "${base%/}")" || return 0
    [ -n "$base" ] || return 0
    common="$(unset CDPATH; cd "$repo" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P)" || return 0
    for admin in "$common"/worktrees/*; do
        [ -f "$admin/gitdir" ] && [ ! -e "$admin/locked" ] || continue
        gd="$(cat "$admin/gitdir" 2>/dev/null)" && [ -n "$gd" ] && [ "${gd#*$'\n'}" = "$gd" ] || continue
        case "$gd" in /*) ;; *) gd="$admin/$gd" ;; esac
        gd="$(_wps_canon "$gd")" || continue
        case "$gd" in "$base"/*) ;; *) continue ;; esac
        [ -e "$gd" ] || rm -rf -- "$admin"
    done
    return 0
}
