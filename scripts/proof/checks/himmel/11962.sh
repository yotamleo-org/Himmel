#!/usr/bin/env bash
# expires: 2026-12-14
# needs: station
[ -f scripts/himmel-doctor.sh ] || { echo "no doctor script in the primary checkout"; exit 2; }
out="$TMPDIR/doctor-c76.txt"
bash scripts/himmel-doctor.sh --only C76 > "$out" 2>&1
line="$(grep -E '^(OK|WARN|FAIL) C76-' "$out" | head -n 1)"
[ -n "$line" ] || { echo "doctor printed no C76 verdict (the plugin scan may have been skipped)"; exit 2; }
echo "doctor: $(printf '%s' "$line" | cut -c1-200)"
case "$line" in
    OK*) ;;
    *) echo "C76 does not read OK yet: the live apply is not done"; exit 2 ;;
esac
dirty="$(git status --porcelain 2>/dev/null)" || { echo "git status failed in the primary checkout"; exit 2; }
if [ -n "$dirty" ]; then
    echo "C76 reads OK but the primary checkout is dirty:"
    printf '%s\n' "$dirty" | head -n 10
    exit 1
fi
echo "C76 reads OK and the primary checkout's git status is clean"
exit 0
