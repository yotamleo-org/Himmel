#!/usr/bin/env bash
# Fixtures are built at run time, so no token-shaped literal sits in this file.
# Usage: bash scripts/lib/test-redact-high.sh
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
LIB="$REPO_ROOT/scripts/lib/redact.sh"

PASS=0
FAIL=0
pass() { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        got: %s\n' "$2"; FAIL=$((FAIL+1)); }

rep() { printf "$1%.0s" $(seq 1 "$2"); }
hi() { bash -c '. "$1" && redact_high "$2"' _ "$LIB" "$1" 2>&1; }

check() {
    local label="$1" in="$2" want="$3" out
    out="$(hi "$in")"
    if [ "$out" = "$want" ]; then pass "$label"; else fail "$label" "$out"; fi
}

echo "== every high shape is replaced =="
check "github token" "tok ghp_$(rep b 36) end" "tok [REDACTED] end"
check "long github app token goes whole" "tok ghs""_$(rep a_b.c- 20)eeee end" "tok [REDACTED] end"
check "the ghs_ prefix alone stays" "the ghs_ prefix of an app" "the ghs_ prefix of an app"
check "anthropic key" "k sk-ant-api03-$(rep d 30)" "k [REDACTED]"
check "aws key" "AKIA$(rep E 16) x" "[REDACTED] x"
check "bearer header" "Authorization: Bearer $(rep a 30)" "Authorization: Bearer [REDACTED]"
check "google api key" "key AIzaSy$(rep Q 33) end" "key [REDACTED] end"
check "google oauth token" "t ya29.$(rep w 40) end" "t [REDACTED] end"
check "stripe webhook secret" "s whsec_$(rep k 32) end" "s [REDACTED] end"
check "jwt" "j eyJ$(rep h 12).eyJ$(rep p 12).$(rep s 12) end" "j [REDACTED] end"
check "url credentials keep scheme and host" "git https://alice:$(rep p 10)@example.com/x.git" "git https://[REDACTED]@example.com/x.git"
check "a password holding an @ is consumed through the last @ of the authority" "u https://alice:pa@ssword@example.test/x end" "u https://[REDACTED]@example.test/x end"
check "an @ after a query-only url is not part of the authority" "u https://host:8080?e=a@b.c end" "u https://host:8080?e=a@b.c end"
check "an @ after a fragment-only url is not part of the authority" "u https://host:8080#f=a@b.c end" "u https://host:8080#f=a@b.c end"
check "credentials before a query-only url are consumed" "u https://alice:pw12345@example.test?x=1 end" "u https://[REDACTED]@example.test?x=1 end"
check "credentials before a fragment-only url are consumed" "u https://alice:pw12345@example.test#frag end" "u https://[REDACTED]@example.test#frag end"
check "an @ after the path is not part of the authority" "u https://host:8080/p?e=a@b.c end" "u https://host:8080/p?e=a@b.c end"

echo "== low-precision shapes are left alone =="
check "ssh -p flag is not a password" "ssh -p2222 host" "ssh -p2222 host"
check "a path stays" "/home/user/token-store/passwd.txt" "/home/user/token-store/passwd.txt"
check "an assignment to a short value stays" "retry_pass=3 token=abc" "retry_pass=3 token=abc"
check "a plain title stays" "Build the thing (Claude Sonnet)" "Build the thing (Claude Sonnet)"

echo "== JSON text stays valid =="
if command -v jq >/dev/null 2>&1; then
    json="$(jq -cn --arg a "has ghp_$(rep b 36) in it" --arg b "https://u:$(rep p 12)@h.io/p" --arg c 'quote " and \ back' '{a:$a,b:$b,c:$c}')"
    out="$(hi "$json")"
    if printf '%s' "$out" | jq -e '.a == "has [REDACTED] in it" and .b == "https://[REDACTED]@h.io/p" and .c == "quote \" and \\ back"' >/dev/null 2>&1; then
        pass "redacted JSON parses and keeps every other byte"
    else
        fail "redacted JSON parses and keeps every other byte" "$out"
    fi
else
    fail "jq is required"
fi

echo "== redact() and redact_check are unchanged =="
if [ "$(bash -c '. "$1" && redact "x ghp_'"$(rep b 36)"'"' _ "$LIB")" = "x [REDACTED]" ]; then pass "redact still masks"; else fail "redact still masks"; fi
if ! bash -c '. "$1" && declare -F redact_check >/dev/null' _ "$LIB"; then
    fail "redact_check is defined"
elif bash -c '. "$1" && printf "%s" "-p2222" | redact_check >/dev/null' _ "$LIB"; then
    fail "redact_check still flags -p"
else
    pass "redact_check still flags -p"
fi

err="$(env LC_ALL=xx_NONE bash -s -- "$LIB" 2>&1 <<'SH'
. "$1" && printf text | redact_check
echo "clean text: $?"
SH
)"
if grep -qxF 'clean text: 0' <<< "$err"; then pass "redact_check reads a clean text to its end with a missing language"; else fail "redact_check reads a clean text to its end with a missing language" "$err"; fi
if grep -q 'redact.sh: .*setlocale' <<< "$err"; then fail "redact_check never switches the language of bash itself" "$err"; else pass "redact_check never switches the language of bash itself"; fi

echo "redact-high: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
