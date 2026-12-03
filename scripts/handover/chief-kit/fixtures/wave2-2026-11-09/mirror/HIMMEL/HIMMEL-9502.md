---
key: "HIMMEL-9502"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["phase:sliced","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T04:36:39.449+0100"
updated: "2026-11-14T11:15:20.159+0100"
resolution: "Done"
resolved: "2026-11-09T21:46:13.747+0100"
sector: "Cost & efficiency"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9352","relates to HIMMEL-9649"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9502.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9502: Cost & efficiency: a chief that skips its direction companions is caught

## Description

Impact
A chief who skips the first-turn read of the direction companion files, or a successor whose companion files are damaged, can act on one-line readings alone. The size margin of the successor doc under its 48,000 B bound is also thin.
What
Six residuals from the trust judge's review of PR 4878 (HIMMEL-9352), none blocking that PR:
- a. A chief that skips the companion read has no gate (no check, only the instruction in ACTION ZERO).
- b. A companion emptied in place is accepted. A missing one disables the compression with a warning and no repair procedure.
- c. Deleting the Full original text pointer line gets no refusal from chief.sh next.
- d. The index grows about 100 B per ruling against a margin of under 1 KB, so the goal may lapse within a succession or two (option B: the chief consolidates the direction).
- e. docs/handover/chief-sections/successor-start.md line 35 (LIVE restates the first lines of the direction) now restates pointer boilerplate.
- f. A cross-bucket chief.sh next exits 2 and leaves an unresolved pointer.
Why
Source: judge verdicts TS-j4878-1 and TT-j4878-1 on PR 4878 (HIMMEL-9352). That PR fixes the Read errors. Its definition of done differs from this ticket's, which covers gates and repair for the companion files and the size margin.
Plan
- File one change per residual, or group them by file. Start with a, b and c in chief.sh and tick.sh.
- Decide d with the operator: consolidate the direction (option B), or raise the bound with a measured token count.
DoD
- A test fails when a successor doc lacks a readable pointer, or names an empty or missing companion, and next says how to repair it.
- A gate or tick flag reports a chief that did not read the companions in its first turn, or the item is ruled out with the reason written in this ticket.
- The successor doc of the live direction has a measured margin of at least 5 percent under its bound, or the bound is changed with a measured token count.
- successor-start.md line 35 matches what next carries.
Proof
- bash scripts/handover/chief/test-chief.sh. New rows fail on origin/main and pass at the PR head:
  - a successor doc with the Full original text pointer line deleted makes chief.sh next refuse;   - a companion emptied in place is refused;   - a missing companion is refused with a printed repair line, not just a warning.
- bash scripts/handover/chief-kit/test-tick.sh. A new row fails on main and passes at the head: a chief doc whose first-turn transcript fixture never reads the named companions gets the tick flag.
- bash scripts/handover/chief-kit/test-chief-doc-one-read.sh stays green.
- The PR body carries the RED then GREEN line per row. Residual d stays in Remaining as an operator decision.
Agent detail
Judge verdict files: verdicts/TS-j4878-1/judge.md and verdicts/TT-j4878-1/judge.md in the handover bucket. Relevant code: compress_direction in scripts/handover/chief/chief.sh; ACTION doc-over-read-limit in scripts/handover/chief-kit/tick.sh.

## Comments

### Yotam Leopold — 2026-11-07T05:05:49.745+0100

[release-ruling R-v1.1.3-3108] RULING R-v1.1.3-3108 Q-v1.1.3-3209 INTAKE HIMMEL-9502 none backlog→backlog BACKLOG backlog sector=Cost & efficiency — defer:follow-up of a v1.1.3 parent with no shown need, no v1.1.4 tie and no operator record: RM ruling with no membership change: the request to place HIMMEL-9502 in v1.1.4 is refused. It is a Medium task in To Do with no fixVersion and no blockers, labelled residual and standalone. Its only stated tie is that it follows up HIMMEL-9352, which the evidence reports as IN CI and which O-v1.1.3-0273 places in v1.1.3. The chain therefore runs to v1.1.3 or to the backlog, not to v1.1.4, and a frozen v1.1.3 is no reason to send a follow-up of its own member to the next version. The evidence claims no remainder and shows no blocks link. No O- record names HIMMEL-9502. A Medium task with no red main run or merged-PR regression does not meet O-v1.1.3-emergency. The operator wants v1.1.3 finished before v1.1.4 work starts (O-v1.1.3-0101, O-v1.1.3-0204), and decision 632 keeps follow-ups in the backlog unless they block a bucket ticket or are critical, a regression or a broken flow (O-v1.1.3-0268). This follows R-v1.1.3-3087, and the ticket stays versionless. The chief has two routes: (1) re-request an add to v1.1.3 on ground chain:HIMMEL-9352, showing that the parent cannot close without this ticket; (2) bring an O- record naming HIMMEL-9502 with its placement. Op none: nothing is written to Jira, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-07T05:31:56.463+0100

[release-ruling R-v1.1.3-3122] RULING R-v1.1.3-3122 Q-v1.1.3-3223 INTAKE HIMMEL-9502 add backlog→v1.1.3 ADMIT current sector=Cost & efficiency — chain:HIMMEL-9352: RM ruling: HIMMEL-9502 is added from backlog to v1.1.3. This is the route R-v1.1.3-3108 offered: a re-request to v1.1.3 on chain HIMMEL-9352, which O-v1.1.3-0273 places in v1.1.3. The request now states the need: trust judge TV-j4878-2 says the 790 B margin of the chief doc lasts about two successions and asks that the residuals be current, and PR 4878 cannot hold the fix. That is a dated limit on a current member's flow, which meets decision 632's exception for a follow-up that blocks a bucket ticket or a broken flow (O-v1.1.3-0268). The operator's standing word is that a blocker of a version item is fixed in the current version (O-v1.1.3-0102). These reasons take the ticket past the older O-v1.1.3-0067 stop for this key only. It is a Medium task in To Do with no fixVersion and no blockers. Limit of the evidence: the evidence is empty, the judge's finding and the PR limit rest on the request, and no blocks link is shown. No O- record names this key, so authority is rm. If the verdict does not require this fix, the chief can request a REVERSION with that evidence. R-v1.1.3-3108 was op none and placed nothing, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-07T06:06:19.657+0100

More residuals from the trust judges of PR 4878 (HIMMEL-9352), none blocking that PR, folded into this ticket:
- tick.sh ACTION doc-over-read-limit says to move Results to history; a Results bullet that is not recorded (verbatim) can then escape chief.sh next exit 6. No live doc has such a bullet (TU, TW, TX: 0).
- test-chief-doc-one-read.sh: the check that a line directly under a ruling is not an index line of its own is unreachable at one place (the loop continues on every source line before it); only the prefix check and the fixture row catch it.
- test-chief-doc-one-read.sh: the BINDING-relabel check has no mutation row; removing it leaves the suite green.
- chief.sh compress_direction: a head with a nested parenthesis fails the HEAD pattern, so such a ruling becomes an index line with no reading and its numbers would go unlisted (none live).
- chief.sh compress_direction: a raw ruling whose head has a colon before its parenthesis reads as already shortened, so its lines directly under it are cut separately and it skips the companions (no live line has this shape).
- Margin: with this PR's template the real margin under the 48,000 B bound is about 670 B and lasts one or two successions (index growth is one-way); the tick flag then fires and its remedy cannot shrink the direction. The fix is the chief consolidating the direction (option B) or a measured change of the bound.
- test-tick.sh rows 532-533 leave the denials log unpinned, so the --workers-from vs --workers row can fail on the live log.

### Yotam Leopold — 2026-11-07T16:00:03.924+0100

WORKER N5297 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress

### Yotam Leopold — 2026-11-07T19:54:09.681+0100

PR #4925 (yotamleo-org/Himmel) merged @ 40b8054a1262a70fa1a8f3b0b7d53ea9116cc900 as a partial merge; the ticket is not complete. Remaining: residual d (the size margin, an operator decision) and residual f (a cross-bucket next) stay open on HIMMEL-9502.

### Yotam Leopold — 2026-11-08T09:28:40.018+0100

PR #4987 (yotamleo-org/Himmel) merged @ 6af8f41becd5421a4d706c53f09c71a292b62afc as a partial merge; the ticket is not complete. Remaining: residual f (a cross-bucket chief.sh next) stays open on HIMMEL-9502; the tick doc bound and the direction index budget go to HIMMEL-9649.

### Yotam Leopold — 2026-11-08T18:18:54.196+0100

PR #5005 (yotamleo-org/Himmel) merged @ c1e325c43cb62df4c9df8eba59d47d9023888150 as a partial merge; the ticket is not complete. Remaining: residual d (the size margin, HIMMEL-9649) stays open. A cross-bucket next copies the direction companions only: it does not copy the files a decisions: line names (chief-decisions-.md, console-decisions-.md, written by spill_decisions, chief.sh:1956ff) or the verbatim-decision-* files, so those references do not resolve in a new bucket. That stays on HIMMEL-9502 (completes-ticket: no).
