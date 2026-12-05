#!/usr/bin/env bash
# path_forms <absolute-path> [<scratch-dir>]
#   Prints, one per line, spellings of <absolute-path> that name the same file:
#     a doubled slash         /a//b//c
#     a "." segment           /./a/./b/./c
#     a ".." detour           /a/b/../b/c      (left out when it would name another file: the last
#                                               directory segment is ".", "..", or a symlink whose
#                                               target is not in the same directory)
#   and, only with <scratch-dir> (it must exist; this function creates links in it):
#     the file through a symlink to its parent directory        <scratch>/pf.N/parent/c
#     the file through a symlink to its grandparent directory   <scratch>/pf.N/grand/b/c
#   Returns 1 (prints nothing) for a path that is not absolute or has no parent segment.
path_forms() {
    local p=$1 scratch=${2:-} dir base parent seg work n
    case "$p" in /*) ;; *) return 1 ;; esac
    dir=${p%/*}
    base=${p##*/}
    [ -n "$dir" ] && [ -n "$base" ] || return 1
    printf '%s\n' "$(printf '%s' "$p" | sed 's#/#//#g')"
    printf '%s\n' "$(printf '%s' "$p" | sed 's#/#/./#g')"
    seg=${dir##*/}
    parent=${dir%/*}
    case "$seg" in
        '' | . | ..) ;;
        *)
            if [ ! -e "$dir" ] || [ "$dir/../$seg" -ef "$dir" ]; then
                printf '%s/../%s/%s\n' "$dir" "$seg" "$base"
            fi
            ;;
    esac
    if [ -n "$scratch" ]; then
        n=0
        while ! mkdir "$scratch/pf.$n" 2>/dev/null; do
            [ -e "$scratch/pf.$n" ] || [ -L "$scratch/pf.$n" ] || return 1
            n=$((n + 1))
        done
        work="$scratch/pf.$n"
        ln -s "$dir" "$work/parent" || return 1
        printf '%s/parent/%s\n' "$work" "$base"
        if [ -n "$seg" ]; then
            ln -s "${parent:-/}" "$work/grand" || return 1
            printf '%s/grand/%s/%s\n' "$work" "$seg" "$base"
        fi
    fi
    return 0
}
