#!/usr/bin/env bash
# evidence: when the proof against the newer main fails, the real status command tells the chief that the green PR merges as it is and main is repaired afterwards; it no longer says to merge main in first.
# verify: fix
# mutate: scripts/handover/chief-kit/current-base-interaction.sh::FAIL) DISP=material; status_refuse fail
# not-shown: a real PR on GitHub (https://github.com/yotamleo-org/Himmel); fixture repositories and a stub suite runner answer, and the suite covers the over-budget line
set -u

SRC="$PWD"
export HIMMEL_TMP_ROOT="${TMPDIR:?}"
kit="$SRC/scripts/handover/chief-kit"
export HELPER="$kit/current-base-interaction.sh"
# shellcheck disable=SC1091
. "$kit/fixtures/interaction-suite-fixture.sh" || { echo "EVIDENCE-CLAIM fails: no fixture"; exit 1; }

echo "1. a PR green alone, main moved, and the two together turn a suite red"
witness_pair
hx prove 1 "$H"
echo "   proof result: $(kv result)"
echo "2. status"
hx status 1 "$H"
next="$(printf '%s\n' "$OUT" | grep -m1 '^NEXT:')"
printf '%s\n' "$next" | sed 's|/[^ ]*|<path>|g' | fold -w 90 | sed 's/^/   | /'

case "$next" in
    *"a green PR merges as it is"*) echo "EVIDENCE-CLAIM holds"; exit 0 ;;
esac
echo "EVIDENCE-CLAIM fails: status does not say the green PR merges as it is"
exit 1
