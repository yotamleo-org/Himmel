---
key: "HIMMEL-9423"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["phase:last-step","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-06T14:02:21.143+0100"
updated: "2026-11-28T16:44:10.727+0100"
resolution: "Done"
resolved: "2026-11-28T16:44:09.940+0100"
sector: "Planning & tracking"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9419","relates to HIMMEL-9459","relates to HIMMEL-9465"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9423.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9423: Planning & tracking: the bridge chat cannot send a spec page around the critic check

## Description

Impact
The bridge chat can still send the operator a spec page with no critic check. A hand-built .html copied into outgoing/ with its own document_path line carries no link to its spec, so the HIMMEL-9419 send-time check never sees it. Decision 700 is not structurally enforced on this route.
What
A spec or plan page reaches the operator only through the chief's send-file, on every route, while the bridge can still send its ordinary reports.
Why
Operator decision 700. HIMMEL-9419 ruled this route out of its PR (ruling B(ii)) because the direct fix also stops the bridge sending reports.
Plan
1. Ruling first, on how to tell a report from a spec page. The named upgrade, flushOutboxes in scripts/telegram/poller.ts refusing any document_path that send-file did not write, stops bridge reports too, so it is not adopted as written.
2. Build the ruled check.
3. Change the bridge prompt, scripts/telegram/run-prompt.md:22 and scripts/telegram/run.ts:164, to say a spec or plan page goes by the chief's send-file.
DoD
- A hand-built spec page placed in outgoing/ with its own document_path line is not delivered, and the refusal names the send-file route.
- A bridge report still reaches the operator.
- A page sent by send-file is still delivered.
Proof
Suite rows for each DoD line, failing on main and passing at the head, plus one real run on the station bridge with a throwaway page, with its log line pasted here.
Agent detail
Remainder of HIMMEL-9419, worker N4951. Files: scripts/telegram/poller.ts, scripts/telegram/run-prompt.md, scripts/telegram/run.ts.

## Comments

### Yotam Leopold — 2026-11-06T14:16:15.857+0100

[release-ruling R-v1.1.3-3019] RULING R-v1.1.3-3019 Q-v1.1.3-3117 INTAKE HIMMEL-9423 add backlog→v1.1.3 ADMIT current sector=Planning & tracking — chain:HIMMEL-9419: RM ruling: HIMMEL-9423 is added from backlog to v1.1.3 on the dependency chain to HIMMEL-9419, and the requested v1.1.4 is refused. HIMMEL-9419 is a v1.1.3 member under O-v1.1.3-0296 and R-v1.1.3-3015, and the evidence reports it In Progress. The request and its evidence (remainder true) say this ticket holds the parent's remainder and that the parent cannot close without it; HIMMEL-9422 carries the same claim and is ruled in this batch. Placing it in v1.1.4 would leave a v1.1.3 member unable to close until later work is done, and a frozen v1.1.3 is no reason to send a follow-up of its own member to the next version. The operator's standing word is that a blocker of a version item is fixed in the current version (O-v1.1.3-0102), v1.1.3 finishes before v1.1.4 work starts (O-v1.1.3-0101, O-v1.1.3-0204), and decision 632 lets a follow-up leave the backlog when it blocks a bucket ticket (O-v1.1.3-0268). These reasons take the ticket past the older O-v1.1.3-0067 stop for this key only, as in R-v1.1.3-2988. The ticket is a Medium task in To Do with no fixVersion and no blockers. Limit of the evidence: this input shows no blocks link, so the remainder rests on the request. If the remainder can in fact be deferred without holding the parent, the chief can request a REVERSION with that evidence or bring an O- record. No O- record names HIMMEL-9423, so authority is rm. This is not an O-v1.1.3-emergency placement, because the priority is Medium and no red main run or merged-PR regression is shown. No ruling or baseline in this input is in effect for this key, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-06T20:52:36.963+0100

WORKER N6433 (wrapped)
PRs: none
Jira status: To Do
last move: In Progress -> To Do
Remainder owner: chief step

### Yotam Leopold — 2026-11-06T23:33:18.847+0100

PR #4866 (yotamleo-org/Himmel) merged @ 3b66d6b41013a7421a97e70d905e40ada2a7a635 as a partial merge; the ticket is not complete. Remaining: the one real run on the station bridge with a throwaway page, its log line pasted on HIMMEL-9423. The station bridge runs merged code, so the chief runs it after this PR merges and the station updates; this PR merges with --contract no, no Jira transition, and the chief closes HIMMEL-9423 on that run.

### Yotam Leopold — 2026-11-06T23:33:41.128+0100

PR 4866 merged to main as b8b8dd008a2d64ae4cd620de06c0b06e083a8fbf (head 3b66d6b41013a7421a97e70d905e40ada2a7a635), with no Jira transition: this ticket stays open for the station bridge run with a throwaway page, which the chief runs after the station update.
The route for a page the operator asks for before its critics pass (operator decision 725, "by request") is HIMMEL-9465. The hook that stops a bridge session hand-writing the send-file tag is HIMMEL-9459.

### Yotam Leopold — 2026-11-08T23:28:26.638+0100

HOST proof run (N5523, 2026-11-08), merged poller at main 632fef191, throwaway dir, stubbed send and sendDoc, no token, no network. The VM run (decision 853) is still owed; the real-station run follows it.
- Case 1, hand-built spec.html with its own document_path line: PASS (HOST). Not delivered; notice: ⚠️ spec.html was not sent: a spec or plan page reaches the operator only through the chief's send-file, which checks its critics first. A bridge report goes as .txt, .pdf, .png, .csv or .json, or as plain text.
- Case 2, bridge report: PASS (HOST) for .txt (DOC chat=5 .../report.txt). A .md report is refused with the same notice: by design (poller.ts:1077 refuses .html .htm .md .markdown without the send-file tag). So "a bridge report still reaches the operator" holds for .txt .pdf .png .csv .json and plain text only. Operator may veto.
- Case 3, page through sendFileViaOutbox: PASS (HOST). DOC chat=5 .../sent.html caption=via send-file sha256=33f85899d7d45637595f41cd144c94e26876dcd9fea2311e0ebc20d905873018.
- RED control, parent of PR 4866 (5da6af096): the hand-built page is delivered: DOC chat=5 .../spec.html caption=the spec sha256=none.
Proof file: specs/audits/HIMMEL-9423-vm-proof-2026-11-08.md in the state repo bucket. No transition.

### Yotam Leopold — 2026-11-08T23:36:04.681+0100

VM proof run (N5523b, 2026-11-08): the merged poller at main 632fef191 (origin/main at the time) on himmel-ar-1, a clone of ubuntu_new@suite-ready-v4, launched with HIMMELVMAR_LIVE=1. Same driver as the HOST run, stubbed send and sendDoc, no token and no .env on the guest. The clone is powered off.
- Case 1, hand-built spec.html with its own document_path line: PASS (VM). Not delivered; the notice names spec.html and send-file.
- Case 2, bridge report: PASS (VM) for .txt (DOC .../report.txt). A .md report is refused with the same notice, by design (poller.ts:1077, the DIFF NOTE from the HOST run holds on the guest).
- Case 3, page through sendFileViaOutbox: PASS (VM). DOC .../sent.html caption=via send-file sha256=33f85899d7d45637595f41cd144c94e26876dcd9fea2311e0ebc20d905873018, the same hash as the HOST run.
- RED control, parent of PR 4866 (5da6af096): PASS (VM). All four files delivered as DOC, spec.html included, no sha256 on any.
The real-station run (production bot) stays with the chief. Proof file: specs/audits/HIMMEL-9423-vm-proof-2026-11-08.md in the state repo bucket. No transition.
