---
key: "HIMMEL-9561"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["core","operator-directed","phase:design","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T21:29:00.835+0100"
updated: "2026-11-15T12:57:55.378+0100"
resolution: "Done"
resolved: "2026-11-15T12:57:54.759+0100"
sector: "Planning & tracking"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9599","relates to HIMMEL-9801","relates to HIMMEL-9802","relates to HIMMEL-9803","relates to HIMMEL-9804","relates to HIMMEL-9805","relates to HIMMEL-9806","relates to HIMMEL-9942","relates to HIMMEL-9947","relates to HIMMEL-9999","relates to HIMMEL-10000","relates to HIMMEL-10001"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9561.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status, labels and description restored from the Jira changelog"
---

# HIMMEL-9561: Planning & tracking: no ticket stays In Progress with no worker and no open PR

## Description

Impact
Internal: the operator sees dozens of tickets "In Progress" that nobody is working on, so the board overstates work in flight and the fleet looks busy while it is idle.
What
Fix every path that leaves a ticket In Progress with no open PR and no live worker, found by a statechart of a ticket's life across the worker, merge and wrap scripts.
Why
Operator 11-07 UU, decision 800: "do we fix this drift/inprogress? we can statechart the flow to understand when/where we get jira issues". On 11-07 the drift check showed 65 rows, 58 of them In Progress with no owner.
Plan
1. Audit (running 11-07): statechart of one ticket's life with every status write by script and line; classify the 58 rows by path; specs/audits/HIMMEL-inprogress-drift-statechart-2026-11-07.md.
2. Build the top fixes from the audit, one PR per path, each with a test that fails today.
3. Re-run the drift check after the fixes merge: UNOWNED rows near zero, and the remaining rows each name a live hold.
DoD
- The audit file with the statechart and the path table.
- Each fix PR carries a suite row that reproduces its path.
- A drift run after the fixes: UNOWNED count stated, every remaining row explained.
Agent detail
Writers to read: scripts/handover/chief-kit/worker-jira-status.sh, scripts/handover/merge-on-green.sh, scripts/handover/chief-kit/close-wrapped-worker.sh, scripts/handover/chief-kit/headed-arm-worker.sh, scripts/handover/chief-kit/gen-briefs.py. Earlier audits: specs/audits/HIMMEL-drift-causes-2026-11-06.md, NV-jira-drift-audit-2026-11-02.md. Related: HIMMEL-8823 (version drift repair).
Proof
The minerva spec and plan for the drift fixes, by full path in the state repo, with one critic round on that exact revision. Then, per fix PR, a suite row that fails on main and passes at the head (the audit's rows: scripts/handover/test-merge-on-green.sh exit 26 for a wholly handed-off remainder, scripts/handover/chief-kit/test-status-drift.sh for AWAITING chief, the owed grammar and the dispatcher verdict, scripts/handover/chief-kit/test-chief-wait.sh for the stale RESUME wake, scripts/lib/test-ticket-status.sh for the ts_owner invariant). After the fixes merge, a drift run (status-drift.sh) printed with the UNOWNED count and a reason for every remaining row, compared with the 58 rows of the audit.

## Comments

### Yotam Leopold — 2026-11-07T22:44:30.709+0100

WORKER N6284 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress

### Yotam Leopold — 2026-11-08T04:47:56.785+0100

PR #4958 (yotamleo-org/Himmel) merged @ 1a893ae1b34618623bbc93dc3137f49c322191f7 as a partial merge; the ticket is not complete. Remaining: slices S2 to S7 of HIMMEL-9561 (plan specs/plans/HIMMEL-9561-inprogress-drift-fixes.md; S4a waits on HIMMEL-9560 S1); the ticket stays In Progress.

### Yotam Leopold — 2026-11-08T20:07:17.935+0100

PR #5004 (yotamleo-org/Himmel) merged @ 01628bd5e67be50678f97cc4917fed6b1cace97a as a partial merge; the ticket is not complete. Remaining: HIMMEL-9561 slices S3 to S7 (the rest of the in-progress drift fixes in specs/plans/HIMMEL-9561-inprogress-drift-fixes.md); S2 is the only slice this PR lands.

### Yotam Leopold — 2026-11-08T20:07:47.979+0100

PR #5004 squash-merged to main as cf646b93193c14d5a38ac5139274ee25b0e2267a (slice S2, a hold is a wait with its owner). HIMMEL-9561 stays In Progress for S3 to S7.
