#!/usr/bin/env bash
# evidence: the pool wake suite and the tick fields suite each run as two parts — on Linux with the default settings the CI runner gives both pool parts the pool suite's long time limit and both tick fields parts the usual one, each part has one daily tier row and one measured time, and the two parts of each suite hold as many check lines as its one file had.
# verify: fix
# mutate: scripts/ci/suite-tiers.tsv::scripts/handover/chief-kit/test-tick-fields-b.sh
# not-shown: the time of each part on a CI runner, which only the daily timing run can measure (https://github.com/yotamleo-org/Himmel), and a run of the four suites themselves
set -u

kit="scripts/handover/chief-kit"
runner="scripts/ci/run-shell-tests.sh"
[ -f "$kit/test-chief-wait-pool.sh" ] && [ -f "$runner" ] || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

export SUITE_TIMEOUT=600 SUITE_TIMEOUT_EXPLICIT=""
eval "$(awk '/^_suite_timeout_for\(\) \{$/ { p = 1 } p { print } p && /^}$/ { exit }' "$runner")"

bad=""
got="$(_suite_timeout_for "$kit/test-tick.sh" linux)"
echo "control, another suite: limit $got s"
[ "$got" = 600 ] || bad="$bad control"

lines() {
    awk -v want="$2" '
        /^if _part a; then$/ { p = "a" }
        /^if _part b; then$/ { p = "b" }
        /^[[:blank:]]*(_part a && )?(check|same|contains|not_contains) / { n[p == "b" ? "b" : "a"]++ }
        END { print n[want] + 0 }' "$1"
}

suite() {
    local name="$1" cap="$2" had="$3" main="$kit/$1.sh" total=0 part f limit tier secs n
    for part in a b; do
        f="$kit/$name.sh"
        [ "$part" = a ] || f="$kit/$name-b.sh"
        limit="$(_suite_timeout_for "$f" linux)"
        if [ ! -f "$f" ]; then
            echo "${f##*/}: limit $limit s, the file is absent"
            bad="$bad ${f##*/}"
            continue
        fi
        tier="$(awk -F'\t' -v k="$f" '$1 == k { n++; v = $2 } END { print (n == 1 ? v : n + 0 " rows") }' scripts/ci/suite-tiers.tsv)"
        secs="$(awk -F'\t' -v k="$f" '$1 == k { n++; v = $2 } END { print (n == 1 ? v : n + 0 " rows") }' scripts/ci/suite-durations.tsv)"
        n="$(lines "$main" "$part")"
        echo "${f##*/}: limit $limit s, tier $tier, listed seconds $secs, $n check lines"
        [ "$limit" = "$cap" ] && [ "$tier" = daily ] && [[ $secs =~ ^[1-9][0-9]*$ ]] && [ "$n" -gt 0 ] || bad="$bad ${f##*/}"
        total=$((total + n))
    done
    echo "$name: check lines in both parts $total, the one file had $had"
    [ "$total" -ge "$had" ] || bad="$bad $name-checks"
}

suite test-chief-wait-pool 1250 356
suite test-tick-fields 600 357

if [ -n "$bad" ]; then echo "EVIDENCE-CLAIM fails:$bad"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
