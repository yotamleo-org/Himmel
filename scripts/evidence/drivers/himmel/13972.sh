#!/usr/bin/env bash
# evidence: a script that runs under its own HOME is no longer given the account's settings path to write to, so its own write cannot replace the account's settings file; reading that file and the account's own HOME work as before
# verify: fix
# mutate: scripts/himmelctl/lib/luna-config.js::if (process.env.HIMMEL_LUNA_CONFIG_PATH || !home
set -u
# not-shown: a real account's settings file (https://github.com/yotamleo-org/Himmel); the account home here is made up

fail() { echo "EVIDENCE-CLAIM fails: $(printf '%s' "$1" | tr '\n' ' ')"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE HIMMEL_LUNA_CONFIG_PATH HIMMEL_POLICY_FOLLOWS_HOME
w="$(mktemp -d "${TMPDIR:?}/ev-13972.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/account/.himmel" "$w/own" || fail "fixture folders"
file="$w/account/.himmel/config.json"
printf '{"version":1,"seed":true}\n' > "$file" || fail "seed"
lc="$PWD/scripts/himmelctl/lib/luna-config.js"

as() {
    HOME="$1" FAKE_ACCOUNT_HOME="$w/account" LC="$lc" node -r "$PWD/scripts/evidence/fixtures/fake-account-home.cjs" -e "
if (require('os').userInfo().homedir !== process.env.FAKE_ACCOUNT_HOME) process.exit(97);
const lc = require(process.env.LC);
$2" 2>&1
}

echo "a script under its own HOME asks for the settings path and writes there itself"
rc=0
# shellcheck disable=SC2016
out="$(as "$w/own" 'require("fs").writeFileSync(lc.configPath(), "overwritten\n");')" || rc=$?
[ "$rc" -ne 97 ] || fail "the made-up account home is not in force"
echo "rc=$rc"
grep -qF '"seed":true' "$file" || fail "the account's settings file was overwritten"
printf '%s' "$out" | grep -qF 'not handed out for writing' || fail "the run was not refused with a reason: $out"
echo "refused, the account's file is unchanged"

echo "the same script reads the settings"
out="$(as "$w/own" 'process.stdout.write(lc.inspectFull().file);')" || fail "reading failed: $out"
[ "$out" = "$file" ] || fail "reading no longer follows the account: $out"
echo "reading still follows the account"

echo "control: under the account's own HOME"
out="$(as "$w/account" 'process.stdout.write(lc.configPath());')" || fail "the account's own HOME was refused: $out"
[ "$out" = "$file" ] || fail "the account's own HOME got another path: $out"
echo "the path is given"
echo "EVIDENCE-CLAIM holds"
exit 0
