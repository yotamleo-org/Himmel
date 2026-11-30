---
key: "HIMMEL-9602"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "High"
labels: ["operator-directed","phase:last-step","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-08T02:42:52.918+0100"
updated: "2026-11-13T14:03:55.018+0100"
resolution: "Done"
resolved: "2026-11-13T14:03:54.100+0100"
sector: "Visibility"
links:
  blocks: []
  blocked_by: []
  relates: []
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9602.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9602: The live fleet page loads quickly again

## Description

Impact
Opening the live fleet page (himmelctl ui --agui) takes a very long time before anything shows. The operator reports it was fast before and has been slow for a long while, so it is a regression that makes the page painful to use for watching the fleet.
What
The AG-UI page loads quickly again: the first useful view appears within a measured target, and a check catches the load time growing back.
Why
Operator-directed, decision 825 (11-08, VC console): "the loading of the ag-ui is super slow this is a regressing and wasn't always like that but it's been like this for a long time". A user-facing bug gets priority in the current version (decision 494).
Plan
1. Investigate: measure time to first paint and to a usable fleet view on the station, split by server start, first HTTP response, asset download, and first data load (journal/session reads, SSE backfill).
2. Find the change that made it slow: compare load time at older main commits of the AG-UI server and page (bisect in a worktree, never the primary checkout).
3. Fix the dominant cost (likely candidates to check, not assumed: a full history replay on connect, a large unbounded initial payload, or a blocking file scan before the first response).
4. Add a load-time check with a stated budget that fails when the page regresses.
DoD
- A written finding names the slow step, with before numbers from the station and the commit that introduced it (or a stated reason it could not be pinned).
- After the fix, the measured time to a usable fleet view on the station is stated, before and after, and is under the budget set in the finding.
- A test or script check fails on the old slow path and passes on the fix.
Proof
Station measure, before and after, both pasted in the finding: curl -s -o /dev/null -w '%{time_starttransfer} %{time_total}\n' against the page URL that himmelctl ui --agui prints and against GET /api/agui/fleet on the running server (the session token is read from the server, never pasted), plus the server start time, split into server start, first response, asset download and first data load; the after time is under the budget the finding states. The check that fails on the old slow path is a new row in scripts/config-ui/tests/agui-fleet-load.test.ts (the existing suite for readFleet and GET /api/agui/fleet load, built on a stub census and a slow queue-lock.sh): a fake tree that reproduces the slow step exceeds the stated budget, RED on main and GREEN after the fix, run with bun test scripts/config-ui/tests/agui-fleet-load.test.ts. If the finding names the page assets or the SSE backfill as the dominant step instead, the row goes in scripts/config-ui/tests/agui-static.test.ts or scripts/config-ui/tests/agui-sse.test.ts and the finding says so. The rows already in those suites and in scripts/config-ui/tests/agui-fleet.test.ts stay GREEN, and no row about the session-token login flow changes (HIMMEL-9601).
Agent detail
Files: AG-UI server and page under scripts/config-ui/ and scripts/himmelctl/ (the --agui entry in scripts/himmelctl/bin.js); read before naming exact files. Contract: no change to the session-token login flow (HIMMEL-9601 owns the token-on-refresh bug; coordinate if app.js is shared, single writer). Suites: every suite that references a changed file, verdict per suite.

## Comments

### Yotam Leopold — 2026-11-08T04:11:16.532+0100

[release-ruling R-v1.1.3-3200] RULING R-v1.1.3-3200 Q-v1.1.3-3302 INTAKE HIMMEL-9602 none backlog→backlog BACKLOG backlog sector=Visibility — defer:proposed for frozen v1.1.3 with no evidence, no chain and no operator record: The request to place HIMMEL-9602 in v1.1.3 is refused for now. It is a High bug in To Do with no fixVersion. Its title ("loads quickly again") suggests a regression, but the evidence names no merged PR that caused it and no red main run. High is not Highest or Blocker, so it does not meet O-v1.1.3-emergency. The operator-directed and proposed-v1.1.3 labels place nothing, no O- record names the key, and the O-v1.1.3-0067 stop still applies. The chief has two routes: re-request on ground regression with the causing PR, or bring an O- record. Op none, so this ruling supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-08T05:09:27.305+0100

[release-ruling R-v1.1.3-3245] RULING R-v1.1.3-3245 Q-v1.1.3-3348 INTAKE HIMMEL-9602 add backlog→v1.1.3 ADMIT current sector=Visibility — receipt: Operator ruling: HIMMEL-9602 (High bug, To Do, no fixVersion, slow fleet page) is added from backlog to v1.1.3 under O-v1.1.3-0349 (decision 847). The record names HIMMEL-9602 with op add, backlog to v1.1.3, so it covers this request exactly. The emergency record is not needed. R-v1.1.3-3200 was op none, so this supersedes nothing.
Authority: operator O-v1.1.3-0349. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-08T07:48:07.627+0100

WORKER N6135 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress

### Yotam Leopold — 2026-11-08T19:11:09.217+0100

PR #4997 (yotamleo-org/Himmel) merged @ d15d9f1353e5d53d828ddbeece3a99336b1e7ed3 as a partial merge; the ticket is not complete. Remaining: the live curl timing of the running UI's fleet endpoint, before vs after, is an open operator DoD item. The ticket stays open for it (completes-ticket: no).; Polish suggestion on test-quota-no-hang.sh from the merge-forward panel round (a file from main, not this PR's): deferred → HIMMEL-9479
