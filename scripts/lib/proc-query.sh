#!/usr/bin/env bash

proc_has_procfs() { [ "${PROC_QUERY_PORTABLE:-0}" != 1 ] && [ "${HIMMEL_FORCE_DARWIN:-0}" != 1 ] && [ -d /proc/self ]; }

_proc_pid() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }

_proc_stat() { sed 's/.*) //' "/proc/$1/stat" 2>/dev/null; }

_proc_ps() { LC_ALL=C TZ=UTC ps -ww -o "$2=" -p "$1" 2>/dev/null; }

_proc_trim() {
    local v=$1
    v=${v#"${v%%[![:space:]]*}"}
    v=${v%"${v##*[![:space:]]}"}
    [ -n "$v" ] && printf '%s\n' "$v"
}

proc_ppid() {
    local v
    _proc_pid "$1" || return 1
    if proc_has_procfs; then v=$(_proc_stat "$1" | awk '{print $2}'); else v=$(_proc_ps "$1" ppid); fi
    _proc_trim "$v"
}

proc_start() {
    local v
    _proc_pid "$1" || return 1
    if proc_has_procfs; then
        v=$(_proc_stat "$1" | awk '$1 == "Z" {exit} {print $20}')
    else
        case "$(_proc_trim "$(_proc_ps "$1" state)")" in ''|Z*) return 1 ;; esac
        v=$(_proc_trim "$(_proc_ps "$1" lstart)") || return 1
        v=$(printf '%s' "$v" | tr -s ' ' '_')
    fi
    _proc_trim "$v"
}

proc_comm() {
    local v
    _proc_pid "$1" || return 1
    if proc_has_procfs; then
        v=$(cat "/proc/$1/comm" 2>/dev/null)
    else
        v=$(_proc_ps "$1" comm)
        v=${v##*/}
    fi
    _proc_trim "$v"
}

proc_cmdline() {
    local v
    _proc_pid "$1" || return 1
    if proc_has_procfs; then v=$(tr '\0' ' ' 2>/dev/null <"/proc/$1/cmdline"); else v=$(_proc_ps "$1" args); fi
    _proc_trim "$v"
}

proc_cwd() {
    local v
    _proc_pid "$1" || return 1
    if proc_has_procfs; then
        v=$(readlink "/proc/$1/cwd" 2>/dev/null)
    else
        v=$(lsof -a -d cwd -p "$1" -Fn 2>/dev/null | sed -n 's/^n//p')
    fi
    [ -n "$v" ] && printf '%s\n' "$v"
}

proc_uuid() {
    local u=""
    if [ -n "${PROC_QUERY_UUID_FILE:-}" ] || proc_has_procfs; then u=$(cat "${PROC_QUERY_UUID_FILE:-/proc/sys/kernel/random/uuid}" 2>/dev/null) || u=""; fi # read-sink-ok: test seam; the text is only used as a uuid, never run or sent anywhere
    [ -n "$u" ] || u=$(uuidgen 2>/dev/null) || return 1
    [ -n "$u" ] && printf '%s\n' "$u" | tr 'A-F' 'a-f'
}
