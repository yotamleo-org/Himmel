---
key: "HIMMEL-9137"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["phase:sliced","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-04T17:52:29.750+0100"
updated: "2026-11-14T11:14:56.563+0100"
resolution: "Done"
resolved: "2026-11-11T02:59:04.259+0100"
sector: "Cost & efficiency"
links:
  blocks: []
  blocked_by: []
  relates: ["relates to HIMMEL-9077","relates to HIMMEL-9552","relates to HIMMEL-9812"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9137.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9137: Cost & efficiency: every API-lane caller but the graph pass names an account, and a policy refusal shows in the doctor

## Description

Impact
After HIMMEL-9077 slice A, the release-manager judge runs on the subscription and a decision-525 policy refusal sends no alert. The other callers still ask the API lane for account auto. Each is now refused quietly with no fallback. The PR critic then reports a silent SKIP instead of a broken critic, and the crystallizer, backfill, luna graph map and end-session wiki gates still accept auto.
What
Every caller except the himmel graph pass names an account (A, B or C) or runs on the subscription. A policy refusal is visible through a doctor WARN. The docs follow decision 525, and a grep test catches any new auto caller.
Why
Operator decision 525 (2026-11-04): nothing reaches the API lane by auto except the himmel graph semantic pass. This is the remainder of HIMMEL-9077, slice B: plan tasks T5, T6a, T6b, T8, T9, T10 and T11 (T3 and T4 merged in #4763, T7 is HIMMEL-9305). HIMMEL-9077 cannot close without it.
Plan
1. T3: scripts/lib/llm-backend.sh gains llm_backend_api_account_ok (A, B or C) and llm_backend_api_ready_graph; api-credit-state.mjs exports ACCOUNTS; only graph-cadence.sh calls the graph form.
2. T4: crystallize-note, backfill-sessions, steering-cull-cadence and the docs-review eval name an account, never auto.
3. T5 (after HIMMEL-9069): the luna graph map drops auto and arm --with-luna-semantic needs --api-account A|B|C.
4. T6a: critic-first-pass.sh maps the launcher's policy marker line (claude-api: policy refusal (decision 525)) to BROKE, never rc 5 SKIP.
5. T6b (after HIMMEL-9071): the headed-arm-worker.sh WORKER_SESSION_API_LANE seam (lines 1511-1516) propagates no HIMMEL_API_*.
6. T7 (hook-bypass launch): the end-session-wiki hook gate uses llm_backend_api_ready.
7. T8: new scripts/api-lane/test-auto-callers.sh grep test.
8. T9: a doctor WARN reads api-lane-alerts/policy-refusals.jsonl (last 48 h).
9. T10: docs/internals/api-lane.md, docs/cadences.md, docs/luna/end-session-wiki.md, docs/internals/enforcement.md, docs/internals/graph-cadence.md follow the policy.
DoD
- Each task's RED row goes RED at its base and GREEN at the head, as the plan lists.
- test-auto-callers.sh is green on main: no caller but the graph pass names auto.
- A critic policy refusal is BROKE (rc 1), and the lane-off reviewer set is unchanged.
- The doctor prints one WARN per kind and repo for a recent policy refusal and nothing for an old or missing record.
Proof
The rows are the ones the signed plan specs/plans/HIMMEL-9077-api-lane-callers.md (state repo bucket) lists for the tasks this ticket still owns (T5, T6a, T6b, T8, T9, T10, T11), each RED at its base and GREEN at the head, with no paid call; T3 and T4 are already merged in d8525f9f0 (#4763) so they cannot go RED, and T7 belongs to HIMMEL-9305. T5 (after HIMMEL-9069): scripts/luna/test-graphmap-cadence.sh with the luna payload row inverted and the two --api-account arm rows. T6a: a real-launcher row in scripts/cr/test-critic-first-pass-claude.sh (rc 1 and a BROKE line, never "SKIPPED") and the lane-off reviewer-set row in scripts/cr/test-critic-panel-registry.sh. T6b (after HIMMEL-9071): the inverted seam rows in scripts/handover/chief-kit/test-headed-arm-worker.sh and a new row in scripts/handover/chief-kit/test-headed-arm-worker-env.sh. T8: the new scripts/api-lane/test-auto-callers.sh (the plan creates it; it is not on main yet), RED at base printing the listed auto lines, and GREEN on main only after HIMMEL-9305 (T7) and T10 have landed. T9: the writer-fed rows in scripts/test-himmel-doctor.sh (one WARN for a fresh refusal, none for a line 49 h old, none for no file) with scripts/hooks/test-check-doctor-check-ids.sh green. T10: test-auto-callers.sh prints no docs/ line outside its allowlist. Finally the plan's T11 station step, run by the chief after scripts/jira/dist is rebuilt: one live jira release rm-run adds RULING lines to ~/.himmel/state/tick-rm-run.log, prints no claude-api: line on its stderr, and adds a ~/.himmel/cadence-ledger.jsonl row for worker rm-judge with PROCEED or BANK-STALE; the output is pasted on the ticket.
Agent detail
Spec: specs/designs/HIMMEL-9077-api-lane-callers.md; plan: specs/plans/HIMMEL-9077-api-lane-callers.md (state repo bucket), tasks T3 to T10 and the proposed tickets P1 to P7; the chief may split this into those. Slice A PR adds the refused-policy class and the marker line that T6a and T9 read. Held files: headed-arm-worker.sh (HIMMEL-9071), graphmap-cadence.sh (HIMMEL-9069). T7 edits scripts/hooks/ and needs a hook-bypass launch. Per-account roles stay in HIMMEL-9076. No paid call in any test.

## Comments

### Yotam Leopold — 2026-11-04T20:53:51.322+0100

[release-ruling R-v1.1.3-2677] RULING R-v1.1.3-2677 Q-v1.1.3-2763 INTAKE HIMMEL-9137 none backlog→backlog BACKLOG backlog sector=Cost & efficiency — defer:remainder of a v1.1.3 member; its chain runs to v1.1.3, not v1.1.4, and no operator record defers the parent's scope: RM ruling with no membership change. The placement of HIMMEL-9137 into v1.1.4 is refused. HIMMEL-9137 is a Medium task in To Do with no fixVersion. The evidence says it holds the remainder of HIMMEL-9077, which is In Progress in v1.1.3, and that HIMMEL-9077 cannot close without it. That is a real chain, but it runs to a v1.1.3 member. Placing the remainder in v1.1.4 would leave HIMMEL-9077 unable to reach terminal before the v1.1.3 cut (READY row 2), or would defer part of a v1.1.3 member's scope. No O- record covers either outcome; O-v1.1.3-0233 and O-v1.1.3-0234 concern HIMMEL-9077 slice A and its spec timing, not this ticket. The operator holds that a blocker of a version item is fixed in that version (O-v1.1.3-0100) and wants v1.1.3 finished first (O-v1.1.3-0204). This is the same ruling as R-v1.1.3-2634 and R-v1.1.3-2642. The ticket stays versionless. The chief can re-request it as an add to v1.1.3 on ground chain:HIMMEL-9077 with the blocks link shown, or bring an O- record naming HIMMEL-9137 with an add to v1.1.4 that accepts the deferral. Op none: nothing is written to Jira, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-05T16:18:24.955+0100

[release-ruling R-v1.1.3-2877] RULING R-v1.1.3-2877 Q-v1.1.3-2973 INTAKE HIMMEL-9137 add backlog→v1.1.3 ADMIT current sector=Cost & efficiency — chain:HIMMEL-9077: RM ruling: HIMMEL-9137 is added from backlog to v1.1.3. It is a Medium task in To Do with no fixVersion and no blockers. The request now makes the claim that R-v1.1.3-2677 asked for: this ticket holds slice B of HIMMEL-9077, which is In Progress in v1.1.3, and HIMMEL-9077 cannot close without it. A remainder of a v1.1.3 member belongs in v1.1.3, because a blocker of a version item is fixed in that version (O-v1.1.3-0100). Otherwise READY row 2 would hold the tag. Decision 527 has no O- record, so it authorizes nothing; the chain is the ground. The only records that name HIMMEL-9077 are O-v1.1.3-0233 (a core-bypass) and O-v1.1.3-0234 (a mention), so its v1.1.3 placement rests on the request and on R-v1.1.3-2677. The chief should confirm that placement and add the blocks link from HIMMEL-9137 to HIMMEL-9077 in Jira; the evidence is empty. Class current. This is not an emergency, because the priority is Medium. R-v1.1.3-2677 was op none and placed nothing, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-06T03:06:42.914+0100

WORKER N5942 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress

### Yotam Leopold — 2026-11-06T04:00:00.814+0100

T10 gains three items from PR 4805's judge, added at the chief's request. Line numbers are PR 4805's head 493c78ca.
T10 is no longer docs only: the first two are a code change and a message change. They land after PR 4805, which adds those lines.
- (a) `arm --api-account X` without `--with-luna-semantic` exits 0 with no effect (scripts/luna/graphmap-cadence.sh:516-517; the check at :571 only runs with --with-luna-semantic). Fix: refuse with exit 1, the way scripts/cleanup/steering-cull-cadence.sh:260 already does ("--api-account only applies to ...").
- (b) The remedy at `scripts/luna/graphmap-cadence.sh:1396` prints `--api-account A|B|C`, which a shell reads as pipes when pasted. Fix: print a command that runs as pasted, naming one account, with the others in words.
- (c) `docs/internals/graph-cadence.md:350`: the arm --luna-only --ast-only --with-luna-semantic sentence does not mention the account the command now needs. Fix: add it, also in paste-safe form.
Decision 674: the operator confirmed that the limit on auto stays and nothing is built to remove it.
The full T10 scope is in the spec and plan: specs/designs/HIMMEL-9137-api-lane-callers-remainder.md, specs/plans/HIMMEL-9137-api-lane-callers-remainder.md. Design only until the operator signs.

### Yotam Leopold — 2026-11-06T05:56:19.275+0100

HIMMEL-9305 landed: PR 4814, merge commit fc8e1dd04054e1bfccb8d8deb69a9dbb3b2a7814.
The end-session hook gate (scripts/hooks/end-session-wiki.sh) no longer holds an account list. It sources scripts/lib/llm-backend.sh inside spawn_crystallizer, after the note is written, and asks llm_backend_api_ready.
The exact skip line now written to the hook log (T8):
crystallizer skipped: API lane not ready (llm_backend_api_ready) with HIMMEL_API_LANE=<value>, HIMMEL_API_ACCOUNT=<value>; accepted values: scripts/lib/llm-backend.sh; set them in the launching shell before claude starts
An unloadable library logs crystallizer skipped: llm-backend.sh not loadable and returns 0.
Behaviour:
- Accounts A, B and C reach the crystallizer.
- Account auto with the lane on: one skip line, no crystallizer, whichever backend is asked for (also an explicit CRYSTALLIZE_BACKEND=claude-cli, until HIMMEL-8962 lifts the gate).
- Account auto with the lane off: one skip line.
- Lane on, explicit claude-cli, account C: the crystallizer runs on the subscription (skipped before).
T10 must change these sentences in docs/luna/end-session-wiki.md, beyond its row's account list:
- line 83's quoted skip text, and its claim that a lane-on session spawns the crystallizer;
- line 83's recipe "to force the subscription in a session that has the lane on, export CRYSTALLIZE_BACKEND=claude-cli", which now skips under auto;
- line 83's "The backend rule above holds everywhere";
- line 81's "The subscription path has no lane gate".

### Yotam Leopold — 2026-11-07T18:42:15.697+0100

PR #4929 (yotamleo-org/Himmel) merged @ f998e24d4eb6aae95d063b730b22ac893caf22d8 as a partial merge; the ticket is not complete. Remaining: T6a (plan row 3, opens only after this merges); the bypass row for T6a (row 3a); the chief's ask to the release manager to pull HIMMEL-9279 into v1.1.3 before a second bypass row lands (row 3b); T5, T6b, T8, T9, T10, T11; the follow-ups N1 to N3 below

### Yotam Leopold — 2026-11-07T18:42:54.266+0100

Plan row 2a (the gate fix) landed in PR #4929, merge commit 045d6057c5aabe564bdb84bf83e1c0dc9d31f824. The trust review was UQ-j4929-1. Follow-up HIMMEL-9552 (a base retarget does not re-run CI) is filed. The ticket stays In Progress: T6a's PR can open now.

### Yotam Leopold — 2026-11-08T03:34:12.130+0100

PR #4946 (yotamleo-org/Himmel) merged @ 0547530754f78a69d4c8b8a29e98a9363b1c3237 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9137 plan tasks T6a, T8, T10 and T11 stay with other workers.

### Yotam Leopold — 2026-11-08T03:34:51.855+0100

Plan T9 (doctor check C91-api-policy-refusals) landed in PR #4946, squash merge commit f164a8caa0141d5d74bc659be0e8ae4edef7b4f7 (PR head 0547530754f78a69d4c8b8a29e98a9363b1c3237). The ticket stays In Progress: T6a, T8, T10 and T11 remain with other workers.

### Yotam Leopold — 2026-11-08T23:08:25.900+0100

PR #5030 (yotamleo-org/Himmel) merged @ 0e0a0e5ac02fe5630f914c27f1dfd9bf9ff5bbdc as a partial merge; the ticket is not complete. Remaining: HIMMEL-9137 plan tasks T6a (with the post-T6a api-lane.md critic row, spec C36) and T11, then closing HIMMEL-9077.

### Yotam Leopold — 2026-11-08T23:09:09.067+0100

Plan T8 (scripts/api-lane/test-auto-callers.sh) and T10 (the docs name account A, B or C; graphmap-cadence.sh refuses --api-account without --with-luna-semantic and prints a runnable remedy) landed in PR #5030, squash merge commit 1acc787ee20724f2b79e56bea4c91a74eecdfb5b (PR head 0e0a0e5ac02fe5630f914c27f1dfd9bf9ff5bbdc). No suite-tiers or suite-durations row was added, per the chief's ruling (a suite with no row runs as tier pr since HIMMEL-9494). The ticket stays In Progress: T6a (with the post-T6a api-lane.md critic row) and T11 remain, then closing HIMMEL-9077.
