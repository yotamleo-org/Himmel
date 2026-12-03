---
key: "HIMMEL-9625"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["core","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-08T04:53:53.331+0100"
updated: "2026-11-11T02:28:56.082+0100"
resolution: "Done"
resolved: "2026-11-11T02:28:56.065+0100"
sector: "Visibility"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9609"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9625.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9625: Visibility: refused worker launches show on Tool health by cause

## Description

Impact
The worst himmel bus failure this week does not appear on the Tool health page at all. 18 worker launches were refused because the bus rejected the session name, and the page showed none of them. The operator sees a 26 percent bus read failure rate, which is mostly harmless, and misses the refusals that actually stop workers.
What
Refused launches show on the Tool health page, counted by cause (bus register failed, brief lint, usage preflight and the like).
Why
Follow-up of HIMMEL-9609 (specs/audits/VE-tool-health-bus-2026-11-08.md, finding F1b). The page reads only tool calls from session transcripts (eval-runs.jsonl, leg-failures.jsonl). A refused launch never becomes a session. Evidence: 18 of 539 files under /run/user/1000/himmel-chief/gen-briefs/*.launch.out carry "bus register failed ... invalid session name", 11-04 to 11-08 (7 on 11-07, 2 on 11-08). These files live in /run and are lost on reboot.
Plan
1. scripts/handover/chief-kit/headed-arm-worker.sh appends one JSON row per refused launch (time, session name, cause class, first error line) to a ledger under ~/.himmel/.
2. tool-health.mjs reads it and returns a launches-refused block. tool-health.js shows it beside the bus rows.
3. RED rows: test-headed-arm-worker.sh (a refused launch writes the row), tool-health.test.ts (the block counts it).
DoD
- Both RED rows fail before and pass after.
- After a refused launch on the station, the page shows it within one refresh.
Proof
- RED case: a scripts/handover/chief-kit/test-headed-arm-worker.sh row makes a launch refuse (bus register failed) and expects one ledger row under ~/.himmel/; on the base no row is written (the row fails), at the head it is.
- RED case: a scripts/config-ui/tests/tool-health.test.ts row feeds that ledger and expects the launches-refused block to count it by cause; it fails on the base and passes at the head.
- Negative control: a launch that succeeds writes no ledger row, and the bus read rows on the page are unchanged.
- Live check: after one refused launch on the station, a screenshot of the Tool health page showing it within one refresh, pasted on this ticket.
Agent detail
Files: scripts/handover/chief-kit/headed-arm-worker.sh, scripts/handover/chief-kit/test-headed-arm-worker.sh, scripts/eval/worker-digest/tool-health.mjs, scripts/config-ui/public/tool-health.js, scripts/config-ui/tests/tool-health.test.ts. The name-length fix itself is HIMMEL-9537 / HIMMEL-9325, not this ticket.

## Comments

### Yotam Leopold — 2026-11-08T05:09:38.534+0100

[release-ruling R-v1.1.3-3249] RULING R-v1.1.3-3249 Q-v1.1.3-3352 INTAKE HIMMEL-9625 none backlog→backlog BACKLOG backlog sector=Visibility — defer:operator record places the key in v1.1.3, not v1.1.4: RM ruling, no membership change. The request to place HIMMEL-9625 (Medium task, core, follow-up of v1.1.3 member HIMMEL-9609) in v1.1.4 is refused. O-v1.1.3-0350 (decision 840) names HIMMEL-9625 with op add from backlog to v1.1.3. The chief should re-request an add to v1.1.3 citing that record. Op none, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-09T03:04:21.801+0100

[release-ruling R-v1.1.3-3327] RULING R-v1.1.3-3327 Q-v1.1.3-3433 INTAKE HIMMEL-9625 add backlog→v1.1.3 ADMIT current sector=Visibility — receipt: Operator ruling. HIMMEL-9625, a Medium task in To Do with no fixVersion, is added from backlog to v1.1.3 under O-v1.1.3-0350 (decision 840). That record names HIMMEL-9625 with op add from backlog to v1.1.3, so it covers this request exactly. This is the re-request R-v1.1.3-3249 asked for. R-v1.1.3-3249 was op none, and no ruling or baseline is in effect for the key in v1.1.3, so this supersedes nothing.
Authority: operator O-v1.1.3-0350. Audit copy; the release ledger is the record.
