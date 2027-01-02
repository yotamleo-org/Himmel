#!/usr/bin/env bash
# test-check-pr-title.sh — check-pr-title.sh holds a PR title to the same rule as a commit subject.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/check-pr-title.sh"

PASS=0
FAIL=0
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; [ $# -ge 2 ] && printf '    %s\n' "$2"; FAIL=$((FAIL+1)); }
contains() {
    case "$2" in *"$3"*) pass "$1" ;; *) fail "$1" "missing '$3' in: $2" ;; esac
}

export JIRA_PROJECT_KEY=ACME
export TICKET_ID_REQUIRED=1

echo "TEST: a type-less title is refused"
err_a=$(bash "$SUT" "[ACME-1] foo" 2>&1); rc_a=$?
if [ "$rc_a" -ne 0 ]; then pass "type-less title refused (rc!=0)"; else fail "type-less title refused (rc!=0)" "got rc=$rc_a"; fi
contains "refusal names the expected shape" "$err_a" "type(scope)"

echo "TEST: a conventional title with a ticket passes"
out_b=$(bash "$SUT" "fix(x): [ACME-1] foo" 2>&1); rc_b=$?
if [ "$rc_b" -eq 0 ]; then pass "conventional title passes (rc=0)"; else fail "conventional title passes (rc=0)" "got rc=$rc_b out=$out_b"; fi

echo "TEST: a conventional title with no ticket is refused"
err_c=$(bash "$SUT" "fix(x): foo with no ticket" 2>&1); rc_c=$?
if [ "$rc_c" -ne 0 ]; then pass "ticketless title refused (rc!=0)"; else fail "ticketless title refused (rc!=0)" "got rc=$rc_c err=$err_c"; fi

echo "TEST: a dependabot-authored ticket-less title passes when TICKET_ID_AUTHOR is threaded"
out_e=$(TICKET_ID_AUTHOR='dependabot[bot]' TICKET_ID_TRUSTED_AUTHOR='dependabot[bot]' bash "$SUT" "build(deps): bump foo from 1 to 2" 2>&1); rc_e=$?
if [ "$rc_e" -eq 0 ]; then pass "threaded dependabot author passes (rc=0)"; else fail "threaded dependabot author passes (rc=0)" "got rc=$rc_e out=$out_e"; fi

echo "TEST: the same ticket-less title is still refused for a non-exempt author"
err_f=$(TICKET_ID_AUTHOR='yotamleo' TICKET_ID_TRUSTED_AUTHOR='yotamleo' bash "$SUT" "build(deps): bump foo from 1 to 2" 2>&1); rc_f=$?
if [ "$rc_f" -ne 0 ]; then pass "non-exempt author still refused (rc!=0)"; else fail "non-exempt author still refused (rc!=0)" "got rc=$rc_f err=$err_f"; fi

echo "TEST: GitHub's revert-button title shape is accepted"
out_g=$(bash "$SUT" 'Revert "fix(x): [ACME-1] foo"' 2>&1); rc_g=$?
if [ "$rc_g" -eq 0 ]; then pass "revert-button title accepted (rc=0)"; else fail "revert-button title accepted (rc=0)" "got rc=$rc_g out=$out_g"; fi

echo "TEST: a non-GitHub-generated title merely starting with Revert still needs the quoted-string shape"
err_h=$(bash "$SUT" "Revert stuff without quotes" 2>&1); rc_h=$?
if [ "$rc_h" -ne 0 ]; then pass "bare Revert-prefixed title without the quoted shape still refused (rc!=0)"; else fail "bare Revert-prefixed title without the quoted shape still refused (rc!=0)" "got rc=$rc_h err=$err_h"; fi

echo "TEST: ticket ID required only from internal committers"
out_x=$(TICKET_ID_TRUSTED_AUTHOR='Goomal' bash "$SUT" "fix(x): external fix with no ticket" 2>&1); rc_x=$?
if [ "$rc_x" -eq 0 ]; then pass "external login, ticketless title passes"; else fail "external login, ticketless title passes" "got rc=$rc_x out=$out_x"; fi
contains "external exemption prints a NOTE naming the login" "$out_x" "Goomal"
TICKET_ID_TRUSTED_AUTHOR='Goomal' bash "$SUT" "no type external title" >/dev/null 2>&1; rc_x2=$?
if [ "$rc_x2" -ne 0 ]; then pass "external login, non-conventional title still refused"; else fail "external login, non-conventional title still refused" "got rc=$rc_x2"; fi
TICKET_ID_TRUSTED_AUTHOR='yotamleo' bash "$SUT" "fix(x): internal fix with no ticket" >/dev/null 2>&1; rc_x3=$?
if [ "$rc_x3" -ne 0 ]; then pass "yotamleo, ticketless title refused"; else fail "yotamleo, ticketless title refused" "got rc=$rc_x3"; fi
TICKET_ID_TRUSTED_AUTHOR='' bash "$SUT" "fix(x): unknown author no ticket" >/dev/null 2>&1; rc_x4=$?
if [ "$rc_x4" -ne 0 ]; then pass "empty login, ticketless title refused (fail-safe)"; else fail "empty login, ticketless title refused (fail-safe)" "got rc=$rc_x4"; fi

echo "TEST: the form of titles can be asked for pull requests only"
for form in '1 refused' 'pull-requests refused' '0 passes'; do
    CONVENTIONAL_COMMITS=${form% *} bash "$SUT" "[ACME-1] foo" >/dev/null 2>&1; rc=$?
    if [ "$rc" -eq 0 ]; then got=passes; else got=refused; fi
    if [ "$got" = "${form#* }" ]; then pass "a free title with CONVENTIONAL_COMMITS=$form"; else fail "a free title with CONVENTIONAL_COMMITS=$form" "got rc=$rc"; fi
done

echo "TEST: what only a commit may do does not free a title"
for title in "fixup! [ACME-1] foo" "squash! [ACME-1] foo" "#[ACME-1] foo"; do
    if bash "$SUT" "$title" >/dev/null 2>&1; then fail "refused: $title"; else pass "refused: $title"; fi
done
if CONVENTIONAL_COMMITS=0 bash "$SUT" "#[ACME-1] foo" >/dev/null 2>&1; then pass "switched off, a title may start with #"; else fail "switched off, a title may start with #"; fi

echo "TEST: usage error on no argument"
err_d=$(bash "$SUT" 2>&1); rc_d=$?
if [ "$rc_d" -ne 0 ]; then pass "no-arg refused (rc!=0)"; else fail "no-arg refused (rc!=0)" "got rc=$rc_d"; fi
contains "no-arg refusal shows usage" "$err_d" "Usage"

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
[ "$FAIL" -gt 0 ] && exit 1
exit 0
