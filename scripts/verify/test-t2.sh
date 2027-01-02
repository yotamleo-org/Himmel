#!/usr/bin/env bash
# shellcheck disable=SC2016
# Promise: T2 jobs sharing one VM stay isolated, never send secrets, and always release or restore the VM.
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "SKIP: T2 runs on a Linux host only (flock, the process folder)"; exit 0; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "${TMPDIR:-$HOME/himmel_tmp}"
TMP="$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/test-t2.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_VM_MODE_CONFIG="$TMP/no-config.json"
export HIMMEL_VERIFY_VBOX=/bin/false HIMMEL_VERIFY_LEASE=/dev/null VBOXMANAGE_PATH=/bin/false
FAILS=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; FAILS=$((FAILS + 1)); }
check() { if "${@:2}"; then ok "$1"; else bad "$1"; fi; }

T2="$HERE/t2.sh"
FAKE="$TMP/fake.sh"
cat >"$FAKE" <<'EOF'
vbox() {
    case "$1" in
        showvminfo) if [ -e "$W/on-$2" ]; then echo 'VMState="running"'; else echo 'VMState="poweroff"'; fi ;;
        list) : ;;
        *) return 0 ;;
    esac
}
lease() {
    case "$1" in
        status) cat "$W/leases" 2>/dev/null; true ;;
        *) echo "lease $*" >>"$W/log" ;;
    esac
}
t2_connect() { :; }
t2_boot() { echo "boot $VM" >>"$W/log"; : >"$W/on-$VM"; }
t2_poweroff() { echo "poweroff $VM" >>"$W/log"; rm -f "$W/on-$VM"; }
t2_restore() { echo "restore $VM" >>"$W/log"; rm -f "$W/on-$VM"; }
t2_prepare_guest() { :; }
vmux() { :; }
os_release() { OS_ID=ubuntu OS_VER=24.04; }
t2_stage_job() { :; }
t2_useradd() { JOB_USER="v-fake"; }
t2_userdel() { echo "userdel $1" >>"$W/log"; [ ! -e "$W/stuck" ]; }
t2_exec() { echo "exec" >>"$W/log"; return "$(cat "$W/rc" 2>/dev/null || echo 0)"; }
EOF

N=0
world() {
    N=$((N + 1))
    W="$TMP/w$N"
    mkdir -p "$W"
    export W HIMMEL_VERIFY_HOME="$W/verify" HIMMEL_VM_AR_LOCK_DIR="$W"
    : >"$W/log"
}
inlib() { bash -c '. "$1"; . "$2"; snippet="$3"; shift 3; eval "$snippet"' _ "$T2" "$FAKE" "$@"; } # read-sink-ok: sources t2.sh and the suite-owned scratch fake
logged() { grep -q "^$1" "$W/log"; }
count() { grep -c "^$1" "$W/log"; }

REPO="$TMP/repo"
g() { git -C "$REPO" -c user.email=t@t -c user.name=t "$@"; }
git init -q "$REPO"
echo keep >"$REPO/keep"; echo old >"$REPO/changed"; echo x >"$REPO/removed"; echo 'ignored/' >"$REPO/.gitignore"
g add -A && g commit -qm base
g update-ref refs/remotes/origin/main HEAD
echo new >"$REPO/changed"; rm "$REPO/removed"; echo a >"$REPO/added one"
mkdir -p "$REPO/ignored"; echo i >"$REPO/ignored/f"; echo s >"$REPO/.env"; echo s >"$REPO/x.local.json"; echo e >"$REPO/.env.example"

world
inlib 't2_diff_lists "$1" origin/main "$W/c" "$W/g"' "$REPO"
CHANGED="$(tr '\0' '\n' <"$W/c" | LC_ALL=C sort | tr '\n' '|')"
check "only the diff is staged, secrets and ignored files excluded" test "$CHANGED" = ".env.example|added one|changed|"
check "a deleted file is listed for removal" test "$(tr '\0' '|' <"$W/g")" = "removed|"

world
inlib 't2_main --ticket TEST-1 --repo "$1" -- true' "$REPO" >/dev/null 2>&1
check "a passing job exits 0" test $? -eq 0
check "a cold VM is booted then powered off" test "$(count boot) $(count poweroff)" = "1 1"
check "the guest user is removed" logged "userdel v-fake"
check "the lease is taken and dropped" test "$(count 'lease take') $(count 'lease drop')" = "1 1"
ART="$W/verify/$(g rev-parse HEAD)/t2.json"
check "t2.json is valid and records the run" jq -e '.schema==1 and .tier=="T2" and .rc_head==0 and .dirty==true and .ticket=="TEST-1" and .distro=="ubuntu" and .net=="none"' "$ART" >/dev/null

