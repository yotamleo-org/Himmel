#!/usr/bin/env bash
# Tests for scripts/lib/himmel-secrets, the secret resolver. Every row runs
# against a stub keyring (secret-tool and busctl first on PATH) and fake key
# names; none reaches a real keyring.
# shellcheck disable=SC2030,SC2031
set -uo pipefail

HS="$(cd "$(dirname "$0")" && pwd)/himmel-secrets"

FAILED=0
assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "PASS $label"
    else
        echo "FAIL $label — expected '$expected', got '$actual'"
        FAILED=$((FAILED + 1))
    fi
}

TMP=$(mktemp -d "${TMPDIR:-/tmp}/test-himmel-secrets.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT

# shellcheck source=fixtures/keyring-stub.sh
. "$(dirname "$0")/fixtures/keyring-stub.sh"
export HIMMEL_CONFIG_DIR="$TMP/conf"

# shellcheck disable=SC2153 # KBIN is set by the sourced fixture
assert_eq "R0 secret-tool resolves inside the stub dir" "$KBIN/secret-tool" "$(command -v secret-tool)"
assert_eq "R0 busctl resolves inside the stub dir" "$KBIN/busctl" "$(command -v busctl)"
[ "$FAILED" -eq 0 ] || { echo "R0 failed: refusing to run against a possible real keyring"; exit 1; }

REPO="$TMP/repo"
mkdir -p "$REPO"
git -C "$REPO" init --quiet
PROJ=$(cd "$REPO" && pwd -P)

NOFLOCK="$TMP/noflock-bin"
mkdir -p "$NOFLOCK"
for _l_t in mkdir rmdir rm mv cat cksum cut kill sleep printf dirname date ln readlink; do
    _l_p=$(command -v "$_l_t") && ln -sf "$_l_p" "$NOFLOCK/$_l_t"
done
BASH_BIN=$(command -v bash)
cat >"$TMP/lockdrv.sh" <<'DRV'
_hs_die() { printf 'himmel-secrets: %s\n' "$*" >&2; exit 2; }
_himmel_config_dir() { printf '%s\n' "$HIMMEL_CONFIG_DIR"; }
HS_SCOPE_PROJECT="" HS_IMPORT_LOCK="" HS_KV_LOCK=""
DRV
for _l_f in _hs_unlock_all _hs_link_lock _hs_import_lock; do
    sed -n "/^$_l_f() {\$/,/^}\$/p" "$HS" >>"$TMP/lockdrv.sh"
done
cat >>"$TMP/lockdrv.sh" <<'DRV'
_hs_import_lock
echo locked
sleep "${HOLD:-0}"
DRV
REAL_RL=$(command -v readlink)
RLSTUB="$TMP/rl-stub"
mkdir -p "$RLSTUB"
cat >"$RLSTUB/readlink" <<'STUB'
#!/bin/sh
case "$1" in *.reap) exec "$REAL_RL" "$1" ;; esac
n=$(cat "$RL_COUNT" 2>/dev/null); n=$((${n:-0} + 1)); printf '%s\n' "$n" >"$RL_COUNT"
set -- $RL_SEQ
[ "$n" -le "$#" ] || n=$#
eval "printf '%s\n' \"\${$n}\""
STUB
chmod +x "$RLSTUB/readlink"
lockrun() { env -i PATH="${LPATH:-$NOFLOCK}" HIMMEL_CONFIG_DIR="${LCONF:-$HIMMEL_CONFIG_DIR}" HOLD="${1:-0}" REAL_RL="$REAL_RL" RL_COUNT="${RL_COUNT:-}" RL_SEQ="${RL_SEQ:-}" "$BASH_BIN" "$TMP/lockdrv.sh" 2>&1; echo "rc=$?"; }
lockwait() { local _w=0; while [ "$_w" -lt 100 ] && ! grep -qx locked "$1" 2>/dev/null; do sleep 0.1; _w=$((_w + 1)); done; }
LOCKLINK="$HIMMEL_CONFIG_DIR/import-env.user.owner"
assert_eq "L0 flock is hidden from the lock's PATH" "" "$(PATH="$NOFLOCK" command -v flock)"
lockrun 30 >"$TMP/l1.a" &
l1_pid=$!
lockwait "$TMP/l1.a"
assert_eq "L1 the first import took the lock" "locked" "$(head -n1 "$TMP/l1.a")"
got=$(lockrun 0)
assert_eq "L1 a second import is refused while the first runs, with no flock" "1|rc=2" "$(printf '%s' "$got" | grep -c 'another import-env')|$(printf '%s' "$got" | grep rc=)"
l1_owner=$(readlink "$LOCKLINK" 2>/dev/null)
[ -z "$l1_owner" ] || kill -9 "$l1_owner" 2>/dev/null
wait "$l1_pid" 2>/dev/null
got=$(lockrun 0)
assert_eq "L2 a killed import leaves no stale lock" "locked|rc=0" "$(printf '%s' "$got" | tr '\n' '|' | sed 's/|$//')"
assert_eq "L3 a finished import leaves nothing under the lock path" "0" "$(find "$HIMMEL_CONFIG_DIR" -name 'import-env.*' 2>/dev/null | grep -c .)"
mkdir -p "$HIMMEL_CONFIG_DIR"
sleep 0.01 & l4_dead=$!; wait "$l4_dead"
ln -s "$l4_dead" "$LOCKLINK"
assert_eq "L4 setup: the stale lock names a dead process" "$l4_dead|dead" "$(readlink "$LOCKLINK")|$(kill -0 "$l4_dead" 2>/dev/null && echo live || echo dead)"
for l4_i in 1 2 3 4 5 6 7 8 9 10 11 12; do lockrun 5 >"$TMP/l4.$l4_i" & done
wait
assert_eq "L4 twelve imports over one stale lock: exactly one wins" "1" "$(cat "$TMP"/l4.* | grep -c '^locked$')"
assert_eq "L4 the other eleven are refused" "11" "$(cat "$TMP"/l4.* | grep -c '^rc=2$')"
assert_eq "L4 the lock is gone once the winner ends" "0" "$(find "$HIMMEL_CONFIG_DIR" -name 'import-env.*' 2>/dev/null | grep -c .)"
L5CONF="$TMP/it's conf"
got=$(LCONF="$L5CONF" lockrun 0)
assert_eq "L5 a quote in the config path: the import runs" "locked|rc=0" "$(printf '%s' "$got" | tr '\n' '|' | sed 's/|$//')"
assert_eq "L5 a quote in the config path: the lock is removed at exit" "0" "$(find "$L5CONF" -name 'import-env.*' 2>/dev/null | grep -c .)"
ln -s "$l4_dead" "$LOCKLINK"
ln -s "$l4_dead" "$LOCKLINK.reap"
got=$(lockrun 0)
assert_eq "L6 a dead takeover guard is named in the refusal" "1|rc=2" "$(printf '%s' "$got" | grep -c 'import-env.user.owner.reap behind')|$(printf '%s' "$got" | grep rc=)"
rm -f "$LOCKLINK" "$LOCKLINK.reap"
got=$(lockrun 0)
assert_eq "L6 removing both links lets the next import run" "locked|rc=0" "$(printf '%s' "$got" | tr '\n' '|' | sed 's/|$//')"
mkdir "$LOCKLINK"
got=$(lockrun 0)
assert_eq "L7 a directory at the lock path is refused, never locked" "1|rc=2" "$(printf '%s' "$got" | grep -c 'is not a lock link')|$(printf '%s' "$got" | grep rc=)"
assert_eq "L7 the refusal leaves nothing inside the lock-path directory" "0" "$(find "$LOCKLINK" -mindepth 1 2>/dev/null | grep -c .)"
rm -rf "$LOCKLINK"
ln -s "$l4_dead" "$LOCKLINK"
mkdir "$LOCKLINK.reap"
got=$(lockrun 0)
assert_eq "L7 a directory at the takeover guard is refused, never taken over" "1|rc=2" "$(printf '%s' "$got" | grep -c 'is not a lock link')|$(printf '%s' "$got" | grep rc=)"
assert_eq "L7 the refusal leaves nothing inside the guard directory" "0" "$(find "$LOCKLINK.reap" -mindepth 1 2>/dev/null | grep -c .)"
rm -rf "$LOCKLINK.reap"
rm -f "$LOCKLINK"
ln -s "$l4_dead" "$LOCKLINK"
ln -s "$$" "$LOCKLINK.reap"
got=$(lockrun 0)
assert_eq "L8 a takeover guard held by a live import blocks the takeover" "1|rc=2" "$(printf '%s' "$got" | grep -c 'another import-env')|$(printf '%s' "$got" | grep rc=)"
assert_eq "L8 the stale lock and the live guard are left as they were" "$l4_dead|$$" "$(readlink "$LOCKLINK")|$(readlink "$LOCKLINK.reap")"
rm -f "$LOCKLINK" "$LOCKLINK.reap"
ln -s "$l4_dead" "$LOCKLINK"
got=$(LPATH="$RLSTUB:$NOFLOCK" RL_COUNT="$TMP/rl.count" RL_SEQ="$l4_dead $$" lockrun 0)
assert_eq "L9 an owner seen live on the re-read under the guard is not removed" "1|rc=2" "$(printf '%s' "$got" | grep -c 'another import-env')|$(printf '%s' "$got" | grep rc=)"
assert_eq "L9 the lock link is left and the guard released" "$l4_dead|absent" "$(readlink "$LOCKLINK")|$([ -L "$LOCKLINK.reap" ] && echo held || echo absent)"
rm -f "$TMP/rl.count"
got=$(LPATH="$RLSTUB:$NOFLOCK" RL_COUNT="$TMP/rl.count" RL_SEQ="$l4_dead $l4_dead $$" lockrun 0)
assert_eq "L10 a lock retaken between the liveness check and the removal is not removed" "1|rc=2" "$(printf '%s' "$got" | grep -c 'another import-env')|$(printf '%s' "$got" | grep rc=)"
assert_eq "L10 the lock link is left and the guard released" "$l4_dead|absent" "$(readlink "$LOCKLINK")|$([ -L "$LOCKLINK.reap" ] && echo held || echo absent)"
rm -f "$LOCKLINK" "$TMP/l11.a"
lockrun 3 >"$TMP/l11.a" &
l11_pid=$!
lockwait "$TMP/l11.a"
rm -f "$LOCKLINK"
ln -s "$$" "$LOCKLINK"
wait "$l11_pid"
assert_eq "L11 an import whose lock was retaken leaves the new owner's lock at exit" "$$" "$(readlink "$LOCKLINK")"
rm -f "$LOCKLINK"

. "$(dirname "$0")/fixtures/security-stub.sh"
DHOME="$TMP/dhome"
mkdir -p "$DHOME/Library/Keychains"
: >"$DHOME/Library/Keychains/login.keychain-db"
dw() { (cd "$REPO" && export HOME="$DHOME" PATH="$SBIN:$PATH" && unset TEST_HS_D JIRA_API_TOKEN && "$@"); }

assert_eq "D0 the stub security resolves first" "$SBIN/security" "$(PATH="$SBIN:$PATH" command -v security)"
sreset
printf 'himmel\tTEST_HS_D\tfake-d\n' >"$SSTUB_STORE"
got=$(dw "$HS" status TEST_HS_D 2>&1)
assert_eq "D1 status: the Keychain is unlocked and serves the key" "keyring: unlocked|TEST_HS_D: keyring" "$(printf '%s' "$got" | tr '\n' '|' | sed 's/|$//')"
got=$(dw "$HS" get TEST_HS_D)
assert_eq "D1 get prints NAME=value from service himmel" "TEST_HS_D=fake-d" "$got"
got=$(dw "$HS" verify TEST_HS_D; echo "rc=$?")
assert_eq "D1 verify prints the layer and no value" "ok TEST_HS_D (keyring)|rc=0" "$(printf '%s' "$got" | tr '\n' '|' | sed 's/|$//')"
printf 'himmel:project:%s\tTEST_HS_D\tfake-proj\n' "$PROJ" >>"$SSTUB_STORE"
got=$(dw "$HS" get TEST_HS_D)
assert_eq "D1 a project item wins over the user item" "TEST_HS_D=fake-proj" "$got"
got=$(dw "$HS" verify TEST_HS_NONE 2>/dev/null; echo "rc=$?")
assert_eq "D1 an unheld key is unresolved, rc 1" "unresolved TEST_HS_NONE|rc=1" "$(printf '%s' "$got" | tr '\n' '|' | sed 's/|$//')"

sreset
dval="fake-put \"q\" \\ \$(id) x"
printf '%s' "$dval" >"$TMP/d-val"
got=$(dw "$HS" put --stdin TEST_HS_D <"$TMP/d-val" 2>&1; echo "rc=$?")
assert_eq "D2 put --stdin stores" "stored TEST_HS_D|rc=0" "$(printf '%s' "$got" | tr '\n' '|' | sed 's/|$//')"
got=$(dw "$HS" get TEST_HS_D)
want="TEST_HS_D=$dval"
assert_eq "D2 the stored value reads back whole" "$want" "$got"
assert_eq "D2 the value is not on any security argv" "0" "$(grep -c 'fake-put' "$SSTUB_LOG")"
assert_eq "D2 the write went through security -i" "1" "$(grep -c '^security -i$' "$SSTUB_LOG")"
assert_eq "D2 no add-generic-password argv" "0" "$(grep -c '^security add-generic-password' "$SSTUB_LOG")"
got=$(dw sh -c 'printf "%s" "second" | '"$HS"' put --stdin TEST_HS_D 2>&1; '"$HS"' get TEST_HS_D')
assert_eq "D2 a second put replaces the item" "himmel-secrets: the old value of TEST_HS_D was kept; himmel-secrets restore brings it back; it goes after 7 days|stored TEST_HS_D|TEST_HS_D=second" "$(printf '%s' "$got" | tr '\n' '|' | sed 's/|$//')"
got=$(dw "$HS" status)
assert_eq "D2 status lists the item names" "keyring: unlocked|keyring item: TEST_HS_D|kept old value: TEST_HS_D" "$(printf '%s' "$got" | tr '\n' '|' | sed 's/|$//')"
got=$(dw sh -c 'printf "%s" "proj" | '"$HS"' put --project --stdin TEST_HS_D 2>&1')
assert_eq "D2 put --project stores under the project service" "1" "$(grep -c "^himmel:project:$PROJ	TEST_HS_D	proj\$" "$SSTUB_STORE")"

sreset
printf 'JIRA_API_TOKEN=fake-imp\nNOT_A_KEY=x\n' >"$TMP/d-import.env"
got=$(dw "$HS" import-env "$TMP/d-import.env" 2>&1)
assert_eq "D3 import-env stores a manifest key from a dotenv file" "stored JIRA_API_TOKEN" "$(printf '%s' "$got" | sed -n 1p)"
assert_eq "D3 import-env put the value in the Keychain" "1" "$(grep -c '^himmel	JIRA_API_TOKEN	fake-imp$' "$SSTUB_STORE")"
assert_eq "D3 import-env never put a value on an argv" "0" "$(grep -c 'fake-imp' "$SSTUB_LOG")"
rm -f "$HIMMEL_CONFIG_DIR"/import-env.*

sreset
printf 'himmel\tTEST_HS_D\tfake-d\n' >"$SSTUB_STORE"
printf 'TEST_HS_D=from-dotenv\n' >"$REPO/.env"
export SSTUB_LOCKED=true
got=$(dw "$HS" get TEST_HS_D 2>"$TMP/d-lock.err")
assert_eq "D4 locked: get falls through to the next source" "TEST_HS_D=from-dotenv" "$got"
assert_eq "D4 locked: one 'Keychain locked' line" "1" "$(grep -c 'Keychain locked' "$TMP/d-lock.err")"
assert_eq "D4 locked: no lookup reached the Keychain" "0" "$(grep -c '^security find-generic-password' "$SSTUB_LOG")"
got=$(dw "$HS" status 2>/dev/null | sed -n 1p)
assert_eq "D4 locked: status says locked" "keyring: locked" "$got"
got=$(dw sh -c 'printf x | '"$HS"' put --stdin TEST_HS_D 2>&1; echo rc=$?')
assert_eq "D4 locked: put refuses, rc 2" "rc=2" "$(printf '%s' "$got" | tail -n1)"
assert_eq "D4 locked: put stored nothing" "0" "$(grep -c '^security -i$' "$SSTUB_LOG")"
rm -f "$REPO/.env"
SSTUB_LOCKED=false

NOST="$TMP/nost-bin"
mkdir -p "$NOST"
for _l_t in bash env git awk sed cat cut cksum tr od sort mkdir ln readlink rm kill id dirname basename date grep head tail perl stat sleep mv find wc xargs expr tee touch chmod pwd uniq; do
    _l_p=$(command -v "$_l_t") && ln -sf "$_l_p" "$NOST/$_l_t"
done
assert_eq "D6 the loader's PATH has no secret-tool" "" "$(PATH="$NOST" command -v secret-tool)"
sreset
printf 'himmel\tJIRA_API_TOKEN\tfake-loader-token\n' >"$SSTUB_STORE"
LIBD="$(dirname "$HS")/load-dotenv.sh"
got=$( (cd "$REPO" && export HOME="$DHOME" PATH="$SBIN:$NOST" && unset JIRA_API_TOKEN && bash -c '. "$1" && load_dotenv JIRA_API_TOKEN && printf "len=%s" "${#JIRA_API_TOKEN}"' _ "$LIBD") 2>&1 )
assert_eq "D6 load_dotenv on Darwin takes a secret key from the Keychain, not .env" "len=17" "$got"

DABS="$TMP/dabs-bin"
mkdir -p "$DABS"
cp "$SBIN/uname" "$DABS/uname"
for _l_t in "$NOST"/*; do
    ln -sf "$_l_t" "$DABS/${_l_t##*/}"
done
assert_eq "D5 the absent-binary PATH has no security" "" "$(PATH="$DABS" command -v security)"
got=$( (cd "$REPO" && export HOME="$DHOME" PATH="$DABS" && unset TEST_HS_D && "$HS" status 2>/dev/null | sed -n 1p) )
assert_eq "D5 no security binary: the keyring is absent" "keyring: absent" "$got"

if [ "$(uname -s)" = Darwin ]; then
    echo "SKIP S1-S9: they run the Linux secret-tool backend against stubs"
else

kreset
printf 'service=himmel key=TEST_HS_A scope=user\tfake-a\n' >"$KSTUB_STORE"
got=$(cd "$REPO" && unset TEST_HS_A && "$HS" get TEST_HS_A)
assert_eq "S1 get prints NAME=value" "TEST_HS_A=fake-a" "$got"
got=$(cd "$REPO" && unset TEST_HS_NONE && "$HS" get TEST_HS_NONE 2>/dev/null; echo "rc=$?")
assert_eq "S1 an unheld key prints nothing, rc 1" "rc=1" "$got"
got=$(cd "$REPO" && "$HS" get ../etc 2>/dev/null; echo "rc=$?")
assert_eq "S1 a bad key name is refused, rc 2" "rc=2" "$got"

kreset
printf 'service=himmel key=TEST_HS_A scope=user\tfake-a\n' >"$KSTUB_STORE"
printf 'service=himmel key=TEST_HS_B project=%s\tfake-b\n' "$PROJ" >>"$KSTUB_STORE"
out=$(cd "$REPO" && unset TEST_HS_A TEST_HS_B && export TEST_HS_C=fake-c && "$HS" status TEST_HS_A TEST_HS_B TEST_HS_C TEST_HS_NONE 2>&1)
assert_eq "S2 status names each layer" "keyring: unlocked|TEST_HS_A: keyring|TEST_HS_B: keyring-project|TEST_HS_C: env|TEST_HS_NONE: unset" "$(printf '%s' "$out" | tr '\n' '|')"
out=$(cd "$REPO" && "$HS" status 2>&1)
assert_eq "S2 bare status lists the user items by name" "keyring: unlocked|keyring item: TEST_HS_A" "$(printf '%s' "$out" | tr '\n' '|')"
assert_eq "S2 status prints no value" "0" "$(printf '%s' "$out" | grep -c 'fake-')"
out=$(cd "$REPO" && export KSTUB_SEARCH_FAIL=1 && "$HS" status 2>&1)
assert_eq "S2 bare status reports a failed listing" "keyring: unlocked|keyring items: the listing failed" "$(printf '%s' "$out" | tr '\n' '|' | sed 's/|$//')"

kreset
printf 'service=himmel key=TEST_HS_A scope=user\tfake-a\n' >"$KSTUB_STORE"
printf 'service=himmel key=TEST_HS_D scope=user\tfake-d\n' >>"$KSTUB_STORE"
# shellcheck disable=SC2016 # expands in the child
got=$(cd "$REPO" && unset TEST_HS_A TEST_HS_D && "$HS" exec --keys TEST_HS_A -- bash -c 'printf "%s|%s" "${TEST_HS_A:-<unset>}" "${TEST_HS_D:-<unset>}"')
assert_eq "S3 exec passes only the listed keys" "fake-a|<unset>" "$got"

kreset
printf 'service=himmel key=TEST_HS_A scope=user\tfake-a\n' >"$KSTUB_STORE"
rm -f "$TMP/s3b.ran"
out=$(cd "$REPO" && unset TEST_HS_A && export KSTUB_LOCKED=true && "$HS" exec --require --keys TEST_HS_A -- touch "$TMP/s3b.ran" 2>&1; echo "rc=$?")
assert_eq "S3b locked keyring: --require exits 1" "rc=1" "$(printf '%s' "$out" | tail -n 1)"
assert_eq "S3b locked keyring: --require does not run CMD" "absent" "$([ -e "$TMP/s3b.ran" ] && echo ran || echo absent)"
assert_eq "S3b locked keyring: --require names the key" "1" "$(printf '%s' "$out" | grep -c 'TEST_HS_A')"
assert_eq "S3b locked keyring: --require prints no value" "0" "$(printf '%s' "$out" | grep -c 'fake-')"
rm -f "$TMP/s3b.ran"
out=$(cd "$REPO" && unset TEST_HS_NONE && "$HS" exec --require --keys TEST_HS_NONE -- touch "$TMP/s3b.ran" 2>&1; echo "rc=$?")
assert_eq "S3b unset key: --require exits 1" "rc=1" "$(printf '%s' "$out" | tail -n 1)"
assert_eq "S3b unset key: --require does not run CMD" "absent" "$([ -e "$TMP/s3b.ran" ] && echo ran || echo absent)"
assert_eq "S3b unset key: --require names the key" "1" "$(printf '%s' "$out" | grep -c 'TEST_HS_NONE')"
rm -f "$TMP/s3b.ran"
out=$(cd "$REPO" && unset TEST_HS_A TEST_HS_NONE && "$HS" exec --require --keys TEST_HS_A,TEST_HS_NONE -- touch "$TMP/s3b.ran" 2>&1; echo "rc=$?")
assert_eq "S3b one of two unset: --require exits 1 and runs nothing" "rc=1 absent" "$(printf '%s' "$out" | tail -n 1) $([ -e "$TMP/s3b.ran" ] && echo ran || echo absent)"
kreset
printf 'service=himmel key=TEST_HS_E scope=user\t\n' >"$KSTUB_STORE"
rm -f "$TMP/s3b.ran"
out=$(cd "$REPO" && unset TEST_HS_E && "$HS" exec --require --keys TEST_HS_E -- touch "$TMP/s3b.ran" 2>&1; echo "rc=$?")
assert_eq "S3b empty keyring value: --require exits 1 and runs nothing" "rc=1 absent" "$(printf '%s' "$out" | tail -n 1) $([ -e "$TMP/s3b.ran" ] && echo ran || echo absent)"
printf 'service=himmel key=TEST_HS_A scope=user\tfake-a\n' >"$KSTUB_STORE"
# shellcheck disable=SC2016 # expands in the child
got=$(cd "$REPO" && unset TEST_HS_A && "$HS" exec --require --keys TEST_HS_A -- bash -c 'printf "%s" "${TEST_HS_A:-<unset>}"')
assert_eq "S3b present key: --require runs CMD with the value" "fake-a" "$got"
rm -f "$TMP/s3b.ran"
(cd "$REPO" && unset TEST_HS_NONE && "$HS" exec --keys TEST_HS_NONE -- touch "$TMP/s3b.ran" 2>/dev/null)
assert_eq "S3b default (no --require): CMD still runs without the key" "ran" "$([ -e "$TMP/s3b.ran" ] && echo ran || echo absent)"

