#!/usr/bin/env bash
# evidence: poc.sh names image_type=raw on every disk it hands Cloud Hypervisor v55.0, the spike rootfs and the poc guest rootfs and scratch disks, so the VMM no longer stops with "Image type required for disk".
# verify: fix
# mutate: scripts/vm/microvm/poc.sh::--disk "path=$GEN/rootfs.img,readonly=on,image_type=raw" "path=$dir/scratch.img,image_type=raw" --cpus boot=1 --memory size=3G \
# not-shown: a real Cloud Hypervisor v55.0 boot; the spike VMM is a stub that records its argv, and the poc guest disks are checked in the poc.sh text because boot_guest does not run (https://github.com/cloud-hypervisor/cloud-hypervisor)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
export HIMMEL_TMP_ROOT="${HOME:?}/himmel_tmp"
mkdir -p "$HIMMEL_TMP_ROOT" || fail "no scratch root"
t=scripts/vm/microvm/test-poc-station.sh
p=scripts/vm/microvm/poc.sh
[ -f "$t" ] && [ -f "$p" ] || { echo "setup: $t or $p absent"; exit 2; }

echo "1. --disk lines naming the raw image type: $(grep -c -e "--disk.*image_type=raw" "$p") of $(grep -c -e "--disk" "$p")"

echo "2. the poc station tests"
out="$(bash "$t" 2>&1)"; rc=$?
printf '%s\n' "$out" | grep -E '^FAIL|raw image type' | cut -c1-150
[ "$rc" -eq 0 ] || fail "the poc station tests exited $rc"
grep -q '^ok - the spike names the raw image type' <<< "$out" || fail "the spike disk row did not pass"
grep -q '^ok - the poc guest names the raw image type' <<< "$out" || fail "the guest disk row did not pass"

echo 'EVIDENCE-CLAIM holds'
