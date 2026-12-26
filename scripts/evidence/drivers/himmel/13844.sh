#!/usr/bin/env bash
# evidence: the Status page server's path suite starts the real server on a made-up state folder and passes, and it goes red for each of five faults planted in the server: a builder, the merged pull requests, a damaged ledger, the tickets, and the token check (https://github.com/yotamleo-org/Himmel)
# not-shown: the live T3 store, Jira copy and GitHub, for which made-up files and a stand-in gh stand (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/testing/testlib-made-up-home.sh::tar -xf "$MUH_ROOT/seed.tar" -C "$MUH_REPO" || return 1
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
suite=scripts/config-ui/tests/test-status-page-flow.sh
grep -qF "$suite" "$tree/scripts/ci/suite-tiers.tsv" || fail "no tier row for the path suite of the server's answers at this ref"
[ -f "$tree/$suite" ] || fail "no path suite for the server's answers at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13844.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
own="$w/own"
mkdir -p "$own" "$w/h" || fail "fixture folders"
export HOME="$w/h"
cp -R "$tree/scripts" "$own/" || fail "fixture copy"
{ mkdir -p "$own/marketplace/plugins" && cp -R "$tree/marketplace/plugins/himmel-bus" "$own/marketplace/plugins/"; } || fail "fixture copy of himmel-bus"
g() { git -C "$own" -c user.name=t -c user.email=t -c core.hooksPath=/dev/null "$@"; }
{ git init -q -b main "$own" && g add scripts/testing && g commit -qm base; } || fail "fixture repo"

run_suite() { bash "$own/$suite" >"$w/out" 2>&1; }

echo "1. the suite on the server as it is"
rc=0
run_suite || rc=$?
grep -E '^  (PASS|FAIL)  ' "$w/out"
[ "$rc" -eq 0 ] || { tail -n 20 "$w/out"; fail "the suite is red without a fault (exit $rc)"; }

plant() {
    local name="$1" file="$own/$2" text="$3" red="$4" rc=0
    cp "$file" "$w/save" || fail "$name: no file $2"
    TEXT="$text" awk 'index($0, ENVIRON["TEXT"]) { n++; print ""; next } { print } END { exit n == 1 ? 0 : 1 }' "$w/save" >"$file" ||
        fail "$name: the line to break is not there exactly once"
    run_suite || rc=$?
    cp "$w/save" "$file" || fail "$name: restore"
    echo "$name: exit $rc"
    { [ "$rc" -ne 0 ] && grep -qF "  FAIL  $red" "$w/out"; } || fail "$name: the planted fault was not caught"
    echo "   red row: $red"
}

plant "2. no session joins its ticket" scripts/config-ui/status-model.ts 'for (const k of new Set(keys)) of.set(' "builder: the ticket with a builder"
plant "3. the main branch's log is not read" scripts/config-ui/status-history.ts 'of = mergedOf(log, project);' "merged:"
plant "4. a damaged ledger line is passed over" scripts/config-ui/status-reader.ts 'if (damaged) throw new Error(' "broken state file"
plant "5. no ticket reaches its version" scripts/config-ui/status-model.ts 'push(keysOf, v, key);' "tickets:"
plant "6. the token is not asked for" scripts/config-ui/server.ts 'if (!session && !sameToken(' "token:"
echo "EVIDENCE-CLAIM holds"
