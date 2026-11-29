---
key: "HIMMEL-9372"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["backlog","standalone"]
fixVersions: []
parent: null
created: "2026-11-06T03:02:44.542+0100"
updated: "2026-11-09T02:32:17.863+0100"
resolution: null
resolved: null
sector: "Fleet orchestration"
links:
  blocks: []
  blocked_by: []
  relates: []
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9372.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9372: Fleet orchestration: gen-briefs writes a minerva design leg for a core ticket

## Description

Impact
Core tickets such as HIMMEL-9286 are refused NO-SPEC at dispatch, so their design legs are never generated and the tickets sit unworked.
What
gen-briefs can write the minerva design-leg marker from a workers.json design field, so a core-by-label ticket generates its design leg.
Why
gen-briefs has no field that writes the > **Design leg:** minerva marker that brief-lint.sh reads. Relative specs/ Writes yield no paths at core-check, so a core-by-label ticket (HIMMEL-9286) is refused NO-SPEC. The same check run by hand with --docs-only prints BYPASS design. Design legs for core tickets could not be generated, so NO-SPEC tickets sat unworked.
Plan
1. gen-briefs: read a workers.json design field and write the > **Design leg:** minerva marker into the brief.
DoD
- A workers.json design field writes the marker and generates the brief.
- A test-gen-briefs row for a core-by-label key passes.
Proof
test-gen-briefs row for a core-by-label key.
Agent detail
Files: gen-briefs and its test-gen-briefs suite; brief-lint.sh reads the marker (no change expected there).

## Comments

### Yotam Leopold — 2026-11-06T03:34:54.146+0100

[release-ruling R-v1.1.3-2955] RULING R-v1.1.3-2955 Q-v1.1.3-3051 INTAKE HIMMEL-9372 none backlog→backlog BACKLOG backlog sector=Fleet orchestration — defer:chief chore filing with no version requested, no shown need and no operator record: RM ruling with no membership change: HIMMEL-9372 stays in the backlog. It is a Medium bug in To Do with no fixVersion and no blockers, labelled proposed-backlog and left to the release manager to place. The evidence is empty and shows no blocks link, remainder claim or version member that needs it. No O- record names this key. No red main run or merged-PR regression is shown, so O-v1.1.3-emergency is not met. The operator wants v1.1.3 finished before v1.1.4 work starts (O-v1.1.3-0204), so nothing here supports a later version either. The chief can re-request with the merged PR that caused the bug, the version member it blocks, or an O- record naming the key. Op none: nothing is written to Jira, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.
