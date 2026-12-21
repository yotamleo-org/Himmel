#!/usr/bin/env bash
# standalone-cli: operator — locked, size-bounded line append by hand; test-log-append-parity.sh holds it byte-identical with log-append.mjs and log_append.py
set -u
LC_ALL=C
export LC_ALL

usage() {
    echo "usage: log-append.sh [--max-bytes N] [--] FILE LINE" >&2
    echo "  append LINE to FILE under FILE.lock; past N bytes FILE rotates to FILE.1 (N=0: never)" >&2
    echo "  exit 0 ok, 2 refused (symlink or not a regular file), 64 usage, 1 failure" >&2
    exit 64
}
refuse() { echo "log-append: refusing $1 (symlink or not a regular file)" >&2; exit 2; }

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
    (umask 077; mkdir -p -- "$dir") 2>/dev/null || [ -d "$dir" ] || { echo "log-append: cannot create $dir" >&2; exit 1; }
fi

lock="$file.lock"
rot="$file.1"
mine=0
# shellcheck disable=SC2329
release() { [ "$mine" -eq 1 ] && rm -rf -- "$lock"; }
trap release EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

deadline=$((SECONDS + 30))
nopid=0
errs=0
while ! mkerr=$( (umask 077; mkdir -- "$lock") 2>&1 ); do
    if [ -L "$lock" ] || { [ -e "$lock" ] && [ ! -d "$lock" ]; }; then refuse "$lock"; fi
    if [ ! -e "$lock" ]; then
        case "$mkerr" in
            *'File exists'*) ;;
            *)
                errs=$((errs + 1))
                [ "$errs" -le 5 ] || { echo "log-append: cannot create lock $lock" >&2; exit 1; }
                ;;
        esac
    else
        owner=''
        [ -r "$lock/pid" ] && owner=$(cat -- "$lock/pid" 2>/dev/null)
        stale=0
        case "$owner" in
            ''|*[!0-9]*) nopid=$((nopid + 1)); [ "$nopid" -gt 150 ] && stale=1 ;;
            *) kill -0 "$owner" 2>/dev/null || stale=1 ;;
        esac
        if [ "$stale" -eq 1 ]; then
            if mv -- "$lock" "$lock.dead.$$" 2>/dev/null; then
                rm -rf -- "$lock.dead.$$"
                nopid=0
                continue
            fi
            nopid=0
        fi
    fi
    [ "$SECONDS" -lt "$deadline" ] || { echo "log-append: timed out on lock $lock" >&2; exit 1; }
    sleep 0.02
done
mine=1
printf '%s\n' "$$" > "$lock/pid" || exit 1

for p in "$file" "$rot"; do
    if [ -L "$p" ] || { [ -e "$p" ] && [ ! -f "$p" ]; }; then refuse "$p"; fi
done

size=0
if [ "$max" -gt 0 ] && [ -f "$file" ]; then
    size=$(stat -c %s -- "$file" 2>/dev/null || stat -f %z -- "$file" 2>/dev/null) || { echo "log-append: cannot stat $file" >&2; exit 1; }
fi
size=$((10#$size))
need=$(( ${#line} + 1 ))
if [ "$max" -gt 0 ] && [ "$size" -gt 0 ] && [ $((size + need)) -gt "$max" ]; then
    mv -f -- "$file" "$rot" || exit 1
fi
(umask 077; printf '%s\n' "$line" >> "$file") || exit 1
exit 0
