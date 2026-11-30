---
key: "HIMMEL-8349"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "High"
labels: ["operator-directed","phase:sliced","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-10-31T04:23:06.687+0100"
updated: "2026-11-15T14:15:25.440+0100"
resolution: "Done"
resolved: "2026-11-15T14:15:02.530+0100"
sector: "Fleet orchestration"
links:
  blocks: []
  blocked_by: ["HIMMEL-8529","HIMMEL-9816"]
  relates: ["relates to HIMMEL-8367","relates to HIMMEL-8377","relates to HIMMEL-8411","relates to HIMMEL-8414","relates to HIMMEL-8478","relates to HIMMEL-8529","relates to HIMMEL-8569","relates to HIMMEL-8583","relates to HIMMEL-8603","relates to HIMMEL-8604","relates to HIMMEL-8605","relates to HIMMEL-8606","relates to HIMMEL-8607","relates to HIMMEL-9091","relates to HIMMEL-9092","relates to HIMMEL-9208","relates to HIMMEL-9816","relates to HIMMEL-9822","relates to HIMMEL-9980"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-8349.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-8349: Fleet orchestration: tickets that share files run as one stacked series and GO needs no chief turn

## Description

Impact
The fleet runs at a median of 9 of 50 workers (p90 17) while budget and CI sit idle, so v1.1.3 lands slower than the fleet allows. In one wake on 10-31, 25 of 43 v1.1.3 To Do tickets were dropped because another worker holds a file they need, and the seven UI page tickets (sharing app.js, render.js, docs/ui.md) run as six serial waves. Every READY also waits for a chief turn before its GO, and the chief hands over every 53 minutes.
What
1. Tickets that share a file set go to one worker as a series of stacked branches: PR-A on main, PR-B on PR-A's branch, and so on. Each ticket keeps its own PR, review and judge; they merge in order, and the next PR retargets to main after its parent merges.
2. When ready-check passes and a signed judge GO (or an ordinary GO case with no trust path) exists at the same head, the GO is written by a script with no chief turn; the chief only sees the MERGED event.
Why
OPERATOR (2026-10-31, LF, decision 385): "yes do it", approving the LF analysis: the bottleneck is the starved dispatch pool, from single-writer collisions within one version, not CI or budget. Report: luna handovers/yotamleo/himmel bottleneck analysis, LF 10-31 (median launch to merge 1.7 h, 96 underfilled wakes, collisions drop 55-80 % of candidates, 94 chief handovers in 4 days).
Plan
1. Design (opus high): stack model for gen-briefs and next-dispatchable (a collision with a live worker's files becomes "stack on that worker's series" instead of a drop, when the same worker or a bundle can take it); retarget and merge-order rules for merge-on-green; how a judge GO and delta-class carry across a stacked parent merge.
2. Design: the scripted GO path (which event triggers it, which checks it repeats, how a refusal reaches the chief, what stays chief-only: trust-path disposition, operator holds).
3. Operator reviews the design before build.
4. Build in slices, each with RED rows.
Proof
RED: next-dispatchable drops a ticket whose files a live worker holds (today's behaviour), and a READY with ready-check PASS plus a signed GO still needs a chief turn. GREEN: the same fixture reports the ticket as stackable on that worker's series, and a fixture READY gets its GO file written by the script with no chief call.
DoD
- A design doc in the state repo specs bucket, reviewed by the operator.
- next-dispatchable / gen-briefs support a stacked series per file set, with tests.
- merge-on-green merges a stacked series in order and retargets the child, with tests.
- READY to GO runs without a chief turn when its conditions hold, with a refusal path back to the chief, with tests.
- One live wave proves it: a UI series of at least 3 stacked PRs merges in order.
Agent detail
Files (expected): scripts/handover/chief-kit/next-dispatchable.sh, gen-briefs.py, go.sh, ready-check.sh, chief-wait.sh, scripts/handover/merge-on-green.sh, docs/handover/chief-sections/merges.md. Trust paths: a judge before each GO. Related: HIMMEL-8170 (versionless intake), HIMMEL-7949 (directory-level holds), HIMMEL-7471 (file-level holds).

## Comments

### Yotam Leopold — 2026-10-31T04:25:48.368+0100

WORKER N6319 (idle)
PRs: #5449@fc196d27b
Jira status: IN CI
last move: In Progress -> IN CI

### Yotam Leopold — 2026-10-31T05:54:49.343+0100

Minerva pass done (N4244, 2026-10-31). Design only, no code.
Spec, revised in place: specs/designs/HIMMEL-8349-version-velocity-2026-10-31.md, new §5. Where §5 differs from §1 to §4, §5 wins. §3 and HIMMEL-8350 are unchanged.
What changed against decision 386 (approved by decision 388 unless marked):
- A series is a local stack, published at merge, not GitHub stacked PRs.
  - Item k+1 is written in its own worktree while k is in review.   - After k merges, series-publish.sh cuts k+1's branch fresh from main and cherry-picks only k+1's own commits. The leg then runs /pr-check and worker-pr-open.sh as for any PR.   - pr-check, ready-check, merge-on-green and go.sh stay unchanged, which drops about 19 h of trust-path work.   - Gain: one authoring span per follow-on item, plus collision absorption. Review cannot overlap, because k+1 is reviewed only after k merges.
- Late join is in v1, onto one live native series writer. It needs an up-front Writes grant in the series brief; otherwise it prints JOIN-NEEDS-OPERATOR (auto-mode EXPANSION limit).
- One completes-ticket value per series (ponytail), so merge-on-green needs no change.
- New: a series ledger with one writer, series-ledger.py, using flock. The ledger also holds files in next-dispatchable, which closes the hand-off hold gap. An abandoned series raises SERIES-ORPHAN.
- New: PR size bands (§5.4).
Feasibility (§5.3), operator sign-off required. Data: 166 worker transcripts, 10-15 to 10-31.
- One item already spans about 2 compactions at the 200k pin. A series therefore does not keep context across items; it works only because its state is on disk (ledger, git, gh).
- Cadence: one leg = item k up to READY plus item k-1's merge tail. That is 283k at p50, under the 337.5k hand-off threshold. p90 does not fit, so a mid-item hand-off must also be safe. Cap: one item start per leg.
- Hand-off safety:
  - series-next.sh status / commit / pass and a single writer field;   - commits stay in each item's own worktree (locked against prune), with no wip pushes;   - pass refuses on a dirty tree or on drift;   - the order is RESUME doc, commit, pass, then WRAPPED. The ledger's passes[] routes that WRAPPED to close-wrapped-worker, not to wrap-merged, and a series PR's GO goes to the ledger's current writer (GO-FILE in status).
- Idle cost is neutral. A series saves collision drops and chief turns, not tokens.
- Failure modes F1 to F14 each have a RED row.
- Fallback: a relay series, one worker per item on the same ledger.
PR size and review convergence (§5.4), operator sign-off required.
- CodeRabbit skips the whole review above 300 files (PR #3972). No line limit was found (unproven).
- Measured over 1,472 merged PRs:
  - up to 800 lines and 20 files, the p50 PR converges within the 3 pr-check rounds;   - from 800 lines, the p50 PR uses the whole 3+1 cap.   - The big bands are confounded by bulk mechanical PRs, so the rule rests on rounds, not on density.
- Bands: target 150 to 800 lines and up to 20 files. Above that, warn. Above 1,500 lines or 40 files, refuse unless bulk-mechanical. Above 300 files, always refuse at PR open.
- HIMMEL-8204 split rule: take the scripted part out as bulk-mechanical chunks of up to 300 files; cut the rest by cleanup-batch.sh directory family into sub-tasks of up to 800 lines.
- Tiny independent tickets share a series and are not bundled into one PR (HIMMEL-7471: bundling costs more). Only dependent items under 150 lines fold into one PR.
- No new round cap. A PR that reaches exit 8 over the soft max gets a split ruling by default.
Plan (§5.5): 13 slices, 50 h plus a live-proof wave.
- Full trust (a judge reads the logic): A1a and A1b (auto-go, split). A1b adds auto-go to HIMMEL-8353's core-paths.txt.
- Eight slices are trust only through a one-line registry row (reg), P2 among them: worker-pr-open.sh is not a trust path (ponytail).
- Waves: L0, auto-go, P2 and HIMMEL-8353 C1a, C1b and C6 first; then three serial lanes (next-dispatchable, gen-briefs, chief-wait); then the series verbs; then the live proof.
Estimate record: HIMMEL-8349-version-velocity-2026-10-31.effort.json (L to XL, median 6.91, sigma 0.85). Gates: minerva-spec-gate ok and minerva-trace-lint ok. Critics: 2 rounds each (spec critic opus, plan critic sonnet). Every finding was applied or recorded as an ASSUMPTION or ponytail; see §5.7.

### Yotam Leopold — 2026-10-31T07:45:32.076+0100

Owed by slice A1b before auto-go.sh writes any GO (from trust judge LK-j4368-1 on PR 4368, chief LK):
1. auto-go.sh reads the seams AUTO_GO_ANCHOR, GH_CMD and JIRA_CMD from the environment, and has no anchor-handoff and no chokepoint-seam-guard. go.sh has neither seam and has both guards. Close the seams before the GO act.
2. The audit append (printf >> "$AUDIT") follows a symlink planted at <root>/<scope>/auto-go.jsonl. Refuse a target that is not a regular file.
3. Check 5 must also build the rows for a judge: true brief and for a worker-docs PR (decision 286). In A1a both still print WOULD-GO with 5=not-built.

### Yotam Leopold — 2026-10-31T07:47:50.296+0100

PR #4363 (yotamleo-org/Himmel) merged @ 7dee4d995a718829f36be47b7e4f8418de8f5d77 as a partial merge; the ticket is not complete. Remaining: not recorded in the PR body, see PR #4363.

### Yotam Leopold — 2026-10-31T08:13:56.373+0100

PR #4368 (yotamleo-org/Himmel) merged @ 8c847e7c5e3e876ecca5ed4bb2c439785e76b96c as a partial merge; the ticket is not complete. Remaining: not recorded in the PR body, see PR #4368.

### Yotam Leopold — 2026-10-31T08:15:02.245+0100

Slice P2 (PR 4371, worker-pr-open.sh size bands) is judged GO. The judge's non-blocking residuals, left unfixed in P2:
- An unknown action value or a CRLF-terminated scripts/ci/pr-size-bands.tsv is skipped silently by check_pr_size, so a typo in a row disables that band with no message.
- Size is measured against origin/<base> at open only. A stacked series item that is retargeted to main after its parent merges is not measured again.
- SIZE-REFUSE always prints the file cap, even when the refusing row has a different limit.

### Yotam Leopold — 2026-10-31T09:48:16.635+0100

PR #4371 (yotamleo-org/Himmel) merged @ a94fb0fedd3a0d69f997243b64be13e086e9dae9 as a partial merge; the ticket is not complete. Remaining: not recorded in the PR body, see PR #4371.

### Yotam Leopold — 2026-10-31T09:48:42.933+0100

Slice P2 merged: PR #4371, squash commit b727622a1a6a19c2693de7038cb4274d3356a5ea. The ticket stays In Progress (the other slices are other workers' PRs). Follow-up for the review residuals is HIMMEL-8377.

### Yotam Leopold — 2026-10-31T16:29:18.862+0100

Judge LT-j4389-1 (GO on PR 4389, slice 1 at eae12cd7) residuals. The chief must reconcile #1 before slice 2 (S2a) starts.
1. The design's hardened plan §5.5 S1a (decision 388) supersedes the §4 row 1 that slice 1 built: it adds SERIES FAMILY, uses the shape STACKABLE <KEY> <writer doc>, and S2a writes > **Series:** <sid> <ledger path>. The slice 1 item parser (next-dispatchable.sh:203) would never match that, so STACKABLE could not fire. This fails safe, but slice 2 must align with one plan.
2. A series worker's own open PR counts as a second holder (863-865), so STACKABLE stops once the worker pushes; §1.2.2 counts its open series PRs as the same worker.
3. With the flag on, tick.sh pool_dispositions (about :436) does not match stackable on …, which raises a false WAKE pool-unresolved.
4. With the flag on, chief-wait.sh poolsig/poolview/count (:755, :772) skip SERIES rows.
5. Three guards have no RED row: None in heads, the softrows refusal, and prunknown/workersunknown in stackableon.
6. STACKABLE does not check a candidate's other files against this pass's listed rows (only matters at late join, S3).
7. HIMMELCONFIGDIR is exported only in the new test section.
8. Two unlabelled workers both get label ? and merge in stackable_on.
9. Cosmetic: with the flag on, NO-PROOF lines print before held-back rows.
Items 3 and 4 must land before the stacked_series flag is turned on.

### Yotam Leopold — 2026-10-31T16:48:56.545+0100

PR #4389 (yotamleo-org/Himmel) merged @ eae12cd73630a7a0877affcd00bce6f8c8c1d0cf as a partial merge; the ticket is not complete. Remaining: not recorded in the PR body, see PR #4389.

### Yotam Leopold — 2026-10-31T16:49:16.878+0100

Slice 1 merged: PR 4389, squash 8e9adc948f247a429098f03616a856b70bf531b7. next-dispatchable.sh lists SERIES and STACKABLE rows behind the stacked_series flag (off by default). Polish follow-up HIMMEL-8411 (v1.1.4). Slices 2 to 13 remain; the ticket stays In Progress.

### Yotam Leopold — 2026-10-31T17:41:18.636+0100

PR #4392 (yotamleo-org/Himmel) merged @ c22ad37c6a6ef2d4890363e27520e8b0727738fe as a partial merge; the ticket is not complete. Remaining: not recorded in the PR body, see PR #4392.

### Yotam Leopold — 2026-11-01T01:21:27.648+0100

PR #4421 (yotamleo-org/Himmel) merged @ 94608cac4dd44f05855cc7293a5e6425d827c2f4 as a partial merge; the ticket is not complete. Remaining: not recorded in the PR body, see PR #4421.

### Yotam Leopold — 2026-11-01T05:26:19.738+0100

PR #4451 (yotamleo-org/Himmel) merged @ 8d54f39109617eb4b94da3309bfe6b0e60507436 as a partial merge; the ticket is not complete. Remaining: not recorded in the PR body, see PR #4451.

### Yotam Leopold — 2026-11-01T05:26:39.561+0100

PR 4451 merged (slice S1b): next-dispatchable.sh keeps the files a series ledger holds (collision drop) and flags an abandoned series as SERIES-ORPHAN. Merge sha 34642fddc1eb14978b91d3a7bc5bbac355a35e88. Ticket stays In Progress (later slices remain). Follow-up owed before S2a: HIMMEL-8529 (series item parser and STACKABLE shape, plus relative writer path normalization found by CodeRabbit).

### Yotam Leopold — 2026-11-01T08:45:11.920+0100

PR #4474 (yotamleo-org/Himmel) merged @ 190a770d3b171eaf15310e369c8f29d1fa57b849 as a partial merge; the ticket is not complete. Remaining: not recorded in the PR body, see PR #4474.

### Yotam Leopold — 2026-11-01T08:45:40.738+0100

PR 4474 merged (slice P1): gen-briefs projects a worker's file count from its Writes and, with the pr_size_gate flag on, refuses a brief past the 40-file hard max of pr-size-bands.tsv unless the worker carries bulk: mechanical; flag off (the default) warns only. Merge sha 761c5f367364b9bbef86fde368b6ba675cde0dda. Ticket stays In Progress (later slices remain). Follow-up owed before the flag is turned on: HIMMEL-8569 (wildcard, absent-at-base and empty Writes lists, plus three CodeRabbit items).

### Yotam Leopold — 2026-11-01T11:24:18.710+0100

PR #4483 (yotamleo-org/Himmel) merged @ 9888a51e53694a0bd8d835590485c8b1f1ca88c8 as a partial merge; the ticket is not complete. Remaining: the other slices of HIMMEL-8349, and a follow-on item's own scope text (HIMMEL-8583).

### Yotam Leopold — 2026-11-01T11:24:40.331+0100

PR 4483 merged (slice S2a): gen-briefs.py writes one series brief and creates the series ledger behind the stackedseries flag. A writer's `series: [<label>, ...]` and `seriesgrant: {family, decision}` give one brief with the Series line, the Series grant line and the union of the items' Writes; the named workers get no brief or launcher; the ledger is made through series-ledger.py with every item planned. Refusals before any write: mixed completes-ticket values, a grant with no decision number, a compact context guard, a fifth item, an unknown, repeated or already-series label, a repeated ticket key, a manifest outside the bucket, and an existing ledger. Flag off: byte-identical. Merge sha 4de89a7cb4f9a7fa5f64c8c727961886a7317dc8. Ticket stays In Progress (later slices remain: S2b, S2c, S3, S4). Follow-up residuals: HIMMEL-8583.

### Yotam Leopold — 2026-11-01T18:26:00.337+0100

PR #4490 (yotamleo-org/Himmel) merged @ 1db9e17f5c9c2b8ad90fd983d9e148fbcfee5627 as a partial merge; the ticket is not complete. Remaining: not recorded in the PR body, see PR #4490.

### Yotam Leopold — 2026-11-04T05:38:20.384+0100

N4686 design leg — remaining slices re-planned (design only, no code)
Spec: specs/designs/HIMMEL-8349-remaining-slices.md (state repo bucket yotamleo/himmel) Plan: specs/plans/HIMMEL-8349-remaining-slices.md
Deadline: the three flags (stacked_series, auto_go, pr_size_gate) expire on 2026-11-14. check-flags.sh WARNs from 11-11 and FAILs every PR from 11-15. The first build slice is R1, which renews them to 2026-11-28 in a judged trust+core PR. It must merge before 11-11.
Ledger: the merged slices are listed with their PR and sha. Under D1, the old §4 slices 3, 4, 5, 6 and 9 are obsolete. HIMMEL-8350 slices 10 to 12 still stand.
Flag-on path: 11 items are owed. Three have no ticket yet, so they are proposed: T-R1 renews the flags, T-PA makes the tick and chief-wait pool readers accept series rows, and T-PB covers F12 hand-off routing, the series GO addressee and the dry-run prose. A fourth, T-SR, is needed only if §5.3 gets a "no".
Operator sign-off (shortest list):
1. §5.3: one item start per leg, with the relay series as the fallback. This is asked now, beside R1, because every series-only slice waits on it.
2. §5.4 (a): turn pr_size_gate on.
3. §5.4 (b): a default split ruling at pr-check exit 8 over the soft max, as chief prose.
Critics: two spec rounds (opus high), with 12 and then 6 findings, all applied. One plan round (sonnet high), 9 findings, all applied; it split P-B into 3a (prose, always) and 3b (code, series-only) and added a 2026-11-25 renewal checkpoint. minerva-spec-gate passes, and so does minerva-trace-lint.

### Yotam Leopold — 2026-11-04T05:52:21.790+0100

Operator decision 536 (2026-11-04), §5.3 / §5.4 sign-off: "1 yes 2 yes+override 3 yes, and for the Q1 we should monitor it doesn't hold us down."
- §5.3 YES: one item start per worker session. The throughput monitor is HIMMEL-9092.
- §5.4a YES + override: pr_size_gate turns on only after HIMMEL-8569 and HIMMEL-9091 merge. 9091 adds the chief-signed override and the escalation path.
- §5.4b YES: split by default at exit 8 over the soft max. This ships as chief prose in P-B 3a, together with 9091's escalation rule.
R1 (the flag renewal, N4708) is running and has to merge before 11-11.

### Yotam Leopold — 2026-11-04T07:19:47.491+0100

PR #4678 (yotamleo-org/Himmel) merged @ 2b42654af901435612b95aa00e332d36479cd222 as a partial merge; the ticket is not complete. Remaining: P-A tick and chief-wait read series pool rows; P-B auto-go dry-run paragraph and F12 routing / series GO addressee; 8569 gen-briefs counts glob, absent and empty Writes; 8583 series item scope, do-not lines and commit text; 8606 settings allow rows and series.md fenced-command check; F-psg pr_size_gate on; 8867 publish waits for the previous item to merge; F-ag auto_go on; S4 live proof and stacked_series on.

### Yotam Leopold — 2026-11-05T03:04:33.027+0100

PR #4730 (yotamleo-org/Himmel) merged @ 71ec8feb5bef9d0020296b65342d8838b9c8230d as a partial merge; the ticket is not complete. Remaining: HIMMEL-8349 stays open for plan Task 3b (go and auto-go routing), HIMMEL-8606 and the series-only tasks 5-10.

### Yotam Leopold — 2026-11-05T13:13:07.690+0100

PR #4762 (yotamleo-org/Himmel) merged @ f3d2a9ac393d08bac6e613560a535bcfb1157de1 as a partial merge; the ticket is not complete. Remaining: HIMMEL-8349 stays open for plan Tasks 4 to 10 (8569 gen-briefs file count, 8583 series item scope, 8606 settings allow rows and fenced-command check, the pr_size_gate and auto_go flags, 8867 publish wait, the S4 live proof and stacked_series on).

### Yotam Leopold — 2026-11-07T13:49:58.529+0100

PR #4909 (yotamleo-org/Himmel) merged @ d51e314c0d4dc86ee457cdbfa1f61736e59f2190 as a partial merge; the ticket is not complete. Remaining: HIMMEL-8349 stays open (contract no). Still to do: N5064's Task 7 pr_size_gate flag flip in scripts/lib/flags.tsv (waits on this PR), and plan Tasks 8 to 10.

### Yotam Leopold — 2026-11-07T16:37:10.881+0100

PR #4917 (yotamleo-org/Himmel) merged @ 27db09c6c93fb45af5f1b0a956d28de45b119b12 as a partial merge; the ticket is not complete. Remaining: HIMMEL-8349 stays open (contract no). Still to do: plan Tasks 8 to 10 (Task 8 series-publish wait is with another worker; Task 9 auto_go waits for this PR).

### Yotam Leopold — 2026-11-07T18:34:13.901+0100

PR #4924 (yotamleo-org/Himmel) merged @ 4b96cd5f06ea0197cb9fcf327b6388adfcf86ea9 as a partial merge; the ticket is not complete. Remaining: HIMMEL-8349 stays open (contract no). Still to do: plan Task 9 (auto_go on) and Task 10 (S4 live proof and stacked_series on).

### Yotam Leopold — 2026-11-08T04:17:38.229+0100

PR #4963 (yotamleo-org/Himmel) merged @ 6c54baaa6f7b6f669619e43d8547ed97f267a9d9 as a partial merge; the ticket is not complete. Remaining: rows still do not build up without a hand run until chief-wait.sh hands a flag-off READY to worker-event.sh (ready_pick gate near chief-wait.sh:1442), a later worker after N5211's PR merges. Before or with that wiring: the dry run at worker-event.sh:108 is synchronous with no time limit, so bound it (a timeout or a detach) and add a test row with a sleeping auto-go stub; and a series READY's label can differ from the live path's (worker-event.sh:106), since the dry run reads the label from the message, not from the series ledger. HIMMEL-8349 stays open (completes-ticket: no).

### Yotam Leopold — 2026-11-08T22:46:34.390+0100

PR #5028 (yotamleo-org/Himmel) merged @ cb279e926230cdeca4903689bcfb1a8719279d0d as a partial merge; the ticket is not complete. Remaining: HIMMEL-8349 stays open (completes-ticket: no). Still to do: the chief-wait.sh ready_pick wiring that hands a flag-off READY to worker-event.sh (with another worker), and plan Tasks 9 and 10.
