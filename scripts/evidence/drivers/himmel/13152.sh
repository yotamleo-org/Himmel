#!/usr/bin/env bash
# evidence: the graphify fork pin names the rebased fork tip, the registry rows agree with it.
# verify: fix
# mutate: scripts/lib/graphify-bin.sh::GRAPHIFY_FORK_REF:-194e1d
# not-shown: the fork tag on GitHub, the fork suite, a real install of graphify and the ast-grep download (https://github.com/ast-grep/ast-grep)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

gpin=$(sed -n 's/.*GRAPHIFY_FORK_REF:-\([0-9a-f]*\)}.*/\1/p' scripts/lib/graphify-bin.sh)
[ "${#gpin}" -eq 40 ] || fail "graphify pin is not a full commit sha"
case "$gpin" in 194e1d*) ;; *) fail "graphify pin does not start with 194e1d" ;; esac

jq -e --arg p "$gpin" '
  (.entries[] | select(.name == "graphify")
    | .synced_base == "0.9.131"
      and (.fork.note | startswith("The pin is " + $p)))' scripts/upstreams.json >/dev/null || fail "graphify registry row does not match the pin"
jq -e --arg p "$gpin" '
  ([.forks[] | select(.fork_repo | endswith("/graphify")) | ."hold-reason" | contains($p)] | any)' scripts/upstreams.json >/dev/null || fail "graphify forks row does not name the pin"
jq -e '.[] | select(.nwo | endswith("/graphify")) | .pin_branch == "himmel-main-upstream-0.9.131"' scripts/guardrails/himmel-adapters.json >/dev/null || fail "graphify adapter pin branch is not the rebased branch"

echo "graphify ${gpin:0:7} pinned and registered"
echo "EVIDENCE-CLAIM holds"
