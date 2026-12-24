#!/usr/bin/env bash
# evidence: The clip pipeline's --help names the vault check as weekly.
# verify: fix
# mutate: scripts/luna/pipeline-cadence.sh::/archive-clips chained after) and weekly
# not-shown: the changed pages, and a run that cron starts (https://man7.org/linux/man-pages/man5/crontab.5.html)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
help=$(bash scripts/luna/pipeline-cadence.sh --help) || fail "--help did not run"
printf '%s\n' "$help" | sed -n '/^Arm the OS scheduler/,/luna vault as/p'

flat=$(printf '%s' "$help" | tr '\n' ' ')
case $flat in
    *'and weekly vault-lint'*) ;;
    *) fail "--help does not name the vault check as weekly" ;;
esac

echo 'EVIDENCE-CLAIM holds'
