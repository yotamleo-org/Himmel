#!/usr/bin/env bash
# evidence: Prepublish refuses the retired mutate flag, and the one evidence verifier prints its policy verdict for a touched fix driver with a verify header and no mutate header: a refusal naming the missing mutate header.
# verify: fix
# mutate: scripts/evidence/verify.py::if cls in ('fix', 'feature', 'refactor') and 'mutate' not in headers
# not-shown: the recorded Before, After and mutant sides of a real driver, which need nested bubblewrap (https://github.com/containers/bubblewrap) and are proven by scripts/evidence/test-verify.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
. "$repo/scripts/lib/prim.sh" || fail "no scratch helper"
w=$(tmpdir) || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
export HOME="$w"
git init -q -b main "$w/pr" || fail "no fixture repository"
git -C "$w/pr" -c user.name=Fixture -c user.email=fixture commit -q --allow-empty -m base || fail "no fixture commit"
git -C "$w/pr" update-ref refs/remotes/origin/main HEAD || fail "no fixture default branch"
git -C "$w/pr" checkout -q -b topic || fail "no fixture branch"

echo "1. pr-check-prepublish.sh check --mutate scripts/x.sh:1"
out="$(cd "$w/pr" && HIMMEL_REPO="$repo" bash "$repo/scripts/cr/pr-check-prepublish.sh" check --mutate scripts/x.sh:1 2>&1)"
rc=$?
printf '%s\n' "$out"
echo "   exit $rc"
case "$out" in *"--mutate is retired"*) ;; *) fail "prepublish still takes the mutate flag" ;; esac

cd "$repo" || fail "no checkout"
[ -f scripts/evidence/verify.py ] || fail "no unified verifier at this ref"

echo "2. python3 -I scripts/evidence/verify.py --explain-policy --class fix --touched yes --headers verify"
out="$(python3 -I scripts/evidence/verify.py --explain-policy --class fix --touched yes --headers verify 2>&1)"
rc=$?
printf '%s\n' "$out"
echo "   exit $rc"

[ "$out" = "fail: touched fix driver has no # mutate:" ] || fail "the policy verdict is not the missing-mutate refusal"
echo "EVIDENCE-CLAIM holds"
