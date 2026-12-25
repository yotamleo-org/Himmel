#!/usr/bin/env bash
# Promise: the honesty lint reports a new test that cannot fail and passes its good twin.
# Tests: scripts/lint/honesty-canfail.mjs
# Deterministic: no fixed wait, no network, scratch repo, a skip prints SKIP.
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/fixture-tempdir.sh"

PASSED=0
FAILED=0
REPO=""
OUTSIDE=""
# shellcheck disable=SC2317,SC2329 # invoked by the EXIT trap
cleanup() {
    if [ -n "$REPO" ]; then rm -rf -- "$REPO"; fi
    if [ -n "$OUTSIDE" ]; then rm -rf -- "$OUTSIDE"; fi
}
trap cleanup EXIT

pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); echo "     rc=$RC"; printf '%s\n' "$OUT" | sed 's/^/     /'; }
has() { case "$OUT" in *"$2"*) pass "$1" ;; *) fail "$1 (missing: $2)" ;; esac; }
hasnt() { case "$OUT" in *"$2"*) fail "$1 (present: $2)" ;; *) pass "$1" ;; esac; }
rc_is() { if [ "$RC" = "$2" ]; then pass "$1"; else fail "$1 (want rc $2)"; fi; }

put() {
    mkdir -p "$REPO/$(dirname "$1")"
    cat > "$REPO/$1"
}

lint() {
    OUT=$(cd "$REPO" && HONESTY_BASE=HEAD node scripts/lint/honesty-canfail.mjs "$@" 2>&1 </dev/null)
    RC=$?
}

REPO=$(fixture_mktemp_dir) || exit 1
git init -q "$REPO" || exit 1
git -C "$REPO" config user.name suite
git -C "$REPO" config user.email suite@example.invalid
git -C "$REPO" config commit.gpgsign false
for f in scripts/lint/honesty-canfail.mjs scripts/lanes/skill-cost.mjs scripts/lib/sandbox-run.sh; do
    mkdir -p "$REPO/$(dirname "$f")"
    cp "$REPO_ROOT/$f" "$REPO/$f" || exit 1
done
put tool.sh <<'EOF'
#!/usr/bin/env bash
greet() { echo "hello $1"; }
if [ "${BASH_SOURCE[0]}" = "$0" ]; then greet "$1"; fi
EOF
put doc.md <<'EOF'
the word is here
EOF
put old/test-old.sh <<'EOF'
echo "PASS old"
EOF
git -C "$REPO" add -A && git -C "$REPO" commit -q -m base || exit 1

put t/test-noheader.sh <<'EOF'
echo "PASS x"
EOF
put t/test-header.sh <<'EOF'
# Tests: tool.sh
out=$(bash tool.sh bob)
if [ "$out" = "hello bob" ]; then echo "PASS greets"; else echo "FAIL greets"; exit 1; fi
EOF
put t/test-names-a-test.sh <<'EOF'
# Tests: old/test-old.sh
echo "PASS x"
EOF
lint --files t/test-noheader.sh
rc_is "H1 refuses an added test with no Tests: line" 1
has "H1 says what to add" 't/test-noheader.sh has no "# Tests: <path>" line'
lint --files t/test-names-a-test.sh
rc_is "H1 refuses a Tests: line that names a test" 1
lint --files t/test-header.sh
rc_is "H1 passes the twin that names its file" 0
lint --files old/test-old.sh
rc_is "an unchanged test is not judged" 0

judged() {
    OUT=$(cd "$REPO" && HONESTY_BASE=$1 HONESTY_HEAD=$2 node scripts/lint/honesty-canfail.mjs --files t/test-noheader.sh 2>&1 </dev/null)
    RC=$?
}
git -C "$REPO" rm -q --cached scripts/lint/honesty-canfail.mjs || exit 1
WITHOUT=$(git -C "$REPO" write-tree) || exit 1
git -C "$REPO" reset -q -- scripts/lint/honesty-canfail.mjs || exit 1
OLD=$(git -C "$REPO" commit-tree "$WITHOUT" -m old) || exit 1
MAIN=$(git -C "$REPO" commit-tree "HEAD^{tree}" -p "$OLD" -m main) || exit 1
judged "$MAIN" "$OLD"
rc_is "H1 does not refuse a branch cut before the check" 0
has "H1 still prints its line there" 'note: t/test-noheader.sh has no "# Tests: <path>" line'
judged "$MAIN" "$MAIN"
rc_is "H1 refuses once the branch has taken main in" 1
judged "$OLD" HEAD
rc_is "H1 refuses when the fork point cannot be read" 1

if command -v shfmt >/dev/null 2>&1; then
    put t/test-bothpass.sh <<'EOF'
# Tests: tool.sh
pass() { echo "PASS $1"; }
if bash tool.sh x; then
    pass "greets"