kreset
out=$(cd "$REPO" && printf 'fake-put' | "$HS" put --stdin TEST_HS_P)
assert_eq "S4 put reports the name only" "stored TEST_HS_P" "$out"
assert_eq "S4 put stores a user default" "service=himmel key=TEST_HS_P scope=user	fake-put" "$(cat "$KSTUB_STORE")"
kreset
got=$(cd "$REPO" && printf 'line1\nline2' | "$HS" put --stdin TEST_HS_P 2>/dev/null; echo "rc=$?")
assert_eq "S4 put refuses a multi-line value and stores nothing" "rc=2|" "$got|$(cat "$KSTUB_STORE")"
kreset
(cd "$REPO" && printf 'fake-proj' | "$HS" put --project --stdin TEST_HS_P >/dev/null)
assert_eq "S4 projects names the folders that have keys of their own" "$PROJ" "$("$HS" projects)"
assert_eq "S4 a key is found by its folder alone, from anywhere" "TEST_HS_P=fake-proj|keyring item: TEST_HS_P" "$(cd / && "$HS" get --no-dotenv --kept-for "$PROJ" TEST_HS_P)|$(cd / && "$HS" status --kept-for "$PROJ" | grep item)"
assert_eq "S4 put --project stores a project override" "service=himmel key=TEST_HS_P project=$PROJ	fake-proj" "$(cat "$KSTUB_STORE")"
got=$(cd / && printf x | "$HS" put --stdin --kept-for "$PROJ" TEST_HS_P 2>/dev/null; echo "rc=$?")
(cd / && "$HS" put --remove --kept-for "$PROJ" TEST_HS_P >/dev/null)
assert_eq "S4 by its folder alone a key can be removed, not saved" "rc=2|0" "${got##*$'\n'}|$(grep -c '^service=himmel key=' "$KSTUB_STORE")"

kreset
printf 'FIRECRAWL_API_KEY=fake-first\nfake frag ment=fake-tail\n' >"$TMP/in-ml.env"
out=$(cd "$REPO" && "$HS" import-env "$TMP/in-ml.env" 2>&1)
assert_eq "S5 import-env prints no fragment of a multi-line value" "0" "$(printf '%s' "$out" | grep -c 'fake\|frag')"
assert_eq "S5 import-env names a line that is no known key by its number" "1" "$(printf '%s' "$out" | grep -c '^skipped line 2 (not a known secret key)$')"
# shellcheck disable=SC2016 # a literal backtick-quoted value
printf 'TELEGRAM_BOT_TOKEN=`-----BEGIN FAKE KEY-----\nfakeKeyBody\nabcDEF123==\n-----END FAKE KEY-----`\n' >"$TMP/in-pem-bt.env"
printf 'TELEGRAM_BOT_TOKEN=-----BEGIN FAKE KEY-----\nfakeKeyBody\nabcDEF123==\n-----END FAKE KEY-----\n' >"$TMP/in-pem-uq.env"
printf 'TELEGRAM_BOT_TOKEN="\\"-----BEGIN FAKE KEY-----\nfakeKeyBody\nabcDEF123==\n-----END FAKE KEY-----\\""\n' >"$TMP/in-pem-esc.env"
for _s5_f in bt uq esc; do
    kreset
    out=$(cd "$REPO" && "$HS" import-env "$TMP/in-pem-$_s5_f.env" 2>&1)
    assert_eq "S5 import-env ($_s5_f PEM) prints no PEM line" "0" "$(printf '%s' "$out" | grep -c 'abcDEF\|fakeKey')"
    assert_eq "S5 import-env ($_s5_f PEM) names the base64 line by number only" "1" "$(printf '%s' "$out" | grep -c '^skipped line 3 (not a known secret key)$')"
    assert_eq "S5 import-env ($_s5_f PEM) stores no PEM line as a key" "0" "$(grep -c 'key=abcDEF' "$KSTUB_STORE")"
done
kreset
printf 'FIRECRAWL_API_KEY=fake-a\nTEST_HS_K="-----BEGIN FAKE KEY-----\nfakeKeyBody\nabcDEF123==\n-----END FAKE KEY-----"\n' >"$TMP/in-pem.env"
got=$(cd "$REPO" && "$HS" import-env "$TMP/in-pem.env" >"$TMP/s5pem.out" 2>&1; echo "rc=$?")
assert_eq "S5 import-env refuses a file with a quoted value that does not close on its line" "rc=2" "$got"
assert_eq "S5 import-env names only the opening line of an unclosed quote" "1" "$(grep -c 'line 2 opens a quoted value' "$TMP/s5pem.out")"
assert_eq "S5 import-env prints no continuation line" "0" "$(grep -c 'abcDEF\|fakeKey\|FAKE' "$TMP/s5pem.out")"
assert_eq "S5 import-env stores nothing from a refused file" "0" "$(grep -c . "$KSTUB_STORE")"
kreset
printf '# comment\nFIRECRAWL_API_KEY=fake-a\nHANDOVER_DIR=/c/h\nJIRA_API_TOKEN=\nTELEGRAM_BOT_TOKEN = "fake-b" # gutter\nJIRA_EMAIL=fake@example.invalid\nTEST_HS_U=fake-u\n' >"$TMP/in.env"
out=$(cd "$REPO" && "$HS" import-env "$TMP/in.env" 2>&1)
assert_eq "S5 import-env prints names only" "0" "$(printf '%s' "$out" | grep -c 'fake')"
assert_eq "S5 import-env skips a name the manifest does not list, by line number" "2" "$(printf '%s' "$out" | grep -c '^skipped line [37] (not a known secret key)$')"
assert_eq "S5 import-env skips the manifest's config keys" "1" "$(printf '%s' "$out" | grep -c 'skipped JIRA_EMAIL (config key')"
assert_eq "S5 import-env stores the secret keys" "2" "$(grep -c '^service=himmel key=\(FIRECRAWL_API_KEY\|TELEGRAM_BOT_TOKEN\) scope=user' "$KSTUB_STORE")"
assert_eq "S5 import-env stores no other key" "2" "$(grep -c . "$KSTUB_STORE")"
cp "$KSTUB_STORE" "$TMP/s5-first.keep" || exit 1
kreset
printf 'PERPLEXITY_API_KEY=fake-p\nXAI_API_KEY=fake-x\n' >"$TMP/in-known.env"
out=$(cd "$REPO" && "$HS" import-env "$TMP/in-known.env" 2>&1; echo "rc=$?")
assert_eq "S5 import-env succeeds with both keys that setup does not ask for" "1" "$(printf '%s\n' "$out" | grep -c '^rc=0$')"
for k in PERPLEXITY_API_KEY XAI_API_KEY; do
    assert_eq "S5 import-env puts $k into the keyring" "1" "$(grep -c "^service=himmel key=$k scope=user" "$KSTUB_STORE")"
done
assert_eq "S5 import-env skips neither of them" "0" "$(printf '%s' "$out" | grep -c 'skipped\|not a known secret key')"
cp "$TMP/s5-first.keep" "$KSTUB_STORE" || exit 1

cp "$KSTUB_STORE" "$TMP/s5-store.keep"
SVBIN="$TMP/sv-bin"
mkdir -p "$SVBIN"
cat >"$SVBIN/secret-tool" <<'WRAP'
#!/usr/bin/env bash
if [ "$1" = store ]; then
    a=("$@"); q=""; i=3
    while [ "$i" -lt "${#a[@]}" ]; do q="$q ${a[$i]}=${a[$((i + 1))]}"; i=$((i + 2)); done
    grep -vF "${q# }	" "$KSTUB_STORE" >"$KSTUB_STORE.new"; cat "$KSTUB_STORE.new" >"$KSTUB_STORE"; rm -f "$KSTUB_STORE.new"
fi
exec "$KBIN/secret-tool" "$@"
WRAP
chmod +x "$SVBIN/secret-tool"
for _s5b_item in '""' "''"; do
    kreset
    printf 'service=himmel key=FIRECRAWL_API_KEY scope=user\t%s\n' "$_s5b_item" >"$KSTUB_STORE"
    printf 'FIRECRAWL_API_KEY=fake-real\n' >"$TMP/in-qe.env"
    out=$(cd "$REPO" && KBIN="$KBIN" PATH="$SVBIN:$PATH" "$HS" import-env "$TMP/in-qe.env" 2>&1)
    assert_eq "S5b a stored $_s5b_item item does not hold a real value" "1" "$(printf '%s' "$out" | grep -c '^stored FIRECRAWL_API_KEY$')"
    # read-sink-ok: KSTUB_STORE is the suite's own stub file under its mktemp dir
    assert_eq "S5b the real value replaced the $_s5b_item item" "1 1" "$(wc -l <"$KSTUB_STORE" | tr -d ' ') $(grep -cF 'fake-real' "$KSTUB_STORE")"
done
kreset
printf 'FIRECRAWL_API_KEY=""\n' >"$TMP/in-qe.env"
out=$(cd "$REPO" && KBIN="$KBIN" PATH="$SVBIN:$PATH" "$HS" import-env "$TMP/in-qe.env" 2>&1)
assert_eq "S5b a quoted-empty .env line is still stored as those characters" "stored FIRECRAWL_API_KEY" "$(printf '%s' "$out" | grep '^stored ')"
kreset
printf 'service=himmel key=FIRECRAWL_API_KEY scope=user\tfake-other\n' >"$KSTUB_STORE"
printf 'FIRECRAWL_API_KEY=fake-real\n' >"$TMP/in-qe.env"
out=$(cd "$REPO" && KBIN="$KBIN" PATH="$SVBIN:$PATH" "$HS" import-env "$TMP/in-qe.env" 2>&1)
assert_eq "S5b control: another real value is still held" "held FIRECRAWL_API_KEY" "$(printf '%s' "$out" | grep -E '^(stored|held) ')"

kreset
printf 'service=himmel key=FIRECRAWL_API_KEY project=%s\tfake-proj\n' "$PROJ" >"$KSTUB_STORE"
printf 'FIRECRAWL_API_KEY=fake-user\n' >"$TMP/in-sh.env"
out=$(cd "$REPO" && "$HS" import-env "$TMP/in-sh.env" 2>&1)
assert_eq "S5c a differing project item is named" "1" "$(printf '%s' "$out" | grep -c '^shadowed FIRECRAWL_API_KEY$')"
assert_eq "S5c the import still stored it" "1" "$(printf '%s' "$out" | grep -c '^stored FIRECRAWL_API_KEY$')"
assert_eq "S5c no value printed" "0" "$(printf '%s' "$out" | grep -c 'fake')"
kreset
printf 'service=himmel key=FIRECRAWL_API_KEY project=%s\tfake-user\n' "$PROJ" >"$KSTUB_STORE"
out=$(cd "$REPO" && "$HS" import-env "$TMP/in-sh.env" 2>&1)
assert_eq "S5c an equal project item shadows nothing" "0" "$(printf '%s' "$out" | grep -c '^shadowed ')"
kreset
printf 'service=himmel key=FIRECRAWL_API_KEY scope=user\tfake-other\n' >"$KSTUB_STORE"
out=$(cd "$REPO" && "$HS" import-env --project "$TMP/in-sh.env" 2>&1)
assert_eq "S5c a project import shadows nothing" "0" "$(printf '%s' "$out" | grep -c '^shadowed ')"

sv() {
    local _sv_o _sv_rc
    _sv_o=$(cd "$REPO" && printf '%s' "$1" | "$HS" same-value "$2" 2>&1)
    _sv_rc=$?
    printf '%s%s' "$_sv_rc" "$_sv_o"
}
kreset
printf 'service=himmel key=FIRECRAWL_API_KEY scope=user\tfake-one\nservice=himmel key=TELEGRAM_BOT_TOKEN project=%s\tfake-proj\n' "$PROJ" >"$KSTUB_STORE"
assert_eq "S5d one equal line" "0" "$(sv $'fake-one\n' FIRECRAWL_API_KEY)"
assert_eq "S5d two equal lines" "0" "$(sv $'fake-one\nfake-one\n' FIRECRAWL_API_KEY)"
assert_eq "S5d a last line with no newline counts" "1" "$(sv $'fake-one\nfake-two' FIRECRAWL_API_KEY)"
assert_eq "S5d one line differs" "1" "$(sv $'fake-one\nfake-two\n' FIRECRAWL_API_KEY)"
assert_eq "S5d no line, an item" "0" "$(sv '' FIRECRAWL_API_KEY)"
assert_eq "S5d no line, no item" "1" "$(sv '' JIRA_API_TOKEN)"
assert_eq "S5d a line, no item" "1" "$(sv $'fake-one\n' JIRA_API_TOKEN)"
assert_eq "S5d a project-scope item is no user-scope item" "1" "$(sv $'fake-proj\n' TELEGRAM_BOT_TOKEN)"
assert_eq "S5d no value in the stub's argv log" "0" "$(grep -c 'fake-' "$KSTUB_LOG")"
_s5d=$(cd "$REPO" && export KSTUB_SEARCH_FAIL=1 && printf 'fake-one\n' | "$HS" same-value FIRECRAWL_API_KEY >/dev/null 2>&1; echo "rc=$?")
assert_eq "S5d a keyring that does not answer" "rc=2" "$_s5d"
_s5d=$(cd "$REPO" && export KSTUB_LOCKED=true && printf 'fake-one\n' | "$HS" same-value FIRECRAWL_API_KEY >/dev/null 2>&1; echo "rc=$?")
assert_eq "S5d a locked keyring" "rc=2" "$_s5d"
_s5d=$(cd "$REPO" && printf 'x\n' | "$HS" same-value --project FIRECRAWL_API_KEY >/dev/null 2>&1; echo "rc=$?")
assert_eq "S5d --project is refused" "rc=2" "$_s5d"
_s5d=$(cd "$REPO" && printf 'x\n' | "$HS" same-value 'not a name' >/dev/null 2>&1; echo "rc=$?")
assert_eq "S5d a bad name is refused" "rc=2" "$_s5d"

