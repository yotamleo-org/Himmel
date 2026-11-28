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
#                              . or .. or // component, is / itself, or lies
#                              under /tmp, /var/tmp or /dev/shm
#   himmel_tmp_mkdir <label>   make <root>/<label>.XXXXXX (mode 700, the root
#                              made mode 700 when absent) and print it;
#                              non-zero, printing nothing, when it cannot
#
# Platform guard: bash 3.2+, mkdir and mktemp. Sourceable; no set -e.

himmel_tmp_root() {
    local root="${HIMMEL_TMP_ROOT:-}"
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
        /tmp|/tmp/*|/var/tmp|/var/tmp/*|/dev/shm|/dev/shm/*) return 1 ;;
    esac
    root="${root%/}"
    [ -n "$root" ] || return 1
    printf '%s\n' "$root"
}

himmel_tmp_mkdir() {
    local root dir
    case "${1:-}" in
        ''|*[!A-Za-z0-9_-]*) return 1 ;;
    esac
    root="$(himmel_tmp_root)" || return 1
    if [ ! -d "$root" ]; then
        (umask 077 && mkdir -p "$root") 2>/dev/null || return 1
    fi
    dir="$(mktemp -d "$root/$1.XXXXXX" 2>/dev/null)" || return 1 # prim-ok: the dir must sit under the disk temp root, which tmpdir (TMPDIR) does not choose
    printf '%s\n' "$dir"
}
