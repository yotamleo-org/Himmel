#!/usr/bin/env bash
# scripts/cr/test-failure-classify.sh -- TDD tests for failure-classify.sh
# Bash 3.2 safe.
# shellcheck disable=SC2015  # A && B || C intentional in the final assert
set -uo pipefail
_TK='ACME-'

HERE="$(cd "$(dirname "$0")" && pwd)"
FC="$HERE/failure-classify.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="${tmp:?}" HIMMEL_POLICY_FOLLOWS_HOME=1
fails=0

check() {
    if [ "$2" = "$3" ]; then
        echo "ok - $1"
    else
        echo "FAIL - $1: got [$2] want [$3]"
        fails=$((fails + 1))
    fi
}

classify() {
    _rc="$1"; _out_text="${2:-}"; _err_text="${3:-}"
    _outf="$tmp/out"; _errf="$tmp/err"
    printf '%s' "$_out_text" > "$_outf"
    printf '%s' "$_err_text" > "$_errf"
    bash "$FC" "$_rc" "$_outf" "$_errf"
}

check "1: rc=124 -> timeout" "$(classify 124 '' 'exceeded your allocated quota')" "timeout"
check "2: rc=137 -> timeout" "$(classify 137 '' '')" "timeout"

check "3: Z.ai 5h phrase -> quota-5h" \
    "$(classify 1 '' 'API Error: Request rejected (429) · [1316][Usage limit reached for the past 5 hours. Insufficient balance for extra usage][mock0b]')" \
    "quota-5h"

check "4: exceeded allocated quota -> quota-5h" \
    "$(classify 1 '' 'Alibaba: you have exceeded your allocated quota for qwen3-coder-plus')" "quota-5h"
check "5: AllocationQuota.FreeTierOnly -> quota-5h" \
    "$(classify 1 '' 'Error: 403 AllocationQuota.FreeTierOnly: the platform automatically stopped the service')" "quota-5h"
check "6: AccessDenied PAIRED with quota -> quota-5h" \
    "$(classify 1 '' 'AccessDenied due to quota limits reached for this model')" "quota-5h"
check "7: bare 429 + quota wording -> quota-5h" \
    "$(classify 1 '' 'HTTP 429: quota exceeded, please retry later')" "quota-5h"

check "8: weekly limit phrase -> quota-long" \
    "$(classify 1 '' 'Your weekly usage limit has been reached')" "quota-long"
check "9: plan expired phrase -> quota-long" \
    "$(classify 1 '' 'Your plan has expired, please renew')" "quota-long"
check "10: standalone insufficient balance -> quota-long" \
    "$(classify 1 '' 'Insufficient balance for this request')" "quota-long"

check "10b: codex captured usage-limit body (fixture, stderr) -> quota-long" \
    "$(bash "$FC" 1 /dev/null "$HERE/testdata/codex-usage-limit-2026-09-16.txt")" \
    "quota-long"
check "10c: same codex phrasing via stdout -> quota-long" \
    "$(classify 1 "You've hit your usage limit. Visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at Sep 19th, 2026 10:09 AM." '')" \
    "quota-long"
check "10d: usage-limit phrase WITHOUT purchase-credits/try-again pairing -> not quota-long" \
    "$(classify 1 '' 'You have hit your usage limit today.')" "generic-rc-1"
check "10e: bare 401 alongside unrelated text -> auth, NOT quota-long" \
    "$(classify 1 '' 'HTTP 401 Unauthorized: token_expired, please re-authenticate')" "auth"

check "11: bare 429 -> rate-limit" "$(classify 1 '' 'HTTP 429 Too Many Requests')" "rate-limit"

check "12: 401 -> auth" "$(classify 1 '' 'HTTP 401 Unauthorized')" "auth"
check "13: 403 -> auth" "$(classify 1 '' 'HTTP 403 Forbidden')" "auth"
check "14: invalid api key -> auth" "$(classify 1 '' 'Error: invalid API key provided')" "auth"
check "15: bare AccessDenied (unpaired) -> auth, NOT quota" \
    "$(classify 1 '' 'AccessDenied.Unpurchased: the Model Studio service has not been activated')" "auth"

check "16: 422 -> http-4xx" "$(classify 1 '' 'HTTP 422 Unprocessable Entity')" "http-4xx"
check "17: 500 -> http-5xx" "$(classify 1 '' 'HTTP 500 Internal Server Error')" "http-5xx"
check "18: 503 -> http-5xx" "$(classify 1 '' 'HTTP 503 Service Unavailable')" "http-5xx"
check "18b: 400 Bad Request (no HTTP/status/code keyword) -> still http-4xx" \
    "$(classify 1 '' '400 Bad Request')" "http-4xx"
