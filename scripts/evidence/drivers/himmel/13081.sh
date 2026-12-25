#!/usr/bin/env bash
# evidence: on a Linux host the doctor fails when cronie.service denies the writable and executable memory Node needs, warns when it only keeps a private temporary folder or hides other processes, prints the drop-in that fixes all three, and stays OK where cronie.service is not loaded
# verify: feature
# mutate: scripts/himmel-doctor.sh::run_check C146 check_c146_cronie_compat
# not-shown: a real cronie.service on Arch or CachyOS and a Node cron job crashing under it; a fixture file stands in for the systemctl output (https://www.freedesktop.org/software/systemd/man/latest/systemd.exec.html)
set -u

tree="$PWD"
fail() { echo "EVIDENCE-CLAIM fails: $*"; exit 1; }
[ -f "$tree/scripts/himmel-doctor.sh" ] || fail "no doctor in this checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-13081.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -r "$w"' EXIT
mkdir -p "$w/h" "$w/claude"

run() {
    printf 'LoadState=%s\nMemoryDenyWriteExecute=%s\nPrivateTmp=%s\nProtectProc=%s\n' "$1" "$2" "$3" "$4" > "$w/show"
    echo "-- cronie.service: LoadState=$1 MemoryDenyWriteExecute=$2 PrivateTmp=$3 ProtectProc=$4"
    out="$(HIMMEL_DOCTOR_CRONIE_FIXTURE="$w/show" HOME="$w/h" CLAUDE_DIR="$w/claude" bash "$tree/scripts/himmel-doctor.sh" --root "$tree" --only C146 --no-color 2>&1)"
    rc=$?
    printf '%s\n' "$out" | awk '/C146|→/'
    echo "   exit code: $rc"
}
has_fix() {
    case "$out" in
        *"printf '[Service]\\nMemoryDenyWriteExecute=no\\nPrivateTmp=no\\nProtectProc=default\\n' | sudo tee /etc/systemd/system/cronie.service.d/10-himmel-compat.conf"*"sudo systemctl daemon-reload && sudo systemctl restart cronie.service"*) ;;
        *) fail "the finding does not print the drop-in and the restart" ;;
    esac
}

run loaded yes yes default
case "$out" in *'FAIL C146-cronie-compat'*'MemoryDenyWriteExecute=yes'*) ;; *) fail "denied writable and executable memory was not a FAIL" ;; esac
[ "$rc" -eq 1 ] || fail "the FAIL exited $rc, not 1"
has_fix

run loaded no yes default
case "$out" in *'WARN C146-cronie-compat'*'PrivateTmp=yes'*) ;; *) fail "a private temporary folder was not a WARN" ;; esac
[ "$rc" -eq 0 ] || fail "the WARN exited $rc, not 0"
has_fix

run loaded no no invisible
case "$out" in *'WARN C146-cronie-compat'*'ProtectProc=invisible'*) ;; *) fail "hidden processes were not a WARN" ;; esac
has_fix

run loaded no no default
case "$out" in *'OK   C146-cronie-compat'*) ;; *) fail "all three settings compatible was not OK" ;; esac

run not-found no no default
case "$out" in *'OK   C146-cronie-compat: cronie.service is not loaded'*) ;; *) fail "a host without cronie.service was not OK" ;; esac

echo 'EVIDENCE-CLAIM holds'
