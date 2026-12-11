#!/usr/bin/env bash
# evidence: the bank preflight's FLEET line counts the T3 threads that hold a slot.
# not-shown: the live T3 server and its latency (the thread list is replayed through THREAD_SLOTS_LIST; the PR body records the live reads)
# not-shown: tick.sh, a managed launch doc's occupied/target and slack, and macOS
set -u

. scripts/lib/prim.sh || { echo "EVIDENCE-CLAIM fails: no prim.sh"; exit 1; }
W="$(tmpdir)" || { echo "EVIDENCE-CLAIM fails: no scratch dir"; exit 1; }
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/home" "$W/himmel" "$W/state/himmel" "$W/slots"
cp -R scripts "$W/himmel/"
git -C "$W/himmel" init -q
: >"$W/state/himmel/chief.md"
printf '%s\n' '{"threads":[
 {"threadId":"th-1","title":"DEMO-1 build","state":"running","createdAt":"2026-01-01T00:00:00Z"},
 {"threadId":"th-2","title":"DEMO-2 lane","state":"waiting","waitingOn":"thread","latestRunId":"r2","createdAt":"2026-01-01T00:00:01Z"},
 {"threadId":"th-3","title":"DEMO-3 done","state":"settled","createdAt":"2026-01-01T00:00:02Z"}]}' >"$W/list.json"

echo "T3 thread list: DEMO-1 running, DEMO-2 waiting on a child thread, DEMO-3 settled"
echo "scripts/lib/usage-preflight.sh prints:"
proj=JIRA_PROJECT_
pk="${proj}KEY=DEMO"
out="$(env -i PATH="$PATH" HOME="$W/home" TMPDIR="$W" "$pk" \
    THREAD_SLOTS_LIST="cat '$W/list.json'" FLEET_LAUNCH_DOC="$W/state/himmel/chief.md" \
    HIMMEL_FLEET_SLOTS="$W/slots" CADENCE_USAGE_LEDGER="$W/ledger.jsonl" CADENCE_USAGE_SKIP_REFRESH=1 \
    bash "$W/himmel/scripts/lib/usage-preflight.sh" 2>&1 </dev/null)"
line="$(printf '%s\n' "$out" | grep '^bank-preflight: FLEET ' | tail -n 1)"
echo "   ${line:-no FLEET line}"

case "$line" in
    *" t3=2 pending=0 "*" total=2/"*)
        echo "EVIDENCE-CLAIM holds"
        exit 0 ;;
esac
echo "EVIDENCE-CLAIM fails: the FLEET line does not count the two slot-holding threads"
exit 1
