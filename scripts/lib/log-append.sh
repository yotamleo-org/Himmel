#!/usr/bin/env bash
# standalone-cli: operator — locked, size-bounded line append by hand; test-log-append-parity.sh holds it byte-identical with log-append.mjs and log_append.py
set -u
LC_ALL=C
export LC_ALL
trap '' XFSZ 2>/dev/null

usage() {
    echo "usage: log-append.sh [--max-bytes N] [--] FILE LINE" >&2
    echo "  append LINE to FILE under FILE.lock; past N bytes FILE rotates to FILE.1 (N=0: never)" >&2
    echo "  exit 0 ok, 2 refused (symlink or not a regular file), 64 usage, 1 failure" >&2
    exit 64
}
refuse() { echo "log-append: refusing $1 (symlink or not a regular file)" >&2; exit 2; }
fail() { echo "log-append: $1" >&2; exit 1; }

max=0
while [ $# -gt 0 ]; do
    case "$1" in
        --max-bytes) [ $# -ge 2 ] || usage; max=$2; shift 2 ;;
        --max-bytes=*) max=${1#--max-bytes=}; shift ;;
        --) shift; break ;;
        -?*) usage ;;
        *) break ;;
    esac
done
[ $# -eq 2 ] || usage
file=$1
line=$2
[ -n "$file" ] || usage
case "$max" in ''|*[!0-9]*) usage ;; esac
[ "${#max}" -le 15 ] || usage
max=$((10#$max))
case "$line" in *$'\n'*) usage ;; esac

dir=$(dirname -- "$file")
if [ ! -d "$dir" ]; then
    (umask 077; mkdir -p -- "$dir") 2>/dev/null || [ -d "$dir" ] || fail "cannot create $dir"
fi

lock="$file.lock"
rot="$file.1"
tmp=''
bak="$file.bak.$$"
ready="$lock/r.$$"
mine=0
child=''
# shellcheck disable=SC2329
release() {
    if [ -n "$child" ]; then
        kill "$child" 2>/dev/null
        wait "$child" 2>/dev/null
    fi
    [ -z "$tmp" ] || rm -f -- "$tmp" 2>/dev/null
    if [ "$mine" -eq 1 ]; then
        rm -f -- "$ready" 2>/dev/null
        rm -f -- "$lock/p.$$" 2>/dev/null
        rmdir -- "$lock" 2>/dev/null
    fi
}
trap release EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

alive() {
    local e
    e=$(kill -0 "$1" 2>&1) && return 0
    case "$e" in *ermitted*|*EPERM*) return 0 ;; esac
    return 1
}

deadline=$((SECONDS + 30))
nopid=0
stale=0
errs=0
while :; do
    [ "$SECONDS" -lt "$deadline" ] || fail "timed out on lock $lock"
    if mkerr=$( (umask 077; mkdir -- "$lock") 2>&1 ); then
        if (set -C; umask 077; printf '%s\n' "$$" > "$lock/p.$$") 2>/dev/null; then
            mine=1
            set -- "$lock"/p.*
            [ $# -eq 1 ] && break
            mine=0
            rm -f -- "$lock/p.$$"
        else
            rm -f -- "$lock/p.$$" 2>/dev/null
            rmdir -- "$lock" 2>/dev/null
        fi
        sleep 0.02
        continue
    fi
    if [ -L "$lock" ] || { [ -e "$lock" ] && [ ! -d "$lock" ]; }; then refuse "$lock"; fi
    if [ ! -e "$lock" ]; then
        case "$mkerr" in
            *'File exists'*) ;;
            *)
                errs=$((errs + 1))
                [ "$errs" -le 5 ] || fail "cannot create lock $lock"
                ;;
        esac
    else
        owner=''
        for f in "$lock"/p.*; do
            [ -e "$f" ] || continue
            case "${f##*/p.}" in
                ''|*[!0-9]*) ;;
                *) owner=${f##*/p.}; break ;;
            esac
        done
        if [ -z "$owner" ]; then
            nopid=$((nopid + 1))
            if [ "$nopid" -gt 150 ]; then
                nopid=0
                if ! rmdir -- "$lock" 2>/dev/null; then
                    live=0
                    for f in "$lock"/p.*; do
                        case "${f##*/p.}" in ''|*[!0-9]*) ;; *) [ -e "$f" ] && live=1 ;; esac
                    done
                    if [ "$live" -eq 0 ]; then
                        stale=$((stale + 1))
                        mv -- "$lock" "$lock.stale.$$.$stale" 2>/dev/null
                    fi
                fi
                continue
            fi
        else
            nopid=0
            if ! alive "$owner"; then
                rm -- "$lock/p.$owner" 2>/dev/null && rmdir -- "$lock" 2>/dev/null
                continue
            fi
        fi
    fi
    sleep 0.02
