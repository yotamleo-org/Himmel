#!/usr/bin/env bash
# gc-launch-profiles.sh - remove stale generated settings dirs a live process, cron, at job or T3 settings file no longer names.
# Usage: gc-launch-profiles.sh [--dry-run] [--days N] [--auto]   (rc 0 ok, 1 a removal failed, 2 usage, 3 a reference source or the index was unreadable)
# Env: HIMMEL_PROFILE_SETTINGS_DIR, HIMMEL_PROFILE_GC_DAYS (14), HIMMEL_PROFILE_GC_REF_FILES (colon list; default the T3 settings.json)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
DRY=0
AUTO=0
DAYS="${HIMMEL_PROFILE_GC_DAYS:-14}"
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY=1 ;;
        --auto) AUTO=1 ;;
        --days) shift; DAYS="${1:-}" ;;
        *) echo "gc-launch-profiles: unknown argument '$1'" >&2; exit 2 ;;
    esac
    shift
done
case "$DAYS" in ''|*[!0-9]*) echo "gc-launch-profiles: --days wants a whole number (got '$DAYS')" >&2; exit 2 ;; esac
BASE="${HIMMEL_PROFILE_SETTINGS_DIR:-${HOME:-}/.himmel/launch-profiles}"
case "$BASE" in ''|/|*/..|*/../*|./*|../*) echo "gc-launch-profiles: unusable base dir '$BASE'" >&2; exit 2 ;; esac
[ -d "$BASE" ] && [ ! -L "$BASE" ] || exit 0

if [ "$AUTO" = 1 ]; then
    if [ -n "$(find "$BASE/.gc-stamp" -maxdepth 0 -mtime -1 2>/dev/null)" ]; then exit 0; fi
    [ "$DRY" = 1 ] || : > "$BASE/.gc-stamp" 2>/dev/null || exit 0
fi

[ -r "$HERE/../lib/prim.sh" ] || { echo "gc-launch-profiles: scripts/lib/prim.sh unreadable" >&2; exit 2; }
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
if [ -z "${TMPDIR:-}" ]; then TMPDIR="${HOME:-.}/himmel_tmp"; export TMPDIR; fi
mkdir -p "$TMPDIR" 2>/dev/null
WORK="$(tmpdir)" && [ -d "$WORK" ] || { echo "gc-launch-profiles: no scratch dir" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT
REFS="$WORK/refs"
: > "$REFS"

if [ -d /proc/self ]; then
    for c in /proc/[0-9]*/cmdline; do
        [ -r "$c" ] && tr '\0' ' ' < "$c" >> "$REFS" 2>/dev/null
        printf '\n' >> "$REFS"
    done
else
    ps -axww -o command= >> "$REFS" 2>/dev/null || { echo "gc-launch-profiles: cannot list processes" >&2; exit 3; }
fi

if command -v crontab >/dev/null 2>&1; then
    if ! crontab -l >> "$REFS" 2>"$WORK/cron.err"; then
        grep -qi 'no crontab' "$WORK/cron.err" || { echo "gc-launch-profiles: crontab unreadable" >&2; exit 3; }
    fi
fi
if command -v atq >/dev/null 2>&1 && command -v at >/dev/null 2>&1; then
    atq > "$WORK/atq" 2>/dev/null || { echo "gc-launch-profiles: atq unreadable" >&2; exit 3; }
    while read -r job _; do
        case "$job" in ''|*[!0-9]*) continue ;; esac
        at -c "$job" >> "$REFS" 2>/dev/null || { echo "gc-launch-profiles: at job $job unreadable" >&2; exit 3; }
    done < "$WORK/atq"
fi

REF_FILES="${HIMMEL_PROFILE_GC_REF_FILES-${T3CODE_HOME:-${HOME:-}/.t3}/userdata/settings.json}"
OLDIFS="$IFS"; IFS=:
for f in $REF_FILES; do
    IFS="$OLDIFS"
    [ -n "$f" ] || continue
    [ -e "$f" ] || continue
    cat "$f" >> "$REFS" 2>/dev/null || { echo "gc-launch-profiles: reference file $f unreadable" >&2; exit 3; }
    printf '\n' >> "$REFS"
done
IFS="$OLDIFS"

grep -oE '/(mcp-)?[0-9a-f]{12}/' "$REFS" > "$WORK/live.raw" 2>/dev/null
[ $? -le 1 ] || { echo "gc-launch-profiles: cannot index the live references" >&2; exit 3; }
sort -u "$WORK/live.raw" > "$WORK/live" || { echo "gc-launch-profiles: cannot index the live references" >&2; exit 3; }
find "$BASE" -mindepth 1 -maxdepth 1 -type d > "$WORK/dirs.raw" 2>/dev/null || { echo "gc-launch-profiles: cannot list $BASE" >&2; exit 3; }
sort "$WORK/dirs.raw" > "$WORK/dirs" || { echo "gc-launch-profiles: cannot list $BASE" >&2; exit 3; }

scanned=0; stale=0; kept=0; removed=0; failed=0
while IFS= read -r path; do
    name="${path##*/}"
    case "$name" in
        [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
        mcp-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
        *) continue ;;
    esac
    scanned=$((scanned + 1))
    [ -n "$(find "$path" -maxdepth 0 -type d -mtime +"$DAYS" 2>/dev/null)" ] || continue
    stale=$((stale + 1))
    grep -qxF "/$name/" "$WORK/live"
    case $? in
        0) kept=$((kept + 1)); printf 'kept-live %s\n' "$name"; continue ;;
        1) ;;
        *) echo "gc-launch-profiles: cannot read the live reference index" >&2; exit 3 ;;
    esac
    if [ "$DRY" = 1 ]; then
        printf 'would-remove %s\n' "$name"; continue
    fi
    [ -n "$(find "$path" -maxdepth 0 -type d -mtime +"$DAYS" 2>/dev/null)" ] || continue
    if rm -rf -- "$path"; then removed=$((removed + 1)); printf 'removed %s\n' "$name"; else failed=$((failed + 1)); printf 'failed %s\n' "$name"; fi
done < "$WORK/dirs"

printf 'gc-launch-profiles: scanned %s, older than %s days %s, kept-live %s, removed %s, failed %s%s\n' \
    "$scanned" "$DAYS" "$stale" "$kept" "$removed" "$failed" "$([ "$DRY" = 1 ] && printf ' (dry-run)')"
[ "$failed" = 0 ] || exit 1
