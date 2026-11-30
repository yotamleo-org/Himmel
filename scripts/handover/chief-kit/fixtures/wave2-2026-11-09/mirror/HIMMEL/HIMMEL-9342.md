---
key: "HIMMEL-9342"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["phase:last-step","residual","standalone"]
fixVersions: []
parent: null
created: "2026-11-05T21:09:46.005+0100"
updated: "2026-11-23T21:05:27.779+0100"
resolution: null
resolved: null
sector: "Cost & efficiency"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9182","relates to HIMMEL-9461","relates to HIMMEL-9850"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9342.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9342: Cost & efficiency: a detached tick refresh adds no CPU to the tick that harvests it

## Description

Impact
A chief tick that harvests a detached refresh (the himmel-doctor run, the 300 s resume scan, the ci-guardrail slice) is timed at 17 to 27 CPU-s, against 10 to 12 CPU-s for the same tick when no refresh is due. A timed tick.sh run counts the CPU of children it reaped, so the HIMMEL-9182 goal (under 20 s of CPU per run) holds for the tick's own work but not for a tick that harvests a refresh. The tick-timeout symptom behind HIMMEL-9182 (78 of about 116 tick-fails were tick-timeout:120s) was neither reproduced nor fixed by PR 4790.
What
Keep a detached refresh's CPU out of the tick that launches it, so one timed tick reads its own work only. Then show that a real tick, with the refreshes and the pool scan live, finishes inside the 120 s waiter limit at load 17 or more.
Why
Measured 2026-11-05 on this station (7-worker fleet copy, pool launch off): the tick's own work is 9.8 CPU-s after the HIMMEL-9182 change, and 25 to 27 CPU-s on the first tick of a fresh chief doc, where the doctor, resume-scan and ciguard refreshes are all due. The ticket's 62 CPU-s and a 76 CPU-s first-ever cold tick are cause not measured. Every PR 4790 timing held the refreshes and the pool launch off, and the base already passed such a run at 36 s at load 17.2, so those runs have no RED control for the timeout. The 482 CPU-s pool scan itself (detached, once per 600 s per chief doc) is owned by HIMMEL-9224 (one core-check per scan) and HIMMEL-9226 (skip when inputs are unchanged), but a tick that launches or waits on it is in scope for the 120 s acceptance below.
Plan
1. Find which detached refreshes finish inside the tick and are reaped by it (ticksectionrefresh, the doctor run near doctor_harvest).
2. Launch each so the tick never becomes its parent, or run it at low priority, keeping the output files and fields unchanged.
3. Re-time three ticks before and after on a copy of a worker doc set, then time a real tick with refreshes and the pool live at load 17 or more.
DoD
- A tick that harvests a doctor run reads under 20 CPU-s in time, three runs with medians and uptime, same fixture before and after.
- A real tick with the refreshes and the pool scan live finishes inside 120 s at load 17 or more; the control is a before count of tick-timeout fails, and the count after must fall.
- Field names diff prints nothing; test-tick.sh, test-tick-fields.sh and test-chief-wait.sh green; CHIEFWAITTICK_TIMEOUT still 120.
Proof
Two timed runs on the real station, each paired with a control. (1) CPU: on a copy of a worker chief doc set where the doctor, resume-scan and ciguard refreshes are all due, run a timed tick.sh three times (for example /usr/bin/time -v bash tick.sh ..., with uptime printed beside each run). Expected: user plus system CPU under 20 s in every run, median recorded. The control is the same fixture on current main, which reads 25 to 27 CPU-s, so the check fails if the refresh CPU still lands in the tick. (2) Timeout: at load 17 or more (uptime shown), time one real tick with the refreshes and the pool scan live. Expected: it finishes inside 120 s wall. The control is the count of tick-timeout:120s tick-fails before the change (78 of about 116 in the audit); the same count taken after a day of ticks must be lower. Also: the field-name diff prints nothing and CHIEFWAITTICK_TIMEOUT is still 120.
Agent detail
Files: scripts/handover/chief-kit/tick.sh, test-tick.sh, test-tick-fields.sh. Remainder of HIMMEL-9182. Prior art: HIMMEL-8934 and the N4779 audit specs/audits/HIMMEL-9182-station-cpu-sources-2026-11-05.md. Two low notes from the PR 4790 judge, no fix there: ticktitlenewest and legforked have no test row for the root filter and the exact-title match; ticktitle_index runs grep -l against -o on a file grep may treat as binary, and its here-string temp file can fail on a full TMPDIR (neither run).

## Comments

### Yotam Leopold — 2026-11-05T21:35:40.533+0100

[release-ruling R-v1.1.3-2907] RULING R-v1.1.3-2907 Q-v1.1.3-3004 INTAKE HIMMEL-9342 none backlog→backlog BACKLOG backlog sector=Cost & efficiency — defer:remainder of a v1.1.3 parent belongs with its parent, not in v1.1.4; no operator record: RM ruling with no membership change: the request to place HIMMEL-9342 in v1.1.4 is refused. HIMMEL-9342 is a Medium task in To Do with no fixVersion and no blockers, labelled residual and standalone. The evidence claims it holds the remainder of HIMMEL-9182, which is In Progress in v1.1.3 and cannot close without it. That is the reason not to place it in v1.1.4: a parent in v1.1.3 could not reach terminal, and READY row 2 would hold the tag. A blocker of a version item is fixed in that version (O-v1.1.3-0100), and the operator wants v1.1.3 finished before v1.1.4 (O-v1.1.3-0101, O-v1.1.3-0204). No O- record names HIMMEL-9342. A Medium task does not meet O-v1.1.3-emergency. This follows R-v1.1.3-2862, which refused v1.1.4 for a remainder and was followed by the add in R-v1.1.3-2882. The ticket stays versionless for now. The chief has two routes: (1) confirm the placement of HIMMEL-9182, since no record in this input places it, and re-request an add to v1.1.3 on ground chain:HIMMEL-9182 with the remainder link shown in Jira; (2) bring an O- record naming HIMMEL-9342 with an add to v1.1.4, together with a ruling on HIMMEL-9182. Op none: nothing is written to Jira, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-05T21:42:45.542+0100

