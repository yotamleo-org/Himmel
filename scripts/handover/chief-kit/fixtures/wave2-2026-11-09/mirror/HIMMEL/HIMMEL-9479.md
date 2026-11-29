---
key: "HIMMEL-9479"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["core","operator-directed","phase:sliced","residual","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-07T02:55:38.045+0100"
updated: "2026-11-22T01:12:58.523+0100"
resolution: "Done"
resolved: "2026-11-15T03:53:11.431+0100"
sector: "Cost & efficiency"
links:
  blocks: ["HIMMEL-10100"]
  blocked_by: []
  relates: ["relates to HIMMEL-9438","relates to HIMMEL-9880","relates to HIMMEL-9930","relates to HIMMEL-9931","relates to HIMMEL-10029"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9479.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9479: Cost & efficiency: a shared PR watcher and quota gate keep the fleet moving at quota out

## Description

Impact
Every script in the fleet spends from one 5000-point hourly GitHub GraphQL budget with no shared limit. When it runs out, merges stop fleet-wide and gates report false causes: on 11-07 go.sh refused PR 4873 with "a Critical or Important finding has no valid disposition", and the dispatcher read 0 free tickets. It ran out on 09-18, 09-29 (REST), 11-01, 11-06 and 11-07.
What
One shared PR watcher for the fleet and one quota gate. Callers read PR state from the shared watcher, and when the quota is out, scans pause and say so instead of failing, hanging or reporting a false cause.
Why
Operator decision 748 (2026-11-07): "1.1.3 and yes do it but we should test it so we don't hange. and all the items - this is on the rate limit." Each past fix cut the burner of the day and the limit came back. Model: t3code apps/server/src/orchestration-v2/PullRequestWatchReactor.ts, a 2-minute shared sweep, a cheap fingerprint before a full read, 4 reads in flight, and a quiet pause on rate limit. Not a model: tstack pr-wait polls GraphQL every 20 s per PR. gh api rate_limit misreports (HIMMEL-3190); the true read is the rateLimit GraphQL query or the X-Ratelimit headers of a real call.
Plan
1. Design leg: list every GraphQL caller from the PR 4875 measure, and what each reads. Decide what moves to the shared sweep, what moves to REST, and the floor at which scans pause. Reuse scripts/lib/gh-graphql-budget.sh and scripts/lib/gh-ci-cache.sh where they fit. HTML spec, critic, operator signature.
2. POC leg on one caller, with the measure before and after.
3. Build, in bounded PRs.
DoD
- The operator signed the spec.
- Caller chains do not hang when the quota is out: with a stub gh answering rate-limit, tick, chief-wait, next-dispatchable, check-ci, ready-check and go.sh each return within a stated bound, name the rate limit, and do not read it as a finding, a free pool of 0 or an unreadable PR.
- A real hour on the station, before and after, shows total GraphQL points per hour from scripts/measurements/gh-graphql-callers.sh.
Proof
Paste the stub-gh suite RED then GREEN, each caller's bounded time, and the before and after tables. State what was not measured.
Agent detail
Files: scripts/handover/chief-kit/next-dispatchable.sh, tick.sh, chief-wait.sh, ready-check.sh, go.sh, cr-disposition.sh; scripts/check-ci.sh; scripts/lib/check-ci-watch.sh, gh-ci-cache.sh, gh-graphql-budget.sh; scripts/measurements/gh-graphql-callers.sh (PR 4875). Sequence: after HIMMEL-9438 step 3 lands, since both touch next-dispatchable.sh. Trust paths apply to the gate scripts. A design leg comes first; no build before the operator signs.

## Comments

### Yotam Leopold — 2026-11-07T02:56:55.224+0100

[release-ruling R-v1.1.3-3082] RULING R-v1.1.3-3082 Q-v1.1.3-3183 INTAKE HIMMEL-9479 none backlog→backlog BACKLOG backlog sector=Cost & efficiency — defer:follow-up of a v1.1.3 parent with no shown need, no v1.1.4 tie and no operator record: RM ruling with no membership change: the request to place HIMMEL-9479 in v1.1.4 is refused. It is a Medium task in To Do with no fixVersion. Its issue record carries no blockedBy or labels field, so this ruling asserts nothing about either. Its only stated tie is that it follows up HIMMEL-9438, which the evidence reports as IN CI in v1.1.3. No record in this input shows that placement directly, so it rests on the request. Either way, the chain runs to v1.1.3 or to the backlog, not to v1.1.4, and a frozen v1.1.3 is no reason to send a follow-up of its own member to the next version. The evidence claims no remainder and shows no blocks link. No O- record names HIMMEL-9479. A Medium task with no red main run or merged-PR regression does not meet O-v1.1.3-emergency. The operator wants v1.1.3 finished before v1.1.4 work starts (O-v1.1.3-0101, O-v1.1.3-0204), and decision 632 keeps follow-ups in the backlog unless they block a bucket ticket or are critical, a regression or a broken flow (O-v1.1.3-0268). This follows R-v1.1.3-3080, and the ticket stays versionless. The chief has two routes: (1) confirm the parent's placement and re-request an add to v1.1.3 on ground chain:HIMMEL-9438, showing that the parent cannot close without this ticket; (2) bring an O- record naming HIMMEL-9479 with its placement. Op none: nothing is written to Jira, so this supersedes nothing.
Authority: rm. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-07T02:57:59.810+0100

[release-ruling R-v1.1.3-3084] RULING R-v1.1.3-3084 Q-v1.1.3-3185 INTAKE HIMMEL-9479 add backlog→v1.1.3 ADMIT current sector=Cost & efficiency — receipt: Operator ruling: HIMMEL-9479 is added from backlog to v1.1.3 under O-v1.1.3-0305 (decision 748), whose key, op and versions cover this request exactly. This newer, key-specific record meets the second route offered by R-v1.1.3-3082 and takes the ticket past the older O-v1.1.3-0067 stop for this key only. It is a Medium task in To Do with no fixVersion. The placement rests on that record alone, as the evidence is empty. R-v1.1.3-3082 was op none and placed nothing, so no ruling is in effect for this key and version and this supersedes nothing, although the request calls it superseded.
Authority: operator O-v1.1.3-0305. Audit copy; the release ledger is the record.

### Yotam Leopold — 2026-11-07T08:40:53.865+0100

Left over from HIMMEL-9438 (PR 4901, which cuts the dispatcher's per-ticket merged-PR searches and caches merged PR bodies). Three items for the shared-watcher design leg, so they are not lost:
1. Late body key (deferred from review). A merge older than the 14-day window whose key reached the PR body only after it merged is not found by the local-git screen (the squash message never held the key). Marked ponytail: in scripts/lanes/cloud-route.mjs (mergedPrs). Upgrade path: an indexed key-to-PR map filled once per merge.
2. Body-cache lost update (deferred from review). Two dispatchers writing ~/.himmel/state/next-dispatchable/merged-pr-remainders.json at the same moment can lose one entry; the cost is one repeat pr view read. Upgrade path: a lock or per-entry files.
3. An uncut caller. scripts/lib/merge-rows-effective.py runs pr view --json state,headRefOid for each unproven pre-merge row on every dispatcher run. It is outside PR 4901's Writes and is probably part of the 628 pr view calls in the PR 4875 sample (97 pr view calls per run on the station inputs, measured in PR 4901). Cut it by reading PR state from the shared watcher.
Also noted by the PR 4901 judge, not fixed there: cloud-route.mjs comment says 14 days while the 200-PR cap covers about 3 days of merges; quota-out pool mode prints POOL-EMPTY; cloud-route stderr is discarded by the dispatcher; openPrFiles has no gh timeout; the new env vars (NEXT_DISPATCH_BODY_CACHE, NEXT_DISPATCH_BODY_TTL, CLOUD_ROUTE_GIT_DIR, CLOUD_ROUTE_MAIN_REF) are missing from the script header lists; a timeout kill can leave a temp file.

### Yotam Leopold — 2026-11-07T08:59:30.971+0100

WORKER N6235 (idle)
PRs: #5404@c9ca37ace
Jira status: IN CI
last move: In Progress -> IN CI

### Yotam Leopold — 2026-11-08T13:58:52.354+0100

PR #5013 (yotamleo-org/Himmel) merged @ a29d5e9ecbcb0408287afab093ed0b5950c99a13 as a partial merge; the ticket is not complete. Remaining: T2 to T8 (the library, gates and callers that turn these rows GREEN), P2 with T9 and T10 (the shared sweep), and T12 (the suite GREEN plus the before/after station hour) stay on HIMMEL-9479.

### Yotam Leopold — 2026-11-08T13:59:39.086+0100

T1 merged: PR 5013, merge sha 0f91c8c74196f002ae4d2afce16c2ecedf9e4b5c. The quota no-hang RED suite (scripts/handover/chief-kit/test-quota-no-hang.sh) and the F1 to F3 fixtures (hand-written from the spec quotes) are on main. --strict exits 1 with 149 failing rows; without it the suite exits 0 with all 149 KNOWN-RED. Remaining: T2 to T8, P2 with T9 and T10, and T12 stay on this ticket. The ticket stays In Progress.

### Yotam Leopold — 2026-11-08T18:15:58.125+0100

PR #4999 (yotamleo-org/Himmel) merged @ 5cbfc761f3ba98a3e8e7118ffc51419f647a00a3 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9479 stays open after T0 for the plan's read-only before hour (the chief's step), P1 (the gate's live read), T2 to T8 (library and router, gates stop lying, check-ci, tick, dispatcher pause, waiter, cadence-paused scans), P2 (the sweep POC), the rule-gated T9 to T11, and T12 (close, GREEN and the real hour).

### Yotam Leopold — 2026-11-08T18:26:44.922+0100

The operator ruled in the HIMMEL-9669 talk (notes: specs/designs/HIMMEL-9669-astra-r4-r7-d10-operator-talk-notes.md):
- R4, option A, v1.1.3: widen this ticket so the shared watcher also merges on green once a GO file exists. Option B, a persistent supervisor with a task-bound RETASK nonce, goes first in v1.1.4 (HIMMEL-9668).
- D10, option B: the code watcher does the mechanical post-wait step, and a relaunch happens only when judgment is needed.
- D10 interim, confirmed "acceept recomandation": until this watcher exists, a worker waits on one background pure-code wait. It wraps only if the wait is open-ended.
