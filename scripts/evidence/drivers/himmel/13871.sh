#!/usr/bin/env bash
# evidence: himmel-secrets refuses to store with a made-up HOME and leaves the keyring unchanged, and a replaced value can be brought back
# verify: feature
# mutate: scripts/lib/himmel-secrets::_hs_die "not storing $1
# not-shown: https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
HS=scripts/lib/himmel-secrets
[ -f "$HS" ] || fail "no himmel-secrets at this ref"

TMP="$(mktemp -d "${TMPDIR:?}/ev-keyring.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$TMP"' EXIT
. scripts/lib/fixtures/keyring-stub.sh
[ "$(command -v secret-tool)" = "$KBIN/secret-tool" ] || fail "the stand-in is not what resolves"
[ "$(command -v busctl)" = "$KBIN/busctl" ] || fail "the stand-in is not what resolves"
export HIMMEL_CONFIG_DIR="$TMP/conf" HOME="$TMP/home"
unset NODE_ENV HIMMEL_TEST_FIXTURE CLAUDECODE
mkdir -p "$HOME"

held() { grep -c "^service=$1 key=EV_KEY scope=user	$2\$" "$KSTUB_STORE"; }
printf 'service=himmel key=EV_KEY scope=user\tmade-up-old\n' >"$KSTUB_STORE"

echo "1. the stand-in counts as a real keyring tool, HOME is made up"
said="$(printf 'made-up-new' | HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS="$KBIN" bash "$HS" put --stdin EV_KEY 2>&1)"
rc=$?
echo "   exit $rc: $said"
[ "$rc" != 0 ] || fail "the store was not refused"
[ "$(held himmel made-up-old)" = 1 ] || fail "the stored value changed"

echo "2. an ordinary store over the old value"
printf 'made-up-new' | bash "$HS" put --stdin EV_KEY >/dev/null 2>&1 || fail "the store failed"
[ "$(held himmel made-up-new)" = 1 ] || fail "the new value is not stored"
[ "$(held himmel-previous made-up-old)" = 1 ] || fail "the old value was not kept"

echo "3. restore"
bash "$HS" restore EV_KEY || fail "restore failed"
[ "$(held himmel made-up-old)" = 1 ] || fail "the old value did not come back"

echo "EVIDENCE-CLAIM holds"
