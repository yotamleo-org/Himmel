#!/usr/bin/env bash
# Sourced by hook test suites; defines path_forms and nothing else. bash 3.2 safe.
#
# path_forms <absolute-path> [<scratch-dir>]
#   Prints, one per line, spellings of <absolute-path> that name the same file:
#     a doubled slash         /a//b//c
#     a "." segment           /./a/./b/./c
#     a ".." detour           /a/b/../b/c      (parent segment walked out and back in)
#   and, only with <scratch-dir> (it must exist; this function creates links in it):
#     the file through a symlink to its parent directory        <scratch>/pf.N/parent/c
#     the file through a symlink to its grandparent directory   <scratch>/pf.N/grand/b/c
#   A file-path guard that compares the raw string, or only collapses some of these,
#   gives a different verdict on one of them than on the plain spelling.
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
    [ -n "$seg" ] && printf '%s/../%s/%s\n' "$dir" "$seg" "$base"
    if [ -n "$scratch" ]; then
        n=0
        while ! mkdir "$scratch/pf.$n" 2>/dev/null; do
            [ -e "$scratch/pf.$n" ] || return 1
            n=$((n + 1))
        done
        work="$scratch/pf.$n"
        ln -s "$dir" "$work/parent" || return 1
        printf '%s/parent/%s\n' "$work" "$base"
        if [ -n "$seg" ] && [ -n "$parent" ]; then
            ln -s "$parent" "$work/grand" || return 1
            printf '%s/grand/%s/%s\n' "$work" "$seg" "$base"
        fi
    fi
    return 0
}