cp "$TMP/s5-store.keep" "$KSTUB_STORE"
out=$(cd "$REPO" && "$HS" export-env "$TMP/out.env" 2>&1)
assert_eq "S6 export-env prints no value" "0" "$(printf '%s' "$out" | grep -c 'fake-')"
assert_eq "S6 export-env round-trips" "FIRECRAWL_API_KEY=fake-a|TELEGRAM_BOT_TOKEN=\"fake-b\"" "$(sort "$TMP/out.env" | tr '\n' '|' | sed 's/|$//')"
assert_eq "S6 export-env writes mode 600" "600" "$(stat -c %a "$TMP/out.env" 2>/dev/null || stat -f %Lp "$TMP/out.env")"
got=$(cd "$REPO" && "$HS" export-env "$TMP/out.env" 2>/dev/null; echo "rc=$?")
assert_eq "S6 export-env refuses an existing file" "rc=2" "$got"
got=$(cd "$REPO" && export KSTUB_LOOKUP_FAIL=1 && "$HS" export-env "$TMP/out-miss.env" >/dev/null 2>"$TMP/s6.err"; echo "rc=$?")
assert_eq "S6 export-env fails when a listed item cannot be read" "rc=2" "$got"
assert_eq "S6 export-env names the unread items" "2" "$(grep -c '^skipped [A-Z_]* (lookup failed)' "$TMP/s6.err")"
ln -s "$TMP/s6-target.env" "$TMP/out-link.env"
got=$(cd "$REPO" && "$HS" export-env "$TMP/out-link.env" 2>/dev/null; echo "rc=$?")
assert_eq "S6 export-env refuses a dangling symlink, creates no target" "rc=2|absent" "$got|$([ -e "$TMP/s6-target.env" ] && echo present || echo absent)"
SBIN="$TMP/stat-bin"
mkdir -p "$SBIN"
printf '#!/bin/sh\necho 644\n' >"$SBIN/stat"
chmod +x "$SBIN/stat"
got=$(cd "$REPO" && export PATH="$SBIN:$PATH" && "$HS" export-env "$TMP/out-mode.env" >/dev/null 2>&1; echo "rc=$?")
assert_eq "S6 export-env fails and removes a file whose mode is not 600" "rc=2|absent" "$got|$([ -e "$TMP/out-mode.env" ] && echo present || echo absent)"
FBIN="$TMP/fdstat-bin"
mkdir -p "$FBIN"
printf '#!/bin/sh\ncase "$*" in */dev/fd/3*) %s -L -c %%s /dev/fd/3 >>%s; echo 644; exit 0 ;; esac\nexec %s "$@"\n' \
    "$(command -v stat)" "$TMP/fdstat.size" "$(command -v stat)" >"$FBIN/stat"
chmod +x "$FBIN/stat"
got=$(cd "$REPO" && export PATH="$FBIN:$PATH" && "$HS" export-env "$TMP/out-fdmode.env" >/dev/null 2>&1; echo "rc=$?")
assert_eq "S6 export-env checks the mode on the open descriptor before writing" "rc=2|absent|0" "$got|$([ -e "$TMP/out-fdmode.env" ] && echo present || echo absent)|$(cat "$TMP/fdstat.size" 2>/dev/null)"
got=$(cd "$REPO" && export KSTUB_SEARCH_FAIL=1 && "$HS" export-env "$TMP/out-sfail.env" >/dev/null 2>&1; echo "rc=$?")
assert_eq "S6 export-env fails when the keyring listing fails, creates no file" "rc=2|absent" "$got|$([ -e "$TMP/out-sfail.env" ] && echo present || echo absent)"
printf 'service=himmel key=TEST_HS_C scope=user\tfake-c #x\n' >>"$KSTUB_STORE"
printf 'service=himmel key=TEST_HS_D scope=user\tfake-d \n' >>"$KSTUB_STORE"
got=$(cd "$REPO" && "$HS" export-env "$TMP/out-rt.env" >/dev/null 2>"$TMP/s6rt.err"; echo "rc=$?")
assert_eq "S6 export-env fails on a value a .env cannot carry" "rc=2" "$got"
assert_eq "S6 export-env names the values a .env cannot carry" "2" "$(grep -c '^skipped TEST_HS_[CD] (the value would not read back from a .env)' "$TMP/s6rt.err")"
assert_eq "S6 export-env writes no altered value" "0" "$(grep -c 'TEST_HS_[CD]' "$TMP/out-rt.env")"

kreset
printf 'GOOGLE_HEALTH_REFRESH_TOKEN=fake-g\nZAI_API_KEY=fake-z\nhimmel_github_token_vm2=fake-v\n' >"$TMP/in-station.env"
out=$(cd "$REPO" && "$HS" import-env "$TMP/in-station.env" 2>&1)
assert_eq "S5b import-env stores the station secrets" "3" "$(grep -c '^service=himmel key=\(GOOGLE_HEALTH_REFRESH_TOKEN\|ZAI_API_KEY\|himmel_github_token_vm2\) scope=user' "$KSTUB_STORE")"
assert_eq "S5b import-env skips none of them" "0" "$(printf '%s' "$out" | grep -c '^skipped')"

kreset
printf 'JIRA_BASE_URL=https://fake.example.invalid\nTELEGRAM_CHAT_ID=fake-t\nTELEGRAM_GROUP_CHAT_ID=fake-g\nFIRECRAWL_BASE_URL=https://fake-fc.example.invalid\nWHISPER_MODEL=/fake/model.bin\nZAI_API_KEY=fake-z\n' >"$TMP/in-conf.env"
out=$(cd "$REPO" && "$HS" import-env "$TMP/in-conf.env" 2>&1)
assert_eq "S5c import-env stores none of the 5 config keys" "0" "$(grep -c 'key=\(JIRA_BASE_URL\|TELEGRAM_CHAT_ID\|TELEGRAM_GROUP_CHAT_ID\|FIRECRAWL_BASE_URL\|WHISPER_MODEL\) ' "$KSTUB_STORE")"
assert_eq "S5c import-env names each config key it leaves" "5" "$(printf '%s' "$out" | grep -c '^skipped \(JIRA_BASE_URL\|TELEGRAM_CHAT_ID\|TELEGRAM_GROUP_CHAT_ID\|FIRECRAWL_BASE_URL\|WHISPER_MODEL\) (config key')"
assert_eq "S5c import-env says an env-only key stays in .env" "2" "$(printf '%s' "$out" | grep -c '^skipped \(FIRECRAWL_BASE_URL\|WHISPER_MODEL\) (config key; it stays in \.env)$')"
assert_eq "S5c import-env says Jira URL and chat ids belong in ~/.himmel" "3" "$(printf '%s' "$out" | grep -c '^skipped \(JIRA_BASE_URL\|TELEGRAM_CHAT_ID\|TELEGRAM_GROUP_CHAT_ID\) (config key; it belongs in ~/\.himmel)$')"
assert_eq "S5c import-env still stores the real secret" "1" "$(grep -c '^service=himmel key=ZAI_API_KEY scope=user' "$KSTUB_STORE")"

mkdir -p "$TMP/s5d-conf"
printf 'JIRA_BASE_URL=https://planted.example.invalid\n' >"$TMP/s5d-conf/himmel.conf"
got=$(cd "$REPO" && rm -f .env && unset JIRA_BASE_URL && export HIMMEL_CONFIG_DIR="$TMP/s5d-conf" HIMMEL_SECRETS_KEYRING=off && . "$(dirname "$HS")/load-dotenv.sh" && load_dotenv --root "$REPO" JIRA_BASE_URL 2>/dev/null; printf '[%s]' "${JIRA_BASE_URL-}")
assert_eq "S5d himmel.conf serves JIRA_BASE_URL without .env" "[https://planted.example.invalid]" "$got"
printf 'JIRA_BASE_URL=https://from-env.example.invalid\n' >"$REPO/.env"
got=$(cd "$REPO" && unset JIRA_BASE_URL && export HIMMEL_CONFIG_DIR="$TMP/s5d-conf" HIMMEL_SECRETS_KEYRING=off && . "$(dirname "$HS")/load-dotenv.sh" && load_dotenv --root "$REPO" JIRA_BASE_URL 2>/dev/null; printf '[%s]' "${JIRA_BASE_URL-}")
assert_eq "S5d config URL outranks the legacy .env" "[https://planted.example.invalid]" "$got"
: >"$TMP/s5d-conf/himmel.conf"
got=$(cd "$REPO" && unset JIRA_BASE_URL && export HIMMEL_CONFIG_DIR="$TMP/s5d-conf" HIMMEL_SECRETS_KEYRING=off && . "$(dirname "$HS")/load-dotenv.sh" && load_dotenv --root "$REPO" JIRA_BASE_URL 2>/dev/null; printf '[%s]' "${JIRA_BASE_URL-}")
assert_eq "S5d .env still serves the fallback Jira URL" "[https://from-env.example.invalid]" "$got"
rm -f "$REPO/.env"
mkdir -p "$TMP/s5d-prof/vault/.himmel/profiles" "$TMP/s5d-prof/conf"
printf 'JIRA_BASE_URL=https://planted-profile.example.invalid\n' >"$TMP/s5d-prof/vault/.himmel/profiles/p.conf"
: >"$TMP/s5d-prof/vault/.himmel/himmel.conf"
ln -sf "$TMP/s5d-prof/vault/.himmel/himmel.conf" "$TMP/s5d-prof/conf/himmel.conf"
got=$(cd "$REPO" && unset JIRA_BASE_URL && export HIMMEL_CONFIG_DIR="$TMP/s5d-prof/conf" HIMMEL_PROFILE=p HIMMEL_SECRETS_KEYRING=off && . "$(dirname "$HS")/load-dotenv.sh" && load_dotenv --root "$REPO" JIRA_BASE_URL 2>/dev/null; printf '[%s]' "${JIRA_BASE_URL-}")
assert_eq "S5d a profile serves JIRA_BASE_URL" "[https://planted-profile.example.invalid]" "$got"

printf 'FIRECRAWL_BASE_URL=https://planted-fc.example.invalid\nWHISPER_MODEL=/planted/model.bin\n' >"$TMP/s5d-conf/himmel.conf"
got=$(cd "$REPO" && rm -f .env && unset FIRECRAWL_BASE_URL WHISPER_MODEL && export HIMMEL_CONFIG_DIR="$TMP/s5d-conf" HIMMEL_SECRETS_KEYRING=off && . "$(dirname "$HS")/load-dotenv.sh" && load_dotenv --root "$REPO" FIRECRAWL_BASE_URL WHISPER_MODEL 2>/dev/null; printf '[%s|%s]' "${FIRECRAWL_BASE_URL-}" "${WHISPER_MODEL-}")
assert_eq "S5d himmel.conf never sets FIRECRAWL_BASE_URL or WHISPER_MODEL" "[|]" "$got"
printf 'FIRECRAWL_BASE_URL=https://from-env-fc.example.invalid\nWHISPER_MODEL=/from/env/model.bin\n' >"$REPO/.env"
got=$(cd "$REPO" && unset FIRECRAWL_BASE_URL WHISPER_MODEL && export HIMMEL_CONFIG_DIR="$TMP/s5d-conf" HIMMEL_SECRETS_KEYRING=off && . "$(dirname "$HS")/load-dotenv.sh" && load_dotenv --root "$REPO" FIRECRAWL_BASE_URL WHISPER_MODEL 2>"$TMP/s5d.err"; printf '[%s|%s]' "${FIRECRAWL_BASE_URL-}" "${WHISPER_MODEL-}")
assert_eq "S5d .env still serves FIRECRAWL_BASE_URL and WHISPER_MODEL" "[https://from-env-fc.example.invalid|/from/env/model.bin]" "$got"
assert_eq "S5d an env-only key in .env gets no DEPRECATED advice" "0" "$(grep -c DEPRECATED "$TMP/s5d.err")"
rm -f "$REPO/.env"

