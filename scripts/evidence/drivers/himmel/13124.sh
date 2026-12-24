#!/usr/bin/env bash
# evidence: With no switch set and nothing left in the old memory-backed location, the test-suite slots and the VM slot lock lie below the user's state folder; while the old location is still there, a new copy keeps using it and sees what an older copy holds.
# verify: fix
# mutate: scripts/lib/suite-semaphore.sh::old=$(_suite_sem_legacy_dir)
# not-shown: the name of the folder above state, which the suites check; an older copy that starts after a new one took a slot below the state folder creates the old folder again and does not count that slot; the VM run log, which only scripts/vm/test-after-report.sh shows; see https://github.com/yotamleo-org/Himmel/blob/main/docs/internals/enforcement.md
# shellcheck disable=SC1090,SC2012
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sem="$PWD/scripts/lib/suite-semaphore.sh"
vm="$PWD/scripts/vm/lib/vm-clone.sh"
d="$(mktemp -d "${TMPDIR:?}/13124.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/user" "$d/old" || fail "no scratch folders"
printf '#!/usr/bin/env bash\nexit 0\n' > "$d/noop.sh"
unset HIMMEL_SUITE_SEMAPHORE_DIR HIMMEL_SUITE_SLOT_HELD HIMMEL_VM_AR_LOCK_DIR SUITE_LOCK_WAIT
export HOME="$d/user" HIMMEL_SUITE_SLOTS=1 HIMMEL_REAP_ORPHAN_SCOPES="$d/noop.sh"

new_sem() {
    D="$d" LIB="$sem" bash -c '. "$LIB"; _suite_sem_legacy_dir() { printf "%s\n" "$D/old/slots"; }; eval "$1"' _ "$1" 2>/dev/null
}
new_vm() {
    D="$d" LIB="$vm" bash -c '. "$LIB"; vm_legacy_tmp() { printf "%s\n" "$D/old"; }; eval "$1"' _ "$1" 2>/dev/null
}

got="$(new_sem 'suite_sem_dir')"
case "$got" in "$d/user/"*/state/suite-semaphore) ;; *) fail "the suite slots do not lie below the state folder" ;; esac
echo "1. nothing old there: the suite slots lie below the state folder"
new_sem 'suite_sem_acquire suite hint && suite_sem_release' || fail "no slot could be taken there"
[ "$(ls -ld "$got" | cut -c1-10)" = "drwx------" ] || fail "the new folder is open to others"
echo "2. that folder is for its owner only"

got="$(new_vm 'vm_ar_lock_file himmel-vm-ar-1.lock')"
case "$got" in "$d/user/"*/state/vm-locks/himmel-vm-ar-1.lock) ;; *) fail "the VM slot lock does not lie below the state folder" ;; esac
echo "3. nothing old there: the VM slot lock lies below the state folder"
: > "$d/old/himmel-vm-ar-1.lock"
got="$(new_vm 'vm_ar_lock_file himmel-vm-ar-1.lock')"
[ "$got" = "$d/old/himmel-vm-ar-1.lock" ] || fail "an old VM lock file is not used any more"
echo "4. an old VM lock file is there: the new copy locks that file"

(
    export HIMMEL_SUITE_SEMAPHORE_DIR="$d/old/slots"
    . "$sem"
    suite_sem_acquire suite hint || exit 9
    unset HIMMEL_SUITE_SEMAPHORE_DIR HIMMEL_SUITE_SLOT_HELD
    rc=0
    new_sem 'suite_sem_acquire suite hint' || rc=$?
    suite_sem_release
    exit "$rc"
)
rc=$?
[ "$rc" -eq 75 ] || fail "the new copy does not count the slot an older copy holds (exit $rc)"
echo "5. an older copy holds the only slot: the new copy is told all slots are busy"
echo "EVIDENCE-CLAIM holds"