else
    pass "greets anyway"
fi
EOF
    put t/test-onefails.sh <<'EOF'
# Tests: tool.sh
pass() { echo "PASS $1"; }
if bash tool.sh x; then pass "greets"; else echo "SKIP greets"; exit 1; fi
if bash tool.sh y; then pass "a"; elif true; then pass "b"; else fail "c"; fi
if bash tool.sh z; then pass "d" || fail_case "d"; else pass "e" || fail_case "e"; fi
EOF
    lint --files t/test-bothpass.sh
    rc_is "H2 prints and does not refuse yet" 0
    has "H2 names the line" 't/test-bothpass.sh:3 every branch of this if passes'
    lint --files t/test-onefails.sh
    rc_is "H2 passes a branch that leaves non-zero" 0
    hasnt "H2 says nothing about branches that can fail" 'every branch'
    put t/test-echopass.sh <<'EOF'
# Tests: tool.sh
if bash tool.sh x; then echo "PASS a"; else echo "PASS b"; fi
EOF
    put t/test-asserts.sh <<'EOF'
# Tests: tool.sh
if bash tool.sh x; then pass "s"; assert_eq a b c; else pass "s"; assert_eq a d e; fi
EOF
    put t/test-unparsable.sh <<'EOF'
# Tests: tool.sh
if ; then
EOF
    lint --files t/test-echopass.sh
    has "H2 counts an echoed PASS as a pass" 't/test-echopass.sh:2 every branch'
    put t/test-fed.sh <<'EOF'
# Tests: tool.sh
if true; then printf 'PASS\n' | bash tool.sh x | diff - a; else printf 'PASS\n' | bash tool.sh y | diff - b; fi
EOF
    lint --files t/test-fed.sh
    hasnt "H2 does not count a PASS piped into a program" 'every branch'
    ln -s nowhere "$REPO/t/test-dangling.sh"
    lint --files t/test-dangling.sh
    rc_is "a new test that is a link to nothing is refused" 1
    has "the dead link refusal says why" 't/test-dangling.sh is a link'
    lint --files t/test-asserts.sh
    rc_is "H2 counts an assert helper as able to fail" 0
    hasnt "H2 says nothing about an assert helper" 'every branch'
    OUT=$(cd "$REPO" && OXLINT_FAIL_CLOSED=1 HONESTY_BASE=HEAD node scripts/lint/honesty-canfail.mjs --files t/test-unparsable.sh 2>&1 </dev/null); RC=$?
    rc_is "H2 refuses in CI a script it cannot parse" 1
    has "H2 says it could not parse" 't/test-unparsable.sh could not be parsed'
    ln -s test-header.sh "$REPO/t/test-linked.sh"
    lint --files t/test-linked.sh
    rc_is "a new test that is a link is refused" 1
    has "the link refusal says why" 't/test-linked.sh is a link'
else
    echo "SKIP H2: shfmt not on PATH"
fi

if [ "$(uname -s)" = Linux ] && command -v prlimit >/dev/null 2>&1; then
    OUTSIDE=$(fixture_mktemp_dir) || exit 1
    printf '#!/bin/sh\necho "bwrap: no user namespaces here" >&2\nexit 1\n' > "$OUTSIDE/bwrap"
    chmod +x "$OUTSIDE/bwrap"
    OUT=$(cd "$REPO" && PATH="$OUTSIDE:$PATH" HONESTY_BASE=HEAD node scripts/lint/honesty-canfail.mjs --run --files t/test-header.sh 2>&1 </dev/null); RC=$?
    rc_is "a sandbox that cannot start refuses nothing" 0
    has "a sandbox that cannot start is said in one line" 'the runs with the tested file broken did not run: the sandbox cannot start here'
    hasnt "and not once per test" 't/test-header.sh: not run'
    OUT=$(cd "$REPO" && PATH="$OUTSIDE:$PATH" GITHUB_ACTIONS=true HONESTY_BASE=HEAD node scripts/lint/honesty-canfail.mjs --run --files t/test-header.sh 2>&1 </dev/null); RC=$?
    has "on GitHub it is a warning annotation" '::warning::the runs with the tested file broken did not run'
    rm -rf -- "$OUTSIDE"
    OUTSIDE=""
fi

if [ "$(uname -s)" = Linux ] && (cd "$REPO" && bash scripts/lib/sandbox-run.sh -- true) >/dev/null 2>&1; then
    put t/test-own-copy.sh <<'EOF'
# Tests: tool.sh
greet() { echo "hello $1"; }
if [ "$(greet bob)" = "hello bob" ]; then echo "PASS greets"; else echo "FAIL greets"; exit 1; fi
EOF
    put t/test-status-only.sh <<'EOF'
# Tests: tool.sh
if bash tool.sh bob >/dev/null; then echo "PASS runs"; else echo "FAIL runs"; exit 1; fi
EOF
    put t/test-sourced.sh <<'EOF'
