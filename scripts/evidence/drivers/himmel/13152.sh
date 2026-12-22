#!/usr/bin/env bash
# evidence: the graphify fork pin names the rebased fork tip, the registry rows agree with it, and the bun sha table covers the CI bun version.
# verify: fix
# mutate: scripts/lib/graphify-bin.sh::GRAPHIFY_FORK_REF:-d02852
# not-shown: the fork tag on GitHub, the fork suite, a real install of graphify and the ast-grep and bun downloads (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

gpin=d02852

grep -q "GRAPHIFY_FORK_REF:-$gpin" scripts/lib/graphify-bin.sh || fail "graphify pin is not $gpin"

bun=$(cat .bun-version) || fail "no .bun-version"
grep -q "^    $bun) echo " scripts/machine-setup/installer-pins.sh || fail "no bun sha256 for $bun"

jq -e '
  (.entries[] | select(.name == "graphify") | .synced_base) == "0.9.131"' scripts/upstreams.json >/dev/null || fail "graphify synced_base does not match the rebased fork"

echo "graphify $gpin, bun $bun pinned and registered"
echo "EVIDENCE-CLAIM holds"
