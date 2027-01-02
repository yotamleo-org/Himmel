#!/usr/bin/env bash
# evidence: the check of the guarded files passes with and without a built Jira tool, and still fails when a listed script starts the tool by a relative path
# verify: fix
# mutate: scripts/cr/test-cr-guarded-closure.sh::scripts/handover/chief-kit/cr-disposition.sh::dirname
# not-shown: a really built Jira tool, whose place one empty index.js takes here (https://nodejs.org/api/modules.html)
set -uo pipefail

setup() { echo "setup: $1"; exit 2; }
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
suite=scripts/cr/test-cr-guarded-closure.sh
gate=scripts/handover/chief-kit/cr-disposition.sh
[ -f "$suite" ] && [ -f "$gate" ] || setup "the check or cr-disposition.sh is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-13640.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
tar --exclude=./.git --exclude=node_modules --exclude=./scripts/jira/dist -cf - . | tar -xf - -C "$w" || setup "cannot copy the checkout"

run() {
  rc=0
  bash "$w/$suite" > "$w/out" 2>&1 || rc=$?
  grep -q '^test-cr-guarded-closure: ' "$w/out" || setup "the check did not reach its end"
  echo "$1: exit $rc"
  sed -n 's/^FAIL/  &/p' "$w/out" | cut -c1-300
}

run "no built tool"
[ "$rc" -eq 0 ] || fail "the check is red without a built tool"

other=scripts/guardrails/lib.sh
echo 'node scripts/jira/dist/index.js' >> "$w/$other" || setup "cannot change $other"
run "no built tool, a script without an entry starts it"
{ [ "$rc" -ne 0 ] && [ "$(grep '^FAIL' "$w/out" | grep -vc '^FAIL: with a built scripts/jira/dist .*scripts/guardrails/lib\.sh')" -eq 0 ]; } || fail "a script without an entry is not named by the new row alone"
cp "$other" "$w/$other" || setup "cannot restore $other"

mkdir -p "$w/scripts/jira/dist" || setup "cannot make the folder"
: > "$w/scripts/jira/dist/index.js" || setup "cannot write the stand-in"
run "built tool"
[ "$rc" -eq 0 ] || fail "the check is red as soon as the tool is built"

sed 's#[$](dirname "[$]common")/scripts/jira/dist#./scripts/jira/dist#' "$gate" > "$w/$gate" || setup "cannot change cr-disposition.sh"
cmp -s "$gate" "$w/$gate" && setup "cr-disposition.sh was not changed"
run "built tool, started by a relative path"
{ [ "$rc" -ne 0 ] && grep -q '^FAIL: DIST_PRIMARY pin .*scripts/handover/chief-kit/cr-disposition\.sh' "$w/out"; } || fail "a start by a relative path is not caught"

echo "EVIDENCE-CLAIM holds"
exit 0
