#!/usr/bin/env bash
# evidence: the ready-check suite is four files — the CI runner gives each part the long time limit, each part has a tier row and a measured time, and together they hold as many check lines as the one file had.
# verify: fix
# mutate: scripts/ci/suite-tiers.tsv::scripts/handover/chief-kit/test-ready-check-j.sh
# not-shown: the time of the slowest CI group, which only a full CI run after the merge can measure (https://github.com/yotamleo-org/Himmel), and a run of the four suites themselves
set -u

kit="scripts/handover/chief-kit"
runner="scripts/ci/run-shell-tests.sh"
[ -f "$kit/test-ready-check.sh" ] && [ -f "$runner" ] || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

# shellcheck disable=SC2034
SUITE_TIMEOUT=600 SUITE_TIMEOUT_EXPLICIT=""
eval "$(awk '/^_suite_timeout_for\(\) \{$/ { p = 1 } p { print } p && /^}$/ { exit }' "$runner")"

bad=""
got="$(_suite_timeout_for "$kit/test-ready-go.sh" linux)"
echo "control, another suite: limit $got s"
[ "$got" = 600 ] || bad="$bad control"

checks=0
for part in "" -i -j -k; do
    f="$kit/test-ready-check$part.sh"
    limit="$(_suite_timeout_for "$f" linux)"
    if [ ! -f "$f" ]; then
        echo "${f##*/}: limit $limit s, the file is absent"
        bad="$bad part$part"
        continue
    fi
    tier="$(awk -F'\t' -v k="$f" '$1 == k { print $2 }' scripts/ci/suite-tiers.tsv)"
    secs="$(awk -F'\t' -v k="$f" '$1 == k { print $2 }' scripts/ci/suite-durations.tsv)"
    n="$(grep -cE '^ *(check|contains|notcontains) ' "$f")"
    echo "${f##*/}: limit $limit s, tier ${tier:-none}, listed at ${secs:-no} s, $n check lines"
    [ "$limit" = 2700 ] && [ "$tier" = pr ] && [ -n "$secs" ] && [ "$n" -gt 0 ] || bad="$bad part$part"
    checks=$((checks + n))
done
echo "check lines in all parts: $checks, the one file had 609"
[ "$checks" -ge 609 ] || bad="$bad checks"

if [ -n "$bad" ]; then echo "EVIDENCE-CLAIM fails:$bad"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
