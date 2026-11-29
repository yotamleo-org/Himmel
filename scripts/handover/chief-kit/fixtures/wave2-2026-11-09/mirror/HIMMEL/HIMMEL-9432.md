---
key: "HIMMEL-9432"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-06T15:08:48.179+0100"
updated: "2026-11-24T18:01:46.606+0100"
resolution: null
resolved: null
sector: "Quality & proof"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9012","relates to HIMMEL-10591"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9432.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9432: Quality & proof: the no-checkout review is proved on a real outside PR

## Description

Impact
Internal: the no-checkout review route has only been proved against stubs, not against a real outside PR.
What
Run the route once on a real open PR by an allowlisted outside author and paste the evidence: ready-check item 16b passes at the reviewed head and fails at a later head with no new round.
Why
The DoD of HIMMEL-9012 asks for one real run with its ledger row. That run needs critic-panel.sh --pin-ref (the pin ticket), so it could not happen in the first slice, and no ledger row was written by hand. Follow-up of HIMMEL-9012.
Plan
1. After the pin ticket merges, find an open PR by a listed author, or tell the chief there is none.
2. Run the full --pr round and run ready-check.sh item 16b at that head; push or find a later head and run it again.
3. Paste both outputs and the ledger row on HIMMEL-9012.
DoD
- Item 16b prints PASS at the reviewed head and FAIL at a later head, pasted on HIMMEL-9012.
- The ledger row for the round names the PR, its head and its head branch.
Proof
Two pasted ready-check lines from bash scripts/handover/chief-kit/ready-check.sh <pr> on one real open PR by a listed outside author: [PASS] 16b. a full review round is recorded at <h7> on <branch> at the reviewed head, and [FAIL] 16b at a later head with no new round (the later head is pushed by the author or found on a second head of the same PR). The ledger row of the round, pasted, names the PR number, the full head sha and the head branch. All three are pasted on HIMMEL-9012. If no open PR by a listed author exists when the pin ticket (HIMMEL-9431) has merged, the worker sends the chief a FINDING and stops: no stub run stands in for it. Comment R11 on this ticket says the allow rules are exact literals and the --pr forms have no rule yet (the lane plugin profiles hold only the panel-first-pass rule, none for the outside-PR check script), so the first attempt may be denied; the denial is reported to the chief and not reshaped. Comment R10 notes the HIMMEL-9012 DoD says item 4 while this ticket covers 16b only; the pasted evidence names 16b.
Agent detail
Writes: no code. This is a live run whose evidence is pasted on HIMMEL-9012. If the run is denied for want of an allow rule, the rule lands in a separate ticket on the lane plugin profiles and their test, not here. Plan: HIMMEL-9050 plan, B2 task 9 (live proof). Blocked by the critic-panel.sh --pin-ref follow-up (HIMMEL-9431), which waits on the HIMMEL-8992 PR.

## Comments

### Yotam Leopold — 2026-11-06T15:39:44.316+0100

[release-ruling R-v1.1.3-3027] RULING R-v1.1.3-3027 Q-v1.1.3-3125 INTAKE HIMMEL-9432 none backlog→backlog BACKLOG backlog sector=Quality & proof — defer:follow-up of a v1.1.3 parent with no shown need, no v1.1.4 tie and no operator record: RM ruling with no membership change: the request to place HIMMEL-9432 in v1.1.4 is refused. It is a Medium task in To Do with no fixVersion and no blockers. Its only stated tie is that it follows up HIMMEL-9012, which the evidence reports as In Progress and which O-v1.1.3-0214 places in v1.1.3. The chain therefore runs to v1.1.3 or to the backlog, not to v1.1.4, and a frozen v1.1.3 is no reason to send a follow-up of its own member to the next version. The evidence claims no remainder and shows no blocks link. No O- record names HIMMEL-9432. A Medium task with no red main run or merged-PR regression does not meet O-v1.1.3-emergency. The operator wants v1.1.3 finished before v1.1.4 work starts (O-v1.1.3-0101, O-v1.1.3-0204), and decision 632 keeps follow-ups in the backlog unless they block a bucket ticket or are critical, a regression or a broken flow (O-v1.1.3-0268). This follows R-v1.1.3-3010 and R-v1.1.3-3021. The chief has two routes: (1) re-request an add to v1.1.3 on ground chain:HIMMEL-9012, showing that the parent cannot close without this ticket; (2) bring an O- record naming HIMMEL-9432 with its placement. Op none: nothing is written to Jira, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-06T15:43:48.058+0100

From judge TD-j4847-1 (NO-GO at b2cb5592, PR 4847). These belong to the live proof:
- R10: the HIMMEL-9012 DoD says item 4; this ticket covers only 16b.
- R11: allow rules are exact literals, and the --pr forms have no rule yet.

### Yotam Leopold — 2026-11-07T16:01:59.578+0100

[release-ruling R-v1.1.3-3161] RULING R-v1.1.3-3161 Q-v1.1.3-3262 INTAKE HIMMEL-9432 add backlog→v1.1.3 ADMIT current sector=Quality & proof — chain:HIMMEL-9012: RM ruling: HIMMEL-9432 is added from backlog to v1.1.3. This is route (1) offered by R-v1.1.3-3027: a re-request to v1.1.3 on the chain of HIMMEL-9012. HIMMEL-9012 is a v1.1.3 member under O-v1.1.3-0214 (decision 497), and O-v1.1.3-0216 kept it there. The request now states the need: the partial merge of PR 4847 deferred part of HIMMEL-9012's scope to this ticket. A remainder that the parent cannot close without blocks a bucket ticket. That meets the exception in decision 632 (O-v1.1.3-0268) and O-v1.1.3-0102. This follows R-v1.1.3-3136. These reasons take the ticket past the older O-v1.1.3-0067 stop for this key only. HIMMEL-9432 is a Medium task in To Do with no fixVersion and no blockers. Limit of the evidence: the evidence is empty. The remainder claim rests on the request alone, and no blocks link is shown. O-v1.1.3-0214 names HIMMEL-9012, not this key, so authority is rm. If HIMMEL-9012 can close without this ticket, the chief can request a REVERSION with that evidence. R-v1.1.3-3027 was op none and placed nothing, so this ruling supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.