world
echo 7 >"$W/rc"
inlib 't2_main --ticket TEST-1 --repo "$1" -- false' "$REPO" >/dev/null 2>&1
check "a failing job exits 1" test $? -eq 1
check "t2.json records the failing rc" jq -e '.rc_head==7' "$W/verify/$(g rev-parse HEAD)/t2.json" >/dev/null
check "a failing job still powers off" logged "poweroff himmel-ar-1"

world
: >"$W/on-himmel-ar-1"
inlib 't2_main --ticket TEST-1 --repo "$1" -- true' "$REPO" >/dev/null 2>&1
check "an already warm VM is used and left running" test "$(count boot) $(count poweroff)" = "0 0"

world
printf '{"vm":{"pool":{"max":1}}}' >"$TMP/max1.json"
check "a set vm.pool.max of 1 is obeyed" test "$(HIMMEL_VM_MODE_CONFIG="$TMP/max1.json" inlib 't2_pool_init; echo "$HIMMEL_VM_AR_MAX $T2_POOL"')" = "1 himmel-ar-1"
: >"$W/on-himmel-ar-1"; : >"$W/on-himmel-ar-3"
printf 'himmel-ar-1 owned lease other 3m\nhimmel-ar-3 owned lease other 3m\n' >"$W/leases"
inlib 't2_main --ticket TEST-1 --repo "$1" -- true' "$REPO" >/dev/null 2>&1
check "running VMs leased by others are refused" test $? -eq 3
check "a refused run touches nothing" test ! -s "$W/log"

world
inlib '
    t2_exec() { : >"$W/in-$$"; while [ ! -e "$W/go" ]; do sleep 0.1; done; echo exec >>"$W/log"; }
    for i in 1 2 3 4; do bash -c '\''. "$1"; . "$2"; eval "$3"; t2_main --ticket TEST-1 --repo "$4" -- true'\'' _ "$2" "$3" "$(declare -f t2_exec)" "$1" >/dev/null 2>&1 & done # read-sink-ok: sources t2.sh and the suite-owned scratch fake
    n=0; while [ "$(ls "$W" | grep -c "^in-")" -lt 4 ] && [ "$n" -lt 200 ]; do sleep 0.1; n=$((n + 1)); done
    echo "inflight $(ls "$W" | grep -c "^in-")" >>"$W/log"; : >"$W/go"; wait' "$REPO" "$T2" "$FAKE"
check "four jobs run at once on one VM" logged "inflight 4"
check "four jobs share one boot and one power off" test "$(count 'boot ') $(count poweroff) $(count userdel) $(count 'lease drop')" = "1 1 4 1"

world
inlib '
    SYSTEM=0; t2_join himmel-ar-1 || exit 1
    bash -c '\''. "$1"; . "$2"; SYSTEM=1; t2_join himmel-ar-1'\'' _ "$1" "$2" # read-sink-ok: sources t2.sh and the suite-owned scratch fake
    [ $? -eq 3 ]' "$T2" "$FAKE" >/dev/null 2>&1
check "--system is refused while the VM is shared" test $? -eq 0
world
inlib '
    SYSTEM=0; t2_join himmel-ar-1 && ! ( exec {x}>>"$W/himmel-vm-ar-1.lock"; flock -n -x "$x" )' >/dev/null 2>&1
check "a T2 job holds the clone slot against an exclusive user" test $? -eq 0

world
inlib 't2_main --ticket TEST-1 --system --repo "$1" -- true' "$REPO" >/dev/null 2>&1
check "a --system job restores the snapshot afterwards" logged "restore himmel-ar-1"
check "a restored VM is not left flagged dirty" test ! -e "$W/verify/t2/himmel-ar-1.dirty"

world
inlib 't2_exec() { kill -TERM $$; }; t2_main --ticket TEST-1 --system --repo "$1" -- true' "$REPO" >/dev/null 2>&1
check "an interrupted --system job still restores the snapshot" logged "restore himmel-ar-1"

world
inlib 't2_exec() { printf "%s" "$1" >"$W/cmd"; }; t2_main --ticket TEST-1 --repo "$1" -- ls "a b"' "$REPO" >/dev/null 2>&1
check "a multi-word argument reaches the guest as one" grep -q 'a.*\\.*\\.*b' "$W/cmd"

world
inlib 't2_stage_job() { mkdir "$T2_STATE/$VM.dirty"; }; t2_main --ticket TEST-1 --system --repo "$1" -- true' "$REPO" >/dev/null 2>&1
check "--system does not run when the dirty flag cannot be written" test "$(count exec)" -eq 0

world
inlib 't2_poweroff() { return 1; }; t2_main --ticket TEST-1 --repo "$1" -- true' "$REPO" >/dev/null 2>&1
check "a refused power-off keeps the record that T2 booted the VM" test -e "$W/verify/t2/himmel-ar-1.booted"
check "a refused power-off still forgets the join, so a later lease is honoured" test ! -e "$W/verify/t2/himmel-ar-1.joined"

world
inlib 'lease() { [ "$1" != drop ]; }; t2_main --ticket TEST-1 --repo "$1" -- true' "$REPO" >/dev/null 2>&1
check "a failed lease drop keeps the join record" test -e "$W/verify/t2/himmel-ar-1.joined"

world
git init -q "$W/r"
echo s >"$W/r/.env"
git -C "$W/r" add -f .env
git -C "$W/r" -c user.email=t@t -c user.name=t commit -qm s
inlib '! t2_base_clean "$W/r" HEAD' 2>/dev/null
check "a base that tracks a secret file is never sent" test $? -eq 0
inlib '! t2_base_clean "$W/r" no-such-ref' >/dev/null 2>&1
check "an unreadable base is never sent" test $? -eq 0

world
: >"$W/stuck"
inlib 't2_main --ticket TEST-1 --repo "$1" -- true' "$REPO" >/dev/null 2>&1
check "a failed userdel restores the snapshot" logged "restore himmel-ar-1"

world
HELP="$(inlib 't2_main --help' 2>&1)"
check "--help exits 0" test $? -eq 0
check "--help prints usage" grep -q '^usage: t2.sh --ticket' <<<"$HELP"
check "-h prints the same usage" test "$(inlib 't2_main -h' 2>&1)" = "$HELP"
inlib 't2_main --ticket bad -- true' >/dev/null 2>&1
check "a malformed ticket is a usage error" test $? -eq 2
inlib 't2_main --ticket TEST-1' >/dev/null 2>&1
check "a missing command is a usage error" test $? -eq 2
inlib 't2_main --ticket TEST-1 --vm ubuntu_new --repo "$1" -- true' "$REPO" >/dev/null 2>&1
check "ubuntu_new is never a target" test $? -eq 3

world
cat >"$W/probe" <<'EOF'
#!/usr/bin/env bash
# to a file: with $(...) this shell would close a pipe end while ls still lists it
if ls -l "/proc/$$/fd" >"$W/fds"; then grep -c -E '\.guard|himmel-vm-' "$W/fds"; else echo unreadable; fi >>"$W/leak"
EOF
chmod +x "$W/probe"
HIMMEL_VERIFY_VBOX="$W/probe" HIMMEL_VERIFY_LEASE="$W/probe" bash -c '. "$1"; VM=himmel-ar-1; guard_take "$VM" && lx_slot_lock_shared "$VM" -s && vbox list; lease status' _ "$T2"
LEAK="$(tr '\n' ' ' <"$W/leak")"
check "VirtualBox and lease commands never inherit the lock fds (found: $LEAK)" test "$LEAK" = "0 0 "

CMD="$(inlib 'JOB_USER=v-test-1; t2_guest_cmd "echo hi"')"
check "the private temp dir is writable by the job user" grep -q -- "--perms 1777 --tmpfs $(printf '/%s' tmp) " <<<"$CMD"
check "a job gets a private var scratch and never sees another job's base tree" grep -q -- "--perms 1777 --tmpfs $(printf '/var/%s' tmp) --tmpfs /srv " <<<"$CMD"
check "a job runs in bwrap with private net and homes" grep -q 'bwrap .*--unshare-net .*--tmpfs /home --bind [^ ]*v-test-1 ' <<<"$CMD"
check "a job runs as its own user" grep -q 'setpriv --reuid=v-test-1' <<<"$CMD"
SYS="$(inlib 'JOB_USER=v-test-1; SYSTEM=1; t2_guest_cmd "echo hi"')"
check "--system has no sandbox" test "${SYS/bwrap/}" = "$SYS"

USERS="$(bash -c '. "$1"; vmux() { case "$1" in *"id v-test-1 "*) return 1 ;; esac; }; t2_useradd TEST-1 && echo "$JOB_USER"' _ "$T2")"
check "a taken guest user name gets a suffix" test "$USERS" = v-test-1-2

