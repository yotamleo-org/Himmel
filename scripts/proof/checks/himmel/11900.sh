#!/usr/bin/env bash
# expires: 2026-12-20
# needs: station
paths="$TMPDIR/paths.txt"
printf 'scripts/lib/subagent-caps.sh\n' > "$paths"
out="$TMPDIR/impacted.tsv"
export HIMMEL_REPO="$PWD"
bash "$PWD/scripts/cr/impacted-suites.sh" --paths-file "$paths" HEAD..HEAD --shell > "$out" || { echo "impacted-suites.sh failed on the station checkout"; exit 2; }
total="$(awk -F '\t' '$2 != ""' "$out" | wc -l | tr -d ' ')"
echo "impacted-suites.sh selects $total suites for a change to scripts/lib/subagent-caps.sh"
if awk -F '\t' '$2 == "scripts/handover/chief/test-chief.sh" { found = 1 } END { exit !found }' "$out"; then
    echo "selected: scripts/handover/chief/test-chief.sh"
    exit 0
fi
echo "scripts/handover/chief/test-chief.sh is not selected"
exit 1
