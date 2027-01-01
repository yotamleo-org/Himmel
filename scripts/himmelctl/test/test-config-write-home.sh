#!/usr/bin/env bash
# Promise: the settings path follows the account, not HOME; a test or proof script under its own HOME must not be given that path to write to; the account home here is made up by fake-account-home.cjs.
set -u

repo="$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
# shellcheck source=_hermetic-home.sh
. "$repo/scripts/himmelctl/test/_hermetic-home.sh"
tmp="$(mktemp -d "$_HPROV_BASE/cfg-home.XXXXXX")" || exit 1 # prim-ok: a suite runs under its own TMPDIR
trap 'rm -rf "$tmp"' EXIT
account="$tmp/account"
own="$tmp/own"
mkdir -p "$account/.himmel" "$own/.himmel" || exit 1
file="$account/.himmel/config.json"
fake="$repo/scripts/evidence/fixtures/fake-account-home.cjs"
lc="$repo/scripts/himmelctl/lib/luna-config.js"

fails=0
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fails=$((fails + 1)); }

run() {
    env -u HIMMEL_LUNA_CONFIG_PATH -u HIMMEL_POLICY_FOLLOWS_HOME ${3:+"$3"} \
        HOME="$1" FAKE_ACCOUNT_HOME="$account" LC="$lc" node -r "$fake" -e "
if (require('os').userInfo().homedir !== process.env.FAKE_ACCOUNT_HOME) process.exit(97);
const lc = require(process.env.LC);
$2" 2>&1
}
seeded='{"version":1,"seed":true,"luna":{"vaultPath":"/before"}}'
seed() { printf '%s\n' "$seeded" > "$file"; }
untouched() { [ "$(cat "$file")" = "$seeded" ]; }
export HIMMEL_CONFIG_AUDIT_DIR="$tmp/audit"

# shellcheck disable=SC2016
write='require("fs").writeFileSync(lc.configPath(), "overwritten\n");'
seed
out="$(run "$own" "$write")"; rc=$?
if [ "$rc" -ne 0 ] && [ "$rc" -ne 97 ] && printf '%s' "$out" | grep -qF 'not handed out for writing'; then
    ok "a script under its own HOME is refused the settings path"
else
    bad "own HOME was handed the settings path (rc=$rc)"
fi
if untouched; then ok "and the account's file is unchanged"; else bad "the account's file was overwritten"; fi

seed
change='try { lc.update((d) => { d.luna.vaultPath = "/after"; }); } catch (e) { process.stdout.write(String(e.code)); process.exit(1); }'
out="$(run "$own" "$change")"; rc=$?
if [ "$rc" -eq 1 ] && [ "$out" = "EHOMEMOVED" ] && untouched; then
    ok "update() under its own HOME is refused"
else
    bad "update() under its own HOME was not refused as a moved home (rc=$rc)"
fi

out="$(run "$account" "$change")"; rc=$?
if [ "$rc" -eq 0 ] && grep -qF '"/after"' "$file"; then
    ok "control: the same update() writes under the account's own HOME"
else
    bad "control: update() under the account's own HOME did not write (rc=$rc)"
fi

seed
out="$(run "$own" 'process.stdout.write(lc.configReadPath() + "|" + lc.inspectFull().file + "|" + require(process.env.LC.replace(/himmelctl.lib.luna-config\.js$/, "lib/policy-home.cjs")).policyConfigPath());')"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$file|$file|$file" ]; then
    ok "reading under its own HOME still follows the account"
else
    bad "reading under its own HOME changed (rc=$rc)"
fi

out="$(run "$account" 'process.stdout.write(lc.configPath());')"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$file" ]; then
    ok "control: the account's own HOME is given the path"
else
    bad "control: the account's own HOME was refused (rc=$rc)"
fi

ln -s "$account" "$tmp/link"
out="$(run "$tmp/link" 'process.stdout.write(lc.configPath());')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "a HOME that links to the account home is given the path"; else bad "linked account home refused (rc=$rc)"; fi

out="$(run "$own" 'process.stdout.write(lc.configPath());' "HIMMEL_LUNA_CONFIG_PATH=$own/.himmel/config.json")"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$own/.himmel/config.json" ]; then
    ok "a named settings path is given as named"
else
    bad "a named settings path was not given as named (rc=$rc)"
fi

for mask in 002 022; do
    rm -rf "$account/.himmel"
    out="$(umask "$mask"; run "$account" '
lc.update((d) => { d.api_lane = { ...d.api_lane, judge_subscription_fallback_ok: true }; });
const home = process.env.FAKE_ACCOUNT_HOME, dir = home + "/.himmel", fs = require("fs");
const rights = () => (fs.statSync(dir).mode & 0o777).toString(8);
import(process.env.LC.replace(/himmelctl.lib.luna-config\.js$/, "api-lane/station-fallback.mjs")).then(({ stationGranted }) => {
  const seen = [rights(), stationGranted(home, process.getuid())];
  fs.chmodSync(dir, 0o775);
  lc.update((d) => { d.luna.vaultPath = "/after"; });
  seen.push(rights(), stationGranted(home, process.getuid()));
  console.log("\nseen: " + seen.join(" "));
});')"
    if grep -qx 'seen: 700 true 775 false' <<< "$out"; then
        ok "umask $mask: a new settings folder is the owner's to write, so the grant in it counts; one that exists keeps its rights, and the group's is refused"
    else
        bad "umask $mask: rights, granted, then rights, granted with a group folder: $out"
    fi
done
mkdir -p "$account/.himmel"

asks=0 unread=0 loose=""
for f in "$repo"/scripts/evidence/drivers/*/*.sh; do
    [ -r "$f" ] || { unread=$((unread + 1)); continue; }
    grep -qE '(configPath|policyConfigPath)\(\)' "$f" || continue
    asks=$((asks + 1))
    { grep -q 'FAKE_ACCOUNT_HOME=' "$f" && grep -q 'fake-account-home\.cjs' "$f"; } || grep -q 'HIMMEL_LUNA_CONFIG_PATH' "$f" || loose="$loose ${f#"$repo"/}"
done
if [ "$unread" -eq 0 ] && [ "$asks" -gt 0 ] && [ -z "$loose" ]; then
    ok "text scan: a proof script that asks for the settings path names one or makes up the account"
else
    bad "text scan of proof scripts (unread=$unread asks=$asks):$loose"
fi

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
