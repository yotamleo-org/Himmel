---
key: "HIMMEL-9228"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["operator-directed","phase:sliced","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-05T03:53:28.968+0100"
updated: "2026-11-19T10:38:37.129+0100"
resolution: "Done"
resolved: "2026-11-19T10:38:36.323+0100"
sector: "Quality & proof"
links:
  blocks: []
  blocked_by: ["HIMMEL-9755"]
  relates: ["relates to HIMMEL-9528","relates to HIMMEL-9658","relates to HIMMEL-9879","relates to HIMMEL-9979","relates to HIMMEL-10054","relates to HIMMEL-10252"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9228.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9228: Quality & proof: the repo carries no ticket numbers in comments, headings or docs

## Description

Impact
The repo is full of ticket numbers: about 19,800 references to HIMMEL keys in about 2,000 files (code comments, test row names, docs headings and prose). A reader has to look tickets up to understand the code, and the numbers mean nothing to an adopter. The comment-cleanup agent and skill we added are only run by hand, so nothing stops new ones.
What
Remove ticket IDs from in-repo text (comments, headings, docs prose, test names) and add a gate so they cannot come back. Commit messages and PR titles keep their ticket ID.
Why
Operator, verbatim (decision 572): "why do we still have ticket numbers in our repo? remove them all. what happens to our comments sicko and the comments rules we added. (this is not a comment but a headline but we need to fix those as well)". Structural over instructional: a lint gate, not more prose.
Plan
1. Inventory every HIMMEL-<n> reference by kind (code comment, heading, docs prose, test row name, fixture or data, changelog, mirror copy) and decide which kinds must stay (data the code reads, fixtures, vendored provenance lines) with a reason each.
2. Write the rule and the gate: a CI lint (and pr-check step) that refuses a new ticket ID in a changed line outside the allowed kinds; wire comment-sicko or the no-comments skill into pr-check where it fits.
3. Remove the references in slices by directory, each slice one PR, each replacing the ID with the plain reason it stood for (never just deleting context).
4. Confirm the lint passes on the whole tree at the end.
DoD
- An inventory with counts per kind and an allowlist with reasons.
- A lint row RED on a test change that adds # HIMMEL-1234 to a comment and GREEN without it.
- The whole-tree lint exits 0 at the last slice.
- pr-check runs the comment rule on every PR.
Proof
Per the signed plan (decision 582, specs/plans/HIMMEL-9230-comment-rules-wiring.md, Task Z): bash scripts/one-shot/check-ticket-refs.sh over the whole tree exits 0, its output pasted in the Z PR body; the script is created by HIMMEL-9230 S0, is hand-run and has no suite of its own (scripts/ci/check-removal-ratchets.sh forbids one under scripts/one-shot/). Each slice R1 to R9b runs it first with --paths and expects exit 1, then exit 0 after the slice. The RED/GREEN row for a newly added # HIMMEL-1234 is HIMMEL-9230 S0's, in scripts/lint/test-check-history-comments.sh (cases 19 to 29), not a new scripts/ci check; after Task Z removes their ticket clause, scripts/docs/test-site-guides.sh, scripts/docs/test-readme-hygiene.sh, scripts/docs/test-adoption-trail.sh and scripts/config-ui/tests/workflow-page.test.ts still pass.
Agent detail
Design leg first (minerva spec and plan, operator signs), then build slices. Related: comment-sicko (.claude/agents/comment-sicko.md), no-comments skill (.claude/skills/no-comments/SKILL.md), the full-tree retired-term check (an existing lint pattern to copy), CLAUDE.md commit-ID rule (keep).

## Comments

### Yotam Leopold — 2026-11-05T05:06:16.662+0100

Spec signed by the operator (decision 582, 2026-11-05)
The operator signed the spec and plan with defaults A1 to A8 as written, verbatim: "signed".
- Spec: specs/designs/HIMMEL-9230-comment-rules-wiring.md (state repo)
- Plan: specs/plans/HIMMEL-9230-comment-rules-wiring.md
- Sign-off HTML: specs/designs/HIMMEL-9230-comment-rules-wiring.html
Build order: HIMMEL-9230 ships as S0 (gate), S0b (CI cleanup), S1 (retire check-no-ticket-id-in-user-strings), then S2 (/pr-check step 3.7 and clear gate 4g). S2 waits for PRs 4733 and 4690. HIMMEL-9228 follows as R1 to R9b, then Z.

### Yotam Leopold — 2026-11-05T19:00:41.219+0100

WORKER N6457 (wrapped)
PRs: #5537@4ee4d0fae
Jira status: IN CI
last move: In Progress -> IN CI

### Yotam Leopold — 2026-11-05T23:24:25.193+0100

PR #4788 (yotamleo-org/Himmel) merged @ cd6e1d337e0357ecc210e71f76079c0ad1f526a6 as a partial merge; the ticket is not complete. Remaining: slice R6 (scripts/jira, scripts/telegram, scripts/himmelctl) under worker N4861, and Task Z (the final whole-tree pass over the 6 kept lines and anything unreadable). HIMMEL-9228 stays In Progress after this merge.

### Yotam Leopold — 2026-11-05T23:24:51.354+0100

R7 merged: PR #4788 squash-merged to main as 7b8cb4cdb97eddb76970410e691f0ffc647e1e9d (PR head cd6e1d337e0357ecc210e71f76079c0ad1f526a6).
The ticket stays In Progress. Left: slice R6 (scripts/jira, scripts/telegram, scripts/himmelctl) under worker N4861, and Task Z (final whole-tree pass over the 6 kept lines).

### Yotam Leopold — 2026-11-06T01:29:28.427+0100

PR #4794 (yotamleo-org/Himmel) merged @ 7f2cf50b0e775c1e5fe16eeb54dfdca1b91c3e0e as a partial merge; the ticket is not complete. Remaining: Task Z, the final whole-tree pass over the kept line, the about 125 citation lines and anchor-less texts in these three directories, scripts/lint/, scripts/one-shot/ and the page-test clauses; plus the other open slices (scripts/cr/pr-check-ref/20-step2-lanes.md, marketplace/plugins/himmel-ops/README.md). HIMMEL-9228 stays In Progress after this merge.

### Yotam Leopold — 2026-11-06T15:05:51.409+0100

PR #4843 (yotamleo-org/Himmel) merged @ 1aab7072154a0828604c7414f77ce0503fd0e6ba as a partial merge; the ticket is not complete. Remaining: the ticket numbers still left in prose outside these two files (the residuals in scripts/cr/pr-check-ref/00-preamble.md, .claude/commands/pr-check.md and the remaining slices of HIMMEL-9228) stay open on HIMMEL-9228.

### Yotam Leopold — 2026-11-07T00:52:42.081+0100

PR #4869 (yotamleo-org/Himmel) merged @ 2ed8beceda6abaa65b5896084abc98a6af83f3ea as a partial merge; the ticket is not complete. Remaining: scripts/lint/platform-dropped-allow.json:55, :268 and :548 clear when known-findings.json:553, block-bank-lift-writes.sh:52 and block-worker-write-fence.sh:685 lose their key. scripts/cr/pr-check-ref/00-preamble.md:5 still says #2226, a form check-ticket-refs.sh does not flag, so its exit 0 above does not cover it. scripts/lint/platform-dropped-allow.json:879 now says "weekly security scanner cadence" where the script says none runs: the next slice corrects that wording. The other whole-tree hits above and the Task Z page-test clauses (test-site-guides and similar), which were outside this PR's files, stay open on HIMMEL-9228.

### Yotam Leopold — 2026-11-07T00:53:19.959+0100

PR #4869 squash-merged to main as 2b45b86c51bc3e830f2fb0e2c25cd8dd183d9795 (PR head 2ed8beceda6abaa65b5896084abc98a6af83f3ea). The ticket stays open: more slices remain, as listed in the partial-merge comment above.

### Yotam Leopold — 2026-11-07T08:11:33.434+0100

The K4 allow row in scripts/lint/ticket-ref-allow.tsv over-matches prose, so the whole-tree check can exit 0 with keys left.
- The row: \.md$ with the line regex [Vv]endored.*pinned. Its stated reason is "the provenance line of a vendored file".
- What it hid: any Markdown line holding those two words passes, keys included. In PR 4900 that hid keys on four table rows of docs/tool-adoption/registry.md. The judge caught them at the first head; the keys are gone at the next head.
- Also not flagged: the check does not see a bare number such as 7036, a #NNN reference, or a label from another prefix such as NOW-19. A raw search found those on the docs pages.
Owed in the final sweep: tighten this row, then search for keys with the allow list off. An exit 0 from check-ticket-refs.sh alone does not prove the tree is clean. PR 4900 did not edit the row, by chief ruling.

### Yotam Leopold — 2026-11-07T10:23:04.395+0100

PR #4900 (yotamleo-org/Himmel) merged @ a48794b4b3cde87ec86c27e215b8634f9635427f as a partial merge; the ticket is not complete. Remaining: the other whole-tree hits and Task Z stay open on HIMMEL-9228.; Qualify "PRs spend no macOS shards" as applying to unlabelled PRs in docs/internals/testing.md (review suggestion): deferred → HIMMEL-9528

### Yotam Leopold — 2026-11-07T10:23:48.291+0100

PR #4900 squash-merged to main as 42fa6d2306b87043d6c96579efd1c27ef3942e90 (PR head a48794b4b3cde87ec86c27e215b8634f9635427f). This was the docs slice: 71 pages under docs/ lost their ticket numbers, and two allow rows were added for keys that must stay. The ticket stays In Progress.
Remaining, beyond the other whole-tree hits and Task Z:
- The K4 allow row over-matches prose (comment above). Tighten it in the final sweep, then search with the allow list off.
- The docs pages still hold about 29 #NNN lines, mostly pull-request references. A few may be old issue numbers, such as Task 25, #752 in docs/handover/relay-brief-template.md and epic #7 (tasks #24-#27) in docs/luna/end-session-wiki.md. The check does not flag this form.
- docs/tool-adoption/pstack-integration.md:49 says four pstack skills "are being taken in part", but all four tickets are Done. This wording predates the PR; the chief ruled it out of scope.
- The review suggestion on docs/internals/testing.md is deferred to HIMMEL-9528.

### Yotam Leopold — 2026-11-07T13:55:33.257+0100

PR #4914 (yotamleo-org/Himmel) merged @ b7b0db1c0bfeb0bc39a8db8e63673fd20c4b8ecf as a partial merge; the ticket is not complete. Remaining: the three test-pinned keys (after PR 4905), the other whole-tree hits and Task Z stay open on HIMMEL-9228.

### Yotam Leopold — 2026-11-07T13:56:04.228+0100

PR #4914 (pr-check-ref slice) merged to main as squash commit 9cf15111e507a7c71942b62a8975e6ff2791d7a4 (PR head b7b0db1c0bfeb0bc39a8db8e63673fd20c4b8ecf). Partial: the ticket stays open for the three test-pinned keys (after PR 4905), the PR-number incident evidence in 31/33/48 and Task Z.

### Yotam Leopold — 2026-11-07T19:53:47.569+0100

PR #4933 (yotamleo-org/Himmel) merged @ a633205261525ed418ac54d0d76f2ae3d40e0a23 as a partial merge; the ticket is not complete. Remaining: the four kept lines, the held pages, the non-docs script trees, the K4 row tightening and Task Z stay open on HIMMEL-9228.

### Yotam Leopold — 2026-11-07T19:54:16.926+0100

PR #4933 squash-merged to main as bcb374ae6b2c4046cc79ba4c0c6e5e1ca40e6271 (PR head a633205261525ed418ac54d0d76f2ae3d40e0a23). This was the handover and internals docs slice, plus slice H2 of the HIMMEL-9386 edit list. The ticket stays In Progress.
Counts from check-ticket-refs.sh --paths over the nine pages:
- Before: 49 hits (running-a-chief 12, worker-brief-template 10, lane-calibration 10, afk-sudo 9, wrapping 2, headless-modes 2, worker-context-guard 2, worker-preface 1, validation-gates 1).
- After: 4 hits, all kept on purpose:
  - running-a-chief.md 861, 862 and 864: the keys are the rule's own operands, by chief ruling. Retire the paragraph once HIMMEL-2974 closes.   - lane-calibration.md 356: test-docs-dropped-terms.sh pins that line verbatim.
The three test-pinned keys (3359, 4040, 3338) are gone from the /pr-check twins, and their test needles changed with them.
Remaining:
- gen-briefs.py:486 still emits a key in the Pre-granted follow-ups line, and test-gen-briefs.sh pins it.
- test-pr-check-pair.sh:412 has a fail message that still cites two keys.
- The slice labels in afk-sudo.md should be restated as current state.
- Decision numbers, PR numbers and worker labels, which the check does not flag.
- The held pages, the non-docs script trees, the K4 row tightening and Task Z.

### Yotam Leopold — 2026-11-08T00:11:15.530+0100

PR #4942 (yotamleo-org/Himmel) merged @ 56b498d4f316027804fa12fc99ae572d6e39e4fc as a partial merge; the ticket is not complete. Remaining: the four kept lines above (three by chief ruling, one for slice R8b), slices R2 to R9b and Task Z stay open on HIMMEL-9228.

### Yotam Leopold — 2026-11-08T00:11:47.601+0100

PR #4942 merged as 7b8f261866ced362e7e17521dc200116284729ef (slice R1 remainder, worker N5150): the seven remaining docs files state each rule without its ticket key. The one-shot check on them went from 527 hit lines to 4 kept lines: running-a-chief.md 861, 862 and 864 (the cost-lever rule, kept by chief ruling while HIMMEL-2974 is open) and the enforcement.md MCP policy heading, which scripts/guardrails/mcp-policy.json links (slice R8b).
Remaining: those four lines, slices R2 to R9b and Task Z. The ticket stays In Progress.

### Yotam Leopold — 2026-11-08T01:24:43.946+0100

PR #4951 (yotamleo-org/Himmel) merged @ 8210b4ba41a8f0802892defc42cd120762082586 as a partial merge; the ticket is not complete. Remaining: HIMMEL-9228 stays In Progress after this merge. Still open on HIMMEL-9228: the four kept lines (three by chief ruling, one for slice R8b), slices R2 to R9b, and Task Z (the final whole-tree pass). This PR does not complete it.

### Yotam Leopold — 2026-11-08T04:08:20.541+0100

PR #4960 (yotamleo-org/Himmel) merged @ 237169c2a6b83ea9a807d9371bb9ca84522b1e47 as a partial merge; the ticket is not complete. Remaining: graph-publish.sh:107 (a K6 row in its own PR), slices R2 to R9b and Task Z stay open on HIMMEL-9228.

### Yotam Leopold — 2026-11-08T09:03:45.349+0100

PR #4988 (yotamleo-org/Himmel) merged @ 56f5c59ab6c190cd845c92d87d821c0d10e1d37e as a partial merge; the ticket is not complete. Remaining: .claude/commands/check-ci.md (held by PR 4971), slice R2c and the other open slices, and Task Z stay open on HIMMEL-9228.

### Yotam Leopold — 2026-11-08T09:04:25.744+0100

Slice R2a (worker N5272): PR #4988 merged as 59fb4f8b5a73b43e340562c10124a922a88be86b (squash of head 56f5c59ab). The 32 .claude/commands files lost their 142 key lines; scripts/one-shot/check-ticket-refs.sh --paths went from exit 1 to exit 0.
Owed by the next HIMMEL-9228 slice:
- .claude/commands/check-ci.md (19 key lines). PR 4971 has merged, so it is no longer held.
- Two wording nits from judge VH-j4988-1, not pushed so the GO held:
  - .claude/commands/pipeline-cadence.md: "model pins and a frequency shift to cut cost". The cost cut came from the model pins, not the frequency shift.   - .claude/commands/fork-resync.md: "(then it returns to upstream)" states a planned return to upstream qmd as fact. Its ticket is still To Do.
The ticket stays open (contract no).

### Yotam Leopold — 2026-11-08T18:42:54.743+0100

PR #4995 (yotamleo-org/Himmel) merged @ 946910165047c9495afaeeff21b64c9357c4f45e as a partial merge; the ticket is not complete. Remaining: the three .npmrc lines and .env.example:425 go to Task Z. So does packaging/aur/test-pkgbuild.sh:102, an XFAIL message citing a ticket key (HIMMEL-3574) that the one-shot does not flag; that file is outside this slice's Writes, so it is left for Task Z. .github/, .pre-commit-config.yaml and templates/luna-second-brain/ are held for other legs. The other open slices and Task Z stay open on HIMMEL-9228.; Round-4 codex suggestion on symlinked spec paths in scripts/config-ui/board.ts:181 (merged-in main code, not this PR's): deferred → HIMMEL-8956

### Yotam Leopold — 2026-11-09T00:33:36.941+0100

PR #5037 (yotamleo-org/Himmel) merged @ 86ba05fa12a75e6bc55c7da27d8169801695fba1 as a partial merge; the ticket is not complete. Remaining: slices R3 (marketplace), R4 (scripts/cr, scripts/eval, scripts/ci), R5 (files directly under scripts/), R7, the bypass chain R8a to R9b, the held .github/, .pre-commit-config.yaml and templates/luna-second-brain/ files, and Task Z stay open on HIMMEL-9228.
