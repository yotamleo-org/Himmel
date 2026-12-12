#!/usr/bin/env bash
# evidence: required.sh decide refuses an Evidence: none reason that rests on unit tests alone, demands evidence for a runtime path outside the opt-out's scope or for an unscoped opt-out, and still accepts a scoped sandbox-limit opt-out.
# not-shown: the ready-check check 25 wiring that turns these decisions into a FAIL line, and the live ticket text
# not-shown: the legacy opt-outs on currently open PRs, which the PR body lists
set -u

RS=scripts/evidence/required.sh
if [ ! -f "$RS" ]; then
    echo "EVIDENCE-CLAIM fails: $RS is absent at this commit"
    exit 1
fi

w="$(mktemp -d "${TMPDIR:?}/ev-optout.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

bad=""
dash="$(printf '\342\200\224')"

decide() {
    printf '%s\n' "$1" > "$w/proof"
    shift
    printf '%s\n' "$@" > "$w/changed"
    out="$(bash "$RS" decide --proof "$w/proof" --changed "$w/changed" 2>&1)"
    rc=$?
    echo "   $out (exit $rc)"
}

echo "1. a behaviour PR whose opt-out says unit tests are full proof"
decide "Evidence: none $dash unit tests are full proof of this change" scripts/x/run.sh
{ [ "$rc" -eq 2 ] && case "$out" in *"names no sandbox limit"*) true ;; *) false ;; esac; } || bad="$bad unit-tests-optout-accepted"

echo "2. a later slice changes a runtime path outside the opt-out scope"
decide "Evidence: none (scope: scripts/verify/**) $dash needs nested bwrap namespaces the evidence sandbox lacks" scripts/verify/t1.sh scripts/evidence/record.sh
{ [ "$rc" -eq 0 ] && case "$out" in "evidence: required"*) true ;; *) false ;; esac; } || bad="$bad out-of-scope-path-inherits-optout"

echo "3. a legacy opt-out that names no scope, on a behaviour path"
decide "Evidence: none $dash needs nested bwrap namespaces the evidence sandbox lacks" scripts/x/run.sh
{ [ "$rc" -eq 0 ] && case "$out" in "evidence: required"*) true ;; *) false ;; esac; } || bad="$bad unscoped-optout-exempts"

echo "4. a scoped opt-out that names a sandbox limit, every runtime path inside the scope"
decide "Evidence: none (scope: scripts/verify/**) $dash needs nested bwrap namespaces the evidence sandbox lacks" scripts/verify/t1.sh docs/x.md
{ [ "$rc" -eq 0 ] && case "$out" in "evidence: not required (opt-out:"*) true ;; *) false ;; esac; } || bad="$bad legitimate-optout-refused"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
