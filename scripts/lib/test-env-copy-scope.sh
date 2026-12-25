#!/usr/bin/env bash
# Promise: a .env outside a scratch HOME is left out of a backup, and one under HOME is kept.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
command -v node >/dev/null 2>&1 || { echo "SKIP: node not installed"; exit 0; }
. "$HERE/himmel-tmp.sh" || exit 1
if [ -n "${TMPDIR:-}" ]; then
    TMP=$(mktemp -d "$TMPDIR/test-env-copy-scope.XXXXXX") || exit 1
else
    TMP=$(himmel_tmp_mkdir test-env-copy-scope) || exit 1
fi
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home/in" "$TMP/out" "$TMP/systmp"
printf 'FAKE_KEY=made-up\n' > "$TMP/out/.env"
cp "$TMP/out/.env" "$TMP/home/in/.env" || exit 1
ln -s "$TMP/out/.env" "$TMP/home/linked.env"
cat > "$TMP/account.cjs" <<'JS'
const os = require('os');
const real = os.userInfo;
os.userInfo = (o) => Object.assign(real.call(os, o), { homedir: process.env.ACCT_HOME });
JS
FAIL=0
row() {
    local want="$2" rc=0
    env -u HIMMEL_CONFIG_AUDIT_ENV_FILE HOME="$TMP/home" ACCT_HOME="$TMP/account" TMPDIR="$TMP/systmp" \
        NODE_OPTIONS="--require=$TMP/account.cjs" node "$HERE/env-copy-scope.cjs" "$3" "$TMP/home/backups" >"$TMP/out.txt" 2>&1 || rc=$?
    if [ "$rc" = "$want" ]; then echo "PASS $1"; else FAIL=1; echo "FAIL $1 (want $want, got $rc)"; fi
}
row "a .env outside a scratch HOME is left out" 0 "$TMP/out/.env"
row "a .env under HOME is kept" 1 "$TMP/home/in/.env"
row "a link under HOME to a .env outside it is left out" 0 "$TMP/home/linked.env"
row "an absent .env gives no note" 1 "$TMP/out/absent"
exit "$FAIL"
