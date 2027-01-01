#!/usr/bin/env bash
# evidence: graphify is no API account role any more: the role list holds judge and critic, a role file saved with the old entry stays valid without a warning, a new save of it is refused, and the launcher, the settings page and the alarm lists hold no special case for it
# verify: fix
# mutate: scripts/lib/api-roles.mjs::const DROPPED_ROLES = ['graphify'];
# mutate-with: const DROPPED_ROLES = [];
# not-shown: a real API call; the launcher is read, not run
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

. scripts/lib/prim.sh || exit 1
D="$(tmpdir)" || exit 1
trap 'rm -rf "$D"' EXIT
export HIMMEL_API_CREDIT_CONFIG="$D/config.json"
roles() { node scripts/lib/api-roles.mjs "$@"; }

printf '{"version":1,"roles":{"graphify":["A"],"judge":["B"]}}\n' > "$D/roles.json"
seen="$(roles check | jq -c '[.ROLES, .roleMap]')" || fail "the role list cannot be read"
echo "$seen"
[ "$(jq -c '.[0]' <<<"$seen")" = '["judge","critic"]' ] || fail "the role list is not judge and critic"
[ "$(jq -c '.[1]' <<<"$seen")" = '{"state":"valid","roles":{"judge":["B"]},"errors":[]}' ] || fail "an old role file is no longer valid"

said="$(printf '{"version":1,"roles":{"graphify":["A"]}}' | roles write)"
rc=$?
echo "a save of the old role: $rc $said"
[ "$rc" = 3 ] || fail "the old role can still be saved"

hits="$(grep -nE 'graph-key|graph_alert|KIND" [!]?= graphify|ROLE_NOTE = .*graphify|"walk", "graphify"' scripts/api-lane/claude-api.sh scripts/config-ui/public/setup.js scripts/config-ui/api-roles-settings.ts scripts/luna/cadence-alert.sh scripts/state/alerts.mjs scripts/telegram/message-classes.json)"
case $? in
    0) printf '%s\n' "$hits" | cut -c1-120; fail "a special case for the old role is still there" ;;
    1) ;;
    *) fail "a file that held a special case cannot be read" ;;
esac
echo "launcher, settings page and alarm lists: no special case"

grep -nE '^ *graphify:' scripts/config-ui/public/render.js
case $? in
    0) fail "the settings page still describes the program" ;;
    1) ;;
    *) fail "the settings page cannot be read" ;;
esac
echo "settings page: no description of the program"
echo "EVIDENCE-CLAIM holds"
exit 0
