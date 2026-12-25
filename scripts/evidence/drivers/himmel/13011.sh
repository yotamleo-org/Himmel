#!/usr/bin/env bash
# evidence: the phase-1 hook table is generated from today's: only the listed entries get a new command, which carries today's command word for word, and the wirer reads such an entry as today's.
# verify: feature
# mutate: scripts/himmel/go-phase.mjs::(wanted.has(
# not-shown: the wrapper answering a call in a live session, because no hook table calls it yet (https://docs.anthropic.com/en/docs/claude-code/hooks), and macOS
set -u

suite=scripts/himmel/test-go-phase.sh
[ -f "$suite" ] || { echo "EVIDENCE-CLAIM fails: suite-absent"; exit 1; }
w="$(mktemp -d "${TMPDIR:?}/ev-13011.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
TMPDIR="$w" bash "$suite" >"$w/out" 2>&1
rc=$?
bad=""

echo "== the generated table, and nothing outside the list"
for row in \
    "without the wrappers the table is today's byte for byte" \
    "the listed entries are wrapped" \
    "the wirer reads the wrapped table as today's" \
    "each listed index holds today's entry, and nothing else changed" \
    "a change outside the list is named"; do
    if grep -qxF "ok   $row" "$w/out"; then echo "   ok: $row"; else bad="$bad row"; echo "   MISSING: $row"; fi
done

echo "== whole suite exit $rc"
[ "$rc" = 0 ] || { bad="$bad suite-rc$rc"; echo "   failed checks: $(grep -c '^FAIL ' "$w/out")"; }

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
