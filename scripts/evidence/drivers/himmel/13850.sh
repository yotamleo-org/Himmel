#!/usr/bin/env bash
# evidence: The help of the fleet scorecard describes its public options and no longer names the two arguments it passes to itself.
# verify: fix
# mutate: scripts/lanes/bench/scorecard/fleet-scorecard.sh::help="Read a fleet manifest (repeatable)"
# not-shown: a scorecard built from real worker files; only the help is read here (https://docs.python.org/3/library/argparse.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool="$PWD/scripts/lanes/bench/scorecard/fleet-scorecard.sh"
[ -f "$tool" ] || fail "the command is absent at this ref"

out="$(COLUMNS=200 bash "$tool" --help 2>&1)"
rc=$?
printf '%s\n' "$out"
[ "$rc" = 0 ] || fail "the help did not end with exit 0"
printf '%s\n' "$out" | grep -qF 'Read a fleet manifest' || fail "the manifest option has no description"
printf '%s\n' "$out" | grep -qF -- '--label' && fail "the help still names the internal label argument"
printf '%s\n' "$out" | grep -qE '^  here( |$)' && fail "the help still names the internal folder argument"
echo "EVIDENCE-CLAIM holds"
