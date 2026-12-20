#!/usr/bin/env bash
# evidence: gcp-worker.sh builds a nested GCP worker with both lifetime flags, and the station driver removes only the resources carrying its run token on every exit.
# not-shown: no real GCP call; gcloud is a fake, so the live first-up, the spike and the POC phases are unproven here.
# mutate: scripts/vm/microvm/poc.sh:41
set -u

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

echo "EVIDENCE-CLAIM holds"
