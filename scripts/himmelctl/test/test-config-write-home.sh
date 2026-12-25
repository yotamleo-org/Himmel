#!/usr/bin/env bash
# The settings path follows the account, not HOME. A test or proof script under its own HOME must not be given that path to write to; the account home here is made up by fake-account-home.cjs.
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
seed() { printf '{"version":1,"seed":true}\n' > "$file"; }

# shellcheck disable=SC2016
write='require("fs").writeFileSync(lc.configPath(), "overwritten\n");'
seed
out="$(run "$own" "$write")"; rc=$?
if [ "$rc" -ne 0 ] && [ "$rc" -ne 97 ] && printf '%s' "$out" | grep -qF 'not handed out for writing'; then
    ok "a script under its own HOME is refused the settings path"
else
    bad "own HOME was handed the settings path (rc=$rc)"
fi
if grep -qF '"seed":true' "$file"; then ok "and the account's file is unchanged"; else bad "the account's file was overwritten"; fi

seed
out="$(run "$own" 'lc.update((d) => { d.luna.vaultPath = "/x"; });')"; rc=$?
if [ "$rc" -ne 0 ] && [ "$rc" -ne 97 ] && grep -qF '"seed":true' "$file"; then
    ok "update() under its own HOME is refused"
else
    bad "update() under its own HOME wrote (rc=$rc)"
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

loose="$(grep -lE '(configPath|policyConfigPath)\(\)' "$repo"/scripts/evidence/drivers/*/*.sh 2>/dev/null | while IFS= read -r f; do
    grep -q 'HIMMEL_LUNA_CONFIG_PATH' "$f" || printf '%s\n' "${f#"$repo"/}"
done)"
if [ -z "$loose" ]; then
    ok "no proof script asks for the settings path without naming one"
else
    bad "proof scripts ask for the account's settings path without naming one: $loose"
fi

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
