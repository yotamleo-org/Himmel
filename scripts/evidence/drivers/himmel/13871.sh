#!/usr/bin/env bash
# evidence: himmel-secrets refuses to store when it is run with a made-up HOME and writes nothing, keeps a replaced value, and restore brings that value back
# verify: feature
# mutate: scripts/lib/himmel-secrets::_hs_die "not storing $1
# not-shown: the real store of each system, which a stand-in replaces here (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tree="$PWD"
HS="$tree/scripts/lib/himmel-secrets"
[ -f "$HS" ] || fail "no himmel-secrets at this ref"

unset NODE_ENV HIMMEL_TEST_FIXTURE HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS CLAUDECODE
TMP="$(mktemp -d "${TMPDIR:?}/ev-13871.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=scripts/lib/fixtures/keyring-stub.sh
. "$tree/scripts/lib/fixtures/keyring-stub.sh" || fail "no keyring stand-in"
export HIMMEL_CONFIG_DIR="$TMP/conf"
mkdir -p "$TMP/home" "$TMP/work" || fail "fixture"
account="$(command -p getent passwd "$UID" | cut -d: -f6)"
[ -n "$account" ] || fail "no account home"
[ -d "$account" ] || mkdir -p "$account" || fail "no account home folder"
cd "$TMP/work" || fail "no work folder"

seed() { kreset; printf 'service=himmel key=EV_13871 scope=user\tfake-old\n' > "$KSTUB_STORE"; }
held() { grep -c "^service=$1 key=EV_13871 scope=user	$2\$" "$KSTUB_STORE"; }
put() { printf 'fake-new' | env "$@" bash "$HS" put --stdin EV_13871 2>&1; }

seed
out="$(put HOME="$TMP/home" HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS="$KBIN")"; rc=$?
stores=$(grep -c '^secret-tool store' "$KSTUB_LOG")
echo "1. a store under a made-up HOME: exit $rc, store calls $stores"
[ "$stores" -eq 0 ] || fail "it stored under a made-up HOME"
[ "$rc" -eq 2 ] || fail "exit $rc, want 2"
case "$out" in *"this looks like a test run"*) ;; *) fail "the refusal gives no reason" ;; esac
[ "$(held himmel fake-old)" -eq 1 ] || fail "the old value changed"

seed
put HOME="$account" HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS="$KBIN" >/dev/null; rc=$?
echo "2. the same call with the account's home: exit $rc"
[ "$rc" -eq 0 ] && [ "$(held himmel fake-new)" -eq 1 ] || fail "the account's own store was refused"

echo "3. the replaced value"
[ "$(held himmel-previous fake-old)" -eq 1 ] || fail "the old value was not kept"
env HOME="$account" HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS="$KBIN" bash "$HS" restore EV_13871 >/dev/null 2>&1 || fail "restore failed"
[ "$(held himmel fake-old)" -eq 1 ] || fail "restore did not bring the old value back"

echo "EVIDENCE-CLAIM holds"
