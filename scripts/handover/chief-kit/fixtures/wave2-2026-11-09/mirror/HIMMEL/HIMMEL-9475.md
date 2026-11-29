---
key: "HIMMEL-9475"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["operator-directed","phase:last-step","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T01:55:28.098+0100"
updated: "2026-11-14T05:12:17.221+0100"
resolution: "Done"
resolved: "2026-11-14T05:12:16.473+0100"
sector: "Fleet orchestration"
links:
  blocks: []
  blocked_by: []
  relates: []
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9475.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9475: Fleet orchestration: a worker waiting on an outside event closes, and code wakes the chief

## Description

Impact
A worker held on an outside event keeps a window open for hours. N4970 sat about 7 hours on outside PR 4761 and paid a full-context turn for every chief handover and every 50-minute wait, with nothing to do. Any held worker costs the same.
What
No worker window stays open waiting on an outside event. It closes with what it owes written down, and code wakes the chief when the event happens.
Why
Operator, 2026-11-07, decision 745: "no no don't ever have an idealing window, have it as a background loop or some pure code wake." On the second drift a rule becomes a gate, so this is code and not prose.
Plan
1. Add a watch row to the chief's fleet manifest or a sibling file: a PR number plus the head, comment and review counts last seen.
2. chief-wait.sh polls those rows over REST and wakes with WAKE pr-watch <pr>. A successor inherits the rows, so nothing needs re-arming.
3. The tick flags a worker whose last marker is a hold on an outside event and which has been idle past a limit, naming the close-and-watch command.
4. Teach the worker preface and the chief's brief template that a hold is not a state a worker stays in.
DoD
- A suite row shows a watch row waking once on a new head and staying silent with no change, with a RED control.
- A suite row shows a successor's waiter picking the row up with no re-arm.
- A suite row shows the tick flagging an idle held worker and not a busy one.
- Polling spends no GraphQL points and no model turn.
Proof
The suite rows shown failing at the base and passing at the head, then one real wake on an outside PR on the station.
Agent detail
Stopgap running now: a scratchpad script of chief TR, watch-pr-4761.sh, a background Bash that dies with the chief and at 2 h. Files: scripts/handover/chief-kit/chief-wait.sh, fleet-manifest.sh, tick.sh, docs/handover/worker-preface.md, docs/handover/worker-brief-template.md, docs/handover/chief-sections/waiter.md. GraphQL is already near budget per HIMMEL-9438, so use REST. Check the open holds on those files before starting.

## Comments

### Yotam Leopold — 2026-11-07T02:27:17.839+0100

[release-ruling R-v1.1.3-3078] RULING R-v1.1.3-3078 Q-v1.1.3-3179 INTAKE HIMMEL-9475 none backlog→backlog BACKLOG backlog sector=Fleet orchestration — defer:proposed for frozen v1.1.3 with no evidence, no chain and no operator record: RM ruling with no membership change: the request to place HIMMEL-9475 in v1.1.3 is refused for now. It is a Medium task in To Do with no fixVersion and no blockers. The request gives only the ticket's goal, that a worker waiting on an outside event closes and code wakes the chief. The evidence is empty: it names no incident, blocked flow, causing PR or version member that needs the ticket. The operator-directed and proposed-v1.1.3 labels place nothing, because no O- record names this key. A Medium task with no red main run or merged-PR regression does not meet O-v1.1.3-emergency. The operator stopped new v1.1.3 work unless named (O-v1.1.3-0067). This follows R-v1.1.3-3049 and R-v1.1.3-3050. The chief has two routes: (1) re-request with the flow this breaks or the version member it blocks; (2) bring an O- record naming HIMMEL-9475 with its placement. Op none: nothing is written to Jira, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-08T05:08:54.459+0100

[release-ruling R-v1.1.3-3236] RULING R-v1.1.3-3236 Q-v1.1.3-3339 INTAKE HIMMEL-9475 add backlog→v1.1.3 ADMIT current sector=Fleet orchestration — receipt: Operator ruling: HIMMEL-9475 (Medium task, To Do, no fixVersion) is added from backlog to v1.1.3 under O-v1.1.3-0349 (decision 847). The record names HIMMEL-9475 with op add, backlog to v1.1.3, so it covers this request exactly. R-v1.1.3-3078 was op none, so this supersedes nothing.
Authority: operator O-v1.1.3-0349. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-08T20:41:29.733+0100

WORKER N6187 (wrapped)
PRs: none
Jira status: In Progress
last move: To Do -> In Progress

### Yotam Leopold — 2026-11-09T00:09:50.363+0100

PR #5027 (yotamleo-org/Himmel) merged @ d2bb070fbf70b1efa40c72f24e26d6edb584b65f as a partial merge; the ticket is not complete. Remaining: one real wake on an outside PR on the station (the ticket's last proof line), the chief's step after merge; it stays on HIMMEL-9475.
