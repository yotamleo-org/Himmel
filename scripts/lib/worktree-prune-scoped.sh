# shellcheck shell=bash

_wps_canon() (
    local _wps_rest _wps_tail _wps_seg 2>/dev/null || exit 1
    _wps_rest="${1#/}/" _wps_tail="" 2>/dev/null || exit 1
    cd -P -- / || exit 1
    while [ -n "$_wps_rest" ]; do
        _wps_seg="${_wps_rest%%/*}" _wps_rest="${_wps_rest#*/}"
        [ -n "$_wps_seg" ] || continue
        if [ -n "$_wps_tail" ]; then
            case "$_wps_seg" in .|..) exit 1 ;; esac
            _wps_tail="$_wps_tail/$_wps_seg"
        elif [ -d "$_wps_seg" ]; then
            CDPATH='' cd -P -- "./$_wps_seg" 2>/dev/null || exit 1
        elif [ -L "$_wps_seg" ]; then
            exit 1
        else
            _wps_tail="/$_wps_seg"
        fi
    done
    case "$PWD$_wps_tail" in *$'\n'*) exit 1 ;; esac
    printf '%s%s\nx' "${PWD%/}" "$_wps_tail"
)

worktree_prune_under() {
    local _wps_repo _wps_base _wps_common _wps_admin _wps_gd _wps_gdir _wps_raw _wps_nonul 2>/dev/null || return 1
    _wps_repo="$1" _wps_base="$2" 2>/dev/null || return 1
    [ "${_wps_repo-}" = "$1" ] && [ "${_wps_base-}" = "$2" ] || return 1
    [ -n "$_wps_repo" ] && [ -n "$_wps_base" ] || return 0
    case "$_wps_base" in *$'\n'*) return 1 ;; esac
    if [ "${_wps_base:0:1}" != / ] || [ "${_wps_repo:0:1}" != / ]; then
        _wps_gdir="$(env pwd -P || exit 1; printf x)" || return 0
        _wps_gdir="${_wps_gdir%$'\n'x}"
        case "$_wps_gdir" in *$'\n'*) return 1 ;; esac
        [ "${_wps_base:0:1}" = / ] || _wps_base="$_wps_gdir/$_wps_base"
        [ "${_wps_repo:0:1}" = / ] || _wps_repo="$_wps_gdir/$_wps_repo"
    fi
    _wps_base="$(_wps_canon "${_wps_base%/}")" || return 0
    _wps_base="${_wps_base%$'\n'x}"
    [ -n "$_wps_base" ] || return 0
    _wps_gdir="$(unset CDPATH 2>/dev/null || exit 1; cd -P -- "$_wps_repo" 2>/dev/null && env -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_CONFIG -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT -u GIT_OBJECT_DIRECTORY -u GIT_DIR -u GIT_WORK_TREE -u GIT_IMPLICIT_WORK_TREE -u GIT_GRAFT_FILE -u GIT_INDEX_FILE -u GIT_NO_REPLACE_OBJECTS -u GIT_REPLACE_REF_BASE -u GIT_PREFIX -u GIT_SHALLOW_FILE -u GIT_COMMON_DIR -u GIT_CEILING_DIRECTORIES -u GIT_NAMESPACE -u GIT_SUPER_PREFIX git rev-parse --git-common-dir 2>/dev/null || exit 1; printf x)" || return 0
    _wps_gdir="${_wps_gdir%$'\n'x}"
    case "$_wps_gdir" in *$'\n'*) return 1 ;; esac
    case "$_wps_gdir" in /*) ;; *) _wps_gdir="./$_wps_gdir" ;; esac
    _wps_common="$(unset CDPATH 2>/dev/null || exit 1; cd -P -- "$_wps_repo" 2>/dev/null && cd -P -- "$_wps_gdir" 2>/dev/null && pwd -P || exit 1; printf x)" || return 0
    _wps_common="${_wps_common%$'\n'x}"
    case "$_wps_common" in *$'\n'*) return 1 ;; esac
    [ -d "$_wps_common/worktrees" ] && [ ! -L "$_wps_common/worktrees" ] || return 0
    for _wps_admin in "$_wps_common"/worktrees/*; do
        [ -d "$_wps_admin" ] && [ ! -L "$_wps_admin" ] && [ -f "$_wps_admin/gitdir" ] && [ ! -L "$_wps_admin/gitdir" ] && [ ! -e "$_wps_admin/locked" ] || continue
        _wps_raw="$(wc -c < "$_wps_admin/gitdir" 2>/dev/null)" && _wps_nonul="$(LC_ALL=C tr -d '\0' < "$_wps_admin/gitdir" 2>/dev/null | wc -c)" && [ "${_wps_raw// /}" = "${_wps_nonul// /}" ] || continue
        _wps_gd="$(cat "$_wps_admin/gitdir" 2>/dev/null || exit 1; printf x)" || continue
        _wps_gd="${_wps_gd%x}"
        _wps_gd="${_wps_gd%$'\n'}"
        [ -n "$_wps_gd" ] && [ "${_wps_gd#*$'\n'}" = "$_wps_gd" ] || continue
        case "$_wps_gd" in /*) ;; *) _wps_gd="$_wps_admin/$_wps_gd" ;; esac
        [ "${_wps_gd: -5}" = /.git ] || continue
        _wps_gd="$(_wps_canon "$_wps_gd")" || continue
        _wps_gd="${_wps_gd%$'\n'x}"
        [ "${_wps_gd: -5}" = /.git ] || continue
        [ "${_wps_gd:0:${#_wps_base}+1}" = "$_wps_base/" ] || continue
        [ -e "$_wps_gd" ] || [ -L "$_wps_gd" ] || rm -rf -- "$_wps_admin"
    done
    return 0
}