check "18c: 500 Internal Server Error with no leading HTTP -> still http-5xx" \
    "$(classify 1 '' 'curl: (22) 500 Internal Server Error')" "http-5xx"

check "16b: usage text containing a ticket key -> not http-4xx (rc=2 usage-error)" \
    "$(classify 2 '' 'critic-first-pass.sh: empty stdin — pipe a unified diff
Usage: git diff origin/HEAD...HEAD | critic-first-pass.sh --model <name>
The review prompt is adapted to the model FAMILY (ACME-473): gpt/codex, open, claude.
Exit: 0 = findings emitted; 1 = invoke failed; 2 = usage error.')" \
    "usage-error"
check "16c: same key text under a non-usage rc still avoids http-4xx" \
    "$(classify 1 '' 'adapted to the model FAMILY (ACME-473): gpt/codex, open, claude.')" \
    "generic-rc-1"

check "19: malformed output marker -> malformed-output" \
    "$(classify 1 '' 'critic-first-pass.sh: malformed output — fail-open, proceed claude-only. Raw output: /tmp/x')" \
    "malformed-output"

check "20: wholly empty out+err -> empty-response" "$(classify 1 '' '')" "empty-response"
check "21: critic-first-pass rc=0 empty-body marker -> empty-response" \
    "$(classify 1 '' 'critic-first-pass.sh: invoke failed (rc=0) — fail-open, proceed claude-only. Raw output: /tmp/x')" \
    "empty-response"
check "22: whitespace-only blob -> empty-response" "$(classify 1 '
   ' '')" "empty-response"

check "rc=5 -> critic-skipped" "$(classify 5 '' 'critic-first-pass.sh: claude critic SKIPPED (api lane is OFF) — clean no-op')" "critic-skipped"
check "rc=5 with no text -> critic-skipped" "$(classify 5 '' '')" "critic-skipped"
# shellcheck source=scripts/lib/critics-config.sh disable=SC1090
check "lane OFF skip -> absent" "$( . "$HERE/../lib/critics-config.sh"; critics_skip_class 'critic-first-pass.sh: claude critic SKIPPED (api lane is OFF (set HIMMEL_API_LANE=on)) — clean no-op')" "absent"
# shellcheck disable=SC1090
check "no key file skip -> absent" "$( . "$HERE/../lib/critics-config.sh"; critics_skip_class 'refused: no ANTHROPIC_API_KEY and no key file for account A')" "absent"
# shellcheck disable=SC1090
check "bank not PROCEED skip -> unavailable" "$( . "$HERE/../lib/critics-config.sh"; critics_skip_class 'critic-first-pass.sh: claude critic SKIPPED (bank not PROCEED) — clean no-op')" "unavailable"

check "cfp BROKE line -> critic-broke" "$(classify 1 '' 'critic-first-pass.sh: claude critic BROKE (no scratch file) — not a clean no-op')" "critic-broke"
check "BROKE line is not a skip: rc=5 stays critic-skipped" "$(classify 5 '' 'critic-first-pass.sh: claude critic BROKE (no scratch file) — not a clean no-op')" "critic-skipped"
check "a BROKE phrase inside provider text is not cfp's own line" "$(classify 1 '' 'critic-first-pass.sh: raw tail: the provider said claude critic BROKE (x)')" "generic-rc-1"

check "23: unrecognized text -> generic-rc-N" "$(classify 42 '' 'connection refused')" "generic-rc-42"
check "24: rc literal embedded in class name" "$(classify 7 '' 'some totally novel error')" "generic-rc-7"

printf '%s' 'exceeded your allocated quota' > "$tmp/qe_out"
printf '%s' '' > "$tmp/qe_err"
(
    # shellcheck source=scripts/cr/failure-classify.sh
    # shellcheck source=scripts/cr/failure-classify.sh
    # shellcheck disable=SC1091
    . "$FC"
    if is_quota_exhaustion "$tmp/qe_out" "$tmp/qe_err"; then echo yes; else echo no; fi
) > "$tmp/qe_result"
check "25: is_quota_exhaustion true on exhaustion signature" "$(cat "$tmp/qe_result")" "yes"

(
    # shellcheck source=scripts/cr/failure-classify.sh
    # shellcheck disable=SC1091
    . "$FC"
    if is_quota_exhaustion "$tmp/out" "$tmp/err"; then echo yes; else echo no; fi
) > "$tmp/qe_result2" 2>/dev/null || true
check "26: is_quota_exhaustion false on a non-exhaustion body" "$(cat "$tmp/qe_result2")" "no"