# Tests: tool.sh
. ./tool.sh
if [ "$(greet bob)" = "hello bob" ]; then echo "PASS greets"; else echo "FAIL greets"; exit 1; fi
EOF
    put t/test-doc.sh <<'EOF'
# Tests: doc.md
echo "PASS always"
grep -q "the word" doc.md || { echo "FAIL word"; exit 1; }
echo "PASS word"
EOF
    put lib.mjs <<'EOF'
export const greet = (name) => `hello ${name}`;
EOF
    put t/test-import.mjs <<'EOF'
// Tests: lib.mjs
import { test } from 'node:test';
import assert from 'node:assert';
import { greet } from '../lib.mjs';
test('greets', () => assert.equal(greet('bob'), 'hello bob'));
EOF
    lint --run --files t/test-import.mjs
    if case "$OUT" in *'not run'*) true ;; *) false ;; esac; then
        echo "SKIP the JS twin: node cannot run inside the sandbox here"
    else
        hasnt "an imported module is not broken into doing nothing" 'green'
        has "a test that imports its target is not judged" 't/test-import.mjs: not judged, it imports lib.mjs'
    fi
    put t/test-hangs.sh <<'EOF'
# Tests: tool.sh
bash tool.sh bob | grep -q . || sleep 300
EOF
    lint --run --files t/test-hangs.sh
    has "a run that hits the time limit is not counted as noticed" 't/test-hangs.sh: not judged, the run with tool.sh broken hit the time limit'
    put t/test-big-memory.sh <<'EOF'
# Tests: tool.sh
python3 -c 'bytearray(2 * 10**9)' || exit 1
bash tool.sh bob
EOF
    lint --run --files t/test-big-memory.sh
    has "a shell test without node keeps the address cap" 't/test-big-memory.sh: not run in the sandbox'
    put t/test-skips-part.sh <<'EOF'
# Tests: tool.sh
echo "PASS always"
echo "SKIP the part that calls tool.sh"
EOF
    lint --run --files t/test-skips-part.sh
    has "a test that skips a part is not judged" 't/test-skips-part.sh: not judged, it skips a part'
    put t/test-writes-tree.sh <<'EOF'
# Tests: tool.sh
touch ./written-here || exit 1
bash tool.sh bob
EOF
    lint --run --files t/test-own-copy.sh
    has "H3 reports a test that runs its own copy" 't/test-own-copy.sh is still green (1 of 1 rows) with tool.sh broken'
    rc_is "H3 prints and does not refuse yet" 0
    lint --run --files t/test-status-only.sh
    has "H3 run 2 reports a test that only checks the exit status" 't/test-status-only.sh is green when tool.sh does nothing'
    lint --run --files t/test-header.sh
    hasnt "H3 passes the twin that asserts on the output" 'green'
    hasnt "the asserting twin really ran" 'not run'
    hasnt "the asserting twin was judged" 'not judged'
    lint --run --files t/test-sourced.sh
    hasnt "a sourced file does not end the test with 0" 'green'
    hasnt "the sourced twin really ran" 'not run'
    hasnt "the sourced twin was judged" 'not judged'
    lint --run --files t/test-doc.sh
    hasnt "H3 passes a text check that goes red on an empty file" 'green'
    OUTSIDE=$(fixture_mktemp_dir) || exit 1
    : > "$OUTSIDE/target"
    ln -s "$OUTSIDE/target" "$REPO/outside.sh"
    put t/test-outside-target.sh <<'EOF'
# Tests: outside.sh
echo "PASS x"
EOF
    lint --run --files t/test-outside-target.sh
    has "a failed override is reported, not read as red" 't/test-outside-target.sh: not judged, the broken copy could not be put in place'
    lint --run --files t/test-doc.sh
    has "H4 counts the rows that still pass" 'for the review: 1 of 2 rows of t/test-doc.sh pass with doc.md broken'
    lint --run --files t/test-writes-tree.sh
    has "a test that writes outside scratch is not judged" 't/test-writes-tree.sh: not run in the sandbox'
    if [ -e "$REPO/written-here" ]; then fail "nothing is written to the checkout"; else pass "nothing is written to the checkout"; fi

    sed -i.bak 's/^const PROVEN_REFUSES = false;/const PROVEN_REFUSES = true;/' "$REPO/scripts/lint/honesty-canfail.mjs" # gnu-ok: -i with a suffix works on BSD and GNU
    lint --run --files t/test-own-copy.sh
    rc_is "one constant turns H3 into a refusal" 1
    lint --files t/test-bothpass.sh
    rc_is "the same constant turns H2 into a refusal" 1
else
    echo "SKIP H3 and H4: needs Linux with bubblewrap"
fi

echo ""
echo "$PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
