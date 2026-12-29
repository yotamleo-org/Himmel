#!/usr/bin/env bash
# evidence: Setup writes the Jira email and project key to the behaviour config (a local override wins, no legacy entry is recreated) and the canonical reader sees both; an unclosed legacy quote is refused with an exact next command, the original bytes intact and nothing copied to config.
# not-shown: the browser Setup page itself and the full install wizard run, which the config-ui setup tests and test-wizard-himmel-conf.sh cover
# mutate: scripts/himmelctl/lib/secret-store.js::const confSetting = (name) => name === 'JIRA_BASE_URL' || CONFIG_SETTINGS.some((s) => s.name === name);
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/himmelctl/lib/secret-store.js ] || { echo "setup: secret-store.js absent"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-7932.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture HOME
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/checkout" "$w/fixture" || exit 2

seed() {
node - "$1" "$2" <<'NODE'
const fs = require('fs');
const path = require('path');
const [repo, w] = process.argv.slice(2);
const lib = (n) => require(path.join(repo, 'scripts/himmelctl/lib', n));
const store = lib('secret-store.js');
const adopter = lib('adopter-profile.js');
const bc = lib('behaviour-config.js');
const home = path.join(w, 'fixture');
const checkout = path.join(w, 'checkout');
const conf = bc.confPath({ home, env: {} });
const local = bc.confLocalPath({ home, env: {} });
const mail = (user) => [user, 'example.invalid'].join(String.fromCharCode(64));
fs.mkdirSync(path.dirname(conf), { recursive: true });
fs.writeFileSync(conf, 'JIRA_EMAIL=' + mail('old') + '\nOTHER_KEY=keep\n');
fs.writeFileSync(local, 'JIRA_PROJECT_KEY=OLD\n');
fs.writeFileSync(path.join(w, 'paths'), conf + '\n' + local + '\n');
const ctx = { home, himmelRoot: checkout, projectRoot: checkout, env: {}, gitCheckIgnore: () => true };
store.write('JIRA_EMAIL', mail('new'), ctx);
store.write('JIRA_PROJECT_KEY', 'NEWKEY', ctx);
console.log('written');
if (store.storePaths(ctx).some((p) => fs.existsSync(p))) console.log('RECREATED');
const legacy = store.storePaths(ctx)[1];
fs.mkdirSync(path.dirname(legacy), { recursive: true });
fs.writeFileSync(legacy, 'CR_PROFILE="qzOPEN\nJIRA_API_TOKEN=qzTAIL\n');
fs.writeFileSync(path.join(w, 'original'), fs.readFileSync(legacy));
fs.writeFileSync(path.join(w, 'legacy-path'), legacy);
fs.writeFileSync(path.join(w, 'quoted-path'), legacy.replace(/'/g, "'\\''"));
NODE
}
out=$(seed "$PWD" "$w") || fail "the fixture run crashed"

conf=$(sed -n 1p "$w/paths")
local=$(sed -n 2p "$w/paths")
legacy=$(cat "$w/legacy-path")
domain=example.invalid
load() { bash -c '. "$1"; _load_dotenv_extract "$2" "$3"' x scripts/lib/load-dotenv.sh "$1" "$2"; }
[ "$(load "$conf" JIRA_EMAIL)" = "JIRA_EMAIL=new@$domain" ] || fail 'canonical reader does not see the new email'
[ "$(load "$local" JIRA_PROJECT_KEY)" = "JIRA_PROJECT_KEY=NEWKEY" ] || fail 'canonical reader does not see the new project key in the local override'
[ "$(load "$conf" OTHER_KEY)" = "OTHER_KEY=keep" ] || fail 'an unrelated config line was lost'
case $out in *RECREATED*) fail 'Setup recreated a legacy entry' ;; esac
probe=$(EDITOR='vi' node -e '
const [lib, conf, envFile] = process.argv.slice(1);
const adopter = require(lib);
try { adopter.applyBehaviourConfig({}, { conf, envFile }); console.log("NOT-REFUSED"); }
catch (e) { console.log(e.message); }
' "$PWD/scripts/himmelctl/lib/adopter-profile.js" "$conf" "$legacy" 2>&1) || fail 'the refusal probe crashed'
case $probe in *NOT-REFUSED*) fail 'an unclosed legacy quote was not refused' ;; esac
case $probe in *qzOPEN*|*qzTAIL*) fail 'the refusal output carried a value' ;; esac
quoted=$(cat "$w/quoted-path")
for need in 'unclosed quote at CR_PROFILE (line 1)' \
    "Next: run \`vi +1 '$quoted'\`" \
    'fix the quoting at line 1 or delete the whole assignment with its continuation lines'; do
    case $probe in *"$need"*) ;; *) fail 'no exact recovery guidance' ;; esac
done
printf '%s\n' "$probe" | grep -Eq "continuation lines \(keep a secret in the [a-z]+ or a one-line [^. ]*\.[a-z]+ value\), then re-run \`himmelctl install\`\." || fail 'no exact recovery guidance'
cmp -s "$legacy" "$w/original" || fail 'the original bytes changed on refusal'
[ -r "$conf" ] && [ -r "$local" ] || fail 'a config file is missing or unreadable'
grep -q -e qzOPEN -e qzTAIL "$conf" "$local"
case $? in
    1) ;;
    0) fail 'a secret continuation reached config' ;;
    *) fail 'the config files could not be searched' ;;
esac
echo 'Setup wrote JIRA_EMAIL to the config and JIRA_PROJECT_KEY to the local override, both seen by the canonical reader; an unclosed legacy quote was refused with an exact next command, the legacy bytes unchanged, no continuation copied.'
echo 'EVIDENCE-CLAIM holds'