(
    set +e
    # shellcheck source=scripts/cr/failure-classify.sh
    # shellcheck disable=SC1091
    . "$FC"
    false
    echo "survived"
) > "$tmp/source_result"
check "27: sourcing does not leak errexit" "$(cat "$tmp/source_result")" "survived"

(
    set +u
    # shellcheck source=scripts/cr/failure-classify.sh
    # shellcheck disable=SC1091
    . "$FC"
    # shellcheck disable=SC2154
    : "$DELIBERATELY_UNSET_VAR"
    echo "survived"
) > "$tmp/source_result2" 2>/dev/null
check "28: sourcing does not leak nounset" "$(cat "$tmp/source_result2")" "survived"

fsl() {
    printf '%s' "$1" > "$tmp/fsl_in"
    # shellcheck source=scripts/cr/failure-classify.sh
    # shellcheck disable=SC1091
    ( . "$FC"; first_signal_line "$tmp/fsl_in" )
}
check "29: banner then 429 line -> the 429 line, not the banner" \
    "$(fsl 'A previous hermes update pulled new code; restart the gateway daemon.
Provider said: HTTP 429: The usage limit has been reached
Contact support if this persists.')" \
    "Provider said: HTTP 429: The usage limit has been reached"
check "30: quota wording without a status code is a signal line" \
    "$(fsl 'prelude
The free quota has been exhausted
tail')" \
    "The free quota has been exhausted"
check "31: no signature anywhere -> empty" "$(fsl 'model prose with no failure text at all')" ""
check "32: cfp's own Raw output: path line is never a signal (random mktemp suffix)" \
    "$(fsl 'critic-first-pass.sh: malformed output — fail-open. Raw output: /tmp/cfp-raw.a429bc')" ""
check "33: a ticket ID is not a status-code signal" \
    "$(fsl "adapted to the model FAMILY (${_TK}473)")" ""
_fsl_long="$(fsl "HTTP 429 $(printf 'x%.0s' $(seq 1 400))")"
check "34: signal line is bounded to 300 chars" "${#_fsl_long}" "300"
_fsl_missing="$(
    # shellcheck source=scripts/cr/failure-classify.sh
    # shellcheck disable=SC1091
    . "$FC"; first_signal_line "$tmp/does-not-exist"; echo "rc=$?"
)"
check "35: missing file -> empty, rc 0" "$_fsl_missing" "rc=0"
check "36: codex 'hit your usage limit' line is a signal" \
    "$(fsl "prelude
You've hit your usage limit. Visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at Sep 19th, 2026 10:09 AM.
tail")" \
    "You've hit your usage limit. Visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at Sep 19th, 2026 10:09 AM."
check "37: plan-expired (quota-long sentinel) line is a signal" \
    "$(fsl 'prelude
Your plan has expired
tail')" \
    "Your plan has expired"
check "38: weekly-cap (quota-long sentinel) line is a signal" \
    "$(fsl 'prelude
Weekly cap reached for this account
tail')" \
    "Weekly cap reached for this account"
check "39: a bare 'usage limit' in prose is not a signal (classify_failure never acts on it alone)" \
    "$(fsl 'The reviewer mentioned a usage limit in passing.')" ""

check "40: empty-body marker + Raw output path spelling 4xx -> empty-response" \
    "$(classify 1 '' 'critic-first-pass.sh: invoke failed (rc=0) — fail-open, proceed claude-only. Raw output: /tmp/cfp-raw.x412bc')" \
    "empty-response"
check "41: malformed marker + Raw output path spelling 5xx -> malformed-output" \
    "$(classify 1 '' 'critic-first-pass.sh: malformed output — fail-open, proceed claude-only. Raw output: /tmp/cfp-raw.a503bc')" \
    "malformed-output"
check "42: empty-body marker + Raw output path spelling 429 -> empty-response" \
    "$(classify 1 '' 'critic-first-pass.sh: invoke failed (rc=0) — fail-open, proceed claude-only. Raw output: /tmp/cfp-raw.a429bc')" \
    "empty-response"
check "43: empty-body marker + Raw output path spelling 401 -> empty-response" \
    "$(classify 1 '' 'critic-first-pass.sh: invoke failed (rc=0) — fail-open, proceed claude-only. Raw output: /tmp/cfp-raw.a401bc')" \
    "empty-response"
check "44: a real 429 on another line still classifies beside a Raw output path" \
    "$(classify 1 '' 'HTTP 429 Too Many Requests
