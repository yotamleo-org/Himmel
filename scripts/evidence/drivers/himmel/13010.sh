#!/usr/bin/env bash
# evidence: every driver's declared mutation target passes the Check 25 replay, and a driver pointing past the end of a file is reported and fails the run.
# mutate: scripts/evidence/test-mutate-targets.sh::failed=$((failed + 1))
# tools: bun
# not-shown: whether a Go file still parses without its line where gofmt is missing, record.sh eligibility of each target against its own PR diff, mutant outcomes, and bash outside this platform (https://www.gnu.org/software/bash/manual/)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:?}" || exit 2

check=scripts/evidence/test-mutate-targets.sh
[[ -f $check ]] || fail "no mutation-target verifier in this tree"

out=$(bash "$check" 2>&1)
rc=$?
printf '%s\n' "$out"
[[ $rc -eq 0 ]] || fail "a declared mutation target does not resolve"

w="$(mktemp -d "${TMPDIR:?}/ev-13010.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
tar --exclude=./.git --exclude="${w##*/}" -cf - . | tar -xf - -C "$w" || exit 2
out=$(MUTATE_TARGETS_ROOT="$w" bash "$check" 2>&1)
rc=$?
printf '%s\n' "$out"
[[ $out == *", 0 left to the nightly run"* ]] || fail "some targets were not checked"
[[ $rc -eq 0 ]] || fail "a target that the first run left out does not resolve"

mkdir -p "$w/scripts/evidence/drivers/planted" || exit 2
printf '# mutate: %s:999999\n' "$check" > "$w/scripts/evidence/drivers/planted/1.sh" || exit 2
out=$(MUTATE_TARGETS_ROOT="$w" bash "$check" 2>&1)
rc=$?
printf '%s\n' "$out"
[[ $out == *"FAIL scripts/evidence/drivers/planted/1.sh"* ]] || fail "the broken target was not reported"
[[ $rc -ne 0 ]] || fail "the broken target did not fail the run"

echo "EVIDENCE-CLAIM holds"
