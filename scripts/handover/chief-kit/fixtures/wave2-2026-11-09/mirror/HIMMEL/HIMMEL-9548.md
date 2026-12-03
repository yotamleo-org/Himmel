---
key: "HIMMEL-9548"
type: "Task"
status: "In Progress"
statusCategory: "In Progress"
priority: "High"
labels: ["core","phase:sliced","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T16:53:51.635+0100"
updated: "2026-11-14T11:15:24.570+0100"
resolution: "Done"
resolved: "2026-11-09T14:20:30.857+0100"
sector: "Ship loop"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9416","relates to HIMMEL-9666"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9548.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9548: Ship loop: the merge check reads its PR on a busy station

## Description

Impact
Internal: the chief's merge check reports a healthy PR as failing when several checks run at once on a busy station, so a merge waits for a re-run.
What
ready-check.sh's GitHub reads (PR snapshot, checks, threads, commits) survive a slow answer on a loaded station instead of failing items 1 to 6 as unreadable.
Why
Seen 11-07 by the UN chief: three ready-checks started together at load about 8 (PRs 4917, 4918, 4919) and items 1, 2, 3, 5, 6 and 16 failed with "cannot read" while GitHub quota was ample (graphql 4698, core 4391). Run alone later, the same PRs passed. Item 19's read was fixed by HIMMEL-9416; the other gh reads keep their short bound.
Plan
1. Measure each gh read's time in ready-check.sh at load and find which bound cuts it.
2. Retry a timed-out read once with a longer bound, or share one PR snapshot read across items 1 to 6.
3. A suite row with a slow gh shim: the read passes inside the new bound; a shim that never answers still FAILs.
DoD
- Three ready-checks run in parallel at load 8 or more all read their PR (no "cannot read").
- The ready-check suite has RED-then-GREEN rows for a slow gh answer and keeps the never-answers FAIL.
Proof
New rows in scripts/handover/chief-kit/test-ready-check.sh, using the gh stub's existing STUB_GH_STALL delay: a stub that answers later than today's short bound but inside the new one gives items 1 to 6 a PASS instead of cannot read, RED on main and GREEN after; and the control row, a stub that never answers, still FAILs. bash scripts/handover/chief-kit/test-ready-check.sh runs with counts pasted. The station measure: /proc/loadavg pasted at 8 or more, then three bash scripts/handover/chief-kit/ready-check.sh <pr> runs started together on three open PRs, each printing its item 1 to 6 rows with no cannot read in any of the three outputs (all pasted).
Agent detail
Files: scripts/handover/chief-kit/ready-check.sh (trust path, trust-reviewed GO) and scripts/handover/chief-kit/test-ready-check.sh. Prior: HIMMEL-9416 (item 19 read), PR 4834.

## Comments

### Yotam Leopold — 2026-11-07T17:17:16.368+0100

[release-ruling R-v1.1.3-3164] RULING R-v1.1.3-3164 Q-v1.1.3-3265 INTAKE HIMMEL-9548 none backlog→backlog BACKLOG backlog sector=Ship loop — defer:proposed for frozen v1.1.3 with no evidence, no chain and no operator record: RM ruling with no membership change. The request to place HIMMEL-9548 in v1.1.3 is refused for now, and the ticket stays in the backlog. HIMMEL-9548 is a High task in To Do with no fixVersion and no blockers. Its labels are core, proposed-v1.1.3, residual and standalone. The request gives only the ticket's goal: the merge check reads its PR on a busy station. The evidence is empty. It names no failed merge check, no run, no causing PR, no blocked flow and no version member that needs the ticket. It claims no remainder of a v1.1.3 parent. High priority is not the Highest or Blocker that O-v1.1.3-emergency requires, and no red main run or regression of a merged PR is shown. No O- record names HIMMEL-9548, and the proposed-v1.1.3 and core labels place nothing. The O-v1.1.3-0067 stop on new v1.1.3 work still applies. Decision 632 keeps follow-ups in the backlog unless they block a bucket ticket or are critical, a regression or a broken flow (O-v1.1.3-0268). This follows R-v1.1.3-3139, R-v1.1.3-3148 and R-v1.1.3-3152. The chief has two routes: (1) re-request with the merge check that failed to read its PR, as R-v1.1.3-3155 did for HIMMEL-9544, naming the PRs of v1.1.3 members it held; (2) bring an O- record naming HIMMEL-9548 with its placement. The op is none, so nothing is written to Jira and this ruling supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-08T05:09:20.042+0100

[release-ruling R-v1.1.3-3243] RULING R-v1.1.3-3243 Q-v1.1.3-3346 INTAKE HIMMEL-9548 add backlog→v1.1.3 ADMIT current sector=Ship loop — receipt: Operator ruling: HIMMEL-9548 (High task, To Do, no fixVersion, core) is added from backlog to v1.1.3 under O-v1.1.3-0349 (decision 847). The record names HIMMEL-9548 with op add, backlog to v1.1.3, so it covers this request exactly. R-v1.1.3-3164 was op none, so this supersedes nothing.
Authority: operator O-v1.1.3-0349. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-08T14:52:49.339+0100

WORKER N5617 (idle)
PRs: #5070@540fb5b36
Jira status: IN CI
last move: In Progress -> IN CI

### Yotam Leopold — 2026-11-08T20:06:03.568+0100

Station proof (DoD 6) at build head 9fce7202d5d1779b903c2b8ceb5f6d0a425f1d3e, branch fix/himmel-9548-snapshot-lock-wait (PR to follow).
Load. Reached 8 or more: /proc/loadavg 8.92 8.10 11.52 when the runs started (one bounded busy loop topped it up from 6.58), and 13.46 9.26 11.74 after them. All loops dead at exit.
Three ready-checks started together from the build worktree on three open same-repo internal PRs (5022, 5021, 5020). Each printed items 1, 2, 3, 5 and 6 (ITEMS 5/5 each, verdict line READY-CHECK FAIL, rc 1 each, none cut off or erroring):
| PR | 1 | 2 | 3 | 5 | 6 | |---|---|---|---|---|---| | 5022 | FAIL mergeStateStatus=BLOCKED | FAIL CI in progress | PASS | PASS | PASS | | 5021 | FAIL mergeStateStatus | FAIL lint in progress | PASS | PASS | PASS | | 5020 | FAIL mergeStateStatus | PASS 49/49 | FAIL 3 unresolved threads | PASS | PASS |
Every FAIL above is the PR's real state, not an unreadable snapshot. grep -c -E 'cannot read|PR snapshot unreadable' over the three outputs: 0, 0, 0. The only line with the word unreadable in any output is item 12's anchor line ("origin is unreadable"), which this fix does not touch and DoD 6 does not judge.
Shared-mode driver, same worktree: 3 of 3 rc=0 (PR 5022 3379 ms, 5021 6531 ms, 5020 10048 ms wall, each 38 to 57 KB). One lock, serialised in turn; the waiters read their PR instead of exiting at 0 ms.
A first attempt hit the shared GitHub core quota (0 of 5000 left): every run printed ITEMS 0/5 with rc 2, so the proof script refused it as vacuous; it was rerun after the quota reset.

### Yotam Leopold — 2026-11-08T21:21:45.885+0100

PR #5025 (yotamleo-org/Himmel) merged @ 03e3a00e474b0a835e1365d7c45d30f89d1b77d4 as a partial merge; the ticket is not complete. Remaining: surfacing the snapshot's stderr reason in ready-check output (HIMMEL-8242 item 3) and a shorter lock wait on item 1's UNKNOWN re-reads (a ready-check.sh edit, held by other legs); this PR is the lib-side fix only.

### Yotam Leopold — 2026-11-08T21:22:06.422+0100

Merged PR 5025 (squash) as 93f5e26871b5d686edfbe49ce236fafc9cb6db9b: the PR snapshot waits for a held lock up to GHPRSNAPSHOTLOCKWAIT (default 30 s) and then fails closed, never stealing. Station proof (three ready-checks together at load 8.92 to 13.46, 0 cannot-read, shared driver 3 of 3 rc 0) is in the comment above. The ticket stays In Progress (completes-ticket: no); what remains is HIMMEL-8242 item 3 (surface the snapshot's stderr reason in ready-check) and a shorter wait on item 1's UNKNOWN re-reads.
