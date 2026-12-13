#!/usr/bin/env bash
# evidence: the chief's Telegram reply path runs the scope-pushback check, and the CI entry runs the knockout gate, which catches a change no suite notices
# not-shown: a live chief reply over Telegram, a live pull_request run of the Knockout gate workflow, and the four scripts left for the next slice
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

echo "chief reply path: scope change answered with and without Cost: and Split:"
bun test scripts/telegram/chief-route.test.ts -t 'pushback check' || fail "the reply path does not flag the missing lines"

echo "knockout gate through its CI entry: a change no suite notices"
src="$PWD"
w="$(mktemp -d "${HOME:?}/ev-12502.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/repo/scripts/cr" "$w/repo/.github/workflows" "$w/tmp" || fail "fixture folders"
cp "$src/scripts/cr/impacted-suites.sh" "$src/scripts/cr/anchor-handoff.sh" "$w/repo/scripts/cr/" || fail "fixture selector"
cp "$src/.github/workflows/ci.yml" "$w/repo/.github/workflows/" || fail "fixture workflow"
commit() { git -C "$w/repo" add -A && git -C "$w/repo" -c user.name=ev -c user.email=ev@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm "$1"; }
git init -q "$w/repo" || fail "fixture repo"
echo broken > "$w/repo/value.txt"
commit base || fail "base commit"
echo fixed > "$w/repo/value.txt"
echo 'exit 0 # value.txt is not tested' > "$w/repo/test-value.sh"
commit vacuous || fail "change commit"
gate() { (cd "$w/repo" && TMPDIR="$w/tmp" HIMMEL_TMP_ROOT="$w/tmp" bash "$src/scripts/ci/knockout-ci.sh" "$@" HEAD~1..HEAD 2>&1); }
rc=0; out="$(gate)" || rc=$?
printf '%s\n' "$out" | grep -E '^knockout-gate:'
[ "$rc" -eq 1 ] || fail "the gate did not fail a vacuous change (exit $rc)"
printf '%s\n' "$out" | grep -q 'knockout-gate: all-green' || fail "no suite ran and missed the change"
out="$(gate --warn)" || fail "report mode did not exit 0"
printf '%s\n' "$out" | grep -E '^::warning title=knockout gate::' || fail "report mode printed no warning"
grep -F 'bash scripts/ci/knockout-ci.sh --warn' "$src/.github/workflows/knockout-gate.yml" || fail "the workflow does not run the CI entry"
echo "EVIDENCE-CLAIM holds"
exit 0
