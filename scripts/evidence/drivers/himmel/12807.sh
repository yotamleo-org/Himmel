#!/usr/bin/env bash
# evidence: The branch-review judge driver keeps its same-family checks when the station's own lane policy allows same-family fallback.
# verify: fix
# mutate: scripts/evidence/drivers/himmel/12776.sh::export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH=$w/lane-policy.json
# billed-exempt: Check 25 evidence driver runs stubbed judge-call.sh locally with no live API spend
set -uo pipefail
# not-shown: A real station policy file (https://nodejs.org/api/os.html#osuserinfooptions names the account home it would sit in; the permissive policy shape is seeded there instead), the judge-route suite, live providers and the other judge evidence drivers.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'Judge policy fixture setup failed' >&2; exit 2; }

[ -f scripts/evidence/drivers/himmel/12776.sh ] || setup_error

account_home="$(node -e 'process.stdout.write(require("os").userInfo().homedir)')" || setup_error
policy_rel="$(sed -n "s/.*join(station, '\([^']*\)', '\([^']*\)', '\([^']*\)').*/\1\/\2\/\3/p" scripts/lib/judge-calibration.mjs)"
[ -n "$account_home" ] && [ -n "$policy_rel" ] || setup_error
if [ -e "$account_home" ]; then
    if [ -n "${EV_HOME_HIDDEN:-}" ] || ! command -v bwrap >/dev/null; then setup_error; fi
    case "$PWD/:$0" in "${account_home%/*}"/* | *:"${account_home%/*}"/*) setup_error ;; esac
    EV_HOME_HIDDEN=1 exec bwrap --die-with-parent --dev-bind / / --tmpfs "${account_home%/*}" bash "$0"
fi
mkdir -- "$account_home" 2>/dev/null || setup_error
trap 'rm -rf -- "$account_home"' EXIT
mkdir -p "$account_home/${policy_rel%/*}" || setup_error
printf '%s\n' '{"judge_fallback":{"allow_same_family_fallback":true}}' > "$account_home/$policy_rel" || setup_error

echo "the branch-review judge driver, station policy allows same-family fallback"
out="$(bash scripts/evidence/drivers/himmel/12776.sh 2>&1)"
rc=$?
echo "   exit code: $rc, last line: $(printf '%s\n' "$out" | tail -n 1 | cut -c1-160)"
[ "$rc" -eq 0 ] || fail "the branch-review judge driver does not hold under that policy"

echo "EVIDENCE-CLAIM holds"
