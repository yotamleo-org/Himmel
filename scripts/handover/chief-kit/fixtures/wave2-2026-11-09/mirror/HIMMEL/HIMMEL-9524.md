---
key: "HIMMEL-9524"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["core","core-path","phase:design","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T07:17:46.900+0100"
updated: "2026-11-14T19:36:41.982+0100"
resolution: "Done"
resolved: "2026-11-14T19:36:41.224+0100"
sector: "Cost & efficiency"
links:
  blocks: ["HIMMEL-9972"]
  blocked_by: []
  relates: ["relates to HIMMEL-9516","relates to HIMMEL-9972"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9524.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9524: Cost & efficiency: the suite evidence check accepts CI proof for an unchanged JS/TS suite

## Description

Impact
Workers still run most JavaScript and TypeScript test suites on the station, because the merge check has no way to see that CI ran them. In the last 7 days 3,193 of the 4,098 suites workers ran locally were JS/TS (905 were shell), and 133 of 158 PR heads ran more than 5 suites locally (median 15, most 173). The same few suites repeat: chief-route.test.ts on 102 heads, cloud-route.test.mjs on 101, settings-allow.test.mjs on 98. Each run adds station load that starved the chief tick and slowed guards on 11-07.
What
The suite evidence check (ready-check item 19) accepts CI's proof for a JS/TS suite, the way it does for a shell suite, so a worker can leave an unchanged JS/TS suite to CI.
Why
Follow-up of HIMMEL-9516 (a worker runs locally only the suite it changed). That ticket moves every shell suite CI runs off the station, but cannot move JS/TS ones: item 19 reads CI's proof only as an exact ran 0 <path> line in the shell-unit manifest, and CI writes no such line for a JS/TS suite. A JS/TS suite handed to CI would fail item 19 as proven nowhere. The ready-check script is a core file, so it is outside that PR.
Plan
1. Find how CI runs the JS/TS suites (impacted-suites.sh --runner reads the map from ci.yml) and make each CI job write one manifest line per suite it ran, in the same shape as the shell manifest or a sibling artifact.
2. Teach scripts/handover/chief-kit/ready-check.sh item 19 to read that line as CI proof for a JS/TS suite at the PR head.
3. Let impacted-suites.sh --check accept = CI for an unchanged JS/TS suite that CI runs (today it refuses with "not a test-*.sh: no per-suite CI proof").
4. Update the step 3.6 text and validation-gates.md so JS/TS follows the same rule as shell.
DoD
- Item 19 passes an impacted JS/TS suite on CI's proof alone when the PR did not change it.
- A JS/TS suite the PR changed still needs the local run and its failing-first proof.
- A JS/TS suite CI does not run still needs a named reason and a local run.
- A typical PR runs 5 or fewer suites locally, JS/TS included.
Proof
Test output showing a fixture PR with an unchanged impacted JS/TS suite passes item 19 from a CI manifest line, and fails it when the line is missing; the 7-day local count before and after pasted here.
Agent detail
Core paths: scripts/handover/chief-kit/ready-check.sh (item 19, around lines 2060 to 2170); also scripts/cr/impacted-suites.sh (the JS/TS refusal near line 1448), scripts/ci/run-shell-tests.sh and the CI workflow that runs the JS/TS suites. Needs a signed spec or operator bypass for the core file, and a trust-reviewed GO. Measure source: the impacted rows in the CR ledger (cr-critic-scores.jsonl, local_pass), newest ok row per branch and head, 10-31 to 11-07.

## Comments

### Yotam Leopold — 2026-11-07T07:37:17.059+0100

[release-ruling R-v1.1.3-3136] RULING R-v1.1.3-3136 Q-v1.1.3-3237 INTAKE HIMMEL-9524 add backlog→v1.1.3 ADMIT current sector=Cost & efficiency — chain:HIMMEL-9516: RM ruling: HIMMEL-9524 is added from backlog to v1.1.3, not to the v1.1.4 the request names. The request and evidence state that this ticket holds the remainder of HIMMEL-9516 and that the parent cannot close without it. HIMMEL-9516 is a v1.1.3 member under O-v1.1.3-0321 and R-v1.1.3-3125. Placing its remainder in v1.1.4 would leave a v1.1.3 member unable to reach a terminal state until the next version, and the operator wants v1.1.3 finished before v1.1.4 work starts (O-v1.1.3-0101, O-v1.1.3-0204). The operator's standing word is that a blocker of a version item is fixed in the current version (O-v1.1.3-0102), and decision 632 lets a follow-up leave the backlog when it blocks a bucket ticket (O-v1.1.3-0268). These reasons take the ticket past the older O-v1.1.3-0067 stop for this key only. This follows R-v1.1.3-3111. It is a Medium task in To Do with no fixVersion and no blockers. Its core and core-path labels are untouched: this ruling places the ticket and clears no spec requirement. Limit of the evidence: the remainder claim rests on the request and its evidence flag, with no blocks link shown, and no O- record names this key, so authority is rm. If HIMMEL-9516 can close without this ticket, the chief can request a REVERSION with that evidence, or bring an O- record placing it elsewhere. No ruling or baseline in this input is in effect for this key and version, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-07T07:59:59.259+0100

Added from PR 4899 (HIMMEL-9516), trust judge TZ-j4899-1. The "a typical PR runs 5 or fewer suites locally" claim holds only after this ticket lands: until item 19 reads a CI proof for JS/TS suites, every impacted JS/TS suite is a LOCAL line of impacted-suites.sh --plan (replay of 75 branches: median 14 local runs per PR after PR 4899, 2 after this ticket).
PR 4899 already softened its docs; when this ticket lands, check that each of these lines reads true and says the JS/TS rule is gone:
- docs/internals/validation-gates.md, item 19 intro ("A JS/TS suite has no per-suite CI proof yet ... only then does a typical PR plan 5 or fewer LOCAL lines")
- docs/handover/worker-brief-template.md, item 3 Tests ("JS/TS suites stay local until item 19 reads a CI proof for them")
- scripts/cr/pr-check-ref/33-step3-impacted.md, the paragraph after the plan command ("Once a follow-up gives item 19 a CI proof for JS/TS suites ...")
- scripts/cr/impacted-suites.sh, the --plan header text and the not a test-*.sh: a JS/TS suite has no per-suite CI proof reason in the plan block, plus the same refusal text in --check.
Also in scope here: the failing-first proof that --plan prints for a changed suite is an instruction, not a gate; no check reads it.

### Yotam Leopold — 2026-11-07T08:59:42.841+0100

WORKER N6217 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress
