#!/usr/bin/env bash
# check-evidence-transcripts.sh <base> <head> <mutant> — reject a recording that passed for the wrong reason.
set -u
[ "$#" -eq 3 ] || { echo "usage: check-evidence-transcripts.sh <base> <head> <mutant>" >&2; exit 2; }
bad() { echo "check-evidence-transcripts: $1" >&2; exit 1; }
for f in "$@"; do
    [ -r "$f" ] || bad "unreadable transcript $f"
    ! grep -q 'EVIDENCE-CLAIM fails: setup-' "$f" || bad "a setup failure in $f"
done
last() { grep '^EVIDENCE-CLAIM ' "$1" | tail -n 1; }
[ "$(last "$1")" = "EVIDENCE-CLAIM fails: no-boat-run" ] || bad "base did not fail for no-boat-run"
! grep -q '^EVIDENCE-SETUP' "$1" || bad "base reached setup"
grep -q '^EVIDENCE-SETUP ok' "$2" || bad "head has no setup line"
[ "$(last "$2")" = "EVIDENCE-CLAIM holds" ] || bad "head does not hold"
grep -q '^EVIDENCE-SETUP ok' "$3" || bad "mutant has no setup line"
grep -qE '^EVIDENCE-OBSERVED create=[1-9][0-9]* fork=[1-9][0-9]*' "$3" || bad "mutant observed no create and fork"
[ "$(last "$3")" = "EVIDENCE-CLAIM fails: claim-3" ] || bad "mutant failed something other than claim 3"
