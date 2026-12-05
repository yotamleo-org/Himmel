#!/usr/bin/env bash
# expires: 2026-12-12
# needs: station
[ -f scripts/himmel-doctor.sh ] || { echo "no scripts/himmel-doctor.sh under $(pwd): the doctor cannot run"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "no jq on this station"; exit 2; }
out="$TMPDIR/doctor-c40.json"
bash scripts/himmel-doctor.sh --only C40 --json < /dev/null > "$out" 2>/dev/null
rc=$?
[ "$rc" -le 1 ] || { echo "the doctor C40 run ended with status $rc"; exit 2; }
rows="$(jq -c 'select((.id // "") | startswith("C40"))' "$out")" || { echo "cannot read the doctor C40 rows"; exit 2; }
[ -n "$rows" ] || { echo "the doctor printed no C40 row"; exit 2; }
printf '%s\n' "$rows" | jq -r '"\(.sev) \(.id): \(.msg)"'
if printf '%s\n' "$rows" | jq -e 'select(.sev == "WARN" and (.msg | test("not embedded")))' >/dev/null; then
    echo "C40 reports documents not embedded at warning level"
    exit 1
fi
if printf '%s\n' "$rows" | jq -e 'select(.sev != "OK")' >/dev/null; then
    echo "C40 is not clean yet: a row besides OK is present"
    exit 2
fi
printf '%s\n' "$rows" | jq -e 'select(.sev == "OK")' >/dev/null || { echo "C40 printed no OK row"; exit 2; }
echo "C40 reads OK with no pending embedding row"
exit 0