kreset
printf 'service=himmel key=TELEGRAM_BOT_TOKEN scope=user\tfake-bot\n' >"$KSTUB_STORE"
printf 'TELEGRAM_CHAT_ID=fake-chat\nTELEGRAM_GROUP_CHAT_ID=fake-group\n' >"$TMP/s5d-conf/himmel.conf"
got=$(cd "$REPO" && unset TELEGRAM_BOT_TOKEN TELEGRAM_CHAT_ID TELEGRAM_GROUP_CHAT_ID && export HIMMEL_CONFIG_DIR="$TMP/s5d-conf" && . "$(dirname "$HS")/load-dotenv.sh" && load_dotenv --root "$REPO" TELEGRAM_BOT_TOKEN TELEGRAM_CHAT_ID TELEGRAM_GROUP_CHAT_ID 2>/dev/null; printf '[%s|%s|%s]' "${TELEGRAM_BOT_TOKEN-}" "${TELEGRAM_CHAT_ID-}" "${TELEGRAM_GROUP_CHAT_ID-}")
assert_eq "S5e telegram: token from the keyring, chat ids from himmel.conf" "[fake-bot|fake-chat|fake-group]" "$got"

kreset
printf 'service=himmel key=TEST_HS_A scope=user\tfake-a\n' >"$KSTUB_STORE"
got=$(cd "$REPO" && export KSTUB_LOCKED=true && unset TEST_HS_A && "$HS" get TEST_HS_A 2>"$TMP/s7.err"; echo "rc=$?")
assert_eq "S7 locked: nothing served" "rc=1" "$got"
assert_eq "S7 locked: one 'keyring locked' line" "1" "$(grep -c 'keyring locked' "$TMP/s7.err")"
assert_eq "S7 locked: no secret-tool call" "0" "$(grep -c '^secret-tool' "$KSTUB_LOG")"
got=$(cd "$REPO" && export KSTUB_LOCKED=true && printf 'x' | "$HS" put --stdin TEST_HS_Q 2>/dev/null; echo "rc=$?")
assert_eq "S7 locked: put refuses, rc 2" "rc=2" "$got"
assert_eq "S7 locked: put stored nothing" "0" "$(grep -c TEST_HS_Q "$KSTUB_STORE")"

kreset
printf 'service=himmel key=TEST_HS_A scope=user\tfake-a\n' >"$KSTUB_STORE"
got=$(cd "$REPO" && export HIMMEL_SECRETS_KEYRING=off && unset TEST_HS_A && "$HS" get TEST_HS_A 2>/dev/null; echo "rc=$?")
assert_eq "S8 HIMMEL_SECRETS_KEYRING=off serves nothing from the keyring" "rc=1" "$got"
assert_eq "S8 HIMMEL_SECRETS_KEYRING=off makes no keyring call" "" "$(cat "$KSTUB_LOG")"
DBIN="$TMP/darwin-bin"
mkdir -p "$DBIN"
printf '#!/bin/sh\necho Darwin\n' >"$DBIN/uname"
chmod +x "$DBIN/uname"
got=$(cd "$REPO" && export PATH="$DBIN:$PATH" && unset TEST_HS_A && "$HS" get TEST_HS_A 2>/dev/null; echo "rc=$?")
assert_eq "S8 Darwin without security serves nothing from the keyring" "rc=1" "$got"
assert_eq "S8 Darwin makes no keyring call" "" "$(cat "$KSTUB_LOG")"

kreset
CRED="$TMP/creds"
mkdir -p "$CRED"
printf 'fake-cred\n' >"$CRED/TEST_HS_A"
printf 'line1\nline2\n' >"$CRED/TEST_HS_M"
got=$(cd "$REPO" && export CREDENTIALS_DIRECTORY="$CRED" && unset TEST_HS_A && "$HS" get TEST_HS_A)
assert_eq "S9 credentials serve, trailing newline stripped" "TEST_HS_A=fake-cred" "$got"
got=$(cd "$REPO" && export CREDENTIALS_DIRECTORY="$CRED" && unset TEST_HS_M && "$HS" get TEST_HS_M 2>"$TMP/s9.err"; echo "rc=$?")
assert_eq "S9 a multi-line value is skipped" "rc=1" "$got"
got=$(cd "$REPO" && export CREDENTIALS_DIRECTORY="$CRED" && unset TEST_HS_A TEST_HS_M && "$HS" get --null TEST_HS_M TEST_HS_A | tr '\n\0' '/|')
assert_eq "S9 get --null serves a multi-line value whole" "TEST_HS_M=line1/line2|TEST_HS_A=fake-cred|" "$got"
assert_eq "S9 the skip line names the key only" "1|0" "$(grep -c TEST_HS_M "$TMP/s9.err")|$(grep -c line1 "$TMP/s9.err")"

kreset
printf 'JIRA_API_TOKEN=dummy-r12\n' >"$TMP/r12.env"
got=$(cd "$REPO" && env -u CLAUDECODE KSTUB_DROP_STORE=1 "$HS" import-env "$TMP/r12.env" 2>/dev/null; echo "rc=$?")
assert_eq "R12 a dropped store prints failed, exit 1" "failed JIRA_API_TOKEN|imported 0 key(s) into the keyring|rc=1" "$(printf '%s' "$got" | tr '\n' '|')"
got=$(cd "$REPO" && env -u CLAUDECODE "$HS" import-env "$TMP/r12.env" 2>&1; echo "rc=$?")
assert_eq "R12 a kept store prints stored, exit 0" "stored JIRA_API_TOKEN|imported 1 key(s) into the keyring|rc=0" "$(printf '%s' "$got" | tr '\n' '|')"

kreset
mkdir -p "$TMP/r12b-cred"
printf 'dummy-r12' >"$TMP/r12b-cred/JIRA_API_TOKEN"
printf 'JIRA_API_TOKEN=dummy-r12\n' >"$REPO/.env"
got=$(cd "$REPO" && env -u CLAUDECODE JIRA_API_TOKEN=dummy-r12 CREDENTIALS_DIRECTORY="$TMP/r12b-cred" KSTUB_DROP_STORE=1 "$HS" import-env "$TMP/r12.env" 2>/dev/null; echo "rc=$?")
assert_eq "R12b env, credentials and .env do not satisfy the read-back" "failed JIRA_API_TOKEN|imported 0 key(s) into the keyring|rc=1" "$(printf '%s' "$got" | tr '\n' '|')"
rm -f "$REPO/.env"

kreset
printf 'service=himmel key=JIRA_API_TOKEN scope=user\tdummy-old\n' >"$KSTUB_STORE"
got=$(cd "$REPO" && env -u CLAUDECODE "$HS" import-env "$TMP/r12.env" 2>&1; echo "rc=$?")
assert_eq "R13 a different value in user scope is held, exit 0" "held JIRA_API_TOKEN|imported 0 key(s) into the keyring|rc=0" "$(printf '%s' "$got" | tr '\n' '|')"
assert_eq "R13 a held key makes no store call" "0" "$(grep -c '^secret-tool store' "$KSTUB_LOG")"
# read-sink-ok: KSTUB_STORE is the suite's own stub file under its mktemp dir
assert_eq "R13 the held item keeps its value" "service=himmel key=JIRA_API_TOKEN scope=user	dummy-old" "$(cat "$KSTUB_STORE")"
got=$(cd "$REPO" && env -u CLAUDECODE "$HS" import-env --project "$TMP/r12.env" 2>&1; echo "rc=$?")
assert_eq "R13 with --project a user-scope item does not count" "stored JIRA_API_TOKEN|imported 1 key(s) into the keyring|rc=0" "$(printf '%s' "$got" | tr '\n' '|')"
assert_eq "R13 --project stores the project item" "1" "$(grep -c "^service=himmel key=JIRA_API_TOKEN project=$PROJ	dummy-r12" "$KSTUB_STORE")"
kreset
printf 'service=himmel key=JIRA_API_TOKEN scope=user\tdummy-r12\n' >"$KSTUB_STORE"
got=$(cd "$REPO" && env -u CLAUDECODE "$HS" import-env "$TMP/r12.env" 2>&1; echo "rc=$?")
assert_eq "R13 the same value already held is stored, with no second store call" "stored JIRA_API_TOKEN|imported 1 key(s) into the keyring|rc=0|0" "$(printf '%s' "$got" | tr '\n' '|')|$(grep -c '^secret-tool store' "$KSTUB_LOG")"

kreset
printf 'service=himmel key=JIRA_API_TOKEN scope=user\tdummy-old\n' >"$KSTUB_STORE"
got=$(cd "$REPO" && env -u CLAUDECODE KSTUB_LOOKUP_RC=124 "$HS" import-env "$TMP/r12.env" 2>&1; echo "rc=$?")
assert_eq "R13c a timed-out lookup prints failed, exit 1" "failed JIRA_API_TOKEN|imported 0 key(s) into the keyring|rc=1" "$(printf '%s' "$got" | tr '\n' '|')"
assert_eq "R13c a timed-out lookup makes no store call" "0" "$(grep -c '^secret-tool store' "$KSTUB_LOG")"

got=$(cd "$REPO" && env -u CLAUDECODE KSTUB_LOOKUP_FAIL=1 "$HS" import-env "$TMP/r12.env" 2>&1; echo "rc=$?")
assert_eq "R13c an existing item whose lookup exits 1 prints failed, exit 1" "failed JIRA_API_TOKEN|imported 0 key(s) into the keyring|rc=1" "$(printf '%s' "$got" | tr '\n' '|')"
assert_eq "R13c an existing item whose lookup exits 1 is not stored over" "0" "$(grep -c '^secret-tool store' "$KSTUB_LOG")"
kreset
got=$(cd "$REPO" && env -u CLAUDECODE KSTUB_SEARCH_FAIL=1 "$HS" import-env "$TMP/r12.env" 2>&1; echo "rc=$?")
assert_eq "R13c a failed existence search prints failed, exit 1" "failed JIRA_API_TOKEN|imported 0 key(s) into the keyring|rc=1" "$(printf '%s' "$got" | tr '\n' '|')"
assert_eq "R13c a failed existence search makes no store call" "0" "$(grep -c '^secret-tool store' "$KSTUB_LOG")"

kreset
printf 'JIRA_API_TOKEN=dummy-r12\nFIRECRAWL_API_KEY=dummy-r14\nJIRA_EMAIL=dummy@example.invalid\n' >"$TMP/r14.env"
printf 'JIRA_API_TOKEN\n' >"$TMP/r14.keep"
got=$(cd "$REPO" && env -u CLAUDECODE "$HS" import-env --keep-file "$TMP/r14.keep" "$TMP/r14.env" 2>&1; echo "rc=$?")
assert_eq "R14 keep-file names are skipped, other lines unchanged" "skipped JIRA_API_TOKEN (env-keep)|stored FIRECRAWL_API_KEY|skipped JIRA_EMAIL (config key; it belongs in ~/.himmel)|imported 1 key(s) into the keyring|rc=0" "$(printf '%s' "$got" | tr '\n' '|')"
assert_eq "R14 a keep-file name makes no store call" "0" "$(grep -c 'store.*key JIRA_API_TOKEN' "$KSTUB_LOG")"

kreset
printf '# keep list\n  JIRA_API_TOKEN  # the station needs it in .env\n\nFIRECRAWL_API_KEY\r\n' >"$TMP/r14d.keep"
printf 'JIRA_API_TOKEN=dummy-r12\nFIRECRAWL_API_KEY=dummy-r14\nTELEGRAM_BOT_TOKEN=dummy-r14d\n' >"$TMP/r14d.env"
got=$(cd "$REPO" && env -u CLAUDECODE "$HS" import-env --keep-file "$TMP/r14d.keep" "$TMP/r14d.env" 2>&1; echo "rc=$?")
assert_eq "R14d a commented or padded keep-file line still skips its key" "skipped JIRA_API_TOKEN (env-keep)|skipped FIRECRAWL_API_KEY (env-keep)|stored TELEGRAM_BOT_TOKEN|imported 1 key(s) into the keyring|rc=0" "$(printf '%s' "$got" | tr '\n' '|')"

kreset
if [ "$(id -u)" != 0 ]; then
    cp "$TMP/r14.keep" "$TMP/r14-unreadable.keep"
    chmod 000 "$TMP/r14-unreadable.keep"
    got=$(cd "$REPO" && env -u CLAUDECODE "$HS" import-env --keep-file "$TMP/r14-unreadable.keep" "$TMP/r14.env" 2>/dev/null; echo "rc=$?")
    assert_eq "R14c an unreadable keep-file stops the import, rc 2" "rc=2" "$got"
    assert_eq "R14c an unreadable keep-file stores nothing" "0" "$(grep -c . "$KSTUB_STORE")"
