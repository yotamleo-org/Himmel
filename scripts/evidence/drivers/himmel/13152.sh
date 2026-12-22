#!/usr/bin/env bash
# evidence: the graphify fork pin names the rebased fork tip, the registry rows agree with it, and the bun sha table and both CI bun pins cover the CI bun version.
# verify: fix
# mutate: scripts/lib/graphify-bin.sh::GRAPHIFY_FORK_REF:-d02852
# not-shown: the fork tag on GitHub, the fork suite, a real install of graphify and the ast-grep and bun downloads (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

gpin=$(sed -n 's/.*GRAPHIFY_FORK_REF:-\([0-9a-f]*\)}.*/\1/p' scripts/lib/graphify-bin.sh)
[ "${#gpin}" -eq 40 ] || fail "graphify pin is not a full commit sha"
case "$gpin" in d02852*) ;; *) fail "graphify pin does not start with d02852" ;; esac

jq -e --arg p "$gpin" '
  (.entries[] | select(.name == "graphify")
    | .synced_base == "0.9.131"
      and (.fork.note | startswith("The pin is " + $p)))' scripts/upstreams.json >/dev/null || fail "graphify registry row does not match the pin"

jq -e --arg p "$gpin" '
  ([.forks[] | select((.fork_repo | endswith("/graphify"))) | ."hold-reason" | contains($p)] | any)' scripts/upstreams.json >/dev/null || fail "graphify forks row does not name the pin"
jq -e '.[] | select((.nwo | endswith("/graphify"))) | .pin_branch == "himmel-main-upstream-0.9.131"' scripts/guardrails/himmel-adapters.json >/dev/null || fail "graphify adapter pin branch is not the rebased branch"

bun=$(cat .bun-version) || fail "no .bun-version"
sha=$(sed -n "s/^    $bun) echo \"\([0-9a-f]*\)\".*/\1/p" scripts/machine-setup/installer-pins.sh)
[ "${#sha}" -eq 64 ] || fail "no 64-hex bun sha256 for $bun"

grep -qx "ARG BUN_VERSION=$bun" .github/ci-image/Dockerfile || fail "CI image bun is not $bun"
grep -qx "ARG BUN_SHA256=$sha" .github/ci-image/Dockerfile || fail "CI image bun sha256 differs from the installer pin"
grep -qx "BUN_VERSION=$bun" scripts/ci/gcp-runner-startup.sh || fail "runner startup bun is not $bun"
grep -qx "BUN_SHA256=$sha" scripts/ci/gcp-runner-startup.sh || fail "runner startup bun sha256 differs from the installer pin"

echo "graphify ${gpin:0:7}, bun $bun pinned and registered"
echo "EVIDENCE-CLAIM holds"
