#!/usr/bin/env bash
# Smoke test for scripts/lib/user-slug.sh.
#
# Covers:
#   1. $USER_SLUG set -> resolver returns its value.
#   2. $USER_SLUG unset + git config user.name set -> slugified return.
#   3. $USER_SLUG unset + git config slugifies special chars to dashes.
#   4. $USER_SLUG unset + git config missing -> rc=2, helpful stderr.
#   5. user_slug_verify prints the source on stderr + value on stdout.
#   6. Empty USER_SLUG falls through to git config (treated as unset).
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$SCRIPT_DIR/lib/user-slug.sh"

PASS=0; FAIL=0; TMP_ROOT=""
# shellcheck disable=SC2329,SC2317
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }
assert_eq() {
    local n="$1" want="$2" got="$3"
    if [ "$want" = "$got" ]; then pass "$n"; else fail "$n" "want='$want' got='$got'"; fi
}
assert_contains() {
    local n="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then pass "$n"; else fail "$n" "missing: $needle"; fi
}

TMP_ROOT=$(mktemp -d)
if command -v cygpath >/dev/null 2>&1; then TMP_ROOT=$(cygpath -m "$TMP_ROOT"); fi

ISOLATED_HOME="$TMP_ROOT/home"
mkdir -p "$ISOLATED_HOME"
export HOME="$ISOLATED_HOME"
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM 2>/dev/null || true

gh() {
    if [ "$1" = "api" ] && [ "$2" = "user" ]; then
        if [ -n "${STUB_GH_LOGIN:-}" ]; then printf '%s' "$STUB_GH_LOGIN"; return 0; fi
        return 1
    fi
    return 1
}
export -f gh

REPO="$TMP_ROOT/repo"
git init -q "$REPO"
( cd "$REPO" && git config user.email "test@test.com" )
git -C "$REPO" remote add origin https://github.com/test/test.git

resolve() {
    (
        # shellcheck disable=SC2030,SC2031,SC2164
        cd "$REPO" || exit 99
        # shellcheck source=lib/user-slug.sh
        # shellcheck disable=SC1090,SC1091
        . "$LIB"
        user_slug
    )
}

echo "TEST: USER_SLUG env var set -> resolver returns it"
( cd "$REPO" && { git config --unset user.name 2>/dev/null || true; } )
out=$(USER_SLUG=alice resolve 2>/dev/null) && rc=0 || rc=$?
assert_eq "rc=0 with env" "0" "$rc"
assert_eq "value matches env" "alice" "$out"

echo "TEST: USER_SLUG unset + git config set -> slugified return"
( cd "$REPO" && git config user.name "Bob Marley" )
out=$(USER_SLUG='' resolve 2>/dev/null) && rc=0 || rc=$?
assert_eq "rc=0 from git config" "0" "$rc"
assert_eq "slugified Bob Marley -> bob-marley" "bob-marley" "$out"

echo "TEST: special chars slugify to dashes"
( cd "$REPO" && git config user.name "Carol O'Brien-Smith (test)" )
out=$(USER_SLUG='' resolve 2>/dev/null) && rc=0 || rc=$?
assert_eq "rc=0" "0" "$rc"
assert_eq "complex name slug" "carol-o-brien-smith-test" "$out"

echo "TEST: env unset + git config missing -> rc=2"
( cd "$REPO" && { git config --unset user.name 2>/dev/null || true; } )
# shellcheck disable=SC2030,SC2031
out=$(USER_SLUG='' bash -c "set -uo pipefail; cd '$REPO'; . '$LIB'; user_slug_verify" 2>&1) && rc=0 || rc=$?
assert_eq "rc=2" "2" "$rc"
assert_contains "stderr explains" "cannot resolve" "$out"
assert_contains "stderr suggests USER_SLUG"   "USER_SLUG"     "$out"
assert_contains "stderr suggests git config"  "git config"    "$out"

echo "TEST: user_slug_verify prints source on stderr"
( cd "$REPO" && git config user.name "Dora The Explorer" )
out=$(USER_SLUG='' bash -c "set -uo pipefail; cd '$REPO'; . '$LIB'; user_slug_verify" 2>&1) && rc=0 || rc=$?
assert_eq "verify rc=0" "0" "$rc"
assert_contains "verify mentions git config source" "git config user.name" "$out"
assert_contains "verify reports slug" "dora-the-explorer" "$out"

out=$(USER_SLUG=elena bash -c "set -uo pipefail; cd '$REPO'; . '$LIB'; user_slug_verify" 2>&1) && rc=0 || rc=$?
assert_eq "verify env rc=0" "0" "$rc"
assert_contains "verify mentions env source" "\$USER_SLUG env" "$out"
assert_contains "verify reports env value"   "elena"            "$out"

echo "TEST: empty USER_SLUG falls through"
( cd "$REPO" && git config user.name "Fred" )
out=$(USER_SLUG='' resolve 2>/dev/null) && rc=0 || rc=$?
assert_eq "empty env rc=0" "0" "$rc"
assert_eq "empty env -> git" "fred" "$out"

echo "TEST: gh api user login -> slugified, preferred over git config"
( cd "$REPO" && git config user.name "Should Not Win" )
out=$(USER_SLUG='' STUB_GH_LOGIN='Octocat-Hub' resolve 2>/dev/null) && rc=0 || rc=$?
assert_eq "gh source rc=0" "0" "$rc"
assert_eq "gh login slugified, beats git config" "octocat-hub" "$out"

echo "TEST: user_slug_verify reports the gh source"
out=$(USER_SLUG='' STUB_GH_LOGIN='Octocat-Hub' bash -c "set -uo pipefail; cd '$REPO'; . '$LIB'; user_slug_verify" 2>&1) && rc=0 || rc=$?
assert_eq "verify gh rc=0" "0" "$rc"
assert_contains "verify mentions forge source" "forge username via github CLI" "$out"
assert_contains "verify reports gh slug" "octocat-hub" "$out"

echo "TEST: user_slug_verify severity label"
( cd "$REPO" && { git config --unset user.name 2>/dev/null || true; } )
# shellcheck disable=SC2030,SC2031
out=$(USER_SLUG='' bash -c "set -uo pipefail; cd '$REPO'; . '$LIB'; user_slug_verify" 2>&1) && rc=0 || rc=$?
assert_eq "default severity still rc=2" "2" "$rc"
assert_contains "default severity is ERR" "ERR user-slug: cannot resolve" "$out"
# shellcheck disable=SC2030,SC2031
out=$(USER_SLUG='' bash -c "set -uo pipefail; cd '$REPO'; . '$LIB'; user_slug_verify WARN" 2>&1) && rc=0 || rc=$?
assert_eq "WARN severity still rc=2" "2" "$rc"
assert_contains "WARN severity relabels the diagnostic" "WARN user-slug: cannot resolve" "$out"
assert_contains "WARN keeps the remedies" "gh auth login" "$out"
if grepq "$out" -F -- "ERR user-slug"; then
    fail "WARN must not also print the ERR label"
else
    pass "WARN replaces the ERR label rather than adding to it"
fi

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
[ "$FAIL" -gt 0 ] && exit 1 || exit 0
