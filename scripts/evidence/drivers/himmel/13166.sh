#!/usr/bin/env bash
# evidence: the shard duration rows of worker launch parts b, c and d carry their measured CI means (208, 236, 309 seconds).
# verify: fix
# mutate: scripts/ci/suite-durations.tsv::scripts/handover/chief-kit/test-headed-arm-worker-d.sh	309
# not-shown: the first part and the env part keep their earlier rows, which the Case 22w fixture pins (https://github.com/yotamleo-org/Himmel/actions/runs/51274661147)
set -u

tsv="scripts/ci/suite-durations.tsv"
[ -f "$tsv" ] || { echo "EVIDENCE-CLAIM fails: $tsv is absent at this commit"; exit 1; }

bad=""
for want in b:208 c:236 d:309; do
    part=${want%:*}
    suite="scripts/handover/chief-kit/test-headed-arm-worker-$part.sh"
    got=$(awk -F'\t' -v k="$suite" '$1 == k { print $2 }' "$tsv")
    echo "part $part: ${got:-no row} s"
    [ "$got" = "${want#*:}" ] || bad="$bad $part"
done

if [ -n "$bad" ]; then echo "EVIDENCE-CLAIM fails:$bad"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
