#!/usr/bin/env bash
# evidence: The branch-review judge driver and the judge-route suite keep their same-family checks when the station's own lane policy allows same-family fallback.
# verify: fix
# mutate: scripts/evidence/drivers/himmel/12776.sh:18
# billed-exempt: Check 25 evidence driver runs stubbed judge-call.sh and a local fixture server with no live API spend
set -uo pipefail
# not-shown: A real station policy file (https://nodejs.org/api/os.html#osuserinfooptions names the account home it would sit in; the permissive policy shape is seeded there instead), live providers and the other judge evidence drivers.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'Judge policy fixture setup failed' >&2; exit 2; }

[ -f scripts/evidence/drivers/himmel/12776.sh ] && [ -f scripts/lib/test-verify-judge-route.sh ] || setup_error
unset HIMMEL_POLICY_FOLLOWS_HOME HIMMEL_LANE_POLICY_PATH

account_home="$(node -e 'process.stdout.write(require("os").userInfo().homedir)')" || setup_error
[ -n "$account_home" ] && [ ! -e "$account_home/.himmel" ] || setup_error
mkdir -p "$account_home/.himmel/state" || setup_error
printf '%s\n' '{"judge_fallback":{"allow_same_family_fallback":true}}' > "$account_home/.himmel/state/lane-policy.json" || setup_error

echo "1. the branch-review judge driver, station policy allows same-family fallback"
out="$(bash scripts/evidence/drivers/himmel/12776.sh 2>&1)"
rc=$?
echo "   exit code: $rc, last line: $(printf '%s\n' "$out" | tail -n 1 | cut -c1-160)"
[ "$rc" -eq 0 ] || fail "the branch-review judge driver does not hold under that policy"

echo "2. the judge-route suite, station policy allows same-family fallback"
out="$(bash scripts/lib/test-verify-judge-route.sh 2>&1)"
rc=$?
echo "   exit code: $rc, $(printf '%s\n' "$out" | grep -E '^pass=' | tail -n 1)"
[ "$rc" -eq 0 ] || fail "the judge-route suite does not hold under that policy"

echo "EVIDENCE-CLAIM holds"
