#!/usr/bin/env bash
# evidence: the worker launch suite runs as one more part — test-headed-arm-worker-e.sh takes later sections of the first part and the signal rows of part d, is listed on the PR tier and has a duration row.
# verify: fix
# mutate: scripts/ci/suite-tiers.tsv::scripts/handover/chief-kit/test-headed-arm-worker-e.sh
# not-shown: the CI time of each part, which only CI runs after the merge can measure (https://github.com/yotamleo-org/Himmel)
set -u

kit="scripts/handover/chief-kit"
a="$kit/test-headed-arm-worker.sh"
d="$kit/test-headed-arm-worker-d.sh"
e="$kit/test-headed-arm-worker-e.sh"
for f in "$a" "$d"; do
    [ -f "$f" ] || { echo "EVIDENCE-CLAIM fails: $f is absent at this commit"; exit 1; }
done

bad=""
for tsv in scripts/ci/suite-tiers.tsv scripts/ci/suite-durations.tsv; do
    if [ "$(awk -F'\t' -v k="$e" '$1 == k { n++ } END { print n+0 }' "$tsv")" = 1 ]; then
        echo "$tsv: one row for part e"
    else
        echo "$tsv: no single row for part e"
        bad="$bad ${tsv##*/}"
    fi
done
if [ "$(awk -F'\t' -v k="$e" '$1 == k { print $2 }' scripts/ci/suite-tiers.tsv)" = pr ]; then
    echo "suite-tiers.tsv: part e runs on the PR tier"
else
    echo "suite-tiers.tsv: part e is not on the PR tier"
    bad="$bad tier"
fi
moved() {
    local from="$1" mark="$2" part="$3" left=0
    grep -qF -- "$mark" "$from" || left=$?
    if [ -f "$e" ] && grep -qF -- "$mark" "$e" && [ "$left" = 1 ]; then
        echo "moved from $part to part e: $mark is there"
    else
        echo "not moved from $part to part e: $mark is missing there"
        bad="$bad moved"
    fi
}
moved "$a" 'primary26=' 'the first part'
moved "$d" 'capture-signal.sh' 'part d'

if [ -n "$bad" ]; then echo "EVIDENCE-CLAIM fails:$bad"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
