#!/usr/bin/env bash
# evidence: the bank preflight's FLEET line counts the T3 threads that hold a slot, and fleet-fill.sh --plan-only picks keys for the idle slots and writes one ledger pair.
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
    *" t3=2 pending=0 "*" total=2/"*) ;;
    *)
        echo "EVIDENCE-CLAIM fails: the FLEET line does not count the two slot-holding threads"
        exit 1 ;;
esac

HERE="$W/himmel/scripts/handover/chief-kit"
if [ ! -f "$HERE/fleet-fill.sh" ] || [ ! -f "$HERE/testlib-fleet-fill.sh" ]; then
    echo "the planner fleet-fill.sh: absent"
    echo "EVIDENCE-CLAIM fails: there is no fleet-fill.sh to plan a fill"
    exit 1
fi
WORK="$W/ff"
mkdir -p "$WORK"
# shellcheck disable=SC2034
FF_FILL="$HERE/fleet-fill.sh"
# shellcheck disable=SC1091
. "$HERE/testlib-fleet-fill.sh"
ff_setup
ff_wire
echo "fleet-fill.sh --plan-only on a chief doc with 22 free slots and 40 To Do tickets:"
ff_plan
printf '%s\n' "$FF_OUT" | sed -n '1,6p' | sed -e 's/ doc=[^ ]*//' -e 's/ files=.*//' -e 's/ pool=.*//' | cut -c1-120
picks="$(ff_picks)"
plan_rc="$FF_RC"
echo "   rc=$plan_rc; $picks PICK lines"
echo "fleet-fill.sh slots prints:"
ff_run slots --doc "$FF_DOC" --workers-from "$FF_MAN"
printf '   %s\n' "$FF_OUT"
rows="$(jq -s -r '[.[] | .row + (if .state then ":" + .state else "" end)] | join(" ")' "$FF_LEDGER")"
echo "ledger rows: $rows"

if [ "$plan_rc" = 0 ] && [ "${picks:-0}" -ge 1 ] && [ "$rows" = "running done:plan" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the plan-only fill did not pick keys and write its running and done rows"
exit 1