FAKE2="$TMP/transport.sh"
grep -v -E '^(t2_stage_job|t2_exec|vmux|os_release)\(\)' "$FAKE" >"$FAKE2"
cat >>"$FAKE2" <<'EOF'
os_release() { OS_ID=arch OS_VER=1; }
t2_guest_cmd() { printf '%s' "$1"; }
t2_exec() { (cd "$W/export" && bash -c "$1"); }
vmux() {
    case "$1" in
        *' tee '*) cat >/dev/null ;;
        'test -e '*) return 1 ;;
        'tar -x -C '*) mkdir -p "$W/export" && tar -x -C "$W/export" ;;
        'sudo -n cp -a '*) [ ! -e "$W/late" ] || echo 'echo EDITED' >>"$(cat "$W/late")" ;;
        *) : ;;
    esac
}
EOF

RR="$TMP/receipt-repo"
r() { git -C "$RR" -c user.email=t@t -c user.name=t "$@"; }
HARNESS=scripts/vm/h.sh
PROOFS=scripts/verify/e2e-proofs.tsv
mkrow() { printf 'vm-a\tvm\t{"harness":"%s","argv":["%s","one two","--x"],"asserts":["a","b"]}\t%s' "$HARNESS" "$HARNESS" "$1"; }
git init -q "$RR"
mkdir -p "$RR/scripts/vm" "$RR/scripts/verify"
printf '#!/usr/bin/env bash\necho "argv: $# $1 / $2"\necho "PASS a"\necho "PASS  b"\necho "RESULT: ${FAILURES:-0} failure(s)"\n' >"$RR/$HARNESS"
chmod +x "$RR/$HARNESS"
printf '# registry\n%s\n' "$(mkrow '^scripts/vm/')" >"$RR/$PROOFS"
r add -A && r commit -qm base
r update-ref refs/remotes/origin/main HEAD
BASE="$(r rev-parse HEAD)"

key_home() {
    export HOME="$W/home"
    mkdir -p "$HOME/.config/himmel"
    [ "${1:-key}" = nokey ] || printf '%064d\n' 7 >"$HOME/.config/himmel/go-hmac.key"
}
receipt() {
    local id="${1:-vm-a}" ticket="${2:-TEST-1}"
    bash -c '. "$1"; . "$2"; t2_main --receipt --ticket "$4" --proof "$5" --repo "$3"' _ "$T2" "$FAKE2" "$RR" "$ticket" "$id" >"$W/out" 2>&1 # read-sink-ok: sources t2.sh and the suite-owned scratch fake
}
RF() { echo "$HIMMEL_VERIFY_HOME/$(r rev-parse HEAD)/t2/${1:-TEST-1}/vm-a.json"; }
REAL_HOME="$HOME"

world; key_home; receipt
check "t2-receipt: a passing harness exits 0" test $? -eq 0
F="$(RF)"
check "t2-receipt: the receipt binds schema, head, tree, key, id and argv" \
    jq -e --arg h "$BASE" --arg t "$(r rev-parse "HEAD^{tree}")" \
    '.schema==2 and .head==$h and .tree==$t and .key=="TEST-1" and .id=="vm-a" and .argv==["scripts/vm/h.sh","one two","--x"] and .rc==0' "$F"
check "t2-receipt: assertions and the final RESULT are recorded" jq -e '.passed==["a","b"] and .result_failures==0 and (.mac|type)=="string"' "$F"
check "t2-receipt: argv reaches the harness unsplit" grep -qF 'argv: 2 one two / --x' "$W/out"
check "t2-receipt: the guest runs an export of the head" test -x "$W/export/$HARNESS"

world; key_home; echo "$RR/$HARNESS" >"$W/late"; receipt
check "t2-receipt: an edit after the snapshot is absent from the exported bytes" \
    test "$? $(grep -c EDITED "$W/out" "$W/export/$HARNESS" | tr '\n' ' ')" = "0 $W/out:0 $W/export/$HARNESS:0 "
r checkout -q -- "$HARNESS"

world; key_home; echo edit >>"$RR/$HARNESS"; receipt
check "t2-receipt: a dirty tree exits 5" test $? -eq 5
r checkout -q -- "$HARNESS"
world; key_home; echo new >"$RR/untracked"; receipt
check "t2-receipt: an untracked file exits 5" test $? -eq 5
rm -f "$RR/untracked"
world; key_home; receipt nope
check "t2-receipt: an id that is not on main exits 6" test $? -eq 6
check "t2-receipt: an unknown id touches no VM" test ! -s "$W/log"
world; key_home; inlib 't2_main --receipt --ticket TEST-1' >/dev/null 2>&1
check "t2-receipt: a missing --proof is a usage error" test $? -eq 2
world; key_home nokey; receipt
check "t2-receipt: with no key the mac is null" jq -e '.mac==null' "$(RF)"

