#!/usr/bin/env bash
# evidence: a hook entry answered by the himmel runtime runs today's command once, with the same call, on any fault of the runtime; only a clean allow or refusal does not.
# verify: feature
# mutate: scripts/himmel/phase-entry.sh::[ ! -e "$work.late" ] || fall_back time "$status"
# not-shown: the real runtime in a live session, because no hook table calls the wrapper yet (https://docs.anthropic.com/en/docs/claude-code/hooks), and macOS
set -u

suite=scripts/himmel/test-phase-entry.sh
[ -f "$suite" ] || { echo "EVIDENCE-CLAIM fails: suite-absent"; exit 1; }
w="$(mktemp -d "${TMPDIR:?}/ev-13011.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
TMPDIR="$w" bash "$suite" >"$w/out" 2>&1
rc=$?
bad=""

echo "== a fault runs today's command, a clean answer does not"
for row in \
    "no program file: today's command ran once" \
    "fault killed: today's command ran once" \
    "fault hang: today's command ran once" \
    "fault half: today's command ran once" \
    "clean allow, no output: today's command did not run" \
    "fault one_check_short: today's command ran once" \
    "PreToolUse clean refusal: exit 2" \
    "time over: the log says so"; do
    if grep -qxF "ok - $row" "$w/out"; then echo "   ok: $row"; else bad="$bad row"; echo "   MISSING: $row"; fi
done

echo "== whole suite exit $rc"
[ "$rc" = 0 ] || { bad="$bad suite-rc$rc"; echo "   failed checks: $(grep -c '^FAIL ' "$w/out")"; }

TMPDIR="$w" bash scripts/himmel/test-phase-program.sh >"$w/program" 2>&1
rc=$?
echo "== on and off command, suite exit $rc"
[ "$rc" = 0 ] || { bad="$bad program-rc$rc"; echo "   failed checks: $(grep -c '^FAIL ' "$w/program")"; }

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
