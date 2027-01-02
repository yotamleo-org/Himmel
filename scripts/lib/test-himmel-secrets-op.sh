#!/usr/bin/env bash
# Promise: a traversal-shaped slot name reaches a backend, an op:// reference is read without opt-in, or verify prints a secret value.
# shellcheck disable=SC2030,SC2031
set -uo pipefail

HS="$(cd "$(dirname "$0")" && pwd)/himmel-secrets"
FAILED=0
assert_eq() {
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 — expected '$2', got '$3'"; FAILED=$((FAILED + 1)); fi
}
flat() { tr '\n' '|' | sed 's/|$//'; }

. "$(dirname "$0")/himmel-tmp.sh"
TMP=$(himmel_tmp_mkdir test-himmel-secrets-op) || exit 1
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=fixtures/keyring-stub.sh
. "$(dirname "$0")/fixtures/keyring-stub.sh"
printf '#!/bin/sh\necho Linux\n' >"$KBIN/uname" && chmod +x "$KBIN/uname" || exit 1
export HIMMEL_CONFIG_DIR="$TMP/conf"
REPO="$TMP/repo"; mkdir -p "$REPO"; git -C "$REPO" init --quiet

OPLOG="$TMP/op.log"
OPSTUB="$TMP/op"
cat >"$OPSTUB" <<'STUB'
#!/usr/bin/env bash
printf 'op %s\n' "$*" >>"$OPLOG"
printf 'argc=%s\n' "$#" >>"$OPLOG.argc"
[ "${OP_STUB_FAIL:-}" != 1 ] || { echo "op: leaky-diagnostic-$OP_STUB_PLAIN" >&2; exit 1; }
case "$*" in *op://v/i/f*) printf '%s\n' "$OP_STUB_PLAIN" ;; *) exit 1 ;; esac
STUB
chmod +x "$OPSTUB"
export OPLOG OP_STUB_PLAIN=fake-op-plaintext-9f3a
put() { printf '%s' "$2" | (cd "$REPO" && env -u CLAUDECODE "$HS" put --stdin "$1" >/dev/null 2>&1); }
nocalls() { [ ! -s "$KSTUB_LOG" ] && [ ! -e "$OPLOG" ]; }

for n in 'a/b' 'a\b' '..' 'a..b' '../x' '/etc/passwd'; do
    for v in get status verify put exec; do
        kreset; rm -f "$OPLOG"
        if [ "$v" = exec ]; then
            got=$(cd "$REPO" && env HIMMEL_SECRETS_OP=on OP_BIN="$OPSTUB" "$HS" exec --keys "$n" -- true 2>&1 </dev/null; echo "rc=$?")
        else
            got=$(cd "$REPO" && env HIMMEL_SECRETS_OP=on OP_BIN="$OPSTUB" "$HS" "$v" "$n" 2>&1 </dev/null; echo "rc=$?")
        fi
        nc=ok; nocalls || nc=called
        assert_eq "N $v '$n' refused rc 2, no backend" "rc=2|ok" "$(printf '%s' "$got" | grep rc=)|$nc"
    done
done

unset HIMMEL_SECRETS_OP OP_BIN OP_STUB_FAIL TEST_HS_OP TEST_HS_V TEST_HS_V2 TEST_HS_V3 TEST_HS_SP TEST_HS_X TEST_HS_MISSING
kreset; rm -f "$OPLOG"
put TEST_HS_OP 'op://v/i/f'
got=$(cd "$REPO" && "$HS" get TEST_HS_OP 2>/dev/null)
assert_eq "O1 off by default: the reference is served as stored" "TEST_HS_OP=op://v/i/f" "$got"
assert_eq "O1 off by default: op is not called" "absent" "$([ -e "$OPLOG" ] && echo present || echo absent)"
got=$(cd "$REPO" && HIMMEL_SECRETS_OP=on OP_BIN="$OPSTUB" "$HS" get TEST_HS_OP 2>/dev/null)
assert_eq "O2 opt-in: the reference resolves through op read" "TEST_HS_OP=$OP_STUB_PLAIN" "$got"
assert_eq "O2 op was called with read" "op read -n -- op://v/i/f" "$(cat "$OPLOG")"
got=$(cd "$REPO" && HIMMEL_SECRETS_OP=on OP_BIN="$OPSTUB" "$HS" status TEST_HS_OP 2>/dev/null | flat)
assert_eq "O3 status names the op layer" "keyring: unlocked|TEST_HS_OP: op" "$got"
assert_eq "O4 the op plaintext never reached the keyring store" "0" "$(grep -c "$OP_STUB_PLAIN" "$KSTUB_STORE")"
assert_eq "O4 nothing was written under the config dir" "0" "$(find "$HIMMEL_CONFIG_DIR" -type f 2>/dev/null | grep -c .)"
got=$(cd "$REPO" && HIMMEL_SECRETS_OP=on OP_BIN="$OPSTUB" OP_STUB_FAIL=1 "$HS" get TEST_HS_OP 2>&1; echo "rc=$?")
assert_eq "O5 a failing op serves nothing (rc 1) and leaks no op output" "rc=1" "$got"
got=$(cd "$REPO" && HIMMEL_SECRETS_OP=on OP_BIN="$TMP/no-such-op" "$HS" get TEST_HS_OP 2>&1; echo "rc=$?")
assert_eq "O6 a missing op binary serves nothing (rc 1)" "rc=1" "$got"
kreset
put TEST_HS_OP 'plainvalue'
got=$(cd "$REPO" && HIMMEL_SECRETS_OP=on OP_BIN="$OPSTUB" "$HS" get TEST_HS_OP 2>/dev/null)
assert_eq "O7 an existing keyring slot is unchanged with op on" "TEST_HS_OP=plainvalue" "$got"

