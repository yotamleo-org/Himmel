#!/usr/bin/env bash
# evidence: today's policy script reads a guard list of the wrong form in config.json as a broken file, as the Go program does, and the program verifies a helper a check starts through a second folder variable.
# not-shown: that the program runs no check of a chain unless every one verifies, and its deadline on an open input, stubbed out here because the sandbox has no module cache; those Go tests run in the Core CI workflow. A live session, because no hook table calls the program yet, and macOS. Before this change the policy test has no rows for the guard lists, so there it fails by their absence. Requires Go from core/go.mod, Node and Git. (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/lib/policy.mjs::objects.some(value
# billed-exempt: the repository's policy test and a local go test with the standard library only
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/test-policy.sh ] || fail "no policy test at this ref"
[ -d core/internal/integrity ] || fail "no core/internal/integrity at this ref"
for tool in go node git; do
    command -v "$tool" >/dev/null 2>&1 || { echo "setup: $tool is required" >&2; exit 2; }
done
bad=""

echo "== a guard list of the wrong form"
out="$(bash scripts/lib/test-policy.sh 2>&1)"
rc=$?
got=0
for row in "non-object guard list -> invalid" "non-object workflow guard list -> invalid" "null guard lists -> default"; do
    case "$out" in *"PASS guard lists: $row"*) got=$((got + 1)) ;; esac
done
echo "   policy test: $got of 3 rows pass, exit $rc"
[ "$got" -eq 3 ] || bad="$bad policy-rows"
[ "$rc" -eq 0 ] || bad="$bad policy-rc$rc"

echo "== helpers behind a second folder variable"
out="$(cd core && GOTOOLCHAIN=local GOPROXY=off go test -gcflags=runtime=-dwarf=false -count=1 -v -run '^TestHelperSecondVar$' ./internal/integrity 2>&1)"
rc=$?
case "$out" in *"--- SKIP"*) fail "the test was skipped" ;; esac
case "$out" in
    *"--- PASS: TestHelperSecondVar "*) echo "   integrity: 1 of 1 pass" ;;
    *) echo "   integrity: 0 of 1 pass"; bad="$bad integrity" ;;
esac
[ "$rc" -eq 0 ] || bad="$bad integrity-rc$rc"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
