---
key: "HIMMEL-8020"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["held","operator-directed","phase:last-step","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-10-28T20:45:07.952+0100"
updated: "2026-11-27T03:07:30.738+0100"
resolution: null
resolved: null
sector: "Safety & enforcement"
links:
  blocks: ["HIMMEL-7006"]
  blocked_by: []
  relates: ["relates to HIMMEL-8139","relates to HIMMEL-7006"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-8020.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
fixture_synthetic: "the 8020 copy with the held label added, for the R2 hold rows"
---

# HIMMEL-8020: Safety & enforcement: guard refusal rates are measured over the whole v1.1.3 window

## Description

Impact
Today the guard refusal check is a fixed 14-day window (HIMMEL-7584), so it cannot say whether a release made the guards better or worse. The operator wants one measurement per version, so each release carries its own number.
What
Measure the guard refusal and over-deny rates over the whole v1.1.3 window (from the v1.1.2 tag to the v1.1.3 cut), compare them with the v1.1.2 window, and record the result before the v1.1.3 tag.
Why
OPERATOR 10-28: "the 7584 lets make a ticket for 1.1.3 and than have another ticket for 1.1.4 hence we can eval per version and not just 14 days." HIMMEL-7584 stays as the dated 14-day after-row that closes HIMMEL-7130 and HIMMEL-7366; this ticket is the per-version series. The v1.1.4 twin is filed beside it.
Plan
1. Fix the window: the commit range and dates from the v1.1.2 tag to the v1.1.3 cut candidate (the HIMMEL-7006 cut sha).
2. Run the same four-class refusal measurement HIMMEL-7584 uses (text-mentions-gate-path, seam-var-beside-obfuscated-path, worktree-copy-differs-from-anchor, unresolved-cd-target) over that window, normalised per day and per 1,000 guarded calls.
3. Run the same measurement over the v1.1.2 window as the baseline.
4. Post both rows and the change as a comment, and run the guard-corpus replay at the cut sha.
Status (comment 10-29): steps 2 to 4 ran once at the cut candidate 611cf0b7a19afc5f922dcf269037d507853f30da; they re-run at the real cut sha before the tag.
Edges: HIMMEL-8020 blocks HIMMEL-7006 (hard: the v1.1.3 tag waits for this row, which runs at the cut sha); HIMMEL-7584 is the method source, no block.
DoD
- A comment on this ticket holds the v1.1.3-window row and the v1.1.2-window row: per-class refusal counts, per-day and per-1,000-call rates, and the over-deny share.
- The guard-corpus replay at the cut sha shows 0 regressions and 0 newly denied rows, or each regression is filed as a bug.
- HIMMEL-7006's cut checklist links this ticket.
Proof
- The comment above, with the commands used to produce both rows.
- A rate that rose against v1.1.2 files a bug instead of passing.
Agent detail
Method and scripts: the HIMMEL-7584 and HIMMEL-7130 bodies (scripts/eval/friction/friction.py, scripts/eval/guard-corpus/). Runs at the v1.1.3 cut, before the tag. Audit work: opus high (decision 274).

## Comments

### Yotam Leopold — 2026-10-29T21:41:53.451+0100

Whole-version rows measured 2026-10-29: candidate, NOT the final cut
The v1.1.3 cut does not exist yet. origin/main at worker start was 611cf0b7a19afc5f922dcf269037d507853f30da, commit time 2026-10-29T20:00:22Z; that immutable SHA/time is the cut candidate below. Moving origin/main later does not change this row. Tag timestamps use commit times because both tags are lightweight.
| Window | Start tag / SHA | End tag / SHA | UTC interval (end exclusive) | Days | Guarded calls | Bash-only calls | |---|---|---|---|---:|---:|---:| | v1.1.2 baseline | v1.1.1 / e9250edf39f801eae6780bee53b7b7e267a84d8a | v1.1.2 / 10f3e6cd2e7fa09d67cc3c70f53e668e9cbaf2ae | 2026-10-10T15:20:09Z to 2026-10-11T20:21:36Z | 1.209340 | 24985 | 21262 | | v1.1.3 candidate | v1.1.2 / 10f3e6cd2e7fa09d67cc3c70f53e668e9cbaf2ae | 611cf0b7a19afc5f922dcf269037d507853f30da | 2026-10-11T20:21:36Z to 2026-10-29T20:00:22Z | 17.985255 | 534108 | 446126 |
| Class | Baseline count | Baseline/day | After count | After/day | Change/day | Baseline/1,000 guarded calls | After/1,000 guarded calls | Change/call | |---|---:|---:|---:|---:|---:|---:|---:|---:| | text-mentions-gate-path | 107 | 88.47799 | 1924 | 106.97652 | +20.91% | 4.28257 | 3.60227 | -15.89% | | seam-var-beside-obfuscated-path | 30 | 24.80691 | 799 | 44.42528 | +79.08% | 1.20072 | 1.49595 | +24.59% | | worktree-copy-differs-from-anchor | 42 | 34.72968 | 448 | 24.90929 | -28.28% | 1.68101 | 0.83878 | -50.10% | | unresolved-cd-target | 6 | 4.96138 | 187 | 10.39741 | +109.57% | 0.24014 | 0.35012 | +45.79% |
Rate increases are not passed: per-day rates rise for classes 1, 2 and 4; per-1,000-guarded-call rates rise for 2 and 4. Class 1 improves per call despite rising per day, so the daily increase is not by itself evidence of worse command matching. This is an observational release-window comparison (the baseline is only 1.21 days), not causal attribution to a particular commit. One consolidated Medium Bug, HIMMEL-8139, carries the acceptance failures together with the failed early half-share result on HIMMEL-7584.
| Share / denominator | v1.1.2 | v1.1.3 candidate | |---|---:|---:| | Four-class refusals / all non-CI refusals | 185/1325 = 13.9623% | 3358/24712 = 13.5885% | | Four-class share including CI re-polls (legacy-style, not acceptance denominator) | 185/1571 = 11.7759% | 3358/30903 = 10.8663% | | All over-deny / judged over-deny plus true-positive | 228/1222 = 18.6579% | 4318/20250 = 21.3235% | | Unclear refusals | 103 | 4462 |
Historical 7584's published 10.8% is a different window/denominator, not this release baseline. Its exact before counts reproduce, but today's non-CI denominator yields 13.6788%; including CI re-polls yields 10.5881%, not an exact reconstruction. Both definitions and the unresolved historical difference are preserved in HIMMEL-7584's evidence.
HIMMEL-8020 stays open. HIMMEL-7006 must re-run at its actual v1.1.3 cut SHA and link this ticket before the tag; this candidate row does not discharge that requirement. Known class-4 corpus coverage failure remains on HIMMEL-7494 Plan 4; no full replay pass is claimed. The future fixed 14-day measurement is HIMMEL-8140, while HIMMEL-8019 remains the whole-v1.1.4 series.
Guard-corpus replay at the pinned candidate
Compared pre-fix 6897370e987b57b3e572ab71bf9b7218f49c52a2 (parent of #3727) with candidate 611cf0b7a19afc5f922dcf269037d507853f30da. Corpus uses generator seed 4168, all 152 built-in benign transforms, guard-specific deny controls, and an additional direct Write control for the primary-checkout guard. Command text is fed to hooks only; it is never executed. The existing diff tool runs hooks behind its kernel sandbox.
| Guard | Rows | Exit | Regressions | Newly denied | Deny controls fired at base | Odd rc / timeout risk | |---|---:|---:|---:|---:|---:|---:| | guard-pr-check-literal | 171 | 0 | 0 | 0 | 19/19 | 0/0 | | block-chokepoint-env-prefix | 190 | 0 | 0 | 0 | 38/38 | 0/0 | | block-write-into-main-checkout | 172 | 4 | 0 | 0 | 0/20 | 0/0 |
Class 4 is NOT certified: block-write-into-main-checkout exits 4 VACUOUS. All 20 deny controls are allowed by both sides, including the direct write into the scratch primary. This is the pre-existing sandbox-primary protection gap on HIMMEL-7494 Plan 4, not a newly observed guard regression and not a passing replay. The two other guards have working positive controls and zero regressions/newly-denied rows. Existing generator benign rows denied on both sides: env-prefix 8/152; main-checkout 13/152 (the generator includes a commit while cwd is primary/main, so those labels are not all valid harmless operations for that context). No newly denied row was found. Overall replay.py exits 1 because the class-4 subrun exits 4; this is not reported green.
Exact per-guard replay commands:
/usr/bin/python3 -I scripts/eval/guard-corpus/diff --base sha:6897370e987b57b3e572ab71bf9b7218f49c52a2:scripts/hooks/guard-pr-check-literal.sh --head sha:611cf0b7a19afc5f922dcf269037d507853f30da:scripts/hooks/guard-pr-check-literal.sh --corpus TMP_DIR/himmel-N4088-measure-btzk5Niw/guard-pr-check-literal.jsonl --jobs 2 --timeout-run 30
/usr/bin/python3 -I scripts/eval/guard-corpus/diff --base sha:6897370e987b57b3e572ab71bf9b7218f49c52a2:scripts/hooks/block-chokepoint-env-prefix.sh --head sha:611cf0b7a19afc5f922dcf269037d507853f30da:scripts/hooks/block-chokepoint-env-prefix.sh --corpus TMP_DIR/himmel-N4088-measure-btzk5Niw/block-chokepoint-env-prefix.jsonl --jobs 2 --timeout-run 30
/usr/bin/python3 -I scripts/eval/guard-corpus/diff --base sha:6897370e987b57b3e572ab71bf9b7218f49c52a2:scripts/hooks/block-write-into-main-checkout.sh --head sha:611cf0b7a19afc5f922dcf269037d507853f30da:scripts/hooks/block-write-into-main-checkout.sh --corpus TMP_DIR/himmel-N4088-measure-btzk5Niw/block-write-into-main-checkout.jsonl --jobs 2 --timeout-run 30
Method and reproducibility
Read-only classifier: scripts/eval/friction/friction.py at 611cf0b7a19afc5f922dcf269037d507853f30da, using its scan_all, parse_ts and refusal classification. Both native ~/.claude/projects and claudex ~/.claude-codex/projects were scanned. Counts are by refusal timestamp in half-open UTC intervals, not transcript creation date. The fixed-time scan was repeated and all window counts and call denominators were unchanged; latest scan visited 6369 transcript files, with 0 unreadable files and 0 invalid JSON lines. This measures available station transcripts, not a randomized or deployment-controlled experiment.
“Guarded calls” means assistant tool_use blocks named Bash, Edit, Write, MultiEdit or NotebookEdit, the union of the target guards' tool matchers. It counts scope-eligible calls, including refused attempts, not every tool_result. It is not an instrumented count of actual hook dispatches; historic sessions may carry older hook copies or skip settings. The appendix also reports Bash-only denominators and per-1,000-Bash-call rates. CI re-polls are excluded from current refusal totals. “Four-class share” is four-class refusals divided by all classified non-CI refusals. Friction's separate global judged-over-deny metric is all over-deny verdicts divided by over-deny + true-positive; unclear verdicts are excluded from that metric.
Exact pin and measurement commands:
/usr/bin/git log -1 --format=%H
/usr/bin/git merge-base --is-ancestor 611cf0b7a19afc5f922dcf269037d507853f30da HEAD
/usr/bin/git show -s --format='%H %cI' origin/main v1.1.2 v1.1.1 0598c7cf2d3bb456000fde94627127e56520b54b
/usr/bin/git show -s --format='%H %cI' '0598c7cf2d3bb456000fde94627127e56520b54b^'
python3 -I TMP_DIR/himmel-N4088-measure-btzk5Niw/measure.py
python3 -I TMP_DIR/himmel-N4088-measure-btzk5Niw/replay.py
The attached N4088-guard-rates-evidence.zip contains both complete adapters, the exact aggregate JSON, generated corpora, replay commands/summary and full logs. No raw transcript content is attached. Extracting the adapters to the original scratch path reproduces the exact commands on this station; another checkout must adjust their explicit root/output paths. No repository file was changed; no PR was needed.

### Yotam Leopold — 2026-11-02T04:26:16.675+0100

WORKER N6368 (wrapped)
PRs: none
Jira status: In Progress
last move: To Do -> In Progress

### Yotam Leopold — 2026-11-02T04:42:49.206+0100

HIMMEL-8020: guard refusal rates per version window, PROVISIONAL rows (2026-11-02, worker N4479)
Neither v1.1.3 row is the cut. v1.1.3 has no cut sha and no tag: HIMMEL-7006 runs last. The chief ruled two provisional rows: one ending at the candidate 611cf0b7a19afc5f922dcf269037d507853f30da, one ending at origin/main 7efda9856172c0f81af2088cd73472daff7ff7f1. The final-cut row is still owed on this ticket (rerun commands below). The ticket stays open.
Result
- Not a pass. Against v1.1.2, to main: per-day rates rise for text-mentions (+14.38%), seam-var (+66.11%) and unresolved-cd (+97.93%). Per-1,000-call rates rise for seam-var (+13.50%) and unresolved-cd (+35.25%). Over-deny share rises from 18.66% to 21.20%. HIMMEL-8139 already owns these rises, so I added these numbers there rather than filing a duplicate.
- guard-pr-check-literal: 1,808 refusals in the last 7 days, 258.29 a day, 8.83 per 1,000 guarded calls, across 780 sessions. 621 of them (34.35%) are over-denies by friction's verdict. Across v1.1.3 to main it refused 7,811 times, 367.00 a day.
- Corpus replay is not green. From the pre-fix base, pr-check and env-prefix show 0 regressions and 0 newly denied with working deny controls. block-write-into-main-checkout exits 4 VACUOUS, so class 4 is not certified (HIMMEL-7494 Plan 4).
Windows
Start of the v1.1.3 window is the v1.1.2 tag 10f3e6cd2e7fa09d67cc3c70f53e668e9cbaf2ae (commit time, both tags are lightweight). The v1.1.2 baseline runs from v1.1.1 e9250edf39f801eae6780bee53b7b7e267a84d8a to that tag. The v1.1.2 window is final; every comparison with it stays provisional until the cut.
| Window | Status | UTC interval (end exclusive) | Days | Guarded calls | Bash calls | |---|---|---|---:|---:|---:| | v1.1.2 | baseline | 2026-10-10T15:20:09Z to 2026-10-11T20:21:36Z | 1.209340 | 24985 | 21262 | | v1.1.3 to candidate | PROVISIONAL | 2026-10-11T20:21:36Z to 2026-10-29T20:00:22Z | 17.985255 | 534108 | 446126 | | v1.1.3 to main | PROVISIONAL | 2026-10-11T20:21:36Z to 2026-11-02T03:09:47Z | 21.283461 | 643503 | 533054 | | since candidate | context only | 2026-10-29T20:00:22Z to 2026-11-02T03:09:47Z | 3.298206 | 109395 | 86928 | | last 7 days | context only | 2026-10-26T03:09:47Z to 2026-11-02T03:09:47Z | 7.000000 | 204705 | 166145 | | audit window | context only | 2026-10-27T00:00:00Z to 2026-11-02T03:09:47Z | 6.131794 | 187469 | 151651 |
Four classes
v1.1.3 to candidate (PROVISIONAL) against v1.1.2:
| Class | v1.1.2 n | n | Sessions | v1.1.2/day | /day | Change/day | v1.1.2/1k | /1k | Change/1k | |---|---:|---:|---:|---:|---:|---:|---:|---:|---:| | text-mentions-gate-path | 107 | 1924 | 1201 | 88.48 | 106.98 | +20.91% | 4.283 | 3.602 | -15.89% | | seam-var-beside-obfuscated-path | 30 | 799 | 592 | 24.81 | 44.43 | +79.08% | 1.201 | 1.496 | +24.59% | | worktree-copy-differs-from-anchor | 42 | 448 | 315 | 34.73 | 24.91 | -28.28% | 1.681 | 0.839 | -50.10% | | unresolved-cd-target | 6 | 187 | 176 | 4.96 | 10.40 | +109.57% | 0.240 | 0.350 | +45.79% |
v1.1.3 to main (PROVISIONAL) against v1.1.2:
| Class | v1.1.2 n | n | Sessions | v1.1.2/day | /day | Change/day | v1.1.2/1k | /1k | Change/1k | |---|---:|---:|---:|---:|---:|---:|---:|---:|---:| | text-mentions-gate-path | 107 | 2154 | 1373 | 88.48 | 101.21 | +14.38% | 4.283 | 3.347 | -21.84% | | seam-var-beside-obfuscated-path | 30 | 877 | 658 | 24.81 | 41.21 | +66.11% | 1.201 | 1.363 | +13.50% | | worktree-copy-differs-from-anchor | 42 | 483 | 340 | 34.73 | 22.69 | -34.66% | 1.681 | 0.751 | -55.35% | | unresolved-cd-target | 6 | 209 | 197 | 4.96 | 9.82 | +97.93% | 0.240 | 0.325 | +35.25% |
Shares
| Share | v1.1.2 | To candidate (PROVISIONAL) | To main (PROVISIONAL) | Since candidate | |---|---:|---:|---:|---:| | Four-class / non-CI refusals | 185/1325 = 13.96% | 3358/24712 = 13.59% | 3723/28418 = 13.10% | 365/3706 = 9.85% | | Over-deny / judged (over-deny + true-positive) | 228/1222 = 18.66% | 4318/20250 = 21.32% | 4759/22448 = 21.20% | 441/2198 = 20.06% | | Unclear / non-CI refusals | 103/1325 = 7.77% | 4462/24712 = 18.06% | 5970/28418 = 21.01% | 1508/3706 = 40.69% |
Unclear refusals limit the over-deny share. They are left out of its denominator, and they grew from 7.77% to 40.69% of refusals since the candidate. Read the recent over-deny share with that in mind.
guard-pr-check-literal
| Window | Refusals | Sessions | /day | /1k guarded | /1k Bash | Over-deny | True-positive | Unclear | Over-deny / all | |---|---:|---:|---:|---:|---:|---:|---:|---:|---:| | v1.1.2 | 409 | 108 | 338.20 | 16.37 | 19.24 | 173 | 227 | 9 | 42.30% | | v1.1.3 to candidate (PROVISIONAL) | 6937 | 2284 | 385.70 | 12.99 | 15.55 | 2832 | 3716 | 389 | 40.82% | | v1.1.3 to main (PROVISIONAL) | 7811 | 2681 | 367.00 | 12.14 | 14.65 | 3119 | 4170 | 522 | 39.93% | | since candidate | 874 | 398 | 264.99 | 7.99 | 10.05 | 287 | 454 | 133 | 32.84% | | last 7 days | 1808 | 780 | 258.29 | 8.83 | 10.88 | 621 | 894 | 293 | 34.35% | | audit window | 1575 | 680 | 256.86 | 8.40 | 10.39 | 538 | 787 | 250 | 34.16% |
Top classes, last 7 days: text-mentions-gate-path 506, pipe-or-chain-beside-gate 493, redirect-beside-gate-script 282, git-exec-option-beside-gate-script 215, cd-before-relative-gate-path 93, worktree-copy-differs-from-anchor 73.
The all-tools audit's 1,056 is lower than this scan. The audit (specs/audits/NV-tool-health-and-secrets-audit-2026-11-02.md) counted 1,056 for 27 Oct to 2 Nov; this scan finds 1,575 over nearly the same dates, and 1,808 over a full 7 days. The audit reads worker digests, which cover 106,495 of 170,962 Bash calls (62%), while this scan reads every transcript. That coverage gap is the likely explanation, but it is inferred: I did not reconcile the two counts row by row, and the audit's exact end time is not stated.
Other two guards (count: /day, /1k guarded):
| Guard | v1.1.2 | To candidate (PROVISIONAL) | To main (PROVISIONAL) | Since candidate | |---|---:|---:|---:|---:| | block-chokepoint-env-prefix | 76: 62.84, 3.04 | 1596: 88.74, 2.99 | 1751: 82.27, 2.72 | 155: 47.00, 1.42 | | block-write-into-main-checkout | 26: 21.50, 1.04 | 952: 52.93, 1.78 | 1027: 48.25, 1.60 | 75: 22.74, 0.69 |
Guard-corpus replay
The corpora are N4088's, unchanged (N4088-guard-rates-evidence.zip on this ticket), with the same seed 4168 rows and deny controls. No new command was authored. Rows go to hooks on stdin and are never executed.
| Base to head | Guard | Rows | Exit | Regressions | Newly denied | Deny controls fired at base | Denied benign rows, base/head | |---|---|---:|---:|---:|---:|---:|---:| | 6897370e to 611cf0b7 | guard-pr-check-literal | 171 | 0 | 0 | 0 | 19/19 | 0/0 | | 6897370e to 611cf0b7 | block-chokepoint-env-prefix | 190 | 0 | 0 | 0 | 38/38 | 8/8 | | 6897370e to 611cf0b7 | block-write-into-main-checkout | 172 | 4 VACUOUS | 0 | 0 | 0/20 | 13/13 | | 6897370e to 7efda985 | guard-pr-check-literal | 171 | 0 | 0 | 0 | 19/19 | 0/0 | | 6897370e to 7efda985 | block-chokepoint-env-prefix | 190 | 0 | 0 | 0 | 38/38 | 8/8 | | 6897370e to 7efda985 | block-write-into-main-checkout | 172 | 4 VACUOUS | 0 | 0 | 0/20 | 13/13 | | v1.1.2 to 611cf0b7 | guard-pr-check-literal | 171 | 3 inconclusive | 0 | 19 | 0/19 | 0/0 | | v1.1.2 to 611cf0b7 | block-chokepoint-env-prefix | 190 | 3 inconclusive | 0 | 38 | 0/38 | 8/8 | | v1.1.2 to 611cf0b7 | block-write-into-main-checkout | 172 | 4 VACUOUS | 0 | 0 | 0/20 | 13/13 | | v1.1.2 to 7efda985 | guard-pr-check-literal | 171 | 3 inconclusive | 0 | 19 | 0/19 | 0/0 | | v1.1.2 to 7efda985 | block-chokepoint-env-prefix | 190 | 3 inconclusive | 0 | 38 | 0/38 | 8/8 | | v1.1.2 to 7efda985 | block-write-into-main-checkout | 172 | 4 VACUOUS | 0 | 0 | 0/20 | 13/13 |
- Pre-fix base: this is the valid comparison, the same base N4088 used. It repeats N4088's numbers at the candidate and holds at main.
- Class 4: 0 regressions here proves nothing, because all 20 deny controls pass on both sides. This is the known gap on HIMMEL-7494 Plan 4.
- v1.1.2 base: I added this because the ticket compares versions, and it does not give a usable comparison. The deny controls never fired at v1.1.2, so exit 3 is the tool's inconclusive result. The newly denied rows equal the deny-expected counts, and benign denials do not change, so no benign row is newly denied and no bug is filed. Why the controls do not fire at v1.1.2 is not established: my one lookup was refused (row 2 below) and I did not retry it.
Refusals this run hit
Both fall after the window end, so neither is in any count above. A final-cut scan picks them up by itself, with the verdicts below.
| # | UTC | Guard | Friction class / verdict | Actual | Command shape | |---:|---|---|---|---|---| | 1 | 2026-11-02T03:28:40Z | block-edit-live-settings | live-settings-named / true-positive | over-deny, misjudged by friction | sed -n <range> <audit .md>; cd <scratch dir> && sha256sum -c <sums file> 2>&1 / grep -v <pattern>; sha256sum <three .jsonl> (read-only; the text names no settings file) | | 2 | 2026-11-02T03:38:34Z | guard-pr-check-literal | text-mentions-gate-path / over-deny | over-deny | git show <sha>:<hook path> / grep ...; printf ...; git cat-file -e <sha>:<gate script path> && ...; git ls-tree ... / grep ... (read-only, at HEAD 7efda985) |
In the shapes, / stands for a pipe. Row 1's cause was not investigated, and it is one sample.
Limitations
- Short baseline: the v1.1.2 window is only 1.21 days, so its rates are noisy. This is an observational comparison, not attribution to any commit.
- Mixed window: v1.1.3 contains both pre-fix and post-fix days. #3727 merged at 2026-10-24T08:50:26Z (0598c7cf2d3bb456000fde94627127e56520b54b) and the other class fixes landed later in #3838 (see HIMMEL-8140). No window start was moved. The since-candidate row shows lower recent rates, but it is context, not a version row.
- Denominator: guarded calls are assistant tool_use blocks named Bash, Edit, Write, MultiEdit or NotebookEdit. They count scope-eligible calls, not hook dispatches, and sessions may carry older hook copies.
- Scope: station transcripts only, both lanes: 7,078 files, 0 unreadable, 0 invalid JSON lines. CI re-polls are excluded from refusals.
- Classifier: friction.py at 7efda985 differs from 611cf0b7 only by a leg-to-worker rename in worker-doc aggregation, so classification is unchanged. Guard wording may still have moved.
Checks
- Reproduction: the v1.1.2 and to-candidate rows match N4088's 10-29 comment on every class count, denominator and share.
- Corpora: corpus sha256 values equal N4088's published ones (398397a9..., b2e5d78b..., 7daf2828...). The zip's SHA256SUMS file was not run, because the command carrying it was refused (row 1).
- Side effect: each diff run appended its normal row to ~/.himmel/eval-runs.jsonl (12 rows). No repo file changed; friction ran without --record.
- HIMMEL-7006: its cut checklist links this ticket (comments of 10-28 and 10-29).
Commands
Adapters and raw output are in N4479-guard-rates-evidence.zip on this ticket. S is this session's scratchpad, TMP_DIR/claude-1000/-home-overlord-Documents-github-himmel--claude-worktrees-fix-himmel-8020-guard-window/79a2a34d-5374-49c9-bf1b-d6d363ee4459/scratchpad, and R is the worktree /home/fixture/Documents/github/himmel/.claude/worktrees/fix+himmel-8020-guard-window at 7efda9856172c0f81af2088cd73472daff7ff7f1.
python3 -I S/measure.py R S/measurement.json v1.1.2=2026-10-10T15:20:09Z,2026-10-11T20:21:36Z v1.1.3_to_candidate=2026-10-11T20:21:36Z,2026-10-29T20:00:22Z v1.1.3_to_main=2026-10-11T20:21:36Z,2026-11-02T03:09:47Z since_candidate=2026-10-29T20:00:22Z,2026-11-02T03:09:47Z last_7d=2026-10-26T03:09:47Z,2026-11-02T03:09:47Z audit_window=2026-10-27T00:00:00Z,2026-11-02T03:09:47Z
python3 -I S/replay.py R S/n4088/x S/replay-out 6897370e987b57b3e572ab71bf9b7218f49c52a2 611cf0b7a19afc5f922dcf269037d507853f30da 7efda9856172c0f81af2088cd73472daff7ff7f1
python3 -I S/replay.py R S/n4088/x S/replay-out 10f3e6cd2e7fa09d67cc3c70f53e668e9cbaf2ae 611cf0b7a19afc5f922dcf269037d507853f30da 7efda9856172c0f81af2088cd73472daff7ff7f1
python3 -I S/render.py S/measurement.json
python3 -I S/own_row.py R <this session's transcript .jsonl>
Each replay row runs as:
/usr/bin/python3 -I scripts/eval/guard-corpus/diff --base sha:<base>:scripts/hooks/<guard>.sh --head sha:<head>:scripts/hooks/<guard>.sh --corpus S/n4088/x/<guard>.jsonl --jobs 2 --timeout-run 30
Owed: the final-cut row
Run these once HIMMEL-7006 publishes the cut sha, before the tag, from a checkout R at that sha, with the two zips unpacked into S and S/n4088/x. <cut time UTC> is the commit time of <cut sha> from the first command.
git show -s --format='%H %cI' <cut sha>
python3 -I S/measure.py R S/measurement.json v1.1.2=2026-10-10T15:20:09Z,2026-10-11T20:21:36Z v1.1.3=2026-10-11T20:21:36Z,<cut time UTC>
python3 -I S/replay.py R S/n4088/x S/replay-out 6897370e987b57b3e572ab71bf9b7218f49c52a2 <cut sha>
render.py expects the window labels used above, so adjust its labels for the v1.1.3 window.

### Yotam Leopold — 2026-11-05T14:43:36.531+0100

HIMMEL-8020: guard refusal rates, v1.1.3 window against v1.1.2, CANDIDATE row at 45ecb0c3 (2026-11-05, worker N4840)
This is a CANDIDATE row, not the cut. v1.1.3 has no cut sha and no tag yet (VERSION reads 1.1.2; HIMMEL-7006 runs last). The v1.1.3 window here ends at base sha 45ecb0c3c8ee3a75bfffe1afc23f51edb3fcd32f. The final-cut row is still owed (re-run commands at the bottom); the ticket stays open.
Result
- Not a pass. Against v1.1.2, the v1.1.3 window to 45ecb0c3 shows higher per-day rates for text-mentions-gate-path (+12.11%), seam-var-beside-obfuscated-path (+60.24%) and unresolved-cd-target (+98.46%), and higher per-1,000-guarded-call rates for seam-var (+10.27%) and unresolved-cd (+36.58%). The judged over-deny share rose from 18.66% to 21.18%. HIMMEL-8139 (Bug, To Do) already owns these release-window rises.
- worktree-copy-differs-from-anchor fell on both measures (-41.55% per day, -59.77% per 1,000 calls).
- Compared with the 11-02 row to 7efda985, the text-mentions and seam-var rises shrank (per day +14.38% to +12.11% and +66.11% to +60.24%; seam-var per 1,000 calls +13.50% to +10.27%), while unresolved-cd grew slightly (per day +97.93% to +98.46%, per 1,000 calls +35.25% to +36.58%). The days since the 611cf0b7 candidate run lower than the v1.1.2 baseline on three of four classes per 1,000 calls (see the since-candidate row), but that row is context, not a version row.
- Corpus replay at 45ecb0c3 is not green. From the pre-fix base 6897370e, guard-pr-check-literal and block-chokepoint-env-prefix show 0 regressions and 0 newly denied rows with every deny control firing. block-write-into-main-checkout exits 4 VACUOUS: all 20 deny controls are allowed on both sides, so class 4 is not certified (the known gap, HIMMEL-7494 Plan 4). No regression or newly denied row was found, so no new bug is listed for filing.
Windows
Tags are lightweight, so tag times are commit times. The v1.1.2 window is final.
| Window | Status | Start | End (exclusive) | UTC interval | Days | Guarded calls | Bash calls | |---|---|---|---|---|---:|---:|---:| | v1.1.2 | baseline (final) | v1.1.1 e9250edf39f801eae6780bee53b7b7e267a84d8a | v1.1.2 10f3e6cd2e7fa09d67cc3c70f53e668e9cbaf2ae | 2026-10-10T15:20:09Z to 2026-10-11T20:21:36Z | 1.209340 | 24985 | 21262 | | v1.1.3 to 45ecb0c3 | CANDIDATE | v1.1.2 10f3e6cd | 45ecb0c3c8ee3a75bfffe1afc23f51edb3fcd32f | 2026-10-11T20:21:36Z to 2026-11-05T12:39:39Z | 24.679201 | 740896 | 612696 | | v1.1.3 to 611cf0b7 | reproduction check | v1.1.2 10f3e6cd | 611cf0b7a19afc5f922dcf269037d507853f30da | 2026-10-11T20:21:36Z to 2026-10-29T20:00:22Z | 17.985255 | 534108 | 446126 | | since 611cf0b7 | context only | 611cf0b7 | 45ecb0c3 | 2026-10-29T20:00:22Z to 2026-11-05T12:39:39Z | 6.693947 | 206788 | 166570 | | last 7 days | context only | | 45ecb0c3 | 2026-10-29T12:39:39Z to 2026-11-05T12:39:39Z | 7.000000 | 213382 | 172057 |
Four classes: v1.1.3 to 45ecb0c3 (CANDIDATE) against v1.1.2
| Class | v1.1.2 n | n | Sessions | v1.1.2/day | /day | Change/day | v1.1.2/1k | /1k | Change/1k | |---|---:|---:|---:|---:|---:|---:|---:|---:|---:| | text-mentions-gate-path | 107 | 2448 | 1567 | 88.48 | 99.19 | +12.11% | 4.283 | 3.304 | -22.85% | | seam-var-beside-obfuscated-path | 30 | 981 | 743 | 24.81 | 39.75 | +60.24% | 1.201 | 1.324 | +10.27% | | worktree-copy-differs-from-anchor | 42 | 501 | 356 | 34.73 | 20.30 | -41.55% | 1.681 | 0.676 | -59.77% | | unresolved-cd-target | 6 | 243 | 230 | 4.96 | 9.85 | +98.46% | 0.240 | 0.328 | +36.58% |
Context, since 611cf0b7 (6.69 days): text-mentions 524 (78.28/day, 2.534/1k), seam-var 182 (27.19/day, 0.880/1k), worktree-copy 53 (7.92/day, 0.256/1k), unresolved-cd 56 (8.37/day, 0.271/1k).
Shares
| Share | v1.1.2 | v1.1.3 to 45ecb0c3 (CANDIDATE) | v1.1.3 to 611cf0b7 | Since 611cf0b7 | Last 7 days | |---|---:|---:|---:|---:|---:| | Four-class / non-CI refusals | 185/1325 = 13.96% | 4173/31944 = 13.06% | 3358/24712 = 13.59% | 815/7232 = 11.27% | 839/7499 = 11.19% | | Over-deny / judged (over-deny + true-positive) | 228/1222 = 18.66% | 5283/24941 = 21.18% | 4318/20250 = 21.32% | 965/4691 = 20.57% | 995/4822 = 20.63% | | Unclear / non-CI refusals | 103/1325 = 7.77% | 7003/31944 = 21.92% | 4462/24712 = 18.06% | 2541/7232 = 35.14% | 2677/7499 = 35.70% |
Unclear refusals are left out of the over-deny denominator, and they are now about a third of recent refusals, so read the recent over-deny share with that in mind.
Per guard
| Guard | v1.1.2 n: /day, /1k | v1.1.3 to 45ecb0c3: n: /day, /1k | Since 611cf0b7 | Last 7 days | |---|---:|---:|---:|---:| | guard-pr-check-literal | 409: 338.20, 16.37 | 8799: 356.54, 11.88 | 1862: 278.16, 9.00 | 1911: 273.00, 8.96 | | block-chokepoint-env-prefix | 76: 62.84, 3.04 | 1992: 80.72, 2.69 | 396: 59.16, 1.92 | 411: 58.71, 1.93 | | block-write-into-main-checkout | 26: 21.50, 1.04 | 1132: 45.87, 1.53 | 180: 26.89, 0.87 | 188: 26.86, 0.88 |
guard-pr-check-literal over-deny share of all its refusals: v1.1.2 42.30%, v1.1.3 to 45ecb0c3 39.11% (3441 over-deny, 4693 true-positive, 665 unclear), last 7 days 32.60%. Top classes, last 7 days: pipe-or-chain-beside-gate 543, text-mentions-gate-path 537, redirect-beside-gate-script 346, git-exec-option-beside-gate-script 237, cd-before-relative-gate-path 75, worktree-copy-differs-from-anchor 53.
Guard-corpus replay at 45ecb0c3
The corpora are N4088's, unchanged (sha256 below equal the published values): generator seed 4168, 152 benign transforms, guard-specific deny controls. Rows go to the hooks on stdin and are never executed; guard-corpus/diff reads both hook versions by sha: (git show), no checkout.
| Base to head | Guard | Rows | Exit | Regressions | Newly denied | Deny controls fired at base | Denied benign rows, base/head | Corpus sha256 | |---|---|---:|---:|---:|---:|---:|---:|---| | 6897370e to 45ecb0c3 | guard-pr-check-literal | 171 | 0 | 0 | 0 | 19/19 | 0/0 | 398397a9… | | 6897370e to 45ecb0c3 | block-chokepoint-env-prefix | 190 | 0 | 0 | 0 | 38/38 | 8/8 | b2e5d78b… | | 6897370e to 45ecb0c3 | block-write-into-main-checkout | 172 | 4 VACUOUS | 0 | 0 | 0/20 | 13/13 | 7daf2828… |
Identical to the 611cf0b7 and 7efda985 replays. Class 4's 0 regressions proves nothing (HIMMEL-7494 Plan 4). The v1.1.2-base replay was not repeated: on 11-02 its deny controls never fired (exit 3, inconclusive), so it adds no comparison.
Checks
- Reproduction: the v1.1.2 and to-611cf0b7 rows match the 10-29 (N4088) and 11-02 (N4479) comments on every class count, denominator and share.
- Classifier: scripts/eval/friction/friction.py has no commit between 7efda985 and 45ecb0c3, so classification is the 11-02 classifier.
- Scope: station transcripts only, both lanes (~/.claude/projects and ~/.claude-codex/projects): 8,652 files, 0 unreadable, 0 invalid JSON lines; 40,263 classified rows. CI re-polls are excluded from refusals. Counts only; no transcript text is copied.
- Side effect: each diff run appended its normal row to ~/.himmel/eval-runs.jsonl (3 rows). No repo file changed; friction ran without --record.
Limitations
- The v1.1.2 baseline is 1.21 days, so its rates are noisy. Observational window comparison, not attribution to a commit.
- The v1.1.3 window mixes pre-fix and post-fix days (#3727 merged 2026-10-24T08:50:26Z; the other class fixes in #3838, see HIMMEL-8140). No window start was moved.
- Guarded calls are assistant tool_use blocks named Bash, Edit, Write, MultiEdit or NotebookEdit: scope-eligible calls, not hook dispatches; sessions may carry older hook copies.
Commands
S is a scratch directory holding the adapters measure.py, replay.py and render.py from N4479-guard-rates-evidence.zip (unchanged; sha256 75708996…, 3690f42a…, 5cddc0a2…) and the N4088 corpora unpacked from N4088-guard-rates-evidence.zip into S/n4088/x. R is a checkout at the sha being measured (here the worktree at 45ecb0c3).
JIRA_PROJECT_KEY=HIMMEL node <primary>/scripts/jira/dist/index.js download HIMMEL-8020 --all --out S/zips
git show -s --format='%H %cI' 45ecb0c3c8ee3a75bfffe1afc23f51edb3fcd32f v1.1.2 v1.1.1
git log --oneline 7efda9856172c0f81af2088cd73472daff7ff7f1..45ecb0c3c -- scripts/eval/friction/friction.py
python3 -I S/measure.py R S/measurement.json v1.1.2=2026-10-10T15:20:09Z,2026-10-11T20:21:36Z v1.1.3_to_candidate=2026-10-11T20:21:36Z,2026-10-29T20:00:22Z v1.1.3_to_main=2026-10-11T20:21:36Z,2026-11-05T12:39:39Z since_candidate=2026-10-29T20:00:22Z,2026-11-05T12:39:39Z last_7d=2026-10-29T12:39:39Z,2026-11-05T12:39:39Z
python3 -I S/replay.py R S/n4088/x S/replay-out 6897370e987b57b3e572ab71bf9b7218f49c52a2 45ecb0c3c8ee3a75bfffe1afc23f51edb3fcd32f
python3 -I S/render.py S/measurement.json
render.py names the windows v1.1.3tocandidate and v1.1.3tomain; here v1.1.3tomain is the window to 45ecb0c3. Each replay row runs as:
/usr/bin/python3 -I scripts/eval/guard-corpus/diff --base sha:6897370e987b57b3e572ab71bf9b7218f49c52a2:scripts/hooks/<guard>.sh --head sha:45ecb0c3c8ee3a75bfffe1afc23f51edb3fcd32f:scripts/hooks/<guard>.sh --corpus S/n4088/x/<guard>.jsonl --jobs 2 --timeout-run 30
Evidence: N4840-guard-rates-evidence.zip on HIMMEL-8020 (measurement.json, replay summary and logs; no transcript content).
Owed: the final-cut row (chief, before the v1.1.3 tag)
Once HIMMEL-7006 publishes the cut sha, from a checkout R at that sha, with the two earlier zips unpacked as above. <cut time UTC> is the commit time of <cut sha>, converted to UTC, from the first command.
git show -s --format='%H %cI' <cut sha>
git log --oneline 45ecb0c3c8ee3a75bfffe1afc23f51edb3fcd32f..<cut sha> -- scripts/eval/friction/friction.py
python3 -I S/measure.py R S/measurement.json v1.1.2=2026-10-10T15:20:09Z,2026-10-11T20:21:36Z v1.1.3_to_candidate=2026-10-11T20:21:36Z,2026-11-05T12:39:39Z v1.1.3_to_main=2026-10-11T20:21:36Z,<cut time UTC> last_7d=<cut time UTC minus 7 days>,<cut time UTC>
python3 -I S/replay.py R S/n4088/x S/replay-out 6897370e987b57b3e572ab71bf9b7218f49c52a2 <cut sha>
python3 -I S/render.py S/measurement.json
With these labels render.py prints the cut row as v1.1.3tomain and this candidate as v1.1.3tocandidate, so the cut row reads directly against both v1.1.2 and this row. A non-empty friction.py log in the second command means the classifier moved: say so beside the row.

### Yotam Leopold — 2026-11-06T02:25:37.484+0100

HIMMEL-8020: guard refusal rates, v1.1.3 window against v1.1.2, CANDIDATE row at 8cf0f179 (2026-11-06, worker N4888)
This is a CANDIDATE row, not the cut. v1.1.3 has no cut sha and no tag yet. The v1.1.3 window here ends at origin/main 8cf0f179bdca4299808428fbd372a322b576cdd4. The final-cut row is still owed (commands at the bottom); the ticket stays open.
Result
- NOT A PASS. Against v1.1.2:
  - seam-var-beside-obfuscated-path rose on both rates (+58.60% per day, +9.52% per 1,000 guarded calls).   - unresolved-cd-target rose on both rates (+98.46% per day, +37.04% per 1,000 guarded calls).   - text-mentions-gate-path rose per day (+11.42%) and fell per 1,000 guarded calls (-23.06%).   - worktree-copy-differs-from-anchor fell on both rates (-42.27% per day, -60.13% per 1,000 guarded calls).   - The judged over-deny share rose from 18.66% to 21.20%.
- The v1.1.2 baseline is noisy: it covers only 1.21 days and 24,985 guarded calls.
- Bug: HIMMEL-8139 already owns these release-window rises, so no duplicate was filed (chief ruling); the numbers are posted there. It sits in v1.1.4 while this row blocks the v1.1.3 cut through HIMMEL-7006. Placement is the chief's call, going to the release manager.
- Corpus replay at 8cf0f179 is not fully certified. guard-pr-check-literal and block-chokepoint-env-prefix: 0 regressions, 0 newly denied, every deny control fired. block-write-into-main-checkout: exit 4 VACUOUS; all 20 deny controls were allowed on both sides, so it certifies nothing (the known gap, HIMMEL-7494 Plan 4). No regression or newly denied row was found, so no replay bug was filed.
Windows
Tags are lightweight, so tag times are commit times. End times are exclusive.
| Window | Status | Start | End | UTC interval | Days | Commits | Guarded calls | Bash calls | |---|---|---|---|---|---:|---:|---:|---:| | v1.1.2 | baseline (final) | v1.1.1 e9250edf39f801eae6780bee53b7b7e267a84d8a | v1.1.2 10f3e6cd2e7fa09d67cc3c70f53e668e9cbaf2ae | 2026-10-10T15:20:09Z to 2026-10-11T20:21:36Z | 1.209340 | 86 | 24985 | 21262 | | v1.1.3 to 8cf0f179 | CANDIDATE | v1.1.2 10f3e6cd | 8cf0f179bdca4299808428fbd372a322b576cdd4 | 2026-10-11T20:21:36Z to 2026-11-06T00:51:43Z | 25.187581 | 2255 | 753572 | 623298 | | v1.1.3 to 45ecb0c3 | reproduction check | v1.1.2 10f3e6cd | 45ecb0c3c8ee3a75bfffe1afc23f51edb3fcd32f | 2026-10-11T20:21:36Z to 2026-11-05T12:39:39Z | 24.679201 | | 740896 | 612696 | | v1.1.3 to 611cf0b7 | reproduction check | v1.1.2 10f3e6cd | 611cf0b7a19afc5f922dcf269037d507853f30da | 2026-10-11T20:21:36Z to 2026-10-29T20:00:22Z | 17.985255 | | 534108 | 446126 | | before #3727 | reproduction check | | #3727 merge | 2026-10-10T08:50:26Z to 2026-10-24T08:50:26Z | 14.000000 | | 395020 | 332434 | | since #3727 | context only | #3727 merge | 8cf0f179 | 2026-10-24T08:50:26Z to 2026-11-06T00:51:43Z | 12.667558 | | 385966 | 314242 | | last 7 days | context only | | 8cf0f179 | 2026-10-30T00:51:43Z to 2026-11-06T00:51:43Z | 7.000000 | | 214395 | 172890 |
Four classes: v1.1.3 to 8cf0f179 (CANDIDATE) against v1.1.2
| Class | v1.1.2 n | n | Sessions | v1.1.2/day | /day | Change/day | v1.1.2/1k | /1k | Change/1k | |---|---:|---:|---:|---:|---:|---:|---:|---:|---:| | text-mentions-gate-path | 107 | 2483 | 1591 | 88.48 | 98.58 | +11.42% | 4.283 | 3.295 | -23.06% | | seam-var-beside-obfuscated-path | 30 | 991 | 753 | 24.81 | 39.34 | +58.60% | 1.201 | 1.315 | +9.52% | | worktree-copy-differs-from-anchor | 42 | 505 | 358 | 34.73 | 20.05 | -42.27% | 1.681 | 0.670 | -60.13% | | unresolved-cd-target | 6 | 248 | 235 | 4.96 | 9.85 | +98.46% | 0.240 | 0.329 | +37.04% |
Context only, not version rows:
| Class | Before #3727: n, /day, /1k | Since #3727: n, /day, /1k | Last 7 days: n, /day, /1k | |---|---:|---:|---:| | text-mentions-gate-path | 1518, 108.43, 3.843 | 1083, 85.49, 2.806 | 554, 79.14, 2.584 | | seam-var-beside-obfuscated-path | 647, 46.21, 1.638 | 375, 29.60, 0.972 | 186, 26.57, 0.868 | | worktree-copy-differs-from-anchor | 416, 29.71, 1.053 | 136, 10.74, 0.352 | 55, 7.86, 0.257 | | unresolved-cd-target | 159, 11.36, 0.403 | 98, 7.74, 0.254 | 59, 8.43, 0.275 |
Shares
| Share | v1.1.2 | v1.1.3 to 8cf0f179 (CANDIDATE) | Before #3727 | Since #3727 | Last 7 days | |---|---:|---:|---:|---:|---:| | Four-class / non-CI refusals | 185/1325 = 13.96% | 4227/32327 = 13.08% | 2740/20031 = 13.68% | 1692/13756 = 12.30% | 854/7473 = 11.43% | | Over-deny / judged (over-deny + true-positive) | 228/1222 = 18.66% | 5344/25202 = 21.20% | 3516/17323 = 20.30% | 2076/9234 = 22.48% | 1009/4855 = 20.78% | | Unclear / non-CI refusals | 103/1325 = 7.77% | 7125/32327 = 22.04% | 2708/20031 = 13.52% | 4522/13756 = 32.87% | 2618/7473 = 35.03% |
Unclear refusals are left out of the over-deny denominator, and they are about a third of recent refusals, so read the recent over-deny share with that in mind. The published 10.8% before-row share is not recomputable with today's classifier (HIMMEL-8139); 13.68% is the comparable current-definition figure, and neither the since-#3727 nor the last-7-days share is half of it.
Per guard
| Guard | v1.1.2 n: /day, /1k | v1.1.3 to 8cf0f179 n: /day, /1k | Since #3727 | Last 7 days | |---|---:|---:|---:|---:| | guard-pr-check-literal | 409: 338.20, 16.37 | 8909: 353.71, 11.82 | 3674: 290.03, 9.52 | 1951: 278.71, 9.10 | | block-chokepoint-env-prefix | 76: 62.84, 3.04 | 2013: 79.92, 2.67 | 756: 59.68, 1.96 | 408: 58.29, 1.90 | | block-write-into-main-checkout | 26: 21.50, 1.04 | 1147: 45.54, 1.52 | 452: 35.68, 1.17 | 192: 27.43, 0.90 |
guard-pr-check-literal over-deny share of all its refusals: v1.1.2 42.30% (173/409), v1.1.3 to 8cf0f179 39.06% (3480/8909), last 7 days 32.85% (641/1951). Top classes, last 7 days: pipe-or-chain-beside-gate 555, text-mentions-gate-path 554, redirect-beside-gate-script 351, git-exec-option-beside-gate-script 239, cd-before-relative-gate-path 71, worktree-copy-differs-from-anchor 55.
Guard-corpus replay at 8cf0f179
The corpora are N4088's, unchanged (sha256 below equal the published values). Rows go to the hooks on stdin and are never executed; guard-corpus/diff reads both hook versions by sha: (git show), no checkout.
| Base to head | Guard | Rows | Exit | Regressions | Newly denied | Deny controls fired at base | Denied benign rows, base/head | Corpus sha256 | |---|---|---:|---:|---:|---:|---:|---:|---| | 6897370e to 8cf0f179 | guard-pr-check-literal | 171 | 0 | 0 | 0 | 19/19 | 0/0 | 398397a9… | | 6897370e to 8cf0f179 | block-chokepoint-env-prefix | 190 | 0 | 0 | 0 | 38/38 | 8/8 | b2e5d78b… | | 6897370e to 8cf0f179 | block-write-into-main-checkout | 172 | 4 VACUOUS | not certified | not certified | 0/20 | 13/13 | 7daf2828… |
The first two rows count because their deny controls fired. The third row's zero counts prove nothing: the tool reports that neither side denied any deny-expected row (HIMMEL-7494 Plan 4). Not repeated from a v1.1.2 base: on 11-02 its deny controls never fired (exit 3, inconclusive).
Checks
- Reproduction: the v1.1.2, to-45ecb0c3 and to-611cf0b7 rows match the published rows on class counts, guarded calls and shares. The before-#3727 row reproduces 1518/647/416/159 and 2740/20031.
- Classifier and replay code: git log 45ecb0c3..8cf0f179 is empty for friction.py, guard-corpus, scripts/hooks/lib, sandbox-run.sh and the three guard files, so the 0.51 days added since the last row use the same code.
- Scope: station transcripts only, both lanes (~/.claude/projects and ~/.claude-codex/projects): 8,818 files, 0 unreadable, 0 invalid JSON lines, 40,838 classified rows. CI re-polls are excluded from refusals. Counts only; no transcript text is copied.
- Side effect: each diff run appended its normal row to ~/.himmel/eval-runs.jsonl (3 rows: 20261106T012242Z-guard-corpus-2f6fc6, 20261106T012313Z-guard-corpus-2f3396, 20261106T012347Z-guard-corpus-546691). No repo file changed; friction ran without --record.
Limitations
- The v1.1.2 baseline is 1.21 days, so its rates are noisy. This is an observational window comparison, not attribution to a commit.
- The v1.1.3 window mixes pre-fix and post-fix days (#3727 merged 2026-10-24T08:50:26Z; the other class fixes in #3838). No window start was moved.
- Guarded calls are assistant tool_use blocks named Bash, Edit, Write, MultiEdit or NotebookEdit: scope-eligible calls, not hook dispatches; sessions may carry older hook copies.
- The tables were not produced by render.py. The auto mode classifier denied it this session with no explanation, and it was not retried (chief ruling). They were built by hand from measurement.json and the change percentages checked by hand against its unrounded values.
- The replay did not run through replay.py. Its reissue was refused by a repeat guard, so the three documented diff rows ran directly (chief ruling). Corpus hashes were taken separately with sha256sum.
- Evidence is not attached this run: measurement.json stayed in the session scratchpad. Re-running the commands below regenerates it.
Commands
S is a scratch directory holding the adapters measure.py and render.py from N4479-guard-rates-evidence.zip (unchanged; sha256 75708996…, 5cddc0a2…) and the N4088 corpora unpacked from N4088-guard-rates-evidence.zip into S/n4088/x. R is this worktree at 8cf0f179.
JIRA_PROJECT_KEY=HIMMEL node <primary>/scripts/jira/dist/index.js download HIMMEL-8020 --all --out S/zips
git show -s --format='%H %cI' origin/main v1.1.2 v1.1.1
git rev-list --count 10f3e6cd2e7fa09d67cc3c70f53e668e9cbaf2ae..8cf0f179bdca4299808428fbd372a322b576cdd4
git rev-list --count e9250edf39f801eae6780bee53b7b7e267a84d8a..10f3e6cd2e7fa09d67cc3c70f53e668e9cbaf2ae
git log --oneline 45ecb0c3c8ee3a75bfffe1afc23f51edb3fcd32f..origin/main -- scripts/eval/friction/friction.py scripts/eval/guard-corpus/diff
python3 -I S/measure.py R S/measurement.json v1.1.2=2026-10-10T15:20:09Z,2026-10-11T20:21:36Z v1.1.3_to_candidate=2026-10-11T20:21:36Z,2026-11-05T12:39:39Z v1.1.3_to_main=2026-10-11T20:21:36Z,2026-11-06T00:51:43Z v1.1.3_to_611cf0b7=2026-10-11T20:21:36Z,2026-10-29T20:00:22Z before_3727=2026-10-10T08:50:26Z,2026-10-24T08:50:26Z since_3727=2026-10-24T08:50:26Z,2026-11-06T00:51:43Z last_7d=2026-10-30T00:51:43Z,2026-11-06T00:51:43Z
Each replay row ran from R as one command, for the three guards:
/usr/bin/python3 -I scripts/eval/guard-corpus/diff --base sha:6897370e987b57b3e572ab71bf9b7218f49c52a2:scripts/hooks/<guard>.sh --head sha:8cf0f179bdca4299808428fbd372a322b576cdd4:scripts/hooks/<guard>.sh --corpus S/n4088/x/<guard>.jsonl --jobs 2 --timeout-run 30
Owed: the final-cut row (chief, before the v1.1.3 tag)
Once HIMMEL-7006 publishes the cut sha, from a checkout R at that sha, with the zips unpacked as above. <cut time UTC> is the commit time of <cut sha>, converted to UTC, from the first command. A non-empty log in the second command means the classifier or replay tool moved: say so beside the row.
git show -s --format='%H %cI' <cut sha>
git log --oneline 8cf0f179bdca4299808428fbd372a322b576cdd4..<cut sha> -- scripts/eval/friction/friction.py scripts/eval/guard-corpus/diff
python3 -I S/measure.py R S/measurement.json v1.1.2=2026-10-10T15:20:09Z,2026-10-11T20:21:36Z v1.1.3_to_candidate=2026-10-11T20:21:36Z,2026-11-06T00:51:43Z v1.1.3_to_main=2026-10-11T20:21:36Z,<cut time UTC> last_7d=<cut time UTC minus 7 days>,<cut time UTC>
Then the three replay rows above with <cut sha> as the head.
