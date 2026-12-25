#!/usr/bin/env bash
# evidence: the duration record holds test-silent-go-merge.sh at its measured length, and with the repository variable unset ci.yml's plan step asks plan-shards.sh for 32 shard groups, the three fallbacks used when the plan leaves no output say 32 too, and the planner predicts a shorter longest shard at 32 than at 20.
# verify: fix
# mutate: scripts/ci/suite-durations.tsv::test-silent-go-merge.sh
# not-shown: the real time of a full run at 32 groups, which only this pull request's own GitHub run shows (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
ci=.github/workflows/ci.yml

echo "0. the recorded seconds of test-silent-go-merge.sh"
row="$(awk -F'\t' '$1 == "scripts/handover/chief-kit/test-silent-go-merge.sh" { print $2 }' scripts/ci/suite-durations.tsv)"
echo "   ${row:-none}"
[ "${row:-0}" -ge 150 ] || fail "the record says ${row:-nothing}, far below the measured length"

echo "1. the plan step's fallback"
n="$(sed -n "s/.*plan-shards\.sh \"\${CI_MAX_SHARDS:-\([0-9]*\)}\".*/\1/p" "$ci")"
echo "   $n"
[ "$n" = 32 ] || fail "the plan step falls back to '$n'"

echo "2. the fallbacks without a plan"
grep -q "'\[1,2,.*,31,32\]'" "$ci" || fail "the matrix list does not end at 32"
m="$(grep -c "github.event_name == 'pull_request' && 32 || 8" "$ci")"
echo "   matrix list ends at 32, $m shard totals say 32"
[ "$m" -eq 2 ] || fail "$m shard totals say 32, not 2"

echo "3. predicted longest shard of the full list"
span() { bash scripts/ci/plan-shards.sh "$1" . 2>&1 >/dev/null | sed -n 's/.*predicted longest shard \([0-9]*\)s.*/\1/p'; }
at20="$(span 20)"
at32="$(span 32)"
echo "   ${at20:-none} s at 20, ${at32:-none} s at 32"
[ -n "$at20" ] && [ -n "$at32" ] || fail "the planner gave no prediction"
[ "$at32" -lt "$at20" ] || fail "32 is not shorter than 20"

echo "EVIDENCE-CLAIM holds"
