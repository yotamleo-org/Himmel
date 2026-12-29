#!/usr/bin/env bash
# evidence: the tick tests' lock stand-in reads a worker as free when only its folder is named like a held worker, and still reads the held worker as held.
# verify: fix
# mutate: scripts/handover/chief-kit/tick-test-fixture.sh::case "${2##*/}" in
# not-shown: the tick suites that source the fixture, which GitHub's shell jobs run (https://github.com/yotamleo-org/Himmel)
set -u
cd "${EVIDENCE_REPO:-.}" || exit 2

fixture=scripts/handover/chief-kit/tick-test-fixture.sh
[ -f "$fixture" ] || { echo "setup: the fixture is absent"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-14514.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

awk '/^cat > .*\/queue-lock\.sh" <</ { on = 1; next } on && /^STUB$/ { exit } on' "$fixture" > "$w/stand-in.sh"
[ -s "$w/stand-in.sh" ] || { echo "setup: the fixture writes no lock stand-in"; exit 2; }

folder=run.24pN61
other="$(bash "$w/stand-in.sh" status "$folder/leg-N333.md" 2>/dev/null)"
held="$(bash "$w/stand-in.sh" status "run.plain/leg-N61.md" 2>/dev/null)"
echo "worker N333 in the folder $folder reads: ${other:-nothing}"
echo "worker N61 in the folder run.plain reads: ${held:-nothing}"

[ "$other" = free ] || { echo "EVIDENCE-CLAIM fails: the folder name decided the status"; exit 1; }
[ "$held" = "status: FRESH" ] || { echo "EVIDENCE-CLAIM fails: the held worker is not read as held"; exit 1; }
echo "EVIDENCE-CLAIM holds"
