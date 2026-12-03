---
key: "HIMMEL-9448"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["operator-directed","phase:design","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-06T17:58:56.548+0100"
updated: "2026-11-15T11:26:41.838+0100"
resolution: "Done"
resolved: "2026-11-15T11:26:41.150+0100"
sector: "Cost & efficiency"
links:
  blocks: []
  blocked_by: ["HIMMEL-9765","HIMMEL-9767","HIMMEL-9769","HIMMEL-9770","HIMMEL-9771","HIMMEL-9772"]
  relates: ["relates to HIMMEL-9477","relates to HIMMEL-9764","relates to HIMMEL-9765","relates to HIMMEL-9766","relates to HIMMEL-9767","relates to HIMMEL-9768","relates to HIMMEL-9769","relates to HIMMEL-9770","relates to HIMMEL-9771","relates to HIMMEL-9772"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9448.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9448: Cost & efficiency: an opt-in graph pass tries every API key, then the subscription

## Description

Impact
A graph batch refused for credit on the first two accounts never tries the third, so the graph stays stale while an account still has credit. A new user cannot tell from their config that their graph is structure only.
What
An opt-in option: a semantic graph pass tries every configured API key, then falls back to the subscription. Off by default, suggested at setup, and the config says plainly that without it graphify runs only the AST.
Why
OPERATOR (decision 716, verbatim specs/decisions/verbatim-decision-716-operator-11-06-TH.txt): "graph should try all the api keys and if fails to foldback on the sub ... this should be suggested to the user and not default on, but clear in config that wihtout it the graphify runs only the AST". Reading unconfirmed. Filed from the audit specs/audits/HIMMEL-doctor-graph-timeouts-2026-11-06.md, fix 7.
Plan
1. Add the config key, default off, with the AST-only sentence beside it.
2. With the key off, make no paid or subscription semantic call.
3. With it on, try each key on a credit refusal, then the subscription through the usage preflight.
4. Suggest it at setup, never enable it there.
DoD
- Key off: a fixture proves no semantic call, on API or subscription, and the output says AST only.
- Key on: a fixture with three keys, A and B exhausted and C live, submits on C; marker, state and ledger rows agree.
- Key on, all keys exhausted: falls back to the subscription; a usage-preflight refusal stops it with a stated reason, and no retry loop.
- A bad key or a non-credit error does not walk the other keys without a stated rule.
- Setup prints the suggestion and leaves the key off; a config doc states the AST-only line.
Proof
- Suite rows for each DoD line, RED on main and GREEN at head.
- No live spend in the proof. A paid run is separate and needs operator approval (decision 525).
Agent detail
scripts/graphify/semantic-update.sh:364, :385-386 stop after two accounts. The audit's spending hazard applies: nothing enforces decision 664's single batch, so a pending backlog could submit unapproved once a key has credit; the option must not widen that, and a cap per pass is a design question for the brief. Subscription use follows docs/internals/enforcement.md#claude-invocation-billing. This station's setting stays off until the operator turns it on.

## Comments

### Yotam Leopold — 2026-11-06T18:32:06.405+0100

[release-ruling R-v1.1.3-3043] RULING R-v1.1.3-3043 Q-v1.1.3-3141 INTAKE HIMMEL-9448 none backlog→backlog BACKLOG backlog sector=Cost & efficiency — defer:proposed for frozen v1.1.3 with no evidence, no chain and no operator record: RM ruling with no membership change: the request to place HIMMEL-9448 in v1.1.3 is refused for now. It is a Medium bug in To Do with no fixVersion and no blockers. The request gives only the ticket's title, on a graph batch refused for credit trying every configured account. The evidence is empty: it names no refused batch, stalled graph run, blocked flow, causing PR or version member that needs the ticket. The operator-directed and proposed-v1.1.3 labels place nothing, because no O- record names this key. O-v1.1.3-0297 (decision 706) raises a dead graph as a fleet-quality concern, but it is a spec record for HIMMEL-9355 and names neither this key nor a version, so it does not cover this request. A Medium bug with no red main run or merged-PR regression does not meet O-v1.1.3-emergency. The operator stopped new v1.1.3 work unless named (O-v1.1.3-0067). There are two routes: (1) re-request with the refused batches and the graph flow they break, or the version member the ticket blocks; (2) bring an O- record naming HIMMEL-9448 with its placement. Op none: nothing is written to Jira, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-07T01:25:48.982+0100

Operator decision 741 (2026-11-07), verbatim in specs/decisions/verbatim-decision-741-operator-11-07-TQ.txt: "our graph should be auto and use A B C and fallback between them, it shouldn't be the case for user automaticlly also as we don't graph luna, a user should 1. select what to graph as the himmels graph it pulls from us. 2. which api aif any or sub and what fallbacks to use."
Chief's reading, veto open. This changes the plan:
- Our station: the himmel graph runs auto across A, B and C and falls back between them. Today's one retry (scripts/graphify/semantic-update.sh:385-388) must become a loop.
- An adopter: nothing is automatic. Setup asks what to graph; the himmel graph itself is pulled from us (HIMMEL-9156), not built. Setup then asks which API key if any, or the subscription, and which fallbacks to use. This replaces the single on/off key and the fixed "every key, then the subscription" order in What and Plan.
- The AST-only sentence and the off default from decision 716 stand.
- Luna is not graphed by us, so no default corpus may include a vault.
Evidence on 11-07: A and B answered credit exhausted, the run ended without reaching C, and the alert fired while C held about 195 USD (operator's figure). A hand run of the same runner then submitted batch msgbatch_017RTXKMCwnzicmRJCYrpGDz, 32 requests, because the exhausted markers now skip A and B.
Fold from HIMMEL-9473, closed as a duplicate of this ticket: name each account tried in the retry log line and the final failure, and state in docs/internals/api-lane.md how an exhausted marker clears once an account is funded again.

### Yotam Leopold — 2026-11-07T01:28:36.331+0100

[release-ruling R-v1.1.3-3074] RULING R-v1.1.3-3074 Q-v1.1.3-3175 INTAKE HIMMEL-9448 add backlog→v1.1.3 ADMIT current sector=Cost & efficiency — receipt: Operator ruling: HIMMEL-9448 is added from backlog to v1.1.3 under O-v1.1.3-0302 (decision 742), whose key, op and versions cover this request exactly. This newer, key-specific record meets the second route offered by R-v1.1.3-3043 and takes the ticket past the older O-v1.1.3-0067 stop for this key only. It is a Medium bug in To Do with no fixVersion and no blockers. The placement rests on that record alone: decision 741, cited in the request as widening the scope, has no O- record in this input, so this ruling places the ticket and does not confirm the wider scope. R-v1.1.3-3043 was op none and placed nothing, so this supersedes nothing.
Authority: operator O-v1.1.3-0302. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-07T01:33:14.364+0100

WORKER N6050 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress

### Yotam Leopold — 2026-11-07T03:48:09.156+0100

PR #4876 (yotamleo-org/Himmel) merged @ 7627b28545f9260607a891336e32fa18e566c59f as a partial merge; the ticket is not complete. Remaining: half 2 of decision 741 stays on HIMMEL-9448 (v1.1.3, decision 742) and needs a design first. The adopter setup asks (1) what to graph, (2) which API key if any or the subscription, (3) which fallbacks in order. That is a new choice store, the three setup questions, the readers outside this PR's files, a UI proof, a VM run, and the dependency on HIMMEL-9156 (the himmel graph pulled from us). Nothing is automatic for an adopter and no default corpus includes a vault.

### Yotam Leopold — 2026-11-07T03:48:45.660+0100

Half 1 landed: PR #4876 squash-merged as fe3ed71374a6f462912b60c37d3ca0a8e6221c3a (branch head 7627b28545f9260607a891336e32fa18e566c59f). The ticket stays open for half 2.
Proof (stub clients and fixtures only, no paid call):
- A and B exhausted, C live: the pass submits on C (T87); all exhausted stops naming A B C (T88); a bad key or other error returns at once (T89); lane off refuses before any call (T90).
- At-most-once bound with a marker that fails to save: exactly A B C (T91). Breaker follows the configured accounts in play (T92, T92b). Marker TTL on the real credit state (T93, T93b).
- A 503 or a 429 carrying billing text exits 3 and does not walk accounts (semantic-batch.test.mjs, RED before the status checks).
- Mutations traced RED: base list instead of remaining list, fixed breaker count of 3, no configured-account filter.
- CI run 42327209462 green; judge TS-j4876-3 GO.
Remaining: half 2 of decision 741 (the adopter setup choices) needs a design first.
