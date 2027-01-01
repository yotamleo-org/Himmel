#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
LIB="$REPO_ROOT/scripts/lib/redact.sh"

PASS=0
FAIL=0
pass() { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        got: %s\n' "$2"; FAIL=$((FAIL+1)); }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/redact-check-test.XXXXXX")" || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf "$tmp"' EXIT

rep() { printf "$1%.0s" $(seq 1 "$2"); }

check() {
    local label="$1" want_rc="$2" want_out="$3" out rc
    out=$(bash -c '. "$1" && redact_check' _ "$LIB" 2>&1)
    rc=$?
    if [ "$rc" = "$want_rc" ] && [ "$out" = "$want_out" ]; then pass "$label"; else fail "$label" "rc=$rc out=$out"; fi
}

echo "== clean prose =="
check "clean prose exits 0" 0 "" < <(printf 'The build passed and the PR is ready for review.\n')

echo "== one fixture per shape, in index order =="
names=(gh github_pat sk_ant akia xox bot_token bearer flag_dq flag_sq flag_dq_open flag_sq_open pass_dq pass_sq pass_bare flag_secret dash_p user_login pem)
precs=(high high high high high high high low low low low low low low low low low high)
fx=("ghp_$(rep b 36)"
    "github_pat_$(rep C 30)"
    "sk-ant-api03-$(rep d 30)"
    "AKIA$(rep E 16)"
    "xoxb-$(rep 1 12)-abc"
    "12345678:$(rep Z 35)"
    "Bearer $(rep f 24)"
    '--password "alpha bravo"'
    "--token 'alpha bravo'"
    '--password "alpha bravo'
    "--token 'alpha bravo"
    'password="hunter2"'
    "password='hunter2'"
    "password=hunter2"
    "--token $(rep h 20)"
    "mysql -pS3cretpw"
    "$(printf 'curl -u %s:%s' alice hunter2)"
    "x -----BEGIN RSA PRIVATE"" KEY----- abc -----END RSA PRIVATE"" KEY----- y")
i=0
while [ "$i" -lt "${#names[@]}" ]; do
    check "shape ${names[$i]} exits $((10+i))" "$((10+i))" "shape=${names[$i]} precision=${precs[$i]}" < <(printf 'before %s after\n' "${fx[$i]}")
    i=$((i+1))
done

echo "== the long GitHub App installation token =="
check "a long ghs_ token matches gh" 10 "shape=gh precision=high" < <(printf 'before %s after\n' "ghs""_$(rep a_b.c- 20)eeee")
check "the ghs_ prefix alone is clean" 0 "" < <(printf 'the ghs_ prefix of an app, see ghs_installation_notes.for-every-worker\n')

echo "== every shared fixture row: redact_check flags a row that redact() changes and passes one it keeps =="
TAB=$(printf '\t')
FIXTURES="$REPO_ROOT/scripts/lib/redact-flag-fixtures.tsv"
if [ ! -r "$FIXTURES" ]; then
    fail "the shared fixture file is readable" "$FIXTURES"
else
    while IFS="$TAB" read -r fin fwant; do
        case "$fin" in ''|'#'*) continue ;; esac
        printf '%s\n' "$fin" | bash -c '. "$1" && redact_check' _ "$LIB" >/dev/null 2>&1
        rc=$?
        if [ "$fin" = "$fwant" ]; then want_flag=no; else want_flag=yes; fi
        case "$rc" in 0) got_flag=no ;; 1[0-9]|2[0-7]) got_flag=yes ;; *) got_flag="error rc=$rc" ;; esac
        if [ "$got_flag" = "$want_flag" ]; then pass "redact_check on fixture: $fin"; else fail "redact_check on fixture: $fin" "rc=$rc want flagged=$want_flag"; fi
    done < "$FIXTURES"
fi

echo "== a 300 kB stdin with one token at the end =="
{ i=0; while [ "$i" -lt 3000 ]; do printf '%0100d\n' 0; i=$((i+1)); done; printf 'ghp_%s\n' "$(rep q 36)"; } > "$tmp/big.txt"
check "the token at the end of 300 kB matches" 10 "shape=gh precision=high" < "$tmp/big.txt"

echo "== a multi-line PEM block =="
check "a multi-line PEM block matches pem" 27 "shape=pem precision=high" < <(printf 'header\n-----BEGIN OPENSSH PRIVATE'' KEY-----\nAAAAB3Nza\n-----END OPENSSH PRIVATE'' KEY-----\n')

echo "== a low-precision shape in test output =="
check "test output matches pass_bare at low precision" 23 "shape=pass_bare precision=low" < <(printf 'Tests pass: 12 fail: 0\n')

echo "== the documented spawn form from a cwd outside the repo =="
out=$(cd "$tmp" && printf 'xoxb-%s-abc\n' "$(rep 2 12)" | bash -c ". $LIB && redact_check")
rc=$?
if [ "$rc" = 14 ] && [ "$out" = "shape=xox precision=high" ]; then pass "spawn form works outside the repo"; else fail "spawn form works outside the repo" "rc=$rc out=$out"; fi

echo "== a stdin that cannot be read is never clean =="
out=$(bash -c '. "$1" && redact_check' _ "$LIB" < "$tmp" 2>/dev/null)
rc=$?
if [ "$rc" = 2 ]; then pass "a stdin read error (a directory) returns 2"; else fail "a stdin read error (a directory) returns 2" "rc=$rc out=$out"; fi

echo
echo "redact-check: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