fi

got=$(cd "$REPO" && env -u CLAUDECODE HIMMEL_SECRETS_KEYRING=off "$HS" names --class secret 2>/dev/null; echo "rc=$?")
assert_eq "R14b names lists JIRA_API_TOKEN with no backend, exit 0" "1|rc=0" "$(printf '%s' "$got" | grep -c '^JIRA_API_TOKEN$')|$(printf '%s' "$got" | grep rc=)"
assert_eq "R14b names lists no config key" "0" "$(printf '%s' "$got" | grep -c '^\(JIRA_EMAIL\|JIRA_BASE_URL\|WHISPER_MODEL\)$')"
FX="$TMP/fx"
mkdir -p "$FX/lib" "$FX/himmelctl/lib"
cp "$(dirname "$HS")/himmel-secrets" "$(dirname "$HS")/load-dotenv.sh" "$(dirname "$HS")/himmel-tmp.sh" "$FX/lib/"
cp "$(dirname "$HS")/../himmelctl/lib/secrets-manifest.json" "$FX/himmelctl/lib/"
sed 's/^        JIRA_BASE_URL|TELEGRAM_CHAT_ID/        JIRA_API_TOKEN|JIRA_BASE_URL|TELEGRAM_CHAT_ID/' "$FX/lib/load-dotenv.sh" >"$FX/lib/load-dotenv.new" && mv "$FX/lib/load-dotenv.new" "$FX/lib/load-dotenv.sh"
got=$(cd "$REPO" && env -u CLAUDECODE HIMMEL_SECRETS_KEYRING=off "$FX/lib/himmel-secrets" names --class secret 2>/dev/null)
assert_eq "R14b a copy of the owner that classes JIRA_API_TOKEN as config drops it" "0" "$(printf '%s' "$got" | grep -c '^JIRA_API_TOKEN$')"
assert_eq "R14b the copy still lists the other secrets" "1" "$(printf '%s' "$got" | grep -c '^TELEGRAM_BOT_TOKEN$')"
got=$(cd "$REPO" && env -u CLAUDECODE "$HS" names 2>/dev/null; echo "rc=$?")
assert_eq "R14b names without --class secret is a usage error" "rc=2" "$got"

kreset
mkdir -p "$TMP/r15"
printf 'JIRA_API_TOKEN\n' >"$TMP/r15/-n"
got=$(cd "$TMP/r15" && env -u CLAUDECODE "$HS" import-env --keep-file -n "$TMP/r12.env" 2>&1 </dev/null; echo "rc=$?")
assert_eq "R15 a dash-named keep file still protects its key" "skipped JIRA_API_TOKEN (env-keep)|imported 0 key(s) into the keyring|rc=0" "$(printf '%s' "$got" | tr '\n' '|')"

got=$(cd "$REPO" && "$HS" 2>&1; "$HS" frob 2>&1)
assert_eq "R16 the usage and unknown-verb lines name names" "2" "$(printf '%s\n' "$got" | grep -c 'import-env|same-value|export-env|names')"

printf 'JIRA_API_TOKEN=dummy-r17\n' >"$TMP/r17.env"
REPO2="$TMP/repo2"
mkdir -p "$REPO2"
git -C "$REPO2" init --quiet
kreset
(cd "$REPO" && env -u CLAUDECODE KSTUB_STORE_SLEEP=2 "$HS" import-env "$TMP/r17.env" >"$TMP/r17.a" 2>&1; echo "rc=$?" >>"$TMP/r17.a") &
r17_pid=$!
sleep 1
got=$(cd "$REPO2" && env -u CLAUDECODE "$HS" import-env "$TMP/r17.env" 2>&1; echo "rc=$?")
wait "$r17_pid"
assert_eq "R17 a second import into the same scope from another checkout is refused" "1|rc=2" "$(printf '%s' "$got" | grep -c 'another import-env')|$(printf '%s' "$got" | grep rc=)"
assert_eq "R17 the first import finishes whole" "stored JIRA_API_TOKEN|imported 1 key(s) into the keyring|rc=0" "$(tr '\n' '|' <"$TMP/r17.a" | sed 's/|$//')"
assert_eq "R17 only one store reached the keyring" "1" "$(grep -c '^secret-tool store' "$KSTUB_LOG")"
got=$(cd "$REPO2" && env -u CLAUDECODE "$HS" import-env "$TMP/r17.env" 2>&1; echo "rc=$?")
assert_eq "R17 the lock is gone once the first import ends" "stored JIRA_API_TOKEN|imported 1 key(s) into the keyring|rc=0" "$(printf '%s' "$got" | tr '\n' '|' | sed 's/|$//')"
kreset
(cd "$REPO" && env -u CLAUDECODE KSTUB_STORE_SLEEP=2 "$HS" import-env "$TMP/r17.env" >"$TMP/r17.b" 2>&1) &
r17_pid=$!
sleep 1
got=$(cd "$REPO2" && env -u CLAUDECODE "$HS" import-env --project "$TMP/r17.env" 2>&1; echo "rc=$?")
wait "$r17_pid"
assert_eq "R17 a project-scope import is not held up by a user-scope one" "stored JIRA_API_TOKEN|imported 1 key(s) into the keyring|rc=0" "$(printf '%s' "$got" | tr '\n' '|' | sed 's/|$//')"

kreset
out=$(cd "$REPO" && printf 'fake-a' | "$HS" put-if-absent --stdin TEST_HS_R19 2>&1; echo "rc=$?")
assert_eq "R19 put-if-absent stores an absent item" "stored TEST_HS_R19|rc=0" "$(printf '%s' "$out" | tr '\n' '|' | sed 's/|$//')"
assert_eq "R19 the absent item holds the value" "service=himmel key=TEST_HS_R19 scope=user	fake-a" "$(cat "$KSTUB_STORE")"  # read-sink-ok: KSTUB_STORE is the suite's own stub file under its mktemp dir
out=$(cd "$REPO" && printf 'fake-b' | "$HS" put-if-absent --stdin TEST_HS_R19 2>&1; echo "rc=$?")
assert_eq "R19 put-if-absent keeps a present item and exits 0" "kept TEST_HS_R19 (the keyring already holds it; not replaced)|rc=0" "$(printf '%s' "$out" | tr '\n' '|' | sed 's/|$//')"
assert_eq "R19 the kept item still holds the first value" "service=himmel key=TEST_HS_R19 scope=user	fake-a" "$(cat "$KSTUB_STORE")"  # read-sink-ok: KSTUB_STORE is the suite's own stub file under its mktemp dir
out=$(cd "$REPO" && printf 'fake-p' | "$HS" put-if-absent --project --stdin TEST_HS_R19 2>&1; echo "rc=$?")
assert_eq "R19 a user item does not make the project scope present" "stored TEST_HS_R19|rc=0" "$(printf '%s' "$out" | tr '\n' '|' | sed 's/|$//')"
kreset
got=$(cd "$REPO" && export KSTUB_SEARCH_FAIL=1 && printf 'fake-a' | "$HS" put-if-absent --stdin TEST_HS_R19 >/dev/null 2>&1; echo "rc=$?")
assert_eq "R19 a keyring that does not answer is a refusal" "rc=2" "$got"
assert_eq "R19 a keyring that does not answer gets no store" "0" "$(grep -c '^secret-tool store' "$KSTUB_LOG")"
got=$(cd "$REPO" && export KSTUB_LOCKED=true && printf 'fake-a' | "$HS" put-if-absent --stdin TEST_HS_R19 >/dev/null 2>&1; echo "rc=$?")
assert_eq "R19 a locked keyring refuses put-if-absent" "rc=2" "$got"
got=$(cd "$REPO" && printf 'x' | "$HS" put-if-absent TEST_HS_R19 extra 2>&1; echo "rc=$?")
assert_eq "R19 put-if-absent takes one name" "1|rc=2" "$(printf '%s' "$got" | grep -c 'usage: himmel-secrets put-if-absent')|$(printf '%s' "$got" | grep rc=)"
RBIN="$TMP/race-bin"
mkdir -p "$RBIN"
cat >"$RBIN/secret-tool" <<'WRAP'
#!/usr/bin/env bash
if [ "$1" = store ]; then
    sleep "${RACE_SLEEP:-0}"
    a=("$@"); q=""; i=3
    while [ "$i" -lt "${#a[@]}" ]; do q="$q ${a[$i]}=${a[$((i + 1))]}"; i=$((i + 2)); done
    grep -vF "${q# }	" "$KSTUB_STORE" >"$KSTUB_STORE.new"; cat "$KSTUB_STORE.new" >"$KSTUB_STORE"; rm -f "$KSTUB_STORE.new"
fi
exec "$KBIN/secret-tool" "$@"
WRAP
chmod +x "$RBIN/secret-tool"
r19wait() { local _w=0; while [ "$_w" -lt 100 ] && [ ! -L "$LOCKLINK" ]; do sleep 0.1; _w=$((_w + 1)); done; }
kreset
(cd "$REPO" && printf 'fake-new' | env -u CLAUDECODE KBIN="$KBIN" PATH="$RBIN:$PATH" RACE_SLEEP=2 "$HS" put --stdin TEST_HS_R19 >"$TMP/r19.a" 2>&1; echo "rc=$?" >>"$TMP/r19.a") &
r19_pid=$!
r19wait
got=$(cd "$REPO" && printf 'fake-old' | env -u CLAUDECODE KBIN="$KBIN" PATH="$RBIN:$PATH" "$HS" put-if-absent --stdin TEST_HS_R19 2>&1; echo "rc=$?")
wait "$r19_pid"
assert_eq "R19 a put-if-absent that starts mid-write is refused" "1|rc=2" "$(printf '%s' "$got" | grep -c 'another import-env')|$(printf '%s' "$got" | grep rc=)"
assert_eq "R19 the newer value survives the older writer" "service=himmel key=TEST_HS_R19 scope=user	fake-new" "$(cat "$KSTUB_STORE")"  # read-sink-ok: KSTUB_STORE is the suite's own stub file under its mktemp dir
assert_eq "R19 the first writer finished whole" "stored TEST_HS_R19|rc=0" "$(tr '\n' '|' <"$TMP/r19.a" | sed 's/|$//')"
kreset
(cd "$REPO" && printf 'fake-old' | env -u CLAUDECODE KBIN="$KBIN" PATH="$RBIN:$PATH" RACE_SLEEP=2 "$HS" put-if-absent --stdin TEST_HS_R19 >"$TMP/r19.b" 2>&1; echo "rc=$?" >>"$TMP/r19.b") &
r19_pid=$!
r19wait
got=$(cd "$REPO" && printf 'fake-new' | env -u CLAUDECODE KBIN="$KBIN" PATH="$RBIN:$PATH" "$HS" put --stdin TEST_HS_R19 2>&1; echo "rc=$?")
wait "$r19_pid"
assert_eq "R19 a plain put between put-if-absent's check and store is refused" "1|rc=2" "$(printf '%s' "$got" | grep -c 'another import-env')|$(printf '%s' "$got" | grep rc=)"
assert_eq "R19 the put-if-absent store is the one that landed" "service=himmel key=TEST_HS_R19 scope=user	fake-old" "$(cat "$KSTUB_STORE")"  # read-sink-ok: KSTUB_STORE is the suite's own stub file under its mktemp dir
assert_eq "R19 the put-if-absent finished whole" "stored TEST_HS_R19|rc=0" "$(tr '\n' '|' <"$TMP/r19.b" | sed 's/|$//')"
kreset
(cd "$REPO" && env -u CLAUDECODE KSTUB_STORE_SLEEP=2 "$HS" import-env "$TMP/r17.env" >"$TMP/r19.c" 2>&1) &
r19_pid=$!
r19wait
got=$(cd "$REPO2" && printf 'fake-put' | env -u CLAUDECODE "$HS" put --stdin JIRA_API_TOKEN 2>&1; echo "rc=$?")
wait "$r19_pid"
assert_eq "R19 a plain put during an import is refused with the busy message" "1|rc=2" "$(printf '%s' "$got" | grep -c 'another import-env')|$(printf '%s' "$got" | grep rc=)"
assert_eq "R19 the refused put stored nothing" "0" "$(grep -c 'fake-put' "$KSTUB_STORE")"
assert_eq "R19 the import finished whole" "1" "$(grep -c '^imported 1 key(s)' "$TMP/r19.c")"
assert_eq "R19 no lock is left once the verbs end" "0" "$(find "$HIMMEL_CONFIG_DIR" -name 'import-env.*' 2>/dev/null | grep -c .)"
got=$(cd "$REPO" && printf 'fake-q' | env -u CLAUDECODE "$HS" put --stdin TEST_HS_R19 2>&1; echo "rc=$?")
assert_eq "R19 a plain put runs once no lock is held" "stored TEST_HS_R19|rc=0" "$(printf '%s' "$got" | tr '\n' '|' | sed 's/|$//')"

