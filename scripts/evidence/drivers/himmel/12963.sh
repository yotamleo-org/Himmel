#!/usr/bin/env bash
# evidence: the adopt suites stay split and none of them runs alone, the fixed-port suite still does and each split-off suite sources the shared fixture, test-silent-go-merge.sh is recorded at 150 s or more, and with the repository variable unset ci.yml's plan step and its three fallbacks use 32 shard groups, at which the planner predicts a shorter longest shard than at 20.
# verify: fix
# mutate: scripts/ci/suite-durations.tsv::test-silent-go-merge.sh
# not-shown: the real time of a full run at 32 groups, which only this pull request's own GitHub run shows, to compare with https://github.com/yotamleo-org/Himmel/actions/runs/51694507576
set -u
unset SUITE_TIER_MODE SUITE_CHANGED_SINCE SUITE_IMPACTED_FROM_BASE SUITE_MANIFEST SUITE_DURATIONS SUITE_PARALLEL_DENY

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
ci=.github/workflows/ci.yml
deny=scripts/ci/parallel-deny.txt
[ -f "$deny" ] || fail "no parallel-deny list at this ref"

echo "1. the recorded seconds of test-silent-go-merge.sh"
row="$(awk -F'\t' '$1 == "scripts/handover/chief-kit/test-silent-go-merge.sh" { print $2 }' scripts/ci/suite-durations.tsv)"
echo "   ${row:-none}"
[ "${row:-0}" -ge 150 ] || fail "the record says ${row:-nothing}, far below the measured length"

echo "2. no adopt suite matches a parallel-deny glob"
globs=()
while read -r g _ || [ -n "$g" ]; do
    case "$g" in ''|'#'*) continue ;; esac
    globs+=("$g")
done < "$deny"
n=0
for f in scripts/test-adopt*.sh; do
    [ -f "$f" ] || continue
    n=$((n + 1))
    for g in "${globs[@]}"; do
        # shellcheck disable=SC2254  # the list entries are patterns
        case "/$f" in $g) fail "$f is still denied by: $g" ;; esac
    done
done
echo "   $n adopt suites, none denied"
[ "$n" -ge 5 ] || fail "the adopt suites are not split (only $n at this ref)"

echo "3. the fixed-port suite stays alone-only"
grep -q '^[^#]*test-serve\.sh' "$deny" ||fail "the fixed-port docs-site suite left the deny list"

echo "4. each split-off suite sources the shared fixture"
for s in adopted-cmds native-gates qmd-jira user-luna; do
    grep -q '^\. .*lib/adopt-test-fixture\.sh"$' "scripts/test-adopt-$s.sh" 2>/dev/null \
        || fail "scripts/test-adopt-$s.sh does not source the shared fixture"
done
echo "   all four source it"

echo "5. the plan step's fallback"
plan="$(sed -n "s/.*plan-shards\.sh \"\${CI_MAX_SHARDS:-\([0-9]*\)}\".*/\1/p" "$ci")"
echo "   $plan"
[ "$plan" = 32 ] || fail "the plan step falls back to '$plan'"

echo "6. the fallbacks without a plan"
list="'[$(seq 1 32 | paste -sd, -)]'"
grep '^        shard: ' "$ci" | grep -qF "$list" ||fail "the matrix list is not 1 to 32"
run="$(grep -c "home-canary\.sh --shard .*github\.event_name == 'pull_request' && 32 || 8" "$ci")"
total="$(grep -c "^ *SHARD_TOTAL: .*github\.event_name == 'pull_request' && 32 || 8" "$ci")"
echo "   matrix list 1 to 32, run step $run, aggregator $total"
[ "$run" -eq 1 ] && [ "$total" -eq 1 ] || fail "the run step or the aggregator does not fall back to 32"

echo "7. predicted longest shard of the full list"
span() {
    local out
    out="$(bash scripts/ci/plan-shards.sh "$1" . 2>&1 >/dev/null)" || return 1
    printf '%s\n' "$out" | sed -n 's/.*predicted longest shard \([0-9]*\)s.*/\1/p'
}
at20="$(span 20)" || fail "the planner failed at 20"
at32="$(span 32)" || fail "the planner failed at 32"
echo "   ${at20:-none} s at 20, ${at32:-none} s at 32"
[ -n "$at20" ] && [ -n "$at32" ] || fail "the planner gave no prediction"
[ "$at32" -lt "$at20" ] || fail "32 is not shorter than 20"

echo "EVIDENCE-CLAIM holds"
