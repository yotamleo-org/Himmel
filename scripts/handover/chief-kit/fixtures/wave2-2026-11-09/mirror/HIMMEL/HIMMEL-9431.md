---
key: "HIMMEL-9431"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-06T15:08:43.709+0100"
updated: "2026-11-22T01:13:07.928+0100"
resolution: "Done"
resolved: "2026-11-15T18:47:13.240+0100"
sector: "Ship loop"
links:
  blocks: []
  blocked_by: ["HIMMEL-9429"]
  relates: ["relates to HIMMEL-9012","relates to HIMMEL-9884","relates to HIMMEL-9948","relates to HIMMEL-9949","relates to HIMMEL-9956","relates to HIMMEL-9964","relates to HIMMEL-10187","relates to HIMMEL-7096"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9431.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9431: Ship loop: the review panel can be pinned to a fetched PR ref

## Description

Impact
Internal: the no-checkout review of an outside PR refuses to run today, because the panel cannot be pinned to the fetched PR ref.
What
Add --pin-ref <ref> to critic-panel.sh: a pin that matches the ref passes in a repository whose checked-out HEAD is elsewhere, and a mismatched ref exits 7.
Why
The route from HIMMEL-9012 (panel-first-pass.sh --pr) refuses to run unless critic-panel.sh accepts --pin-ref, so it never certifies the live checkout as the PR. The file was held by HIMMEL-8992 (PR 4660) while the route was built. Follow-up of HIMMEL-9012.
Plan
1. Add --pin-ref to critic-panel.sh and use it in place of the live HEAD check.
2. Add test-critic-panel.sh rows: a matching pin passes from another branch, a mismatched ref exits 7.
3. Confirm panel-first-pass.sh --pr now runs past its pin check.
DoD
- bash scripts/cr/test-critic-panel.sh has the two new rows failing on main and passing at the head.
- bash scripts/cr/test-panel-first-pass.sh passes with the real critic-panel.sh, not the stub that appends the flag.
Proof
Two new rows in scripts/cr/test-critic-panel.sh: a --pin-ref <ref> that matches the fetched ref passes in a repository whose HEAD is on another branch, and a mismatched ref exits 7; RED on main (git grep -n -e '--pin-ref' scripts/cr/critic-panel.sh prints nothing today) and GREEN at the head. bash scripts/cr/test-panel-first-pass.sh passes with the real critic-panel.sh: the T2.17 stub that appends a # accepts: --pin-ref) line is dropped, and the pin probe in scripts/cr/panel-first-pass.sh (line 160, a text grep -q -e '--pin-ref)' a comment can satisfy) becomes one a comment cannot satisfy, with a row that a comment alone fails. The items the 11-06 judge comments (TD-j4847-1, TE-j4847-2, TG-j4847-3, TH-j4847-4) say land with this ticket each get a row or a named check in the PR: R4 (the runbook scripts/cr/pr-check-ref/20-step2-lanes.md wired for --pr, in scripts/cr/test-pr-check-outside.sh), R5 (known-findings.sh --area reads the PR's head and branch, in scripts/cr/test-known-findings.sh), R7 (--pr sets CR_TRIVIALITY_OVERRIDE=full, in scripts/cr/test-panel-first-pass.sh), R8 (the Claude critic's Read, Glob and Grep reach on hostile diff text, in scripts/cr/test-critic-first-pass-claude.sh), R1 (an alphabet check on the forge base name at panel-first-pass.sh:241) and R2 (a row pinning the cap literals in panel-first-pass.sh and critic-first-pass.sh equal). Each impacted suite runs as one line with counts. The work starts after the HIMMEL-8992 PR (4660, still open) merges; HIMMEL-9429 is Done.
Agent detail
Plan: HIMMEL-9050 plan, B2 task 4. Start after the HIMMEL-8992 PR merges, because it holds scripts/cr/critic-panel.sh.

## Comments

### Yotam Leopold — 2026-11-06T15:39:41.913+0100

[release-ruling R-v1.1.3-3026] RULING R-v1.1.3-3026 Q-v1.1.3-3124 INTAKE HIMMEL-9431 none backlog→backlog BACKLOG backlog sector=Ship loop — defer:follow-up of a v1.1.3 parent with no shown need, no v1.1.4 tie and no operator record: RM ruling with no membership change: the request to place HIMMEL-9431 in v1.1.4 is refused. It is a Medium task in To Do with no fixVersion and no blockers. Its only stated tie is that it follows up HIMMEL-9012, which the evidence reports as In Progress and which O-v1.1.3-0214 places in v1.1.3. The chain therefore runs to v1.1.3 or to the backlog, not to v1.1.4, and a frozen v1.1.3 is no reason to send a follow-up of its own member to the next version. The evidence claims no remainder and shows no blocks link. No O- record names HIMMEL-9431. A Medium task with no red main run or merged-PR regression does not meet O-v1.1.3-emergency. The operator wants v1.1.3 finished before v1.1.4 work starts (O-v1.1.3-0101, O-v1.1.3-0204), and decision 632 keeps follow-ups in the backlog unless they block a bucket ticket or are critical, a regression or a broken flow (O-v1.1.3-0268). This follows R-v1.1.3-3010 and R-v1.1.3-3021. The chief has two routes: (1) re-request an add to v1.1.3 on ground chain:HIMMEL-9012, showing that the parent cannot close without this ticket; (2) bring an O- record naming HIMMEL-9431 with its placement. Op none: nothing is written to Jira, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-06T15:43:46.032+0100

From judge TD-j4847-1 (NO-GO at b2cb5592, PR 4847). These land with this ticket, before the --pr route can produce a row:
- R4: the runbook past step 3 is not wired for --pr (20-step2-lanes.md:3).
- R5: known-findings.sh --area reads the station's branch and HEAD, not the PR's.
- R7: trivial diffs strip the paid tier; --pr does not set CR_TRIVIALITY_OVERRIDE=full.
- R8: the Claude critic has Read, Glob and Grep on hostile diff text; reach outside cwd is unverified.
Also: HIMMEL-9429 must merge before this ticket (Q2: the contributor-list writers are not guarded by block-himmel-config-writes.sh).

### Yotam Leopold — 2026-11-06T16:08:43.204+0100

From judge TE-j4847-2 (NO-GO at cd6590d6, PR 4847):
- R1: panel-first-pass.sh:241 prints the forge's base name with no alphabet check, and it is carried into later steps. It needs a metacharacter branch on origin, which an outside author cannot create.
- R2: the cap literal is duplicated (panel-first-pass.sh:267-268, critic-first-pass.sh:46-48) and no row pins them equal.

### Yotam Leopold — 2026-11-06T17:55:44.757+0100

Residuals from the PR 4847 judges, for this ticket's scope. None blocked that PR.
From TG-j4847-3 (16:13Z):
- The retry abort says "nothing was recorded" though the round stays counted, and no row asserts that.
- panel-first-pass.sh --pr has no anchor check.
- The NOT_RUN pin in test-cr-guarded-closure.sh is per file, so it also hides a future classifier edge.
- R1 and R2 of the earlier verdict on that PR: read verdicts/TG-j4847-3 and its predecessors in the state repo.
From TH-j4847-4 at 6357addf4:
- pr-check-outside.sh accepts a per-call HIMMEL_REPO pointing at a worktree. A check that $pc_anchor/.git is a directory would refuse it cheaply.
- The guard at pr-check-outside.sh:25-26 has no ponytail: line saying it is defense in depth, not the trust root, as pr-check-context.sh:361-367 does.
- pr-check-context.sh --pr does not compare --branch with the forge or repeat the local-branch collision check, and still truncates cr-prior-blocking/<branch> and cr-aggregate-verdicts/<branch>. A wrong name would wipe another branch's verdict files.
- The route's fetches write FETCH_HEAD (pr-check-outside.sh:95, outside-contributors.sh:105) while the header says "objects plus that one ref". --no-write-fetch-head would close it.
- The --pin-ref) probe is a text grep on critic-panel.sh, so a comment would satisfy it, and the test's stub passes exactly that way. This ticket's DoD should cover it.
- Cosmetic: the exit list at pr-check-outside.sh:17 and docs/internals/validation-gates.md:291-293 omit the anchor refusal.

