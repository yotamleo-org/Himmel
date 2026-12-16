#!/usr/bin/env bash
# evidence: Setup writes the Jira email and project key to himmel.conf (a local override wins, no legacy .env entry is recreated) and the canonical reader sees both; an unclosed legacy quote is refused with an exact next command, the original bytes intact and nothing copied to config.
# not-shown: the browser Setup page itself and the full install wizard run, which the config-ui setup tests and test-wizard-himmel-conf.sh cover
# mutate: scripts/himmelctl/lib/secret-store.js:164
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/himmelctl/lib/secret-store.js ] || { echo "setup: secret-store.js absent"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-7932.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture HOME
trap 'rm -rf "$w"' EXIT
repo=$PWD
home="$w/home"
mkdir -p "$home/.himmel" "$w/checkout" || exit 2
printf 'JIRA_EMAIL=old@example.invalid\nOTHER_KEY=keep\n' >"$home/.himmel/himmel.conf" || exit 2
printf 'JIRA_PROJECT_KEY=OLD\n' >"$home/.himmel/himmel.conf.local" || exit 2

out=$(HOME="$home" HIMMEL_SECRETS_KEYRING=off node - "$repo" "$home" "$w/checkout" <<'NODE'
const path = require('path');
const [repo, home, checkout] = process.argv.slice(2);
const store = require(path.join(repo, 'scripts/himmelctl/lib/secret-store.js'));
const adopter = require(path.join(repo, 'scripts/himmelctl/lib/adopter-profile.js'));
const ctx = { home, himmelRoot: checkout, projectRoot: checkout, env: { HIMMEL_SECRETS_KEYRING: 'off' }, gitCheckIgnore: () => true };
store.write('JIRA_EMAIL', 'new@example.invalid', ctx);
store.write('JIRA_PROJECT_KEY', 'NEWKEY', ctx);
console.log('written');
const fs = require('fs');
const env = path.join(checkout, '.env');
fs.writeFileSync(env, 'CR_PROFILE="unterminated\nJIRA_API_TOKEN=continuation-sentinel\n');
try { adopter.applyBehaviourConfig({}, { conf: path.join(home, '.himmel/himmel.conf'), envFile: env, log: () => {} }); console.log('NOT-REFUSED'); }
catch (e) { console.log('refused: ' + e.message.replace(/continuation-sentinel|unterminated/g, 'LEAK')); }
NODE
) || fail "the fixture run crashed"

load() { bash -c '. "$1"; _load_dotenv_extract "$2" "$3"' x "$repo/scripts/lib/load-dotenv.sh" "$1" "$2"; }
[ "$(load "$home/.himmel/himmel.conf" JIRA_EMAIL)" = "JIRA_EMAIL=new@example.invalid" ] || fail 'canonical reader does not see the new email'
[ "$(load "$home/.himmel/himmel.conf.local" JIRA_PROJECT_KEY)" = "JIRA_PROJECT_KEY=NEWKEY" ] || fail 'canonical reader does not see the new project key in the local override'
[ "$(load "$home/.himmel/himmel.conf" OTHER_KEY)" = "OTHER_KEY=keep" ] || fail 'an unrelated config line was lost'
case $out in *NOT-REFUSED*) fail 'an unclosed legacy quote was not refused' ;; esac
case $out in *LEAK*) fail 'the recovery text carried a value' ;; esac
case $out in *'unclosed quote at CR_PROFILE (line 1)'*'himmelctl install'*) ;; *) fail 'no exact recovery guidance' ;; esac
[ "$(cat "$w/checkout/.env")" = $'CR_PROFILE="unterminated\nJIRA_API_TOKEN=continuation-sentinel' ] || fail 'the original bytes changed on refusal'
! grep -q 'continuation-sentinel' "$home/.himmel/himmel.conf" "$home/.himmel/himmel.conf.local" || fail 'a secret continuation reached config'
echo 'Setup wrote JIRA_EMAIL to himmel.conf and JIRA_PROJECT_KEY to the local override, both seen by the canonical reader; an unclosed legacy quote was refused with an exact next command, .env bytes unchanged, no continuation copied.'
