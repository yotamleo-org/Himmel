---
key: "HIMMEL-8725"
type: "Bug"
status: "To Do"
statusCategory: "To Do"
priority: "High"
labels: ["core","must-v1.1.3","operator-directed","phase:last-step","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-02T05:27:04.434+0100"
updated: "2026-11-14T06:32:43.466+0100"
resolution: "Done"
resolved: "2026-11-14T06:32:42.668+0100"
sector: "Fleet orchestration"
links:
  blocks: []
  blocked_by: ["HIMMEL-8824"]
  relates: ["relates to HIMMEL-8742","relates to HIMMEL-8822","relates to HIMMEL-8824","relates to HIMMEL-8845","relates to HIMMEL-8944","relates to HIMMEL-9054","relates to HIMMEL-9067","relates to HIMMEL-9337","relates to HIMMEL-9338","relates to HIMMEL-9354","relates to HIMMEL-9383","relates to HIMMEL-9565","relates to HIMMEL-9962"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-8725.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-8725: Fleet orchestration: single-writer is a barrier, so free work is never held by a guess

## Description

Impact
The single-writer rule holds only because chiefs and workers remember it, so two workers can edit the same file and meet at merge, and the fear of that keeps the fleet small: on 2026-11-02 only 2 of 8 candidates could be briefed, with 35 slots free, because of file holds read by hand. That is part of why himmel does not scale in parallel.
OPERATOR 2026-11-02, verbatim: "and i would say single writer should get a barriar as well"
What
Single-writer is enforced by a barrier, not by prose: a worker cannot write a path another live worker or open PR holds unless the chief granted it, and a hold is known exactly, so free work is never held back by a guess.
Why
next-dispatchable.sh printed on 2026-11-02: "live worker N4458 yields no held paths (no Writes line or scope clause ...): its files are unknown", for 11 workers, all resumed from a -RESUME doc, so the collision check is partly blind and reports "live workers unknown". Scope expansions travel as chief messages and do not reach any check. Related: HIMMEL-8349 (stacked series for tickets that share files) and the merge-order notes that app.css PRs needed by hand.
Plan
1. One holds register: live workers' Writes (including every -RESUME doc and granted expansions) plus open PRs' changed files.
2. A launch check refuses a brief whose Writes overlap a hold, naming the holder.
3. A write-time check on a worker: a path outside its Writes, or held by another, is denied with the exact way to ask the chief.
4. A push-time check against open PRs, for what slipped past.
5. Next-dispatchable reads the same register, so it stops saying unknown.
DoD
- Suite rows, RED before and GREEN after: a launch overlapping a hold is refused; a write outside Writes is denied; a granted expansion passes; a resumed worker's holds are read.
- A suite row: two workers with disjoint Writes run untouched, and a read is never refused.
- A suite row: next-dispatchable names every holder with no "unknown" line for a fleet with Writes.
Proof
- Suite output, RED and GREEN, pasted on the ticket.
- A live wave of at least 10 workers on the station: no two PRs touching one path without a chief grant, and the count of free tickets next-dispatchable lists before and after.
Agent detail
Core ticket: needs a Minerva spec signed by the operator before the build. Files start at scripts/handover/chief-kit/next-dispatchable.sh, brief-lint.sh, headed-arm-worker.sh and a new hook under scripts/hooks (hook-integrity guard applies; wire it through the right wirer, see scripts/hooks/CLAUDE.md). Must allow the per-repo .single-writer opt-out. Sequence with HIMMEL-8349. Fail direction: this guards work, not secrets, so an own-bug failure must not freeze the fleet.

## Comments

### Yotam Leopold — 2026-11-02T05:35:12.184+0100

WORKER N6186 (wrapped)
PRs: none
Jira status: In Progress
last move: To Do -> In Progress

### Yotam Leopold — 2026-11-02T14:49:53.107+0100

Slice 1 of this ticket (the holds register store, scripts/handover/chief-kit/holds.py) is in PR 4565 at head e223745a82e693bbc4615e7ffd961d431d4377df, CI green, judge GO (OE-j4565-1).
Proof:
- test-holds.sh: 73 failed with holds.py missing (RED), then 107 passed, 0 failed (GREEN).
- test-chain-graph.sh: of 4 new rows, 3 FAIL against the old chain-graph.py, then all PASS (35 ok).
- Mutation check: 8 mutants of holds.py in a copied tree, the suite failed for every one.
- Impacted-suite gate: 422 impacted, 0 without a verdict (39 PASS on the station, 383 SKIP with stated reason; the CI shell shards ran them green).
This is the store only: sync-prs, gc and backfill are not built, and nothing calls the register yet. Plan steps 2 to 5 stay on this ticket, held for spec repair. Follow-ups: HIMMEL-8822 (symlinked repo path alias), HIMMEL-8824 (seven judge findings, a precondition for wiring).

### Yotam Leopold — 2026-11-02T14:53:10.394+0100

PR #4565 (yotamleo-org/Himmel) merged @ e223745a82e693bbc4615e7ffd961d431d4377df as a partial merge; the ticket is not complete. Remaining: not recorded in the PR body, see PR #4565.

### Yotam Leopold — 2026-11-02T14:53:35.422+0100

PR 4565 merged (squash) as c0af06f3f466f4b6c0e7d5f2243d2c7b484b6b19: slice 1, the holds register store. The ticket stays In Progress (completes-ticket: no); Plan steps 2 to 5 remain, held for spec repair. Follow-ups: HIMMEL-8822, HIMMEL-8824.

### Yotam Leopold — 2026-11-03T02:09:59.131+0100

Task 2 (PR 4617) reworked after the chief judge's NO-GO OR-j4617-1; pushed head bd44871e.
Chief ruling on blocker 1 (taken as a fix, no ponytail): a RESUME doc is consumed when another doc of the same key has last mark WRAPPED, a newer mtime, and a WRAPPED bullet that does not name the RESUME doc. holds.py resume_alive follows that rule, with rows for both outcomes.
Other fixes: a refused launch writes the holder and grant line to the worker log and appends a BLOCKED bullet to the brief; the judge's deadline bounds each lock and PR call; the seed and repoint deadline rows assert exit codes and messages; the grant line for a path outside the repo no longer prints a command the grant verb refuses; the real-register and multi-key rows were added; WRITE_HOLD_OK bypasses only when it is exactly 1.
Follow-ups filed: HIMMEL-8944 (five hardening gaps from the last review round) and HIMMEL-8943 (a brief path with a space exits 12 on macOS). HIMMEL-8725 stays In Progress: Tasks 3 to 8 remain.

### Yotam Leopold — 2026-11-03T03:44:42.792+0100

PR #4617 (yotamleo-org/Himmel) merged @ 2df34a4e0092c7a3619d2ef5f3de7d6e02affd1b as a partial merge; the ticket is not complete. Remaining: Six hardening gaps from the last review rounds (mtime consumption, RESUME-only fallback, grant quoting, inherited bypass, live-register row, hang-stub argument check): deferred → HIMMEL-8944

### Yotam Leopold — 2026-11-03T03:45:06.321+0100

Task 2 merged: PR #4617, merge commit f6f59c0a18483abf6ddf753addd94ebe37802a93 (squash, head 2df34a4e). A worker launch seeds its holds from the brief's Writes line and carries its holder key; an overlap with a live holder refuses the launch. Tasks 3 to 8 remain; this ticket stays In Progress. Follow-ups: HIMMEL-8944 (hardening), HIMMEL-8943 (macOS space-in-path).

### Yotam Leopold — 2026-11-04T03:08:12.960+0100

Deferred to Task 4 (judge PV-j4666-1, finding 4 on PR 4666): the register holds files only, so a tree named in a worker's Writes line is no longer a held row for a seeded worker. Six assertions in test-next-dispatchable.sh flipped from held to listed; the barrier is looser than main for trees until the Task 4 write hook lands. The plan allows this. Follow-up cutover: HIMMEL-9054.

### Yotam Leopold — 2026-11-04T04:36:11.687+0100

PR #4666 (yotamleo-org/Himmel) merged @ 5d4d0e14ca3cffad5ad63c82eebc000bbfbfbce3 as a partial merge; the ticket is not complete. Remaining: the cutover holds.py backfill --workers-from <fleet.json> (plan Step 7, the chief's to run; not needed for correctness, see Step 7 below): deferred → HIMMEL-9054; the four Low findings of judge PX-j4666-2 (test controls, snapshot robustness, a label line, the ND_HOLDS seam): deferred → HIMMEL-9067

### Yotam Leopold — 2026-11-04T04:36:39.995+0100

PR 4666 merged: squash sha cd9779bb681430424103f8796bd76d84f3799a54. Task 3 (next-dispatchable.sh reads the holds register) is done; the ticket stays open for the remaining plan tasks. Follow-ups: HIMMEL-9054 (Step 7 backfill cutover), HIMMEL-9067 (four Low test and seam findings). Tree holds for seeded workers stay with Task 4.

### Yotam Leopold — 2026-11-05T21:47:41.838+0100

PR #4786 (yotamleo-org/Himmel) merged @ 69243e441d5b802dc9e88ec11f37caeb20c30ef2 as a partial merge; the ticket is not complete. Remaining: Tasks 5 to 8 of the plan stay open on HIMMEL-8725: the commit and push checks, the PR claim, doctor and docs (including docs/internals/enforcement.md, which this PR does not touch), and the proof wave.; a denied or failed edit leaves no claim row: deferred → HIMMEL-9338

### Yotam Leopold — 2026-11-05T21:48:31.861+0100

Task 4 is done: PR 4786 merged, squash sha cfeb12f05efbfddd1abd8222c81a13eb8ebb58a3 (head 69243e441d5b802dc9e88ec11f37caeb20c30ef2). The ticket stays In Progress for Tasks 5 to 8.
For Task 7's brief, from trust judge SG-j4786-1. All three are Low and non-blocking, and none was run:
- scripts/hooks/check-write-hold.sh:150-153: the hop limit and directory spellings pass with no event. Tool path normalisation was not checked.
- scripts/hooks/check-write-hold.sh:215: ln takes no directory flock, which leaves a one-winner race in a microsecond gap. The publish comment accepts this.
- scripts/hooks/check-write-hold.sh:271: the trust-path deny says "has no grant", while holds.py has chief and operator routes. The plan mandated this text; Task 7 corrects it.
The other judge notes (claim row upper bound, no verb removes a row, the Low at line 89) are on HIMMEL-9338. Verdict: verdicts/SG-j4786-1/judge.md in the handover root.

### Yotam Leopold — 2026-11-06T01:51:50.212+0100

PR #4795 (yotamleo-org/Himmel) merged @ 5ab855522ffd7893d97c32c0a123639b2561aee9 as a partial merge; the ticket is not complete. Remaining: Tasks 6, 7 and 8 of the plan stay open on HIMMEL-8725 (the PR claim and narrowing, the doctor WARN and docs including docs/internals/enforcement.md, and the proof wave), and so do the follow-ups HIMMEL-9337 and HIMMEL-9338.; the push check reads the refs git pushes, not only HEAD, and a stacked child's first push before any PR exists: deferred → HIMMEL-9354

### Yotam Leopold — 2026-11-06T05:47:49.052+0100

PR #4804 (yotamleo-org/Himmel) merged @ 148d8cdb91d2fdd99a01bae2a4dfb6dd6d34c6ce as a partial merge; the ticket is not complete. Remaining: Tasks 7 and 8 of the plan stay open on HIMMEL-8725 (the doctor WARN and docs including docs/internals/enforcement.md, and the proof wave), and so do the follow-ups HIMMEL-9337 and HIMMEL-9338.; an own row with an earlier PR number stays after a close and reopen, a PR open logs a deny when nothing was refused, and a mutation of the holds grep or the OFF stat turns no worker-pr-open.sh row RED: deferred → HIMMEL-9383

### Yotam Leopold — 2026-11-07T01:39:02.801+0100

Task 7 slice, PR 4874, head 6bf38e11db906b5b36009229a4227cad4a5e78d5. Not merged yet.
RED then GREEN on the new rows:
- test-gen-briefs.sh: 6 failed, then 0 failed
- test-holds.sh: 349 pass and 11 fail, then 360 pass and 0 fail
- test-check-write-hold.sh: 170 tests and 5 fail, then 170 tests and 0 fail
git grep -c on docs/handover/running-a-chief.md: HOLD-ASK 4, "holds.py off" 1, backfill 3.
The trust-path wording differs from the plan. The plan's "no grant" predates HIMMEL-9218, so on the chief's ruling the refusals and the doc state the real routes, with a test row per route.
Force release finding: no hook denies it by name, auto-approve never approves it, and the allow rule does not match the env prefix. What the classifier answers from a chief session is untested.
Still open on this ticket: the doctor WARN (himmel-doctor.sh is held by PR 4761), the marker-create denial (call 1) and Task 8, the proof wave.

### Yotam Leopold — 2026-11-07T02:45:36.714+0100

PR 4874, new head `46f1c66ad9855e94eccf9abb936219a104971ab8`: fix after the trust judge's NO-GO at `6bf38e11`.
The route-aware refusal() in the first commit read the trust list with a call that raises on an invalid pattern or a non-UTF-8 byte. main() turned that into rc 2, and callers pass on 2, so a bad list let a held write through.
Fix: refusal() catches those two errors itself and still routes a settings or CI-workflow path to the operator. load_trust() is unchanged, so hreg=? and op_grant's refusal on a bad list stay as they were.
RED at the fix's base (`test-holds.sh`, 365 pass, 7 fail):
- invalid pattern: rc 2, want 1, holds: fault: crash PatternError: nothing to repeat at position 0
- non-UTF-8 byte: rc 2, want 1, holds: fault: crash UnicodeDecodeError: 'utf-8' codec can't decode byte 0xff in position 0: invalid start byte
- no list, CI workflow: read Message your chief: HOLD-ASK .github/workflows/tl-missing.yml HIMMEL-9620 instead of the operator route
- invalid list, CI workflow: rc 2 and a crash text
GREEN: test-holds.sh 374 pass, 0 fail. test-check-write-hold.sh 171 tests, 0 fail; 7 failed with the hook's text put back to the old form.
Also in the commit: the hook's two paste-ready grant lines keep the sentence's period out of the path, and running-a-chief.md says an open PR, or an unwrapped RESUME doc under 24 hours old, keeps a row alive with no lock.
Review and CI: panel round 2 found nothing, CI is green in run 42323167970, and a fresh trust judge is running. Not merged yet; this PR does not complete the ticket.

### Yotam Leopold — 2026-11-07T03:20:53.994+0100

PR #4874 (yotamleo-org/Himmel) merged @ 46f1c66ad9855e94eccf9abb936219a104971ab8 as a partial merge; the ticket is not complete. Remaining: on HIMMEL-8725: the doctor WARN (scripts/himmel-doctor.sh, held by PR 4761), the marker-create denial in block-write-into-main-checkout.sh (call 1), and the Task 8 proof wave. docs/internals/enforcement.md stays with HIMMEL-9230.

### Yotam Leopold — 2026-11-07T03:21:22.334+0100

PR 4874 merged as `e99c41361cf02fe9dfd830d42d9c184733e91c4f` (Task 7 slice, trust judge TS-j4874-2 GO at head 46f1c66ad9855e94eccf9abb936219a104971ab8).
HIMMEL-8725 stays open. Still on it: the doctor WARN (scripts/himmel-doctor.sh, held by PR 4761), the marker-create denial in block-write-into-main-checkout.sh (call 1), and the Task 8 proof wave. docs/internals/enforcement.md stays with HIMMEL-9230.

### Yotam Leopold — 2026-11-07T23:47:14.698+0100

PR #4944 (yotamleo-org/Himmel) merged @ 014e874575653e36d684d3c5a35fe688397193ff as a partial merge; the ticket is not complete. Remaining: on HIMMEL-8725: the doctor WARN (scripts/himmel-doctor.sh, held by PR 4761), and the live proof wave and fold decision (chief). The shared worker predicate: deferred → HIMMEL-9565.; One worker predicate shared by both hooks (comment review MUST KILL): deferred → HIMMEL-9565; Trust judge minors (key-regex and LC_ALL rows, the remaining touch-the-marker deny texts): deferred → HIMMEL-9565

### Yotam Leopold — 2026-11-07T23:47:40.822+0100

PR 4944 merged as b1206b8818a021c7f5e7407e19eb6e18013082e6 (squash, head 014e874575653e36d684d3c5a35fe688397193ff, trust judge UW-j8725-1 GO). This is the marker-create denial (call 1) and the Task 8 proof report.
- A worker session (HIMMELCONSOLELEG=1, a hold key and an absolute doc, the test check-write-hold.sh uses) can no longer create the repo-root .single-writer marker through a Bash write. The deny tells the worker to ask its chief. The operator and interactive sessions keep the exemption. An Edit-tool write of the marker was already denied by block-edit-on-main.sh.
- RED then GREEN in test-block-write-into-main-checkout.sh: 862 pass and 6 fail (rows 10f, 10g and 10h) on the unchanged hook, then 868 pass and 0 fail.
- The proof report is specs/audits/HIMMEL-8725-proof-2026-11-07.md in the state repo:
  - One escape: PRs 4942 and 4891 share docs/commands-catalog.md with no grant.   - Median grant latency: 1.2 min.   - 0 unknown lines.   - Hook time: 8.7 ms at 1,000 rows.   - 5,729 deny lines come from only 64 contests.
- Follow-up HIMMEL-9565 covers four things: test fixtures leaking into the real event log, the tick's re-logged denies, one worker predicate shared by both hooks, and the trust judge's minor findings.
HIMMEL-8725 stays In Progress. Still open on it: the doctor WARN (scripts/himmel-doctor.sh, held by PR 4761), and the live 10-worker wave and the fold decision (the chief's).

### Yotam Leopold — 2026-11-08T20:23:41.114+0100

PR #5014 (yotamleo-org/Himmel) merged @ 62b61c7905f1bdf86b574d07006383efbe8bca7c as a partial merge; the ticket is not complete. Remaining: on HIMMEL-8725: the live 10-worker proof wave and the fold decision (chief).
