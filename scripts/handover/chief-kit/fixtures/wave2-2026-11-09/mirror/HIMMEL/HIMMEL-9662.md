---
key: "HIMMEL-9662"
type: "Bug"
status: "In Progress"
statusCategory: "In Progress"
priority: "High"
labels: ["over-cap","phase:last-step","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-08T12:39:08.058+0100"
updated: "2026-11-14T11:15:39.802+0100"
resolution: "Done"
resolved: "2026-11-11T01:50:21.849+0100"
sector: "Fleet orchestration"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9648"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9662.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9662: Fleet orchestration: a worker that hands off an open PR has its window closed

## Description

Impact
When a worker wraps with its PR still open (the chief told it to hand off and wait on an outside event), its window stays open and idle. The chief cannot close it, so idle windows pile up against decision 745 ("never an idle window"). On 11-08 seven windows were in this state: N5273, N5280, N5290, N5294, N5296, N5324 and N5326.
What
Let close-wrapped-worker close a WRAPPED worker whose RESUME successor doc exists but has not launched, when that worker's own tail is WRAPPED and its lock is free.
Why
Decisions 745 and 839 say no idle windows and that a refused close is never a resting state. Today every orphan-PR hand-off leaves a window the tooling refuses to close. Judge VN-j5011vn-1 confirmed that PR 5011 (HIMMEL-9648) does not cover this shape.
Plan
1. In close-wrapped-worker.sh, treat "RESUME doc present, never launched (no Results bullets, no live session under its name), own tail WRAPPED, lock free" as closable for the ORIGINAL doc's window. Keep the 8424 guard against a booting successor: refuse while any process runs under the RESUME session name.
2. In worker-event.sh, route a WRAPPED worker whose PR is still OPEN to that close instead of wrap-merged (today: ESCALATE wrap-merged-failed rc=3 ... PR is OPEN, not MERGED).
3. Add test rows: unlaunched RESUME closes; booting RESUME (live process under its name) refuses; MERGED path unchanged.
DoD
- The new test rows in test-close-wrapped-worker.sh pass at head and fail on main.
- worker-event.sh no longer escalates wrap-merged-failed for an orphan-PR wrap; its suite covers it.
- On the station, close-wrapped-worker.sh closes the N5326 and N5324 windows from 11-08, or their successors' equivalents.
Agent detail
Writes: scripts/handover/chief-kit/close-wrapped-worker.sh, scripts/handover/chief-kit/test-close-wrapped-worker.sh, scripts/handover/chief-kit/worker-event.sh, and its test suite. Trust path (ci-trust-paths.txt:72): adversarial judge, go.sh --trust-reviewed. Refusal text seen: "RESUME.md has no marker-bullet of its own and <doc> holds no successor LIVE (new release token) then WRAPPED after the hand-off (no hand-off evidence)", exit 4, at close-wrapped-worker.sh:426-428 (head e1495e04). Base the work on PR 5011's branch, or wait for it to merge: same files.
Proof
RED on main and GREEN at head for the unlaunched-RESUME row and the booting-RESUME refusal row.

## Comments

### Yotam Leopold — 2026-11-08T12:39:09.013+0100

Filed over the v1.1.3 cap (15/15 open residuals): raw create; cap is a warning

### Yotam Leopold — 2026-11-08T18:59:57.453+0100

WORKER N5931 (wrapped)
PRs: none
Jira status: In Progress
last move: To Do -> In Progress

### Yotam Leopold — 2026-11-08T19:28:47.813+0100

PR 5019 closes the window of a worker that wrapped with its PR open (RESUME doc written but never launched). The trust judge (VU-j5019-1, GO at ad0fa9fae) left two residuals for later:
- Add pr-open=#<n> to the HANDLED close-wrapped line in worker-event.sh, so the open PR is named on the line itself. Today it stays visible only through orphan-pr-check.sh and the tick's unowned-prs= field.
- A successor launched under the original's own session name on a non-native lane, or with --no-profile, writes no session_ids (headed-arm-worker.sh:2778), so resume_session_live in close-wrapped-worker.sh cannot tell it apart from the original's window.
The ticket's DoD station proof (closing the N5326 and N5324 windows) stays with the chief after the merge.

### Yotam Leopold — 2026-11-08T20:50:21.203+0100

PR #5019 (yotamleo-org/Himmel) merged @ ad0fa9fae00e8a460f32f51c4cd8f4531a18ab03 as a partial merge; the ticket is not complete. Remaining: the ticket's DoD station proof (closing the N5326 and N5324 windows) is the chief's after merge; HIMMEL-9662 stays In Progress until then.

### Yotam Leopold — 2026-11-08T20:50:48.232+0100

PR 5019 merged to main as c3cffb0eda417267525041c4baf055465cc8c6e9 (squash). close-wrapped-worker.sh now closes an original doc's window when its RESUME doc never launched, and worker-event.sh routes a WRAPPED worker with an open PR to that close. The ticket stays In Progress: the DoD station proof (closing the N5326 and N5324 windows) is the chief's, and the two residuals above are for later.

### Yotam Leopold — 2026-11-09T11:17:12.754+0100

N5610 checked this ticket against main (base c2d319b78, HEAD 94a716a57) and found no code left to build in its Writes.
PR #5019 (c3cffb0ed) already ships all three plan items:
- scripts/handover/chief-kit/close-wrapped-worker.sh L409-432: an unlaunched RESUME doc with the original's own tail WRAPPED sets ORPHAN_RESUME; L716 resume_session_live keeps the 8424 guard and refuses while any process runs under the RESUME session name.
- scripts/handover/chief-kit/worker-event.sh L296-300: a WRAPPED whose PR is still OPEN (wrap-merged rc 3 at pr-state) routes to close-wrapped-worker, so it no longer escalates wrap-merged-failed. Covered in test-worker-event.sh (L339 OPEN row).
- scripts/handover/chief-kit/test-close-wrapped-worker.sh rows "9662 1" to "9662 6" (L2459-2523): unlaunched RESUME closes, already-gone window reads CLOSED-ALREADY, booting RESUME (by name or by session id) refuses rc 4, tail LIVE refuses, the RESUME doc itself refuses.
Open: the DoD station proof (closing the N5326 and N5324 windows from 11-08). The chief runs it and closes this ticket. HIMMEL-9648's remainder (tick and chief-wait reading an unlaunched RESUME as in-flight) waits for a tick.sh worker after N5618 merges; HIMMEL-9688 waits for its signed spec. No PR from N5610.
