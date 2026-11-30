---
key: "HIMMEL-9686"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["core","operator-directed","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-09T00:38:14.959+0100"
updated: "2026-11-14T12:55:03.511+0100"
resolution: "Done"
resolved: "2026-11-14T12:55:02.824+0100"
sector: "Planning & tracking"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9889","relates to HIMMEL-9876"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9686.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9686: Every In Progress ticket shows its phase and a ticket with no worker is flagged stale

## Description

Impact
On the v1.1.3 board, 63 tickets read In Progress. Some are being split into slices, some are in spec rounds, some only need a last proof, and some have nobody on them. The operator cannot tell which, and a ticket nobody is working on looks the same as one being built.
What
Each In Progress ticket carries one phase label (phase:design, phase:sliced, phase:last-step) set automatically by the flow, and an In Progress ticket with no live worker is flagged STALE on the tick and the tracker.
Why
Operator decision 862 (11-09, VZ console): "tag, and also i want to see that each ticket has a worker, in progress that isn't being worked on is a stale item." The chief's hand audit (specs/audits/VZ-inprogress-63-2026-11-09.md) found 22 sliced, 12 in design, 20 waiting on a last step, 5 done but not closed and 1 stale; hand tagging would drift the same way the status did.
Plan
1. Define the three phase labels and the rule for each in one place the flow reads (the Jira plugin's label set).
2. Set phase:design when a design (writer or critic) worker launches for a ticket (gen-briefs or the launcher); set phase:sliced when merge-on-green merges a partial PR with a Remaining line; set phase:last-step when the last code slice merges with a proof still owed; clear the label on Done.
3. Add a STALE check: an In Progress v1.1.3 ticket with no live worker session and no named wake is listed on the tick line and on the roadmap tracker.
4. Show the phase and STALE marks on the roadmap tracker In Progress list.
5. Backfill the labels once from the audit report.
DoD
- A test per transition shows the label set (design launch, partial merge, last slice) and cleared on Done.
- A tick test shows an In Progress ticket with no live worker reported as STALE, and one with a live worker not reported.
- The roadmap tracker renders the phase and STALE marks (a render test row).
- After the backfill, the mirror shows a phase label on every In Progress v1.1.3 ticket.
Proof
Test rows for each transition and the STALE check at the PR head, a tracker render showing the marks, and a mirror count of In Progress v1.1.3 tickets with and without a phase label after the backfill.
Agent detail
Likely files: scripts/handover/chief-kit/gen-briefs.py or headed-arm-worker.sh (design label), scripts/cr/merge-on-green.sh (partial-merge label), scripts/handover/chief-kit/tick.sh (STALE line), the tracker renderer, the Jira plugin label handling. Core and trust paths: needs a short spec first (minerva), then a build.

## Comments
