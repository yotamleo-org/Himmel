#!/usr/bin/env bash
# evidence: a test built on the made-up home stays inside it, and the offline commit-and-push suite lets a good commit through, refuses a bad subject, a push to main and a push without either attestation, and goes red when the push-to-main check is broken (https://github.com/yotamleo-org/Himmel)
# not-shown: GitHub and the network, for which a scratch remote and stand-in programs stand (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/testing/testlib-made-up-home.sh::tar -xf "$MUH_ROOT/seed.tar" -C "$MUH_REPO" || return 1
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
suite=scripts/testing/test-flow-commit-push.sh
grep -qF "$suite" "$tree/scripts/ci/suite-tiers.tsv" || fail "no tier row for the commit-and-push suite at this ref"
[ -f "$tree/$suite" ] || fail "no commit-and-push suite at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-10512.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
own="$w/own"
mkdir -p "$own" "$w/h" || fail "fixture folders"
export HOME="$w/h"
cp -R "$tree/scripts" "$own/" || fail "fixture copy"
cp "$tree/.pre-commit-config.yaml" "$own/" || fail "fixture copy of the hook list"
g() { git -C "$own" -c user.name=t -c user.email=t -c core.hooksPath=/dev/null "$@"; }
commit_own() { g add .pre-commit-config.yaml scripts/testing scripts/lib scripts/hooks scripts/guardrails ':(exclude)scripts/hooks/test-*' ':(exclude)scripts/lib/test-*' ':(exclude)scripts/guardrails/test-*' &&g commit -qm "$1"; }
{ git init -q -b main "$own" && commit_own base; } || fail "fixture repo"

run() { bash "$own/$1" >"$w/out" 2>&1; }

echo "1. the made-up home's own rows"
run scripts/testing/test-made-up-home.sh || { grep -E '^  FAIL  ' "$w/out"; fail "the made-up home's own test is red"; }
grep -E '^(  PASS  |made-up-home: [0-9])' "$w/out"

echo "2. commit and push through the installed hooks"
run "$suite" || { grep -E '^  FAIL  |^FAIL' "$w/out"; fail "the commit-and-push suite is red without a fault"; }
grep -E '^(  PASS  |flow-commit-push: )' "$w/out"

echo "3. the push-to-main check broken"
hook="$own/scripts/hooks/check-push-target.sh"
cp "$hook" "$w/save" || fail "no push-to-main check"
TEXT='is_main_ref "$PRE_COMMIT_REMOTE_BRANCH" && block_main' awk 'index($0, ENVIRON["TEXT"]) { n++; print ""; next } { print } END { exit n == 1 ? 0 : 1 }' "$w/save" >"$hook" ||
    fail "the line to break is not there exactly once"
commit_own broken || fail "fixture commit of the broken check"
rc=0
run "$suite" || rc=$?
echo "exit $rc"
{ [ "$rc" -ne 0 ] && grep -qF '  FAIL  R3 the push to main moved origin/main' "$w/out"; } || fail "the planted fault was not caught"
echo "   red row: R3 the push to main moved origin/main"
echo "EVIDENCE-CLAIM holds"
