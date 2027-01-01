#!/usr/bin/env bash
# evidence: The message-channel census suite ships with no active rows, reports only live hits (never the history classes, its own path or a thread_send tool name), counts and lists per row and stops on a failed search.
# mutate: scripts/t3/test-message-channels.sh::scripts/evidence/drivers/*) return 0 ;;
# not-shown: the base census counts, which need the full tracked tree
set -u

cd "${EVIDENCE_REPO:-.}" || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }
for f in scripts/t3/test-message-channels.sh scripts/t3/test-test-message-channels.sh; do
    [ -f "$f" ] || { echo "EVIDENCE-CLAIM fails: $f is absent at this ref"; exit 1; }
done

echo "== bash scripts/t3/test-test-message-channels.sh"
out="$(bash scripts/t3/test-test-message-channels.sh 2>&1)"; rc=$?
printf '%s\n' "$out" | grep -E '^(ok|FAIL|[a-z0-9 -]+: [0-9]+ passed)'
echo "   exit $rc"
if [ "$rc" -ne 0 ]; then
    echo "EVIDENCE-CLAIM fails: test-test-message-channels"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
