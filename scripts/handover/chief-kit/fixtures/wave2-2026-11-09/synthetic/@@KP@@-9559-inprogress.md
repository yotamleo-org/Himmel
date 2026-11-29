---
key: "@@KP@@-9559"
type: "Task"
status: "In Progress"
statusCategory: "In Progress"
priority: "Medium"
labels: ["operator-directed","phase:design","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T21:24:32.681+0100"
updated: "2026-11-15T07:42:01.833+0100"
resolution: "Done"
resolved: "2026-11-11T22:28:39.669+0100"
sector: "Visibility"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to @@KP@@-9778"]
fixture_source: "~/.himmel/state/jira-mirror/@@KP@@/@@KP@@-9559.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
fixture_synthetic: "the 9559 copy normalised to In Progress with no PR, as 9559 stood when its brief was written (R3, R12)"
---

# @@KP@@-9559: Visibility: every Board tab has the same look as the Chains tab

## Description

Impact
The operator opens the Board page and the tabs look like different products: the Chains tab got the new compact design, the other tabs did not, so the page reads as broken.
What
Bring every Board tab (versions, no version, tidy, and the rest) to the same look, density and header as the redesigned Chains tab, with counts that agree across tabs.
Why
Operator 11-07 UU: "for the board ui page, we changed the chains tab but didn't worked on the other tabs so the ui is super weird". The Chains tab redesign was @@KP@@-9488; no ticket covers the other tabs.
Plan
1. A design worker screenshots every Board tab on the station UI and writes one short mock of the shared look, from the Chains tab's styles.
2. Apply the shared card, header and row styles to each other tab; one PR per two tabs at most.
3. Screenshot proof of every tab after, dark mode.
DoD
- Before and after screenshots of every Board tab, side by side.
- The Board suites pass; the counts shown on each tab match the Chains tab for the same version.
Agent detail
Files: scripts/config-ui/public/roadmap.js, scripts/config-ui/public/app.css, scripts/config-ui/roadmap.ts, scripts/config-ui/board.ts, scripts/config-ui/tests/roadmap.test.ts, scripts/config-ui/tests/board.test.ts. Related: @@KP@@-9488 (Chains tab), @@KP@@-9543 (Board rows). Design work runs on Opus high.
Proof
Before screenshots (dark, 1280 px and 390 px) of every Board tab and one short mock of the shared look, named by full path in the state repo specs/designs, with the mock passed by a critic before the operator sees it. After the build: after screenshots of every tab side by side with the before ones, and the suite output for scripts/config-ui/tests/roadmap.test.ts and board.test.ts (RED row for each changed header or count on main, GREEN at the head) showing the count each tab shows for v1.1.3 equals the Chains tab's count for the same version. The paths and the test output are pasted on the ticket.

## Comments

### Yotam Leopold — 2026-11-07T22:45:09.492+0100

WORKER N5967 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress
