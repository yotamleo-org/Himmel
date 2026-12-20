#!/usr/bin/env bash
# evidence: the station driver delivers its revision to the host and the host spike passes only for a checksum-verified VMM whose guest answers on vsock, with the run's resources torn down on every exit.
# verify: feature
# mutate: scripts/vm/microvm/poc.sh:152
set -u
# not-shown: no real GCP call and no VM; gcloud, the VMM and the image tools are fakes, so the live first-up, the guest boot over hybrid vsock (https://github.com/cloud-hypervisor/cloud-hypervisor/blob/v55.0/docs/vsock.md) and the POC phases are unproven here.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
export HIMMEL_TMP_ROOT="${HOME:?}/himmel_tmp"

echo "1. a nested create renders the lifetime flags"
out=$(env -u GCP_WORKER_PROJECT bash scripts/station-ops/gcp-worker.sh --dry-run --nested --machine n2-standard-4 up 2>&1) || fail "gcp-worker has no nested up: $(head -n 1 <<< "$out")"
for flag in --enable-nested-virtualization --max-run-duration=12h --instance-termination-action=DELETE; do
    grep -qF -- "$flag" <<< "$out" || fail "the create lacks $flag"
done
echo "   nested virtualization, a 12h run limit and delete on expiry: all present"

echo "2. the station driver against a fake gcloud"
[ -f scripts/vm/microvm/test-poc-station.sh ] || fail "no station driver"
log=$(bash scripts/vm/microvm/test-poc-station.sh 2>&1) || { grep '^FAIL' <<< "$log" | head -n 5; fail "the station driver suite failed"; }
grep -E '^ok - .*(teardown|foreign|interrupt|SIGTERM)' <<< "$log"

echo "3. the host spike"
for line in "a passing spike prints HOST-REV" "a checksum mismatch is refused" "a missing /dev/kvm is refused" "a silent guest times out" "the host gets the driver checkout's revision"; do
    grep -m1 "^ok - $line" <<< "$log" || fail "the spike does not show: $line"
done

echo "EVIDENCE-CLAIM holds"
