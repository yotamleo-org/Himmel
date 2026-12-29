#!/usr/bin/env bash
# evidence: While a run holds the only test-suite slot below the user's state folder, a copy from before the move that creates the old folder gets no slot, and neither does a third run; once the run ends the slot is free for both, and a run beside an older copy that holds the slot leaves nothing behind.
# verify: fix
# mutate: scripts/lib/suite-semaphore.sh::_suite_sem_take "$old" "$label" ||
# not-shown: the name of the folder above state, the heavy-lint and the ranked slots and the two locks of a VM slot, which scripts/lib/test-suite-semaphore.sh, scripts/vm/test-vm-clone-lib.sh and scripts/verify/test-t3.sh check; the VM run log, which scripts/vm/test-after-report.sh checks; see https://github.com/yotamleo-org/Himmel/blob/main/docs/internals/enforcement.md
# shellcheck disable=SC1090,SC2012,SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sem="$PWD/scripts/lib/suite-semaphore.sh"
vm="$PWD/scripts/vm/lib/vm-clone.sh"
d="$(mktemp -d "${TMPDIR:?}/13124.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
holder=""
trap ': > "$d/stop"; [ -z "$holder" ] || wait "$holder" 2>/dev/null; rm -rf "$d"' EXIT
mkdir -p "$d/user" "$d/old" || fail "no scratch folders"
printf '#!/usr/bin/env bash\nexit 0\n' > "$d/noop.sh"
unset HIMMEL_SUITE_SEMAPHORE_DIR HIMMEL_SUITE_SLOT_HELD HIMMEL_VM_AR_LOCK_DIR SUITE_LOCK_WAIT
export HOME="$d/user" HIMMEL_SUITE_SLOTS=1 HIMMEL_REAP_ORPHAN_SCOPES="$d/noop.sh"

cat > "$d/old-copy.sh" <<'EOF'
_suite_sem_uint() {
    case "$1" in
        ''|*[!0-9]*) printf '%s\n' "$2" ;;
        *) if [ "$((10#$1))" -gt 0 ]; then printf '%s\n' "$((10#$1))"; else printf '%s\n' "$2"; fi ;;
    esac
}

_suite_sem_read_owner() {
    local line
    SO_PID=''; SO_ID=''; SO_LABEL=''; SO_STARTED=''; SO_DETAIL=''
    [ -f "$1/owner" ] || return 1
    while IFS= read -r line; do
        case "$line" in
            pid=*)     SO_PID=${line#pid=} ;;
            identity=*) SO_ID=${line#identity=} ;;
            label=*)   SO_LABEL=${line#label=} ;;
            started=*) SO_STARTED=${line#started=} ;;
            detail=*)  SO_DETAIL=${line#detail=} ;;
        esac
    done <"$1/owner"
    return 0
}

_suite_sem_stale() {
    local slot="$1" ttl now rc=0
    SUITE_SEM_STALE_WHY=''
    if ! _suite_sem_read_owner "$slot"; then
        if [ -n "$(find "$slot" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then  # gnu-ok: -maxdepth/-mmin are BSD find too; bash has no mtime-age test
            SUITE_SEM_STALE_WHY='no owner record for over a minute'
            return 0
        fi
        return 1
    fi
    case "$SO_PID" in
        ''|*[!0-9]*) SUITE_SEM_STALE_WHY='owner record has no valid pid'; return 0 ;;
    esac
    proc_tree_liveness_matches "$SO_PID" "$SO_ID" || rc=$?
    if [ "$rc" -eq 1 ]; then
        SUITE_SEM_STALE_WHY="owner pid $SO_PID is gone or now names another process"
        return 0
    fi
    ttl=$(_suite_sem_uint "${HIMMEL_SUITE_SLOT_TTL:-}" 14400)
    now=$(date +%s)
    case "$SO_STARTED" in ''|*[!0-9]*) SO_STARTED=0 ;; esac
    if [ $((now - SO_STARTED)) -gt "$ttl" ]; then
        SUITE_SEM_STALE_WHY="older than HIMMEL_SUITE_SLOT_TTL=${ttl}s"
        return 0
    fi
    return 1
}

_suite_sem_reclaim() {
    local slot="$1" guard="$1.reclaim" tomb
    if ! mkdir "$guard" 2>/dev/null; then
        if [ -d "$guard" ]; then
            [ -n "$(find "$guard" -maxdepth 0 -mmin +1 2>/dev/null)" ] && rmdir "$guard" 2>/dev/null  # gnu-ok: -maxdepth/-mmin are BSD find too
            return 1
        fi
        if ! mkdir "$guard" 2>/dev/null; then
            [ -d "$guard" ] && return 1
            return 3
        fi
    fi
    if _suite_sem_stale "$slot"; then
        tomb="$slot.tomb.$$.$RANDOM"
        if mv "$slot" "$tomb" 2>/dev/null; then
            rm -rf "$tomb"
            printf 'suite-semaphore: reclaimed %s (%s; label %s)\n' \
                "${slot##*/}" "$SUITE_SEM_STALE_WHY" "${SO_LABEL:-?}" >&2
        fi
    fi
    rmdir "$guard" 2>/dev/null
    return 0
}

