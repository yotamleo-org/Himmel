#!/usr/bin/env bash
# evidence: whoever sets a check to a mode it does not know is told so, with the modes it does know, and a check that knows more modes still takes them.
# verify: fix
# mutate: scripts/guardrails/guards.json::"id": "read-clamp",
# not-shown: a stored value in the operator's own settings file (https://github.com/yotamleo-org/Himmel); the script brings a settings file of its own.
set -uo pipefail
umask 077
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || exit 2
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/station" || exit 2
export HOME="$w" HIMMEL_CONFIG_DIR="$w/station" HIMMEL_CONFIG_AUDIT_DIR="$w/state" \
    HIMMEL_CONFIG_AUDIT_ENV_FILE="$w/no.env" HIMMEL_POLICY_FOLLOWS_HOME=1
cfg=$(node scripts/lib/policy-home.cjs path) || exit 2
case "$cfg" in "$w"/*) ;; *) exit 2 ;; esac
mkdir -p "${cfg%/*}" || exit 2
printf '{"version":1}\n' >"$cfg" || exit 2

out=$(node scripts/himmelctl/bin.js config set policy.guards.read-clamp warn --dry-run 2>&1)
rc=$?
echo "set read-clamp to warn: exit $rc"
[ "$rc" != 0 ] || fail "the settings command takes a mode the check does not know"
grep -qF 'allowedModes [enforce]' <<<"$out" || fail "the refusal does not name the modes the check knows"

node scripts/himmelctl/bin.js config set policy.guards.guard-worker-wakeup off --dry-run >/dev/null 2>&1
rc=$?
echo "set guard-worker-wakeup to off: exit $rc"
[ "$rc" = 0 ] || fail "a check that reads its mode no longer takes it"

printf '{"version":1,"policy":{"guards":{"read-clamp":"warn"}}}\n' >"$cfg" || exit 2
out=$(node scripts/himmelctl/bin.js config list policy.guards 2>&1) || fail "the settings list does not answer"
grep -F 'invalid: ' <<<"$out" | grep -F 'read-clamp' | grep -qF 'allowedModes [enforce]' || fail "the settings list does not show the stored value as invalid"
echo "stored warn for read-clamp: shown as invalid"

echo 'EVIDENCE-CLAIM holds'
