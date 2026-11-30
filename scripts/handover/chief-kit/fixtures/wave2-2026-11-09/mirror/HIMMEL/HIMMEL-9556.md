---
key: "HIMMEL-9556"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["operator-directed","phase:last-step","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T21:00:51.273+0100"
updated: "2026-11-28T16:44:37.675+0100"
resolution: "Done"
resolved: "2026-11-28T16:44:36.972+0100"
sector: "Safety & enforcement"
links:
  blocks: []
  blocked_by: []
  relates: ["is duplicated by HIMMEL-9917","is duplicated by HIMMEL-10261"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9556.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status, labels and description restored from the Jira changelog"
---

# HIMMEL-9556: Safety & enforcement: steps our gates already cleared run without an auto-mode refusal

## Description

Impact
Internal: the operator has to step in by hand when Claude Code's auto-mode classifier refuses a routine step that our own gates already cleared. Example: a worker could not merge a PR that had a valid trust-reviewed GO, so the operator merged it in the UI.
What
Tune the Claude Code permission and auto-mode settings so the classifier allows the routine himmel steps our gates already cleared, and keeps refusing everything else.
Why
Operator 11-07 UU: "this is a bug we shouldn't have auto mode issues so we need to fine tune the permissions". The classifier is not one of our gates. A refusal after a valid GO wastes a round and pulls the operator in.
Plan
1. Read the classifier denial log for the last 7 days (written by scripts/hooks/log-classifier-denial.sh) and group the refusals by command shape.
2. For each group, decide: allow it (a settings rule, or auto-mode environment context) or keep it refused, with one line on why.
3. Write the allowed shapes into docs/setup/settings-template.json and the station settings.
4. Prove each allowed shape and one kept-refused shape in a test VM session.
DoD
- A grouping table of the denials, each group marked allowed or kept, with the reason.
- In a VM session, a worker merges a throwaway trust-path PR on a valid go.sh GO file with no classifier refusal.
- In a VM session, a kept-refused shape still refuses.
- docs/setup/settings-template.json carries the change.
Proof
RED then GREEN on the DoD rows. A settings-template row in the existing settings suite fails on main at the base and passes at the head once docs/setup/settings-template.json carries the allowed shapes. The grouping table (each group marked allowed or kept, with its reason) is in the PR. The two VM rows are run on a test VM with the exact commands the PR lists: a worker merges a throwaway trust-path PR on a valid go.sh GO file with no classifier refusal, and one kept-refused shape still refuses.
Agent detail
Known cases: PR 4923 (HIMMEL-9430), where a worker's gh pr merge was refused after a GO with trust review (UR-j4923-1); and HIMMEL-9424, where the chief's bun scripts/telegram/chief-route.ts send-file proof with a throwaway file was refused. Out of scope: widening a worker's tool permissions beyond what its GO authorises; bypassPermissions. Files: docs/setup/settings-template.json, docs/internals/enforcement.md. A settings change is a trust path, so it needs an adversarial judge.

## Comments

### Yotam Leopold — 2026-11-07T21:04:54.655+0100

Operator 11-07 UU (verbatim): "bun .../chief-route.ts send-file 1000000000 .../9424-throwaway.html "9424 proof" is a bug (i ran the command its pending in the session) - but we shouldn't need this kind of things as a command that gets blocked". In scope here: a chief's send-file proof run must not need the operator to run it by hand.

### Yotam Leopold — 2026-11-08T03:04:00.923+0100

WORKER N6348 (wrapped)
PRs: none
Jira status: To Do
last move: In Progress -> To Do
Remainder owner: chief by 2026-11-20

### Yotam Leopold — 2026-11-08T05:54:28.735+0100

PR #4961 (yotamleo-org/Himmel) merged @ 5ce4de8a272c1583367adb802396701b2850e2f3 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9556 stays open for the chief-run VM session proof (one allowed merge shape, one kept-refused shape, commands above), the adopter-profile.js lines 1216 to 1224 wording follow-up, and the tooling-line check pin follow-up

### Yotam Leopold — 2026-11-08T18:06:54.314+0100

PR #5010 (yotamleo-org/Himmel) merged @ bd466550ea13d2eea17c9c0fbfc37d6de61caffb as a partial merge; the ticket is not complete. Remaining: HIMMEL-9556 stays open for two owed VM rows (a worker merges a throwaway trust-path PR on a valid go.sh GO file with no classifier refusal; one kept-refused shape, go.sh --trust-reviewed, still refuses), the enforcement.md observed-result line for the grouping table that waits on that run, and the adopter-profile.js lines 1216 to 1224 wording follow-up.

### Yotam Leopold — 2026-11-08T18:07:25.243+0100

WORKER N5327b: PR #5010 squash-merged to main as f10d69c311544012d58c5332e650448fb1fe1b3f (head bd466550e). Partial merge, no --jira-transition; the ticket stays open for the owed VM rows.
