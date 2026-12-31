#!/usr/bin/env bash
# Tests for scripts/retitle.sh: hermetic, inference is driven through the RETITLE_BRANCH seam.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/retitle.sh"

PASS=0; FAIL=0; COUNT=0; NONREPO=""

# shellcheck disable=SC2329,SC2317
cleanup() {
    if [ -n "$NONREPO" ] && [ -d "$NONREPO" ]; then rm -rf "$NONREPO" 2>/dev/null || true; fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

OUT=""; ERR=""; RC=0
run() {
    local cwd="$1" bspec="$2"; shift 2
    COUNT=$((COUNT+1))
    local of ef
    of=$(mktemp); ef=$(mktemp)
    if [ "$bspec" = UNSET ]; then
        ( cd "$cwd" && unset RETITLE_BRANCH && bash "$SCRIPT" "$@" ) >"$of" 2>"$ef"
    else
        ( cd "$cwd" && RETITLE_BRANCH="$bspec" bash "$SCRIPT" "$@" ) >"$of" 2>"$ef"
    fi
    RC=$?
    OUT=$(cat "$of"); ERR=$(cat "$ef")
    rm -f "$of" "$ef"
}

suggestion() { printf '%s\n' "$OUT" | grep '^  /rename ' | head -1 | sed 's/^  *//'; }

assert_rc()         { if [ "$RC" -eq "$1" ]; then pass "$2"; else fail "$2" "rc=$RC want $1"; fi; }
assert_suggestion() { local g; g=$(suggestion); if [ "$g" = "$1" ]; then pass "$2"; else fail "$2" "got [$g] want [$1]"; fi; }
assert_out_has()    { if grepq "$OUT" -F -- "$1"; then pass "$2"; else fail "$2" "stdout missing: $1"; fi; }
assert_err_has()    { if grepq "$ERR" -iF -- "$1"; then pass "$2"; else fail "$2" "stderr missing: $1"; fi; }
refute_suggestion_ticket() {
    local g; g=$(suggestion)
    if grepq "$g" -E '[A-Z][A-Z0-9]*-[0-9]+'; then fail "$1" "unexpected ticket in: $g"; else pass "$1"; fi
}
refute_out_has() { if grepq "$OUT" -F -- "$1"; then fail "$2" "unexpected: $1"; else pass "$2"; fi; }

NONREPO=$(mktemp -d)
if git -C "$NONREPO" rev-parse --abbrev-ref HEAD >/dev/null 2>&1; then
    echo "PRECONDITION FAILED: \$NONREPO ($NONREPO) is inside a git repo — cannot simulate not-a-git-repo"; exit 1
fi

echo "test-retitle.sh"

run "$SCRIPT_DIR" feat/acme-432-rename-session-title
assert_suggestion "/rename ACME-432 rename-session-title" "1 conventional feat branch suggestion"
assert_rc 0 "1 conventional feat branch rc 0"

run "$SCRIPT_DIR" handover/ACME-141-pr-merge
assert_suggestion "/rename ACME-141 pr-merge" "2 handover branch suggestion"
assert_rc 0 "2 handover branch rc 0"

run "$SCRIPT_DIR" feat/acme-432-x ACME-430
assert_suggestion "/rename ACME-432/ACME-430 x" "3 multi-ticket join"
assert_rc 0 "3 multi-ticket rc 0"

run "$SCRIPT_DIR" feat/abc-12-do-thing
assert_suggestion "/rename ABC-12 do-thing" "4 lowercase token uppercased + name half do-thing"
assert_rc 0 "4 lowercase rc 0"

run "$SCRIPT_DIR" main
assert_suggestion "/rename main" "5 main suggestion (no ticket)"
refute_suggestion_ticket "5 main suggestion has no ticket part"
assert_rc 3 "5 main rc 3 degraded"
assert_err_has "no ticket" "5 main WARN on stderr"

run "$SCRIPT_DIR" main ACME-500
assert_suggestion "/rename ACME-500 main" "6 arg ticket + base-branch name"
assert_rc 0 "6 arg ticket rc 0"

run "$SCRIPT_DIR" feat/acme-432-x "not-a-key!"
assert_rc 1 "7 invalid arg rc 1"
assert_err_has "usage" "7 invalid arg usage on stderr"

run "$NONREPO" ""
assert_rc 2 "8 not-a-git-repo no-args rc 2"

run "$SCRIPT_DIR" feat/ABC-1-2-rest
assert_suggestion "/rename ABC-1 2-rest" "9 multi-dash first match"
assert_rc 0 "9 multi-dash rc 0"

run "$SCRIPT_DIR" fix-acme-432-thing
assert_suggestion "/rename ACME-432 fix-acme-432-thing" "10 mid-slug token not stripped"
assert_rc 0 "10 mid-slug rc 0"

run "$NONREPO" "" ACME-500
assert_suggestion "/rename ACME-500" "11 not-a-git-repo + arg, empty name half"
assert_rc 0 "11 not-a-git-repo + arg rc 0"

run "$SCRIPT_DIR" feat/acme-432-rename-session-title
assert_out_has "tab title" "12 terminal tab-title note present"
assert_out_has "/rename" "12 references built-in /rename"

run "$NONREPO" HEAD
assert_rc 2 "13 detached HEAD rc 2"
refute_out_has "/rename HEAD" "13 no nonsense /rename HEAD line"

run "$NONREPO" ""
assert_rc 2 "14 empty RETITLE_BRANCH ≡ unset → rc 2"

run "$SCRIPT_DIR" feat/acme-432
assert_suggestion "/rename ACME-432" "15 ticket-only branch, empty name half"
assert_rc 0 "15 ticket-only branch rc 0"

run "$SCRIPT_DIR" feat/1-2-foo
assert_suggestion "/rename 1-2-foo" "16 digit-led token not extracted"
refute_suggestion_ticket "16 digit-led degrades with no ticket part"
assert_rc 3 "16 digit-led rc 3 degraded"

run "$SCRIPT_DIR" feat/acme-432-x ACME-430 "bad!"
assert_rc 1 "17 valid+invalid arg rc 1"
assert_err_has "bad!" "17 stderr names the invalid arg"

echo
echo "ran $COUNT cases; PASS=$PASS FAIL=$FAIL"
if [ "$COUNT" -ne 17 ]; then echo "CASE-COUNT MISMATCH: ran $COUNT want 17"; exit 1; fi
[ "$FAIL" -eq 0 ] || exit 1
