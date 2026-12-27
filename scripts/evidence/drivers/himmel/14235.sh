#!/usr/bin/env bash
# evidence: An installed Hermes no longer turns a terminal into an agent's: a terminal that only has the variables of the installation counts as the person's own, while a shell that a Hermes session started is still refused.
# verify: fix
# not-shown: a live Hermes (https://github.com/NousResearch/hermes-agent) starting that shell; the session variable is set by hand here.
# mutate: scripts/himmelctl/lib/operator-gate.js::'HERMES_*',
set -uo pipefail

# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || exit 2
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

gate="$PWD/scripts/himmelctl/lib/operator-gate.js"
[ -f "$gate" ] || fail "no gate at this ref"
installed="$w/user/installed-hermes"
mkdir -p "$installed"
ask='const r = require(process.argv[1]).check(); console.log(r.ok ? "person" : "agent: " + r.reasons.join("; "))'

echo "1. a terminal with only the installed Hermes's variables"
own="$(env -i PATH="$PATH" HOME="$w/user" HERMES_HOME="$installed" HERMES_DIR="$installed" node -e "$ask" "$gate" 2>&1)"
printf '%s\n' "$own"

echo "2. a shell of its own, started with the variables of a Hermes session"
# shellcheck disable=SC2016
session="$(env -i PATH="$PATH" HOME="$w/user" HERMES_HOME="$installed" HERMES_TURN_LINEAGE=1 bash -c 'node -e "$1" "$2"; :' _ "$ask" "$gate" 2>&1)"
printf '%s\n' "$session"

grep -qx 'person' <<< "$own" || fail "a terminal with an installed Hermes is taken for an agent's"
grep -q '^agent: env marker HERMES_TURN_LINEAGE' <<< "$session" || fail "a shell a Hermes session started is taken for a person's"
echo "EVIDENCE-CLAIM holds"
