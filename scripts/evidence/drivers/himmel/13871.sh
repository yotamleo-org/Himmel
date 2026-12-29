#!/usr/bin/env bash
# evidence: himmel-secrets refuses to store when it is run with a made-up HOME and writes nothing, keeps a replaced value, and restore brings that value back
# verify: feature
# mutate: scripts/lib/himmel-tmp.sh::himmel_tmp_system() {::+2
# not-shown: the Linux store, which the suites cover with stand-ins, and a real Mac store (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tree="$PWD"
HS="$tree/scripts/lib/himmel-secrets"
[ -f "$HS" ] || fail "no himmel-secrets at this ref"

unset NODE_ENV HIMMEL_TEST_FIXTURE HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS CLAUDECODE
TMP="$(env -u TMPDIR mktemp -d -t ev-13871.XXXXXX 2>/dev/null || mktemp -d "${TMPDIR:?}/ev-13871.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=scripts/lib/fixtures/security-stub.sh
. "$tree/scripts/lib/fixtures/security-stub.sh" || fail "no stand-in"
export PATH="$SBIN:$PATH" HIMMEL_CONFIG_DIR="$TMP/conf" HOME="$TMP/home"
mkdir -p "$HOME/Library/Keychains" "$TMP/work" || fail "fixture"
cd "$HOME/Library/Keychains" || fail "no store folder"
: > login.keychain-db
cd "$TMP/work" || fail "no work folder"

seed() { sreset; printf 'himmel\tEV_13871\tfake-old\n' > "$SSTUB_STORE"; }
held() { grep -c "^$1	EV_13871	$2\$" "$SSTUB_STORE"; }
put() { printf 'fake-new' | env "$@" bash "$HS" put --stdin EV_13871 2>&1; }

seed
out="$(put HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS="$SBIN")"; rc=$?
echo "1. a store under a made-up HOME: exit $rc"
[ "$(held himmel fake-old)" -eq 1 ] || fail "it stored under a made-up HOME"
[ "$rc" -eq 2 ] || fail "exit $rc, want 2"
case "$out" in *"this looks like a test run"*) ;; *) fail "the refusal gives no reason" ;; esac

seed
put -u TMPDIR HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS= >/dev/null; rc=$?
echo "2. the same call where the stand-in is not marked as real: exit $rc"
[ "$rc" -eq 0 ] && [ "$(held himmel fake-new)" -eq 1 ] || fail "the store was refused"
[ "$(held himmel-previous fake-old)" -eq 1 ] || fail "the old value was not kept"

bash "$HS" restore EV_13871 >/dev/null 2>&1; rc=$?
echo "3. restore: exit $rc"
[ "$rc" -eq 0 ] && [ "$(held himmel fake-old)" -eq 1 ] || fail "restore did not bring the old value back"

echo "EVIDENCE-CLAIM holds"
