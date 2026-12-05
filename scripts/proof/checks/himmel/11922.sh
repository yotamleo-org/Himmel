#!/usr/bin/env bash
# expires: 2026-12-20
# needs: station
root="$HOME/himmel_tmp/claude-$(id -u)"
[ -d "$root" ] || { echo "no judge scratch root at $root yet"; exit 2; }
fix="$TMPDIR/fix-merged"
TZ=UTC touch -t 202611301424.11 "$fix" || { echo "cannot make the merge-time reference file"; exit 2; }
count=0
names=""
for dir in "$root"/j[0-9]*; do
    [ -d "$dir" ] && [ "$dir" -nt "$fix" ] || continue
    count=$((count + 1))
    [ "$count" -gt 10 ] || names="$names ${dir##*/}"
done
[ "$count" -gt 0 ] || { echo "no judge scratch dir under $root since the fix merged at 2026-11-30T15:24:11+01:00"; exit 2; }
echo "$count judge scratch dir(s) under $root since the fix merged at 2026-11-30T15:24:11+01:00"
echo "first dirs:$names"
exit 0
