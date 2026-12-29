#!/usr/bin/env bash
# evidence: A project install passes the installed-project check: a Claude Code session loads the project's rules and the installed hooks refuse a secret read and an edit on main.
# verify: feature
# mutate: scripts/vm/install-check/session.sh::install --scope project </dev/null
# not-shown: A real model (a scripted stand-in answers the session), upgrade.sh and its update route, macOS, the daily workflow itself, the second update budget of the lifecycle harness.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

[ -f scripts/vm/install-check/session.sh ] || fail "scripts/vm/install-check/session.sh is absent"
[ -n "${EVIDENCE_REPO:-}" ] || [ "${CI:-}" = true ] || [ "${THROWAWAY_MACHINE:-}" = 1 ] ||
    fail "runs only in the recorder's sandbox or on a throwaway machine"
. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
S=$(tmpdir) || fail "no scratch folder"
mkdir -p "$S/home" || fail "no scratch home"
commit=$(git rev-parse HEAD) || fail "no commit to install"
out=$(HOME="$S/home" THROWAWAY_MACHINE=1 HIMMEL_SRC="$PWD"bash scripts/vm/install-check/session.sh "$commit" standin 2>&1); rc=$?
printf '%s\n' "$out" | grep -E '^CHECK |^mode=|could not|did not start'
[ "$rc" -eq 0 ] || fail "the check exited $rc"
printf '%s\n' "$out" | grep -q '^mode=standin fails=0$' || fail "the check did not end fails=0"
echo 'EVIDENCE-CLAIM holds'
