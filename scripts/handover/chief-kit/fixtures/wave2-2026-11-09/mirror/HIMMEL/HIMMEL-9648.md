---
key: "HIMMEL-9648"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["phase:sliced","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-08T08:05:18.953+0100"
updated: "2026-11-14T11:15:35.487+0100"
resolution: "Done"
resolved: "2026-11-09T21:46:17.501+0100"
sector: "Fleet orchestration"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9662"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9648.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9648: close-wrapped-worker cannot close the windows of a worker relaunched from a RESUME doc

## Description

Impact
A chief cannot close the windows of a worker that was relaunched from a RESUME doc (a -r / <k>b session). Finished windows stay open and hold memory, and the chief keeps getting wrap-merged-failed wakes for them. On 11-08 this happened for N5211/N5211b, N5237/N5237b, N5244/N5244b and N5232/N5232b.
What
scripts/handover/chief-kit/close-wrapped-worker.sh resolves workers by name, but a relaunched session is bound to both docs:
- Run on the original doc while the relaunch lives: "2 live session(s) matched worker names (need exactly 1)".
- Run on the RESUME doc: "no marker-bullet of its own" unless the relaunch wrote WRAPPED in both docs.
- Run on the original doc after the relaunch was closed: "no predecessor session and no completed successor evidence". The original window (N5232, pid 27801) can then never be closed.
Fix: resolve each live session by its session id from the doc's session_ids: front matter, not by name prefix. Accept a WRAPPED in either doc as the hand-off evidence for both. Let a closed successor count as completed-successor evidence.
Why
Decision 839: a finished worker is closed, parked with a named wake, or given up with a reason in the same turn. This gap leaves the chief unable to close, so windows pile up.
Plan
1. Write the three RED rows in test-close-wrapped-worker.sh.
2. Resolve live sessions by session id from front matter, accept WRAPPED in either doc, count a closed successor as evidence.
3. Run the suite GREEN.
DoD
- Closing an original doc whose relaunch is live closes only the original window.
- Closing a RESUME doc whose WRAPPED is in the original doc succeeds.
- Closing an original doc after its relaunch was closed succeeds.
- worker-event.sh wrap-merged no longer escalates for a relaunched pair.
Proof
Three rows in test-close-wrapped-worker.sh, one per refusal above, each RED on main and GREEN at the head.
Agent detail
Files: scripts/handover/chief-kit/close-wrapped-worker.sh, scripts/handover/chief-kit/test-close-wrapped-worker.sh. Sonnet high. A trust path: close-wrapped-worker.sh matches scripts/ci/ci-trust-paths.txt:72, so the PR merges through a trust-reviewed GO.

## Comments

### Yotam Leopold — 2026-11-08T08:34:38.264+0100

[release-ruling R-v1.1.3-3284] RULING R-v1.1.3-3284 Q-v1.1.3-3388 INTAKE HIMMEL-9648 none backlog→backlog BACKLOG backlog sector=Fleet orchestration — defer:new work for the current version with no operator record, no evidenced emergency and no chain: RM ruling, no membership change. The request to add HIMMEL-9648 to v1.1.3 is refused, and the ticket stays in the backlog. HIMMEL-9648 is a Medium bug in To Do with no fixVersion, labelled proposed-v1.1.3 and standalone. The bug: close-wrapped-worker cannot close the windows of a worker relaunched from a RESUME doc. The request's evidence is empty and it cites no record. No O- record names HIMMEL-9648. The proposed-v1.1.3 label is a proposal, not an authority. O-v1.1.3-0067 stops new v1.1.3 work unless the operator names the key. The ticket is not an evidenced emergency under O-v1.1.3-emergency: it is not Highest or Blocker, no red main run is shown, and no regression of a merged PR is shown. The defect sits near decision 839 (O-v1.1.3-0340: a closer refusal is never a resting state) and HIMMEL-9607/9608, which are in v1.1.3, but no blocking link is shown. R-v1.1.3-3276 ruled HIMMEL-9640 the same way. The chief has three routes: (1) re-request on chain:HIMMEL-9607 or chain:HIMMEL-9608, showing that this ticket blocks it; (2) evidence a broken operator flow or a regression of a merged PR; (3) bring an O- record that covers an add from backlog to v1.1.3. No ruling or baseline is in effect for the key. Op none, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-08T10:54:48.755+0100

Second case (VK, 2026-11-08 10:4xZ): a worker that wrapped ORPHAN with a RESUME doc not yet launched cannot be closed either.
- On the shellcheck release-asset 504 (HIMMEL-9660), N5273, N5280, N5291 and others wrapped ORPHAN and wrote a -RESUME.md for a later relaunch. Their lock is free and their last bullet is WRAPPED.
- close-wrapped-worker.sh refuses with exit 4: <...>-RESUME.md has no marker-bullet of its own and <worker doc> holds no successor LIVE ... (no hand-off evidence). It reads an unlaunched RESUME doc as an in-flight hand-off.
- Effect 1: the idle window stays open, against decision 745 ("no idle window: it closes, and code wakes the chief, who relaunches from a RESUME doc").
- Effect 2: the one-worker-per-ticket launch guard counts that window as live. launch-N5292.sh (HIMMEL-9560 S8) was refused: HIMMEL-9560 already has a live worker session (HIMMEL-9560-N5291-...). So a different slice of the same ticket cannot start, and the fleet stays underfilled.
Wanted: a RESUME doc with no LIVE bullet and no live session is a parked relaunch, not a hand-off. The closer closes the predecessor's window. The launch guard ignores a session whose doc is WRAPPED with its lock free.

### Yotam Leopold — 2026-11-08T12:00:56.685+0100

WORKER N5324 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress

### Yotam Leopold — 2026-11-08T18:10:06.929+0100

PR #5011 (yotamleo-org/Himmel) merged @ 564ded267053bea9d3e295c8d5259950d74cfe87 as a partial merge; the ticket is not complete. Remaining: the ticket's second case, an unlaunched RESUME doc read as an in-flight hand-off by the tick and wait scripts, is not fixed here (tick.sh, chief-wait.sh, worker-event.sh are untouched); HIMMEL-9648 stays open for it.

### Yotam Leopold — 2026-11-09T03:04:07.331+0100

[release-ruling R-v1.1.3-3322] RULING R-v1.1.3-3322 Q-v1.1.3-3428 INTAKE HIMMEL-9648 add backlog→v1.1.3 ADMIT current sector=Fleet orchestration — receipt: RM ruling. HIMMEL-9648 is a Medium bug in To Do, labelled phase:sliced, with no fixVersion. PR 5011 merged during v1.1.3, so a slice of this work shipped in the current version and the rest continues there. R-v1.1.3-3284 refused it while no work or chain was shown, and the merged PR now supplies that. The operator's standing rule (decision 512, O-v1.1.3-0221: 'everyticket we do under the 1.1.3 must move to 1.1.3') places worked tickets in the current version. Its records do not name this key, so the authority is rm. The ticket is open and in v1.1.3, so READY row 2 needs it Done or carrying a move before the tag. R-v1.1.3-3284 was op none, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.