head_with() {
    r checkout -q --detach "$BASE"
    printf '%s\n' "$1" >"$RR/$HARNESS"
    r commit -qam harness
}
head_with 'echo "PASS a"; echo "PASS b"'
world; key_home; receipt
check "t2-receipt: no RESULT line exits 1" test $? -eq 1
head_with 'echo "PASS a"; echo "RESULT: 0 failure(s)"'
world; key_home; receipt
check "t2-receipt: a missing assertion exits 1" test $? -eq 1
r checkout -q --detach "$BASE"

sign() {
    bash -c '. "$1"; j="$(jq -cS "del(.mac)" "$2")"; jq --arg m "$(t2_receipt_mac "$j")" ".mac=\$m" "$2" >"$2.new" && mv "$2.new" "$2"' _ "$T2" "$1" # read-sink-ok: sources t2.sh
}
verify() {
    V="$(bash "$T2" --verify-receipt "${1:-$F}" --head "${2:-$BASE}" --key TEST-1 --id vm-a --repo "$RR" 2>/dev/null)"
}
refused_as() {
    verify "${2:-}" "${3:-}"
    [ $? -eq 1 ] && [ "$V" = "receipt: FAIL $1" ]
}
tampered() {
    cp "$W/good.json" "$F"
    jq "$2" "$W/good.json" >"$F"
    sign "$F"
    check "t2-verify: $1 is refused" refused_as "$3"
}

world; key_home; receipt
F="$(RF)"
cp "$F" "$W/good.json"
verify
check "t2-verify: a valid receipt passes" test $? -eq 0
verify "$W/absent.json"
check "t2-verify: a missing receipt exits 2" test $? -eq 2
echo '{' >"$W/broken.json"; verify "$W/broken.json"
check "t2-verify: an unreadable receipt exits 2" test $? -eq 2
jq '.mac=null' "$W/good.json" >"$F"
check "t2-verify: an unsigned receipt is refused" refused_as mac
jq '.mac="0000000000000000000000000000000000000000000000000000000000000000"' "$W/good.json" >"$F"
check "t2-verify: a bad mac is refused" refused_as mac
tampered "another schema" '.schema=1' schema
tampered "another head" '.head="0123456789012345678901234567890123456789"' head
tampered "another tree" '.tree="0123456789012345678901234567890123456789"' tree
tampered "another key" '.key="TEST-2"' key
tampered "another id" '.id="vm-b"' id
tampered "another row digest" '.row_sha256="00"' row_sha256
tampered "another harness blob" '.harness_blob="00"' harness_blob
tampered "another argv" '.argv=["scripts/vm/h.sh"]' argv
tampered "a failing rc" '.rc=1' rc
tampered "zero passes" '.passed=[]' passed
tampered "a missing assertion" '.passed=["a"]' passed
tampered "one failure" '.result_failures=1' result_failures
cp "$W/good.json" "$F"
r commit -q --allow-empty -m same-tree
check "t2-verify: a receipt for another commit with the same tree is refused" refused_as head "$F" "$(r rev-parse HEAD)"
r checkout -q --detach "$BASE"
receipt vm-a TEST-2
cp "$(RF TEST-2)" "$F"
check "t2-verify: another key's receipt at the expected name is refused" refused_as key
cp "$W/good.json" "$F"
mkrow '^scripts/(vm|machine-setup)/' >"$W/row"
r checkout -q -b rowmove "$BASE"
printf '# registry\n%s\n' "$(cat "$W/row")" >"$RR/$PROOFS"
r commit -qam rowmove
r update-ref refs/remotes/origin/main HEAD
r checkout -q --detach "$BASE"
check "t2-verify: a changed main row is refused though it still covers" refused_as row_sha256
r update-ref refs/remotes/origin/main "$BASE"
head_with 'echo "PASS a"; echo "PASS b"; echo "RESULT: 0 failure(s)"'
world; key_home; receipt
check "t2-verify: a harness changed at the head is refused" refused_as harness_blob "$(RF)" "$(r rev-parse HEAD)"
export HOME="$REAL_HOME"

if [ "$FAILS" -eq 0 ]; then echo "all passed"; else echo "$FAILS failed"; fi
[ "$FAILS" -eq 0 ]
