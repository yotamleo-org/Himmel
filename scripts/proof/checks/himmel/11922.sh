#!/usr/bin/env bash
# expires: 2026-12-20
# needs: station
root="$HOME/himmel_tmp/claude-$(id -u)"
[ -d "$root" ] || { echo "no judge scratch root at $root yet"; exit 2; }
found="$(find "$root" -mindepth 1 -maxdepth 1 -type d -name 'j[0-9]*' -newermt '2026-11-30 15:24:11 +0100' | sort)"
count="$(printf '%s' "$found" | grep -c . || true)"
[ "$count" -gt 0 ] || { echo "no judge scratch dir under $root since the fix merged at 2026-11-30T15:24:11+01:00"; exit 2; }
echo "$count judge scratch dir(s) under $root since the fix merged at 2026-11-30T15:24:11+01:00"
printf '%s\n' "$found" | while IFS= read -r dir; do
    echo "$(basename "$dir") modified $(date -r "$dir" '+%Y-%m-%dT%H:%M:%S%z')"
done | head -n 10
exit 0
