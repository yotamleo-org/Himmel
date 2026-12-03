---
key: "HIMMEL-9623"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["phase:last-step","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-08T04:53:39.512+0100"
updated: "2026-11-14T11:15:31.060+0100"
resolution: "Done"
resolved: "2026-11-11T02:35:33.973+0100"
sector: "Visibility"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9609"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9623.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9623: Visibility: every guard refusal on Tool health names the guard that made it

## Description

Impact
The Tool health page hides which guard refused about 1,100 calls a week. They all show as one "other" row, so the operator cannot see that the bus-store guard, the chief inline guard or the repeat guard are the ones costing turns.
What
Every guard refusal on the Tool health page is credited to the guard that made it, also when the refusal text does not start with "<hook name>:".
Why
Follow-up of HIMMEL-9609 (Tool Health re-audit, specs/audits/VE-tool-health-bus-2026-11-08.md, finding F2). The digest names a refusal from the first word: after the hook prefix (scripts/eval/worker-digest/worker-digest.ts:488-491). Refusals that open with other words fall through to denied/other. In transcripts from 11-02 to 11-08, 1,127 PreToolUse refusals did not resolve to a hook name. The ones that are not the context guard group as: chief inline guard ("You are a CHIEF session running a long chief-kit script", about 327), guard-unwrap 114, guard-bus-store ("bus store-deny:", 117), guard-identical-denied-retry ("Refusing a repeat", 78), guard-empty-expansion 59, guard-agent-model ("agent-model-deny:", 33), and the hook-integrity pin ("run-hook-with-bash: DENY <hook>.sh", about 50). The page's 7-day rollup shows denied/other = 833.
Plan
1. In worker-digest.ts deniedSub, when the first word is not a hook name, look the refusal up in a small table of fixed openings, each mapped to its hook (bus store-deny → guard-bus-store, agent-model-deny → guard-agent-model, Refusing a repeat → guard-identical-denied-retry, run-hook-with-bash: DENY X.sh → X, and so on), or use the chain-log member the digest already reads.
2. Add RED rows to scripts/eval/worker-digest/test-worker-digest.sh, one per opening, with fixtures taken from real refusal texts.
3. A control row: a refusal no guard claims stays denied/other.
DoD
- test-worker-digest.sh has one row per listed opening, failing before the change and passing after.
- A digest rerun over 7 days shows denied/other below 100 (it is 833 now).
Proof
- RED: the new one-row-per-opening cases in scripts/eval/worker-digest/test-worker-digest.sh fail on main (each refusal text lands in denied/other).
- GREEN: the same cases pass after the change; the control row (a refusal no guard claims) stays denied/other before and after.
Agent detail
Files: scripts/eval/worker-digest/worker-digest.ts, scripts/eval/worker-digest/test-worker-digest.sh, fixtures under scripts/eval/worker-digest/fixtures/. Evidence script and counts: the audit report above. Suites: test-worker-digest.sh, scripts/config-ui/tests/tool-health.test.ts.

## Comments

### Yotam Leopold — 2026-11-08T05:09:33.538+0100

[release-ruling R-v1.1.3-3247] RULING R-v1.1.3-3247 Q-v1.1.3-3350 INTAKE HIMMEL-9623 none backlog→backlog BACKLOG backlog sector=Visibility — defer:operator record places the key in v1.1.3, not v1.1.4: RM ruling, no membership change. The request to place HIMMEL-9623 (Medium task, follow-up of v1.1.3 member HIMMEL-9609) in v1.1.4 is refused. O-v1.1.3-0350 (decision 840) names HIMMEL-9623 with op add from backlog to v1.1.3. A v1.1.4 placement contradicts it. A frozen v1.1.3 parent is no reason to send the follow-up to the next version. The chief should re-request an add from backlog to v1.1.3 citing O-v1.1.3-0350, which covers it exactly. Op none, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-08T05:23:24.660+0100

[release-ruling R-v1.1.3-3260] RULING R-v1.1.3-3260 Q-v1.1.3-3364 INTAKE HIMMEL-9623 add backlog→v1.1.3 ADMIT current sector=Visibility — receipt: Operator ruling: HIMMEL-9623 (Medium task, To Do, no fixVersion; Tool health page misattributes about 1,100 guard refusals, audit F2) is added from backlog to v1.1.3 under O-v1.1.3-0350 (decision 840: re-audit Tool Health and fix what it finds). That record names HIMMEL-9623 with op add, backlog to v1.1.3, so it covers this request exactly. It is newer than the O-v1.1.3-0067 stop and lifts that stop for this key. This is the re-request R-v1.1.3-3247 asked for. That ruling was op none, and the key is in no baseline, so nothing is in effect for the key in v1.1.3 and this supersedes nothing.
Authority: operator O-v1.1.3-0350. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-08T05:33:56.252+0100

WORKER N5624 (wrapped)
PRs: none
Jira status: In Progress
last move: To Do -> In Progress

### Yotam Leopold — 2026-11-08T08:23:11.792+0100

PR #4980 (yotamleo-org/Himmel) merged @ b9241dd1798b282b14b718d17f626f6cf37fec8b as a partial merge; the ticket is not complete. Remaining: HIMMEL-9623 stays open for the 7-day rerun check that no refusal still lands in denied/other for a guard this table does not yet name (the chain-log member for every guard is the upgrade path, per the ponytail comment above OPENINGS); HIMMEL-9624 stays open for the same 7-day rerun check; HIMMEL-9629 stays open for the worker-preface "TaskStop EVERY" wrap line, which is not in this PR (the chief files it after the preface PR merges) and for its 7-day rerun check.
