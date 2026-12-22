#!/usr/bin/env bash
# evidence: Two T3 sub-chief shards retire at once; restarting one clears only its own succession duty and keeps its pending approval, the other stays retiring with its attempt count, and approvals are counted per shard with a taken one no longer counting
# verify: feature
# mutate: scripts/handover/chief-kit/shard_state.py::s['retiring'] = False
# not-shown: live delivery to a real T3 sub-chief thread on a VM (https://github.com/pingdotgg/t3code), which this local state-transition driver does not reach
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="${EVIDENCE_REPO:-$(pwd)}"
KIT="$ROOT/scripts/handover/chief-kit"
SS="$KIT/shard_state.py"
[ -f "$SS" ] || fail "no shard_state.py at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13017.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
doc="$w/chief.md"

rows() { python3 -I "$SS" rows --doc "$doc" 2>&1; }
field() { printf '%s\n' "$1" | awk -F'\t' -v s="$2" -v n="$3" '$1 == s { print $n }'; }

{
    printf '# chief\n\n## Results (newest at the bottom)\n'
    printf -- '- 10:30 SUBCHIEF-RETIRING shard=alpha handoff=/h/alpha.md\n'
    printf -- '- 10:30 SUBCHIEF-RETIRING shard=beta handoff=/h/beta.md\n'
    printf -- '- 10:31 SHARD-APPROVAL shard=alpha pr=11\n'
    printf -- '- 10:40 SUBCHIEF-STARTED t-alpha shard=alpha\n'
} > "$doc"

echo "1. shard_state.py rows after alpha restarts while beta is still retiring"
out="$(rows)"
printf '%s\n' "$out" | sed 's/^/   /'
bad=""
[ "$(field "$out" alpha 2)" = 0 ] || bad="$bad alpha-still-retiring"
[ "$(field "$out" beta 2)" = 1 ] || bad="$bad beta-cleared-by-alpha-restart"
[ "$(field "$out" alpha 5)" = 1 ] || bad="$bad alpha-approval-lost-on-restart"
[ "$(field "$out" beta 5)" = 0 ] || bad="$bad beta-got-alpha-approval"

echo "2. a second retire of beta before any start is its second attempt; a start resets it"
printf -- '- 10:45 SUBCHIEF-RETIRING shard=beta handoff=/h/beta.md\n' >> "$doc"
out="$(rows)"
[ "$(field "$out" beta 3)" = 2 ] || bad="$bad beta-attempts-not-counted"
printf -- '- 10:50 SUBCHIEF-STARTED t-beta shard=beta\n' >> "$doc"
out="$(rows)"
[ "$(field "$out" beta 2)/$(field "$out" beta 3)" = 0/0 ] || bad="$bad beta-start-did-not-reset"

echo "3. approvals count per shard; a taken one stops counting"
{
    printf -- '- 11:01 SHARD-APPROVAL shard=alpha pr=12\n'
    printf -- '- 11:02 SHARD-APPROVAL shard=alpha pr=13\n'
    printf -- '- 11:03 SHARD-APPROVAL shard=beta pr=21\n'
} >> "$doc"
out="$(rows)"
echo "   alpha=$(field "$out" alpha 5) beta=$(field "$out" beta 5)"
[ "$(field "$out" alpha 5)" = 3 ] || bad="$bad alpha-approvals-miscounted"
[ "$(field "$out" beta 5)" = 1 ] || bad="$bad beta-approvals-summed-with-alpha"
printf -- '- 11:05 SHARD-APPROVAL-TAKEN shard=alpha pr=12\n' >> "$doc"
out="$(rows)"
[ "$(field "$out" alpha 5)" = 2 ] || bad="$bad taken-approval-still-counts"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
