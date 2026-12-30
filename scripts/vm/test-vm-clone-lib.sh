#!/usr/bin/env bash
# test-vm-clone-lib.sh — hermetic coverage for scripts/vm/lib/vm-clone.sh
# No real VM, no network: a fake VBoxManage / ssh /
# scp / rsync on PATH, a throwaway lock dir, and a fixture repo. The clone /
# restore / boot bodies are proven by scripts/vm/test-after-report.sh and
# test-dry-run-restore.sh, which run UNCHANGED against the extracted lib.
#
# Platform guard (linux-only): flock + a bash harness.
#
# Usage: bash scripts/vm/test-vm-clone-lib.sh
# shellcheck disable=SC2012,SC2016,SC2317,SC2329  # bash -c bodies are single-quoted on purpose; trap/exported-function bodies run indirectly
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LIB="$REPO_ROOT/scripts/vm/lib/vm-clone.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-vm-clone-lib.XXXXXX") || exit 1
HOLD_PIDS=()
cleanup() {
    if [ "${#HOLD_PIDS[@]}" -gt 0 ]; then kill "${HOLD_PIDS[@]}" 2>/dev/null; wait "${HOLD_PIDS[@]}" 2>/dev/null; fi
    rm -rf "$WORK"
}
trap cleanup EXIT

FAILED=0
pass() { echo "PASS $1"; }
fail_case() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

BIN="$WORK/bin"; mkdir -p "$BIN"
cat > "$BIN/VBoxManage" <<'EOS'
#!/usr/bin/env bash
echo "$*" >> "${FAKE_VBOX_CALLS:?}"
exit 0
EOS
for tool in ssh scp; do
    cat > "$BIN/$tool" <<'EOS'
