#!/usr/bin/env bash
# himmel-tmp.sh - the disk-backed temp root that test runs and launched
# sessions use instead of /tmp, which is RAM-backed (tmpfs) on a station.
#
#   HIMMEL_TMP_ROOT    the root; default $HOME/himmel_tmp
#
# Functions:
#   himmel_tmp_root            print the root; non-zero when it is not an
#                              absolute path of plain characters (launchers
#                              splice it into an env line unquoted), holds a
#                              . or .. or // component, or resolves (through
#                              its nearest existing ancestor) to / or into a
#                              known RAM temp dir (himmel_tmp_ram)
#   himmel_tmp_ram <path>      0 when <path> is RAM-backed: under /dev/shm, or
#                              on a tmpfs/ramfs filesystem (stat -f of its
#                              nearest existing ancestor). When the type cannot
#                              be read (no GNU stat -f, an error, or
#                              HIMMEL_TMP_FSTYPE_UNKNOWN=1, a seam that only
#                              refuses more), /tmp and /var/tmp count as RAM
#   himmel_tmp_mkdir <label>   make <root>/<label>.XXXXXX (mode 700, the root
#                              made mode 700 when absent) and print it;
#                              non-zero, printing nothing, when it cannot
#
# Platform guard: bash 3.2+, mkdir and mktemp. Sourceable; no set -e.

himmel_tmp_root() {
    local root="${HIMMEL_TMP_ROOT:-}" probe rest="" real
    if [ -z "$root" ]; then
        [ -n "${HOME:-}" ] || return 1
        root="$HOME/himmel_tmp"
    fi
    case "$root" in
        /*) ;;
        *) return 1 ;;
    esac
    case "$root" in
        *[!A-Za-z0-9._/+-]*|*//*|*/./*|*/../*|*/.|*/..) return 1 ;;
    esac
    root="${root%/}"
    [ -n "$root" ] || return 1
    himmel_tmp_ram "$root" && return 1
    probe="$root"
    while [ ! -d "$probe" ]; do
        rest="/${probe##*/}$rest"
        probe="${probe%/*}"
        [ -n "$probe" ] || probe=/
    done
    real="$(cd "$probe" 2>/dev/null && pwd -P)" || return 1
    real="${real%/}$rest"
    [ -n "$real" ] || return 1
    himmel_tmp_ram "$real" && return 1
    printf '%s\n' "$root"
}

himmel_tmp_ram() {
    local probe="$1" t=""
    case "$1" in /dev/shm|/dev/shm/*) return 0 ;; esac
    while [ ! -e "$probe" ]; do
        probe="${probe%/*}"
        [ -n "$probe" ] || probe=/
    done
    if [ "${HIMMEL_TMP_FSTYPE_UNKNOWN:-}" != 1 ]; then
        t="$(stat -f -c %T "$probe" 2>/dev/null)" || t=""
    fi
    case "$t" in
        tmpfs|ramfs) return 0 ;;
        '') case "$1" in /tmp|/tmp/*|/private/tmp|/private/tmp/*|/var/tmp|/var/tmp/*|/private/var/tmp|/private/var/tmp/*) return 0 ;; esac ;;
    esac
    return 1
}

himmel_tmp_mkdir() {
    local root dir real
    case "${1:-}" in
        ''|*[!A-Za-z0-9_-]*) return 1 ;;
    esac
    root="$(himmel_tmp_root)" || return 1
    if [ ! -d "$root" ]; then
        (umask 077 && mkdir -p "$root") 2>/dev/null || return 1
    fi
    real="$(cd "$root" 2>/dev/null && pwd -P)" || return 1
    himmel_tmp_ram "$real" && return 1
    dir="$(mktemp -d "$root/$1.XXXXXX" 2>/dev/null)" || return 1 # prim-ok: the dir must sit under the disk temp root, which tmpdir (TMPDIR) does not choose
    printf '%s\n' "$dir"
}