kreset; rm -f "$OPLOG"
put TEST_HS_V 'sekret-keyring-val'
got=$(cd "$REPO" && "$HS" verify TEST_HS_V 2>&1; echo "rc=$?")
assert_eq "V1 verify passes for a keyring slot, names the layer" "ok TEST_HS_V (keyring)|rc=0" "$(printf '%s' "$got" | flat)"
assert_eq "V1 the value is not in the output" "0" "$(printf '%s' "$got" | grep -c 'sekret-keyring-val')"
got=$(cd "$REPO" && "$HS" verify TEST_HS_MISSING 2>&1; echo "rc=$?")
assert_eq "V2 verify fails for an unset slot" "unresolved TEST_HS_MISSING|rc=1" "$(printf '%s' "$got" | flat)"
put TEST_HS_V2 'op://v/i/f'
got=$(cd "$REPO" && HIMMEL_SECRETS_OP=on OP_BIN="$OPSTUB" "$HS" verify TEST_HS_V2 2>&1; echo "rc=$?")
assert_eq "V3 verify passes for an op reference" "ok TEST_HS_V2 (op)|rc=0" "$(printf '%s' "$got" | flat)"
assert_eq "V3 the op plaintext is not in the output" "0" "$(printf '%s' "$got" | grep -c "$OP_STUB_PLAIN")"
got=$(cd "$REPO" && HIMMEL_SECRETS_OP=on OP_BIN="$OPSTUB" OP_STUB_FAIL=1 "$HS" verify TEST_HS_V2 2>&1; echo "rc=$?")
assert_eq "V4 verify fails when op fails, and leaks nothing" "unresolved TEST_HS_V2|rc=1" "$(printf '%s' "$got" | flat)"
got=$(cd "$REPO" && TEST_HS_V3=envsecret "$HS" verify TEST_HS_V3 2>&1; echo "rc=$?")
assert_eq "V5 verify passes for an env slot without printing it" "ok TEST_HS_V3 (env)|rc=0" "$(printf '%s' "$got" | flat)"

kreset; rm -f "$OPLOG" "$OPLOG.argc"
put TEST_HS_SP 'op://My Vault/My Item/f'
got=$(cd "$REPO" && HIMMEL_SECRETS_OP=on OP_BIN="$OPSTUB" "$HS" verify TEST_HS_SP 2>&1; echo "rc=$?")
assert_eq "S1 a reference with spaces reaches op as one argument, not served raw" "op read -n -- op://My Vault/My Item/f|argc=4|unresolved TEST_HS_SP|rc=1" "$(cat "$OPLOG")|$(cat "$OPLOG.argc")|$(printf '%s' "$got" | flat)"
# shellcheck disable=SC2016
got=$(cd "$REPO" && TEST_HS_X='op://v/i/nope' HIMMEL_SECRETS_OP=on OP_BIN="$OPSTUB" "$HS" exec --keys TEST_HS_X -- sh -c 'printf "[%s]" "${TEST_HS_X-unset}"' 2>&1)
assert_eq "X1 exec drops an inherited reference that does not resolve" "[unset]" "$got"

echo
if [ "$FAILED" -eq 0 ]; then echo "All himmel-secrets op/verify tests passed."; else echo "$FAILED himmel-secrets op/verify test(s) failed."; exit 1; fi
