#!/usr/bin/env bash
# evidence: On a Mac whose login Keychain is locked, doctor reports the branch-protection check as an unverified INFO naming the Keychain, while a gh logged out everywhere or a non-Mac host still gets the WARN.
# mutate: scripts/himmel-doctor.sh:440
# not-shown: a real locked macOS Keychain, which the DOCTOR_KEYCHAIN_STATE and DOCTOR_UNAME seams and a gh stub stand in for
# not-shown: the sweep-health check, which shares the same locked-Keychain test
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src="$PWD"
[ -f "$src/scripts/himmel-doctor.sh" ] || fail "the doctor is not in this checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-12612.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/h/claude"
{ git init -q "$w/r" && git -C "$w/r" remote add origin https://github.com/example/Repo.git; } || fail "no scratch repository"
# shellcheck disable=SC2016
printf '%s\n' '#!/bin/sh' 'case "$*" in' \
  '  "auth status"*) echo "${GH_OUT:-X Failed to log in to github.com account u: the token is invalid}"; exit 1 ;;' \
  '  *branches/main/protection*) echo "gh: HTTP 401 Unauthorized" >&2; exit 1 ;;' 'esac' 'exit 1' > "$w/gh"
chmod +x "$w/gh"

run() (
    export CLAUDE_DIR="$w/h/claude" HOME="$w/h"
    export HIMMEL_DOCTOR_GH="$w/gh"
    export DOCTOR_KEYCHAIN_STATE="locked"
    env -u CI "$@" \
        bash "$src/scripts/himmel-doctor.sh" --no-color --root "$w/r" --only C65 2>&1 | grep 'C65-branch-protection' | sed -e 's/ (gh cannot.*//' -e 's/ on example.*//' -e 's/^/   /'
)

bad=""
echo "1. a Mac, Keychain locked, gh says its token is invalid"
o1="$(run DOCTOR_UNAME=Darwin)"; echo "$o1"
case "$o1" in *"INFO C65-branch-protection"*"unverified: Keychain locked in this session"*) ;; *) bad="$bad locked-info" ;; esac
case "$o1" in *WARN*) bad="$bad locked-warn" ;; esac

echo "2. a Mac, gh logged out everywhere"
o2="$(run DOCTOR_UNAME=Darwin GH_OUT='You are not logged into any GitHub hosts. To log in, run: gh auth login')"; echo "$o2"
case "$o2" in *"WARN C65-branch-protection"*) ;; *) bad="$bad logged-out-warn" ;; esac
case "$o2" in *"Keychain locked"*) bad="$bad logged-out-keychain" ;; esac

echo "3. not a Mac"
o3="$(run DOCTOR_UNAME=Linux)"; echo "$o3"
case "$o3" in *"WARN C65-branch-protection"*) ;; *) bad="$bad linux-warn" ;; esac
case "$o3" in *"Keychain locked"*) bad="$bad linux-keychain" ;; esac

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
