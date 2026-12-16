# shellcheck shell=bash

worktree_prune_under() {
    [ "$#" -ge 2 ] && [ -n "${1-}" ] && [ -n "${2-}" ] || return 0
    set -- "$1" "$2" /bin/bash
    case "${BASH:-}" in /*) [ -x "$BASH" ] && set -- "$1" "$2" "$BASH" ;; esac
    [ -x "$3" ] || return 0
    /usr/bin/env -i PATH="${PATH:-/usr/bin:/bin}" LC_ALL=C "$3" --noprofile --norc -s -- "$1" "$2" <<'__WPS_EOF__'
left="$PATH:" PATH=""
while [ -n "$left" ]; do
    dir="${left%%:*}" left="${left#*:}"
    case "$dir" in /*) PATH="${PATH:+$PATH:}$dir" ;; esac
done
[ -n "$PATH" ] || PATH=/usr/bin:/bin
export PATH
canon() (
    rest="${1#/}/" tail=""
    cd -P -- / || exit 1
    while [ -n "$rest" ]; do
        seg="${rest%%/*}" rest="${rest#*/}"
        [ -n "$seg" ] || continue
        [ "${#seg}" -le 255 ] || exit 1
        if [ -n "$tail" ]; then
            case "$seg" in .|..) exit 1 ;; esac
            tail="$tail/$seg"
        elif [ -d "$seg" ]; then
            cd -P -- "./$seg" 2>/dev/null || exit 1
        elif [ -L "$seg" ]; then
            exit 1
        else
            tail="/$seg"
        fi
    done
    case "$PWD$tail" in *$'\n'*) exit 1 ;; esac
    rest="${PWD#/}$tail/"
    while [ -n "$rest" ]; do seg="${rest%%/*}" rest="${rest#*/}"; [ "${#seg}" -le 255 ] || exit 1; done
    printf '%s%s\nx' "${PWD%/}" "$tail"
)

repo="$1" base="$2"
case "$base" in *$'\n'*) exit 1 ;; esac
if [ "${base:0:1}" != / ] || [ "${repo:0:1}" != / ]; then
    cwd="$(env pwd -P || exit 1; printf x)" || exit 0
    cwd="${cwd%$'\n'x}"
    case "$cwd" in *$'\n'*) exit 1 ;; esac
    [ "${base:0:1}" = / ] || base="$cwd/$base"
    [ "${repo:0:1}" = / ] || repo="$cwd/$repo"
fi
base="$(canon "${base%/}")" || exit 0
base="${base%$'\n'x}"
[ -n "$base" ] || exit 0
gdir="$(cd -P -- "$repo" 2>/dev/null && [ -e .git ] && git --git-dir=.git rev-parse --git-common-dir 2>/dev/null || exit 1; printf x)" || exit 0
gdir="${gdir%$'\n'x}"
case "$gdir" in *$'\n'*) exit 1 ;; esac
case "$gdir" in /*) ;; *) gdir="./$gdir" ;; esac
common="$(cd -P -- "$repo" 2>/dev/null && cd -P -- "$gdir" 2>/dev/null && pwd -P || exit 1; printf x)" || exit 0
common="${common%$'\n'x}"
case "$common" in *$'\n'*) exit 1 ;; esac
[ -d "$common/worktrees" ] && [ ! -L "$common/worktrees" ] || exit 0
for admin in "$common"/worktrees/*; do
    [ -d "$admin" ] && [ ! -L "$admin" ] && [ -f "$admin/gitdir" ] && [ ! -L "$admin/gitdir" ] && [ ! -e "$admin/locked" ] || continue
    raw="$(wc -c < "$admin/gitdir" 2>/dev/null)" && nonul="$(tr -d '\0' < "$admin/gitdir" 2>/dev/null | wc -c)" && [ "${raw// /}" = "${nonul// /}" ] || continue
    gd="$(cat "$admin/gitdir" 2>/dev/null || exit 1; printf x)" || continue
    gd="${gd%x}"
    gd="${gd%$'\n'}"
    [ -n "$gd" ] && [ "${gd#*$'\n'}" = "$gd" ] || continue
    case "$gd" in /*) ;; *) gd="$admin/$gd" ;; esac
    [ "${gd: -5}" = /.git ] || continue
    orig_gd="$gd"
    [ "${#orig_gd}" -lt 1024 ] || continue
    gd="$(canon "$gd")" || continue
    gd="${gd%$'\n'x}"
    [ "${gd: -5}" = /.git ] || continue
    [ "${gd:0:${#base}+1}" = "$base/" ] || continue
    [ ! -e "$orig_gd" ] && [ ! -L "$orig_gd" ] && [ "${#gd}" -lt 1024 ] || continue
    [ -e "$gd" ] || [ -L "$gd" ] || rm -rf -- "$admin"
done
exit 0
__WPS_EOF__
}
