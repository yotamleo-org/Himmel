---
key: "HIMMEL-9659"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "High"
labels: ["core","himmel-bus","over-cap","phase:design","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-08T09:44:40.768+0100"
updated: "2026-11-14T11:15:37.638+0100"
resolution: "Done"
resolved: "2026-11-09T16:37:52.706+0100"
sector: "Fleet orchestration"
links:
  blocks: []
  blocked_by: []
  relates: []
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9659.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9659: Fleet orchestration: bus delivery resumes after a rotated, fully read inbox

## Description

Impact
A chief or worker whose bus inbox grows past about 256 KiB right after it has read everything stops getting any bus message: rulings, relays and READY replies never arrive, and the idle waker keeps waking it for mail it can never read.
What
The bus store steps over a fully read closed segment, so the next delivery reaches the following record and the cursor commits.
Why
Bus delivery is the fleet's main channel between chief and workers. The outage is silent and permanent for that session, and a long-running chief inbox reaches the rotation size in normal use. Found live by N5286c (HIMMEL-7750 r3 design leg) on main f948c7aae; the chief read store.mjs:180-212 and confirmed the code path. Wider than HIMMEL-7750 critic r2 finding 2.
Plan
1. Add a RED test row in the himmel-bus store suite: 5 appends of 64000-byte bodies, read and commit next, 1 more append, then read: today three reads in a row return no records with next {k:1, off:0, n:5} and pending stays true.
2. Fix store.read (marketplace/plugins/himmel-bus/lib/store.mjs) so a fully read closed segment advances to the next segment before returning, or so the empty batch's next is committed by its callers (deliver.mjs:77, bin/bus wait :124).
3. Bump the himmel-bus plugin version.
DoD
- The new store row is RED on main and GREEN at the fix head.
- The delivery hook suite and the himmel-bus CLI suite pass locally.
- pending reads false after the rotated record is delivered.
Agent detail
Files: marketplace/plugins/himmel-bus/lib/store.mjs (rotation at :147, read at :180-212, pending at :283-293), lib/deliver.mjs:77, bin/bus:121-127, .claude-plugin/plugin.json. Suites: himmel-bus tests (npm test), scripts/hooks/test-bus-deliver-hook.sh, marketplace/plugins/himmel-bus/tests/test-cli.sh (both local tier). HIMMEL-7750 r3 proposes folding a 3-line fix into its walk extraction as Ask Q6; if the operator picks the separate PR, this ticket ships it alone.
Proof
- RED then GREEN in marketplace/plugins/himmel-bus/tests/test-store.mjs: 5 appends of 64000-byte bodies, read and commit, 1 more append, then read. On main three reads in a row return no records with next {k:1, off:0, n:5} and pending stays true; at the fix head the read returns the sixth record, and pending reads false once it is committed.
- Control row: an inbox that never rotated reads and commits the same at base and head.
- The himmel-bus suites (npm test in marketplace/plugins/himmel-bus), scripts/hooks/test-bus-deliver-hook.sh and marketplace/plugins/himmel-bus/tests/test-cli.sh pass at the fix head; output pasted in the PR.
- After the merge and the station update, one live inbox past the rotation size delivers its next message (the chief's check, its log line pasted on the ticket).

## Comments

### Yotam Leopold — 2026-11-08T09:44:41.468+0100

Filed over the v1.1.3 cap (15/15 open residuals): raw create; cap is a warning

### Yotam Leopold — 2026-11-08T15:05:14.393+0100

From the HIMMEL-7750 design (N5337, spec r4, 2026-11-08): option 2 misses a third caller, the bus server's readOne at marketplace/plugins/himmel-bus/server/index.mjs:92-94. When 9659 ships, 7750's stall check (plan step 7, the 'delivery is stalled' footer) must be removed or re-derived.

### Yotam Leopold — 2026-11-08T21:29:57.033+0100

WORKER N5660 (live)
PRs: #5080@3a8386346
Jira status: IN CI
last move: In Progress -> IN CI