_suite_sem_try() {
    local slot="$1" label="$2" id detail
    mkdir "$slot" 2>/dev/null || return 1
    id=$(proc_tree_process_identity "$$") || id=''
    detail=$(printf '%s' "${HIMMEL_SUITE_SLOT_DETAIL:-}" | LC_ALL=C tr -d '[:cntrl:]')
    detail=${detail:0:200}
    [ -z "$detail" ] || detail="detail=$detail"$'\n'
    if ! { printf 'pid=%s\nidentity=%s\nlabel=%s\nstarted=%s\n%s' \
        "$$" "$id" "$label" "$(date +%s)" "$detail" >"$slot/owner.tmp" \
        && mv "$slot/owner.tmp" "$slot/owner"; }; then
        rmdir "$slot" 2>/dev/null || rm -rf "$slot" 2>/dev/null
        return 1
    fi
    SUITE_SEM_SLOT="$slot"
    SUITE_SEM_OWNER_PID="$$"
    export HIMMEL_SUITE_SLOT_HELD="$slot"
    return 0
}

_suite_sem_try_all() {
    local dir="$1" n="$2" label="$3" i=1 rc
    while [ "$i" -le "$n" ]; do
        _suite_sem_try "$dir/slot-$i" "$label" && return 0
        if _suite_sem_stale "$dir/slot-$i"; then
            if _suite_sem_reclaim "$dir/slot-$i"; then rc=0; else rc=$?; fi
            if [ "$rc" -eq 3 ]; then
                printf 'ERR suite-semaphore: cannot create the reclaim guard %s.reclaim (permission or IO failure, not contention)\n' "$dir/slot-$i" >&2
                return 2
            fi
            _suite_sem_try "$dir/slot-$i" "$label" && return 0
        fi
        i=$((i + 1))
    done
    return 1
}
EOF

new_sem() {
    D="$d" LIB="$sem" bash -c '. "$LIB"; _suite_sem_legacy_dir() { printf "%s\n" "$D/old/slots"; }; eval "$1"' _ "$1" 2>/dev/null
}
old_sem() {
    D="$d" PROC="${sem%/*}/proc-tree.sh" bash -c '. "$PROC"; . "$D/old-copy.sh"; mkdir -p "$D/old/slots"; _suite_sem_try_all "$D/old/slots" 1 suite; r=$?; [ "$r" -ne 1 ] || exit 75; [ "$r" -eq 0 ] || exit "$r"; eval "$1"' _ "$1" 2>/dev/null
}
hold='; : > "$D/up"; while [ ! -e "$D/stop" ]; do sleep 0.1; done'
wait_up() {
    local n=0
    while [ ! -e "$d/up" ] && [ "$n" -lt 200 ]; do sleep 0.1; n=$((n + 1)); done
    [ -e "$d/up" ]
}
end_hold() { : > "$d/stop"; wait "$holder" 2>/dev/null; holder=""; rm -f "$d/up" "$d/stop"; }
give_back='rm -rf "$SUITE_SEM_SLOT"'

got="$(new_sem 'suite_sem_dir')"
case "$got" in "$d/user/"*/state/suite-semaphore) ;; *) fail "the suite slots do not lie below the state folder" ;; esac
echo "1. nothing old there: the suite slots lie below the state folder"

new_sem "suite_sem_acquire suite hint || exit 9$hold; suite_sem_release" &
holder=$!
wait_up || fail "a run could not take the only slot"
[ "$(ls -ld "$got" | cut -c1-10)" = "drwx------" ] || fail "the new folder is open to others"
rc=0
old_sem "$give_back" || rc=$?
[ "$rc" -eq 75 ] || fail "a copy from before the move was not told the slot is busy (exit $rc)"
echo "2. a new run holds the only slot: a copy from before the move gets no slot in the old folder"
rc=0
new_sem 'suite_sem_acquire suite hint' || rc=$?
[ "$rc" -eq 75 ] || fail "a third run was not told the slot is busy (exit $rc)"
echo "3. a third run gets no slot either"
end_hold

old_sem ": ${hold}; $give_back" &
holder=$!
wait_up || fail "the slot is not free for an older copy after the run ended"
rc=0
new_sem 'suite_sem_acquire suite hint' || rc=$?
[ "$rc" -eq 75 ] || fail "a new run does not count the slot an older copy holds (exit $rc)"
[ ! -e "$got/slot-1" ] || fail "the refused run left its half of the slot behind"
end_hold
echo "4. the run ended and an older copy holds the slot: a new run is told all slots are busy and leaves nothing behind"

got="$(D="$d" LIB="$vm" bash -c '. "$LIB"; vm_legacy_tmp() { printf "%s\n" "$D/old"; }; vm_ar_lock_file himmel-vm-ar-1.lock; vm_ar_old_lock_file himmel-vm-ar-1.lock' 2>/dev/null)"
case "$got" in "$d/user/"*/state/vm-locks/himmel-vm-ar-1.lock$'\n'"$d/old/himmel-vm-ar-1.lock") ;; *) fail "a VM slot is not locked below the state folder and in the old place" ;; esac
echo "5. a VM slot has a lock file below the state folder and one in the old place"
echo "EVIDENCE-CLAIM holds"