Added from the HIMMEL-9182 judge round on PR 4790 (judge SF-j4790-1, chief ruling).
Acceptance added (the ticket excluded the pool launch until now): a real tick with the refreshes and the pool scan live finishes inside 120 s at load 17 or more. The control is a before count of tick-timeout fails (78 of about 116 tick-fails were tick-timeout:120s in the audit); the same count after the change must fall. A run that holds the refreshes and the pool off proves nothing here: the base already passed such a run at 36 s at load 17.2, so it has no RED control.
Also in scope of this ticket: the ticket's 62 CPU-s and the 76 CPU-s I timed once are cause not measured. The 25.8 to 27.3 CPU-s cold-tick figures in PR 4790 were measured with the pool launch off.
Two low notes from the judge (no fix in PR 4790):
- tick.sh tick_title_newest / leg_forked: the root filter and the exact-title match have no test row.
- tick.sh tick_title_index: grep -l against -o on a file grep treats as binary, and the here-string temp file can fail on a full TMPDIR. Neither was run.
completes-ticket stays no for HIMMEL-9182; this ticket holds the remainder.

### Yotam Leopold — 2026-11-06T03:34:36.156+0100

[release-ruling R-v1.1.3-2950] RULING R-v1.1.3-2950 Q-v1.1.3-3046 INTAKE HIMMEL-9342 add backlog→v1.1.3 ADMIT current sector=Cost & efficiency — chain:HIMMEL-9182: Operator ruling: HIMMEL-9342 is added from backlog to v1.1.3 under O-v1.1.3-0281 (decision 667), whose key, op and versions cover this request exactly. It is a Medium task in To Do with no fixVersion and no blockers, requested as the remainder of HIMMEL-9182, which is why the ground is the chain. No record in this input places HIMMEL-9182 and the evidence is empty, so the placement rests on the operator record, not on that chain. This word takes the ticket past the older O-v1.1.3-0067 stop for this key only. It is not an O-v1.1.3-emergency placement, because the priority is Medium and no red main run or merged-PR regression is shown. R-v1.1.3-2907 was op none and placed nothing, so this supersedes nothing.
Authority: operator O-v1.1.3-0281. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-06T14:09:50.094+0100

WORKER N6434 (wrapped)
PRs: none
Jira status: To Do
last move: In Progress -> To Do
Remainder owner: chief by 2026-11-20

### Yotam Leopold — 2026-11-06T16:44:06.166+0100

PR 4848 (head 9dad5e404971f5fd793d1ad9439043070145bd99) keeps the CPU of four detached refreshes out of the tick that harvests them: the doctor run, the resume scan, the ci-guardrail slice and the pool snapshot, all started through tick_detach.
Remaining work on this ticket: two detached launches in tick.sh stay reapable and untimed. The dependabot sweep launch (a subshell the tick backgrounds, around tick.sh:2565 to 2570) and the plan-index refresh launch (around tick.sh:2781). A sweep or refresh that ends while the tick runs still lands its CPU in that tick's time. Neither is covered by a row.
Also remaining: the 120 s margin. A real tick with the pool scan live finished in 107 s at a start load of 15.37 (base 106 s), so the margin is thin, and the count of tick-timeout:120s tick-fails after a day of ticks has not been taken.

### Yotam Leopold — 2026-11-06T17:22:27.362+0100

PR #4848 (yotamleo-org/Himmel) merged @ 9dad5e404971f5fd793d1ad9439043070145bd99 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9342 stays open. Two detached launches stay reapable and untimed (the dependabot sweep launch and the plan-index refresh launch in tick.sh); the count of tick-timeout:120s tick-fails after a day of ticks has not been taken (audit before: 78 of about 116); the 120 s margin of a real tick under load is thin (107 s measured).

### Yotam Leopold — 2026-11-07T01:07:26.201+0100

PR #4868 (yotamleo-org/Himmel) merged @ 68ab94e3e1efff801cbd83440d2a24ce532dfda8 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9342 stays open. The timed load-17 tick run, the count of tick-timeout:120s fails after a day of ticks and the thin 120 s margin of a real tick are not taken in this PR.

### Yotam Leopold — 2026-11-07T01:07:55.197+0100

PR #4868 squash-merged to main as fb589dc68d257680c47ed824c9961f58722aa17e (head 68ab94e3). The dependabot sweep launch and the plan-index refresh launch now go through tick_detach, so neither lands its CPU in the tick that reaps it (RED rows +2435 ms and +2614 ms on main, passing at the head; printed fields unchanged, 34 vs 34). Ticket stays In Progress: the timed load-17 run, the day of tick-timeout:120s counts and the 120 s margin stay with the chief.
