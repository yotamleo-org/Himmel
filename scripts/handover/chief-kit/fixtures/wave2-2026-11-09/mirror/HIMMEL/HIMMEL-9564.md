---
key: "HIMMEL-9564"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["core","operator-directed","phase:design","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T21:35:23.387+0100"
updated: "2026-11-21T17:50:33.101+0100"
resolution: "Done"
resolved: "2026-11-21T17:50:32.445+0100"
sector: "Safety & enforcement"
links:
  blocks: ["HIMMEL-9001"]
  blocked_by: ["HIMMEL-9622"]
  relates: ["relates to HIMMEL-9792","relates to HIMMEL-10069","relates to HIMMEL-10543"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9564.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9564: Safety & enforcement: a core bypass waives the signature, never the spec

## Description

Impact
Internal: a core ticket under an operator bypass can be built with no spec at all, although the operator's rule is that every core change is specced and reviewed; only the operator's signature is waived.
What
A core bypass waives the operator signature only. gen-briefs and the launcher still refuse a core key under a bypass until it has a spec and a plan with one passing or folded critic round.
Why
Operator 11-07 UU, decision 804: "when we bypass they still get a spec+review just less grill+signed or there is no spec at all? because we must spec." Confirmed with "great" on the reading: spec, plan, one critic round, then build. Today release core-check reads BYPASS and gen-briefs launches a core key with no spec.
Plan
1. release core-check reports BYPASS-NEEDS-SPEC for a bypassed key with no spec file or no critic record, and BYPASS only when both exist.
2. gen-briefs and headed-arm-worker refuse BYPASS-NEEDS-SPEC with the line naming the missing spec or critic record.
3. Docs: the bypass row in docs/internals/enforcement.md says what a bypass waives and what it does not.
DoD
- A release suite row: bypass with no spec gives BYPASS-NEEDS-SPEC; with spec and a critic record gives BYPASS.
- A gen-briefs suite row: a BYPASS-NEEDS-SPEC key is refused.
- The enforcement doc row.
Agent detail
Files: scripts/jira/src/commands/release.ts (coreBypass, core-check), scripts/handover/chief-kit/gen-briefs.py, scripts/handover/chief-kit/headed-arm-worker.sh, docs/internals/enforcement.md, their suites. Spec locations: the state repo bucket specs/designs/ and specs/plans/; critic records beside the spec (.critic-spec-rN.md).
Proof
A scripts/jira release suite row and a gen-briefs suite row, RED on main and GREEN at the head: release core-check on a bypassed core key with no spec file prints BYPASS-NEEDS-SPEC and, with a spec and a critic record, prints BYPASS; gen-briefs refuses a BYPASS-NEEDS-SPEC key with a line naming the missing spec or critic record, while a docs-only design leg that writes the spec is still allowed. The docs/internals/enforcement.md bypass row diff. For each changed file that matches scripts/ci/ci-trust-paths.txt (headed-arm-worker.sh and scripts/jira/src/release/core.ts do) the adversarial judge's verdict id is pasted too.

## Comments

### Yotam Leopold — 2026-11-07T22:44:53.190+0100

WORKER N5765 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress
