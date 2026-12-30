#!/usr/bin/env bash
# himmel-tmp.sh - the disk-backed temp root that test runs and launched
# sessions use instead of /tmp, which is RAM-backed (tmpfs) on a station.
#
#   HIMMEL_TMP_ROOT    the root; default <passwd home>/himmel_tmp ($HOME when the
#                      passwd entry cannot be read), so a fixture HOME never moves it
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
#                              nearest existing ancestor; on macOS the mount
#                              table). A type that cannot be read (an error, or
#                              HIMMEL_TMP_FSTYPE_UNKNOWN=1, a seam that only
#                              refuses more) counts as RAM for any path
#   himmel_tmp_home_root       print <passwd home>/himmel_tmp, never moved by
#                              HIMMEL_TMP_ROOT or TMPDIR: the home of the
#                              machine-wide locks (locks/) every run must share
#   himmel_suite_lock_dir <key>
#                              print run-shell-tests' default lock dir for a
#                              scan key: <home root>/locks/himmel-shell-suite-<key>.lock
#   himmel_judge_scratch_root [uid]
#                              print <root>/claude-<uid>, where judge scratch dirs
#                              (judge-dir.sh's j<PR>[a-z]) live; non-zero when the
#                              root is refused or the uid is not a number
#   himmel_judge_scratch_legacy_root [uid]
#                              print /tmp/claude-<uid>, the old judge scratch root a
#                              judge started before the switch still holds; readers
#                              accept it, nothing creates a dir there
#   himmel_tmp_mkdir <label>   make <root>/<label>.XXXXXX (mode 700, the root
#                              made mode 700 when absent) and print it;
#                              non-zero, printing nothing, when it cannot
#
# Platform guard: bash 3.2+, mkdir and mktemp. Sourceable; no set -e.

_ht_dir="${BASH_SOURCE[0]%/*}"
if [ -r "$_ht_dir/own-tree.sh" ]; then
    # shellcheck source=scripts/lib/own-tree.sh
    . "$_ht_dir/own-tree.sh"
else
    own_tree_done() { rm -rf -- "$1"; }
fi
unset _ht_dir

himmel_tmp_home_root() {
    local home
    home="$(getent passwd "$(id -u 2>/dev/null)" 2>/dev/null | cut -d: -f6)" || home=""
    [ -n "$home" ] || home="$(dscl . -read "/Users/$(id -un 2>/dev/null)" NFSHomeDirectory 2>/dev/null | awk '{ print $2 }')" || home=""
    [ -n "$home" ] || home="${HOME:-}"
    [ -n "$home" ] || return 1
    printf '%s\n' "${home%/}/himmel_tmp"
}

himmel_tmp_system() {
    case "$1/" in
        /tmp/* | /var/tmp/* | /dev/shm/* | /private/tmp/* | /private/var/tmp/* | /var/folders/* | /private/var/folders/*) return 0 ;;
    esac
    return 1
}

himmel_suite_lock_dir() {
    local h
    h="$(himmel_tmp_home_root)" || return 1
    printf '%s\n' "$h/locks/himmel-shell-suite-$1.lock"
}

himmel_suite_host_lock() {
    local _line _h=""
    if _line=$(command -p getent passwd "${UID:-$(command -p id -u)}" 2>/dev/null); then
        IFS=: read -r _ _ _ _ _ _h _ <<< "$_line"
    elif _line=$(command -p dscl . -read "/Users/$(command -p id -un 2>/dev/null)" NFSHomeDirectory 2>/dev/null); then
        _h=${_line#NFSHomeDirectory:}
        _h=${_h#"${_h%%[![:space:]]*}"}
    fi
    [ -n "$_h" ] || return 1
    printf '%s\n' "${_h%/}/himmel_tmp/locks/himmel-shell-suite-host"
}

himmel_tmp_root() {
    local root="${HIMMEL_TMP_ROOT:-}" probe rest="" real
    if [ -z "$root" ]; then
        root="$(himmel_tmp_home_root)" || return 1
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
    local probe="$1" t="" mp
    case "$1" in /dev/shm|/dev/shm/*) return 0 ;; esac
    while [ ! -e "$probe" ]; do
        probe="${probe%/*}"
        [ -n "$probe" ] || probe=/
    done
    t="$(stat -f -c %T "$probe" 2>/dev/null)" || t=""
    if [ -z "$t" ] && [ "$(uname -s 2>/dev/null)" = Darwin ]; then
        mp="$(df -P "$probe" 2>/dev/null | awk 'NR == 2 { print $NF }')"
        [ -z "$mp" ] || t="$(mount 2>/dev/null | awk -v m="$mp" '$3 == m { sub(/^\(/, "", $4); sub(/,$/, "", $4); print $4; exit }')"
    fi
    [ "${HIMMEL_TMP_FSTYPE_UNKNOWN:-}" != 1 ] || t=""
    case "$t" in tmpfs|ramfs|'') return 0 ;; esac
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
    if [ "${2:-}" = tree ] && command -v own_tree_swap >/dev/null 2>&1; then
        own_tree_swap "$dir" || return 1
    fi
    printf '%s\n' "$dir"
}

himmel_judge_scratch_root() {
    local uid="${1:-}" root
    [ -n "$uid" ] || uid="$(id -u 2>/dev/null)" || return 1
    case "$uid" in ''|*[!0-9]*) return 1 ;; esac
    root="$(himmel_tmp_root)" || return 1
    printf '%s\n' "$root/claude-$uid"
}

himmel_judge_scratch_legacy_root() {
    local uid="${1:-}"
    [ -n "$uid" ] || uid="$(id -u 2>/dev/null)" || return 1
    case "$uid" in ''|*[!0-9]*) return 1 ;; esac
    printf '%s\n' "/tmp/claude-$uid"
}
