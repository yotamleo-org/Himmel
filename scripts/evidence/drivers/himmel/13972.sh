#!/usr/bin/env bash
# evidence: a script that runs under its own home folder is no longer given the account's settings path to write to; reading and the account's own home folder work as before
# verify: fix
# mutate: scripts/himmelctl/lib/luna-config.js::if (moved) throw
set -u
unset HIMMEL_POLICY_FOLLOWS_HOME
# not-shown: a real account's settings file (https://github.com/yotamleo-org/Himmel); the account here is made up

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }

real="$(node -e 'process.stdout.write(require("os").userInfo().homedir)')" || setup "the account cannot be read"
[ -n "$real" ] || setup "the account cannot be read"
held=""
[ ! -d "$real" ] || held="$(ls -A "$real")" || setup "the home folder of the account cannot be read"
if [ -n "$held" ]; then
    if [ -n "${EV_HOME_HIDDEN:-}" ] || ! command -v bwrap >/dev/null; then setup "the real home folder is visible, so this does not run here"; fi
    case "$PWD/:$0" in "$real"/* | *:"$real"/*) setup "the checkout lies in the home folder that has to be hidden" ;; esac
    EV_HOME_HIDDEN=1 exec bwrap --die-with-parent --dev-bind / / --tmpfs "$real" bash "$0"
fi

w="$(mktemp -d "${TMPDIR:?}/ev-13972.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

answer="$(HOME="$w/own" FAKE_ACCOUNT_HOME="$w/account" LC="$PWD/scripts/himmelctl/lib/luna-config.js" \
    node -r "$PWD/scripts/evidence/fixtures/fake-account-home.cjs" -e '
try {
    const env = process.env;
    const given = require(env.LC).configPath();
    const top = env.FAKE_ACCOUNT_HOME + "/";
    process.stdout.write(given.startsWith(top) ? "account" : "other");
} catch (e) {
    process.stdout.write(e.code === "EHOMEMOVED" ? "refused" : "error");
}')" || setup "the question could not be asked"
echo "a script under its own home folder asks for the settings path: $answer"
case "$answer" in
    refused) ;;
    account) fail "a script under its own home folder was given the account's path" ;;
    *) setup "unexpected answer" ;;
esac

suite=scripts/himmelctl/test/test-config-write-home.sh
[ -f "$suite" ] || setup "the suite for this change is absent"
bash "$suite" || fail "the suite for this change is red"
echo "EVIDENCE-CLAIM holds"
exit 0