critic-first-pass.sh: invoke failed (rc=1) — fail-open, proceed claude-only. Raw output: /tmp/cfp-raw.a123bc')" \
    "rate-limit"

check "45: upstream error marker + vendor line -> upstream-error" \
    "$(classify 1 '' 'critic-first-pass.sh: upstream error — the critic provider returned an error, not a review; fail-open. Raw output: /tmp/cfp-raw.a503bc
critic-first-pass.sh: raw tail: API call failed after 3 retries: Our servers are currently overloaded. Please try again later.')" \
    "upstream-error"
check "46: upstream error marker + a real 429 line -> rate-limit (finer class wins)" \
    "$(classify 1 '' 'critic-first-pass.sh: upstream error — the critic provider returned an error, not a review; fail-open.
critic-first-pass.sh: raw tail: HTTP 429 Too Many Requests')" \
    "rate-limit"
check "47: upstream error marker + 401 line -> auth (finer class wins)" \
    "$(classify 1 '' 'critic-first-pass.sh: upstream error — the critic provider returned an error, not a review; fail-open.
critic-first-pass.sh: raw tail: 401 unauthorized')" \
    "auth"

check "48: a BROKE line before an empty raw tail is the signal line" \
    "$(fsl 'critic-first-pass.sh: claude critic BROKE (policy refusal (a caller asked for account auto): auto routing is for the himmel graph pass only (kind critic, repo none); name HIMMEL_API_ACCOUNT=A, B or C) — not a clean no-op
critic-first-pass.sh: invoke failed (rc=1) — fail-open, proceed claude-only. Raw output: /tmp/cfp-raw.x41b2c
critic-first-pass.sh: raw tail: ')" \
    "critic-first-pass.sh: claude critic BROKE (policy refusal (a caller asked for account auto): auto routing is for the himmel graph pass only (kind critic, repo none); name HIMMEL_API_ACCOUNT=A, B or C) — not a clean no-op"
check "49: BROKE wording inside a line is not the signal line" \
    "$(fsl 'provider echoed critic-first-pass.sh: claude critic BROKE (x)')" ""
check "50: the same BROKE line still classifies critic-broke" \
    "$(classify 1 '' 'critic-first-pass.sh: claude critic BROKE (policy refusal (a caller asked for account auto): x) — not a clean no-op
critic-first-pass.sh: raw tail: ')" "critic-broke"

check "51: a hermes gateway refusal is no longer its own class (hermes is off the CR path)" \
    "$(classify 1 '' 'critic-first-pass.sh: raw tail: Error: Gateway inaccessible: service_identity_unverified (the manager environment uses C escapes)')" \
    "generic-rc-1"
check "52: a gateway refusal with a 4xx-shaped detail classifies by its detail" \
    "$(classify 1 '' 'critic-first-pass.sh: raw tail: Error: Gateway inaccessible: start_failed (gateway start exited 404: no unit)')" \
    "http-4xx"

check "53: a failure that merely quotes the phrase mid-line is not hermes-gateway-down" \
    "$(classify 1 '' 'critic-first-pass.sh: raw tail: The diff adds a Gateway inaccessible: check but I could not finish the review')" \
    "generic-rc-1"
check "54: a quoted gateway line beside a real 401 keeps the finer class" \
    "$(classify 1 '' 'the review mentions the line Gateway inaccessible: service_identity_unverified
HTTP 401 unauthorized')" \
    "auth"

check "55: the full signature quoted mid-line after another prefix is not hermes-gateway-down" \
    "$(classify 1 '' 'review excerpt: Error: Gateway inaccessible: start_failed')" "generic-rc-1"
check "56: a tail: prefix that is not the cfp raw-tail prefix is not hermes-gateway-down" \
    "$(classify 1 '' 'the tail: Error: Gateway inaccessible: start_failed')" "generic-rc-1"

check "codex dispatch refused line classifies codex-dispatch-refused" \
    "$(classify 1 '' 'critic-first-pass.sh: codex dispatch refused (rc=127): codex did not run')" "codex-dispatch-refused"
check "a refused line beside a 4xx-shaped number is still codex-dispatch-refused" \
    "$(classify 1 '' 'dispatch-codex-exec.sh: line 401 refusing
critic-first-pass.sh: codex dispatch refused (rc=2): codex did not run')" "codex-dispatch-refused"
check "the codex no-attempt line classifies panel-deadline" \
    "$(classify 1 '' 'critic-first-pass.sh: codex budget: 25s left, no attempt')" "panel-deadline"

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
