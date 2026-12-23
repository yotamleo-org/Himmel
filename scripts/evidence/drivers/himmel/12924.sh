#!/usr/bin/env bash
# evidence: Before, the driver scan passes a fixture driver that reads the side-name variable, so a driver could tell the before side from the after side; After, the scan refuses it with a side-read finding at that line, and still passes a clean driver.
# not-shown: the recorder's guest environment (no side variable) and its blanked mutate lines, which test-record.sh proves in a nested sandbox, and the free renumber class of review-round.sh, which test-review-round.sh proves over git history (see https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/evidence/secret-scan.mjs::add('side-read', i + 1)
set -u

SCAN="scripts/evidence/secret-scan.mjs"
[ -f "$SCAN" ] || { echo "EVIDENCE-CLAIM fails: $SCAN is absent"; exit 1; }
command -v node > /dev/null 2>&1 || { echo "setup error: node missing"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-side.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

v="EVIDENCE_""SIDE"
printf '#!/usr/bin/env bash\n# evidence: a fixture claim\n# not-shown: a fixture path\necho hello\n' > "$w/clean.sh"
{ cat "$w/clean.sh"; printf 'if [ "$%s" = before ]; then exit 1; fi\n' "$v"; } > "$w/reads-side.sh"

echo "1. a clean fixture driver"
clean_out="$(node "$SCAN" --driver "$w/clean.sh" 2>&1)"
clean_rc=$?
echo "   scan exit $clean_rc"

echo "2. the same driver with one line that reads the side-name variable"
side_out="$(node "$SCAN" --driver "$w/reads-side.sh" 2>&1)"
side_rc=$?
side_seen="$(printf '%s' "$side_out" | sed "s|$w/||" | tr '\n' ';')"
echo "   scan exit $side_rc, said: $side_seen"

if [ "$clean_rc" -ne 0 ]; then
    echo "EVIDENCE-CLAIM fails: the scan refused a clean driver (exit $clean_rc): $clean_out"
    exit 1
fi
if [ "$side_rc" -eq 0 ]; then
    echo "EVIDENCE-CLAIM fails: the scan passed a driver that reads the side-name variable"
    exit 1
fi
if [ "$side_rc" -eq 1 ] && [ "$side_seen" = "side-read reads-side.sh:5" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the scan refused it without a side-read finding at line 5"
exit 1
