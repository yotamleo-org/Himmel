# shellcheck shell=bash

_wps_canon() (
    rest="${1#/}/" tail=""
    cd -P -- / || exit 1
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
    printf '%s%s\nx' "${PWD%/}" "$tail"
)

worktree_prune_under() {
    local repo="$1" base="$2" common admin gd gdir raw nonul
    [ -n "$repo" ] && [ -n "$base" ] || return 0
    case "$base" in *$'\n'*) return 1 ;; esac
    if [ "${base:0:1}" != / ] || [ "${repo:0:1}" != / ]; then
        gdir="$(env pwd -P || exit 1; printf x)" || return 0
        gdir="${gdir%$'\n'x}"
        case "$gdir" in *$'\n'*) return 1 ;; esac
        [ "${base:0:1}" = / ] || base="$gdir/$base"
        [ "${repo:0:1}" = / ] || repo="$gdir/$repo"
    fi
    base="$(_wps_canon "${base%/}")" || return 0
    base="${base%$'\n'x}"
    [ -n "$base" ] || return 0
    gdir="$(unset CDPATH GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_OBJECT_DIRECTORY GIT_DIR GIT_WORK_TREE GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_INDEX_FILE GIT_NO_REPLACE_OBJECTS GIT_REPLACE_REF_BASE GIT_PREFIX GIT_SHALLOW_FILE GIT_COMMON_DIR GIT_CEILING_DIRECTORIES GIT_NAMESPACE GIT_SUPER_PREFIX; cd -P -- "$repo" 2>/dev/null && git rev-parse --git-common-dir 2>/dev/null || exit 1; printf x)" || return 0
    gdir="${gdir%$'\n'x}"
    case "$gdir" in *$'\n'*) return 1 ;; esac
    case "$gdir" in /*) ;; *) gdir="./$gdir" ;; esac
    common="$(unset CDPATH; cd -P -- "$repo" 2>/dev/null && cd -P -- "$gdir" 2>/dev/null && pwd -P || exit 1; printf x)" || return 0
    common="${common%$'\n'x}"
    case "$common" in *$'\n'*) return 1 ;; esac
    [ -d "$common/worktrees" ] && [ ! -L "$common/worktrees" ] || return 0
    for admin in "$common"/worktrees/*; do
        [ -d "$admin" ] && [ ! -L "$admin" ] && [ -f "$admin/gitdir" ] && [ ! -L "$admin/gitdir" ] && [ ! -e "$admin/locked" ] || continue
        raw="$(wc -c < "$admin/gitdir" 2>/dev/null)" && nonul="$(LC_ALL=C tr -d '\0' < "$admin/gitdir" 2>/dev/null | wc -c)" && [ "${raw// /}" = "${nonul// /}" ] || continue
        gd="$(cat "$admin/gitdir" 2>/dev/null || exit 1; printf x)" || continue
        gd="${gd%x}"
        gd="${gd%$'\n'}"
        [ -n "$gd" ] && [ "${gd#*$'\n'}" = "$gd" ] || continue
        case "$gd" in /*) ;; *) gd="$admin/$gd" ;; esac
        [ "${gd: -5}" = /.git ] || continue
        gd="$(_wps_canon "$gd")" || continue
        gd="${gd%$'\n'x}"
        [ "${gd: -5}" = /.git ] || continue
        [ "${gd:0:${#base}+1}" = "$base/" ] || continue
        [ -e "$gd" ] || [ -L "$gd" ] || rm -rf -- "$admin"
    done
    return 0
}
