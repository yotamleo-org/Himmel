# shellcheck shell=bash

_wps_canon() (
    rest="${1#/}/" tail=""
    cd -P / || exit 1
    while [ -n "$rest" ]; do
        seg="${rest%%/*}" rest="${rest#*/}"
        [ -n "$seg" ] || continue
        if [ -n "$tail" ]; then
            case "$seg" in .|..) exit 1 ;; esac
            tail="$tail/$seg"
        elif [ -d "$seg" ]; then
            CDPATH='' cd -P -- "./$seg" 2>/dev/null || exit 1
        elif [ -L "$seg" ]; then
            exit 1
        else
            tail="/$seg"
        fi
    done
    case "$PWD$tail" in *$'\n'*) exit 1 ;; esac
    printf '%s%s\n' "${PWD%/}" "$tail"
)

worktree_prune_under() {
    local repo="$1" base="$2" common admin gd
    [ -n "$repo" ] && [ -n "$base" ] || return 0
    case "$base" in /*) ;; *) base="$PWD/$base" ;; esac
    case "$base" in *$'\n'*) return 1 ;; esac
    base="$(_wps_canon "${base%/}")" || return 0
    [ -n "$base" ] || return 0
    common="$(unset CDPATH; cd "$repo" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P)" || return 0
    [ -d "$common/worktrees" ] && [ ! -L "$common/worktrees" ] || return 0
    for admin in "$common"/worktrees/*; do
        [ -d "$admin" ] && [ ! -L "$admin" ] && [ -f "$admin/gitdir" ] && [ ! -L "$admin/gitdir" ] && [ ! -e "$admin/locked" ] || continue
        gd="$(cat "$admin/gitdir" 2>/dev/null)" && [ -n "$gd" ] && [ "${gd#*$'\n'}" = "$gd" ] || continue
        case "$gd" in /*) ;; *) gd="$admin/$gd" ;; esac
        [ "${gd: -5}" = /.git ] || continue
        gd="$(_wps_canon "$gd")" || continue
        [ "${gd: -5}" = /.git ] || continue
        [ "${gd:0:${#base}+1}" = "$base/" ] || continue
        [ -e "$gd" ] || [ -L "$gd" ] || rm -rf -- "$admin"
    done
    return 0
}
