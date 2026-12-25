#!/usr/bin/env bash
# The store refusal under a made-up HOME, against the shared stand-in. Needs no git checkout and no folder in the account's home.
set -u

fail() { echo "FAIL $1"; exit 1; }

tree="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)" || fail "no tree"
HS="$tree/scripts/lib/himmel-secrets"
[ -f "$HS" ] || fail "no himmel-secrets"

unset NODE_ENV HIMMEL_TEST_FIXTURE HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS CLAUDECODE
TMP="$(mktemp -d "${TMPDIR:-/var/tmp}/secrets-refusal.XXXXXX")" || fail "no scratch folder" # prim-ok: runs in the evidence sandbox, without the shared tmp lib
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=scripts/lib/fixtures/keyring-stub.sh
. "$tree/scripts/lib/fixtures/keyring-stub.sh" || fail "no stand-in"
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
echo "a store under a made-up HOME: exit $rc, store calls $stores"
[ "$stores" -eq 0 ] || fail "it stored under a made-up HOME"
[ "$rc" -eq 2 ] || fail "exit $rc, want 2"
case "$out" in *"this looks like a test run"*) ;; *) fail "the refusal gives no reason" ;; esac
[ "$(held himmel fake-old)" -eq 1 ] || fail "the old value changed"
echo "PASS refused under a made-up HOME, nothing written"

seed
put HOME="$account" HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS="$KBIN" >/dev/null; rc=$?
[ "$rc" -eq 0 ] && [ "$(held himmel fake-new)" -eq 1 ] || fail "the account's own store was refused: exit $rc"
echo "PASS the account's own store goes through"

[ "$(held himmel-previous fake-old)" -eq 1 ] || fail "the old value was not kept"
env HOME="$account" HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS="$KBIN" bash "$HS" restore EV_13871 >/dev/null 2>&1 || fail "restore failed"
[ "$(held himmel fake-old)" -eq 1 ] || fail "restore did not bring the old value back"
echo "PASS the replaced value is kept and restore brings it back"
