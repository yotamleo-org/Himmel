---
key: "HIMMEL-9493"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["operator-directed","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T04:00:30.346+0100"
updated: "2026-11-09T18:09:08.071+0100"
resolution: "Done"
resolved: "2026-11-09T18:08:40.727+0100"
sector: "Fleet orchestration"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9735"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9493.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9493: Fleet orchestration: a parked ticket counts as handled only when something owns it

## Description

Impact
A ticket with a one-line promise beside it stops counting as idle work, whether or not anything happened, and the fleet can look fully handled while it stands still. The waiter also pads a short pool with later-version work, which the operator has ruled out: a version is the commitment. Chiefs then report "dispatchable" numbers that mean different things in different places.
What
Three findings from the standstill audit, pass 3, in the waiter and tick. The first two were read at source by the chief; none has been judged.
1. scripts/handover/chief-kit/tick.sh:545-568 counts any well-formed slice, close or question line with a target as handled, with no check that a worker launched, a close happened or a question was asked.
2. scripts/handover/chief-kit/chief-wait.sh:992-1028 runs a second pass without the version limit when the pool is short, and offers those rows.
3. The waiter's count of dispatchable work leaves out RESUME and DESIGN rows on its all-dispositioned branch (chief-wait.sh:931-935), so "dispatchable=0" can sit beside 20 RESUME rows.
Why
Operator decisions 527 and 746 make the version the boundary, and decision 760 wants as much good work launched as possible. Pass 3 warns against F6 until the work model is right, and against failing the tick on free text.
Plan
1. A pool line needs an owner and an observable end: a live worker, a PR, a decision id or a real ask record. Without one it stays visible as unhandled. Report invalid lines locally and never fail the tick for them.
2. Remove the later-version second pass for a declared release, and name the rows left in the version instead.
3. Use one meaning of dispatchable in the waiter and the tick, RESUME rows included, and print the rows left out with their reason.
DoD
- A pool line with a free-text promise and no owner counts as unhandled, and the tick still prints.
- A short pool in a declared release offers no later-version row.
- A pool holding only RESUME rows reads above zero on both branches.
Agent detail
Files: scripts/handover/chief-kit/tick.sh, scripts/handover/chief-kit/chief-wait.sh, their test suites, and docs/handover/chief-sections/waiter.md. Starts after PR 4878, which holds tick.sh, and after HIMMEL-9491, whose counts this reads. Not in scope: F6's target. Check the line numbers against main first.
Proof
RED then GREEN rows, one per DoD line, in scripts/handover/chief-kit/test-tick-fields.sh and the chief-wait suite, plus the live pool's before and after counts pasted in the PR.

## Comments

### Yotam Leopold — 2026-11-07T04:26:10.493+0100

[release-ruling R-v1.1.3-3099] RULING R-v1.1.3-3099 Q-v1.1.3-3200 INTAKE HIMMEL-9493 none backlog→backlog BACKLOG backlog sector=Fleet orchestration — defer:proposed for frozen v1.1.3 with no evidence, no chain and no operator record: RM ruling with no membership change: the request to place HIMMEL-9493 in v1.1.3 is refused for now. It is a Medium bug in To Do with no fixVersion and no blockers. The request gives only the ticket's goal, and the evidence is empty: it names no failure, blocked flow, causing PR or version member that needs the ticket. The operator-directed and proposed-v1.1.3 labels place nothing, because no O- record names this key. A Medium bug with no red main run or merged-PR regression does not meet O-v1.1.3-emergency, and the O-v1.1.3-0067 stop on new v1.1.3 work still applies. The chief has two routes: (1) re-request with the flow this breaks or the version member it blocks; (2) bring an O- record naming HIMMEL-9493 with its placement. Op none: nothing is written to Jira, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-08T05:09:01.785+0100

[release-ruling R-v1.1.3-3238] RULING R-v1.1.3-3238 Q-v1.1.3-3341 INTAKE HIMMEL-9493 add backlog→v1.1.3 ADMIT current sector=Fleet orchestration — receipt: Operator ruling: HIMMEL-9493 (Medium bug, To Do, no fixVersion, the parked-ticket-owner bug) is added from backlog to v1.1.3 under O-v1.1.3-0349 (decision 847). The record names HIMMEL-9493 with op add, backlog to v1.1.3, so it covers this request exactly. R-v1.1.3-3099 was op none, so this supersedes nothing.
Authority: operator O-v1.1.3-0349. Audit copy; the release ledger is the record.
