#!/usr/bin/env bash
# evidence: the worker nice recipe renders agy and copilot at nice 10 and neutralizes the CachyOS shell rules without forcing nice 0.
# mutate: scripts/station-ops/cgroup-units.sh:127
# not-shown: a live ananicy-cpp daemon renicing a real agy process, which the sandbox does not run
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

out="$(bash scripts/station-ops/cgroup-units.sh nice-recipe)" || fail "nice-recipe exited non-zero"
for n in agy copilot; do
    printf '%s\n' "$out" | grep -qF "{ \"name\": \"$n\", \"type\": \"Himmel-worker\", \"nice\": 10 }" || fail "no nice 10 worker rule for $n"
done
for n in bash zsh fish; do
    printf '%s\n' "$out" | grep -qF "{ \"name\": \"$n\" }" || fail "no name-only shell rule for $n"
done
if printf '%s\n' "$out" | grep -q '"nice": 0'; then fail "a rule forces nice 0"; fi
if printf '%s\n' "$out" | grep -q '"nice": -'; then fail "a rule renders a negative nice"; fi
echo "EVIDENCE-CLAIM holds"
exit 0
