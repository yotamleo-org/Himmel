#!/usr/bin/env bash
# evidence: the tick fields suite runs as two parts — the CI runner's lists give each part one daily tier row and one measured time, the second part asks for part b, and each part holds check lines.
# verify: fix
# mutate: scripts/ci/suite-durations.tsv::scripts/handover/chief-kit/test-tick-fields-b.sh
# not-shown: the time of each part on a CI shard, which only the daily timing run can measure (https://github.com/yotamleo-org/Himmel), and a run of the two suites themselves
set -u

kit="scripts/handover/chief-kit"
main="$kit/test-tick-fields.sh"
[ -f "$main" ] || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

bad=""
second="$kit/test-tick-fields-b.sh"
if grep -qF 'test-tick-fields.sh" --part b' "$second" 2>/dev/null; then
    echo "test-tick-fields-b.sh: asks for part b"
else
    echo "test-tick-fields-b.sh: absent or does not ask for part b"
    bad="$bad second"
fi

for f in "$main" "$second"; do
    tier="$(awk -F'\t' -v k="$f" '$1 == k { n++; v = $2 } END { print (n == 1 ? v : n + 0 " rows") }' scripts/ci/suite-tiers.tsv)"
    secs="$(awk -F'\t' -v k="$f" '$1 == k { n++; v = $2 } END { print (n == 1 ? v : n + 0 " rows") }' scripts/ci/suite-durations.tsv)"
    echo "${f##*/}: tier $tier, listed seconds $secs"
    [ "$tier" = daily ] && [[ $secs =~ ^[1-9][0-9]*$ ]] || bad="$bad ${f##*/}"
done

for part in a b; do
    n="$(awk -v want="$part" '
        /^if _part a; then$/ { p = "a" }
        /^if _part b; then$/ { p = "b" }
        /^[[:blank:]]*(_part a && )?(check|same|contains|not_contains) / { n[p == "b" ? "b" : "a"]++ }
        END { print n[want] + 0 }' "$main")"
    echo "part $part: $n check lines"
    [ "$n" -gt 0 ] || bad="$bad part-$part-checks"
done

if [ -n "$bad" ]; then echo "EVIDENCE-CLAIM fails:$bad"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
