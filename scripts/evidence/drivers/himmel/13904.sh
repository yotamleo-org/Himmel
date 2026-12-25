#!/usr/bin/env bash
# evidence: the last step of Jira setup names a value that is still missing and ends with an error, and prints its summary as before when every value is there
# verify: fix
# mutate: plugins/himmel-jira/lib/init-cli.mjs::still missing ${res.missing
# not-shown: a real Jira site and a real keyring; the values are made up, the keyring is off and the Jira answer is a stand-in (https://developer.atlassian.com/cloud/jira/platform/rest/v3/)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${HOME:?}/ev-13904.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" || fail "fixture folders"
: > "$w/empty.env"
cat > "$w/stand-in.mjs" <<'JS'
const host = 'jira.example.invalid';
Object.assign(process.env, { JIRA_PROJECT_KEY: 'DEMO', JIRA_PROJECTS: '', JIRA_EMAIL: 'u', JIRA_BASE_URL: `https://${host}`, JIRA_ALLOW_HOST: host, JIRA_API_TOKEN: process.env.WITH_TOKEN ? 't' : '' });
globalThis.fetch = async (url) => new Response(JSON.stringify(
  String(url).endsWith('/myself') ? { displayName: 'Made Up', accountId: 'a1' } : { values: [] }), { status: 200 });
JS

export HIMMEL_SECRETS_KEYRING=off
export HOME="$w/home" XDG_CACHE_HOME="$w/cache" HIMMEL_CONFIG_DIR="$w/conf"
unset CREDENTIALS_DIRECTORY HIMMEL_REPO WITH_TOKEN

discover() {
  (cd "$w" && node --import "$w/stand-in.mjs" "$src/plugins/himmel-jira/lib/init-cli.mjs" --discover --env-path "$w/empty.env" 2>"$w/err" >"$w/out")
}

rc=0; discover || rc=$?
echo "token missing: exit $rc, stdout '$(cat "$w/out")'"
[ "$rc" -ne 0 ] || fail "the step ended with success"
grep -q 'still missing JIRA_API_TOKEN' "$w/err" || fail "the missing value is not named"

export WITH_TOKEN=1
rc=0; discover || rc=$?
echo "all values present: exit $rc, stdout '$(cat "$w/out")'"
[ "$rc" -eq 0 ] || fail "the complete setup did not succeed"
[ "$(cat "$w/out")" = "JIRA OK: Made Up @ https://jira.example.invalid | cached 0 projects" ] || fail "the summary changed"
echo "EVIDENCE-CLAIM holds"
exit 0
