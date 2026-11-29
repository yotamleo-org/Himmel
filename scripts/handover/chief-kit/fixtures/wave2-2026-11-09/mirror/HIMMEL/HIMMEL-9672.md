---
key: "HIMMEL-9672"
type: "Story"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["operator-directed","phase:design","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-08T18:26:20.421+0100"
updated: "2026-11-14T11:15:42.040+0100"
resolution: "Done"
resolved: "2026-11-11T05:20:03.506+0100"
sector: "Safety & enforcement"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9669","relates to HIMMEL-9723"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9672.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9672: Safety & enforcement: CI fails any test suite that writes into the live himmel state

## Description

Impact
A test suite can still write into the live himmel state: the real handover root, ~/.himmel/state or the station config. HIMMEL-9565 closed one such leak, but nothing stops the next one.
What
- Add a CI and ready-check suite check that fails when any shell or JS suite writes outside its sandbox HOME. Live state means the real handover root, ~/.himmel, ~/.claude and the station config.
- Finish whatever HIMMEL-9565 left open.
Why
The operator ruled on astra 838 R7 in the HIMMEL-9669 talk, option B for v1.1.3: "finish 9565 plus a no-live-state-writes suite check". Notes: specs/designs/HIMMEL-9669-astra-r4-r7-d10-operator-talk-notes.md. The drain rule goes first in v1.1.4, inside HIMMEL-9668.
Plan
1. Read HIMMEL-9565's PR and its remainder.
2. Pick the check: an inotify-free mtime and inode snapshot of the live dirs before and after the shard, or a read-only bind in CI.
3. Wire it into the shell-unit shard and the impacted-suites run.
4. Add a RED row: a fixture suite that writes into a fake "live" dir fails the check.
DoD
- The check runs in CI on every PR.
- A fixture suite that writes into live state fails it (RED on main, GREEN once the check lands).
- Any remainder of HIMMEL-9565 is done or named.
Agent detail
Follow-up of HIMMEL-9669 and HIMMEL-9565. Test-sandbox history: HIMMEL-8977, HIMMEL-8815. Files: decided by the design leg's state-repo spec; start from scripts/ci/run-shell-tests.sh (its live-state sentinels and SUITE_LIVE_HARD list) and scripts/ci/test-run-shell-tests-live-state.sh (rows L1 to L11).
Proof
- RED then GREEN: a fixture suite that writes one file into a fake live dir (a stand-in for the handover root, ~/.himmel/state, ~/.claude or the station config) passes the check on main and fails it at the fix head, naming the suite and the path.
- Negative control: a fixture suite that writes only inside its own sandbox HOME passes at base and at head.
- One CI run on the PR shows the check ran on every shell-unit shard (and on the JS suites, if the design covers them), with its summary line pasted.
- The remainder of HIMMEL-9565 is named in the PR body as done or as its follow-up key (9565 is Done; say "none" if nothing is left).

## Comments

### Yotam Leopold — 2026-11-08T21:30:13.683+0100

WORKER N5938 (idle)
PRs: #5208@ff8942cb0
Jira status: IN CI
last move: In Progress -> IN CI
