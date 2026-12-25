#!/usr/bin/env bash
# evidence: a harvest run whose node cannot read the current directory once (EINTR) is tried again and succeeds.
# not-shown: macOS, a real interrupted directory read, a live claude
set -u

suite=scripts/luna/test-pipeline-cadence.sh
echo "1. bash $suite"
out="$(bash "$suite" 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -i -e 'eintr' -e '^ *fail' | sed 's/^/   /'
printf '%s\n' "$out" | tail -n 4 | sed 's/^/   /'
echo "   exit $rc"

if [ "$rc" -eq 0 ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: cadence-suite"
exit 1