#!/usr/bin/env bash
{ printf '%s\n' "$@"; echo ----; } >> "${FAKE_NET_LOG:?}"
exit 0
EOS
done
chmod +x "$BIN"/*

if [ ! -f "$LIB" ]; then
    fail_case "T1 slot cap — $LIB does not exist"
    fail_case "T2 VBoxManage guard — $LIB does not exist"
    fail_case "T3 vm_ssh/vm_scp argv — $LIB does not exist"
    fail_case "T4 vm_stage_tree — $LIB does not exist"
    echo "RESULT: $FAILED failure(s)"; exit 1
fi
LD="$WORK/locks"; mkdir -p "$LD"
hold() {
    ( exec env HIMMEL_VM_AR_LOCK_DIR="$LD" HIMMEL_VM_AR_MAX=2 bash -c '
        . "$1"; vm_slot_acquire && echo "$CLONE_IDX $CLONE_NAME" > "$2"; exec sleep 120' _ "$LIB" "$1" ) &
    HOLD_PIDS+=($!)
}
await() {
    local n=0
    until [ -s "$1" ] || [ "$n" -ge 100 ]; do sleep 0.1; n=$((n + 1)); done
    [ -s "$1" ]
}
hold "$WORK/h1"; await "$WORK/h1"
hold "$WORK/h2"; await "$WORK/h2"
if [ "$(cut -d' ' -f1 "$WORK/h1")" = 1 ] && [ "$(cut -d' ' -f1 "$WORK/h2")" = 2 ] \
   && [ "$(cut -d' ' -f2 "$WORK/h2")" = himmel-ar-2 ]; then
    pass "T1a two holders claim slots 1 and 2 (himmel-ar-1/2)"
else fail_case "T1a holders got: $(cat "$WORK/h1" "$WORK/h2" 2>&1 | tr '\n' ';')"; fi
out=$(HIMMEL_VM_AR_LOCK_DIR="$LD" HIMMEL_VM_AR_MAX=2 HIMMEL_VM_AR_SLOT_WAIT=0 bash -c '. "$1"; vm_slot_acquire; echo claimed' _ "$LIB" 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'all 2 clone slot(s) busy' <<< "$out" && ! grep -q claimed <<< "$out"; then
    pass "T1b the third claim fails rc=1 with 'all 2 clone slot(s) busy'"
else fail_case "T1b third claim rc=$rc: $out"; fi
kill "${HOLD_PIDS[@]}" 2>/dev/null; wait "${HOLD_PIDS[@]}" 2>/dev/null; HOLD_PIDS=()
out=$(HIMMEL_VM_AR_LOCK_DIR="$LD" HIMMEL_VM_AR_MAX=2 HIMMEL_VM_AR_SLOT_WAIT=0 bash -c '. "$1"; vm_slot_acquire; echo "got $CLONE_IDX"; vm_slot_release; vm_slot_release; echo released' _ "$LIB" 2>&1)
if grep -q '^got 1$' <<< "$out" && grep -q '^released$' <<< "$out"; then
    pass "T1c a freed slot is claimable again; vm_slot_release is idempotent"
else fail_case "T1c after release: $out"; fi
out=$(HIMMEL_VM_AR_LOCK_DIR="$LD" HIMMEL_VM_AR_MAX=0 bash -c '. "$1"; vm_slot_acquire' _ "$LIB" 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grep -q 'must be a positive integer' <<< "$out"; then
    pass "T1d a non-positive HIMMEL_VM_AR_MAX is refused"
else fail_case "T1d MAX=0 rc=$rc: $out"; fi
mkdir -p "$WORK/badlock"; printf '#!/bin/sh\nexit 65\n' > "$WORK/badlock/flock"; chmod +x "$WORK/badlock/flock"
out=$(PATH="$WORK/badlock:$PATH" HIMMEL_VM_AR_LOCK_DIR="$LD" HIMMEL_VM_AR_MAX=2 HIMMEL_VM_AR_SLOT_WAIT=0 bash -c '. "$1"; vm_slot_acquire; echo claimed' _ "$LIB" 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grep -qF "cannot lock $LD/himmel-vm-ar-1.lock (lock call exit 65)" <<< "$out" && ! grep -q 'busy\|claimed' <<< "$out"; then
    pass "T1e a lock call that fails is reported at once, not read as a busy slot"
else fail_case "T1e failed lock call rc=$rc: $out"; fi

DH="$WORK/dflt"
slot_env() {
    local tag="$1"; shift
    env -u HIMMEL_VM_AR_LOCK_DIR HOME="$DH/$tag/home" HIMMEL_VM_AR_MAX=2 HIMMEL_VM_AR_SLOT_WAIT=0 LIBF="$LIB" OLD="$DH/$tag/tmp" \
        bash -c '. "$LIBF"; vm_legacy_tmp() { printf "%s\n" "$OLD"; }; eval "$1"' _ "$1" 2>&1
}
OLD_LIB="$WORK/old-copy.sh"
cat > "$OLD_LIB" <<'EOS'
_vm_fail() {
    if declare -F fail >/dev/null 2>&1; then
        fail "$1"
    fi
    echo "ERROR: vm-clone: $1" >&2
    exit 1
}

vm_slot_acquire() {
    local max="${HIMMEL_VM_AR_MAX:-2}" lock_dir slot_wait deadline i fd lockfile
    case "$max" in
        ''|*[!0-9]*|0) _vm_fail "HIMMEL_VM_AR_MAX must be a positive integer, got '$max'" ;;
    esac
    command -v flock >/dev/null 2>&1 || _vm_fail "'flock' not found on PATH — required to claim a clone slot (scripts/vm/after-report.sh's platform guard assumes it; install util-linux or equivalent)"
    lock_dir="${HIMMEL_VM_AR_LOCK_DIR:?}"
    mkdir -p "$lock_dir" || _vm_fail "cannot create lock directory $lock_dir"
    slot_wait="${HIMMEL_VM_AR_SLOT_WAIT:-7200}"
    CLONE_IDX=""
    CLONE_FD=""
    deadline=$(( $(date +%s) + slot_wait ))
    while [ -z "$CLONE_IDX" ]; do
        i=1
        while [ "$i" -le "$max" ]; do
            lockfile="$lock_dir/himmel-vm-ar-$i.lock"
            fd=$(( 200 + i ))
            eval "exec $fd>$(printf '%q' "$lockfile")" 2>/dev/null || _vm_fail "cannot open lock file $lockfile"
            # prim-ok: nonblocking multi-slot probe retains the winning fd in the caller; with_lock blocks inside a subshell.
            if flock -n "$fd"; then
                CLONE_IDX=$i
                CLONE_FD=$fd
                break
            fi
            eval "exec $fd>&-"
            i=$((i + 1))
        done
        if [ -n "$CLONE_IDX" ]; then
            break
        fi
        [ "$(date +%s)" -lt "$deadline" ] || _vm_fail "all $max clone slot(s) busy after ${slot_wait}s (HIMMEL_VM_AR_MAX=$max)"
        sleep 5
    done
    CLONE_NAME="himmel-ar-$CLONE_IDX"
}
EOS
old_slot_env() {
    local tag="$1"; shift
    HIMMEL_VM_AR_LOCK_DIR="$DH/$tag/tmp" HIMMEL_VM_AR_MAX=2 HIMMEL_VM_AR_SLOT_WAIT=0 LIBF="$OLD_LIB" \
        bash -c '. "$LIBF"; eval "$1"' _ "$1" 2>&1
}
hold_slot() {
    local env_fn="$1" tag="$2" up="$DH/$2/$1.up"
    UP="$up" "$env_fn" "$tag" 'vm_slot_acquire && echo "$CLONE_IDX $$" > "$UP"; exec sleep 120' >/dev/null &
    HOLD_PIDS+=($!)
    await "$up" || fail_case "$env_fn did not take a slot ($tag)"
    HOLD_PIDS+=("$(cut -d' ' -f2 "$up")")
}
holds_end() {
    local p n=0
    kill -9 "${HOLD_PIDS[@]}" 2>/dev/null; wait "${HOLD_PIDS[@]}" 2>/dev/null
    for p in "${HOLD_PIDS[@]}"; do
        while kill -0 "$p" 2>/dev/null && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
    done
    HOLD_PIDS=()
}
if grep -q '^vm_legacy_tmp()' "$LIB"; then
    mkdir -p "$DH/fresh/home" "$DH/fresh/tmp"
    out=$(slot_env fresh 'vm_slot_acquire; echo "got $CLONE_IDX"')
    if grep -q '^got 1$' <<< "$out" && [ -f "$DH/fresh/home/.himmel/state/vm-locks/himmel-vm-ar-1.lock" ] \
       && [ -f "$DH/fresh/tmp/himmel-vm-ar-1.lock" ] && [ "$(ls -ld "$DH/fresh/home/.himmel/state/vm-locks" | cut -c1-10)" = "drwx------" ]; then
        pass "D1 with no switch the slot lock lies below the state folder, owner only, and in the old place"
    else fail_case "D1 $out"; fi

    mkdir -p "$DH/shared/home" "$DH/shared/tmp"
    hold_slot old_slot_env shared
    out=$(slot_env shared 'vm_slot_acquire; echo "got $CLONE_IDX"
        [ -e "$HOME/.himmel/state/vm-locks/himmel-vm-ar-1.lock" ] && flock -n "$HOME/.himmel/state/vm-locks/himmel-vm-ar-1.lock" true && echo "slot 1 given back"')
    if grep -q '^got 2$' <<< "$out" && grep -q '^slot 1 given back$' <<< "$out"; then
        pass "D2 beside an old copy on slot 1 a new run gives back its new half of slot 1 and takes slot 2"
    else fail_case "D2 $out"; fi
    hold_slot slot_env shared
    out=$(old_slot_env shared 'vm_slot_acquire; echo "got $CLONE_IDX"')
    if [ "$(cut -d' ' -f1 "$DH/shared/slot_env.up")" = 2 ] && grep -q 'all 2 clone slot(s) busy' <<< "$out" && ! grep -q '^got' <<< "$out"; then
        pass "D2b an old copy holds slot 1 and a new run slot 2: a second old copy gets no slot"
    else fail_case "D2b new run: $(cat "$DH/shared/slot_env.up"), second old copy: $out"; fi
    holds_end
    out="$(slot_env shared 'vm_slot_acquire; echo "got $CLONE_IDX"; vm_slot_release
        for f in "$HOME/.himmel/state/vm-locks" "$OLD"; do for i in 1 2; do flock -n "$f/himmel-vm-ar-$i.lock" true && echo free; done; done')"
    if [ "$out" = "$(printf 'got 1\nfree\nfree\nfree\nfree')" ]; then
        pass "D2c killed holders free both halves, and a release frees both"
    else fail_case "D2c $out"; fi

    mkdir -p "$DH/loose/home/.himmel/state/vm-locks" "$DH/loose/tmp"
    chmod 755 "$DH/loose/home/.himmel/state/vm-locks"
    out=$(slot_env loose 'chmod() { return 1; }; vm_slot_acquire; echo "got $CLONE_IDX"'); rc=$?
    out2=$(slot_env loose 'vm_slot_acquire; echo "got $CLONE_IDX"')
    if [ "$rc" -ne 0 ] && ! grep -q '^got' <<< "$out" && grep -q '^got 1$' <<< "$out2" \
       && [ "$(ls -ld "$DH/loose/home/.himmel/state/vm-locks" | cut -c1-10)" = "drwx------" ]; then
        pass "D2d an open folder of our own is closed to others, and refused when that fails"
    else fail_case "D2d rc=$rc $out / $out2"; fi

    mkdir -p "$DH/link/home" "$DH/link/tmp"
    echo keep > "$DH/link/victim"
    ln -s "$DH/link/victim" "$DH/link/tmp/himmel-vm-ar-1.lock"
    out=$(slot_env link 'vm_slot_acquire; echo "got $CLONE_IDX"'); rc=$?
    if [ "$rc" -ne 0 ] && grep -q 'symbolic link' <<< "$out" && [ "$(cat "$DH/link/victim")" = keep ]; then
        pass "D3 an old lock file that is a symbolic link is refused"
    else fail_case "D3 rc=$rc $out"; fi

    mkdir -p "$DH/dlink/home/.himmel/state" "$DH/dlink/tmp" "$DH/dlink/target"
    ln -s "$DH/dlink/target" "$DH/dlink/home/.himmel/state/vm-locks"
    out=$(slot_env dlink 'vm_slot_acquire; echo "got $CLONE_IDX"'); rc=$?
    if [ "$rc" -ne 0 ] && [ -z "$(ls -A "$DH/dlink/target")" ]; then
        pass "D4 a lock folder that is a symbolic link is refused"
    else fail_case "D4 rc=$rc $out"; fi
else
    fail_case "D1 the slot lock default does not move below the state folder (no vm_legacy_tmp in the lib)"
fi

calls="$WORK/vbox-calls"; : > "$calls"
out=$(env -u VBOXMANAGE_PATH -u HIMMEL_VM_AR_LIVE PATH="$BIN:$PATH" FAKE_VBOX_CALLS="$calls" HIMMEL_VM_AR_VBOXMANAGE_DEFAULT="$BIN/VBoxManage" \
    bash -c '. "$1"; vm_env_init; echo passed' _ "$LIB" 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grep -q 'refusing to fall through' <<< "$out" && [ ! -s "$calls" ]; then
    pass "T2a unset VBOXMANAGE_PATH without HIMMEL_VM_AR_LIVE refuses, zero VBoxManage calls"
else fail_case "T2a rc=$rc calls=$(wc -l < "$calls"): $out"; fi
out=$(env -u HIMMEL_VM_AR_LIVE PATH="$BIN:$PATH" VBOXMANAGE_PATH="$BIN/VBoxManage" HIMMEL_VM_PYTHON="$(command -v python3)" \
    bash -c '. "$1"; vm_env_init; echo "ok $VBOXMANAGE_PATH"' _ "$LIB" 2>&1)
if grep -qF "ok $BIN/VBoxManage" <<< "$out"; then pass "T2b an explicit VBOXMANAGE_PATH passes and stays exported"
else fail_case "T2b explicit path: $out"; fi
out=$(env -u HIMMEL_VM_AR_LIVE VBOXMANAGE_PATH="$BIN/VBoxManage" HIMMEL_VM_PYTHON="$WORK/no-such-python" \
    bash -c '. "$1"; vm_env_init; echo passed' _ "$LIB" 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grep -q 'venv python not found' <<< "$out"; then pass "T2c a missing venv python is refused"
else fail_case "T2c rc=$rc: $out"; fi
out=$(env -u VBOXMANAGE_PATH -u HIMMEL_VM_AR_LIVE bash -c '. "$1"; fail() { echo "CALLER-FRAME: $1"; exit 7; }; vm_env_init' _ "$LIB" 2>&1); rc=$?
if [ "$rc" -eq 7 ] && grep -q '^CALLER-FRAME: VBOXMANAGE_PATH is unset' <<< "$out"; then
    pass "T2d a caller-defined fail() carries the refusal (its own exit code and frame)"
else fail_case "T2d rc=$rc: $out"; fi

log="$WORK/net.log"; : > "$log"
PATH="$BIN:$PATH" FAKE_NET_LOG="$log" PORT=2231 GUEST_USER=tester HIMMEL_VM_AR_SSH_KEY=/k \
    bash -c '. "$1"; vm_ssh "echo hi"; vm_scp /r/log /l/log' _ "$LIB"
want_ssh=$'-i\n/k\n-p\n2231\n-o\nStrictHostKeyChecking=no\n-o\nUserKnownHostsFile=/dev/null\n-o\nConnectTimeout=15\n-o\nServerAliveInterval=30\n-o\nServerAliveCountMax=20\n-o\nBatchMode=yes\ntester@127.0.0.1\necho hi\n----'
want_scp=$'-i\n/k\n-P\n2231\n-o\nStrictHostKeyChecking=no\n-o\nUserKnownHostsFile=/dev/null\n-o\nConnectTimeout=15\n-o\nBatchMode=yes\ntester@127.0.0.1:/r/log\n/l/log\n----'
if [ "$(cat "$log")" = "$want_ssh"$'\n'"$want_scp" ]; then pass "T3 vm_ssh and vm_scp carry the exact after-report option set"
else fail_case "T3 argv drifted:
$(cat "$log")"; fi

FIX="$WORK/repo"; mkdir -p "$FIX/scripts/lib" "$FIX/docs/setup"
echo ok > "$FIX/scripts/a.sh"; echo ok > "$FIX/docs/setup/t.json"
echo "KEY=placeholder" > "$FIX/.env.example"
echo "SECRET=1" > "$FIX/scripts/.env"; echo "{}" > "$FIX/scripts/x.local.json"
mkdir -p "$FIX/scripts/lib"; cp "$REPO_ROOT/scripts/lib/vm-guest-excludes.sh" "$FIX/scripts/lib/"
guest() { case "$1" in "command -v rsync"*) [ "${GUEST_HAS_RSYNC:-0}" = 1 ]; return ;; esac; bash -c "$1"; }
export -f guest
cat > "$BIN/rsync" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_RSYNC_LOG:?}"
exit "${FAKE_RSYNC_RC:-0}"
EOS
chmod +x "$BIN/rsync"

G="$WORK/guest-tar"
out=$(PATH="$BIN:$PATH" GUEST_HAS_RSYNC=0 bash -c '. "$1"; vm_stage_tree "$2" "$3" guest unused unused scripts docs/setup/t.json' _ "$LIB" "$FIX" "$G" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ -f "$G/scripts/a.sh" ] && [ -f "$G/docs/setup/t.json" ] && [ -f "$G/.env.example" ] \
   && [ ! -e "$G/scripts/.env" ] && [ ! -e "$G/scripts/x.local.json" ]; then
    pass "T4a tar fallback stages the paths + .env.example and none of the secret-set files"
else fail_case "T4a tar stage rc=$rc: $out; tree: $(find "$G" -type f 2>&1 | tr '\n' ' ')"; fi

rlog="$WORK/rsync.log"; : > "$rlog"; G2="$WORK/guest-rsync"
out=$(PATH="$BIN:$PATH" FAKE_RSYNC_LOG="$rlog" GUEST_HAS_RSYNC=1 bash -c '. "$1"; vm_stage_tree "$2" "$3" guest "ssh -p 9" host scripts docs/setup/t.json' _ "$LIB" "$FIX" "$G2" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grep -qE '^-azR -e ssh -p 9 ' "$rlog" && grep -qF "$FIX/./scripts" "$rlog" && grep -qF "$FIX/./.env.example" "$rlog" \
   && grep -qE -- '--exclude=\.env( |$)' "$rlog" && grep -qF "host:$G2/" "$rlog"; then
    pass "T4b rsync path: -azR, /./ markers, .env.example, the secret excludes, host:dir destination"
else fail_case "T4b rsync stage rc=$rc: $out; rsync: $(cat "$rlog")"; fi

out=$(PATH="$BIN:$PATH" FAKE_RSYNC_LOG="$rlog" FAKE_RSYNC_RC=1 GUEST_HAS_RSYNC=1 bash -c '. "$1"; vm_stage_tree "$2" "$3" guest x host scripts' _ "$LIB" "$FIX" "$G2" 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grep -q 'STAGE FAILED (rsync)' <<< "$out"; then pass "T4c a failed rsync stops the stage (rc=1, STAGE FAILED)"
else fail_case "T4c rc=$rc: $out"; fi

G3="$WORK/guest-empty"
out=$(PATH="$BIN:$PATH" GUEST_HAS_RSYNC=0 bash -c '. "$1"; vm_guest_rsync_excludes() { :; }; vm_guest_tar_excludes() { :; }; vm_stage_tree "$2" "$3" guest x host scripts' _ "$LIB" "$FIX" "$G3" 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grep -q 'secret-exclusion list is empty' <<< "$out" && [ ! -e "$G3" ]; then
    pass "T4d an empty exclude list refuses BEFORE any copy (guest dir never created)"
else fail_case "T4d rc=$rc: $out"; fi

G4="$WORK/guest-partial"
out=$(PATH="$BIN:$PATH" GUEST_HAS_RSYNC=0 bash -c '. "$1"; vm_stage_tree "$2" "$3" guest x host scripts no/such/path' _ "$LIB" "$FIX" "$G4" 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grep -q 'STAGE FAILED (tar)' <<< "$out"; then
    pass "T4e a tar producer failure fails the stage without the caller's pipefail"
else fail_case "T4e rc=$rc: $out"; fi

FIX2="$WORK/repo-noenv"; mkdir -p "$FIX2/scripts/lib"; echo ok > "$FIX2/scripts/a.sh"
cp "$REPO_ROOT/scripts/lib/vm-guest-excludes.sh" "$FIX2/scripts/lib/"
G5="$WORK/guest-noenv"
out=$(PATH="$BIN:$PATH" GUEST_HAS_RSYNC=0 bash -c '. "$1"; vm_stage_tree "$2" "$3" guest x host scripts' _ "$LIB" "$FIX2" "$G5" 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grep -q 'STAGE FAILED (tar)' <<< "$out"; then
    pass "T4f tar path: a missing host .env.example fails the stage (as the rsync path does)"
else fail_case "T4f rc=$rc: $out"; fi

guest_noenv() { case "$1" in "cat >"*) return 1 ;; esac; guest "$1"; }
export -f guest_noenv
G6="$WORK/guest-envwrite"
out=$(PATH="$BIN:$PATH" GUEST_HAS_RSYNC=0 bash -c '. "$1"; vm_stage_tree "$2" "$3" guest_noenv x host scripts' _ "$LIB" "$FIX" "$G6" 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grep -q 'STAGE FAILED (tar)' <<< "$out"; then
    pass "T4g tar path: a failed guest-side .env.example write fails the stage"
else fail_case "T4g rc=$rc: $out"; fi

t5() {
    local body="$1"
    : > "$WORK/vbox-py.log"
    HIMMEL_VM_LOCK_DIR="$WORK/t5-locks" HIMMEL_VM_LOCK_WAIT=0 VBOXMANAGE_PATH="$BIN/VBoxManage" FAKE_VBOX_CALLS="$calls" \
        T5_LOG="$WORK/vbox-py.log" \
        bash -c '
            . "$1/scripts/vm/port-alloc.sh"; . "$1/scripts/vm/vm-lock.sh"; . "$1/scripts/vm/lib/vm-clone.sh"
            vm_ar_claimed_ports() { printf "%s\n" ${CLAIMED:-}; }
            vm_ar_next_ports() { echo 2299; }
            vm_ar_vm_exists() { [ "${EXISTS:-0}" = 1 ]; }
            vbox_py() {
                echo "vbox_py $*" >> "$T5_LOG"
                case "$1" in *get_forwards*) echo "${FWD:-}" ;; esac
            }
            SOURCE_VM=ubuntu_new CLONE_NAME=himmel-clone VBOXMANAGE="$VBOXMANAGE_PATH"
            '"$body"'
        ' _ "$REPO_ROOT" 2>&1
}
: > "$calls"
out=$(CLAIMED="2222 2229" t5 'vm_clone_ensure suite-ready-v4 2229; echo "reached"'); rc=$?
if [ "$rc" -ne 0 ] && grep -q '2229' <<< "$out" && ! grep -q reached <<< "$out" \
   && ! grep -q 'clonevm' "$calls" && ! grep -q ensure_persistent_forward "$WORK/vbox-py.log"; then
    pass "T5a (R6) a port already on a registered forward refuses before clonevm"
else fail_case "T5a rc=$rc: $out; calls: $(cat "$calls")"; fi

: > "$calls"
out=$(CLAIMED="2222 2231" t5 'vm_clone_ensure suite-ready-v4 2229; echo "port=$PORT"'); rc=$?
if [ "$rc" -eq 0 ] && grep -q 'port=2229' <<< "$out" && grep -q 'clonevm ubuntu_new --snapshot suite-ready-v4 --options link --name himmel-clone' "$calls" \
   && grep -qE 'ensure_persistent_forward.* himmel-clone 2229$' "$WORK/vbox-py.log"; then
    pass "T5b (R6) a free fixed port is passed to the persistent forward"
else fail_case "T5b rc=$rc: $out; calls: $(cat "$calls"); py: $(cat "$WORK/vbox-py.log")"; fi

: > "$calls"
out=$(EXISTS=1 FWD=2231 t5 'vm_clone_ensure suite-ready-v4 2229; echo "reached"'); rc=$?
if [ "$rc" -ne 0 ] && grep -q '2231' <<< "$out" && grep -q '2229' <<< "$out" && ! grep -q reached <<< "$out"; then
    pass "T5c (R6b) an existing clone with another forward refuses naming both ports"
else fail_case "T5c rc=$rc: $out"; fi

: > "$calls"
out=$(EXISTS=1 FWD=2229 t5 'vm_clone_ensure suite-ready-v4 2229; echo "reached"'); rc=$?
if [ "$rc" -eq 0 ] && grep -q reached <<< "$out" && [ ! -s "$calls" ] \
   && ! grep -q ensure_persistent_forward "$WORK/vbox-py.log"; then
    pass "T5d an existing clone already on the port returns 0 and touches nothing (no VBoxManage call, no forward write)"
else fail_case "T5d rc=$rc: $out; py: $(cat "$WORK/vbox-py.log")"; fi

: > "$calls"
out=$(CLAIMED="2222" t5 'vm_clone_ensure suite-ready-v4; echo "port=$PORT"'); rc=$?
if [ "$rc" -eq 0 ] && grep -q 'port=2299' <<< "$out" && grep -qE 'ensure_persistent_forward.* himmel-clone 2299$' "$WORK/vbox-py.log"; then
    pass "T5e (R6c) no port argument takes vm_ar_next_ports as before"
else fail_case "T5e rc=$rc: $out; py: $(cat "$WORK/vbox-py.log")"; fi

for badarg in 22x9 002229; do
    : > "$calls"
    out=$(t5 "vm_clone_ensure suite-ready-v4 $badarg; echo \"reached\""); rc=$?
    if [ "$rc" -ne 0 ] && ! grep -q reached <<< "$out" && [ ! -s "$calls" ]; then
        pass "T5f port argument $badarg is refused"
    else fail_case "T5f port argument $badarg rc=$rc: $out"; fi
done

for badport in 0 65536; do
    : > "$calls"
    out=$(t5 "vm_clone_ensure suite-ready-v4 $badport; echo \"reached\""); rc=$?
    if [ "$rc" -ne 0 ] && ! grep -q reached <<< "$out" && [ ! -s "$calls" ]; then
        pass "T5g port $badport is refused"
    else fail_case "T5g port $badport rc=$rc: $out"; fi
done

: > "$calls"
out=$(EXISTS=1 FWD=2229 t5 'vm_clone_ensure suite-ready-v4 02229; echo "reached"'); rc=$?
if [ "$rc" -eq 0 ] && grep -q reached <<< "$out"; then
    pass "T5h 02229 matches an existing clone forwarding 2229"
else fail_case "T5h rc=$rc: $out"; fi
: > "$calls"
out=$(CLAIMED="2222 2229" t5 'vm_clone_ensure suite-ready-v4 02229; echo "reached"'); rc=$?
if [ "$rc" -ne 0 ] && ! grep -q reached <<< "$out" && [ ! -s "$calls" ]; then
    pass "T5h 02229 is refused when 2229 is already claimed"
else fail_case "T5h claimed rc=$rc: $out"; fi

REGLOCK="$WORK/t5-locks/himmel-vm-lock-himmel-vm-registry"
: > "$calls"
out=$(EXISTS=1 FWD=2229 CLAIMED="2222 2229 2229" t5 'vm_clone_ensure suite-ready-v4 2229; echo "reached"'); rc=$?
if [ "$rc" -ne 0 ] && grep -q '2229' <<< "$out" && grep -q 'another registered VM' <<< "$out" \
   && ! grep -q reached <<< "$out" && [ ! -s "$calls" ] && [ ! -e "$REGLOCK" ]; then
    pass "T5i an existing clone whose fixed port another VM claims is refused, registry lock released"
else fail_case "T5i rc=$rc: $out; lock: $(ls -d "$REGLOCK" 2>&1)"; fi

: > "$calls"
out=$(EXISTS=1 FWD=2229 CLAIMED="2222 2229" t5 'vm_clone_ensure suite-ready-v4 2229; echo "reached"'); rc=$?
if [ "$rc" -eq 0 ] && grep -q reached <<< "$out" && [ ! -s "$calls" ] && [ ! -e "$REGLOCK" ] \
   && ! grep -q ensure_persistent_forward "$WORK/vbox-py.log"; then
    pass "T5j the existing clone's own forward is not a conflict; registry lock released"
else fail_case "T5j rc=$rc: $out; lock: $(ls -d "$REGLOCK" 2>&1)"; fi

out=$(EXISTS=1 FWD=2229 CLAIMED="2229" t5 'vm_ar_claimed_ports() { [ -d "$HIMMEL_VM_LOCK_DIR/himmel-vm-lock-himmel-vm-registry" ] && echo LOCK-HELD-DURING-CHECK >&2; echo 2229; }; vm_clone_ensure suite-ready-v4 2229; echo "reached"'); rc=$?
if [ "$rc" -eq 0 ] && grep -q LOCK-HELD-DURING-CHECK <<< "$out" && grep -q reached <<< "$out"; then
    pass "T5k the claimed-port check of an existing clone runs under the registry lock"
else fail_case "T5k rc=$rc: $out"; fi

: > "$calls"
out=$(EXISTS=1 FWD=2229 t5 'vm_ar_claimed_ports() { return 1; }; vm_clone_ensure suite-ready-v4 2229; echo "reached"'); rc=$?
if [ "$rc" -ne 0 ] && grep -q 'could not enumerate' <<< "$out" && ! grep -q reached <<< "$out" && [ ! -e "$REGLOCK" ]; then
    pass "T5l an existing clone refuses when the registry cannot be enumerated, lock released"
else fail_case "T5l rc=$rc: $out; lock: $(ls -d "$REGLOCK" 2>&1)"; fi

: > "$calls"
out=$(EXISTS=1 CLAIMED="2229 2229" t5 'vm_ar_claimed_ports() { echo ENUMERATED >&2; return 1; }; vm_clone_ensure suite-ready-v4; echo "reached"'); rc=$?
if [ "$rc" -eq 0 ] && grep -q reached <<< "$out" && ! grep -q ENUMERATED <<< "$out" && [ ! -e "$REGLOCK" ]; then
    pass "T5m an existing clone with no fixed port is unchanged (no lock, no enumeration)"
else fail_case "T5m rc=$rc: $out"; fi

echo
if [ "$FAILED" -eq 0 ]; then echo "RESULT: all passed"; exit 0; fi
echo "RESULT: $FAILED failure(s)"; exit 1
