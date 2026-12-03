---
key: "HIMMEL-9544"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "High"
labels: ["core","phase:design","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T14:20:28.055+0100"
updated: "2026-11-15T18:47:16.713+0100"
resolution: "Done"
resolved: "2026-11-15T18:47:16.011+0100"
sector: "Quality & proof"
links:
  blocks: ["HIMMEL-9671"]
  blocked_by: ["HIMMEL-9876","HIMMEL-9808"]
  relates: ["relates to HIMMEL-9807","relates to HIMMEL-9808","relates to HIMMEL-9809","relates to HIMMEL-9810","relates to HIMMEL-9811","relates to HIMMEL-9876"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9544.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9544: Quality & proof: a green CI run proves the mock-Claude suites a PR touches

## Description

Impact
A worker whose PR touches the mock-Claude tests sees CI turn green, yet the merge check still refuses the PR, because those tests never ran anywhere. The PR stalls until someone runs the tests by hand. This hit two PRs on 2026-11-07.
What
The claude-startup CI leg runs every mock-Claude suite a PR touches. When the leg is skipped on purpose, it writes a skip row the merge check can read.
Why
A green CI that ran nothing reads as proof but isn't, and it blocks PRs that are otherwise ready. PRs 4910 and 4911 in v1.1.3 are stuck on it today.
Plan
1. Find why the claude-startup job ran only Set up job, a skipped Run exit 1 and Complete job in run 42374390152 (suspect: the job-level skip of empty shards, HIMMEL-5649).
2. Make the leg run its impacted suites, and write ran 0 <path> manifest rows when it is skipped on purpose.
3. Add a test row for both cases.
DoD
- A PR touching one mock-Claude suite runs it in the claude-startup leg, and the run's shell-unit-manifest lists it as ran.
- A leg skipped on purpose writes ran 0 <path> rows, and ready-check item 19 passes on them.
- RED on current main (empty 3-step job, item 19 fails), GREEN on the fix branch.
Agent detail
Evidence: PR 4910 (HIMMEL-9187) head f0ca806c8, run 42374390152. The claude-startup job had 3 steps and ran none of: test-claude-mock-turn, test-fakekey-claude-startup, test-mock-consult-sandbox, test-mock-hook-smoke. The deferred jira-cli-smoke and fail-fast legs were skipped too. PR 4911 (HIMMEL-9461) head 5e3278fa failed item 19 on 10 suites, including scripts/handover/test-arm-resume.sh ("CI skipped it"). Surfaces: .github/workflows/ci.yml (claude-startup job and its if: condition), the shard manifest writer, scripts/handover/chief-kit/ready-check.sh item 19 (read only). Trust path: workflow file.
Proof
RED then GREEN on a throwaway PR, as in DoD 3.

## Comments

### Yotam Leopold — 2026-11-07T15:07:59.532+0100

[release-ruling R-v1.1.3-3155] RULING R-v1.1.3-3155 Q-v1.1.3-3256 INTAKE HIMMEL-9544 add backlog→v1.1.3 ADMIT current sector=Quality & proof — broken-operator-flow: RM ruling: HIMMEL-9544 is added from backlog to v1.1.3. HIMMEL-9544 is a High task in To Do with no fixVersion and no blockers. The request names a broken flow that holds two current members. Green CI leaves PR 4910 (HIMMEL-9187, placed in v1.1.3 by O-v1.1.3-0250) and PR 4911 (HIMMEL-9461, placed in v1.1.3 by R-v1.1.3-3147) unmergeable on ready-check item 19, because the claude-startup leg ran no suites in run 42374390152. A gate that blocks merges of v1.1.3 members blocks bucket tickets. That meets the exception in decision 632 (O-v1.1.3-0268) and the operator's standing word that a blocker of a version item is fixed in the current version (O-v1.1.3-0102). These reasons take the ticket past the older O-v1.1.3-0067 stop for this key only. This follows R-v1.1.3-3147. It is not an evidenced emergency under O-v1.1.3-emergency: the priority is High, not Highest or Blocker, and no red main run or merged-PR regression is shown. The evidence field is empty: the run, the PRs and item 19 rest on the request alone, and no blocks link is shown. No O- record names this key, so authority is rm. The core and proposed-v1.1.3 labels place nothing, and this ruling clears no spec requirement. If item 19 is shown not to hold these PRs, the chief can request a REVERSION with that evidence. No ruling or baseline is in effect for this key and version, so this ruling supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-07T19:17:55.595+0100

WORKER N5977 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress
