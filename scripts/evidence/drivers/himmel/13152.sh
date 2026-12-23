#!/usr/bin/env bash
# evidence: the graphify fork pin names the rebased fork tip, the registry rows agree with it, and bun stays on its CI pin.
# verify: fix
# mutate: scripts/lib/graphify-bin.sh::GRAPHIFY_FORK_REF:-d02852
# not-shown: the fork tag on GitHub, the fork suite, a real install of graphify and the ast-grep download (https://github.com/ast-grep/ast-grep)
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
  ([.forks[] | select(.fork_repo | endswith("/graphify")) | ."hold-reason" | contains($p)] | any)' scripts/upstreams.json >/dev/null || fail "graphify forks row does not name the pin"
jq -e '.[] | select(.nwo | endswith("/graphify")) | .pin_branch == "himmel-main-upstream-0.9.131"' scripts/guardrails/himmel-adapters.json >/dev/null || fail "graphify adapter pin branch is not the rebased branch"

jq -e '[.holds[] | select(.key == "bun-ci" and .current == "1.4.5")] | length == 1' scripts/upstreams/pin-holds.json >/dev/null || fail "no bun hold at 1.4.5"
grep -Fqx "1.4.5" .bun-version || fail "bun is not held at 1.4.5"
grep -Fqx "ARG BUN_VERSION=1.4.5" .github/ci-image/Dockerfile || fail "CI image bun is not 1.4.5"
grep -Fqx "BUN_VERSION=1.4.5" scripts/ci/gcp-runner-startup.sh || fail "runner startup bun is not 1.4.5"
grep -Fqx "BUN_VERSION=1.4.5" scripts/vm/ci-runner/check25-tools.sh || fail "check25 tools bun is not 1.4.5"
grep -Fq '1.4.5) echo "' scripts/machine-setup/installer-pins.sh || fail "installer pins lack a 1.4.5 sha256"

echo "graphify ${gpin:0:7} pinned and registered, bun held"
echo "EVIDENCE-CLAIM holds"