done

still_locked() { [ -f "$lock/p.$$" ] || fail "lost lock $lock"; }

append_through_one_fd() {
    local t=$1 pid i rc
    (
        umask 077
        exec 9>>"$t" || exit 1
        : > "$ready" || exit 1
        [ ! -L "$t" ] && [ -f /dev/fd/9 ] || exit 2
        [ "$(stat -c %i -- "$t" 2>/dev/null || stat -f %i -- "$t" 2>/dev/null)" = "$(stat -L -c %i -- /dev/fd/9 2>/dev/null || stat -L -f %i -- /dev/fd/9 2>/dev/null)" ] || exit 2
        printf '%s\n' "$line" >&9
    ) &
    pid=$!
    child=$pid
    i=0
    while [ ! -e "$ready" ] && kill -0 "$pid" 2>/dev/null; do
        i=$((i + 1))
        if [ "$i" -gt 300 ]; then
            kill "$pid" 2>/dev/null
            wait "$pid" 2>/dev/null
            refuse "$t"
        fi
        sleep 0.01
    done
    wait "$pid"
    rc=$?
    child=''
    rm -f -- "$ready" 2>/dev/null
    case "$rc" in
        0) ;;
        2) refuse "$t" ;;
        *) fail "cannot append to $t" ;;
    esac
}

link_into_place() {
    if ! ln -- "$1" "$file" 2>/dev/null; then
        [ ! -e "$file" ] && [ ! -L "$file" ] || return 1
        mv -- "$1" "$file" 2>/dev/null || return 1
    fi
    [ -f "$file" ] && [ ! -L "$file" ] && return 0
    rm -f -- "$file/${1##*/}" 2>/dev/null
    return 1
}

still_locked
for p in "$file" "$rot"; do
    if [ -L "$p" ] || { [ -e "$p" ] && [ ! -f "$p" ]; }; then refuse "$p"; fi
done

size=0
if [ "$max" -gt 0 ] && [ -f "$file" ]; then
    size=$(stat -c %s -- "$file" 2>/dev/null || stat -f %z -- "$file" 2>/dev/null) || fail "cannot stat $file"
fi
size=$((10#$size))
need=$(( ${#line} + 1 ))
if [ "$max" -gt 0 ] && [ "$size" -gt 0 ] && [ $((size + need)) -gt "$max" ]; then
    case "$file" in -*) stage=./$file.new.XXXXXX ;; *) stage=$file.new.XXXXXX ;; esac
    tmp=$(mktemp "$stage") || fail "cannot stage $file"
    append_through_one_fd "$tmp"
    still_locked
    kept=0
    if [ -e "$rot" ]; then
        ln -- "$rot" "$bak" 2>/dev/null || mv -- "$rot" "$bak" 2>/dev/null || fail "cannot keep the archive $rot"
        kept=1
    fi
    if ! mv -f -- "$file" "$rot"; then
        [ "$kept" -eq 0 ] || [ -e "$rot" ] || mv -f -- "$bak" "$rot"
        rm -f -- "$bak"
        fail "cannot rotate $file"
    fi
    if ! link_into_place "$tmp"; then
        if link_into_place "$rot"; then
            if [ "$kept" -eq 1 ]; then mv -f -- "$bak" "$rot"; else rm -f -- "$rot"; fi
        fi
        fail "cannot replace $file"
    fi
    rm -f -- "$tmp" "$bak"
    exit 0
fi
append_through_one_fd "$file"
exit 0
