#!/usr/bin/env bash
# Hermetic Python contracts, collected by the ordinary shell-suite runner.
# The real Jira CLI loopback suite additionally needs npm run build in scripts/jira
# and is run explicitly by the completion unit; these cases need no built client.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for moved in scripts/handover/proof-validate.py scripts/handover/proof_staging.py; do
    [ -f "$HERE/../../../$moved" ] || { echo "FAIL: missing $moved" >&2; exit 1; }
done
rc=0
for suite in \
    "$HERE/test-proof-validate.py" \
    "$HERE/test-proof-decision.py" \
    "$HERE/test-owed-events.py" \
    "$HERE/test-proof-wake.py" \
    "$HERE/test-t2-remainder-gates.py" \
    "$HERE/../../lib/test-pr-remainder.py"; do
    python3 "$suite" || rc=1
done
exit "$rc"
