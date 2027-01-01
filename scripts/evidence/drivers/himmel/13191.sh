#!/usr/bin/env bash
# evidence: every Bun pin reads the .bun-version value, 1.5.0 or later, with the installer's checksum for it, the bun-ci hold is gone, and a changed HOME alone does not move the settings file.
# verify: fix
# mutate: scripts/machine-setup/installer-pins.sh::1.5.0:bun-linux-x64) echo
# not-shown: the config UI browser tests, a rebuild of the CI image, and the download of Bun from its release page (https://bun.com/docs/installation)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

v=$(tr -d '[:space:]' < .bun-version)
printf '1.5.0\n%s\n' "$v" | sort -V -C || fail ".bun-version reads $v"
. scripts/machine-setup/installer-pins.sh || fail "installer pins do not load"
sum=$(bun_sha256 "$v" 2>/dev/null) || fail "installer pins have no checksum for $v"

grep -Fqx "ARG BUN_VERSION=$v" .github/ci-image/Dockerfile || fail "CI image pins another bun"
grep -Fqx "ARG BUN_SHA256=$sum" .github/ci-image/Dockerfile || fail "CI image bun checksum differs"
for f in scripts/ci/gcp-runner-startup.sh scripts/vm/ci-runner/check25-tools.sh scripts/station-ops/gcp-worker.sh; do
    grep -Fqx "BUN_VERSION=$v" "$f" || fail "$f pins another bun"
    grep -Fqx "BUN_SHA256=$sum" "$f" || fail "$f bun checksum differs"
    echo "$f: bun $v"
done
jq -e '[.holds[] | select(.key == "bun-ci")] | length == 0' scripts/upstreams/pin-holds.json >/dev/null || fail "the bun hold is still there"
jq -e --arg v "$v" '.entries[] | select(.name == "bun-ci") | .synced_base == $v' scripts/upstreams.json >/dev/null || fail "registry row names another bun"

account=$(env -u HIMMEL_POLICY_FOLLOWS_HOME node scripts/lib/policy-home.cjs path) || fail "settings path unreadable"
moved=$(env -u HIMMEL_POLICY_FOLLOWS_HOME HOME="${TMPDIR:?}/ev-other-home" node scripts/lib/policy-home.cjs path) || fail "settings path unreadable with another HOME"
[ "$account" = "$moved" ] || fail "a changed HOME moved the settings file"
echo "settings path unchanged by HOME alone under node"
if printf '1.5.0\n%s\n' "$(bun --version 2>/dev/null)" | sort -V -C; then
    account=$(env -u HIMMEL_POLICY_FOLLOWS_HOME bun scripts/lib/policy-home.cjs path) || fail "settings path unreadable under bun"
    moved=$(env -u HIMMEL_POLICY_FOLLOWS_HOME HOME="$TMPDIR/ev-other-home" bun scripts/lib/policy-home.cjs path) || fail "settings path unreadable under bun with another HOME"
    [ "$account" = "$moved" ] || fail "a changed HOME moved the settings file under bun"
    echo "settings path unchanged by HOME alone under bun"
else
    echo "skipped under bun: no bun 1.5.0 or later here"
fi

echo "EVIDENCE-CLAIM holds"
