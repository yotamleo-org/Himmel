#!/usr/bin/env bash
# evidence: required.sh refuses a unit-tests-only opt-out and a stale unscoped slice-1 opt-out on a behaviour path, and honours a scoped opt-out only on the paths it names.
# not-shown: the ready-check check 25 row that names the refusal, which needs a live GitHub PR
# not-shown: macOS
set -u

RS=scripts/evidence/required.sh
if [ ! -f "$RS" ]; then
    echo "EVIDENCE-CLAIM fails: scripts/evidence/required.sh is absent at this commit"
    exit 1
fi

w="$(mktemp -d "${TMPDIR:?}/ev-12690.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

check() {
    printf '%s\n' "$2" > "$w/proof"
    printf '%s\n' "$3" > "$w/changed"
    echo "   proof:   $2"
    echo "   changed: $3"
    out="$(bash "$RS" decide --proof "$w/proof" --changed "$w/changed" 2>/dev/null)"
    rc=$?
    echo "   -> $out (exit $rc)"
    case "$rc:$out" in "0:$4"*) ;; *) bad="$bad $1" ;; esac
}

echo "1. unit tests offered as the whole proof for a behaviour script"
check unit-tests "Evidence: none - unit tests are full proof" scripts/x/run.sh "evidence: required"
echo "2. a slice-1 opt-out left on the ticket, read for a later slice"
check stale-slice "Evidence: none - slice 1 only touches the macOS keychain" scripts/later/slice2.sh "evidence: required"
scoped="Evidence: none (class: macos; paths: scripts/x/keychain.sh) - macOS-only keychain path"
echo "3. a scoped opt-out on the path it names"
check in-scope "$scoped" scripts/x/keychain.sh "evidence: not required (opt-out:"
echo "4. the same line on a path outside its scope"
check out-of-scope "$scoped" scripts/later/slice2.sh "evidence: required"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
