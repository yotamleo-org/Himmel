#!/usr/bin/env bash
# evidence: The message-channel census suite ships with no active rows, reports only live hits (never the history classes, its own path or a thread_send tool name), counts and lists per row and stops on a failed search; the round-trip harness reports ok, mismatch and no-run, settles its thread and calls no T3 without --send-real.
# mutate: scripts/t3/test-message-channels.sh::scripts/evidence/drivers/*) return 0 ;;
# not-shown: the real T3 server round trip on a VM and the base census counts, which need the himmel-ops:vm guest and the full tracked tree
set -u

cd "${EVIDENCE_REPO:-.}" || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }
for f in scripts/t3/test-message-channels.sh scripts/t3/test-test-message-channels.sh scripts/t3/t3-roundtrip-vm.sh scripts/t3/test-t3-roundtrip-vm.sh; do
    [ -f "$f" ] || { echo "EVIDENCE-CLAIM fails: $f is absent at this ref"; exit 1; }
done

bad=""
for t in test-test-message-channels test-t3-roundtrip-vm; do
    echo "== bash scripts/t3/$t.sh"
    out="$(bash "scripts/t3/$t.sh" 2>&1)"; rc=$?
    printf '%s\n' "$out" | grep -E '^(ok|FAIL|[a-z0-9 -]+: [0-9]+ passed)'
    echo "   exit $rc"
    [ "$rc" -eq 0 ] || bad="$bad $t"
done
if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
