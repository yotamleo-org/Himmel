---
key: "HIMMEL-8412"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "High"
labels: ["operator-directed"]
fixVersions: ["v1.1.4"]
parent: "HIMMEL-6173"
created: "2026-10-31T16:48:13.976+0100"
updated: "2026-11-09T11:09:47.328+0100"
resolution: null
resolved: null
sector: "Ship loop"
links:
  blocks: []
  blocked_by: ["HIMMEL-8431"]
  relates: ["relates to HIMMEL-9032"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-8412.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-8412: Ship loop: a PR passes code review in fewer rounds

## Description

Impact
Our review loop passes a PR in one round only 33 % of the time (Anthropic: 78 %) and averages 2.28 rounds (Anthropic: 1.32). 67 % of findings are Suggestions, the fixed share falls from 72 % in round 1 to 10 % in round 4+, and 52 % of late codex findings land on code unchanged since round 1. Every extra round costs CI, critic spend and leg wall-clock, so it drags the velocity plan (HIMMEL-8349).
What
Run Minerva (himmel-ops:minerva) on the five ranked changes from HIMMEL-8409 into a critic-hardened spec and plan, then build them in v1.1.3 as slices of the velocity plan:
1. A Suggestion no longer costs a review round.
2. Rounds 2 and 3 review only the delta; findings on unchanged code get a Pre-existing tag.
3. A reviewer eval built from real review escapes gates every critic change.
4. The critic gets repo access and the ticket's intent (see judge LT-j4386-1).
5. An independent vote on each Critical/Important finding before the author rules.
Why
OPERATOR 10-31 LU (operator-directed, verbatim): "lets run minerva on it and push this changes to 1.1.3 + our velocity plan." Evidence: specs/research/HIMMEL-8409-cr-vs-anthropic-review-2026-10-31.md in the handover state repo (14 days, 1,063 PRs). OPERATOR 10-31 18:1x (Telegram, verbatim): "Approved, but let's measure how it would've changed our worked if it was implemented than implemented eval and move another eval to 1.1.4, but we want the change in 1.1.4 . ... as this is also a state machine let's use the new statechart skill we vendored? It might harden the design". O1 b, O2 not now, O3 accept. Version split pending the operator's confirmation.
Plan
1. Minerva design leg: spec + plan in the state repo specs/, sliced so each change ships as its own PR (done, N4305, approved).
2. Counterfactual replay of past PRs under the new rules, and a statechart pass over the review-loop state machine (N4308), before any sub-ticket is filed.
3. Build legs per slice after the version split is confirmed; change 3 (the eval) lands before any critic behaviour change it gates, or is named as a deliberate exception.
DoD
- Spec + plan approved by the operator.
- A counterfactual table (rounds actually run vs under the new rules, escapes) and a statechart section are in the spec.
- Each of the five changes is shipped or ruled out with a reason.
- A 14-day re-measure of one-round pass and mean rounds, compared with the HIMMEL-8409 baseline.
Proof
- Design stage: minerva-spec-gate and minerva-trace-lint print ok on the updated spec and plan; the counterfactual totals and the statechart findings are pasted on this ticket.
- Build stage: each slice PR carries its own RED-then-GREEN row; the 14-day re-measure output is pasted against the baseline (one-round pass 33 %, mean rounds 2.28).
Agent detail
- Review-loop code lives under scripts/cr/ (critic panel, review-round.sh, CR ledger) and the pr-check skill.
- Trust paths apply: the judge runs before GO on scripts/cr changes.
- Spec: specs/designs/HIMMEL-8412-review-loop-2026-10-31.md; plan: specs/plans/HIMMEL-8412-review-loop-plan-2026-10-31.md (state repo).

## Comments

### Yotam Leopold — 2026-10-31T16:49:02.689+0100

[release-ruling R-v1.1.3-1491] RULING R-v1.1.3-1491 Q-v1.1.3-1542 INTAKE HIMMEL-8412 add backlog→v1.1.3 ADMIT current sector=Ship loop — receipt: Operator record O-v1.1.3-0113 (decision 398) names HIMMEL-8412 for an add from backlog to v1.1.3, which matches this request's key, op and versions exactly. At the station (LU window) the operator said, about the five ranked HIMMEL-8409 review-loop changes: 'lets run minerva on it and push this changes to 1.1.3 + our velocity plan.' HIMMEL-8409 is itself in v1.1.3 under O-v1.1.3-0112, and HIMMEL-8412 carries its changes. HIMMEL-8412 is a High task in To Do with no fixVersion. The record (2026-10-31T15:48:24Z) is earlier than this request (15:48:50Z). It is also later than the O-v1.1.3-0067 stop on new v1.1.3 work, so the operator made this exception. The evidence is empty and the priority is High, not Highest or Blocker, so this is not an emergency placement under O-v1.1.3-emergency. No ruling or baseline is in effect for the key in v1.1.3, so this supersedes nothing.
Authority: operator O-v1.1.3-0113. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-10-31T16:52:11.466+0100

WORKER N4487 (wrapped)
PRs: none
Jira status: To Do
last move: In Progress -> To Do

### Yotam Leopold — 2026-11-03T03:39:05.819+0100

Operator decision 477 (11-03): the 14-day re-measure in HIMMEL-8412's DoD moves to HIMMEL-8422 (v1.1.4).
HIMMEL-8412 closes when HIMMEL-8430 and HIMMEL-8431 have merged and each of its five changes is shipped or ruled out. HIMMEL-8422 now owns the re-measure as a Done-when item.

### Yotam Leopold — 2026-11-04T01:40:59.818+0100

Settled in the HIMMEL-9032 spec (section "HIMMEL-8412 settlement"), 2026-11-04. The operator asked for this to wait on the 9032 spec.
- Placement: v1.1.4. Under operator decision 509 (O-v1.1.3-0216) the move goes to the release manager. RL1 to RL5 stay recorded at their merge version.
- Slices: J1, J2 and J8 go to v1.1.4 (J4 and J6 too, if A-D10 allows). J7 goes to v1.1.5, beside 9032 S3. RL6 (8430) stays parked. RL7 (8431) comes after 9032 S5. T9 (8422) runs the scorecard.
- DoD re-stated: the live round numbers (33 % one-round pass, 2.28 rounds per PR, the 45 % target, 27.7 % since RL1) are re-baselined on 9032 S0b's SCORECARD-BASELINE (9032 plan Task 4c). No RL- or J-slice counts as proven on today's numbers. The J-slices' own keep lines read judge verdicts, so they stand.
- Single-owner fold: J1's planned per-branch mode for cr-round-metrics.sh is folded into 9032 plan Task 4b, with the new test per_branch_fixture. J1 keeps judge-blast.sh and the path lists.
- Sequencing (unchanged): 9032 Task 4b before J1; J1 and J2 before 9032 10a and 12a; J7 before 9032 Task 11.

### Yotam Leopold — 2026-11-04T02:03:40.969+0100

[release-ruling R-v1.1.3-2528] RULING R-v1.1.3-2528 Q-v1.1.3-2610 REVERSION HIMMEL-8412 move v1.1.3→v1.1.4 MOVE next sector=Ship loop — receipt: HIMMEL-8412 (High task, To Do, in v1.1.3, blocked by HIMMEL-8431) moves from v1.1.3 to v1.1.4 under O-v1.1.3-0216 (decision 509, 'moves ok'). That record names HIMMEL-8412 with op move from v1.1.3 to v1.1.4 and covers the request exactly. It is newer than the O-v1.1.3-0113 add and the O-v1.1.3-0170 bypass, so it is the operator's newest word on the key. Its blocker HIMMEL-8431 already moved to v1.1.4 under the same record (R-v1.1.3-2506), so the chain stays together. The class is next. This is not an emergency placement. R-v1.1.3-1491 is in effect for the key in v1.1.3, so this supersedes it.
Authority: operator O-v1.1.3-0216. Audit copy; the release ledger is the record.
