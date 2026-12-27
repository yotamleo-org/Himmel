#!/usr/bin/env bash
# evidence: The native hook runtime installs only from a matching SHA-256, publishes its active link last, runs through a launcher that fails a blocking event closed, and a primary checkout syncs only onto an origin/main revision unless the operator names an off-anchor one (https://github.com/yotamleo-org/Himmel).
# verify: feature
# mutate: scripts/himmel/station-record.sh::off-anchor revision refused
# not-shown: the callers still to move onto sync-primary.sh (the chief kit, break-glass, cloud setup, ubuntu and the Mac station installer), and a real himmel-core release download (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/himmel/station-record.sh ] && [ -f scripts/himmel/install-runtime.sh ] || fail "no runtime installer at this ref"
for tool in git tar jq; do command -v "$tool" >/dev/null 2>&1 || fail "no $tool"; done

step() {
    local n=$1 suite=$2
    echo "$n. $suite"
    local out rc
    out=$(bash "scripts/himmel/$suite" 2>&1)
    rc=$?
    echo "   exit $rc"
    if [ "$suite" = test-sync-refuses-ff-on-install-failure.sh ]; then
        grep -Fxq 'ok - update, bad digest: HEAD did not move' <<<"$out" || fail "updater did not demonstrate refusal"
    fi
    [ "$rc" -eq 0 ] || fail "$suite failed"
    printf '%s\n' "$out" | grep -Eq '^passes=[1-9][0-9]* fails=0$' || fail "$suite ran no passing case"
}

step 1 test-runtime-install.sh
step 2 test-launcher.sh
step 3 test-sync-refuses-ff-on-install-failure.sh

echo "EVIDENCE-CLAIM holds"
