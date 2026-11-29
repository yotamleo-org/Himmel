---
key: "HIMMEL-9558"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["operator-directed","phase:last-step","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T21:24:29.908+0100"
updated: "2026-11-14T11:15:26.675+0100"
resolution: "Done"
resolved: "2026-11-10T01:58:02.866+0100"
sector: "Visibility"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9773"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9558.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9558: Visibility: the Cost page shows the fleet's real spend

## Description

Impact
The operator opens the Cost page and sees "no data yet", although the fleet spends every day.
What
Keep the usage store that the Cost page reads up to date on the station, either on a schedule or after each worker wraps. When the store is missing, the page says why it has no data.
Why
Operator 11-07 UU: "the cost page is up but 'no data yet' why?". Checked 11-07: ~/.himmel/state/usage/records.jsonl does not exist on the station, because nothing runs scripts/usage/usage-compute.sh. The page reads the store through scripts/usage/usage-read.sh --phase-cost, which exits 1 with "no store", so the page shows "no data yet". A later stopgap, usage-compute.sh --since 2026-11-01, was killed at its 25-minute timeout part way through and wrote nothing. The first build therefore has to be bounded and resumable.
Plan
1. Make usage-compute.sh bounded and resumable. It works in day windows (the attribution pass's --since and --until), keeps a checkpoint written by copy then rename, has a time budget for each run, starts from the newest window, and appends records as each window completes. A run that is killed resumes on its next run instead of starting over.
2. Run usage-compute.sh from an existing cadence (the chief tick or the station sync after a merge), incrementally and bounded by a timeout.
3. When the store is missing, the Cost page says "the usage store has not been built yet" and names the command, instead of "no data yet".
4. Suite rows:
- no store gives the new line;
- a store with phase-cost rows gives the table;
- a run killed mid-way and then re-run finishes with the same records as a single uninterrupted run.
DoD
- After one cadence run on the station, /api/cost returns state ok with today's phases.
- The no-store row passes, and fails on the old text.
- The resume row passes, and fails on the old one-pass compute.
Proof
- RED on main: scripts/usage/test-usage.sh, with the new kill-then-resume row, fails because the killed run leaves no records and the re-run starts from scratch. scripts/config-ui/tests/cost.test.ts, with the no-store row, fails on the old "no data yet" text.
- GREEN at the PR head: both rows pass. A scratchpad store (HIMMEL_USAGE_STORE) built from a copied JSONL sample, run with a short budget, killed and re-run, ends with the same record count as one uninterrupted run.
- Station, after merge: the chief runs one cadence pass, and /api/cost returns state ok with today's phases.
- No paid API calls; local JSONL only.
Agent detail
Files:
- scripts/usage/usage-compute.sh and its caller (the cadence)
- scripts/usage/test-usage.sh
- scripts/config-ui/cost.ts, scripts/config-ui/public/cost.js, scripts/config-ui/tests/cost.test.ts
Related: HIMMEL-9550 (the read freezes the server while the store is locked).

## Comments

### Yotam Leopold — 2026-11-07T21:48:41.839+0100

Chief stopgap 11-07 failed: scripts/usage/usage-compute.sh --since 2026-11-01T00:00:00Z ran 25 minutes under timeout 1500 and was killed mid-read (the chunked transcript tail). It left only ~/.himmel/state/usage/phase-cost-state/ and no records.jsonl, so /api/cost still reads "no data yet". So the fix here also needs: an incremental first build that is bounded per run (resume from phase-cost-state on the next run), and a size note for the station's transcript store. The cadence run must never need one long pass.

### Yotam Leopold — 2026-11-07T21:58:46.501+0100

WORKER N5621 (wrapped)
PRs: none
Jira status: In Progress
last move: To Do -> In Progress

### Yotam Leopold — 2026-11-08T02:36:04.120+0100

PR #4953 (yotamleo-org/Himmel) merged @ f4b61505f2bab6a08d5b9f239f581e4f661b727b as a partial merge; the ticket is not complete. Remaining: Plan item 2 and DoD line 1, a cadence caller that runs usage-compute.sh under a plain timeout (never -k or -s KILL), so the Cost page has data; HIMMEL-9558 stays open. The two test seams flagged MUST KILL by the comment review (USAGECOMPUTETESTLOCKTRIES, test_pause) stay deferred on HIMMEL-9558.

### Yotam Leopold — 2026-11-08T08:37:58.357+0100

PR #4983 (yotamleo-org/Himmel) merged @ db90e70abc83c63ccf56b58bf7a8ecbbc457fac0 as a partial merge; the ticket is not complete. Remaining: on HIMMEL-9558 stay the two MUST KILL test seams (USAGECOMPUTETESTLOCKTRIES, test_pause), and, after merge, the station build and the /api/cost state-ok check.

### Yotam Leopold — 2026-11-08T19:10:56.120+0100

PR #5002 (yotamleo-org/Himmel) merged @ 88832ba41bd4d8247e196ee6276b22e8cf0a077b as a partial merge; the ticket is not complete. Remaining: HIMMEL-9558 stays open after this merge (completes-ticket: no); the station build and the /api/cost state-ok check named on the ticket are not part of this PR.
