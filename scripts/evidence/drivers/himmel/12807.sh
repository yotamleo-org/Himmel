#!/usr/bin/env bash
# evidence: The judge-route suite keeps its same-family checks when the station's own lane policy allows same-family fallback.
# verify: fix
# mutate: scripts/lib/test-verify-judge-route.sh:30
# billed-exempt: Check 25 evidence driver runs stubbed judge-call.sh and a local fixture server with no live API spend
set -uo pipefail
# not-shown: A real station policy file (https://nodejs.org/api/os.html#osuserinfooptions names the account home it would sit in; the permissive policy shape is seeded there instead), live providers and the other judge evidence drivers.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'Judge policy fixture setup failed' >&2; exit 2; }

[ -f scripts/lib/test-verify-judge-route.sh ] || setup_error

account_home="$(node -e 'process.stdout.write(require("os").userInfo().homedir)')" || setup_error
policy_rel="$(sed -n "s/.*join(station, '\([^']*\)', '\([^']*\)', '\([^']*\)').*/\1\/\2\/\3/p" scripts/lib/judge-calibration.mjs)"
[ -n "$account_home" ] && [ -n "$policy_rel" ] && [ ! -e "$account_home/${policy_rel%%/*}" ] || setup_error
mkdir -p "$account_home/${policy_rel%/*}" || setup_error
printf '%s\n' '{"judge_fallback":{"allow_same_family_fallback":true}}' > "$account_home/$policy_rel" || setup_error

echo "the judge-route suite, station policy allows same-family fallback"
out="$(bash scripts/lib/test-verify-judge-route.sh 2>&1)"
rc=$?
echo "   exit code: $rc, $(printf '%s\n' "$out" | grep -E '^pass=' | tail -n 1)"
[ "$rc" -eq 0 ] || fail "the judge-route suite does not hold under that policy"

echo "EVIDENCE-CLAIM holds"
