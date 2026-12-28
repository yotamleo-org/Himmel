#!/usr/bin/env bash
# evidence: A lock call that fails is reported with its exit code and ends non-zero, and the job does not run; a lock that another run holds is still a quiet skip (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/luna/tmp-reap-cadence.sh::[ "$rc" -eq 0 ] || { echo "ERR tmp-reap-cadence: cannot take $LOCK (lock call exit $rc)" >&2; exit 1; }
# not-shown: the other jobs that take a lock and the live station. The reaper and probe use a stand-in, the four station jobs call flock on a bad descriptor (https://man7.org).
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
reap="scripts/luna/tmp-reap-cadence.sh"
probe="scripts/handover/chief-kit/red-main-postmortem.sh"
[ -f "$reap" ] && [ -f "$probe" ] || fail "a script is missing at this ref"

. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bad" || fail "cannot make the stand-in folder"
printf '#!/bin/sh\nexit 65\n' > "$w/bad/flock" || fail "cannot write the flock stand-in" # prim-ok: writes the stand-in, takes no lock
chmod +x "$w/bad/flock" || fail "cannot write the flock stand-in" # prim-ok: the stand-in file, takes no lock
export HOME="$w" TMP_REAP_CADENCE_LOCK="$w/reap.lock" RED_MAIN_STATE="$w/seen" RED_MAIN_GH=true

exec 7>>"$TMP_REAP_CADENCE_LOCK" 8>>"$RED_MAIN_STATE.lock"
flock -n 7 || fail "cannot hold the reaper lock" # prim-ok: the driver plays the other run that holds the lock
flock -n 8 || fail "cannot hold the probe lock" # prim-ok: the driver plays the other run that holds the lock
held="$(bash "$reap" lock -- echo ran 2>&1 7>&- 8>&-)"; held_rc=$?
held_probe="$(bash "$probe" --repo "$w" 2>&1 7>&- 8>&-)"; held_probe_rc=$?
exec 7>&- 8>&-
held="${held//"$w"/scratch}"
echo "held lock: reaper exit $held_rc, said: $held"
echo "held lock: probe exit $held_probe_rc, said: ${held_probe:-nothing}"

bad="$(PATH="$w/bad:$PATH" bash "$reap" lock -- echo ran 2>&1)"; bad_rc=$?
bad_probe="$(PATH="$w/bad:$PATH" bash "$probe" --repo "$w" 2>&1)"; bad_probe_rc=$?
bad="${bad//"$w"/scratch}"
echo "failed lock call: reaper exit $bad_rc, said: $bad"
echo "failed lock call: probe exit $bad_probe_rc, said: ${bad_probe:-nothing}"

case "$held_rc|$held" in "0|"*"a previous run holds"*) ;; *) fail "a held lock is not a quiet skip" ;; esac
[ "$held_probe_rc|$held_probe" = "0|" ] || fail "a held probe lock is not silent"
case "$bad_rc|$bad" in "1|"*"(lock call exit 65)"*) ;; *) fail "the reaper does not report a failed lock call" ;; esac
case "$bad" in *ran) fail "the reaper ran its command without the lock" ;; esac
case "$bad_probe_rc|$bad_probe" in "2|"*"(lock call exit 65)"*) ;; *) fail "the probe does not report a failed lock call" ;; esac
check_lock() {
    local label="$1" path="$2" held failed rc
    shift 2
    exec 7>>"$path"
    flock -n 7 || fail "cannot hold $label lock" # prim-ok: the fixture owns the lock
    held=$("$@" 7>&- 2>&1); rc=$?
    exec 7>&-
    [ "$rc" = 0 ] && [[ "$held" != *"lock call exit"* ]] || fail "$label held lock"
    mv "$path" "$path.used" || fail "cannot move the released $label lock"
    mkdir "$path" || fail "cannot set up the broken $label lock"
    failed=$("$@" 9>&- 2>&1); rc=$?
    [ "$rc" != 0 ] && [[ "$failed" == *"lock call exit 65"* ]] || fail "$label discarded the failure: $failed"
    echo "$label skipped a held lock and reported exit 65 from flock on a bad descriptor"
}
export HIMMEL_TEST_FIXTURE=1
export HIMMEL_RECOVER_ROOT="$w" HIMMEL_RECOVER_STATE="$w" PS_PRIMARY="$w" PS_STATE_DIR="$w"
export SS_PRIMARY="$w" SS_STATE="$w/sync" CLOSE_SWEEP_STATE_DIR="$w"
mkdir -p "$w/var/lib/himmel"
echo '{}' >"$w/var/lib/himmel/reboot-recover.json"
check_lock recovery "$w/recover.lock" bash scripts/station-ops/recover.sh
check_lock periodic "$w/station-periodic.lock" bash scripts/station-ops/periodic-state.sh run
check_lock sync "$w/sync.lock" bash scripts/handover/chief-kit/station-sync.sh --heal --bucket "$w" --chief fixture
check_lock sweep "$w/sweep.lock" bash scripts/handover/chief-kit/close-sweep.sh --drain
echo "EVIDENCE-CLAIM holds"