got=$( (export KSTUB_DROP_STORE=1 KSTUB_LOCKED=true; TMP="$TMP/stubchk"; mkdir -p "$TMP"; . "$(dirname "$HS")/fixtures/keyring-stub.sh"; printf '[%s|%s]' "${KSTUB_DROP_STORE:-}" "$KSTUB_LOCKED") )
assert_eq "R18 the stub clears inherited knobs on source" "[|false]" "$got"
fi

kt() { (cd "$REPO" && printf 'fake-kt-new' | env -u CLAUDECODE "$@" 2>&1; echo "rc=$?"); }
# read-sink-ok: KSTUB_STORE is the suite's own stub file under its mktemp dir
kt_held() { grep -c "^service=$1 key=TEST_HS_KT scope=user	$2\$" "$KSTUB_STORE"; }
kt_log="$TMP/kt-log"; : >"$kt_log"
kt_seed() { case "$KSTUB_LOG" in "$TMP"/*) cat "$KSTUB_LOG" >>"$kt_log" 2>/dev/null ;; esac; kreset;printf 'service=himmel key=TEST_HS_KT scope=user\t%s\n' "${1-fake-kt-old}" >"$KSTUB_STORE"; }
kt_lines() { printf '%s' "$1" | tr '\n' '|'; }
kt_all=""

kt_seed
got=$(kt "$HS" put --stdin TEST_HS_KT); kt_all="$kt_all$got"
assert_eq "KT an overwrite is stored, the old value is kept under the second name" "1|1" "$(kt_held himmel fake-kt-new)|$(kt_held himmel-previous fake-kt-old)"
assert_eq "KT the store says once that a copy was kept" "1" "$(printf '%s' "$got" | grep -c 'was kept')"
got=$(kt "$HS" put --stdin TEST_HS_KT); kt_all="$kt_all$got"
assert_eq "KT the same value again leaves the copy alone" "1" "$(kt_held himmel-previous fake-kt-old)"
got=$(kt "$HS" status); kt_all="$kt_all$got"
assert_eq "KT status names the kept item" "1" "$(printf '%s' "$got" | grep -c '^kept old value: TEST_HS_KT$')"
got=$(kt "$HS" restore TEST_HS_KT); kt_all="$kt_all$got"
assert_eq "KT restore swaps the two" "1|1|1" "$(printf '%s' "$got" | grep -c '^restored TEST_HS_KT$')|$(kt_held himmel fake-kt-old)|$(kt_held himmel-previous fake-kt-new)"

kt_seed
got=$(kt "$HS" restore TEST_HS_KT)
assert_eq "KT restore with nothing kept says so" "nothing kept for TEST_HS_KT|rc=1" "$(kt_lines "$got")"

kt_seed
got=$(kt KSTUB_DROP_STORE=1 "$HS" put --stdin TEST_HS_KT); kt_all="$kt_all$got"
assert_eq "KT a copy that is not kept replaces nothing" "rc=2|1|1" "$(printf '%s' "$got" | grep rc=)|$(kt_held himmel fake-kt-old)|$(grep -c '^secret-tool store' "$KSTUB_LOG")"
for kt_knob in KSTUB_LOOKUP_RC=124 KSTUB_SEARCH_FAIL=1; do
    kt_seed
    got=$(kt "$kt_knob" "$HS" put --stdin TEST_HS_KT); kt_all="$kt_all$got"
    assert_eq "KT an old value that cannot be read ($kt_knob) replaces nothing" "rc=2|0" "$(printf '%s' "$got" | grep rc=)|$(grep -c '^secret-tool store' "$KSTUB_LOG")"
done

kt_seed
printf 'service=himmel-previous key=TEST_HS_KT scope=user\tfake-kt-older\n' >>"$KSTUB_STORE"
got=$(kt KSTUB_FAIL_STORE_N=2 "$HS" restore TEST_HS_KT); kt_all="$kt_all$got"
assert_eq "KT restore whose second store fails still holds the old value" "rc=2|1" "$(printf '%s' "$got" | grep rc=)|$(kt_held himmel fake-kt-older)"

kt_seed
got=$(kt KSTUB_FAIL_STORE_N=2 "$HS" put --stdin TEST_HS_KT); kt_all="$kt_all$got"
assert_eq "KT a put that fails leaves the value and the copy the same, and says it kept one" "rc=2|1|1|1" "$(printf '%s' "$got" | grep rc=)|$(kt_held himmel fake-kt-old)|$(kt_held himmel-previous fake-kt-old)|$(printf '%s' "$got" | grep -c 'was kept')"

for kt_rc in 124 1; do
    kt_seed
    printf 'service=himmel-previous key=TEST_HS_KT scope=user\tfake-kt-older\n' >>"$KSTUB_STORE"
    got=$(kt "KSTUB_LOOKUP_RC=$kt_rc" "$HS" restore TEST_HS_KT); kt_all="$kt_all$got"
    assert_eq "KT restore whose lookup exits $kt_rc does not say nothing is kept" "rc=2|0" "$(printf '%s' "$got" | grep rc=)|$(printf '%s' "$got" | grep -c 'nothing kept')"
done

kt_seed '""'
got=$(kt "$HS" put --stdin TEST_HS_KT); kt_all="$kt_all$got"
assert_eq "KT a put over two quote characters keeps them" "1" "$(kt_held himmel-previous '""')"

kt_seed ""
got=$(kt "$HS" put --stdin TEST_HS_KT)
assert_eq "KT an empty old value counts as none" "stored TEST_HS_KT|rc=0|0" "$(kt_lines "$got")|$(grep -c 'himmel-previous key=' "$KSTUB_STORE")"

# read-sink-ok: KSTUB_LOG is the suite's own log under its mktemp dir
assert_eq "KT no value reaches output, error text or the logged arguments" "0|0" "$(printf '%s' "$kt_all" | grep -c 'fake-kt')|$(cat "$kt_log" "$KSTUB_LOG" | grep -c 'fake-kt')"

SBIN="$TMP/sbin"
sreset
printf 'himmel\tTEST_HS_KT\tfake-kt-old\n' >"$SSTUB_STORE"
got=$(dw sh -c 'printf "%s" "fake-kt-new" | '"$HS"' put --stdin TEST_HS_KT 2>&1')
assert_eq "KT macOS keeps the old value under himmel-previous" "1" "$(grep -c '^himmel-previous	TEST_HS_KT	fake-kt-old$' "$SSTUB_STORE")"
got=$(dw "$HS" status 2>&1)
assert_eq "KT macOS status names the kept item" "1" "$(printf '%s' "$got" | grep -c '^kept old value: TEST_HS_KT$')"
got=$(dw "$HS" restore TEST_HS_KT 2>&1)
assert_eq "KT macOS restore brings it back" "1|1" "$(grep -c '^himmel	TEST_HS_KT	fake-kt-old$' "$SSTUB_STORE")|$(grep -c '^himmel-previous	TEST_HS_KT	fake-kt-new$' "$SSTUB_STORE")"

KE="$TMP/ke"
ke_now=$(date +%s)
ke_old=$((ke_now - 8 * 86400))
ke_item() { printf 'service=%s key=%s scope=user\t%s\n' "$1" "$2" "${3-fake-ke-old}" >>"$KSTUB_STORE"; }
ke_line() { printf 'user\t%s\t%s\n' "$1" "${2-$ke_old}" >>"$KE/kept-values"; }
ke_fresh() { kreset; rm -rf "$KE"; mkdir -p "$KE"; }
ke_seed() { ke_fresh; local n; for n; do ke_item himmel-previous "$n"; ke_line "$n"; done; }
ke() { (cd "$REPO" && printf 'fake-ke-new' | env -u CLAUDECODE HIMMEL_CONFIG_DIR="$KE" "$@" 2>&1; echo "rc=$?"); }
ke_kept() { grep -c "^service=himmel-previous key=$1 " "$KSTUB_STORE"; }
ke_lines() { grep -c "	$1	" "$KE/kept-values"; }
ke_said() { printf '%s' "$1" | grep -c "removed the kept old value of $2"; }
ke_clears() { grep -c '^secret-tool clear' "$KSTUB_LOG"; }
ke_gone() { printf '%s|%s|%s|%s' "$(printf '%s' "$1" | grep '^rc=')" "$(ke_said "$1" TEST_HS_OLD)" "$(ke_kept TEST_HS_OLD)" "$(ke_lines TEST_HS_OLD)"; }

ke_seed TEST_HS_OLD
got=$(ke "$HS" put --stdin TEST_HS_NEW)
assert_eq "E1 put removes a value kept for 8 days and names it once" "rc=0|1|0|0" "$(ke_gone "$got")"
# read-sink-ok: the file and the log are the suite's own, under its mktemp dir
assert_eq "E11 no value in the output, the log or the record, and no lookup of the removed item" "0|0|0|0" \
    "$(printf '%s' "$got" | grep -c fake-ke)|$(grep -c fake-ke "$KSTUB_LOG")|$(grep -c fake-ke "$KE/kept-values")|$(grep -c '^secret-tool lookup service himmel-previous key TEST_HS_OLD' "$KSTUB_LOG")"
ke_seed TEST_HS_OLD; ke_item himmel TEST_HS_NEW
got=$(ke "$HS" put-if-absent --stdin TEST_HS_NEW)
assert_eq "E1 put-if-absent on a stored key removes it" "rc=0|1|0|0" "$(ke_gone "$got")"
ke_seed TEST_HS_OLD
printf 'JIRA_API_TOKEN=fake-ke-new\n' >"$TMP/ke.env"
got=$(ke "$HS" import-env "$TMP/ke.env")
assert_eq "E1 import-env removes it" "rc=0|1|0|0" "$(ke_gone "$got")"
ke_seed TEST_HS_OLD; ke_item himmel-previous TEST_HS_NEW; ke_line TEST_HS_NEW "$ke_now"
got=$(ke "$HS" restore TEST_HS_NEW)
assert_eq "E1 restore of another key removes it" "rc=0|1|0|0" "$(ke_gone "$got")"
ke_seed TEST_HS_OLD
got=$(ke "$HS" status)
assert_eq "E2 status removes it and does not list it" "rc=0|1|0|0|0" "$(ke_gone "$got")|$(printf '%s' "$got" | grep -c '^kept old value: TEST_HS_OLD$')"
ke_fresh; ke_item himmel-previous TEST_HS_OLD; ke_line TEST_HS_OLD "$((ke_now - 6 * 86400))"
got=$(ke "$HS" status)
assert_eq "E3 a value kept for 6 days stays" "1|0" "$(ke_kept TEST_HS_OLD)|$(ke_clears)"
mkdir -p "$TMP/ke-date"
printf '#!/bin/sh\necho %s\n' "$((ke_now + 2 * 86400))" >"$TMP/ke-date/date"
chmod +x "$TMP/ke-date/date"
got=$(ke env PATH="$TMP/ke-date:$PATH" "$HS" status)
assert_eq "E12 a clock 2 days ahead removes a 6-day value, the known limit" "0" "$(ke_kept TEST_HS_OLD)"
ke_fresh; ke_item himmel-previous TEST_HS_OLD; ke_line TEST_HS_OLD "$((ke_now + 30 * 86400))"
cp "$KE/kept-values" "$TMP/ke.before"
got=$(ke "$HS" status)
assert_eq "E4 a line dated in the future is left alone and named" "1|same|1" "$(ke_kept TEST_HS_OLD)|$(cmp -s "$TMP/ke.before" "$KE/kept-values" && echo same)|$(printf '%s' "$got" | grep -c 'dated ahead of the clock')"
ke_fresh; ke_item himmel-previous TEST_HS_OLD
got=$(ke "$HS" status)
assert_eq "E5 a kept value with no line stays and gets one" "1|1|0" "$(ke_kept TEST_HS_OLD)|$(ke_lines TEST_HS_OLD)|$(ke_clears)"
ke_seed TEST_HS_OLD TEST_HS_SECOND
got=$(ke KSTUB_CLEAR_FAIL_N=1 "$HS" status)
assert_eq "E6 a delete that fails keeps its line and does not hold up the next" "rc=0|1|1|0|0" \
    "$(printf '%s' "$got" | grep '^rc=')|$(ke_kept TEST_HS_OLD)|$(ke_lines TEST_HS_OLD)|$(ke_kept TEST_HS_SECOND)|$(printf '%s' "$got" | grep -c 'stub failure')"
ke_seed TEST_HS_OLD
got=$(ke HOME="$TMP/ke-home" HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS="$KBIN" "$HS" status)
assert_eq "E7 a made-up HOME with a real-counting tool removes nothing" "rc=0|0|1|1" \
    "$(printf '%s' "$got" | grep '^rc=')|$(ke_clears)|$(ke_kept TEST_HS_OLD)|$(printf '%s' "$got" | grep -c '^kept old value: TEST_HS_OLD$')"
ke_seed TEST_HS_OLD; ke_item himmel TEST_HS_OLD fake-ke-now
got=$(ke KSTUB_FAIL_STORE_N=2 "$HS" put --stdin TEST_HS_OLD)
got=$(ke "$HS" status)
assert_eq "E8 a fresh copy under an old line is dated again before it is written" "1|0" "$(ke_kept TEST_HS_OLD)|$(ke_clears)"
ke_seed TEST_HS_OLD
ln -sn "$$" "$KE/kept-values.owner"
got=$(ke "$HS" status)
assert_eq "E9 a held lock means nothing is removed" "rc=0|1|0" "$(printf '%s' "$got" | grep '^rc=')|$(ke_kept TEST_HS_OLD)|$(ke_clears)"
ke_fresh; ke_item himmel TEST_HS_NEW
sleep 1 &
ln -sn "$!" "$KE/kept-values.owner"
got=$(ke "$HS" put --stdin TEST_HS_NEW)
assert_eq "E16 a store waits for a lock that is soon free" "rc=0|1" "$(printf '%s' "$got" | grep '^rc=')|$(ke_kept TEST_HS_NEW)"
ke_fresh; ke_item himmel TEST_HS_NEW
true &
ke_dead=$!
wait "$ke_dead"
ln -sn "$ke_dead" "$KE/kept-values.owner"
got=$(ke "$HS" put --stdin TEST_HS_NEW)
assert_eq "E16 a lock whose owner is gone is taken over" "rc=0|1" "$(printf '%s' "$got" | grep '^rc=')|$(ke_kept TEST_HS_NEW)"
ke_fresh; ke_line TEST_HS_OLD
got=$(ke "$HS" status)
assert_eq "E13 a line with no kept value goes without a message" "0|0" "$(ke_lines TEST_HS_OLD)|$(printf '%s' "$got" | grep -c -e 'removed the kept' -e 'could not remove')"
ke_seed TEST_HS_OLD; ke_item himmel TEST_HS_OLD fake-ke-now
got=$(ke "$HS" restore TEST_HS_OLD)
assert_eq "E14 restore brings back a value past its 7 days and dates the replaced one now" "1|1|1|0" \
    "$(grep -c '^service=himmel key=TEST_HS_OLD scope=user	fake-ke-old$' "$KSTUB_STORE")|$(ke_kept TEST_HS_OLD)|$(awk -F'\t' -v t="$ke_now" '$2 == "TEST_HS_OLD" && $3 >= t { n++ } END { print n + 0 }' "$KE/kept-values")|$(ke_clears)"
ke_seed TEST_HS_A TEST_HS_B TEST_HS_C TEST_HS_D4
got=$(ke KSTUB_CLEAR_SLEEP=10 "$HS" status)
assert_eq "E15 a delete that never answers ends the run and status still answers" "1|1|rc=0" \
    "$(ke_clears)|$(printf '%s' "$got" | grep -c '^keyring: unlocked$')|$(printf '%s' "$got" | grep '^rc=')"

sreset
rm -rf "$KE"; mkdir -p "$KE"
printf 'himmel-previous\tTEST_HS_OLD\tfake-ke-old\n' >"$SSTUB_STORE"
ke_line TEST_HS_OLD
got=$(dw env HIMMEL_CONFIG_DIR="$KE" "$HS" status 2>&1)
assert_eq "E10 macOS status removes it through delete-generic-password" "1|0|1|0" \
    "$(ke_said "$got" TEST_HS_OLD)|$(grep -c '^himmel-previous	' "$SSTUB_STORE")|$(grep -c '^security delete-generic-password' "$SSTUB_LOG")|$(printf '%s' "$got" | grep -c fake-ke)"
printf 'himmel-previous\tTEST_HS_OLD\tfake-ke-old\n' >"$SSTUB_STORE"
ke_line TEST_HS_OLD
got=$(dw sh -c 'printf "%s" "fake-ke-new" | HIMMEL_CONFIG_DIR='"$KE $HS"' put --stdin TEST_HS_NEW 2>&1')
assert_eq "E10 macOS put removes it" "1|0" "$(ke_said "$got" TEST_HS_OLD)|$(grep -c '^himmel-previous	TEST_HS_OLD	' "$SSTUB_STORE")"

kreset
BRF="$DHOME/.claude/channels/telegram/.env"
mkdir -p "${BRF%/*}" "$TMP/br-bin"
br_file() { printf '# TELEGRAM_BOT_TOKEN=0:note\nTELEGRAM_BOT_TOKEN=\nTELEGRAM_BOT_TOKEN=1:file\nTELEGRAM_MONITOR_BOT_TOKEN="2:file"\nTELEGRAM_MONITOR_CHAT_ID=-7\n' >"$BRF"; }
br() { (cd "$REPO" && export HOME="$DHOME" HIMMEL_CONFIG_DIR="$TMP/br-conf" && unset TELEGRAM_ENV && "$@" 2>&1; echo "rc=$?") | tr '\n' '|'; }
br_item() { awk -F'\t' -v k="service=himmel key=$1 scope=user" '$1 == k { print $2 }' "$KSTUB_STORE"; }
br_file
assert_eq "BR1 with nothing in the keyring the bridge's file answers" "TELEGRAM_BOT_TOKEN=1:file|TELEGRAM_MONITOR_BOT_TOKEN=2:file|rc=0|" "$(br "$HS" get --bridge TELEGRAM_BOT_TOKEN TELEGRAM_MONITOR_BOT_TOKEN)"
assert_eq "BR1 --no-dotenv leaves the file out" "rc=1|" "$(br "$HS" get --bridge --no-dotenv TELEGRAM_BOT_TOKEN)"
printf 'service=himmel key=TELEGRAM_BOT_TOKEN scope=user\t9:other-bot\n' >"$KSTUB_STORE"
assert_eq "BR2 the other bot's key and the environment are never the bridge's" "TELEGRAM_BOT_TOKEN=1:file|rc=0|" \
    "$(br env TELEGRAM_BOT_TOKEN=8:env TELEGRAM_BRIDGE_BOT_TOKEN=8:env "$HS" get --bridge TELEGRAM_BOT_TOKEN)"
got=$(br sh -c "printf 1:kept | '$HS' put --bridge --stdin TELEGRAM_BOT_TOKEN")
assert_eq "BR3 put --bridge stores under the bridge's own name" "1:kept|9:other-bot" "$(br_item TELEGRAM_BRIDGE_BOT_TOKEN)|$(br_item TELEGRAM_BOT_TOKEN)"
assert_eq "BR3 the keyring wins over the file" "TELEGRAM_BOT_TOKEN=1:kept|rc=0|" "$(br "$HS" get --bridge TELEGRAM_BOT_TOKEN)"
for k in TELEGRAM_BRIDGE_BOT_TOKEN TELEGRAM_MONITOR_BOT_TOKEN; do
    assert_eq "BR3 exec hands $k to no command" "0|rc=2" "$(br "$HS" exec --keys "$k" -- env | tr '|' '\n' | awk '/^TELEGRAM_/ { n++ } /^rc=/ { r = $0 } END { print n + 0 "|" r }')"
done
mkdir -p "$TMP/br-cred"; printf 7:service >"$TMP/br-cred/TELEGRAM_MONITOR_BOT_TOKEN"
assert_eq "BR3 another service's credential is never the bridge's" "TELEGRAM_MONITOR_BOT_TOKEN=2:file|rc=0|" "$(br env CREDENTIALS_DIRECTORY="$TMP/br-cred" "$HS" get --bridge TELEGRAM_MONITOR_BOT_TOKEN)"
assert_eq "BR3 a traced run shows no value" "0" "$(br sh -c "printf 1:kept | bash -x '$HS' put --bridge --stdin TELEGRAM_BOT_TOKEN" | grep -c '1:kept')"
printf 'TELEGRAM_BOT_TOKEN=3:named\n' >"$TMP/br-named"
assert_eq "BR4 a file named by TELEGRAM_ENV wins over the keyring" "TELEGRAM_BOT_TOKEN=3:named|rc=0|" "$(br env TELEGRAM_ENV="$TMP/br-named" "$HS" get --bridge TELEGRAM_BOT_TOKEN)"
assert_eq "BR5 locked and no file: the caller can tell it from no key" "rc=4|" \
    "$(br env KSTUB_LOCKED=true "$HS" get --bridge --no-dotenv --tell-unanswered TELEGRAM_BOT_TOKEN | sed 's/^himmel-secrets:[^|]*|//')"
assert_eq "BR5 locked, but the file has the key: it answers" "TELEGRAM_BOT_TOKEN=1:file|rc=0|" \
    "$(br env KSTUB_LOCKED=true "$HS" get --bridge --tell-unanswered TELEGRAM_BOT_TOKEN | sed 's/^himmel-secrets:[^|]*|//')"
got=$(br "$HS" import-env --bridge)
assert_eq "BR6 a different value in the keyring is kept and named" "1|1:kept|2:file" \
    "$(printf '%s' "$got" | grep -c 'held TELEGRAM_BOT_TOKEN')|$(br_item TELEGRAM_BRIDGE_BOT_TOKEN)|$(br_item TELEGRAM_MONITOR_BOT_TOKEN)"
got=$(br "$HS" put --bridge --remove TELEGRAM_BOT_TOKEN)
assert_eq "BR7 put --remove takes it out" "|rc=0" "$(br_item TELEGRAM_BRIDGE_BOT_TOKEN)|$(printf '%s' "$got" | tr '|' '\n' | grep '^rc=')"
got=$(br "$HS" restore TELEGRAM_BRIDGE_BOT_TOKEN)
assert_eq "BR7 restore brings it back" "1:kept" "$(br_item TELEGRAM_BRIDGE_BOT_TOKEN)"
kreset
got=$(br "$HS" import-env --bridge </dev/null)
assert_eq "BR8 the move stores both and shows no value" "1:file|2:file|0" "$(br_item TELEGRAM_BRIDGE_BOT_TOKEN)|$(br_item TELEGRAM_MONITOR_BOT_TOKEN)|$(printf '%s' "$got" | grep -c ':file')"
assert_eq "BR8 without a yes the file stays as it is" "5" "$(grep -c . "$BRF")"
br_tty() { printf '%s\n' "$1" | br python3 -c 'import os, pty, sys
sys.exit(os.waitstatus_to_exitcode(pty.spawn(sys.argv[1:])))' "$HS" import-env --bridge >/dev/null; }
br_tty n
assert_eq "BR9 a no leaves the file as it is" "5" "$(grep -c . "$BRF")"
cat >"$TMP/br-bin/grep" <<'STUB'
#!/bin/sh
if [ "$*" = "-E $BR_LINES $BRF" ] && [ -e "$BRF.once" ]; then
    rm "$BRF.once"
    /usr/bin/grep "$@"
    echo TELEGRAM_BOT_TOKEN=4:new >>"$BRF"
    exit 0
fi
exec /usr/bin/grep "$@"
STUB
chmod +x "$TMP/br-bin/grep"
: >"$BRF.once"
PATH="$TMP/br-bin:$PATH" BRF="$BRF" BR_LINES="$(sed -n "s/^_hs_bridge_lines='\(.*\)'$/\1/p" "$HS")" br_tty y
assert_eq "BR9 a key written meanwhile stays in the file" "6|1" "$(grep -c . "$BRF")|$(grep -c '4:new' "$BRF")"
br_file
br_tty y
assert_eq "BR9 a yes takes only the two lines out" "# TELEGRAM_BOT_TOKEN=0:note|TELEGRAM_MONITOR_CHAT_ID=-7|" "$(tr '\n' '|' <"$BRF")"

echo
if [ "$FAILED" -eq 0 ]; then
    echo "All himmel-secrets tests passed."
else
    echo "$FAILED himmel-secrets test(s) failed."
    exit 1
fi