### Yotam Leopold — 2026-11-07T16:01:55.712+0100

[release-ruling R-v1.1.3-3160] RULING R-v1.1.3-3160 Q-v1.1.3-3261 INTAKE HIMMEL-9431 add backlog→v1.1.3 ADMIT current sector=Ship loop — chain:HIMMEL-9012: RM ruling: HIMMEL-9431 is added from backlog to v1.1.3. This is route (1) offered by R-v1.1.3-3026: a re-request to v1.1.3 on the chain of HIMMEL-9012. HIMMEL-9012 is a v1.1.3 member under O-v1.1.3-0214 (decision 497), and O-v1.1.3-0216 kept it there. The request now states the need: the partial merge of PR 4847 deferred part of HIMMEL-9012's scope to this ticket. A remainder that the parent cannot close without blocks a bucket ticket. That meets the exception in decision 632 (O-v1.1.3-0268) and O-v1.1.3-0102. This follows R-v1.1.3-3136. These reasons take the ticket past the older O-v1.1.3-0067 stop for this key only. HIMMEL-9431 is a Medium task in To Do with no fixVersion. It is blocked by HIMMEL-9429, which is admitted to v1.1.3 in this same batch, so the chain stays inside the current version. Limit of the evidence: the evidence is empty. The remainder claim rests on the request alone, and no blocks link to HIMMEL-9012 is shown. O-v1.1.3-0214 names HIMMEL-9012, not this key, so authority is rm. If HIMMEL-9012 can close without this ticket, the chief can request a REVERSION with that evidence. R-v1.1.3-3026 was op none and placed nothing, so this ruling supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.
