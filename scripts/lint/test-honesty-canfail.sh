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
# shellcheck disable=SC2317,SC2329 # invoked by the EXIT trap
cleanup() { if [ -n "$REPO" ]; then rm -rf -- "$REPO"; fi; }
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
    rc_is "H2 refuses an if whose every branch passes" 1
    has "H2 names the line" 't/test-bothpass.sh:3 every branch of this if passes'
    lint --files t/test-onefails.sh
    rc_is "H2 passes a branch that leaves non-zero" 0
else
    echo "SKIP H2: shfmt not on PATH"
fi

if [ "$(uname -s)" = Linux ] && command -v bwrap >/dev/null 2>&1 && command -v prlimit >/dev/null 2>&1; then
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
    fi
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
    lint --run --files t/test-sourced.sh
    hasnt "a sourced file does not end the test with 0" 'green'
    lint --run --files t/test-doc.sh
    hasnt "H3 passes a text check that goes red on an empty file" 'green'
    has "H4 counts the rows that still pass" 'for the review: 1 of 2 rows of t/test-doc.sh pass with doc.md broken'
    lint --run --files t/test-writes-tree.sh
    has "a test that writes outside scratch is not judged" 't/test-writes-tree.sh: not run in the sandbox'
    if [ -e "$REPO/written-here" ]; then fail "nothing is written to the checkout"; else pass "nothing is written to the checkout"; fi

    sed -i.bak 's/^const H3_REFUSES = false;/const H3_REFUSES = true;/' "$REPO/scripts/lint/honesty-canfail.mjs" # gnu-ok: -i with a suffix works on BSD and GNU
    lint --run --files t/test-own-copy.sh
    rc_is "one constant turns H3 into a refusal" 1
else
    echo "SKIP H3 and H4: needs Linux with bubblewrap"
fi

echo ""
echo "$PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
