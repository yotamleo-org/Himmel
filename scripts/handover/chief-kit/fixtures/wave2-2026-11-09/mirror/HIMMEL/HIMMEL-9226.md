---
key: "HIMMEL-9226"
type: "Task"
status: "In Progress"
statusCategory: "In Progress"
priority: "High"
labels: ["residual","standalone","station-cpu"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-05T03:49:52.403+0100"
updated: "2026-11-09T14:53:55.395+0100"
resolution: "Done"
resolved: "2026-11-09T14:22:58.104+0100"
sector: "Cost & efficiency"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9182"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9226.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9226: Cost & efficiency: the tick refreshes its dispatch pool only when its inputs changed

## Description

Impact
Each active chief's tick reruns the full dispatch scan every 10 minutes, even when no ticket, fleet or chief doc has changed. Today that costs about 482 CPU-s each time.
What
The tick refreshes its detached pool snapshot only when one of its inputs changed, and runs the refresh at low priority.
Why
The HIMMEL-9182 audit measured the scan the tick launches (next-dispatchable.sh --dispositions --top 1000, TICK_POOL_MIN_SECS 600) at 482 CPU-s and 84 s wall [M]. 39 snapshots were written in the last 24 h for one chief alone [M]. The scan stays expensive until the batched core-check lands, and costs about 40 CPU-s [E] after it; an unchanged-input skip saves the whole cost either way.
Report: specs/audits/HIMMEL-9182-station-cpu-sources-2026-11-05.md (state repo), fix 4.
Plan
1. scripts/handover/chief-kit/tick.sh (pool snapshot block near lines 2480 to 2501): record the fingerprint of the inputs next to tick-pool-<id>.rows. The fingerprint covers the mirror .cursor.json lastSync, the fleet manifest mtime and the chief doc mtime. Skip the refresh while the fingerprint is unchanged, and keep the 600 s minimum as a floor.
2. Start the detached refresh under nice -n 10.
DoD
- A test shows two ticks with unchanged inputs launch one snapshot, not two, and a mirror sync between them launches a second.
- The detached scan shows nice 10 in ps during a live tick.
- test-tick-pool-stale.sh and test-tick.sh are green.
Proof
- RED case: a test row runs two ticks with unchanged inputs past the 600 s floor; on the base both launch a snapshot, at the head only one does, and a mirror .cursor.json lastSync change between the ticks launches a second.
- Negative control: a changed input inside the 600 s floor still does not launch a refresh.
- ps output during a live tick shows the detached next-dispatchable.sh --dispositions scan at nice 10, pasted in the PR body.
- scripts/handover/chief-kit/test-tick-pool-stale.sh and scripts/handover/chief-kit/test-tick.sh are green.
Agent detail
Not a core path (tick.sh was checked with core-check: NOT-CORE). HIMMEL-9186 also edits tick.sh, so rebase over it. Suites: scripts/handover/chief-kit/test-tick-pool-stale.sh, scripts/handover/chief-kit/test-tick.sh.

## Comments

### Yotam Leopold — 2026-11-09T11:17:22.089+0100

WORKER N5618 (idle)
PRs: #5063@97e075be0
Jira status: IN CI
last move: In Progress -> IN CI
