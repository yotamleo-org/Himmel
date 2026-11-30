---
key: "HIMMEL-9629"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["phase:sliced","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-08T04:54:08.994+0100"
updated: "2026-11-14T11:15:33.275+0100"
resolution: "Done"
resolved: "2026-11-11T02:35:35.648+0100"
sector: "Cost & efficiency"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9609","relates to HIMMEL-9741"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9629.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9629: Cost & efficiency: workers stop only running tasks and Tool health ignores no-op stops

## Description

Impact
Workers waste about 38 calls a week stopping background tasks that have already ended. Each one shows on the Tool health page as a TaskStop failure, which makes the tool look broken when it is not.
What
The worker wrap step stops only tasks that are still running, and the page does not count "no task found / not running" as a TaskStop failure.
Why
Follow-up of HIMMEL-9609 (specs/audits/VE-tool-health-bus-2026-11-08.md, finding F7). 7-day rollup at 11-08: TaskStop 37 errors in 1,065 calls, 0 recovered. Transcript texts: "No task found with ID" and "Task ... is not running (status: completed)". The worker preface says "TaskStop EVERY background task" at HALT/WRAP, and wrap-subtree-check.sh already finds the live ones.
Plan
1. scripts/handover/wrap-subtree-check.sh prints the background tasks still running, and the preface's wrap line points to that list instead of "every".
2. In worker-digest.ts, a TaskStop error whose text is "not running" or "No task found" is filed as a no-op, not error/TaskStop.
3. RED row in test-worker-digest.sh for step 2.
DoD
- The RED row fails before and passes after.
- A 7-day rerun shows TaskStop failures under 5.
Proof
- RED: the new scripts/eval/worker-digest/test-worker-digest.sh row (a TaskStop error "not running" or "No task found" is filed as a no-op) fails on main, where it is counted as error/TaskStop.
- GREEN: it passes after the change.
Agent detail
Files: scripts/eval/worker-digest/worker-digest.ts, scripts/eval/worker-digest/test-worker-digest.sh, docs/handover/ worker preface source (the file chief-kit/headed-arm-worker.sh --profile appends), scripts/handover/wrap-subtree-check.sh.

## Comments

### Yotam Leopold — 2026-11-08T05:09:49.773+0100

[release-ruling R-v1.1.3-3253] RULING R-v1.1.3-3253 Q-v1.1.3-3356 INTAKE HIMMEL-9629 none backlog→backlog BACKLOG backlog sector=Cost & efficiency — defer:operator record places the key in v1.1.3, not v1.1.4: RM ruling, no membership change. The request to place HIMMEL-9629 (Medium task, follow-up of v1.1.3 member HIMMEL-9609) in v1.1.4 is refused. O-v1.1.3-0350 (decision 840) names HIMMEL-9629 with op add from backlog to v1.1.3. The chief should re-request an add to v1.1.3 citing that record. Op none, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-08T05:23:39.572+0100

[release-ruling R-v1.1.3-3264] RULING R-v1.1.3-3264 Q-v1.1.3-3368 INTAKE HIMMEL-9629 add backlog→v1.1.3 ADMIT current sector=Cost & efficiency — receipt: Operator ruling: HIMMEL-9629 (Medium task, To Do, no fixVersion; 37 no-op TaskStop errors counted, audit F7) is added from backlog to v1.1.3 under O-v1.1.3-0350 (decision 840). That record names HIMMEL-9629 with op add, backlog to v1.1.3, so it covers this request exactly. This is the re-request R-v1.1.3-3253 asked for. That ruling was op none, and the key is in no baseline, so this supersedes nothing.
Authority: operator O-v1.1.3-0350. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-08T08:23:35.689+0100

PR #4980 merged to main as f99d2b9b8443feba600253267ce77cf507bfea3f (also covers HIMMEL-9623, HIMMEL-9624 and the script half of HIMMEL-9629). This ticket stays open: the 7-day rerun definition-of-done check is owed. HIMMEL-9629 also waits for the worker-preface "TaskStop EVERY" line, which is not in this PR.

### Yotam Leopold — 2026-11-08T19:00:07.210+0100

WORKER N5677 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress

### Yotam Leopold — 2026-11-08T19:01:51.938+0100

The script half of this ticket shipped in PR 4980 (f99d2b9b8): worker-digest.ts files a TaskStop error saying "is not running" or "No task found" as a no-op (oknoopstop) with a control row in test-worker-digest.sh, and wrap-subtree-check.sh prints the background tasks still running. Both suites pass on main at 0d0fed0cf.
Still open: the worker-preface wrap line (docs/handover/worker-preface.md, held by PR 4992; file it after that merges) and the 7-day rerun check that TaskStop failures are under 5.
