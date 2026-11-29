---
key: "HIMMEL-9560"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["core","operator-directed","phase:sliced","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T21:28:58.191+0100"
updated: "2026-11-21T17:49:51.002+0100"
resolution: "Done"
resolved: "2026-11-21T17:49:50.333+0100"
sector: "Fleet orchestration"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-10561"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9560.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9560: Fleet orchestration: an open PR or a shared file never holds a dispatch, and every resolved conflict is recorded

## Description

Impact
Internal: tickets wait for days behind a PR that touches the same file, including outside contributors' PRs we do not control, so the fleet runs a handful of workers while dozens of tickets sit idle.
What
Remove the file-collision hold from dispatch: an open PR or a shared file never holds a ticket. Workers merge forward on conflict, and every conflict they resolve is recorded so we can review whether dropping the holds causes harm.
Why
Operator 11-07 UU, decisions 796 and 801: "we shouldn't fear merge conflicts ... this is making us have more harm and good and we should consider removing them" and "when we solved conflicts mention it so we can actually revisit and understand if there is an issue there".
Plan
1. next-dispatchable stops dropping a key for collision or RESUME-HELD by an open PR or listed ticket; it prints the overlap as information only.
2. gen-briefs writes a "merge forward if <PR> lands first" line for each overlap into the brief.
3. A worker that resolves a merge conflict writes a Conflicts resolved: section in its PR body (files, the other PR, one line on the choice) and a Results bullet; merge-on-green appends one row per resolved conflict to a conflicts ledger in the bucket.
4. A weekly line in the chief's standards duty: conflicts resolved, and any that later caused a revert or a red main.
DoD
- A next-dispatchable suite row: a key whose Writes overlap an open outside PR is dispatchable, and the overlap is printed.
- A merge-on-green suite row: a PR body with a Conflicts resolved: section appends a ledger row; one without appends none.
- The worker brief template carries the conflict-reporting duty.
Agent detail
Files: scripts/handover/chief-kit/next-dispatchable.sh, scripts/handover/chief-kit/gen-briefs.py, docs/handover/worker-brief-template.md, scripts/handover/merge-on-green.sh, their suites. Related: HIMMEL-9491 (false serialization). Trust paths: merge-on-green.sh needs an adversarial judge.
Proof
Suite rows, each RED on main and GREEN at the head: a next-dispatchable row where a key whose Writes overlap an open outside PR is dispatchable and the overlap is printed as information; a merge-on-green row where a PR body with a 'Conflicts resolved:' section appends one ledger row and a body without it appends none; a test-gen-briefs row where each overlap writes the 'merge forward if <PR> lands first' line into the brief. The diff to docs/handover/worker-brief-template.md carrying the conflict-reporting duty. merge-on-green.sh is a trust path: the adversarial judge's verdict id is pasted too.

## Comments

### Yotam Leopold — 2026-11-07T22:43:14.517+0100

WORKER ? (unknown)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress

### Yotam Leopold — 2026-11-08T03:34:34.536+0100

PR #4955 (yotamleo-org/Himmel) merged @ f25af2444ee7b2f617a63b8507de5a7f1ddc8da3 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9560 slices S2, S3, S8, S9 stay with other workers.

### Yotam Leopold — 2026-11-08T13:22:57.515+0100

Chief VO, 2026-11-08: one README follow-on folds into this ticket.
PR 5007 (HIMMEL-9264, merged as e84fb59ee) added code-only and doc strata to the RAG eval: scores-by-slice.tsv rows per stratum, and the ledger keys <arm>.code.n, <arm>.code.hit@k, <arm>.doc.n, <arm>.doc.hit@k (plus file_hit in answer-ab). They are documented only in the PR 5007 body, because this ticket holds scripts/eval/README.md.
When this ticket's README edit lands (PR 5001), the README must also document those stratum rows and keys next to the split metrics. It must say two things: the held-out slice differs in make-up, so a gap between held-out and in-sample scores is not proof of generalisation; and qmd's code-only rows measure what the collection covers, not retrieval quality.

### Yotam Leopold — 2026-11-08T20:10:18.156+0100

PR #5001 (yotamleo-org/Himmel) merged @ 0b4d99e064ebcf8b5314a27c3dac57c4ff079d39 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9560 slices S4 (merge-on-green writer), S5 (ready-check item 20), S6 (weekly line), S8 (off survives) and S9 (delta class), plus any other open slice; each ships in its own PR.

### Yotam Leopold — 2026-11-09T00:07:51.791+0100

PR #5035 (yotamleo-org/Himmel) merged @ 7d0a480bf8a5c5b266344d4c960dafabdb9312f8 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9560 slices S0, S2, S4, S5, S6, S7a, S7b and S9, each in its own PR.

### Yotam Leopold — 2026-11-09T00:08:13.517+0100

Slice S8 merged: PR #5035, merge commit 6cd7a7bd63717bb1e9ef2ce99458858fa948b25c. With the file-hold barrier OFF, a launch whose brief names a bucket file another live worker holds is still refused, and a repo file another worker holds no longer blocks. This does not complete the ticket; the other slices (S0, S2, S4, S5, S6, S7a, S7b, S9) stay with their own workers.
