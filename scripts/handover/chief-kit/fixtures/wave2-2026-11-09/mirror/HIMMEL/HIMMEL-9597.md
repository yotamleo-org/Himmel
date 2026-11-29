---
key: "HIMMEL-9597"
type: "Task"
status: "To Do"
statusCategory: "To Do"
priority: "Medium"
labels: ["operator-directed","phase:sliced","standalone"]
fixVersions: ["v1.1.3"]
parent: null
created: "2026-11-08T01:26:44.495+0100"
updated: "2026-11-19T10:38:43.405+0100"
resolution: "Done"
resolved: "2026-11-19T10:38:42.490+0100"
sector: "Quality & proof"
links:
  blocks: []
  blocked_by: ["HIMMEL-9736","HIMMEL-9754"]
  relates: ["relates to HIMMEL-9736","relates to HIMMEL-9743","relates to HIMMEL-9754"]
fixture_source: "~/.himmel/state/jira-mirror/HIMMEL/HIMMEL-9597.md, read 2026-11-29; comments after 2026-11-09T11:17:28+01:00 cut, status and labels restored from the Jira changelog"
---

# HIMMEL-9597: Quality & proof: ponytail markers leave the code for a luna ledger that review reads

## Description

Impact
Code carries 983 ponytail: comment markers in 471 files, about 77k tokens of comments. Almost nothing reads them: 57 % of the markers that cite a ticket cite only closed tickets, and about 5 upgrade paths were ever taken. Notes on how to get past a guard sit in public code.
What
Every ponytail: marker leaves the code and the docs. What a marker records (the ceiling and the upgrade path) moves into one private luna ledger, specs/ledgers/ceilings.tsv. In the same change, /pr-check and the judge briefs show the ledger rows for the files a diff touches. A new ponytail: comment is refused.
Why
The operator, VA console, 2026-11-08, verbatim. Decision 816: "lets not leave comments/markers in code, but we can keep ledger in luna if we actually utilize this." Decision 818: "HIMMEL-9597 do the recomanded, spec and bypass if nedded." The audit at specs/audits/HIMMEL-ponytail-audit-2026-11-08.md (luna bucket) recommends option A: a ledger with a reader. Core bypass O-v1.1.3-0335 covers this ticket. The trust judge and CI still apply.
Plan
1. Write the minerva spec and plan (state bucket) and harden them with critic rounds.
2. Build slice 1: the ledger, its writer, the /pr-check and judge-brief reader, and a check that refuses a new ponytail: comment.
3. Build slices 2..n: migrate the markers into ledger rows and remove them from code, slice by directory, each slice disjoint from the open PRs. Core slices (hooks, guards, CLAUDE.md) each get a trust judge.
4. Retire the convention: CLAUDE.md honesty-markers line, docs/internals/ponytail-convention.md, gap-audit, residue-scan, the history-comment gate, brief templates and skills.
Proof
- RED then GREEN: on today's main, a new ponytail: comment in a staged change is accepted. At the fix head it is refused.
- RED then GREEN: on today's main, /pr-check on a diff touching a file with a recorded ceiling shows nothing. At the fix head it prints that file's ledger rows.
- After the last slice, grep -rn "ponytail:" over the repo returns 0 lines, and the ledger row count equals the markers removed, minus the stale ones dropped with a recorded reason.
DoD
- The spec and plan pass their critic rounds.
- The reader and the refusal check are merged with RED and GREEN rows.
- 0 ponytail: markers remain in code and docs, and the ledger holds the migrated rows.
- CLAUDE.md and the docs describe the ledger, not the marker.
Agent detail
Audit sections 2 (inventory) and 5.1 (ledger design). Producers and consumers are listed there with file:line. Build slices must not collide with open PRs. Core paths need a trust judge.

## Comments

### Yotam Leopold — 2026-11-08T01:47:03.518+0100

WORKER N5996 (wrapped)
PRs: none
Jira status: In Progress
last move: IN CI -> In Progress

### Yotam Leopold — 2026-11-08T05:14:26.404+0100

Relay owed by HIMMEL-9567 PR1 (no live owner session on 11-08 VE, so recorded here): PR1 merged as a33be53092265adb36d71c25c5d4247fbc93cc3d (PR #4965, peer taint egress). Work on this ticket that waited on "PR1 merged" may now proceed from main at or after that sha.

### Yotam Leopold — 2026-11-08T22:54:10.254+0100

PR #5021 (yotamleo-org/Himmel) merged @ 9da19e319fd888154b50f7231ef817fa18ed57ed as a partial merge; the ticket is not complete. Remaining: PR A2 (the agent bodies, the judge brief template and the caller-suite ledger pins) and PR B (the check that refuses a new marker comment, the marker migration and removal, and retiring the convention), both under this ticket, which stays In Progress.

### Yotam Leopold — 2026-11-08T22:55:42.338+0100

PR A1 merged: PR #5021, merge commit cb5bc585922dd9ad34af6c89750f2677474ac602 (trust-reviewed GO, judges VW-j5021w, VW-j5021x, VX-j5021-1).
Shipped: the ceilings ledger writer (scripts/ledger/ceiling-add.sh), the reader with the Claude-only gate (scripts/ledger/ceiling-lookup.sh, ledger-lib.sh), one session-lane helper (scripts/lib/session-lane.sh, also sourced by auto-arm-on-cap.sh), the CEILINGS header in panel-first-pass.sh, the ids-only block in every --pr verdict record (write-verdict.sh), the block in the API judge question (judge-call.sh) and in gen-judge-brief.py, the adjudication rule in pr-check-ref 31 and 48, and scripts/ledger added to the /pr-check guarded set (pr-check-context.sh).
DoD 5 on merged main with a scratch ledger: a native Claude /pr-check (step 3.0) shows the row; a claudex env reads withheld; a real Codex CLI started from a Claude Bash tool reads withheld; a write-verdict.sh --pr record carries the computed header and ids with no ceiling text. The judge-call question carrying the row id and the --delta-noop and judge-call verdicts still recording are proven by judge-call.test.mjs and test-auto-go.sh at the merged head, not by a live API call. The process-name re-check in a VM was not run.
Remaining on this ticket (stays In Progress): PR A2 (judge agent bodies, judge-brief template, the HIMMELCEILINGSLEDGER pins of the 12 caller suites) and PR B (the refusal check, marker migration and removal, retiring the convention). Residuals the trust judge left here: a torn-tail append in ceiling-add.sh, HIMMELBUCKETDIR winning over --repo in ledger-lib.sh, the brief reader's lane unchecked in gen-judge-brief.py, and a huge --from overflowing shell arithmetic in ceiling-lookup.sh (polish). Spec spots to amend are in the PR #5021 body.
